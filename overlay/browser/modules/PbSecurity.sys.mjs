/* Personal Browser - security center: registers about:pbsecurity and a toolbar button. MIT (own file).
 * The page itself is chrome://browser/content/pbsecurity/pbsecurity.html (same way about:policies works:
 * ALLOW_SCRIPT | IS_SECURE_CHROME_UI, loaded in the parent process). */

const PAGE = "chrome://browser/content/pbsecurity/pbsecurity.html";
const ABOUT = "about:pbsecurity";
const CLASS_ID = Components.ID("{f3477166-f371-43cd-859a-45000089f57c}");
const CONTRACT = "@mozilla.org/network/protocol/about;1?what=pbsecurity";
const BUTTON_ID = "pb-security-button";

class PbSecurityAbout {
  QueryInterface = ChromeUtils.generateQI(["nsIAboutModule"]);

  getURIFlags() {
    return Ci.nsIAboutModule.ALLOW_SCRIPT | Ci.nsIAboutModule.IS_SECURE_CHROME_UI;
  }

  getChromeURI() {
    return Services.io.newURI(PAGE);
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

const Factory = {
  createInstance(aIID) {
    return new PbSecurityAbout().QueryInterface(aIID);
  },
  QueryInterface: ChromeUtils.generateQI(["nsIFactory"]),
};

export const PbSecurity = {
  _registered: false,
  _button: false,

  // Registers about:pbsecurity. Runs before the first window so a restored tab with this address works.
  init() {
    if (this._registered) {
      return;
    }
    try {
      const registrar = Components.manager.QueryInterface(Ci.nsIComponentRegistrar);
      registrar.registerFactory(CLASS_ID, "Personal Browser security center", CONTRACT, Factory);
      this._registered = true;
    } catch (e) {
      console.error("PbSecurity: cannot register about:pbsecurity", e);
    }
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
