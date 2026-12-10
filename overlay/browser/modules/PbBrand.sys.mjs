/* Personal Browser - product name over the Russian language pack. MIT (own file).
 *
 * The Mozilla language pack is signed and must stay untouched, but it carries its own brand strings
 * ("Mozilla Firefox"). Files next to the program (distribution/pb-brand/<locale>/) hold our names; this module
 * registers them after the language pack so that they win. Nothing is unpacked, patched or unsigned.
 *   <locale>/brand.properties        -> chrome://branding/locale/brand.properties
 *   <locale>/branding/brand.ftl      -> Fluent resource branding/brand.ftl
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
      this._fluentPrePath = `${baseUri}{locale}/`;
      this._registerFluent();
      this.applied = locales;
      this._watchStarted = Date.now();
      this._watch();
    } catch (e) {
      this.lastError = String(e);
      console.error("PbBrand:", e);
    }
  },

  _registerFluent() {
    let reg = L10nRegistry.getInstance();
    try {
      reg.removeSources([SOURCE_NAME]);
    } catch (e) {
      // not registered yet
    }
    reg.registerSources([new L10nFileSource(SOURCE_NAME, METASOURCE, this._locales, this._fluentPrePath)]);
  },

  _watch() {
    setTimeout(() => {
      try {
        let names = L10nRegistry.getInstance().getSourceNames();
        if (names.length && names[names.length - 1] !== SOURCE_NAME) {
          this._registerFluent();
          this.moves = (this.moves || 0) + 1;
          let after = L10nRegistry.getInstance().getSourceNames();
          if (after[after.length - 1] !== SOURCE_NAME) {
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
};
