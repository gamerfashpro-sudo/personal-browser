/* Personal Browser - security center, settings and start page: registers about:pbsecurity, about:pbsettings, about:pbstart
 * (and takes over about:newtab and about:home) and a toolbar button;
 * asks for the primary password at start when the person asked for that. MIT (own file).
 * The page itself is chrome://browser/content/pbsecurity/pbsecurity.html (same way about:policies works:
 * ALLOW_SCRIPT | IS_SECURE_CHROME_UI, loaded in the parent process). */

const BUTTON_ID = "pb-security-button";
const ABOUT = "about:pbsecurity";

// about:pbsecurity (security center) and about:pbsettings (settings) are chrome pages, loaded the way
// about:policies is: ALLOW_SCRIPT | IS_SECURE_CHROME_UI in the parent process.
const PAGES = [
  {
    what: "pbsecurity",
    page: "chrome://browser/content/pbsecurity/pbsecurity.html",
    classId: Components.ID("{f3477166-f371-43cd-859a-45000089f57c}"),
    desc: "Personal Browser security center",
  },
  {
    what: "pbsettings",
    page: "chrome://browser/content/pbsettings/pbsettings.html",
    classId: Components.ID("{b1c5f0a2-6d83-4f1e-9c70-3a2e5d9b7f14}"),
    desc: "Personal Browser settings",
  },
  // The start page is also the new tab page and the home page: the contracts of about:newtab and about:home are
  // taken over, so every place that opens "about:newtab" or "about:home" (new tab button, Ctrl+T, home button,
  // restored tabs) shows it.
  {
    what: "pbstart",
    page: "chrome://browser/content/pbstart/pbstart.html",
    classId: Components.ID("{d6244b40-8ded-47a0-af20-1322399a3f54}"),
    desc: "Personal Browser start page",
  },
  {
    what: "newtab",
    page: "chrome://browser/content/pbstart/pbstart.html",
    classId: Components.ID("{8d76c1d7-8706-488e-ba01-144dede3f1e1}"),
    desc: "Personal Browser new tab page",
  },
  {
    what: "home",
    page: "chrome://browser/content/pbstart/pbstart.html",
    classId: Components.ID("{2a275067-4be5-4db6-b915-af002ac0d25d}"),
    desc: "Personal Browser home page",
  },
];

// The ad blocker that ships with the browser, and the lighter one older builds installed by a policy.
const UBO_ID = "uBlock0@raymondhill.net";
const UBO_LITE_ID = "uBOLiteRedux@raymondhill.net";
const UBO_FLAG = "pb.migrated.ubo";

function makeFactory(spec) {
  class PbAbout {
    QueryInterface = ChromeUtils.generateQI(["nsIAboutModule"]);

    getURIFlags() {
      return Ci.nsIAboutModule.ALLOW_SCRIPT | Ci.nsIAboutModule.IS_SECURE_CHROME_UI;
    }

    getChromeURI() {
      return Services.io.newURI(spec.page);
    }

    newChannel(aURI, aLoadInfo) {
      const channel = Services.io.newChannelFromURIWithLoadInfo(this.getChromeURI(), aLoadInfo);
      channel.originalURI = aURI;
      return channel;
    }

    getIndexedDBOriginPostfix() {
      return null;
    }
  }
  return {
    createInstance(aIID) {
      return new PbAbout().QueryInterface(aIID);
    },
    QueryInterface: ChromeUtils.generateQI(["nsIFactory"]),
  };
}

