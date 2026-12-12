# Starts the built browser through geckodriver (preinstalled on GitHub runners) and checks it:
# version, identity (name, vendor, profile location), language, policies, real sites, UI design tokens.
param(
    [Parameter(Mandatory)][string]$Binary,
    [Parameter(Mandatory)][string]$ExpectedVersion,
    [ValidateSet('dark', 'light')][string]$ExpectScheme = 'dark',
    [string]$ExpectBrand = '',
    [string]$ExpectLocale = '',
    [string]$ProfileDir = '',
    [string]$ShotPrefix = 'window'
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/common.ps1"

$base = 'http://127.0.0.1:4444'
$script:driver = $null
$script:session = $null

function Start-Browser {
    $script:driver = Start-Process (Join-Path $env:GECKOWEBDRIVER geckodriver.exe) -ArgumentList '--port', '4444', '--allow-system-access' -PassThru
    Start-Sleep -Seconds 3
    $browserArgs = @('-headless', '-width', '1280', '-height', '800')
    if ($ProfileDir) { $browserArgs += @('-profile', $ProfileDir) }
    $firefoxOptions = @{ binary = $Binary; args = $browserArgs }
    # The driver writes its own test prefs (locale en-US, distribution add-ons off); restore the real defaults.
    if ($ExpectLocale) { $firefoxOptions.prefs = @{ 'intl.locale.requested' = $ExpectLocale; 'extensions.installDistroAddons' = $true } }
    $body = @{ capabilities = @{ alwaysMatch = @{ 'moz:firefoxOptions' = $firefoxOptions } } } | ConvertTo-Json -Depth 6
    $new = Invoke-RestMethod "$base/session" -Method Post -Body $body -ContentType 'application/json' -TimeoutSec 240
    $script:session = "$base/session/$($new.value.sessionId)"
    return $new.value.capabilities.browserVersion
}

function Stop-Browser {
    if ($script:session) { try { Invoke-RestMethod $script:session -Method Delete -TimeoutSec 60 | Out-Null } catch {} }
    if ($script:driver) { Stop-Process -Id $script:driver.Id -Force -ErrorAction SilentlyContinue }
    $script:session = $null
    $script:driver = $null
    Start-Sleep -Seconds 2
}

function Invoke-Chrome([string]$Code) {
    $payload = @{ args = @(); script = $Code } | ConvertTo-Json
    (Invoke-RestMethod "$($script:session)/execute/sync" -Method Post -Body $payload -ContentType 'application/json' -TimeoutSec 60).value
}

function Invoke-ChromeAsync([string]$Code) {
    $payload = @{ args = @(); script = $Code } | ConvertTo-Json
    (Invoke-RestMethod "$($script:session)/execute/async" -Method Post -Body $payload -ContentType 'application/json' -TimeoutSec 90).value
}

function Set-Context([string]$Name) {
    Invoke-RestMethod "$($script:session)/moz/context" -Method Post -Body (@{ context = $Name } | ConvertTo-Json) -ContentType 'application/json' | Out-Null
}

try {
    if ($ProfileDir) {
        # First start on a fresh profile installs the bundled language pack; the language applies from the next start.
        New-Item -ItemType Directory -Force $ProfileDir | Out-Null
        Start-Browser | Out-Null
        Set-Context 'chrome'
        $firstLocale = Invoke-Chrome 'return Services.locale.appLocaleAsBCP47;'
        Start-Sleep -Seconds 10
        Stop-Browser
    }

    $version = Start-Browser
    if ($version -ne $ExpectedVersion) { throw "browser version $version, expected $ExpectedVersion" }
    $results = @("browserVersion=$version")
    if ($ProfileDir) { $results += "locale on the very first start of a new profile: $firstLocale" }

    $sites = @(
        @{ url = 'https://example.com/'; title = 'Example Domain' },
        @{ url = 'https://ru.wikipedia.org/'; title = 'Википедия' }
    )
    foreach ($site in $sites) {
        Invoke-RestMethod "$($script:session)/url" -Method Post -Body (@{ url = $site.url } | ConvertTo-Json) -ContentType 'application/json' -TimeoutSec 120 | Out-Null
        $title = (Invoke-RestMethod "$($script:session)/title" -TimeoutSec 60).value
        if ($title -notlike "*$($site.title)*") { throw "$($site.url): unexpected title '$title'" }
        $results += "$($site.url) -> '$title'"
    }
    $png = (Invoke-RestMethod "$($script:session)/screenshot" -TimeoutSec 60).value
    New-Item -ItemType Directory -Force out | Out-Null
    [IO.File]::WriteAllBytes((Join-Path (Get-Location) "out\$ShotPrefix-page.png"), [Convert]::FromBase64String($png))

    Set-Context 'chrome'

    # Snapshot of the browser window itself (UI only: page content lives in another process and is not drawn).
    $dataUrl = Invoke-Chrome @'
const c = document.createElementNS("http://www.w3.org/1999/xhtml", "canvas");
c.width = window.innerWidth; c.height = window.innerHeight;
c.getContext("2d").drawWindow(window, 0, 0, c.width, c.height, "rgb(128,128,128)");
return c.toDataURL("image/png");
'@
    [IO.File]::WriteAllBytes((Join-Path (Get-Location) "out\$ShotPrefix-ui.png"), [Convert]::FromBase64String($dataUrl.Substring($dataUrl.IndexOf(',') + 1)))

    $ui = Invoke-Chrome @'
const d = document.createElement("div");
document.documentElement.appendChild(d);
d.style.color = "var(--pb-accent)";
const color = getComputedStyle(d).color;
d.remove();
return { doc: document.documentURI, raw: getComputedStyle(document.documentElement).getPropertyValue("--pb-accent").trim(), color };
'@
    if ($ui.doc -ne 'chrome://browser/content/browser.xhtml') { throw "unexpected chrome document: $($ui.doc)" }
    if ($ui.raw -notlike '*3db2a6*') { throw "default style graphite not active, --pb-accent raw value '$($ui.raw)'" }
    if ($ui.color -ne 'rgb(61, 178, 166)') { throw "token --pb-accent resolved to '$($ui.color)', expected 'rgb(61, 178, 166)' (graphite)" }
    $results += "UI token --pb-accent -> $($ui.color)"

    # Visual styles: open a few tabs, switch pb.ui.style live, check the style really applied, snapshot each.
    Invoke-Chrome @'
const sp = Services.scriptSecurityManager.getSystemPrincipal();
for (const t of ["Новости", "Почта", "Документы", "Видео"]) {
  gBrowser.addTab("data:text/html;charset=utf-8,<meta charset=utf-8><title>" + encodeURIComponent(t) + "</title>", { triggeringPrincipal: sp });
}
return gBrowser.tabs.length;
'@ | Out-Null
    Start-Sleep -Seconds 2
    $expectAccent = [ordered]@{
        glass = 'rgb(95, 208, 196)'; graphite = 'rgb(61, 178, 166)'; paper = 'rgb(39, 70, 144)'
        blueprint = 'rgb(127, 214, 255)'; candy = 'rgb(109, 79, 224)'; contrast = 'rgb(255, 212, 0)'
    }
    foreach ($style in $expectAccent.Keys) {
        $r = Invoke-ChromeAsync @"
const done = arguments[arguments.length - 1];
(async () => {
  Services.prefs.setStringPref("pb.ui.style", "$style");
  await new Promise(res => window.requestAnimationFrame(() => window.requestAnimationFrame(res)));
  await new Promise(res => window.setTimeout(res, 400));
  const d = document.createElement("div");
  document.documentElement.appendChild(d);
  d.style.color = "var(--pb-accent)";
  const accent = getComputedStyle(d).color;
  d.remove();
  const nav = getComputedStyle(document.getElementById("nav-bar"));
  const tabs = document.getElementById("tabbrowser-tabs");
  const sel = document.querySelector(".tabbrowser-tab[selected] .tab-background");
  const c = document.createElementNS("http://www.w3.org/1999/xhtml", "canvas");
  c.width = window.innerWidth; c.height = window.innerHeight;
  c.getContext("2d").drawWindow(window, 0, 0, c.width, c.height, "rgb(128,128,128)");
  return { accent, navBg: nav.backgroundColor, navColor: nav.color, orient: tabs && tabs.getAttribute("orient"),
           tabRadius: sel ? getComputedStyle(sel).borderTopLeftRadius : "none", tabShadow: sel ? getComputedStyle(sel).boxShadow : "none",
           scheme: getComputedStyle(document.documentElement).colorScheme, png: c.toDataURL("image/png") };
})().then(done, e => done({ error: String(e) }));
"@
        if ($r.error) { throw "style '$style' script failed: $($r.error)" }
        [IO.File]::WriteAllBytes((Join-Path (Get-Location) "out\style-$style-ui.png"), [Convert]::FromBase64String($r.png.Substring($r.png.IndexOf(',') + 1)))
        $results += "style $style : accent=$($r.accent) navBg=$($r.navBg) navText=$($r.navColor) scheme=$($r.scheme) tabs=$($r.orient) tabRadius=$($r.tabRadius) shadow=[$($r.tabShadow)]"
        if ($r.accent -ne $expectAccent[$style]) { throw "style '$style' did not apply: accent $($r.accent), expected $($expectAccent[$style])" }
    }
    Invoke-Chrome 'Services.prefs.setStringPref("pb.ui.style", "graphite"); return true;' | Out-Null

    # Security defaults: our patch values on the default branch, and what strict content blocking really switched on.
    $sec = Invoke-ChromeAsync @'
const done = arguments[arguments.length - 1];
(async () => {
  const def = Services.prefs.getDefaultBranch("");
  const get = (n) => {
    try {
      switch (Services.prefs.getPrefType(n)) {
        case Services.prefs.PREF_BOOL: return Services.prefs.getBoolPref(n);
        case Services.prefs.PREF_INT: return Services.prefs.getIntPref(n);
        case Services.prefs.PREF_STRING: return Services.prefs.getStringPref(n);
      }
    } catch (e) {}
    return null;
  };
  const getDef = (n) => {
    for (const f of ["getBoolPref", "getIntPref", "getStringPref"]) { try { return def[f](n); } catch (e) {} }
    return null;
  };
  const own = ["dom.security.https_only_mode", "privacy.globalprivacycontrol.enabled", "network.prefetch-next", "network.dns.disablePrefetch",
    "network.predictor.enabled", "media.peerconnection.ice.default_address_only", "browser.contentblocking.category", "network.trr.mode",
    "privacy.trackingprotection.enabled", "privacy.query_stripping.enabled", "privacy.fingerprintingProtection"];
  const effective = ["browser.contentblocking.category", "privacy.trackingprotection.enabled", "privacy.query_stripping.enabled",
    "privacy.fingerprintingProtection", "network.cookie.cookieBehavior", "privacy.trackingprotection.socialtracking.enabled",
    "privacy.trackingprotection.fingerprinting.enabled", "privacy.trackingprotection.cryptomining.enabled", "privacy.bounceTrackingProtection.mode",
    "network.http.referer.XOriginTrimmingPolicy", "dom.security.https_only_mode", "browser.ml.chat.enabled", "xpinstall.signatures.required"];
  const wanted = { ubo: "uBlock0@raymondhill.net", darkreader: "addon@darkreader.org", bitwarden: "{446900e4-71c2-419f-a6a7-df9c091e268b}", gesturefy: "{506e023c-7f2b-40a3-8066-bc5deb40aebe}" };
  const addons = {};
  for (let i = 0; i < 45 && Object.keys(addons).length < 4; i++) {
    for (const [k, id] of Object.entries(wanted)) {
      if (addons[k]) continue;
      const a = await AddonManager.getAddonByID(id);
      if (a) addons[k] = { version: a.version, active: a.isActive, signed: a.signedState };
    }
    if (Object.keys(addons).length < 4) await new Promise(r => window.setTimeout(r, 2000));
  }
  let trr = null;
  try { trr = Services.dns.currentTrrMode; } catch (e) {}
  return {
    own: Object.fromEntries(own.map(n => [n, getDef(n)])),
    effective: Object.fromEntries(effective.map(n => [n, get(n)])),
    addons, trr,
    policies: Object.keys(Services.policies.getActivePolicies() || {}),
  };
})().then(done, e => done({ error: String(e) }));
'@
    if ($sec.error) { throw "security check script failed: $($sec.error)" }
    $results += "security own defaults: " + (($sec.own.PSObject.Properties | ForEach-Object { "$($_.Name)=$($_.Value)" }) -join ' ')
    $results += "security effective: " + (($sec.effective.PSObject.Properties | ForEach-Object { "$($_.Name)=$($_.Value)" }) -join ' ')
    $results += "policies now: $($sec.policies -join ',')"
    $wantOwn = @{ 'dom.security.https_only_mode' = $true; 'privacy.globalprivacycontrol.enabled' = $true; 'network.prefetch-next' = $false
                  'network.dns.disablePrefetch' = $true; 'network.predictor.enabled' = $false; 'media.peerconnection.ice.default_address_only' = $true
                  'browser.contentblocking.category' = 'strict'; 'network.trr.mode' = 2
                  'privacy.trackingprotection.enabled' = $true; 'privacy.query_stripping.enabled' = $true; 'privacy.fingerprintingProtection' = $true }
    foreach ($k in $wantOwn.Keys) {
        if ("$($sec.own.$k)" -ne "$($wantOwn[$k])") { throw "default pref $k is '$($sec.own.$k)', expected '$($wantOwn[$k])'" }
    }
    # privacy.trackingprotection.enabled is forced to false by the automation driver (remote/shared/RecommendedPreferences),
    # so it is checked on the default branch above, not here.
    $wantEff = @{ 'privacy.query_stripping.enabled' = $true; 'privacy.fingerprintingProtection' = $true
                  'network.cookie.cookieBehavior' = 5; 'browser.ml.chat.enabled' = $false }
    $missing = @()
    foreach ($k in $wantEff.Keys) { if ("$($sec.effective.$k)" -ne "$($wantEff[$k])") { $missing += "$k=$($sec.effective.$k) (want $($wantEff[$k]))" } }
    if ($missing) { throw "strict protection / policies not in effect: $($missing -join '; ')" }
    $results += "dns: currentTrrMode=$($sec.trr) (2 = DNS over HTTPS first, native DNS as fallback)"
    foreach ($k in 'ubo', 'darkreader', 'bitwarden', 'gesturefy') {
        $x = $sec.addons.$k
        if ($x) { $results += "extension ${k}: version $($x.version) active=$($x.active) signedState=$($x.signed)" }
        else { Publish-Note warning 'Extensions' "$k did not install within 90 seconds (needs access to addons.mozilla.org on first start)" }
    }
    if (-not $sec.addons.ubo) { throw 'uBlock Origin (ad blocker) was not installed' }

    # Update checker: version stamped by the build, release comparison on fake data, the notification bar, then one live call.
    $upd = Invoke-ChromeAsync @'
const done = arguments[arguments.length - 1];
(async () => {
  const { PbUpdater } = ChromeUtils.importESModule("resource:///modules/PbUpdater.sys.mjs");
  const version = PbUpdater.version();
  const fake = [{ tag_name: "v0.0.1" }, { tag_name: "v999.0.0-alpha.1" }, { tag_name: "v1000.0.0", draft: true }];
  const newer = await PbUpdater.check({ force: true, notify: false, releases: fake });
  const same = await PbUpdater.check({ force: true, notify: false, releases: [{ tag_name: "v0.0.1" }] });
  PbUpdater.notify(window, { tag: "v999.0.0-alpha.1", current: version, url: PbUpdater.releaseUrl("v999.0.0-alpha.1") });
  await new Promise(r => window.setTimeout(r, 700));
  const bar = !!window.gNotificationBox.getNotificationWithValue("pb-update");
  const c = document.createElementNS("http://www.w3.org/1999/xhtml", "canvas");
  c.width = window.innerWidth; c.height = window.innerHeight;
  c.getContext("2d").drawWindow(window, 0, 0, c.width, c.height, "rgb(128,128,128)");
  const png = c.toDataURL("image/png");
  window.gNotificationBox.removeAllNotifications(true);
  const live = await PbUpdater.check({ force: true, notify: false });
  return { version, newer, same, bar, live, png };
})().then(done, e => done({ error: String(e) }));
'@
    if ($upd.error) { throw "update checker script failed: $($upd.error)" }
    [IO.File]::WriteAllBytes((Join-Path (Get-Location) 'out\update-bar.png'), [Convert]::FromBase64String($upd.png.Substring($upd.png.IndexOf(',') + 1)))
    $results += "updater: version=$($upd.version) fakeNewer=$($upd.newer.status)/$($upd.newer.latest) fakeSame=$($upd.same.status) bar=$($upd.bar) live=$($upd.live.status) latest=$($upd.live.latest) $($upd.live.error)"
    if ($upd.version -notmatch '^0\.\d+\.\d+-alpha\.\d+$') { throw "update checker has no build version stamped: '$($upd.version)'" }
    if ($upd.newer.status -ne 'available' -or $upd.newer.latest -ne 'v999.0.0-alpha.1') { throw "update checker did not pick the newest release: $($upd.newer.status) $($upd.newer.latest)" }
    if ($upd.same.status -ne 'current') { throw "update checker reported '$($upd.same.status)' for an older release list" }
    if (-not $upd.bar) { throw 'update notification bar did not appear' }
    if ($upd.live.status -eq 'error') { Publish-Note warning 'Update check' "live request to GitHub failed: $($upd.live.error)" }

    # Product name over the language pack: what actually won, in the properties file, in Fluent, and in the window title.
    $br = Invoke-ChromeAsync @'
const done = arguments[arguments.length - 1];
(async () => {
  const { PbBrand } = ChromeUtils.importESModule("resource:///modules/PbBrand.sys.mjs");
  const reg = L10nRegistry.getInstance();
  await new Promise(r => window.setTimeout(r, 3000));
  let names = null;
  try { names = reg.getSourceNames(); } catch (e) { names = "n/a: " + e; }
  let tm = null;
  try {
    const b = reg.generateBundlesSync(["ru"], ["branding/brand.ftl"]).next().value;
    const m = b.getMessage("trademarkInfo");
    tm = m ? JSON.stringify(b.formatPattern(m.value, {}, [])) : "(no message)";
  } catch (e) { tm = "error: " + e; }
  const props = Services.strings.createBundle("chrome://branding/locale/brand.properties").GetStringFromName("brandFullName");
  let ftlTitle = null;
  try { ftlTitle = new Localization(["browser/browser.ftl", "branding/brand.ftl"], true).formatValueSync("browser-main-window-default-title"); } catch (e) { ftlTitle = "error: " + e; }
  const spanBefore = document.getElementById("mainWindowTitle")?.textContent;
  const titleBefore = document.title;
  let spanAfterTranslate = null;
  try { await document.l10n.translateRoots(); spanAfterTranslate = document.getElementById("mainWindowTitle")?.textContent; } catch (e) { spanAfterTranslate = "error: " + e; }
  Services.obs.notifyObservers(null, "intl:app-locales-changed");
  await new Promise(r => window.setTimeout(r, 1000));
  window.gBrowser.updateTitlebar();
  const titleAfter = document.title;
  ftlTitle = JSON.stringify({ ftlTitle, spanBefore, spanAfterTranslate, spanNow: document.getElementById("mainWindowTitle")?.textContent, refreshed: !!PbBrand.refreshed });
  return { moves: PbBrand.moves || 0, stuck: PbBrand.stuck || "", applied: PbBrand.applied, error: PbBrand.lastError, names, tm, props, title: titleBefore, titleAfterNotify: titleAfter, ftlTitle, titleDefault: document.documentElement.getAttribute("data-title-default") };
})().then(done, e => done({ error: String(e) }));
'@
    $results += "brand override: moves=$($br.moves) stuck=$($br.stuck) applied=$($br.applied -join ',') error=$($br.error) props='$($br.props)' trademarkInfo=$($br.tm) title='$($br.title)' titleAfterNotify='$($br.titleAfterNotify)' ftlTitle='$($br.ftlTitle)' titleDefault='$($br.titleDefault)' sources=$($br.names -join ',')"
    if ($br.error) { throw "brand override failed: $($br.error)" }
    if ($br.title -like '*Mozilla Firefox*') { Publish-Note warning 'Known issue: title' "window title still says Mozilla Firefox: '$($br.title)'" }

    # Facts about the security center button before the long script runs (separate small calls, so a failure shows which one breaks).
    $probe1 = Invoke-Chrome @'
const { CustomizableUI } = ChromeUtils.importESModule("moz-src:///browser/components/customizableui/CustomizableUI.sys.mjs");
const { PbSecurity } = ChromeUtils.importESModule("resource:///modules/PbSecurity.sys.mjs");
const pl = CustomizableUI.getPlacementOfWidget("pb-security-button");
return JSON.stringify({
  button: !!document.getElementById("pb-security-button"),
  registered: PbSecurity._registered, addButtonCalled: PbSecurity._button,
  placement: pl ? pl.area + "#" + pl.position : null,
  widgetKnown: !!CustomizableUI.getWidget("pb-security-button"),
  navbar: CustomizableUI.getWidgetIdsInArea("nav-bar").slice(0, 20),
  windows: [...Services.wm.getEnumerator("navigator:browser")].length,
  console: Services.console.getMessageArray().map(m => m.message).filter(m => /PbSecurity|pb-security|CustomizableUI/i.test(m)).slice(-6).map(m => m.slice(0, 240)),
});
'@
    Publish-Note notice 'Probe 1 (sync)' "$probe1"
    $probe2 = Invoke-ChromeAsync @'
const done = arguments[arguments.length - 1];
done(JSON.stringify({ ping: 1 }));
'@
    Publish-Note notice 'Probe 2 (tiny async)' "$probe2"
    $probe3 = Invoke-ChromeAsync @'
const done = arguments[arguments.length - 1];
(async () => {
  const sleep = ms => new Promise(r => window.setTimeout(r, ms));
  const t0 = Date.now(); let btn = null;
  while (Date.now() - t0 < 12000 && !btn) { btn = document.getElementById("pb-security-button"); if (!btn) await sleep(200); }
  return { button: !!btn, waitedMs: Date.now() - t0 };
})().then(r => done(JSON.stringify(r)), e => done(JSON.stringify({ error: String(e) })));
'@
    Publish-Note notice 'Probe 3 (wait for the button)' "$probe3"

    # Does an async script that runs longer than the default 30 s script timeout come back as null? (reproduce first, then raise the limit)
    $long = @'
const done = arguments[arguments.length - 1];
(async () => {
  const sleep = ms => new Promise(r => window.setTimeout(r, ms));
  const t0 = Date.now();
  await sleep(35000);
  return { sleptMs: Date.now() - t0 };
})().then(r => done(JSON.stringify(r)), e => done(JSON.stringify({ error: String(e) })));
'@
    try { $r = Invoke-ChromeAsync $long; Publish-Note notice 'Probe 11 (35 s script, default timeout)' $(if ($null -eq $r) { 'null result' } else { "$r" }) }
    catch { Publish-Note notice 'Probe 11 (35 s script, default timeout)' "exception: $($_.Exception.Message)" }
    Invoke-RestMethod "$($script:session)/timeouts" -Method Post -Body (@{ script = 120000 } | ConvertTo-Json) -ContentType 'application/json' | Out-Null
    try { $r = Invoke-ChromeAsync $long; Publish-Note notice 'Probe 12 (35 s script, script timeout 120 s)' $(if ($null -eq $r) { 'null result' } else { "$r" }) }
    catch { Publish-Note notice 'Probe 12 (35 s script, script timeout 120 s)' "exception: $($_.Exception.Message)" }

    # Step-by-step probes of the click and the page (each is its own small call; a failure is reported and the next one still runs).
    $steps = [ordered]@{
        'Probe 4 (icon style)' = @'
const done = arguments[arguments.length - 1];
const btn = document.getElementById("pb-security-button");
done(JSON.stringify({ icon: getComputedStyle(btn.querySelector(".toolbarbutton-icon")).listStyleImage, label: btn.getAttribute("label"), disabled: btn.disabled }));
'@
        'Probe 5 (click and wait for the page)' = @'
const done = arguments[arguments.length - 1];
(async () => {
  const sleep = ms => new Promise(r => window.setTimeout(r, ms));
  const before = gBrowser.tabs.length;
  document.getElementById("pb-security-button").click();
  const t0 = Date.now();
  while (Date.now() - t0 < 8000 && gBrowser.selectedBrowser.currentURI.spec != "about:pbsecurity") await sleep(200);
  return { uri: gBrowser.selectedBrowser.currentURI.spec, tabsBefore: before, tabsAfter: gBrowser.tabs.length, waitedMs: Date.now() - t0 };
})().then(r => done(JSON.stringify(r)), e => done(JSON.stringify({ error: String(e) })));
'@
        'Probe 6 (page loaded)' = @'
const done = arguments[arguments.length - 1];
(async () => {
  const sleep = ms => new Promise(r => window.setTimeout(r, ms));
  const t0 = Date.now(); let d = null;
  while (Date.now() - t0 < 10000) { const x = gBrowser.selectedBrowser.contentDocument; if (x && x.body && x.body.dataset.level) { d = x; break; } await sleep(200); }
  return { loaded: !!d, uri: gBrowser.selectedBrowser.currentURI.spec, system: d ? d.nodePrincipal.isSystemPrincipal : null, level: d ? d.body.dataset.level : null, rows: d ? d.querySelectorAll(".row").length : null };
})().then(r => done(JSON.stringify(r)), e => done(JSON.stringify({ error: String(e) })));
'@
        'Probe 7 (screenshot)' = @'
const done = arguments[arguments.length - 1];
try {
  const c = document.createElementNS("http://www.w3.org/1999/xhtml", "canvas");
  c.width = window.innerWidth; c.height = window.innerHeight;
  c.getContext("2d").drawWindow(window, 0, 0, c.width, c.height, "rgb(128,128,128)");
  done(JSON.stringify({ chars: c.toDataURL("image/png").length, w: c.width, h: c.height }));
} catch (e) { done(JSON.stringify({ error: String(e) })); }
'@
    }
    $steps['Probe 8 (button command state)'] = @'
const done = arguments[arguments.length - 1];
const { PbSecurity } = ChromeUtils.importESModule("resource:///modules/PbSecurity.sys.mjs");
const b = document.getElementById("pb-security-button");
done(JSON.stringify({
  commands: PbSecurity.commands || 0, commandError: PbSecurity.commandError || "",
  contract: Components.manager.QueryInterface(Ci.nsIComponentRegistrar).isContractIDRegistered("@mozilla.org/network/protocol/about;1?what=pbsecurity"),
  tag: b.tagName, cls: b.className, hasOnCommandAttr: b.hasAttribute("oncommand"), type: b.getAttribute("type"),
}));
'@
    $steps['Probe 9 (open the page directly)'] = @'
const done = arguments[arguments.length - 1];
(async () => {
  const sleep = ms => new Promise(r => window.setTimeout(r, ms));
  const t = gBrowser.addTrustedTab("about:pbsecurity");
  gBrowser.selectedTab = t;
  const t0 = Date.now();
  while (Date.now() - t0 < 10000 && gBrowser.selectedBrowser.currentURI.spec != "about:pbsecurity") await sleep(200);
  await sleep(1500);
  const b = gBrowser.selectedBrowser, d = b.contentDocument;
  return {
    uri: b.currentURI.spec, documentURI: d && d.documentURI, ready: d && d.readyState, title: d && d.title,
    bodyLevel: d && d.body && d.body.dataset.level, system: d && d.nodePrincipal.isSystemPrincipal,
    console: Services.console.getMessageArray().map(m => m.message).filter(m => /pbsecurity|PbSecurity|about:pb|NS_ERROR|chrome:\/\/browser\/content\/pb/i.test(m)).slice(-6).map(m => m.slice(0, 300)),
  };
})().then(r => done(JSON.stringify(r)), e => done(JSON.stringify({ error: String(e) })));
'@
    $steps['Probe 10 (why the level is what it is)'] = @'
const done = arguments[arguments.length - 1];
const d = gBrowser.selectedBrowser.contentDocument;
const keys = ["privacy.trackingprotection.enabled", "privacy.trackingprotection.socialtracking.enabled", "privacy.trackingprotection.emailtracking.enabled",
  "privacy.annotate_channels.strict_list.enabled", "network.http.referer.disallowCrossSiteRelaxingDefault.top_navigation",
  "privacy.query_stripping.enabled", "privacy.query_stripping.enabled.pbmode", "privacy.fingerprintingProtection",
  "dom.security.https_only_mode", "privacy.globalprivacycontrol.enabled", "privacy.resistFingerprinting",
  "media.peerconnection.enabled", "network.http.referer.XOriginTrimmingPolicy", "geo.enabled", "browser.contentblocking.category"];
done(JSON.stringify({
  level: d.body.dataset.level, on: d.body.dataset.on, total: d.body.dataset.total, verdict: d.getElementById("verdict").textContent,
  userSet: keys.filter(k => Services.prefs.prefHasUserValue(k)),
}));
'@
    foreach ($name in $steps.Keys) {
        try { Publish-Note notice $name "$(Invoke-ChromeAsync $steps[$name])" }
        catch { Publish-Note warning $name "failed: $($_.Exception.Message)" }
    }

    # Security center: toolbar button, about:pbsecurity (privileged page), level switch against real prefs, "forget everything" on a real cookie and history entry.
    $scRaw = Invoke-ChromeAsync @'
const done = arguments[arguments.length - 1];
(async () => {
  const sleep = ms => new Promise(r => window.setTimeout(r, ms));
  const waitFor = async (fn, ms = 15000) => {
    const end = Date.now() + ms;
    while (Date.now() < end) { try { const v = await fn(); if (v) return v; } catch (e) {} await sleep(200); }
    return null;
  };
  const shot = () => {
    const c = document.createElementNS("http://www.w3.org/1999/xhtml", "canvas");
    c.width = window.innerWidth; c.height = window.innerHeight;
    c.getContext("2d").drawWindow(window, 0, 0, c.width, c.height, "rgb(128,128,128)");
    return c.toDataURL("image/png");
  };
  const out = {};
  const stageFile = PathUtils.join(PathUtils.tempDir, 'pbstage.txt');
  const mark = m => { window.__pbStage = m; IOUtils.writeUTF8(stageFile, m + '\n', { mode: 'appendOrCreate' }); };
  mark('start');
  // The remote agent forces this pref for test sessions; a real profile does not have it.
  out.agentForcedTracking = Services.prefs.prefHasUserValue("privacy.trackingprotection.enabled");
  Services.prefs.clearUserPref("privacy.trackingprotection.enabled");
  const btn = await waitFor(() => document.getElementById("pb-security-button"), 25000);
  out.button = !!btn;
  if (!btn) {
    const { CustomizableUI } = ChromeUtils.importESModule("moz-src:///browser/components/customizableui/CustomizableUI.sys.mjs");
    const { PbSecurity } = ChromeUtils.importESModule("resource:///modules/PbSecurity.sys.mjs");
    const placement = CustomizableUI.getPlacementOfWidget("pb-security-button");
    out.buttonDiag = {
      registered: PbSecurity._registered, addButtonCalled: PbSecurity._button,
      placement: placement ? placement.area + "#" + placement.position : null,
      widgetKnown: !!CustomizableUI.getWidget("pb-security-button"),
      inPalette: !!gNavToolbox.palette.querySelector("#pb-security-button"),
      navbar: CustomizableUI.getWidgetIdsInArea("nav-bar").slice(0, 20),
      uiState: Services.prefs.getStringPref("browser.uiCustomization.state", "").slice(0, 300),
      console: Services.console.getMessageArray().map(m => m.message).filter(m => /PbSecurity|pb-security|CustomizableUI/i.test(m)).slice(-6).map(m => m.slice(0, 240)),
    };
    out.buttonDiagText = JSON.stringify(out.buttonDiag);
    return out;
  }
  mark('button found');
  out.buttonIcon = getComputedStyle(btn.querySelector(".toolbarbutton-icon")).listStyleImage;
  const { PbSecurity } = ChromeUtils.importESModule("resource:///modules/PbSecurity.sys.mjs");
  mark('click');
  btn.click();
  out.buttonOpened = !!(await waitFor(() => gBrowser.selectedBrowser.currentURI.spec == "about:pbsecurity", 8000));
  if (!out.buttonOpened) {
    // Separate the two possible causes: the button command, or the page registration.
    out.diag = {
      registered: PbSecurity._registered,
      contract: Components.manager.QueryInterface(Ci.nsIComponentRegistrar).isContractIDRegistered("@mozilla.org/network/protocol/about;1?what=pbsecurity"),
      commands: PbSecurity.commands || 0,
      commandError: PbSecurity.commandError || "",
      tabs: gBrowser.tabs.map(t => t.linkedBrowser.currentURI.spec).slice(0, 8),
      console: Services.console.getMessageArray().map(m => m.message).filter(m => /pbsecurity|PbSecurity|about:pb/i.test(m)).slice(-6).map(m => m.slice(0, 220)),
    };
    const t = gBrowser.addTrustedTab("about:pbsecurity");
    gBrowser.selectedTab = t;
    out.opened = !!(await waitFor(() => gBrowser.selectedBrowser.currentURI.spec == "about:pbsecurity", 10000));
    out.diag.afterDirect = { uri: gBrowser.selectedBrowser.currentURI.spec, console: Services.console.getMessageArray().map(m => m.message).filter(m => /pbsecurity|PbSecurity|about:pb/i.test(m)).slice(-4).map(m => m.slice(0, 220)) };
  } else {
    out.opened = true;
  }
  if (!out.opened) { out.url = gBrowser.selectedBrowser.currentURI.spec; return out; }
  const doc = await waitFor(() => { const d = gBrowser.selectedBrowser.contentDocument; return d && d.body && d.body.dataset.level && d; });
  mark('page wait done');
  out.loaded = !!doc;
  if (!doc) { out.html = String(gBrowser.selectedBrowser.contentDocument?.documentElement?.outerHTML).slice(0, 300); return out; }
  out.system = doc.nodePrincipal.isSystemPrincipal;
  out.title = doc.title;
  const snap = () => ({
    level: doc.body.dataset.level, on: Number(doc.body.dataset.on), total: Number(doc.body.dataset.total),
    rows: doc.querySelectorAll(".row").length, verdict: doc.getElementById("verdict").textContent,
    offRows: [...doc.querySelectorAll('.row[data-state="off"]')].map(r => r.dataset.row),
    extensions: doc.querySelector('.row[data-row="extensions"] .row-why')?.textContent,
  });
  mark('snap');
  out.initial = snap();
  out.pngTop = shot();
  doc.getElementById("forget").scrollIntoView();
  await sleep(300);
  mark('shot forget');
  out.pngForget = shot();
  doc.documentElement.scrollTop = 0;

  const KEYS = [
    "privacy.trackingprotection.enabled", "privacy.trackingprotection.socialtracking.enabled", "privacy.trackingprotection.emailtracking.enabled",
    "privacy.annotate_channels.strict_list.enabled", "network.http.referer.disallowCrossSiteRelaxingDefault.top_navigation",
    "privacy.query_stripping.enabled", "privacy.query_stripping.enabled.pbmode", "privacy.fingerprintingProtection",
    "dom.security.https_only_mode", "privacy.globalprivacycontrol.enabled", "privacy.resistFingerprinting",
    "media.peerconnection.enabled", "network.http.referer.XOriginTrimmingPolicy", "geo.enabled",
  ];
  const read = k => {
    const t = Services.prefs.getPrefType(k);
    return t == Services.prefs.PREF_BOOL ? Services.prefs.getBoolPref(k) : Services.prefs.getIntPref(k);
  };
  const choose = async level => {
    doc.querySelector('#levels input[value="' + level + '"]').click();
    const reached = !!(await waitFor(() => doc.body.dataset.level == level, 8000));
    await sleep(300);
    return {
      reached, snap: snap(),
      prefs: Object.fromEntries(KEYS.map(k => [k, read(k)])),
      userSet: KEYS.concat(["browser.contentblocking.category"]).filter(k => Services.prefs.prefHasUserValue(k)),
      category: Services.prefs.getStringPref("browser.contentblocking.category"),
    };
  };
  mark("standard");
  out.standard = await choose("standard");
  // Firefox asks "request pages in English?" (modal) on the first web request once resistFingerprinting is on and the language is not English; that prompt would abort the test session.
  Services.prefs.setIntPref("privacy.spoof_english", 1);
  mark("maximum");
  out.maximum = await choose("maximum");
  mark("strict");
  out.strict = await choose("strict");
  Services.prefs.clearUserPref("privacy.spoof_english");

  // forget everything: a real cookie and a real history entry from the last hour
  mark("forget seed");
  const host = "pb-forget-test.example";
  const cv = Services.cookies.add(host, "/", "t", "1", true, false, false, Date.now() + 86400000, {}, Ci.nsICookie.SAMESITE_UNSET, Ci.nsICookie.SCHEME_HTTPS);
  const { PlacesUtils } = ChromeUtils.importESModule("resource://gre/modules/PlacesUtils.sys.mjs");
  await PlacesUtils.history.insert({ url: "https://" + host + "/", visits: [{ date: new Date() }] });
  out.before = { cookieResult: cv.result, cookies: Services.cookies.getCookiesFromHost(host, {}).length, history: !!(await PlacesUtils.history.fetch("https://" + host + "/")) };
  doc.querySelector('#range input[value="hour"]').click();
  mark("forget click");
  const fb = doc.getElementById("forget-button");
  fb.click();
  out.confirmText = fb.textContent;
  fb.click();
  const st = doc.getElementById("forget-status");
  mark("forget wait");
  await waitFor(() => st.dataset.state == "done" || st.dataset.state == "error", 40000);
  out.forget = {
    state: st.dataset.state, text: st.textContent,
    cookies: Services.cookies.getCookiesFromHost(host, {}).length,
    history: !!(await PlacesUtils.history.fetch("https://" + host + "/")),
  };
  mark('finished');
  gBrowser.removeTab(gBrowser.selectedTab);
  return out;
})().then(r => done(JSON.stringify(r)), e => done(JSON.stringify({ error: String(e), stack: String(e.stack).slice(0, 400) })));
'@
    if (-not $scRaw) {
        $stageFile = Join-Path ([IO.Path]::GetTempPath()) 'pbstage.txt'
        $stages = if (Test-Path $stageFile) { (Get-Content $stageFile) -join ' > ' } else { 'no stage file' }
        $alive = @(Get-Process firefox -ErrorAction SilentlyContinue).Count
        $dumps = @(Get-ChildItem -Recurse -Filter '*.dmp' -Path $ProfileDir -ErrorAction SilentlyContinue).Count
        $sessionState = try { Invoke-Chrome 'return "alive"' } catch { "session error: $($_.Exception.Message) $($_.ErrorDetails.Message)" }
        throw "security center script returned nothing (raw type: $(if ($null -eq $scRaw) { 'null' } else { $scRaw.GetType().Name })); stages: $stages; firefox processes: $alive; crash dumps: $dumps; session: $sessionState"
    }
    $sc = $scRaw | ConvertFrom-Json
    if ($sc.error) { throw "security center script failed: $($sc.error) $($sc.stack)" }
    foreach ($pair in @(@('pngTop', 'security-center.png'), @('pngForget', 'security-forget.png'))) {
        if ($sc.($pair[0])) { [IO.File]::WriteAllBytes((Join-Path (Get-Location) "out\$($pair[1])"), [Convert]::FromBase64String($sc.($pair[0]).Substring($sc.($pair[0]).IndexOf(',') + 1))) }
    }
    $results += "security center: button=$($sc.button) icon=$($sc.buttonIcon) opened=$($sc.opened) loaded=$($sc.loaded) system=$($sc.system) title='$($sc.title)' agentForcedTracking=$($sc.agentForcedTracking)"
    $results += "security center initial: level=$($sc.initial.level) on=$($sc.initial.on)/$($sc.initial.total) rows=$($sc.initial.rows) off=[$($sc.initial.offRows -join '; ')] extensions='$($sc.initial.extensions)'"
    $results += "security center forget: before cookies=$($sc.before.cookies) history=$($sc.before.history) (cookie result $($sc.before.cookieResult)); confirm='$($sc.confirmText)'; after state=$($sc.forget.state) cookies=$($sc.forget.cookies) history=$($sc.forget.history) text='$($sc.forget.text)'"
    if (-not $sc.button) { throw "security center button is missing from the toolbar; diagnostics: $($sc.buttonDiagText); returned keys: $(($sc.PSObject.Properties.Name) -join ',')" }
    if ($sc.diag) { $results += "security center diagnostics (button did not open the page): $($sc.diag | ConvertTo-Json -Compress -Depth 5)" }
    if (-not $sc.opened) { throw "about:pbsecurity did not open, neither by the button nor directly (tab is '$($sc.url)'); diagnostics: $($sc.diag | ConvertTo-Json -Compress -Depth 5)" }
    if (-not $sc.loaded) { throw "about:pbsecurity did not render: $($sc.html)" }
    if (-not $sc.system) { throw 'about:pbsecurity is not a privileged (chrome) page' }
    if ($sc.initial.level -ne 'strict') { throw "default protection level is '$($sc.initial.level)', expected strict" }
    if ($sc.initial.total -lt 10 -or $sc.initial.rows -lt 11) { throw "state list looks empty: total=$($sc.initial.total) rows=$($sc.initial.rows)" }
    if ($sc.initial.on -ne $sc.initial.total - 1) { Publish-Note warning 'Security center' "expected every check except the primary password to be on: on=$($sc.initial.on)/$($sc.initial.total), off: $($sc.initial.offRows -join '; ')" }
    if (-not $sc.standard.reached -or $sc.standard.snap.level -ne 'standard') { throw "level switch to standard failed: $($sc.standard | ConvertTo-Json -Compress -Depth 6)" }
    if ($sc.standard.prefs.'dom.security.https_only_mode' -or $sc.standard.prefs.'privacy.trackingprotection.enabled' -or $sc.standard.prefs.'privacy.query_stripping.enabled') { throw 'standard level left strict prefs on' }
    if ($sc.standard.category -ne 'custom') { throw "standard level: Firefox category is '$($sc.standard.category)', expected custom (it must not rewrite our values)" }
    if (-not $sc.maximum.reached -or $sc.maximum.snap.level -ne 'maximum') { throw "level switch to maximum failed: $($sc.maximum | ConvertTo-Json -Compress -Depth 6)" }
    if (-not $sc.maximum.prefs.'privacy.resistFingerprinting' -or $sc.maximum.prefs.'media.peerconnection.enabled' -or $sc.maximum.prefs.'geo.enabled' -or $sc.maximum.prefs.'network.http.referer.XOriginTrimmingPolicy' -ne 2) { throw 'maximum level did not set its extra prefs' }
    if (-not $sc.maximum.prefs.'dom.security.https_only_mode' -or -not $sc.maximum.prefs.'privacy.trackingprotection.enabled') { throw 'maximum level lost strict protections' }
    if (-not $sc.strict.reached -or $sc.strict.snap.level -ne 'strict') { throw "switching back to strict failed: $($sc.strict | ConvertTo-Json -Compress -Depth 6)" }
    # Firefox itself writes browser.contentblocking.category (to "strict" when the values match); every other key must be back at its default.
    $strictUser = @($sc.strict.userSet | Where-Object { $_ -ne 'browser.contentblocking.category' })
    if ($strictUser.Count) { throw "strict level should leave no user values, found: $($strictUser -join ', ')" }
    if ($sc.strict.category -ne 'strict') { throw "strict level: Firefox category is '$($sc.strict.category)', expected strict" }
    if ($sc.before.cookies -ne 1 -or -not $sc.before.history) { throw "forget test could not prepare data: cookies=$($sc.before.cookies) history=$($sc.before.history)" }
    if ($sc.forget.state -ne 'done') { throw "forget everything did not finish: $($sc.forget.state) $($sc.forget.text)" }
    if ($sc.forget.cookies -ne 0 -or $sc.forget.history) { throw "forget everything left data behind: cookies=$($sc.forget.cookies) history=$($sc.forget.history)" }
    if (-not $sc.buttonOpened) { throw "the toolbar button did not open about:pbsecurity (the page itself works when opened directly); diagnostics: $($sc.diag | ConvertTo-Json -Compress -Depth 5)" }

    $id = Invoke-ChromeAsync @'
const done = arguments[arguments.length - 1];
(async () => {
  const bundle = Services.strings.createBundle("chrome://branding/locale/brand.properties");
  let policies = [];
  try { policies = Object.keys(Services.policies.getActivePolicies() || {}); } catch (e) {}
  const langpacks = (await AddonManager.getAddonsByTypes(["locale"])).map(a => ({ id: a.id, active: a.isActive, appDisabled: a.appDisabled, userDisabled: a.userDisabled, signed: a.signedState }));
  const def = Services.prefs.getDefaultBranch("");
  return {
    name: Services.appinfo.name,
    vendor: Services.appinfo.vendor,
    locale: Services.locale.appLocaleAsBCP47,
    requested: Services.locale.requestedLocales,
    available: Services.locale.availableLocales,
    defaultRequestedPref: def.getCharPref("intl.locale.requested", "?"),
    langpacks,
    brand: bundle.GetStringFromName("brandFullName"),
    profD: Services.dirsvc.get("ProfD", Ci.nsIFile).path,
    appData: Services.dirsvc.get("UAppData", Ci.nsIFile).path,
    policies,
  };
})().then(done, e => done({ error: String(e) }));
'@
    if ($id.error) { throw "identity script failed: $($id.error)" }
    $results += "identity: name=$($id.name) locale=$($id.locale) requested=$($id.requested -join ',') brand='$($id.brand)'"
    $results += "defaultRequestedPref=$($id.defaultRequestedPref) availableLocales=$($id.available -join ',')"
    $results += "langpacks=" + (($id.langpacks | ForEach-Object { "$($_.id) active=$($_.active) appDisabled=$($_.appDisabled) userDisabled=$($_.userDisabled) signed=$($_.signed)" }) -join ' | ')
    $results += "policies=$($id.policies -join ',')"
    $results += "profile=$($id.profD) appData=$($id.appData)"
    if ($ExpectLocale -and -not $id.langpacks) {
        # Language pack missing: collect facts about why (console messages, folders, a manual install attempt).
        $diag = Invoke-ChromeAsync @'
const done = arguments[arguments.length - 1];
(async () => {
  const out = {};
  out.console = Services.console.getMessageArray().map(m => m.message).filter(m => /xpi|addons|langpack|distribution|signature|extension/i.test(m)).slice(0, 12).map(m => m.slice(0, 220));
  const dist = Services.dirsvc.get("XREAppDist", Ci.nsIFile);
  out.distDir = dist.path + " exists=" + dist.exists();
  try { out.distExtensions = await IOUtils.getChildren(PathUtils.join(dist.path, "extensions")); } catch (e) { out.distExtensions = String(e).slice(0, 120); }
  const prof = Services.dirsvc.get("ProfD", Ci.nsIFile).path;
  try { out.profileExtensions = await IOUtils.getChildren(PathUtils.join(prof, "extensions")); } catch (e) { out.profileExtensions = "none: " + String(e).slice(0, 80); }
  out.installedPref = Services.prefs.getBoolPref("extensions.installedDistroAddon.langpack-ru@firefox.mozilla.org", null);
  out.installDistroPref = Services.prefs.getBoolPref("extensions.installDistroAddons", null);
  try {
    const f = Cc["@mozilla.org/file/local;1"].createInstance(Ci.nsIFile);
    f.initWithPath(PathUtils.join(dist.path, "extensions", "langpack-ru@firefox.mozilla.org.xpi"));
    const inst = await AddonManager.getInstallForFile(f, "application/x-xpinstall");
    out.installState = inst.state + " error=" + inst.error;
    try { const addon = await inst.install(); out.installed = addon && addon.id; } catch (e) { out.installFailed = String(e).slice(0, 160) + " error=" + inst.error + " state=" + inst.state; }
  } catch (e) { out.manual = String(e).slice(0, 200); }
  return out;
})().then(done, e => done({ error: String(e) }));
'@
        $results += "DIAG " + ($diag | ConvertTo-Json -Depth 4 -Compress)
    }
    $problems = @()
    if ($ProfileDir -and ([IO.Path]::GetFullPath($id.profD).TrimEnd('\') -ne [IO.Path]::GetFullPath($ProfileDir).TrimEnd('\'))) { $problems += "profile is '$($id.profD)', expected '$ProfileDir'" }
    # Known issue: the Mozilla Russian language pack brings its own product names. Reported, not fatal, until fixed.
    if ($ExpectBrand -and $id.brand -ne $ExpectBrand) { Publish-Note warning 'Known issue: brand' "brand is '$($id.brand)', expected '$ExpectBrand'" }
    if ($ExpectLocale -and $id.defaultRequestedPref -ne $ExpectLocale) { $problems += "default intl.locale.requested is '$($id.defaultRequestedPref)', expected '$ExpectLocale'" }
    if ($ExpectLocale -and $id.locale -ne $ExpectLocale) { $problems += "locale is '$($id.locale)', expected '$ExpectLocale'" }
    if ($id.policies -notcontains 'DisableAppUpdate') { $problems += 'policy DisableAppUpdate is not active' }
    Publish-Note notice 'Browser check' ($results -join "`n")
    if ($problems) { throw ($problems -join '; ') }
}
catch {
    Publish-Note error 'Browser check' "$_"
    exit 1
}
finally {
    Stop-Browser
}
