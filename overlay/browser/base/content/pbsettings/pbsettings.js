/* Personal Browser - settings page logic. MIT (own file).
 * Browser access goes through PbHost (pbsecurity-host.js) and the Pb* modules. */
"use strict";

const { PbUpdater } = ChromeUtils.importESModule("resource:///modules/PbUpdater.sys.mjs");
const $ = id => document.getElementById(id);
const el = (tag, className, text) => {
  const node = document.createElement(tag);
  if (className) node.className = className;
  if (text !== undefined) node.textContent = text;
  return node;
};
const browserWindow = () => Services.wm.getMostRecentWindow("navigator:browser");
const openTab = url => browserWindow().openTrustedLinkIn(url, "tab");

// ---------- style ----------
// name, label, short note, and the three colours of the style (window, panel, accent) for the sample
const STYLES = [
  ["graphite", "Графит", "матовый тёмный", "#1d2022", "#23272a", "#3db2a6"],
  ["glass", "Стекло", "тёмный, полупрозрачный", "#16191c", "#1e2326", "#5fd0c4"],
  ["paper", "Бумага", "светлый, с засечками", "#f4f5f7", "#fbfbfc", "#274690"],
  ["blueprint", "Синька", "тёмно-синий чертёж", "#0f2a45", "#11304f", "#7fd6ff"],
  ["candy", "Пастель", "светлая лаванда", "#f1eefc", "#fbfaff", "#6d4fe0"],
  ["contrast", "Контраст", "чёрный и жёлтый", "#000000", "#ffffff", "#ffd400"],
];

function renderStyles() {
  const current = PbHost.get("pb.ui.style") || "graphite";
  const box = $("styles");
  const fragment = document.createDocumentFragment();
  for (const [value, name, note, bg, panel, accent] of STYLES) {
    const label = el("label", "style-choice");
    const input = document.createElement("input");
    input.type = "radio";
    input.name = "style";
    input.value = value;
    input.checked = value == current;
    input.addEventListener("change", () => PbHost.set("pb.ui.style", value));
    const sample = el("span", "style-sample");
    sample.style.background = "linear-gradient(90deg, " + bg + " 0 45%, " + panel + " 45% 75%, " + accent + " 75% 100%)";
    label.append(input, sample, el("span", "style-name", name), el("span", "style-note", note));
    fragment.appendChild(label);
  }
  box.replaceChildren(...[...box.children].filter(n => n.tagName == "LEGEND"), fragment);
}

// ---------- sleeping tabs ----------
const MINUTE_CHOICES = [5, 10, 20, 30, 60, 120, 240];
const minutesLabel = m => (m % 60 == 0 && m >= 60 ? `${m / 60} ч` : `${m} мин`);

function renderSleep() {
  const minutes = PbHost.get("pb.sleep.minutes") ?? 20;
  const on = minutes > 0;
  const remembered = PbHost.get("pb.sleep.minutesWhenOn") ?? 20;
  const shown = on ? minutes : remembered;
  const choices = [...new Set([...MINUTE_CHOICES, shown])].sort((a, b) => a - b);
  $("sleep-on").checked = on;
  $("sleep-pinned").checked = PbHost.get("pb.sleep.pinned") === true;
  const select = $("sleep-minutes");
  select.replaceChildren(...choices.map(m => {
    const option = el("option", "", minutesLabel(m));
    option.value = String(m);
    option.selected = m == shown;
    return option;
  }));
  select.disabled = !on;
  $("sleep-pinned").disabled = !on;
  $("sleep").dataset.off = on ? "false" : "true";
  $("sleep-hint").textContent = on ? `Сейчас: ${minutesLabel(minutes)}.` : "Сейчас выгрузка выключена.";
}

$("sleep-on").addEventListener("change", event => {
  if (event.target.checked) {
    PbHost.set("pb.sleep.minutes", PbHost.get("pb.sleep.minutesWhenOn") ?? 20);
  } else {
    const current = PbHost.get("pb.sleep.minutes") ?? 20;
    if (current > 0) PbHost.set("pb.sleep.minutesWhenOn", current);
    PbHost.set("pb.sleep.minutes", 0);
  }
  renderSleep();
});
$("sleep-minutes").addEventListener("change", event => {
  const value = Number(event.target.value);
  PbHost.set("pb.sleep.minutes", value);
  PbHost.set("pb.sleep.minutesWhenOn", value);
  renderSleep();
});
$("sleep-pinned").addEventListener("change", event => {
  PbHost.set("pb.sleep.pinned", event.target.checked);
});

