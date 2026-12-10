/* Personal Browser - release checker. MIT (own file).
 *
 * Firefox's own updater is switched off by policy, so security fixes only arrive as new releases of this project.
 * Once a day this module asks GitHub for the list of releases and, if a newer one exists, shows a bar with a link
 * to the release page. It never downloads or installs anything by itself.
 */

import { setTimeout, clearTimeout } from "resource://gre/modules/Timer.sys.mjs";

const lazy = {};
ChromeUtils.defineESModuleGetters(lazy, {
  BrowserWindowTracker: "resource:///modules/BrowserWindowTracker.sys.mjs",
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
      if (notify) {
        let win = lazy.BrowserWindowTracker.getTopWindow({ allowFromInactiveWorkspace: true });
        if (win) {
          this.notify(win, { tag: latest, current, url });
        }
      }
      return { status: "available", current, latest, url };
    } catch (e) {
      return { status: "error", current, error: String(e) };
    }
  },

  notify(win, { tag, current, url }) {
    let box = win.gNotificationBox;
    if (box.getNotificationWithValue("pb-update")) {
      return;
    }
    box.appendNotification(
      "pb-update",
      {
        label: `Вышла новая версия Personal Browser: ${tag} (у вас ${current}). В новых версиях исправляют уязвимости.`,
        priority: box.PRIORITY_INFO_HIGH,
      },
      [
        {
          label: "Скачать",
          callback: () => {
            win.openTrustedLinkIn(url, "tab");
            return false;
          },
        },
        {
          label: "Пропустить эту версию",
          callback: () => {
            Services.prefs.setStringPref(P + "skipped", tag);
            return false;
          },
        },
      ]
    );
  },

  init() {
    if (this._timer || !Services.prefs.getBoolPref(P + "enabled", true)) {
      return;
    }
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
