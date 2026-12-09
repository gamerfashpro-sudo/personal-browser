# Starts the built browser through geckodriver (preinstalled on GitHub runners),
# opens real sites and checks version and page titles.
param([Parameter(Mandatory)][string]$Binary, [Parameter(Mandatory)][string]$ExpectedVersion, [ValidateSet('dark','light')][string]$ExpectScheme = 'dark')
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/common.ps1"

$driver = Start-Process (Join-Path $env:GECKOWEBDRIVER geckodriver.exe) -ArgumentList '--port', '4444', '--allow-system-access' -PassThru
$base = 'http://127.0.0.1:4444'
$session = $null
try {
    $body = @{ capabilities = @{ alwaysMatch = @{ 'moz:firefoxOptions' = @{ binary = $Binary; args = @('-headless', '-width', '1280', '-height', '800') } } } } |
        ConvertTo-Json -Depth 6
    Start-Sleep -Seconds 3
    $new = Invoke-RestMethod "$base/session" -Method Post -Body $body -ContentType 'application/json' -TimeoutSec 180
    $session = "$base/session/$($new.value.sessionId)"
    $version = $new.value.capabilities.browserVersion
    if ($version -ne $ExpectedVersion) { throw "browser version $version, expected $ExpectedVersion" }

    $results = @("browserVersion=$version")
    $sites = @(
        @{ url = 'https://example.com/'; title = 'Example Domain' },
        @{ url = 'https://ru.wikipedia.org/'; title = 'Википедия' }
    )
    foreach ($site in $sites) {
        Invoke-RestMethod "$session/url" -Method Post -Body (@{ url = $site.url } | ConvertTo-Json) -ContentType 'application/json' -TimeoutSec 120 | Out-Null
        $title = (Invoke-RestMethod "$session/title" -TimeoutSec 60).value
        if ($title -notlike "*$($site.title)*") { throw "$($site.url): unexpected title '$title'" }
        $results += "$($site.url) -> '$title'"
    }
    # Browser UI (chrome context): our design tokens must be loaded and must resolve to a real color.
    Invoke-RestMethod "$session/moz/context" -Method Post -Body (@{ context = 'chrome' } | ConvertTo-Json) -ContentType 'application/json' | Out-Null
    $probe = @{ args = @(); script = @'
const d = document.createElement("div");
document.documentElement.appendChild(d);
d.style.color = "var(--pb-accent)";
const color = getComputedStyle(d).color;
d.remove();
return { doc: document.documentURI, raw: getComputedStyle(document.documentElement).getPropertyValue("--pb-accent").trim(), color };
'@ } | ConvertTo-Json
    $ui = (Invoke-RestMethod "$session/execute/sync" -Method Post -Body $probe -ContentType 'application/json' -TimeoutSec 60).value
    # Snapshot of the browser window itself (UI only: page content lives in another process and is not drawn).
    $shotScript = @{ args = @(); script = @'
const c = document.createElementNS("http://www.w3.org/1999/xhtml", "canvas");
c.width = window.innerWidth; c.height = window.innerHeight;
c.getContext("2d").drawWindow(window, 0, 0, c.width, c.height, "rgb(128,128,128)");
return c.toDataURL("image/png");
'@ } | ConvertTo-Json
    $dataUrl = (Invoke-RestMethod "$session/execute/sync" -Method Post -Body $shotScript -ContentType 'application/json' -TimeoutSec 60).value
    [IO.File]::WriteAllBytes((Join-Path (Get-Location) 'out\window-ui.png'), [Convert]::FromBase64String($dataUrl.Substring($dataUrl.IndexOf(',') + 1)))

    if ($ui.doc -ne 'chrome://browser/content/browser.xhtml') { throw "unexpected chrome document: $($ui.doc)" }
    if ($ui.raw -notlike '*0e7c73*') { throw "token --pb-accent not loaded, raw value '$($ui.raw)'" }
    $expected = if ($ExpectScheme -eq 'dark') { 'rgb(61, 178, 166)' } else { 'rgb(14, 124, 115)' }
    if ($ui.color -ne $expected) { throw "token --pb-accent resolved to '$($ui.color)', expected '$expected' ($ExpectScheme theme)" }
    $results += "UI token --pb-accent: $($ui.raw) -> $($ui.color)"
    Invoke-RestMethod "$session/moz/context" -Method Post -Body (@{ context = 'content' } | ConvertTo-Json) -ContentType 'application/json' | Out-Null
    $png = (Invoke-RestMethod "$session/screenshot" -TimeoutSec 60).value
    [IO.File]::WriteAllBytes((Join-Path (Get-Location) 'out\wikipedia.png'), [Convert]::FromBase64String($png))
    Publish-Note notice 'Browser check' ($results -join "`n")
}
catch {
    Publish-Note error 'Browser check' "$_"
    exit 1
}
finally {
    if ($session) { try { Invoke-RestMethod $session -Method Delete -TimeoutSec 30 | Out-Null } catch {} }
    Stop-Process -Id $driver.Id -Force -ErrorAction SilentlyContinue
}
