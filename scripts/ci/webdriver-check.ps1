# Starts the built browser through geckodriver (preinstalled on GitHub runners) and checks it:
# version, identity (name, vendor, profile location), language, policies, real sites, UI design tokens.
param(
    [Parameter(Mandatory)][string]$Binary,
    [Parameter(Mandatory)][string]$ExpectedVersion,
    [ValidateSet('dark', 'light')][string]$ExpectScheme = 'dark',
    [string]$ExpectBrand = '',
    [string]$ExpectLocale = '',
    [string]$ProfileDir = '',
    [string]$ShotPrefix = 'window',
    [switch]$ExpectOwnAppData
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
    Invoke-RestMethod "$($script:session)/timeouts" -Method Post -Body (@{ script = 120000 } | ConvertTo-Json) -ContentType 'application/json' | Out-Null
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
    "privacy.trackingprotection.enabled", "privacy.query_stripping.enabled", "privacy.fingerprintingProtection",
    "extensions.enabledScopes", "pb.sleep.pinned", "pb.update.auto", "pb.update.installOnQuit", "pb.lock.atStart"];
  const effective = ["browser.contentblocking.category", "privacy.trackingprotection.enabled", "privacy.query_stripping.enabled",
    "privacy.fingerprintingProtection", "network.cookie.cookieBehavior", "privacy.trackingprotection.socialtracking.enabled",
    "privacy.trackingprotection.fingerprinting.enabled", "privacy.trackingprotection.cryptomining.enabled", "privacy.bounceTrackingProtection.mode",
    "network.http.referer.XOriginTrimmingPolicy", "dom.security.https_only_mode", "browser.ml.chat.enabled", "xpinstall.signatures.required"];
  const wanted = { ubo: "uBlock0@raymondhill.net" };
  const addons = {};
  for (let i = 0; i < 45 && Object.keys(addons).length < 1; i++) {
    for (const [k, id] of Object.entries(wanted)) {
      if (addons[k]) continue;
      const a = await AddonManager.getAddonByID(id);
      if (a) addons[k] = { version: a.version, active: a.isActive, signed: a.signedState, canUninstall: !!(a.permissions & AddonManager.PERM_CAN_UNINSTALL) };
    }
    if (Object.keys(addons).length < 1) await new Promise(r => window.setTimeout(r, 2000));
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
                  'privacy.trackingprotection.enabled' = $true; 'privacy.query_stripping.enabled' = $true; 'privacy.fingerprintingProtection' = $true
                  'extensions.enabledScopes' = 5; 'pb.sleep.pinned' = $false; 'pb.update.auto' = $true; 'pb.update.installOnQuit' = $true; 'pb.lock.atStart' = $false }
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
    foreach ($k in 'ubo') {
        $x = $sec.addons.$k
        if ($x) { $results += "extension ${k}: version $($x.version) active=$($x.active) signedState=$($x.signed)" }
        else { Publish-Note warning 'Extensions' "$k did not install within 90 seconds (needs access to addons.mozilla.org on first start)" }
    }
    if (-not $sec.addons.ubo) { throw 'uBlock Origin (ad blocker) was not installed' }
    if (-not $sec.addons.ubo.active) { throw 'uBlock Origin is installed but not active' }
    if (-not $sec.addons.ubo.canUninstall) { throw 'uBlock Origin cannot be uninstalled by the person (it must be removable)' }
    if ($sec.policies -contains 'ExtensionSettings') { throw 'policy ExtensionSettings is active: add-ons installed by it cannot be removed' }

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

    # Sleeping tabs: an idle background tab is unloaded, a pinned, a recent and the selected tab are not, and the unloaded tab comes back.
    $slp = Invoke-ChromeAsync @'
