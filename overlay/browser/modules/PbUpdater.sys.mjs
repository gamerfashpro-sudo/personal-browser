/* Personal Browser - updater. MIT (own file).
 *
 * Firefox's own updater is switched off by policy, so fixes only arrive as new releases of this project.
 * Several times a day this module asks GitHub for the list of releases. When a newer one exists it downloads the
 * installer of that release, checks its SHA-256 against the SHA256SUMS.txt of the same release and offers to install it.
 * The installer (Inno Setup) updates the program in place: old program files are removed, the profile (passwords,
 * bookmarks, settings, extensions) lives in another folder and is never touched.
 * The check proves that the file is the one published in the release; it does not protect against a stolen
 * GitHub account (the installer is not code-signed).
 */

import { setTimeout, clearTimeout } from "resource://gre/modules/Timer.sys.mjs";
import { FileUtils } from "resource://gre/modules/FileUtils.sys.mjs";

const lazy = {};
ChromeUtils.defineESModuleGetters(lazy, {
  BrowserWindowTracker: "resource:///modules/BrowserWindowTracker.sys.mjs",
  Downloads: "resource://gre/modules/Downloads.sys.mjs",
});

// Replaced with the real label (for example 0.1.0-alpha.17) by scripts/apply-source.ps1 at build time.
const BUILD_VERSION = "__PB_VERSION__";

const P = "pb.update.";
const DEFAULT_REPO = "gamerfashpro-sudo/personal-browser";
const TAG_RE = /^v\d+(\.\d+)*(-[A-Za-z]+\.\d+)?$/;
const REPO_RE = /^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+$/;
const FIRST_CHECK_DELAY_MS = 60 * 1000;
const RECHECK_MS = 6 * 60 * 60 * 1000;
const FETCH_TIMEOUT_MS = 15 * 1000;
const MAX_INSTALLER_BYTES = 400 * 1024 * 1024;
const SETUP_RE = /^PersonalBrowser-[A-Za-z0-9.\-]+-win64-setup\.exe$/;
const SUMS_NAME = "SHA256SUMS.txt";

