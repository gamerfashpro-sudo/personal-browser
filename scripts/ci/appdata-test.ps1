# Takes the portable build of an earlier run, applies the app-data patch to its firefox.exe and checks what a
# start WITHOUT arguments does: it must use %APPDATA%\PersonalBrowser and must not write a profile list under %APPDATA%\Mozilla.
param(
    [Parameter(Mandatory)][string]$App,
    [Parameter(Mandatory)][string]$Version
)
. "$PSScriptRoot/common.ps1"
$exe = Join-Path $App 'firefox.exe'
$mine = Join-Path $env:APPDATA 'PersonalBrowser'
$theirs = Join-Path $env:APPDATA 'Mozilla'
$failures = New-Object System.Collections.Generic.List[string]
function Fail([string]$Text) { $failures.Add($Text); Publish-Note error 'App data' $Text }

function Get-ForeignLists {
    # The profile lists of Firefox. A folder named Mozilla may exist (extension folders), a profile list must not.
    @(Get-ChildItem $theirs -Recurse -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -in 'profiles.ini', 'installs.ini' -or $_.Name -eq 'Profiles' } | ForEach-Object FullName)
}
function Describe-Foreign {
    if (-not (Test-Path $theirs)) { return 'no Mozilla folder' }
    'Mozilla folder: ' + ((Get-ChildItem $theirs -Recurse -Force -Depth 3 -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName.Substring($theirs.Length) }) -join ', ')
}
function Stop-Browsers {
    Get-CimInstance Win32_Process -Filter "Name='firefox.exe'" | Where-Object { $_.ExecutablePath -like "$App\*" } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    Start-Sleep -Seconds 3
}
function Start-NoArgs {
    # Starts the browser without any argument and returns the lock files it created under PersonalBrowser.
    $env:MOZ_HEADLESS = '1'
    $null = Start-Process $exe -PassThru
    $locks = @()
    for ($i = 0; $i -lt 45 -and -not $locks; $i++) {
        Start-Sleep -Seconds 1
        $locks = @(Get-ChildItem $mine -Recurse -Force -Filter parent.lock -ErrorAction SilentlyContinue | ForEach-Object FullName)
    }
    Remove-Item Env:MOZ_HEADLESS
    return $locks
}

# 1. The patch.
$patchOut = & python scripts/ci/patch-appdata.py $exe 2>&1
$patchCode = $LASTEXITCODE
Publish-Note notice 'patch-appdata' (($patchOut | ForEach-Object { "$_" }) -join "`n")
if ($patchCode -ne 0) { Fail 'the patch did not apply'; exit 1 }

# 2. Our own check on the patched file (explicit profile, as the build does).
try {
    ./scripts/ci/webdriver-check.ps1 -Binary $exe -ExpectedVersion $Version -ExpectBrand 'Personal Browser' -ExpectLocale ru -ProfileDir "$env:RUNNER_TEMP\profile-a" -ExpectOwnAppData
    if ($LASTEXITCODE -ne 0) { Fail 'the browser check failed on the patched file' }
} catch { Fail "the browser check failed on the patched file: $_" }
Stop-Browsers

# 3. A fresh start without arguments.
foreach ($d in $mine, $theirs) { if (Test-Path $d) { Remove-Item $d -Recurse -Force } }
$locks = Start-NoArgs
Publish-Note notice 'Start without arguments (fresh)' ("lock files: " + ($locks -join '; ') + "`n$(Describe-Foreign)`nPersonalBrowser: " + ((Get-ChildItem $mine -Force -ErrorAction SilentlyContinue | ForEach-Object Name) -join ', '))
if (-not $locks) { Fail 'a fresh start without arguments did not create a profile under PersonalBrowser' }
if ((Get-ForeignLists).Count -gt 0) { Fail ('a start without arguments wrote a Firefox profile list: ' + ((Get-ForeignLists) -join ', ')) }
Stop-Browsers

# 4. A start without arguments with the profile list written by the installer.
Remove-Item $mine -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force "$mine\Profile" | Out-Null
"[General]`r`nStartWithLastProfile=1`r`nVersion=2`r`n`r`n[Profile0]`r`nName=default`r`nIsRelative=1`r`nPath=Profile`r`nDefault=1`r`n" | Set-Content "$mine\profiles.ini" -Encoding ascii
"[Compatibility]`r`nLastVersion=0`r`n" | Set-Content "$mine\Profile\compatibility.ini" -Encoding ascii
$locks = Start-NoArgs
Publish-Note notice 'Start without arguments (installer layout)' ("lock files: " + ($locks -join '; ') + "`n$(Describe-Foreign)`nPersonalBrowser: " + ((Get-ChildItem $mine -Force -ErrorAction SilentlyContinue | ForEach-Object Name) -join ', '))
if (-not ($locks -like "$mine\Profile\parent.lock")) { Fail 'the start without arguments did not use the profile prepared by the installer' }
if ((Get-ForeignLists).Count -gt 0) { Fail ('a Firefox profile list appeared: ' + ((Get-ForeignLists) -join ', ')) }
if (Test-Path "$mine\Profiles") { Fail 'a second profile was created next to ours' }
Stop-Browsers

if ($failures.Count -gt 0) { exit 1 }
Publish-Note notice 'App data' 'the patch applies; a start without arguments uses our profile and writes no Firefox profile list'
exit 0
