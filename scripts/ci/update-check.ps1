# Update-in-place check of the installer, shared by the full build and the fast installer test.
# Same steps as the built-in updater: stale program files go away, the profile stays, and the browser
# comes back by itself. Every fact is reported, so a failure can be read from the annotations.
param(
    [Parameter(Mandatory)][string]$Installer,
    [Parameter(Mandatory)][string]$Dir
)
. "$PSScriptRoot/common.ps1"

$profile = "$env:APPDATA\PersonalBrowser\Profile"
$failures = New-Object System.Collections.Generic.List[string]
function Fail([string]$Text) { $failures.Add($Text); Publish-Note error 'Update install' $Text }

function Get-Browsers {
    @(Get-CimInstance Win32_Process -Filter "Name='firefox.exe'" | Where-Object { $_.ExecutablePath -like "$Dir\*" })
}
function Stop-Browsers {
    Get-Browsers | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    Start-Sleep -Seconds 2
    Remove-Item "$profile\parent.lock", "$profile\lock" -Force -ErrorAction SilentlyContinue
}
function Wait-Browser([int]$Seconds) {
    for ($i = 0; $i -lt $Seconds; $i++) {
        Start-Sleep -Seconds 1
        if ((Get-Browsers).Count -gt 0 -and (Test-Path "$profile\parent.lock")) { return $true }
    }
    return $false
}
function Show-State([string]$Title) {
    $procs = @(Get-Browsers | ForEach-Object { $c = "$($_.CommandLine)"; if ($c.Length -gt 220) { $c = $c.Substring(0, 220) }; "pid $($_.ProcessId) parent $($_.ParentProcessId): $c" })
    $lock = Test-Path "$profile\parent.lock"
    $roots = (Get-ChildItem "$env:APPDATA\PersonalBrowser" -Force -ErrorAction SilentlyContinue | ForEach-Object Name) -join ', '
    Publish-Note notice $Title ("browser processes: $($procs.Count); parent.lock: $lock; in APPDATA\PersonalBrowser: $roots`n" + ($procs -join "`n"))
    # Where is the browser really keeping its profile? Look for the lock files and ini files it writes.
    $found = foreach ($root in @($env:APPDATA, $env:LOCALAPPDATA)) {
        Get-ChildItem $root -Recurse -Force -Depth 5 -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -in 'parent.lock', 'prefs.js', 'profiles.ini', 'installs.ini', 'compatibility.ini' -and $_.FullName -notlike '*\Temp\*' } |
            ForEach-Object { "$($_.FullName)  $($_.LastWriteTimeUtc.ToString('HH:mm:ss'))" }
    }
    Publish-Note notice "$Title (files)" (@($found) -join "`n")
}

$iniLines = (Get-Content "$Dir\application.ini" | Where-Object { $_ -match '^(\[|Name=|Vendor=|Profile=|RemotingName=|Version=)' }) -join '; '
Publish-Note notice 'Installed application.ini' "$iniLines; size $((Get-Item "$Dir\application.ini").Length); firefox.exe $((Get-Item "$Dir\firefox.exe").VersionInfo.FileVersion)"
'keep' | Set-Content "$profile\pb-marker.txt"
'old' | Set-Content "$Dir\stray-old.dll"
New-Item -ItemType Directory -Force "$Dir\browser\stray-old" | Out-Null
'old' | Set-Content "$Dir\browser\stray-old\x.txt"
$foreignIni = "$env:APPDATA\Mozilla\Firefox\profiles.ini"
$foreignBefore = if (Test-Path $foreignIni) { (Get-Item $foreignIni).LastWriteTimeUtc.Ticks } else { 0 }
Stop-Browsers

# 1. The update, started the way the built-in updater starts it.
$log = Join-Path $env:RUNNER_TEMP 'update-setup.log'
$env:MOZ_HEADLESS = '1'
$p2 = Start-Process $Installer -ArgumentList '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/CURRENTUSER', '/CLOSEAPPLICATIONS', '/RELAUNCH', "/LOG=$log", "/DIR=$Dir" -PassThru
# not -Wait: that would also wait for the browser the installer starts again
if (-not $p2.WaitForExit(600000)) { Fail 'the installer did not finish in 10 minutes'; exit 1 }
if ($p2.ExitCode -ne 0) { Fail "installer exit code $($p2.ExitCode)" }
if (Test-Path "$Dir\stray-old.dll") { Fail 'a stale program file was not removed' }
if (Test-Path "$Dir\browser\stray-old") { Fail 'a stale program folder was not removed' }
if (-not (Test-Path "$Dir\firefox.exe") -or -not (Test-Path "$Dir\unins000.exe")) { Fail 'program files are missing after the update' }
if (-not (Test-Path "$profile\pb-marker.txt")) { Fail 'the update removed a file from the profile' }

# 2. Did the installer bring the browser back?
$relaunched = Wait-Browser 40
Show-State "After the update: browser came back = $relaunched"
if (Test-Path $log) {
    $lines = @(Select-String -Path $log -Pattern 'Run entry|RELAUNCH|firefox.exe|Check function' | Select-Object -Last 12 | ForEach-Object { $_.Line.Trim() })
    Publish-Note notice 'Installer log' ($lines -join "`n")
}
Stop-Browsers

# 3. Independent of the installer: does a start without arguments find our profile?
$m = Start-Process "$Dir\firefox.exe" -PassThru
$manual = Wait-Browser 40
$iniText = if (Test-Path "$env:APPDATA\PersonalBrowser\profiles.ini") { Get-Content "$env:APPDATA\PersonalBrowser\profiles.ini" -Raw } else { '(no profiles.ini)' }
Show-State "Start without arguments: our profile in use = $manual"
Publish-Note notice 'profiles.ini' $iniText
foreach ($f in "$env:APPDATA\Mozilla\Firefox\profiles.ini", "$env:APPDATA\Mozilla\Firefox\installs.ini") {
    if (Test-Path $f) { Publish-Note notice (Split-Path $f -Leaf) ("$f`n" + (Get-Content $f -Raw)) }
}
$foreignAfter = if (Test-Path $foreignIni) { (Get-Item $foreignIni).LastWriteTimeUtc.Ticks } else { 0 }
Stop-Browsers
Remove-Item Env:MOZ_HEADLESS

if (-not $relaunched) { Fail 'the installer did not bring the browser back after the update' }
if (-not $manual) { Fail 'a start without arguments did not use our profile' }
if (Test-Path "$env:APPDATA\PersonalBrowser\Profiles") { Fail 'the browser created a second profile instead of using ours' }
if ($foreignBefore -ne $foreignAfter) { Fail 'the browser touched the profile list of another Firefox' }

# 4. Uninstall keeps the profile.
$u = Start-Process "$Dir\unins000.exe" -ArgumentList '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART' -Wait -PassThru
Start-Sleep -Seconds 3
if (Test-Path "$Dir\firefox.exe") { Publish-Note error 'Uninstall' "firefox.exe still present, exit code $($u.ExitCode)"; $failures.Add('uninstall') }
if (-not (Test-Path "$profile\pb-marker.txt")) { Publish-Note error 'Uninstall' 'uninstall removed profile data'; $failures.Add('uninstall data') }

if ($failures.Count -gt 0) { exit 1 }
Publish-Note notice 'Installer' 'update in place (stale files removed, profile kept, browser back) and uninstall passed'
exit 0