export const PbUpdater = {
  _timer: null,

  version() {
    return BUILD_VERSION.startsWith("__") ? "0.0.0" : BUILD_VERSION;
  },

  // "v0.1.0-alpha.16" -> [0, 1, 0, 16]
  parse(v) {
    return (String(v).match(/\d+/g) || ["0"]).map(Number);
  },

  // > 0 when a is newer than b.
  compare(a, b) {
    let x = this.parse(a);
    let y = this.parse(b);
    for (let i = 0; i < Math.max(x.length, y.length); i++) {
      let d = (x[i] || 0) - (y[i] || 0);
      if (d) {
        return d;
      }
    }
    return 0;
  },

  repo() {
    let r = Services.prefs.getStringPref(P + "repo", DEFAULT_REPO);
    return REPO_RE.test(r) ? r : DEFAULT_REPO;
  },

  // Pure function: which release (if any) is newer than `current`. Drafts and malformed tags are ignored.
  pickNewer(releases, current) {
    let best = null;
    for (let r of Array.isArray(releases) ? releases : []) {
      if (!r || r.draft || typeof r.tag_name !== "string" || !TAG_RE.test(r.tag_name)) {
        continue;
      }
      if (this.compare(r.tag_name, current) > 0 && (!best || this.compare(r.tag_name, best) > 0)) {
        best = r.tag_name;
      }
    }
    return best;
  },

  releaseUrl(tag) {
    return `https://github.com/${this.repo()}/releases/tag/${encodeURIComponent(tag)}`;
  },

  async fetchReleases() {
    let controller = new AbortController();
    let timer = setTimeout(() => controller.abort(), FETCH_TIMEOUT_MS);
    try {
      let res = await fetch(`https://api.github.com/repos/${this.repo()}/releases?per_page=20`, {
        headers: { Accept: "application/vnd.github+json" },
        credentials: "omit",
        cache: "no-store",
        signal: controller.signal,
      });
      if (!res.ok) {
        throw new Error(`GitHub answered ${res.status}`);
      }
      return await res.json();
    } finally {
      clearTimeout(timer);
    }
  },

  // ---- download and install --------------------------------------------------------------------------------------

  // Pure: the installer asset and the checksum asset of a release, or null. Only files of this repository's releases.
  pickAssets(release, base = null) {
    let prefix = base || `https://github.com/${this.repo()}/releases/download/`;
    let find = test => (release?.assets || []).find(a => a && typeof a.name === "string" && test(a.name) &&
      typeof a.browser_download_url === "string" && a.browser_download_url.startsWith(prefix));
    let setup = find(n => SETUP_RE.test(n));
    let sums = find(n => n === SUMS_NAME);
    if (!setup || !sums || !(setup.size > 0 && setup.size < MAX_INSTALLER_BYTES)) {
      return null;
    }
    return { setup, sums };
  },

  // Pure: "<hex>  <name>" lines of SHA256SUMS.txt -> hex of one file, or "".
  sumFor(text, name) {
    for (let line of String(text).split(/\r?\n/)) {
      let m = line.match(/^([0-9a-fA-F]{64})\s+\*?(.+?)\s*$/);
      if (m && m[2] === name) {
        return m[1].toLowerCase();
      }
    }
    return "";
  },

  updateDir() {
    return PathUtils.join(PathUtils.localProfileDir, "pb-updates");
  },

  // The program is installed (not the portable copy) when the uninstaller lies next to the exe.
  async installedCopy() {
    let bin = Services.dirsvc.get("GreBinD", Ci.nsIFile).path;
    return IOUtils.exists(PathUtils.join(bin, "unins000.exe"));
  },

  // Pure: the command line that installs the downloaded file over the current installation.
  installCommand(setupPath) {
    return {
      path: setupPath,
      args: ["/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART", "/CLOSEAPPLICATIONS", "/RELAUNCH"],
    };
  },

  /**
   * Downloads the installer of `release` and verifies it. Returns the path of the verified file.
   * `opts.base` replaces the allowed download prefix (tests with a local server only).
   */
  async download(release, { base = null } = {}) {
    let assets = this.pickAssets(release, base);
    if (!assets) {
      throw new Error("release has no installer or checksum file");
    }
    let sumsText = await (await fetch(assets.sums.browser_download_url, { credentials: "omit", cache: "no-store" })).text();
    let want = this.sumFor(sumsText, assets.setup.name);
    if (!want) {
      throw new Error("checksum list has no entry for " + assets.setup.name);
    }
    let dir = PathUtils.join(this.updateDir(), release.tag_name);
    await IOUtils.makeDirectory(dir, { createAncestors: true });
    let path = PathUtils.join(dir, assets.setup.name);
    let verify = async () => (await IOUtils.exists(path)) && (await IOUtils.computeHexDigest(path, "sha256")) === want;
    if (!(await verify())) {
      await IOUtils.remove(path, { ignoreAbsent: true });
      await lazy.Downloads.fetch(assets.setup.browser_download_url, path, { isPrivate: true });
      let size = (await IOUtils.stat(path)).size;
      if (size !== assets.setup.size || !(await verify())) {
        await IOUtils.remove(path, { ignoreAbsent: true });
        throw new Error("downloaded installer does not match its checksum");
      }
    }
    Services.prefs.setStringPref(P + "staged", release.tag_name);
    Services.prefs.setStringPref(P + "stagedPath", path);
    return path;
  },

  stagedTag() {
    let tag = Services.prefs.getStringPref(P + "staged", "");
    return tag && this.compare(tag, this.version()) > 0 ? tag : "";
  },

  /**
   * Starts the installer and closes the browser. The installer replaces the program files, keeps the profile and
   * starts the browser again. `dryRun` only returns what would be started (tests).
   */
  async apply({ dryRun = false } = {}) {
    let tag = this.stagedTag();
    let path = Services.prefs.getStringPref(P + "stagedPath", "");
    if (!tag || !path || !(await IOUtils.exists(path))) {
      throw new Error("no verified installer is ready");
    }
    if (!(await this.installedCopy())) {
      throw new Error("portable copy: update it by unpacking the new archive");
    }
    let cmd = this.installCommand(path);
    if (dryRun) {
      return cmd;
    }
    let process = Cc["@mozilla.org/process/util;1"].createInstance(Ci.nsIProcess);
    process.init(new FileUtils.File(cmd.path));
    process.runw(false, cmd.args, cmd.args.length);
    this._applied = true;
    Services.startup.quit(Ci.nsIAppStartup.eAttemptQuit);
    return cmd;
  },

  // Removes downloads of versions that are not newer than the running one.
  async cleanup() {
    try {
      let dir = this.updateDir();
      if (!(await IOUtils.exists(dir))) {
        return;
      }
      let keep = this.stagedTag();
      for (let child of await IOUtils.getChildren(dir)) {
        if (!keep || PathUtils.filename(child) !== keep) {
          await IOUtils.remove(child, { recursive: true, ignoreAbsent: true });
        }
      }
      if (!keep) {
        Services.prefs.clearUserPref(P + "staged");
        Services.prefs.clearUserPref(P + "stagedPath");
      }
    } catch (e) {
      console.error("PbUpdater cleanup", e);
    }
  },

  /**
   * @param {object} [opts]
   * @param {boolean} [opts.force]    ignore the "enabled" pref, the interval and the skipped version
   * @param {boolean} [opts.notify]   show the bar when a newer release exists (default true)
   * @param {Array}   [opts.releases] use this list instead of asking GitHub (tests)
   * @returns {Promise<{status: string, current: string, latest?: string, url?: string, error?: string}>}
   */
  async check({ force = false, notify = true, releases = null } = {}) {
    let current = this.version();
    if (!force && !Services.prefs.getBoolPref(P + "enabled", true)) {
      return { status: "disabled", current };
    }
    try {
      let list = releases || (await this.fetchReleases());
      if (!releases) {
        Services.prefs.setIntPref(P + "last", Math.floor(Date.now() / 1000));
      }
      let latest = this.pickNewer(list, current);
      if (!latest) {
        return { status: "current", current };
      }
      let url = this.releaseUrl(latest);
      if (!force && Services.prefs.getStringPref(P + "skipped", "") === latest) {
        return { status: "skipped", current, latest, url };
      }
      let release = list.find(r => r && r.tag_name === latest);
      let canStage = !releases && Services.prefs.getBoolPref(P + "auto", true) && this.pickAssets(release) && (await this.installedCopy());
      let ready = false;
      if (canStage) {
        try {
          await this.download(release);
          ready = true;
        } catch (e) {
          console.error("PbUpdater download", e);
        }
      }
      if (notify) {
        let win = lazy.BrowserWindowTracker.getTopWindow({ allowFromInactiveWorkspace: true });
        if (win) {
          this.notify(win, { tag: latest, current, url, ready });
        }
      }
      return { status: ready ? "ready" : "available", current, latest, url };
    } catch (e) {
      return { status: "error", current, error: String(e) };
    }
  },

  notify(win, { tag, current, url, ready = false }) {
    let box = win.gNotificationBox;
    if (box.getNotificationWithValue("pb-update")) {
      return;
    }
    let buttons = [];
    if (ready) {
      buttons.push({
        label: "Обновить сейчас",
        callback: () => {
          this.apply().catch(e => console.error("PbUpdater apply", e));
          return false;
        },
      });
    } else {
      buttons.push({
        label: "Скачать",
        callback: () => {
          win.openTrustedLinkIn(url, "tab");
          return false;
        },
      });
    }
    buttons.push({
      label: "Пропустить эту версию",
      callback: () => {
        Services.prefs.setStringPref(P + "skipped", tag);
        return false;
      },
    });
    box.appendNotification(
      "pb-update",
      {
        label: ready
          ? `Версия ${tag} загружена и проверена (у вас ${current}). Браузер перезапустится, вкладки и данные сохранятся. Если не сейчас, она установится при закрытии браузера.`
          : `Вышла новая версия Personal Browser: ${tag} (у вас ${current}). В новых версиях исправляют уязвимости.`,
        priority: box.PRIORITY_INFO_HIGH,
      },
      buttons
    );
  },

  init() {
    if (this._timer || !Services.prefs.getBoolPref(P + "enabled", true)) {
      return;
    }
    this.cleanup();
    // A verified installer that was not started yet runs when the browser is closed.
    Services.obs.addObserver(() => {
      if (this._applied || !Services.prefs.getBoolPref(P + "installOnQuit", true) || !this.stagedTag()) {
        return;
      }
      if (Services.prefs.getStringPref(P + "skipped", "") === this.stagedTag()) {
        return;
      }
      let path = Services.prefs.getStringPref(P + "stagedPath", "");
      try {
        let file = new FileUtils.File(path);
        if (file.exists()) {
          let cmd = this.installCommand(path);
          let process = Cc["@mozilla.org/process/util;1"].createInstance(Ci.nsIProcess);
          process.init(file);
          // no /RELAUNCH: the person closed the browser on purpose
          let args = cmd.args.filter(a => a !== "/RELAUNCH");
          process.runw(false, args, args.length);
          this._applied = true;
        }
      } catch (e) {
        console.error("PbUpdater install on quit", e);
      }
    }, "quit-application-granted");
    let schedule = delay => {
      this._timer = setTimeout(async () => {
        let hours = Math.max(1, Services.prefs.getIntPref(P + "intervalHours", 24));
        let last = Services.prefs.getIntPref(P + "last", 0);
        if (Date.now() / 1000 - last >= hours * 3600) {
          await this.check();
        }
        schedule(RECHECK_MS);
      }, delay);
    };
    schedule(FIRST_CHECK_DELAY_MS);
  },
};