// ---------- updates ----------
async function renderUpdates() {
  $("update-enabled").checked = PbHost.get("pb.update.enabled") !== false;
  $("update-auto").checked = PbHost.get("pb.update.auto") !== false;
  $("update-quit").checked = PbHost.get("pb.update.installOnQuit") !== false;
  const staged = PbUpdater.stagedTag();
  $("update-line").textContent = staged
    ? `Установлена версия ${PbUpdater.version()}. Загружена и проверена ${staged}.`
    : `Установлена версия ${PbUpdater.version()}.`;
  let canInstall = false;
  try {
    canInstall = staged && (await PbUpdater.installedCopy());
  } catch (e) {
    console.error("installed copy", e);
  }
  $("update-apply").hidden = !canInstall;
}

function status(text, state) {
  const line = $("update-status");
  line.dataset.state = state || "";
  line.textContent = text;
}

$("update-check").addEventListener("click", async event => {
  event.target.disabled = true;
  status("Проверяю…", "working");
  try {
    const result = await PbUpdater.check({ force: true, notify: false });
    if (result.status == "current") status("У вас последняя версия.", "done");
    else if (result.status == "ready") status(`Версия ${result.latest} загружена и проверена. Можно устанавливать.`, "done");
    else if (result.status == "available") status(`Есть версия ${result.latest}. Её нельзя установить автоматически (портативная копия или нет установщика в релизе): скачайте со страницы релиза.`, "done");
    else if (result.status == "error") status(`Не получилось проверить: ${result.error}`, "error");
    else status(`Состояние: ${result.status}.`, "done");
  } catch (e) {
    status(`Не получилось проверить: ${e.message || e}`, "error");
  } finally {
    event.target.disabled = false;
    renderUpdates();
  }
});
$("update-apply").addEventListener("click", async () => {
  status("Запускаю установку. Браузер закроется и откроется снова.", "working");
  try {
    await PbUpdater.apply();
  } catch (e) {
    status(`Не получилось: ${e.message || e}`, "error");
  }
});
for (const [id, key] of [["update-enabled", "pb.update.enabled"], ["update-auto", "pb.update.auto"], ["update-quit", "pb.update.installOnQuit"]]) {
  $(id).addEventListener("change", event => PbHost.set(key, event.target.checked));
}

// ---------- other ----------
$("open-security").addEventListener("click", () => openTab("about:pbsecurity"));
$("open-extensions").addEventListener("click", () => openTab("about:addons"));
$("open-advanced").addEventListener("click", () => openTab("about:preferences"));

function renderSummary() {
  const category = PbHost.get("browser.contentblocking.category");
  const level = category == "standard" ? "обычный" : PbHost.get("privacy.resistFingerprinting") === true ? "максимальный" : "строгий";
  $("security-line").textContent = `Уровень защиты: ${level}. Мастер-пароль: ${PbHost.primaryPasswordSet() === true ? "задан" : "не задан"}. Здесь же настройки приватности, пароли и кнопка «Забыть всё».`;
  $("summary").textContent = "Изменения применяются сразу.";
  try {
    $("profile-line").textContent = `Папка профиля: ${PathUtils.profileDir}`;
  } catch (e) {
    $("profile-line").textContent = "";
  }
}

renderStyles();
renderSleep();
renderUpdates();
renderSummary();
const stopWatching = PbHost.observe(["pb.ui.style", "pb.sleep.minutes", "pb.sleep.pinned", "pb.update.enabled", "pb.update.auto", "pb.update.installOnQuit", "browser.contentblocking.category", "privacy.resistFingerprinting"], () => {
  renderSleep();
  renderUpdates();
  renderSummary();
});
window.addEventListener("pagehide", stopWatching, { once: true });
