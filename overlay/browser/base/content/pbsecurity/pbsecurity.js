/* Personal Browser - security center page logic. MIT (own file).
 * Talks to the browser only through PbHost (pbsecurity-host.js). */
"use strict";

// ---------- protection levels ----------
// "Strict" is the shipped default: every key below is left at its default value (user value cleared).
// "Standard" is Firefox's own default for the base keys. "Maximum" is Strict plus the extra keys.
const BASE_KEYS = [
  "privacy.trackingprotection.enabled",
  "privacy.trackingprotection.socialtracking.enabled",
  "privacy.trackingprotection.emailtracking.enabled",
  "privacy.annotate_channels.strict_list.enabled",
  "network.http.referer.disallowCrossSiteRelaxingDefault.top_navigation",
  "privacy.query_stripping.enabled",
  "privacy.query_stripping.enabled.pbmode",
  "privacy.fingerprintingProtection",
  "dom.security.https_only_mode",
  "privacy.globalprivacycontrol.enabled",
];
const EXTRA_KEYS = [
  "privacy.resistFingerprinting",
  "media.peerconnection.enabled",
  "network.http.referer.XOriginTrimmingPolicy",
  "geo.enabled",
];
const MAXIMUM_EXTRAS = {
  "privacy.resistFingerprinting": true,
  "media.peerconnection.enabled": false,
  "network.http.referer.XOriginTrimmingPolicy": 2,
  "geo.enabled": false,
};
const CATEGORY_KEY = "browser.contentblocking.category";
const LEVEL_NAMES = { standard: "Обычный", strict: "Строгий", maximum: "Максимальный" };
const LEVEL_TEXT = {
  standard: [
    "Минимум блокировок: сайты работают как обычно, трекеры блокируются только в приватных окнах.",
    "Слежка и отпечатки браузера почти не ограничены, HTTPS не навязывается.",
  ],
  strict: [
    "Блокирует трекеры, метки слежки в адресах и цифровые отпечатки, открывает сайты только по HTTPS и отправляет сигнал GPC.",
    "Редкие сайты могут работать хуже: тогда отключите защиту для этого сайта в адресной строке.",
  ],
  maximum: [
    "Строгий уровень плюс защита от опознавания по характеристикам браузера, без WebRTC и геолокации, источник перехода обрезается до адреса сайта.",
    "Время всегда по UTC, сайты видят светлую тему, не работают видеозвонки в браузере и определение местоположения, часть сайтов выглядит иначе. При первой загрузке сайта Firefox спросит, запрашивать ли страницы на английском языке.",
  ],
};

function expectedValues(level) {
  const expected = {};
  for (const key of [...BASE_KEYS, ...EXTRA_KEYS]) {
    expected[key] = PbHost.getDefault(key);
  }
  if (level == "standard") {
    for (const key of BASE_KEYS) {
      expected[key] = false;
    }
  } else if (level == "maximum") {
    Object.assign(expected, MAXIMUM_EXTRAS);
  }
  return expected;
}

function detectLevel() {
  for (const level of ["maximum", "strict", "standard"]) {
    const expected = expectedValues(level);
    if (Object.keys(expected).every(key => PbHost.get(key) === expected[key])) {
      return level;
    }
  }
  return "custom";
}

function applyLevel(level) {
  const expected = expectedValues(level);
  for (const key of Object.keys(expected)) {
    if (expected[key] === PbHost.getDefault(key)) {
      PbHost.clear(key);
    } else {
      PbHost.set(key, expected[key]);
    }
  }
  // Firefox keeps browser.contentblocking.category in step with the individual protections and, when that pref is
  // written, rewrites them: category "standard" would clear our values back to the shipped (strict) defaults.
  // So Standard is written as "custom" (Firefox leaves the values alone), Strict and Maximum use the default category.
  if (level == "standard") {
    PbHost.set(CATEGORY_KEY, "custom");
  } else {
    PbHost.clear(CATEGORY_KEY);
  }
}

// ---------- state rows ----------
const ON = "Включено";
const OFF = "Выключено";

function pref(key) {
  return PbHost.get(key);
}

