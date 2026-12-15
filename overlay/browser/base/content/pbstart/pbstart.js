/* Personal Browser - start page logic. MIT (own file).
 * Browser access goes through PbHost (pbsecurity-host.js) and Services; the pure helpers are on window.PbStart
 * so the checks of the build can call them. */
"use strict";

const PREF = "pb.start.shortcuts";
const DEFAULTS = [
  ["Википедия", "https://ru.wikipedia.org/"],
  ["YouTube", "https://www.youtube.com/"],
  ["Яндекс", "https://yandex.ru/"],
  ["ВКонтакте", "https://vk.com/"],
  ["GitHub", "https://github.com/"],
  ["Хабр", "https://habr.com/"],
  ["Telegram", "https://web.telegram.org/"],
].map(([title, url]) => ({ title, url }));

// Pictures of popular sites that ship with the browser (the same set the stock new tab page uses): no request to
// any site is made to show them. Other sites get the icon the browser already saved for them, or a letter.
const ART = "chrome://activity-stream/content/data/content/tippytop/";
const art = new Map();

const $ = id => document.getElementById(id);
const browserWindow = () => Services.wm.getMostRecentWindow("navigator:browser");

// Firefox 153 has no Services.search: the search service is a module.
const getSearch = () => ChromeUtils.importESModule("moz-src:///toolkit/components/search/SearchService.sys.mjs").SearchService;

// True when the browser already saved an icon for this site. Without one the page-icon: address would show
// the plain globe, which is nearly invisible on a dark tile, so such tiles keep their letter.
async function hasSavedIcon(url) {
  try {
    const { PlacesUtils } = ChromeUtils.importESModule("resource://gre/modules/PlacesUtils.sys.mjs");
    return !!(await PlacesUtils.favicons.getFaviconForPage(Services.io.newURI(url)));
  } catch (e) {
    return false;
  }
}

function noteSearchError(e) {
  document.documentElement.dataset.searchError = String(e).slice(0, 200);
}

// ---------- pure helpers ----------