export const PbSecurity = {
  _registered: false,
  _button: false,

  // Registers the about pages. Runs before the first window so a restored tab with
  // these addresses works. Then asks for the primary password when the person asked for that.
  init() {
    if (this._registered) {
      return;
    }
    try {
      const registrar = Components.manager.QueryInterface(Ci.nsIComponentRegistrar);
      for (const spec of PAGES) {
        registrar.registerFactory(spec.classId, spec.desc, `@mozilla.org/network/protocol/about;1?what=${spec.what}`, makeFactory(spec));
      }
      this._registered = true;
    } catch (e) {
      console.error("PbSecurity: cannot register the about pages", e);
    }
    this.lockIfNeeded();
    this.scheduleBlockerMigration();
  },

  // Runs migrateBlocker() once, shortly after the first window is up (the add-on manager is ready by then).
  scheduleBlockerMigration() {
    if (Services.prefs.getBoolPref(UBO_FLAG, false)) {
      return;
    }
    const observer = {
      observe: () => {
        Services.obs.removeObserver(observer, "browser-delayed-startup-finished");
        ChromeUtils.idleDispatch(() => {
          this.migrateBlocker().catch(e => console.error("PbSecurity: ad blocker migration", e));
        }, { timeout: 30000 });
      },
    };
    Services.obs.addObserver(observer, "browser-delayed-startup-finished");
  },

  /**
   * One-time clean-up. Older builds installed uBlock Origin Lite by policy; now the full uBlock Origin ships with the
   * browser and anyone can remove it. When the full one is present the Lite copy is removed (once), so the two do
   * not run side by side. Nothing else is touched.
   *
   * @param {object} [opts] tests pass a fake add-on manager
   * @returns {Promise<string>} done | no-lite | waiting | removed | error
   */
  async migrateBlocker({ manager = null } = {}) {
    if (Services.prefs.getBoolPref(UBO_FLAG, false)) {
      return "done";
    }
    try {
      const am = manager || ChromeUtils.importESModule("resource://gre/modules/AddonManager.sys.mjs").AddonManager;
      const [full, lite] = await Promise.all([am.getAddonByID(UBO_ID), am.getAddonByID(UBO_LITE_ID)]);
      if (!lite) {
        Services.prefs.setBoolPref(UBO_FLAG, true);
        return "no-lite";
      }
      if (!full) {
        return "waiting";
      }
      await lite.uninstall();
      Services.prefs.setBoolPref(UBO_FLAG, true);
      return "removed";
    } catch (e) {
      console.error("PbSecurity: ad blocker migration", e);
      return "error";
    }
  },

  /**
   * The "ask for the primary password when the browser starts" option (pb.lock.atStart). The browser is closed when
   * the password is not entered. If the state of the key token cannot even be read, the browser starts normally
   * (a broken token must not lock the person out of their own profile).
   *
   * @param {object} [opts] tests pass a fake token and a quit function
   * @returns {string} off | no-password | unlocked | ok | closed | token-error
   */
  lockIfNeeded({ token = null, quit = null } = {}) {
    if (!Services.prefs.getBoolPref("pb.lock.atStart", false)) {
      return "off";
    }
    let t;
    try {
      t = token || Cc["@mozilla.org/security/internalkeytoken;1"].createInstance(Ci.nsIPKCS11Token);
      if (!t.hasPassword) {
        return "no-password";
      }
      if (t.isLoggedIn) {
        return "unlocked";
      }
    } catch (e) {
      console.error("PbSecurity: primary password state", e);
      return "token-error";
    }
    try {
      t.login();
      if (t.isLoggedIn) {
        return "ok";
      }
    } catch (e) {
      // cancelled or wrong password too many times
    }
    (quit || (() => Services.startup.quit(Ci.nsIAppStartup.eForceQuit)))();
    return "closed";
  },

  // Adds the shield button to the navigation bar (a new widget goes to its default area once).
  addButton() {
    if (this._button || !this._registered) {
      return;
    }
    this._button = true;
    try {
      const { CustomizableUI } = ChromeUtils.importESModule("moz-src:///browser/components/customizableui/CustomizableUI.sys.mjs");
      CustomizableUI.createWidget({
        id: BUTTON_ID,
        type: "button",
        defaultArea: CustomizableUI.AREA_NAVBAR,
        label: "Центр безопасности",
        tooltiptext: "Центр безопасности",
        onCommand(event) {
          PbSecurity.commands = (PbSecurity.commands || 0) + 1;
          try {
            // Firefox 153 elements have documentGlobal; ownerGlobal is gone (verified in CustomizableWidgets.sys.mjs)
            event.target.documentGlobal.openTrustedLinkIn(ABOUT, "tab");
          } catch (e) {
            PbSecurity.commandError = String(e);
            console.error("PbSecurity: cannot open the page", e);
          }
        },
      });
    } catch (e) {
      console.error("PbSecurity: cannot create the toolbar button", e);
    }
  },
};
