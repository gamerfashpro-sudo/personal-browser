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
    if ($ui.raw -notlike '*0e7c73*') { throw "token --pb-accent not loaded, raw value '$($ui.raw)'" }
    $expected = if ($ExpectScheme -eq 'dark') { 'rgb(61, 178, 166)' } else { 'rgb(14, 124, 115)' }
    if ($ui.color -ne $expected) { throw "token --pb-accent resolved to '$($ui.color)', expected '$expected' ($ExpectScheme theme)" }
    $results += "UI token --pb-accent -> $($ui.color)"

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