const done = arguments[arguments.length - 1];
(async () => {
  const { PbSleep } = ChromeUtils.importESModule("resource:///modules/PbSleep.sys.mjs");
  const sleep = ms => new Promise(r => window.setTimeout(r, ms));
  const out = { defaultMinutes: Services.prefs.getDefaultBranch("").getIntPref("pb.sleep.minutes", -1) };
  const loaded = async (tab, host) => {
    const t0 = Date.now();
    while (Date.now() - t0 < 25000) {
      if (!tab.hasAttribute("busy") && !tab.hasAttribute("pending") && tab.linkedBrowser.currentURI.spec.includes(host)) return true;
      await sleep(250);
    }
    return false;
  };
  const selected = gBrowser.selectedTab;
  const idle = gBrowser.addTrustedTab("https://example.com/", { inBackground: true });
  const pinned = gBrowser.addTrustedTab("https://example.org/", { inBackground: true });
  const recent = gBrowser.addTrustedTab("https://example.net/", { inBackground: true });
  gBrowser.pinTab(pinned);
  out.loaded = [await loaded(idle, "example.com"), await loaded(pinned, "example.org"), await loaded(recent, "example.net")];
  const old = Date.now() - 60 * 60 * 1000;
  idle.updateLastAccessed(old);
  pinned.updateLastAccessed(old);
  const r = await PbSleep.sweep({ minInactiveMs: 10 * 60 * 1000 });
  out.sweep = r;
  out.idleAsleep = idle.hasAttribute("pending") && !idle.linkedBrowser.isConnected;
  out.pinnedAsleep = pinned.hasAttribute("pending");
  out.recentAsleep = recent.hasAttribute("pending");
  out.selectedAsleep = selected.hasAttribute("pending");
  out.error = PbSleep.lastError;
  gBrowser.selectedTab = idle;
  out.backAfterSelect = await loaded(idle, "example.com");
  out.idleUri = idle.linkedBrowser.currentURI.spec;
  // the person allows pinned tabs to sleep
  gBrowser.selectedTab = selected;
  Services.prefs.setBoolPref("pb.sleep.pinned", true);
  pinned.updateLastAccessed(old);
  await PbSleep.sweep({ minInactiveMs: 10 * 60 * 1000 });
  out.pinnedAsleepWhenAllowed = pinned.hasAttribute("pending");
  Services.prefs.clearUserPref("pb.sleep.pinned");
  for (const t of [idle, pinned, recent]) gBrowser.removeTab(t);
  return out;
})().then(r => done(JSON.stringify(r)), e => done(JSON.stringify({ error: String(e), stack: String(e.stack).slice(0, 300) })));
'@
    if (-not $slp) { throw 'sleeping tabs script returned nothing' }
    $slp = $slp | ConvertFrom-Json
    if ($slp.error) { throw "sleeping tabs script failed: $($slp.error) $($slp.stack)" }
    $results += "sleeping tabs: $($slp | ConvertTo-Json -Compress -Depth 4)"
    if ($slp.defaultMinutes -ne 20) { throw "pb.sleep.minutes default is $($slp.defaultMinutes), expected 20" }
    if (($slp.loaded | Where-Object { -not $_ }).Count) { throw "test tabs did not finish loading: $($slp.loaded -join ',')" }
    if (-not $slp.idleAsleep) { throw "an idle background tab was not unloaded: $($slp | ConvertTo-Json -Compress -Depth 4)" }
    if ($slp.pinnedAsleep) { throw 'a pinned tab was unloaded' }
    if ($slp.recentAsleep) { throw 'a recently used tab was unloaded' }
    if ($slp.selectedAsleep) { throw 'the selected tab was unloaded' }
    if ($slp.sweep.slept -ne 1) { throw "expected exactly 1 tab to sleep, sweep says $($slp.sweep | ConvertTo-Json -Compress)" }
    if (-not $slp.pinnedAsleepWhenAllowed) { throw 'a pinned tab did not sleep although the person allowed it (pb.sleep.pinned)' }
    if (-not $slp.backAfterSelect) { throw "the unloaded tab did not come back when selected (uri: $($slp.idleUri))" }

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

    # Settings page, the primary-password lock (fake key token), the one-time ad blocker clean-up (fake add-on manager),
    # and the primary-password functions of the settings (real key token, removed again at once).
    $stRaw = Invoke-ChromeAsync @'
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
  const { PbSecurity } = ChromeUtils.importESModule("resource:///modules/PbSecurity.sys.mjs");

  // lock at start
  const token = (hasPassword, how, loggedIn = false) => ({ hasPassword, isLoggedIn: loggedIn, login() { if (how == "throw") throw new Error("cancelled"); if (how == "ok") this.isLoggedIn = true; } });
  let quits = 0;
  const quit = () => { quits++; };
  out.lockDefault = Services.prefs.getDefaultBranch("").getBoolPref("pb.lock.atStart", null);
  const lock = {};
  Services.prefs.setBoolPref("pb.lock.atStart", false);
  lock.off = PbSecurity.lockIfNeeded({ token: token(true, "ok"), quit });
  Services.prefs.setBoolPref("pb.lock.atStart", true);
  lock.noPassword = PbSecurity.lockIfNeeded({ token: token(false, "ok"), quit });
  lock.unlocked = PbSecurity.lockIfNeeded({ token: token(true, "ok", true), quit });
  lock.ok = PbSecurity.lockIfNeeded({ token: token(true, "ok"), quit });
  lock.quitsBefore = quits;
  lock.cancelled = PbSecurity.lockIfNeeded({ token: token(true, "throw"), quit });
  lock.stillLocked = PbSecurity.lockIfNeeded({ token: token(true, "none"), quit });
  lock.broken = PbSecurity.lockIfNeeded({ token: { get hasPassword() { throw new Error("broken token"); } }, quit });
  lock.quits = quits;
  Services.prefs.clearUserPref("pb.lock.atStart");
  out.lock = lock;

  // ad blocker clean-up
  const FLAG = "pb.migrated.ubo";
  const manager = (ids, log) => ({ getAddonByID: async id => ids.includes(id) ? { uninstall: async () => { log.push(id); } } : null });
  const LITE = "uBOLiteRedux@raymondhill.net", FULL = "uBlock0@raymondhill.net";
  const mig = {};
  for (const [name, ids] of [["liteOnly", [LITE]], ["both", [LITE, FULL]], ["none", []], ["fullOnly", [FULL]]]) {
    Services.prefs.clearUserPref(FLAG);
    const log = [];
    const r = await PbSecurity.migrateBlocker({ manager: manager(ids, log) });
    mig[name] = { r, removed: log.join(","), flag: Services.prefs.getBoolPref(FLAG, false) };
  }
  mig.again = await PbSecurity.migrateBlocker({ manager: manager([LITE, FULL], []) });
  Services.prefs.setBoolPref(FLAG, true);
  out.migration = mig;

  // settings page
  const tab = gBrowser.addTrustedTab("about:pbsettings");
  gBrowser.selectedTab = tab;
  const doc = await waitFor(() => { const d = gBrowser.selectedBrowser.contentDocument; return d && d.getElementById("styles") && d.querySelectorAll("#styles input").length >= 6 && d; }, 20000);
  out.page = { loaded: !!doc };
  if (!doc) { out.page.html = String(gBrowser.selectedBrowser.contentDocument?.documentElement?.outerHTML).slice(0, 300); return out; }
  const w = doc.defaultView;
  out.page.system = doc.nodePrincipal.isSystemPrincipal;
  out.page.title = doc.title;
  out.page.styles = doc.querySelectorAll("#styles input").length;
  out.page.styleChecked = doc.querySelector("#styles input:checked")?.value;
  out.page.updateLine = doc.getElementById("update-line").textContent;
  out.page.securityLine = doc.getElementById("security-line").textContent;
  out.page.profileLine = doc.getElementById("profile-line").textContent;
  await sleep(400);
  out.png = shot();
  doc.querySelector('#styles input[value="paper"]').click();
  out.page.styleSet = !!(await waitFor(() => Services.prefs.getStringPref("pb.ui.style", "") == "paper", 5000));
  await sleep(600);
  out.pngPaper = shot();
  Services.prefs.setStringPref("pb.ui.style", "graphite");

  const sleepOn = doc.getElementById("sleep-on");
  const sl = { before: Services.prefs.getIntPref("pb.sleep.minutes"), shownOn: sleepOn.checked, options: doc.querySelectorAll("#sleep-minutes option").length, selected: doc.getElementById("sleep-minutes").value };
  sleepOn.click(); await sleep(250);
  sl.afterOff = Services.prefs.getIntPref("pb.sleep.minutes");
  sl.selectDisabled = doc.getElementById("sleep-minutes").disabled;
  sleepOn.click(); await sleep(250);
  sl.afterOn = Services.prefs.getIntPref("pb.sleep.minutes");
  const sel = doc.getElementById("sleep-minutes");
  sel.value = "60"; sel.dispatchEvent(new w.Event("change", { bubbles: true })); await sleep(250);
  sl.afterSelect = Services.prefs.getIntPref("pb.sleep.minutes");
  const pin = doc.getElementById("sleep-pinned");
  pin.click(); await sleep(250);
  sl.pinnedOn = Services.prefs.getBoolPref("pb.sleep.pinned", false);
  doc.getElementById("sleep-pinned").click(); await sleep(250);
  sl.pinnedOff = Services.prefs.getBoolPref("pb.sleep.pinned", false);
  out.sleep = sl;
  for (const k of ["pb.sleep.minutes", "pb.sleep.pinned", "pb.sleep.minutesWhenOn"]) Services.prefs.clearUserPref(k);

  const auto = doc.getElementById("update-auto");
  auto.click(); await sleep(250);
  out.update = { autoOff: Services.prefs.getBoolPref("pb.update.auto", true) };
  doc.getElementById("update-auto").click(); await sleep(250);
  out.update.autoBack = Services.prefs.getBoolPref("pb.update.auto", false);

  const H = w.PbHost;
  const master = { before: H.primaryPasswordSet() };
  try {
    master.set = H.changePrimaryPassword("", "pbtest-123456");
    master.afterSet = H.primaryPasswordSet();
    master.wrong = H.changePrimaryPassword("wrong-password", "zzz-zzz-zzz");
    master.afterWrong = H.primaryPasswordSet();
  } finally {
    master.remove = H.changePrimaryPassword("pbtest-123456", "");
    master.afterRemove = H.primaryPasswordSet();
  }
  out.master = master;
  gBrowser.removeTab(tab);
  return out;
})().then(r => done(JSON.stringify(r)), e => done(JSON.stringify({ error: String(e), stack: String(e.stack).slice(0, 400) })));
'@
    if (-not $stRaw) { throw 'settings page script returned nothing' }
    $st = $stRaw | ConvertFrom-Json
    if ($st.error) { throw "settings page script failed: $($st.error) $($st.stack)" }
    foreach ($pair in @(@('png', 'settings.png'), @('pngPaper', 'settings-paper.png'))) {
        if ($st.($pair[0])) { [IO.File]::WriteAllBytes((Join-Path (Get-Location) "out\$($pair[1])"), [Convert]::FromBase64String($st.($pair[0]).Substring($st.($pair[0]).IndexOf(',') + 1))) }
    }
    $results += "settings page: loaded=$($st.page.loaded) system=$($st.page.system) title='$($st.page.title)' styles=$($st.page.styles) checked=$($st.page.styleChecked) styleSet=$($st.page.styleSet)"
    $results += "settings page texts: update='$($st.page.updateLine)' security='$($st.page.securityLine)' profile='$($st.page.profileLine)'"
    $results += "settings sleep: $($st.sleep | ConvertTo-Json -Compress) update: $($st.update | ConvertTo-Json -Compress)"
    $results += "lock at start: $($st.lock | ConvertTo-Json -Compress); ad blocker clean-up: $($st.migration | ConvertTo-Json -Compress -Depth 4); master password: $($st.master | ConvertTo-Json -Compress)"
    if (-not $st.page.loaded) { throw "about:pbsettings did not render: $($st.page.html)" }
    if (-not $st.page.system) { throw 'about:pbsettings is not a privileged (chrome) page' }
    if ($st.page.styles -ne 6) { throw "settings page shows $($st.page.styles) styles, expected 6" }
    if ($st.page.styleChecked -ne 'graphite') { throw "settings page marks style '$($st.page.styleChecked)', expected graphite" }
    if (-not $st.page.styleSet) { throw 'choosing a style on the settings page did not change pb.ui.style' }
    if ($st.page.updateLine -notmatch '0\.\d+\.\d+-alpha\.\d+') { throw "update line has no version: '$($st.page.updateLine)'" }
    if ($st.page.securityLine -notlike '*Уровень защиты: строгий*') { throw "security line is wrong: '$($st.page.securityLine)'" }
    if ($st.sleep.before -ne 20 -or -not $st.sleep.shownOn -or $st.sleep.selected -ne '20') { throw "sleep controls start state is wrong: $($st.sleep | ConvertTo-Json -Compress)" }
    if ($st.sleep.afterOff -ne 0 -or -not $st.sleep.selectDisabled) { throw "turning tab sleep off did not set 0 minutes: $($st.sleep | ConvertTo-Json -Compress)" }
    if ($st.sleep.afterOn -ne 20) { throw "turning tab sleep on again did not restore 20 minutes: $($st.sleep | ConvertTo-Json -Compress)" }
    if ($st.sleep.afterSelect -ne 60) { throw "choosing 60 minutes did not save it: $($st.sleep | ConvertTo-Json -Compress)" }
    if (-not $st.sleep.pinnedOn -or $st.sleep.pinnedOff) { throw "the pinned-tabs switch does not write pb.sleep.pinned: $($st.sleep | ConvertTo-Json -Compress)" }
    if ($st.update.autoOff -or -not $st.update.autoBack) { throw "the automatic download switch does not write pb.update.auto: $($st.update | ConvertTo-Json -Compress)" }
    if ($st.lockDefault -ne $false) { throw "pb.lock.atStart default is '$($st.lockDefault)', expected false" }
    $lk = $st.lock
    if ($lk.off -ne 'off' -or $lk.noPassword -ne 'no-password' -or $lk.unlocked -ne 'unlocked' -or $lk.ok -ne 'ok' -or $lk.quitsBefore -ne 0) { throw "lock at start: wrong result for the normal cases: $($lk | ConvertTo-Json -Compress)" }
    if ($lk.cancelled -ne 'closed' -or $lk.stillLocked -ne 'closed' -or $lk.quits -ne 2) { throw "lock at start must close the browser when the password is not entered: $($lk | ConvertTo-Json -Compress)" }
    if ($lk.broken -ne 'token-error') { throw "lock at start must not lock the person out when the key token is unreadable: $($lk | ConvertTo-Json -Compress)" }
    $mg = $st.migration
    if ($mg.liteOnly.r -ne 'waiting' -or $mg.liteOnly.removed -or $mg.liteOnly.flag) { throw "ad blocker clean-up must wait while only the Lite copy exists: $($mg.liteOnly | ConvertTo-Json -Compress)" }
    if ($mg.both.r -ne 'removed' -or $mg.both.removed -ne 'uBOLiteRedux@raymondhill.net' -or -not $mg.both.flag) { throw "ad blocker clean-up must remove only the Lite copy when both exist: $($mg.both | ConvertTo-Json -Compress)" }
    if ($mg.none.r -ne 'no-lite' -or $mg.fullOnly.r -ne 'no-lite' -or $mg.again -ne 'done') { throw "ad blocker clean-up: wrong result when there is nothing to remove: $($mg | ConvertTo-Json -Compress -Depth 4)" }
    if ($st.master.set -ne 'ok' -or -not $st.master.afterSet) { throw "primary password could not be set: $($st.master | ConvertTo-Json -Compress)" }
    if ($st.master.wrong -ne 'bad-password' -or -not $st.master.afterWrong) { throw "a wrong old primary password was not rejected: $($st.master | ConvertTo-Json -Compress)" }
    if ($st.master.remove -ne 'ok' -or $st.master.afterRemove) { throw "primary password could not be removed again: $($st.master | ConvertTo-Json -Compress)" }

    # Update download: a local file server stands in for GitHub. A correct checksum is accepted, a wrong one is rejected and leaves no file.
    $srvRoot = Join-Path ([IO.Path]::GetTempPath()) 'pb-update-srv'
    Remove-Item $srvRoot -Recurse -Force -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Force "$srvRoot\good", "$srvRoot\bad" | Out-Null
    $bytes = New-Object byte[] 300000
    (New-Object Random 7).NextBytes($bytes)
    $setupGood = 'PersonalBrowser-v999.0.0-alpha.1-win64-setup.exe'
    $setupBad = 'PersonalBrowser-v999.0.0-alpha.2-win64-setup.exe'
    [IO.File]::WriteAllBytes("$srvRoot\good\$setupGood", $bytes)
    [IO.File]::WriteAllBytes("$srvRoot\bad\$setupBad", $bytes)
    $hash = (Get-FileHash "$srvRoot\good\$setupGood" -Algorithm SHA256).Hash.ToLower()
    [IO.File]::WriteAllText("$srvRoot\good\SHA256SUMS.txt", "$hash  $setupGood`n")
    [IO.File]::WriteAllText("$srvRoot\bad\SHA256SUMS.txt", ('0' * 64) + "  $setupBad`n")
    $http = Start-Process python -ArgumentList '-m', 'http.server', '18090', '--bind', '127.0.0.1', '--directory', $srvRoot -PassThru -WindowStyle Hidden
    try {
        $up2 = $null
        for ($i = 0; $i -lt 15 -and -not $up2; $i++) {
            try { $up2 = Invoke-WebRequest 'http://127.0.0.1:18090/good/SHA256SUMS.txt' -UseBasicParsing -TimeoutSec 3 } catch { Start-Sleep -Seconds 1 }
        }
        if (-not $up2) { throw 'local test file server did not start' }
        $dlRaw = Invoke-ChromeAsync @'
const done = arguments[arguments.length - 1];
(async () => {
  const { PbUpdater } = ChromeUtils.importESModule("resource:///modules/PbUpdater.sys.mjs");
  const base = "http://127.0.0.1:18090/";
  const rel = (dir, tag) => {
    const setup = "PersonalBrowser-" + tag + "-win64-setup.exe";
    return { tag_name: tag, assets: [
      { name: setup, size: 300000, browser_download_url: base + dir + "/" + setup },
      { name: "SHA256SUMS.txt", size: 100, browser_download_url: base + dir + "/SHA256SUMS.txt" } ] };
  };
  const out = {};
  const good = rel("good", "v999.0.0-alpha.1");
  const bad = rel("bad", "v999.0.0-alpha.2");
  out.assetsOk = !!PbUpdater.pickAssets(good, base);
  out.assetsForeign = !!PbUpdater.pickAssets(good);
  try { out.goodPath = await PbUpdater.download(good, { base }); } catch (e) { out.goodError = String(e); }
  out.goodExists = out.goodPath ? await IOUtils.exists(out.goodPath) : false;
  out.staged = PbUpdater.stagedTag();
  try { await PbUpdater.apply({ dryRun: true }); out.applyDry = "ok"; } catch (e) { out.applyDry = String(e.message || e); }
  try { await PbUpdater.download(bad, { base }); out.badResult = "accepted"; } catch (e) { out.badResult = String(e.message || e); }
  const badPath = PathUtils.join(PbUpdater.updateDir(), bad.tag_name, "PersonalBrowser-v999.0.0-alpha.2-win64-setup.exe");
  out.badLeft = await IOUtils.exists(badPath);
  out.stagedAfterBad = PbUpdater.stagedTag();
  out.cmd = PbUpdater.installCommand("C:\\x\\setup.exe").args;
  await PbUpdater.cleanup();
  out.keptNewer = out.goodPath ? await IOUtils.exists(out.goodPath) : false;
  Services.prefs.clearUserPref("pb.update.staged");
  Services.prefs.clearUserPref("pb.update.stagedPath");
  await PbUpdater.cleanup();
  out.removedOld = out.goodPath ? !(await IOUtils.exists(out.goodPath)) : false;
  return out;
})().then(r => done(JSON.stringify(r)), e => done(JSON.stringify({ error: String(e) })));
'@
        if (-not $dlRaw) { throw 'update download script returned nothing' }
        $dl = $dlRaw | ConvertFrom-Json
        if ($dl.error) { throw "update download script failed: $($dl.error)" }
        $results += "update download: $($dl | ConvertTo-Json -Compress)"
        if (-not $dl.assetsOk) { throw 'update download: installer and checksum assets were not recognised' }
        if ($dl.assetsForeign) { throw 'update download: files outside the project releases would be accepted' }
        if ($dl.goodError -or -not $dl.goodExists) { throw "update download: a correct file was not accepted: $($dl.goodError)" }
        if ($dl.staged -ne 'v999.0.0-alpha.1') { throw "update download: staged version is '$($dl.staged)'" }
        if ($dl.applyDry -ne 'ok' -and $dl.applyDry -notlike '*portable*') { throw "update install (dry run) failed unexpectedly: $($dl.applyDry)" }
        if ($dl.badResult -notlike '*does not match*') { throw "update download: a file with a wrong checksum was not rejected: $($dl.badResult)" }
        if ($dl.badLeft) { throw 'update download: a rejected file was left on disk' }
        if ($dl.stagedAfterBad -ne 'v999.0.0-alpha.1') { throw "update download: a rejected file changed the staged version to '$($dl.stagedAfterBad)'" }
        if ($dl.cmd -notcontains '/RELAUNCH' -or $dl.cmd -notcontains '/VERYSILENT') { throw "update install command is wrong: $($dl.cmd -join ' ')" }
        if (-not $dl.keptNewer -or -not $dl.removedOld) { throw "update clean-up: keptNewer=$($dl.keptNewer) removedOld=$($dl.removedOld)" }
    }
    finally {
        if ($http) { Stop-Process -Id $http.Id -Force -ErrorAction SilentlyContinue }
    }

    # Start page: about:newtab and about:home are answered by our page (about:pbstart); it must render, show the
    # shortcuts with pictures, accept a new shortcut, and open only web / about addresses.
    $spRaw = Invoke-ChromeAsync @'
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
  const out = { pages: {} };
  for (const addr of ["about:newtab", "about:home", "about:pbstart"]) {
    const tab = gBrowser.addTrustedTab(addr);
    gBrowser.selectedTab = tab;
    const doc = await waitFor(() => { const d = gBrowser.selectedBrowser.contentDocument; return d && d.documentElement.dataset.ready == "true" && d; }, 25000);
    const r = { loaded: !!doc };
    if (doc) {
      await sleep(1500);
      r.system = doc.nodePrincipal.isSystemPrincipal;
      r.title = doc.title;
      r.tiles = doc.querySelectorAll("#tiles li").length;
      r.art = doc.querySelectorAll("#tiles .icon.art").length;
      r.artShown = [...doc.querySelectorAll("#tiles .icon.art img")].filter(i => !i.hidden && i.naturalWidth > 0).length;
      r.clock = doc.getElementById("clock").textContent;
      r.engine = doc.getElementById("engine").textContent;
      r.placeholder = doc.getElementById("q").placeholder;
      r.branded = /Firefox|Mozilla|Nightly/i.test(doc.body.textContent);
      r.mozillaPicture = [...doc.querySelectorAll("#tiles img")].some(i => /mozilla|firefox/i.test(i.src));
    } else {
      r.html = String(gBrowser.selectedBrowser.contentDocument?.documentElement?.outerHTML).slice(0, 300);
    }
    out.pages[addr] = r;
    if (addr == "about:newtab" && doc) {
      out.png = shot();
      // diagnostics: does the search service answer, in the browser window and inside the page, and does the
      // icon service know the default sites?
      const diag = {};
      const probe = async (label, win) => {
        const r = {};
        try {
          const S = win.ChromeUtils.importESModule("moz-src:///toolkit/components/search/SearchService.sys.mjs").SearchService;
          await S.init(); r.init = "ok";
          const e = await S.getDefault(); r.def = e.name;
          r.sub = e.getSubmission("hello world").uri.spec;
          r.n = (await S.getEngines()).length;
        } catch (x) { r.error = String(x).slice(0, 300); }
        diag[label] = r;
      };
      await probe("chrome", window);
      await probe("page", doc.defaultView);
      diag.pageError = doc.documentElement.dataset.searchError || "";
      try {
        const { PlacesUtils } = ChromeUtils.importESModule("resource://gre/modules/PlacesUtils.sys.mjs");
        for (const u of ["https://github.com/", "https://ru.wikipedia.org/"]) {
          const f = await PlacesUtils.favicons.getFaviconForPage(Services.io.newURI(u));
          diag["icon " + u] = f ? f.uri.spec : null;
        }
      } catch (x) { diag.iconError = String(x).slice(0, 300); }
      out.diag = diag;
      const w = doc.defaultView;
      const P = w.PbStart;
      out.resolve = {
        site: JSON.stringify(P.resolveInput("example.org")),
        words: JSON.stringify(P.resolveInput("hello world")),
        script: JSON.stringify(P.resolveInput("javascript:alert(1)")),
        data: JSON.stringify(P.resolveInput("data:text/html,x")),
        file: JSON.stringify(P.resolveInput("file:///c:/x")),
        about: JSON.stringify(P.resolveInput("about:config")),
        empty: JSON.stringify(P.resolveInput("   ")),
      };
      // opening goes through the browser window: record instead of loading anything
      const win = Services.wm.getMostRecentWindow("navigator:browser");
      const original = win.openTrustedLinkIn;
      const opened = [];
      win.openTrustedLinkIn = (u, where) => { opened.push([u, where]); };
      out.submitWords = await P.submitSearch("hello world");
      out.submitSite = await P.submitSearch("example.org");
      out.submitScript = await P.submitSearch("javascript:alert(1)");
      doc.querySelector("#tiles a.tile").click();
      win.openTrustedLinkIn = original;
      out.opened = opened;

      // add and remove a shortcut
      const before = doc.querySelectorAll("#tiles li").length;
      doc.getElementById("edit").click();
      doc.getElementById("add-url").value = "javascript:alert(1)";
      doc.getElementById("add").requestSubmit();
      out.badAddError = doc.getElementById("add-error").textContent;
      out.badAddCount = doc.querySelectorAll("#tiles li").length;
      doc.getElementById("add-url").value = "example.org";
      doc.getElementById("add-title").value = "Пример";
      doc.getElementById("add").requestSubmit();
      out.afterAdd = doc.querySelectorAll("#tiles li").length;
      out.stored = Services.prefs.getStringPref("pb.start.shortcuts", "").includes("example.org");
      doc.querySelector("#tiles li:last-child .remove").click();
      out.afterRemove = doc.querySelectorAll("#tiles li").length;
      out.before = before;
      doc.getElementById("reset").click();
      out.afterReset = doc.querySelectorAll("#tiles li").length;
      out.resetCleared = !Services.prefs.prefHasUserValue("pb.start.shortcuts");
      doc.getElementById("edit").click();
    }
    gBrowser.removeTab(tab);
  }
  // the new tab command itself (Ctrl+T) must land on our page too
  try {
    BrowserCommands.openTab();
    const t = gBrowser.selectedTab;
    const d = await waitFor(() => { const x = gBrowser.selectedBrowser.contentDocument; return x && x.documentElement.dataset.ready == "true" && x; }, 15000);
    out.newTabCommand = { uri: gBrowser.selectedBrowser.currentURI.spec, ours: !!d };
    gBrowser.removeTab(t);
  } catch (e) { out.newTabCommand = { error: String(e) }; }
  return out;
})().then(r => done(JSON.stringify(r)), e => done(JSON.stringify({ error: String(e), stack: String(e.stack).slice(0, 400) })));
'@
    if (-not $spRaw) { throw 'start page script returned nothing' }
    $sp = $spRaw | ConvertFrom-Json
    if ($sp.error) { throw "start page script failed: $($sp.error) $($sp.stack)" }
    if ($sp.png) { [IO.File]::WriteAllBytes((Join-Path (Get-Location) "out\startpage.png"), [Convert]::FromBase64String($sp.png.Substring($sp.png.IndexOf(',') + 1))) }
    Publish-Note notice 'Start page diagnostics' ($sp.diag | ConvertTo-Json -Compress -Depth 5)
    $results += "start page: $($sp.pages | ConvertTo-Json -Compress -Depth 4)"
    $results += "start page behaviour: resolve=$($sp.resolve | ConvertTo-Json -Compress) opened=$($sp.opened | ConvertTo-Json -Compress) submit=[$($sp.submitWords)] [$($sp.submitSite)] [$($sp.submitScript)] add: before=$($sp.before) bad=$($sp.badAddCount) '$($sp.badAddError)' added=$($sp.afterAdd) stored=$($sp.stored) removed=$($sp.afterRemove) reset=$($sp.afterReset)/$($sp.resetCleared)"
    foreach ($addr in 'about:newtab', 'about:home', 'about:pbstart') {
        $pg = $sp.pages.$addr
        if (-not $pg.loaded) { throw "$addr did not render our start page: $($pg.html)" }
        if (-not $pg.system) { throw "$addr is not a privileged (chrome) page" }
        if ($pg.title -ne 'Новая вкладка') { throw "$addr title is '$($pg.title)'" }
        if ($pg.tiles -ne 7) { throw "${addr} shows $($pg.tiles) shortcuts, expected 7" }
        if ($pg.art -lt 3 -or $pg.artShown -lt 3) { throw "${addr}: site pictures art=$($pg.art) shown=$($pg.artShown), expected at least 3" }
        if ($pg.clock -notmatch '^\d{2}:\d{2}$') { throw "$addr clock reads '$($pg.clock)'" }
        if (-not $pg.engine) { throw "${addr} does not name the search engine (page error: '$($sp.diag.pageError)')" }
        if ($pg.branded) { throw "$addr mentions Firefox, Mozilla or Nightly" }
        if ($pg.mozillaPicture) { throw "$addr shows a Mozilla picture" }
    }
    if ($sp.newTabCommand.error -or $sp.newTabCommand.uri -ne 'about:newtab' -or -not $sp.newTabCommand.ours) { throw "the new tab command did not land on our page: $($sp.newTabCommand | ConvertTo-Json -Compress)" }
    if ($sp.resolve.site -ne '{"url":"https://example.org/"}') { throw "typed site resolves to $($sp.resolve.site)" }
    if ($sp.resolve.words -notlike '{"search":*') { throw "typed words resolve to $($sp.resolve.words)" }
    foreach ($bad in 'script', 'data', 'file') { if ($sp.resolve.$bad -notlike '{"search":*') { throw "an address of kind '$bad' would be opened: $($sp.resolve.$bad)" } }
    if ($sp.resolve.empty -ne 'null') { throw "an empty line resolves to $($sp.resolve.empty)" }
    if (@($sp.opened | Where-Object { $_[0] -notmatch '^(https?:|about:)' }).Count -gt 0) { throw "something other than a web or about address was opened: $($sp.opened | ConvertTo-Json -Compress)" }
    if (@($sp.opened | Where-Object { $_[0] -like 'https://example.org/*' }).Count -lt 1) { throw "typing a site address did not open it: $($sp.opened | ConvertTo-Json -Compress)" }
    if (@($sp.opened | Where-Object { $_[0] -like 'https://ru.wikipedia.org/*' }).Count -lt 1) { throw "clicking the first shortcut did not open it: $($sp.opened | ConvertTo-Json -Compress)" }
    if ($sp.submitScript -like 'url:*') { throw "a javascript: line was opened as an address: $($sp.submitScript)" }
    if ($sp.submitWords -notlike 'search:https://*q=hello*world*' -and $sp.submitWords -notlike 'search:https://*hello*world*') { throw "a typed phrase did not turn into a search address: '$($sp.submitWords)' (page error: '$($sp.diag.pageError)')" }
    if (-not $sp.diag.page.def -or $sp.diag.page.n -lt 1) { throw "the search module does not answer inside the page: $($sp.diag.page | ConvertTo-Json -Compress)" }
    if ($sp.badAddCount -ne $sp.before -or -not $sp.badAddError) { throw 'a javascript: address was accepted as a shortcut' }
    if ($sp.afterAdd -ne $sp.before + 1 -or -not $sp.stored) { throw "a shortcut was not added: $($sp.before) -> $($sp.afterAdd), stored=$($sp.stored)" }
    if ($sp.afterRemove -ne $sp.before) { throw "a shortcut was not removed: $($sp.afterRemove)" }
    if ($sp.afterReset -ne 7 -or -not $sp.resetCleared) { throw "reset left $($sp.afterReset) shortcuts, cleared=$($sp.resetCleared)" }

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
    taskbarGroup: (() => { try { return Cc["@mozilla.org/windows-taskbar;1"].getService(Ci.nsIWinTaskbar).defaultGroupId; } catch (e) { return "error " + e; } })(),
    policies,
  };
})().then(done, e => done({ error: String(e) }));
'@
    if ($id.error) { throw "identity script failed: $($id.error)" }
    $results += "identity: name=$($id.name) locale=$($id.locale) requested=$($id.requested -join ',') brand='$($id.brand)'"
    Publish-Note notice 'App data' "name=$($id.name) vendor='$($id.vendor)' appData=$($id.appData) profile=$($id.profD) taskbarGroup=$($id.taskbarGroup)"
    if ($ExpectOwnAppData -and $id.appData -notlike '*\PersonalBrowser') { throw "app data folder is $($id.appData), not our own PersonalBrowser folder" }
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
    # An add-on that came with the browser can be removed, and stays removed after a restart.
    if ($ProfileDir) {
        $rm = Invoke-ChromeAsync @'
const done = arguments[arguments.length - 1];
(async () => {
  const id = "uBlock0@raymondhill.net";
  const a = await AddonManager.getAddonByID(id);
  if (!a) return { present: false };
  const can = !!(a.permissions & AddonManager.PERM_CAN_UNINSTALL);
  await a.uninstall();
  await new Promise(r => window.setTimeout(r, 1500));
  return { present: true, can, goneNow: !(await AddonManager.getAddonByID(id)), flag: Services.prefs.getBoolPref("extensions.installedDistroAddon." + id, null) };
})().then(done, e => done({ error: String(e) }));
'@
        if ($rm.error) { throw "ad blocker removal script failed: $($rm.error)" }
        if (-not $rm.present -or -not $rm.can -or -not $rm.goneNow) { throw "uBlock Origin could not be removed: $($rm | ConvertTo-Json -Compress)" }
        Stop-Browser
        $null = Start-Browser
        Set-Context 'chrome'
        Start-Sleep -Seconds 15
        $rm2 = Invoke-ChromeAsync @'
const done = arguments[arguments.length - 1];
(async () => {
  const id = "uBlock0@raymondhill.net";
  return { present: !!(await AddonManager.getAddonByID(id)), flag: Services.prefs.getBoolPref("extensions.installedDistroAddon." + id, null) };
})().then(done, e => done({ error: String(e) }));
'@
        if ($rm2.error) { throw "ad blocker check after restart failed: $($rm2.error)" }
        $results += "uBlock Origin removal: before restart $($rm | ConvertTo-Json -Compress); after restart $($rm2 | ConvertTo-Json -Compress)"
        if ($rm2.present) { throw 'uBlock Origin came back after the person removed it and the browser restarted' }
    }
    else { Publish-Note warning 'Add-on removal' 'skipped: no profile folder given, a restart cannot be tested' }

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
