/* Personal Browser - product name over the Russian language pack. MIT (own file).
 *
 * The Mozilla language pack is signed and must stay untouched, but it carries its own brand strings
 * ("Mozilla Firefox"). Files next to the program (distribution/pb-brand/<locale>/) hold our names; this module
 * registers them after the language pack so that they win. Nothing is unpacked, patched or unsigned.
 *   <locale>/brand.properties        -> chrome://branding/locale/brand.properties
 *   pb-l10n/<source>/<locale>/...    -> Fluent files of the language pack with our brand.ftl
 */

import { setTimeout } from "resource://gre/modules/Timer.sys.mjs";

const SOURCE_NAME = "pb-brand";
// Sources are grouped by "metasource"; the language pack's group is called "langpack" and a later group wins,
// so ours has a name that sorts after it.
const METASOURCE = "zz-personal-browser";
// The language pack registers its Fluent sources some time after startup and the source registered last wins,
// so for a while after start we make sure ours is the last one.
const WATCH_EVERY_MS = 500;
const WATCH_FOR_MS = 120 * 1000;

export const PbBrand = {
  applied: [],
  lastError: null,

  apply() {
    try {
      let base = Services.dirsvc.get("XREAppDist", Ci.nsIFile);
      base.append("pb-brand");
      if (!base.exists() || !base.isDirectory()) {
        return;
      }
      let locales = [];
      for (let dir of base.directoryEntries) {
        if (dir.isDirectory()) {
          locales.push(dir.leafName);
        }
      }
      let baseUri = Services.io.newFileURI(base).spec.replace(/\/?$/, "/");
      let entries = locales.map(l => ["locale", "branding", l, `${baseUri}${l}/`]);
      let startup = Cc["@mozilla.org/addons/addon-manager-startup;1"].getService(Ci.amIAddonManagerStartup);
      this._chrome = startup.registerChrome(Services.io.newFileURI(base), entries);

      this._locales = locales;
      this._initFluent();
      this._registerFluent();
      this.applied = locales;
      this._watchStarted = Date.now();
      this._watch();
    } catch (e) {
      this.lastError = String(e);
      console.error("PbBrand:", e);
    }
  },

  // distribution/pb-l10n/<source>/<locale>/ holds the Fluent files of the language pack (copied at build time from the
  // verified pack, with our brand.ftl). They are the only way to change the brand inside messages of the pack:
  // a term such as -brand-full-name is resolved inside the bundle where the message was found.
  _initFluent() {
    let dir = Services.dirsvc.get("XREAppDist", Ci.nsIFile);
    dir.append("pb-l10n");
    this._sourceNames = [];
    if (!dir.exists() || !dir.isDirectory()) {
      return;
    }
    for (let d of dir.directoryEntries) {
      if (d.isDirectory()) {
        this._sourceNames.push(d.leafName);
      }
    }
    this._l10nBase = Services.io.newFileURI(dir).spec.replace(/\/?$/, "/");
  },

  _ownSourceNames() {
    return this._sourceNames.map(n => `${SOURCE_NAME}-${n}`);
  },

  _registerFluent() {
    let reg = L10nRegistry.getInstance();
    let own = this._ownSourceNames();
    try {
      reg.removeSources(own);
    } catch (e) {
      // not registered yet
    }
    reg.registerSources(
      this._sourceNames.map(
        n => new L10nFileSource(`${SOURCE_NAME}-${n}`, METASOURCE, this._locales, `${this._l10nBase}${n}/{locale}/`)
      )
    );
  },

  _watch() {
    setTimeout(() => {
      try {
        let names = L10nRegistry.getInstance().getSourceNames();
        if (!this._refreshed && names.some(n => n.includes("langpack"))) {
          // Windows that opened before the language pack registered keep strings translated with its brand.
          // One locale-changed notification makes them translate again with our sources in front.
          this._refreshed = true;
          this._refreshWindows();
        }
        if (names.length && !this._ownSourceNames().includes(names[names.length - 1])) {
          this._registerFluent();
          this.moves = (this.moves || 0) + 1;
          let after = L10nRegistry.getInstance().getSourceNames();
          if (!this._ownSourceNames().includes(after[after.length - 1])) {
            // Moving does not change the order: stop instead of looping.
            this.stuck = after.join(",");
            return;
          }
        }
      } catch (e) {
        this.lastError = String(e);
      }
      if (Date.now() - this._watchStarted < WATCH_FOR_MS) {
        this._watch();
      }
    }, WATCH_EVERY_MS);
  },

  _refreshWindows() {
    setTimeout(async () => {
      try {
        Services.obs.notifyObservers(null, "intl:app-locales-changed");
        await new Promise(r => setTimeout(r, 1500));
        for (let win of Services.wm.getEnumerator("navigator:browser")) {
          win.gBrowser?.updateTitlebar();
        }
        this.refreshed = true;
      } catch (e) {
        this.lastError = String(e);
      }
    }, 1000);
  },
};
