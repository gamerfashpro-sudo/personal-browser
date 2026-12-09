# Starts the built browser through geckodriver (preinstalled on GitHub runners),
# opens real sites and checks version and page titles.
param([Parameter(Mandatory)][string]$Binary, [Parameter(Mandatory)][string]$ExpectedVersion)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/common.ps1"

$driver = Start-Process (Join-Path $env:GECKOWEBDRIVER geckodriver.exe) -ArgumentList '--port', '4444' -PassThru
$base = 'http://127.0.0.1:4444'
$session = $null
try {
    $body = @{ capabilities = @{ alwaysMatch = @{ 'moz:firefoxOptions' = @{ binary = $Binary; args = @('-headless') } } } } |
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