const GROUPS = [
  {
    title: "Соединение",
    rows: [
      {
        title: "Только HTTPS",
        why: () => "Сайты без шифрования не открываются без вашего подтверждения.",
        check: () => pref("dom.security.https_only_mode") === true,
      },
      {
        title: "DNS через HTTPS",
        why: on => {
          const host = PbHost.dohHost();
          return on
            ? `Адреса сайтов запрашиваются по шифрованному каналу у ${host || "выбранного провайдера"}, провайдер интернета их не видит.`
            : "Адреса сайтов запрашиваются обычным способом, их видит провайдер интернета.";
        },
        check: () => [2, 3].includes(pref("network.trr.mode")),
      },
      {
        title: "Скрытое имя сайта (ECH)",
        why: () => "Имя сайта прячется в начале соединения. Работает вместе с DNS через HTTPS и на сайтах, которые это поддерживают.",
        check: () => pref("network.dns.echconfig.enabled") === true && [2, 3].includes(pref("network.trr.mode")),
        offLabel: () => (pref("network.dns.echconfig.enabled") === true ? "Нужен DNS через HTTPS" : OFF),
      },
    ],
  },
  {
    title: "Слежка",
    rows: [
      {
        title: "Блокировка трекеров",
        why: () => "Известные трекеры, соцсети и почтовые пиксели не загружаются.",
        check: () => pref("privacy.trackingprotection.enabled") === true,
      },
      {
        title: "Метки слежки в адресах",
        why: () => "Из ссылок убираются параметры вроде utm и fbclid.",
        check: () => pref("privacy.query_stripping.enabled") === true,
      },
      {
        title: "Цифровые отпечатки",
        why: () => "Сайтам труднее опознать вас по шрифтам, экрану и другим характеристикам браузера.",
        check: () => pref("privacy.fingerprintingProtection") === true || pref("privacy.resistFingerprinting") === true,
      },
      {
        title: "Сигнал GPC",
        why: () => "Сайты получают просьбу не продавать и не передавать ваши данные.",
        check: () => pref("privacy.globalprivacycontrol.enabled") === true,
      },
      {
        title: "Адрес в WebRTC",
        why: () => "Видеозвонки не раскрывают ваши локальные адреса сети.",
        check: () => pref("media.peerconnection.ice.default_address_only") === true || pref("media.peerconnection.enabled") === false,
      },
    ],
  },
  {
    title: "Доступ и данные",
    rows: [
      {
        title: "Тихие запросы разрешений",
        why: () => "Сайты не могут показать запрос на уведомления, пока вы сами не нажали на странице.",
        check: () => pref("permissions.desktop-notification.postPrompt.enabled") === true,
      },
      {
        title: "Мастер-пароль",
        why: on => (on ? "Сохранённые пароли зашифрованы мастер-паролем." : "Сохранённые пароли доступны любому, кто откроет профиль. Мастер-пароль закрывает их."),
        check: () => PbHost.primaryPasswordSet() === true,
        action: on => ({
          label: on ? "Изменить…" : "Задать…",
          run: () => {
            document.getElementById("master").scrollIntoView();
            document.getElementById(PbHost.primaryPasswordSet() ? "master-old" : "master-new").focus();
          },
        }),
      },
      {
        title: "Отправка данных об использовании",
        why: () => "Браузер не отправляет данные об использовании.",
        check: () => pref("datareporting.healthreport.uploadEnabled") === false,
      },
    ],
  },
  {
    title: "Обновления и расширения",
    rows: [
      {
        title: "Проверка новых версий",
        why: () => "Браузер сам проверяет новые версии, скачивает установщик, сверяет его сумму и ставит по вашему согласию (настройки обновлений на странице настроек).",
        // the pref has no default; the updater treats a missing value as on
        check: () => pref("pb.update.enabled") !== false,
      },
      {
        title: "Расширения",
        info: true,
      },
    ],
  },
];

function el(tag, className, text) {
  const node = document.createElement(tag);
  if (className) {
    node.className = className;
  }
  if (text !== undefined) {
    node.textContent = text;
  }
  return node;
}

async function renderState() {
  const groupsEl = document.getElementById("groups");
  const fragment = document.createDocumentFragment();
  let on = 0;
  let total = 0;
  for (const group of GROUPS) {
    const section = el("div", "group");
    section.appendChild(el("h3", "", group.title));
    const list = el("ul", "rows");
    for (const row of group.rows) {
      const item = el("li", "row");
      const textBox = el("div");
      textBox.appendChild(el("div", "row-title", row.title));
      const stateBox = el("div", "row-state");
      if (row.info) {
        let names = [];
        try {
          names = await PbHost.extensionNames();
        } catch (e) {
          console.error("extension names", e);
        }
        item.dataset.state = "info";
        item.dataset.row = "extensions";
        textBox.appendChild(el("p", "row-why", names.length ? names.join(", ") : "Расширения не установлены."));
        stateBox.textContent = String(names.length);
      } else {
        const isOn = !!row.check();
        total++;
        if (isOn) {
          on++;
        }
        item.dataset.state = isOn ? "on" : "off";
        item.dataset.row = row.title;
        textBox.appendChild(el("p", "row-why", row.why(isOn)));
        stateBox.textContent = isOn ? ON : row.offLabel ? row.offLabel() : OFF;
        if (row.action) {
          const spec = row.action(isOn);
          const button = el("button", "", spec.label);
          button.type = "button";
          button.addEventListener("click", spec.run);
          stateBox.appendChild(button);
        }
      }
      item.append(el("span", "dot"), textBox, stateBox);
      list.appendChild(item);
    }
    section.appendChild(list);
    fragment.appendChild(section);
  }
  groupsEl.replaceChildren(fragment);
  return { on, total };
}

