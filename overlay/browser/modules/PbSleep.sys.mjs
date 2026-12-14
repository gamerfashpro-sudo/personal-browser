/* Personal Browser - sleeping tabs. MIT (own file).
 *
 * Every few minutes tabs that were not used for a while are unloaded (their page is freed from memory, the tab stays
 * in the list and reloads when you open it). The choice of which tabs may sleep is Firefox's own TabUnloader logic:
 * it never touches the selected tab, tabs with sound or video, picture-in-picture, calls (WebRTC), private windows
 * or tabs the page itself marked as not discardable. On top of that still loading tabs and, unless allowed, pinned tabs are skipped here.
 *
 * Settings (page about:pbsettings or about:config): pb.sleep.minutes (default 20, 0 = off); pb.sleep.pinned (default false:
 * pinned tabs never sleep); pb.sleep.checkSeconds (how often to look, default 300,
 * at least 10; the memory measurement lowers it).
 */

import { setTimeout } from "resource://gre/modules/Timer.sys.mjs";

const lazy = {};
ChromeUtils.defineESModuleGetters(lazy, {
  TabUnloader: "moz-src:///browser/components/tabbrowser/TabUnloader.sys.mjs",
});

const P = "pb.sleep.";

export const PbSleep = {
  _started: false,
  _busy: false,
  // Counters, read by the CI check.
  sweeps: 0,
  totalSlept: 0,
  lastError: "",

  minutes() {
    return Services.prefs.getIntPref(P + "minutes", 20);
  },

  // Pinned tabs sleep only when the person allowed it in the settings.
  sleepPinned() {
    return Services.prefs.getBoolPref(P + "pinned", false);
  },

  checkMs() {
    return Math.max(10, Services.prefs.getIntPref(P + "checkSeconds", 300)) * 1000;
  },

  /**
   * Unload every tab that was not used for `minInactiveMs` and that Firefox allows to discard.
   *
   * @param {object} [opts]
   * @param {number} [opts.minInactiveMs] override of the idle time (the CI check passes a small value)
   * @returns {Promise<{slept: number, candidates: number}>}
   */
  async sweep({ minInactiveMs } = {}) {
    if (this._busy) {
      return { slept: 0, candidates: 0, busy: true };
    }
    this._busy = true;
    let slept = 0;
    let candidates = 0;
    try {
      let idle = minInactiveMs ?? this.minutes() * 60 * 1000;
      let tabs = await lazy.TabUnloader.getSortedTabs(idle);
      for (let info of tabs) {
        if (!lazy.TabUnloader.isDiscardable(info)) {
          // Sorted by weight: everything after the first protected tab is protected as well.
          break;
        }
        let tab = info.tab;
        if ((tab.pinned && !this.sleepPinned()) || tab.hasAttribute("busy") || tab.hasAttribute("pending")) {
          continue;
        }
        candidates++;
        // Save the tab's state first so it comes back exactly as it was (scroll, form fields).
        await info.gBrowser.prepareDiscardBrowser(tab);
        // Not forced: Firefox refuses if the page has an unload prompt or an open dialog.
        if (info.gBrowser.discardBrowser(tab)) {
          slept++;
        }
      }
    } catch (e) {
      this.lastError = String(e);
      console.error("PbSleep:", e);
    } finally {
      this._busy = false;
    }
    this.sweeps++;
    this.totalSlept += slept;
    return { slept, candidates };
  },

  init() {
    if (this._started) {
      return;
    }
    this._started = true;
    let tick = async () => {
      if (this.minutes() > 0) {
        await this.sweep();
      }
      setTimeout(tick, this.checkMs());
    };
    setTimeout(tick, this.checkMs());
  },
};
