/* Personal Browser - product name over the Russian language pack. MIT (own file).
 *
 * The Mozilla language pack is signed and must stay untouched, but it carries its own brand strings
 * ("Mozilla Firefox"). Files next to the program (distribution/pb-brand/<locale>/) hold our names; this module
 * registers them after the language pack so that they win. Nothing is unpacked, patched or unsigned.
 *   <locale>/brand.properties        -> chrome://branding/locale/brand.properties
 *   <locale>/branding/brand.ftl      -> Fluent resource branding/brand.ftl
 */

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

      let source = new L10nFileSource("pb-brand", "app", locales, `${baseUri}{locale}/`);
      L10nRegistry.getInstance().registerSources([source]);
      this.applied = locales;
    } catch (e) {
      this.lastError = String(e);
      console.error("PbBrand:", e);
    }
  },
};
