/* Personal Browser - security center: everything that touches the browser lives here,
 * so the page logic in pbsecurity.js can be previewed with a fake host. MIT (own file). */
"use strict";

var PbHost = (() => {
  const prefs = Services.prefs;
  const defaults = prefs.getDefaultBranch("");

  function read(branch, name) {
    switch (branch.getPrefType(name)) {
      case branch.PREF_BOOL:
        return branch.getBoolPref(name);
      case branch.PREF_INT:
        return branch.getIntPref(name);
      case branch.PREF_STRING:
        return branch.getStringPref(name);
      default:
        return undefined;
    }
  }

  return {
    get: name => read(prefs, name),
    getDefault: name => read(defaults, name),
    set(name, value) {
      if (typeof value == "boolean") {
        prefs.setBoolPref(name, value);
      } else if (typeof value == "number") {
        prefs.setIntPref(name, value);
      } else {
        prefs.setStringPref(name, value);
      }
    },
    clear: name => prefs.clearUserPref(name),

    // Calls callback after any of the prefs changes. Returns a function that stops watching.
    observe(names, callback) {
      const observer = { observe: () => callback() };
      for (const name of names) {
        prefs.addObserver(name, observer);
      }
      return () => {
        for (const name of names) {
          prefs.removeObserver(name, observer);
        }
      };
    },

    // The provider host name shown next to "DNS over HTTPS".
    dohHost() {
      const own = read(prefs, "network.trr.uri");
      const uri = own || read(prefs, "network.trr.default_provider_uri");
      try {
        return new URL(uri).host;
      } catch (e) {
        return "";
      }
    },

    // true / false, or null when it cannot be read.
    primaryPasswordSet() {
      try {
        const { LoginHelper } = ChromeUtils.importESModule("resource://gre/modules/LoginHelper.sys.mjs");
        return LoginHelper.isPrimaryPasswordSet();
      } catch (e) {
        console.error("primary password state", e);
        return null;
      }
    },
    openPrimaryPasswordDialog() {
      window.openDialog("chrome://mozapps/content/preferences/changemp.xhtml", "", "centerscreen,chrome,modal,titlebar");
    },

    async extensionNames() {
      const { AddonManager } = ChromeUtils.importESModule("resource://gre/modules/AddonManager.sys.mjs");
      const addons = await AddonManager.getAddonsByTypes(["extension"]);
      return addons.filter(a => a.isActive && !a.isSystem && !a.hidden).map(a => a.name);
    },

    // items: Sanitizer item names; range: "hour" | "day" | "all"
    async forget(items, range) {
      const { Sanitizer } = ChromeUtils.importESModule("resource:///modules/Sanitizer.sys.mjs");
      const options = {};
      if (range != "all") {
        const span = range == "hour" ? Sanitizer.TIMESPAN_HOUR : Sanitizer.TIMESPAN_24HOURS;
        options.ignoreTimespan = false;
        options.range = Sanitizer.getClearRange(span);
      }
      await Sanitizer.sanitize(items, options);
    },
  };
})();