async function render() {
  const level = detectLevel();
  for (const input of document.querySelectorAll("#levels input")) {
    input.checked = input.value == level;
  }
  const text = LEVEL_TEXT[level];
  document.getElementById("level-text").textContent = text ? text[0] : "Настройки защиты изменены вручную, они не совпадают ни с одним уровнем. Выберите уровень, чтобы вернуть набор настроек.";
  document.getElementById("level-cost").textContent = text ? text[1] : "";
  const { on, total } = await renderState();
  const name = level == "custom" ? "свой набор" : `«${LEVEL_NAMES[level]}»`;
  document.getElementById("verdict").textContent = `Уровень: ${name}. Включено ${on} из ${total} защит.`;
  document.body.dataset.level = level;
  document.body.dataset.on = String(on);
  document.body.dataset.total = String(total);
}

// ---------- other protection settings (Firefox's privacy preferences, in one place) ----------
// block: the permission is blocked without asking (value 2); the pref default means "ask".
const boolRow = (title, why, key) => ({ title, why, read: () => PbHost.get(key) === true, write: v => PbHost.set(key, v) });
const blockRow = (title, why, keys, blockValue = 2) => ({
  title, why,
  read: () => keys.every(k => PbHost.get(k) === blockValue),
  write: v => keys.forEach(k => (v ? PbHost.set(k, blockValue) : PbHost.clear(k))),
});
const MORE = [
  boolRow("Предлагать сохранять пароли", "Браузер спрашивает, сохранить ли пароль, который вы ввели на сайте.", "signon.rememberSignons"),
  boolRow("Автозаполнение адресов", "Подставляет сохранённые адреса в формы.", "extensions.formautofill.addresses.enabled"),
  boolRow("Автозаполнение банковских карт", "Подставляет сохранённые карты в формы оплаты.", "extensions.formautofill.creditCards.enabled"),
  boolRow("Блокировать всплывающие окна", "Сайты не открывают новые окна без вашего действия.", "dom.disable_open_during_load"),
  boolRow("Просить сайты не отслеживать", "Отправляет заголовок «Не отслеживать». Многие сайты его игнорируют.", "privacy.donottrackheader.enabled"),
  blockRow("Не спрашивать про уведомления", "Запросы на уведомления блокируются молча.", ["permissions.default.desktop-notification"]),
  blockRow("Не спрашивать про местоположение", "Запросы на геолокацию блокируются молча.", ["permissions.default.geo"]),
  blockRow("Не спрашивать про камеру и микрофон", "Запросы на камеру и микрофон блокируются молча. Видеозвонки перестанут работать, пока не включите.", ["permissions.default.camera", "permissions.default.microphone"]),
  blockRow("Блокировать автозапуск звука и видео", "Страницы не начинают воспроизведение сами, пока вы не нажмёте.", ["media.autoplay.default"], 5),
];

function renderMore() {
  const box = document.getElementById("more-list");
  const fragment = document.createDocumentFragment();
  for (const row of MORE) {
    const label = el("label", "trow");
    const text = el("span", "trow-text");
    text.append(el("span", "row-title", row.title), el("span", "row-why", row.why));
    const input = document.createElement("input");
    input.type = "checkbox";
    input.checked = !!row.read();
    input.dataset.row = row.title;
    input.addEventListener("change", () => {
      row.write(input.checked);
      render();
    });
    label.append(text, input);
    fragment.appendChild(label);
  }
  box.replaceChildren(fragment);
}