// Only web pages and about: pages may be opened from here: the page is privileged, so a typed or stored
// "javascript:" or "data:" address must never reach the loader.
function safeUrl(text) {
  const value = String(text || "").trim();
  if (!value || /\s/.test(value)) {
    return null;
  }
  const hasScheme = /^[a-z][a-z0-9+.-]*:/i.test(value) && !/^[^/]*:\d+(\/|$)/.test(value);
  // local addresses are plain http, everything else https
  const local = /^(localhost|\d{1,3}(\.\d{1,3}){3})(:\d+)?([/?#]|$)/i.test(value);
  const withScheme = hasScheme ? value : (local ? "http://" : "https://") + value;
  try {
    const url = new URL(withScheme);
    if (url.protocol == "http:" || url.protocol == "https:") {
      return /^[^.]+$/.test(url.hostname) && url.hostname != "localhost" ? null : url.href;
    }
    return url.protocol == "about:" ? url.href : null;
  } catch (e) {
    return null;
  }
}

// What a line typed into the search field means: { url } to open, { search } to look for, or null for nothing.
function resolveInput(text) {
  const value = String(text || "").trim();
  if (!value) {
    return null;
  }
  const url = safeUrl(value);
  const looksLikeAddress = /^(about:|https?:\/\/)/i.test(value) || /^(localhost|[^\s/:]+\.[^\s/:]{2,})(:\d+)?([/?#]\S*)?$/i.test(value);
  return url && looksLikeAddress ? { url } : { search: value };
}

function hostOf(url) {
  try {
    return new URL(url).hostname.replace(/^www\./, "");
  } catch (e) {
    return "";
  }
}

function artFor(url) {
  const host = hostOf(url);
  if (!host) {
    return "";
  }
  let base = host;
  try {
    base = Services.eTLD.getBaseDomainFromHost(host);
  } catch (e) {}
  const found = art.get(host) || art.get(base);
  return found ? ART + found : "";
}

async function loadArt() {
  try {
    const list = await (await fetch(ART + "top_sites.json", { credentials: "omit" })).json();
    for (const site of list) {
      // the pictures of Mozilla's own sites show the Firefox logo, which this browser does not use
      if (/mozilla|firefox/i.test(site.image_url)) {
        continue;
      }
      for (const domain of site.domains) {
        art.set(domain, site.image_url);
      }
    }
  } catch (e) {
    console.error("PbStart: no site pictures", e);
  }
}

function labelOf(item) {
  return (item.title && item.title.trim()) || hostOf(item.url) || item.url;
}

function letterOf(item) {
  const source = (labelOf(item).match(/[\p{L}\p{N}]/u) || ["•"])[0];
  return source.toUpperCase();
}

function readShortcuts() {
  try {
    const stored = JSON.parse(PbHost.get(PREF) || "null");
    if (Array.isArray(stored)) {
      return stored.filter(x => x && typeof x.url == "string" && safeUrl(x.url)).map(x => ({ title: String(x.title || ""), url: x.url }));
    }
  } catch (e) {}
  return DEFAULTS.map(x => ({ ...x }));
}

function writeShortcuts(list) {
  PbHost.set(PREF, JSON.stringify(list));
}

// ---------- page ----------

function el(tag, className, text) {
  const node = document.createElement(tag);
  if (className) node.className = className;
  if (text !== undefined) node.textContent = text;
  return node;
}

function makeTile(item, onRemove) {
  const li = el("li");
  const a = el("a", "tile");
  a.href = item.url;
  a.title = item.url;
  const icon = el("span", "icon");
  icon.append(el("span", "letter", letterOf(item)));
  const img = document.createElement("img");
  img.alt = "";
  img.hidden = true;
  const picture = artFor(item.url);
  if (picture) {
    icon.classList.add("art");
  }
  img.addEventListener("load", () => { img.hidden = false; icon.querySelector(".letter").hidden = true; });
  const savedIcon = () => hasSavedIcon(item.url).then(ok => { if (ok) { img.src = "page-icon:" + item.url; } });
  img.addEventListener("error", () => {
    if (icon.classList.contains("art")) {
      icon.classList.remove("art");
      savedIcon();
    }
  });
  if (picture) {
    img.src = picture;
  } else {
    savedIcon();
  }
  icon.append(img);
  a.append(icon, el("span", "label", labelOf(item)));
  a.addEventListener("click", event => {
    event.preventDefault();
    openUrl(item.url);
  });
  li.append(a);
  if (onRemove) {
    const x = el("button", "remove", "×");
    x.type = "button";
    x.setAttribute("aria-label", "Убрать «" + labelOf(item) + "»");
    x.addEventListener("click", () => onRemove(item));
    li.append(x);
  }
  return li;
}

function openUrl(url, postData = null) {
  const win = browserWindow();
  if (win) {
    win.openTrustedLinkIn(url, "current", postData ? { postData } : {});
  }
}

let shortcuts = [];
function renderShortcuts() {
  const box = $("tiles");
  box.replaceChildren(...shortcuts.map(item => makeTile(item, removed => {
    shortcuts = shortcuts.filter(x => x !== removed);
    writeShortcuts(shortcuts);
    renderShortcuts();
    renderOften();
  })));
}

async function renderOften() {
  const section = $("often");
  try {
    const { NewTabUtils } = ChromeUtils.importESModule("resource://gre/modules/NewTabUtils.sys.mjs");
    const links = await NewTabUtils.activityStreamLinks.getTopSites({ numItems: 16, onePerDomain: true });
    const have = new Set(shortcuts.map(x => hostOf(x.url)));
    const fresh = (links || [])
      .filter(l => safeUrl(l.url) && !have.has(hostOf(l.url)))
      .slice(0, 8)
      .map(l => ({ title: l.title || "", url: l.url }));
    $("often-tiles").replaceChildren(...fresh.map(item => makeTile(item)));
    section.hidden = !fresh.length;
  } catch (e) {
    section.hidden = true;
  }
}

function showTime() {
  const now = new Date();
  $("clock").textContent = now.toLocaleTimeString("ru", { hour: "2-digit", minute: "2-digit" });
  $("clock").dateTime = now.toISOString();
  const date = now.toLocaleDateString("ru", { weekday: "long", day: "numeric", month: "long" });
  $("date").textContent = date.charAt(0).toUpperCase() + date.slice(1);
  setTimeout(showTime, 60000 - (Date.now() % 60000) + 50);
}

async function showEngine() {
  try {
    const search = getSearch();
    await search.init();
    const engine = await search.getDefault();
    $("engine").textContent = engine.name;
    $("q").placeholder = "Поиск в " + engine.name + " или адрес";
  } catch (e) {
    noteSearchError(e);
    $("engine").textContent = "";
  }
}

async function submitSearch(text) {
  const what = resolveInput(text);
  if (!what) {
    return "nothing";
  }
  if (what.url) {
    openUrl(what.url);
    return "url:" + what.url;
  }
  try {
    const search = getSearch();
    await search.init();
    const engine = await search.getDefault();
    const submission = engine.getSubmission(what.search);
    openUrl(submission.uri.spec, submission.postData);
    return "search:" + submission.uri.spec;
  } catch (e) {
    console.error("PbStart: search failed", e);
    noteSearchError(e);
    return "error";
  }
}

$("search").addEventListener("submit", event => {
  event.preventDefault();
  submitSearch($("q").value);
});

$("edit").addEventListener("click", () => {
  const on = document.body.dataset.editing != "true";
  document.body.dataset.editing = String(on);
  $("edit").setAttribute("aria-pressed", String(on));
  $("edit").textContent = on ? "Готово" : "Изменить";
  $("add").hidden = !on;
  $("add-error").textContent = "";
  if (on) {
    $("add-url").focus();
  }
});

$("add").addEventListener("submit", event => {
  event.preventDefault();
  const url = safeUrl($("add-url").value);
  if (!url || url.startsWith("about:")) {
    $("add-error").textContent = "Введите адрес сайта, например example.com";
    return;
  }
  shortcuts.push({ title: $("add-title").value.trim(), url });
  writeShortcuts(shortcuts);
  $("add-url").value = "";
  $("add-title").value = "";
  $("add-error").textContent = "";
  renderShortcuts();
  renderOften();
});

$("reset").addEventListener("click", () => {
  PbHost.clear(PREF);
  shortcuts = readShortcuts();
  renderShortcuts();
  renderOften();
});

window.PbStart = { safeUrl, resolveInput, letterOf, labelOf, hostOf, artFor, submitSearch, readShortcuts, DEFAULTS };

showTime();
showEngine();
loadArt().then(() => {
  shortcuts = readShortcuts();
  renderShortcuts();
  renderOften();
  document.documentElement.dataset.ready = "true";
});
