# Diagnostics on a finished build (no fixes here): three problems reported on a real PC.
# A: toolbar layout after a restart (graceful quit and hard kill)
# B: an extension registered in the Windows registry by another program (like Adobe Acrobat does for Firefox)
# C: are site icons stored (start page shortcuts show letters instead of icons)
param(
    [Parameter(Mandatory)][string]$Binary,
    [string]$StockBinary = '',
    [string]$Work = "$env:RUNNER_TEMP\repro",
    [string[]]$Sections = @('A', 'B', 'C')
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/common.ps1"
$base = 'http://127.0.0.1:4444'
$script:driver = $null
$script:session = $null
New-Item -ItemType Directory -Force $Work | Out-Null

function Start-Browser([string]$Exe, [string]$Profile, [hashtable]$Prefs = @{}) {
    $script:driver = Start-Process (Join-Path $env:GECKOWEBDRIVER geckodriver.exe) -ArgumentList '--port', '4444', '--allow-system-access' -PassThru
    Start-Sleep -Seconds 3
    $opts = @{ binary = $Exe; args = @('-headless', '-width', '1280', '-height', '800', '-profile', $Profile) }
    $p = @{ 'intl.locale.requested' = 'ru'; 'extensions.installDistroAddons' = $true }
    foreach ($k in $Prefs.Keys) { $p[$k] = $Prefs[$k] }
    $opts.prefs = $p
    $body = @{ capabilities = @{ alwaysMatch = @{ 'moz:firefoxOptions' = $opts } } } | ConvertTo-Json -Depth 6
    $new = Invoke-RestMethod "$base/session" -Method Post -Body $body -ContentType 'application/json' -TimeoutSec 240
    $script:session = "$base/session/$($new.value.sessionId)"
    Invoke-RestMethod "$($script:session)/timeouts" -Method Post -Body (@{ script = 120000 } | ConvertTo-Json) -ContentType 'application/json' | Out-Null
    Invoke-RestMethod "$($script:session)/moz/context" -Method Post -Body (@{ context = 'chrome' } | ConvertTo-Json) -ContentType 'application/json' | Out-Null
}
function Stop-Browser([switch]$Kill) {
    if ($Kill) {
        # simulate a crash or a forced end of the process
        Get-Process firefox -ErrorAction SilentlyContinue | Stop-Process -Force
    } elseif ($script:session) { try { Invoke-RestMethod $script:session -Method Delete -TimeoutSec 60 | Out-Null } catch {} }
    if ($script:driver) { Stop-Process -Id $script:driver.Id -Force -ErrorAction SilentlyContinue }
    $script:session = $null; $script:driver = $null
    Start-Sleep -Seconds 4
}
function Invoke-ChromeAsync([string]$Code) {
    $payload = @{ args = @(); script = $Code } | ConvertTo-Json
    (Invoke-RestMethod "$($script:session)/execute/async" -Method Post -Body $payload -ContentType 'application/json' -TimeoutSec 100).value
}
function Wait-Ready { Start-Sleep -Seconds 8 }
$report = [ordered]@{}

# ---------- A: toolbar layout ----------
if ($Sections -contains 'A') {
$profA = Join-Path $Work 'profA'; New-Item -ItemType Directory -Force $profA | Out-Null
$readLayout = @'
const done = arguments[arguments.length - 1];
(async () => {
  const { CustomizableUI } = ChromeUtils.importESModule("moz-src:///browser/components/customizableui/CustomizableUI.sys.mjs");
  done(JSON.stringify({
    navbar: CustomizableUI.getWidgetIdsInArea("nav-bar"),
    state: Services.prefs.getStringPref("browser.uiCustomization.state", "").length,
    profile: PathUtils.profileDir,
  }));
})();
'@
$mutate = @'
const done = arguments[arguments.length - 1];
(async () => {
  const { CustomizableUI } = ChromeUtils.importESModule("moz-src:///browser/components/customizableui/CustomizableUI.sys.mjs");
  const before = CustomizableUI.getWidgetIdsInArea("nav-bar");
  CustomizableUI.moveWidgetWithinArea("pb-security-button", 0);
  const victim = before.find(id => /^(downloads-button|fxa-toolbar-menu-button|unified-extensions-button)$/.test(id));
  if (victim) CustomizableUI.removeWidgetFromArea(victim);
  done(JSON.stringify({ victim, after: CustomizableUI.getWidgetIdsInArea("nav-bar") }));
})();
'@
try {
    Start-Browser $Binary $profA; Wait-Ready
    $a0 = Invoke-ChromeAsync $readLayout | ConvertFrom-Json
    $m = Invoke-ChromeAsync $mutate | ConvertFrom-Json
    Start-Sleep -Seconds 3
    Stop-Browser
    Start-Browser $Binary $profA; Wait-Ready
    $a1 = Invoke-ChromeAsync $readLayout | ConvertFrom-Json
    $report.A_graceful = [ordered]@{ first = ($a0.navbar -join ','); changedTo = ($m.after -join ','); removed = $m.victim; afterRestart = ($a1.navbar -join ','); kept = (($m.after -join ',') -eq ($a1.navbar -join ',')); profile = $a1.profile }
    # second change, then a hard kill
    $m2 = Invoke-ChromeAsync $mutate | ConvertFrom-Json
    Start-Sleep -Seconds 3
    Stop-Browser -Kill
    Start-Browser $Binary $profA; Wait-Ready
    $a2 = Invoke-ChromeAsync $readLayout | ConvertFrom-Json
    $report.A_hardkill = [ordered]@{ changedTo = ($m2.after -join ','); afterRestart = ($a2.navbar -join ','); kept = (($m2.after -join ',') -eq ($a2.navbar -join ',')) }
} catch { $report.A_error = $_.Exception.Message } finally { Stop-Browser }
}

# ---------- B: extension registered in the registry ----------
if ($Sections -contains 'B') {
$xpi = Join-Path $Work 'sideload.xpi'
try {
    Invoke-WebRequest 'https://addons.mozilla.org/firefox/downloads/latest/darkreader/latest.xpi' -OutFile $xpi -UserAgent 'Mozilla/5.0' -MaximumRedirection 5
    $id = 'addon@darkreader.org'
    $key = 'HKCU:\SOFTWARE\Mozilla\Firefox\Extensions'
    New-Item -Path $key -Force | Out-Null
    New-ItemProperty -Path $key -Name $id -Value $xpi -PropertyType String -Force | Out-Null
    $probe = @'
const done = arguments[arguments.length - 1];
(async () => {
  const { AddonManager } = ChromeUtils.importESModule("resource://gre/modules/AddonManager.sys.mjs");
  const a = await AddonManager.getAddonByID("addon@darkreader.org");
  done(JSON.stringify(a ? { found: true, scope: a.scope, active: a.isActive, userDisabled: a.userDisabled, canUninstall: !!(a.permissions & AddonManager.PERM_CAN_UNINSTALL), signedState: a.signedState, scopesPref: Services.prefs.getIntPref("extensions.enabledScopes", -1), autoDisable: Services.prefs.getIntPref("extensions.autoDisableScopes", -1) } : { found: false, scopesPref: Services.prefs.getIntPref("extensions.enabledScopes", -1) }));
})();
'@
    $profB = Join-Path $Work 'profB'; New-Item -ItemType Directory -Force $profB | Out-Null
    # geckodriver writes enabledScopes=5 and autoDisableScopes=0 as test prefs; use the real shipped values for the first run
    Start-Browser $Binary $profB @{ 'extensions.enabledScopes' = 31; 'extensions.autoDisableScopes' = 15 }; Wait-Ready
    $report.B_default = Invoke-ChromeAsync $probe | ConvertFrom-Json
    Stop-Browser
    $profB2 = Join-Path $Work 'profB2'; New-Item -ItemType Directory -Force $profB2 | Out-Null
    Start-Browser $Binary $profB2 @{ 'extensions.enabledScopes' = 5; 'extensions.autoDisableScopes' = 15 }; Wait-Ready
    $report.B_scopes5 = Invoke-ChromeAsync $probe | ConvertFrom-Json
    Stop-Browser
    Remove-ItemProperty -Path $key -Name $id -ErrorAction SilentlyContinue
} catch { $report.B_error = $_.Exception.Message } finally { Stop-Browser }
}

# ---------- C: site icons and the start page ----------
if ($Sections -contains 'C') {
$srv = Start-Process python -ArgumentList (Join-Path $PSScriptRoot 'icon-server.py'), '18090' -PassThru -WindowStyle Hidden
Start-Sleep -Seconds 2
function Test-Icons([string]$Exe, [string]$Label, [hashtable]$Prefs = @{}) {
    $prof = Join-Path $Work ("profC-" + $Label); New-Item -ItemType Directory -Force $prof | Out-Null
    try {
        Start-Browser $Exe $prof $Prefs; Wait-Ready
        $js = @'
const done = arguments[arguments.length - 1];
(async () => {
  const { PlacesUtils } = ChromeUtils.importESModule("resource://gre/modules/PlacesUtils.sys.mjs");
  const sleep = ms => new Promise(r => window.setTimeout(r, ms));
  const out = {};
  const prefs = {};
  for (const n of ["browser.chrome.site_icons", "browser.chrome.favicons", "places.history.enabled", "privacy.resistFingerprinting", "privacy.trackingprotection.enabled", "privacy.history.custom", "privacy.sanitize.sanitizeOnShutdown", "browser.contentblocking.category", "network.cookie.cookieBehavior", "privacy.firstparty.isolate"]) {
    try { const t = Services.prefs.getPrefType(n); prefs[n] = t == 32 ? Services.prefs.getStringPref(n) : t == 64 ? Services.prefs.getIntPref(n) : t == 128 ? Services.prefs.getBoolPref(n) : "unset"; } catch (e) { prefs[n] = "err"; }
  }
  out.prefs = prefs;
  for (const url of ["http://127.0.0.1:18090/", "http://127.0.0.1:18090/plain", "https://github.com/", "https://ru.wikipedia.org/"]) {
    const tab = gBrowser.addTrustedTab(url);
    const r = { tabImage: null, stored: null };
    for (let i = 0; i < 60; i++) {
      await sleep(500);
      r.tabImage = tab.image ? String(tab.image).slice(0, 60) : null;
      try { const f = await PlacesUtils.favicons.getFaviconForPage(Services.io.newURI(url)); r.stored = f ? f.uri.spec.slice(0, 60) : null; } catch (e) { r.stored = null; }
      if (r.stored && r.tabImage) break;
    }
    out[url] = r;
    gBrowser.removeTab(tab);
  }
  done(JSON.stringify(out));
})();
'@
        $r = Invoke-ChromeAsync $js | ConvertFrom-Json
        $report["C_$Label"] = $r
        # visit a few sites several times so they become top sites, then look at the real start page
        Invoke-RestMethod "$($script:session)/moz/context" -Method Post -Body (@{ context = 'content' } | ConvertTo-Json) -ContentType 'application/json' | Out-Null
        foreach ($round in 1..3) {
            foreach ($u in 'http://127.0.0.1:18090/', 'http://127.0.0.1:18090/plain', 'https://github.com/', 'https://ru.wikipedia.org/', 'https://addons.mozilla.org/ru/firefox/', 'https://example.org/') {
                try { Invoke-RestMethod "$($script:session)/url" -Method Post -Body (@{ url = $u } | ConvertTo-Json) -ContentType 'application/json' -TimeoutSec 60 | Out-Null } catch {}
            }
        }
        Invoke-RestMethod "$($script:session)/url" -Method Post -Body (@{ url = 'about:newtab' } | ConvertTo-Json) -ContentType 'application/json' -TimeoutSec 60 | Out-Null
        Start-Sleep -Seconds 10
        $png = (Invoke-RestMethod "$($script:session)/screenshot" -TimeoutSec 60).value
        New-Item -ItemType Directory -Force out | Out-Null
        [IO.File]::WriteAllBytes((Join-Path (Get-Location) "out\newtab-$Label.png"), [Convert]::FromBase64String($png))
    } catch { $report["C_${Label}_error"] = $_.Exception.Message } finally { Stop-Browser }
}
Test-Icons $Binary 'ours'
if ($StockBinary) { Test-Icons $StockBinary 'stock' }
Stop-Process -Id $srv.Id -Force -ErrorAction SilentlyContinue
}

$json = $report | ConvertTo-Json -Depth 8
New-Item -ItemType Directory -Force out | Out-Null
$json | Set-Content out/repro.json
foreach ($k in $report.Keys) { Publish-Note notice "Repro $k" (($report[$k] | ConvertTo-Json -Depth 6 -Compress)) }