// ---------- primary (master) password ----------
function setupMaster() {
  const $ = id => document.getElementById(id);
  const status = $("master-status");
  const say = (text, state) => {
    status.dataset.state = state || "";
    status.textContent = text;
  };
  function renderMaster() {
    const set = PbHost.primaryPasswordSet() === true;
    $("master-text").textContent = set
      ? "Мастер-пароль задан: сохранённые пароли зашифрованы."
      : "Мастер-пароль не задан: сохранённые пароли доступны любому, кто откроет профиль.";
    $("master-old-row").hidden = !set;
    $("master-remove").hidden = !set;
    $("master-set").textContent = set ? "Сменить пароль" : "Задать пароль";
    $("master-lock").disabled = !set;
    $("master-lock").checked = set && PbHost.get("pb.lock.atStart") === true;
    $("master-lock-row").dataset.disabled = set ? "" : "true";
  }
  $("master-form").addEventListener("submit", event => {
    event.preventDefault();
    const set = PbHost.primaryPasswordSet() === true;
    const pw = $("master-new").value;
    if (pw.length < 6) {
      return say("Пароль слишком короткий: нужно не меньше 6 символов.", "error");
    }
    if (pw !== $("master-new2").value) {
      return say("Пароли не совпадают.", "error");
    }
    const result = PbHost.changePrimaryPassword(set ? $("master-old").value : "", pw);
    if (result == "ok") {
      say(set ? "Пароль изменён." : "Пароль задан. Сохранённые пароли теперь зашифрованы.", "done");
      for (const id of ["master-old", "master-new", "master-new2"]) {
        $(id).value = "";
      }
    } else {
      say(result == "bad-password" ? "Текущий пароль неверный." : "Не получилось изменить пароль.", "error");
    }
    renderMaster();
    render();
  });
  $("master-remove").addEventListener("click", () => {
    const result = PbHost.changePrimaryPassword($("master-old").value, "");
    if (result == "ok") {
      PbHost.clear("pb.lock.atStart");
      say("Пароль убран. Сохранённые пароли больше не защищены.", "done");
      $("master-old").value = "";
    } else {
      say(result == "bad-password" ? "Введите текущий пароль и нажмите ещё раз." : "Не получилось убрать пароль.", "error");
    }
    renderMaster();
    render();
  });
  $("master-lock").addEventListener("change", event => {
    PbHost.set("pb.lock.atStart", event.target.checked);
    say(event.target.checked ? "При следующем запуске браузер спросит пароль." : "Пароль при запуске спрашиваться не будет.", "done");
  });
  renderMaster();
}

// ---------- forget everything ----------
const RANGE_TEXT = { hour: "за последний час", day: "за сутки", all: "за всё время" };
const ITEM_TEXT = {
  cookiesAndStorage: "куки и данные сайтов",
  browsingHistoryAndDownloads: "история и загрузки",
  cache: "кэш",
  formdata: "данные форм",
};

function setupForget() {
  const button = document.getElementById("forget-button");
  const cancel = document.getElementById("forget-cancel");
  const status = document.getElementById("forget-status");
  const selectedRange = () => document.querySelector("#range input:checked").value;
  const selectedItems = () => [...document.querySelectorAll("#items input:checked")].map(i => i.value);
  let timer = null;

  function reset() {
    clearTimeout(timer);
    delete button.dataset.confirm;
    button.textContent = "Забыть";
    cancel.hidden = true;
  }

  cancel.addEventListener("click", () => {
    reset();
    status.textContent = "";
  });
  for (const input of document.querySelectorAll("#range input, #items input")) {
    input.addEventListener("change", reset);
  }

  button.addEventListener("click", async () => {
    const items = selectedItems();
    if (!items.length) {
      status.textContent = "Выберите, что удалить.";
      return;
    }
    const range = selectedRange();
    if (!button.dataset.confirm) {
      button.dataset.confirm = "1";
      button.textContent = `Подтвердить: забыть ${RANGE_TEXT[range]}`;
      cancel.hidden = false;
      status.textContent = "";
      timer = setTimeout(reset, 10000);
      return;
    }
    reset();
    button.disabled = true;
    status.dataset.state = "working";
    status.textContent = "Удаляю…";
    try {
      await PbHost.forget(items, range);
      status.dataset.state = "done";
      status.textContent = `Готово. Удалено ${RANGE_TEXT[range]}: ${items.map(i => ITEM_TEXT[i]).join(", ")}.`;
    } catch (e) {
      console.error("forget", e);
      status.dataset.state = "error";
      status.textContent = `Не получилось удалить: ${e.message || e}`;
    } finally {
      button.disabled = false;
    }
  });
}

// ---------- start ----------
document.querySelectorAll("#levels input").forEach(input => {
  input.addEventListener("change", () => {
    applyLevel(input.value);
    render();
  });
});
setupForget();
setupMaster();
renderMore();
render();

const MORE_KEYS = ["signon.rememberSignons", "extensions.formautofill.addresses.enabled", "extensions.formautofill.creditCards.enabled", "dom.disable_open_during_load", "privacy.donottrackheader.enabled", "permissions.default.desktop-notification", "permissions.default.geo", "permissions.default.camera", "permissions.default.microphone", "media.autoplay.default"];
const stopWatching = PbHost.observe([...BASE_KEYS, ...EXTRA_KEYS, "network.trr.mode", "pb.update.enabled", "datareporting.healthreport.uploadEnabled", ...MORE_KEYS], () => {
  render();
  renderMore();
});
window.addEventListener("pagehide", stopWatching, { once: true });
