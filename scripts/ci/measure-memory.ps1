# Memory comparison: official Firefox vs our portable build (as shipped) vs our build without extensions.
# Every case starts a fresh profile, warms it up once (first run installs extensions and opens their welcome tabs),
# closes the browser, then starts it again with N identical local pages (one site per tab) and samples memory twice.
# The metric is the sum of "Working Set - Private" over all processes of the browser (what Task Manager shows as memory).
param(
    [Parameter(Mandatory)][string]$StockExe,
    [Parameter(Mandatory)][string]$OursApp,
    [Parameter(Mandatory)][string]$Work,
    [string]$Out = 'out',
    [int]$Port = 8080,
    [int]$SettleSeconds = 30
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/common.ps1"
New-Item -ItemType Directory -Force $Out, $Work | Out-Null
$hits = Join-Path $Work 'hits.log'

# --- variants of our build: policies.json with fewer extensions (everything else identical)
function New-Variant([string]$name, [string[]]$keepIds) {
    $dir = Join-Path $Work $name
    Copy-Item $OursApp $dir -Recurse
    $path = Join-Path $dir 'distribution\policies.json'
    $pol = Get-Content $path -Raw | ConvertFrom-Json -Depth 30
    if (-not $pol.policies.PSObject.Properties['ExtensionSettings']) { Publish-Note error 'Memory' 'policies.json has no ExtensionSettings'; exit 1 }
    $es = $pol.policies.ExtensionSettings
    foreach ($prop in @($es.PSObject.Properties.Name)) { if ($prop -ne '*' -and $keepIds -notcontains $prop) { $es.PSObject.Properties.Remove($prop) } }
    if (@($es.PSObject.Properties | Where-Object { $_.Name -ne '*' }).Count -ne $keepIds.Count) { Publish-Note error 'Memory' "variant $name has not exactly the expected extensions"; exit 1 }
    if (-not $keepIds.Count) { $pol.policies.PSObject.Properties.Remove('ExtensionSettings') }
    [IO.File]::WriteAllText($path, ($pol | ConvertTo-Json -Depth 30), (New-Object Text.UTF8Encoding $false))
    return (Resolve-Path (Join-Path $dir 'firefox.exe')).Path
}
# uBlock Origin Lite: its id comes from the add-on site (not copied from memory)
function New-AmoVariant([string]$name, [string]$slug) {
    $info = Invoke-RestMethod "https://addons.mozilla.org/api/v5/addons/addon/$slug/"
    if (-not $info.guid) { Publish-Note error 'Memory' "no guid for $slug"; exit 1 }
    $exe = New-Variant $name @()
    $dir = Split-Path $exe -Parent
    $path = Join-Path $dir 'distribution\policies.json'
    $pol = Get-Content $path -Raw | ConvertFrom-Json -Depth 30
    $entry = [pscustomobject]@{ installation_mode = 'normal_installed'; install_url = "https://addons.mozilla.org/firefox/downloads/latest/$slug/latest.xpi"; default_area = 'navbar' }
    $pol.policies | Add-Member -NotePropertyName ExtensionSettings -NotePropertyValue ([pscustomobject]@{ ($info.guid) = $entry })
    [IO.File]::WriteAllText($path, ($pol | ConvertTo-Json -Depth 30), (New-Object Text.UTF8Encoding $false))
    Publish-Note notice 'Memory' "$slug guid=$($info.guid) version=$($info.current_version.version)"
    return $exe
}
$ubo = 'uBlock0@raymondhill.net'; $dark = 'addon@darkreader.org'
$bw = '{446900e4-71c2-419f-a6a7-df9c091e268b}'; $gf = '{506e023c-7f2b-40a3-8066-bc5deb40aebe}'

# expect = number of .xpi files in the profile once everything is installed (extensions + the Russian language pack)
$cases = @(
    @{ label = 'stock';            exe = (Resolve-Path $StockExe).Path;                              expect = 0 },
    @{ label = 'ours-noext';       exe = (New-Variant 'v-noext' @());                                 expect = 0 },
    @{ label = 'ours-ublock';      exe = (New-Variant 'v-ublock' @($ubo));                            expect = 2 },
    @{ label = 'ours-darkreader';  exe = (New-Variant 'v-dark' @($dark));                             expect = 2 },
    @{ label = 'ours-bitwarden';   exe = (New-Variant 'v-bw' @($bw));                                 expect = 2 },
    @{ label = 'ours-gesturefy';   exe = (New-Variant 'v-gf' @($gf));                                 expect = 2 },
    @{ label = 'ours-ubolite';     exe = (New-AmoVariant 'v-ubolite' 'ublock-origin-lite');           expect = 2 },
    @{ label = 'ours';             exe = (Resolve-Path (Join-Path $OursApp 'firefox.exe')).Path;      expect = 5 }
)
# MEM_LABELS (comma separated) limits the run to some of the cases
if ($env:MEM_LABELS) { $wanted = $env:MEM_LABELS -split ','; $cases = @($cases | Where-Object { $wanted -contains $_.label }) }


function Stop-Browsers { Get-Process firefox -ErrorAction SilentlyContinue | Stop-Process -Force; Start-Sleep -Seconds 3 }

function New-Profile([string]$dir) {
    New-Item -ItemType Directory -Force $dir | Out-Null
    $hosts = (1..8 | ForEach-Object { "pb$_.test" }) -join ','
    @(
        "user_pref(`"network.dns.localDomains`", `"$hosts`");",
        'user_pref("dom.security.https_only_mode", false);',
        'user_pref("dom.security.https_first", false);',
        'user_pref("dom.security.https_first_pbm", false);',
        'user_pref("browser.shell.checkDefaultBrowser", false);',
        'user_pref("browser.aboutwelcome.enabled", false);',
        'user_pref("startup.homepage_welcome_url", "");',
        'user_pref("startup.homepage_welcome_url.additional", "");',
        'user_pref("browser.startup.homepage_override.mstone", "ignore");',
        'user_pref("browser.sessionstore.resume_from_crash", false);',
        'user_pref("browser.tabs.warnOnClose", false);',
        'user_pref("app.update.auto", false);',
        'user_pref("app.update.enabled", false);',
        'user_pref("toolkit.telemetry.reportingpolicy.firstRun", false);'
    ) | Set-Content (Join-Path $dir 'user.js') -Encoding ascii
}

function Get-Sample([string]$exe) {
    $procs = @(Get-CimInstance Win32_Process -Filter "Name='firefox.exe'" | Where-Object { $_.ExecutablePath -ieq $exe })
    $byPid = @{}
    foreach ($p in $procs) {
        $type = 'parent'
        if ($p.CommandLine -match '-contentproc') { $type = ($p.CommandLine.Trim() -split '\s+')[-1].Trim('"') }
        $byPid[[int]$p.ProcessId] = @{ type = $type; ws = [double]$p.WorkingSetSize; commit = [double]$p.PrivatePageCount; priv = $null }
    }
    # one CIM query returns the process id and its private working set together (no instance-name matching)
    $perf = @(Get-CimInstance Win32_PerfFormattedData_PerfProc_Process -Filter "Name LIKE 'firefox%'")
    foreach ($q in $perf) {
        $id = [int]$q.IDProcess
        if ($byPid.ContainsKey($id)) { $byPid[$id].priv = [double]$q.WorkingSetPrivate }
    }
    $missing = @($byPid.Values | Where-Object { $null -eq $_.priv }).Count
    $types = @{}
    foreach ($v in $byPid.Values) {
        if (-not $types.ContainsKey($v.type)) { $types[$v.type] = @{ n = 0; privMB = 0.0 } }
        $types[$v.type].n++
        $types[$v.type].privMB += [math]::Round(([double]$v.priv) / 1MB, 1)
    }
    [ordered]@{
        processes = $byPid.Count
        perfRows = $perf.Count
        hasParent = [bool]($byPid.Values | Where-Object { $_.type -eq 'parent' })
        noCounter = $missing
        privateMB = [math]::Round((($byPid.Values | ForEach-Object { [double]$_.priv } | Measure-Object -Sum).Sum) / 1MB, 1)
        workingSetMB = [math]::Round((($byPid.Values | ForEach-Object { $_.ws } | Measure-Object -Sum).Sum) / 1MB, 1)
        commitMB = [math]::Round((($byPid.Values | ForEach-Object { $_.commit } | Measure-Object -Sum).Sum) / 1MB, 1)
        types = $types
    }
}

$server = Start-Process python -ArgumentList @((Join-Path $PSScriptRoot 'memory-server.py'), $Port, $hits) -PassThru -WindowStyle Hidden
Start-Sleep -Seconds 2
$results = @()
try {
    foreach ($rep in 1, 2) {
        foreach ($case in $cases) {
            Stop-Browsers
            $prof = Join-Path $Work "prof-$($case.label)-$rep"
            New-Profile $prof
            # warm-up: first start (extensions install, welcome tabs), then close
            $null = Start-Process $case.exe -ArgumentList @('-no-remote', '-profile', $prof, 'about:blank') -PassThru
            $extCount = 0
            if ($case.expect -gt 0) {
                $deadline = (Get-Date).AddSeconds(240)
                do { Start-Sleep -Seconds 5; $extCount = @(Get-ChildItem (Join-Path $prof 'extensions') -Filter *.xpi -ErrorAction SilentlyContinue).Count } while ($extCount -lt $case.expect -and (Get-Date) -lt $deadline)
            }
            Start-Sleep -Seconds 20
            Stop-Browsers
            foreach ($tabs in 1, 8) {
                Remove-Item $hits -ErrorAction SilentlyContinue
                New-Item $hits -ItemType File | Out-Null
                $urls = 1..$tabs | ForEach-Object { "http://pb$_.test:$Port/" }
                $null = Start-Process $case.exe -ArgumentList (@('-no-remote', '-profile', $prof) + $urls)
                $deadline = (Get-Date).AddSeconds(120)
                do { Start-Sleep -Seconds 2; $seen = @(Get-Content $hits | Sort-Object -Unique); $loaded = $seen.Count } while ($loaded -lt $tabs -and (Get-Date) -lt $deadline)
                Start-Sleep -Seconds $SettleSeconds
                $s1 = Get-Sample $case.exe
                Start-Sleep -Seconds $SettleSeconds
                $s2 = Get-Sample $case.exe
                $alive = $s2.hasParent
                $results += [ordered]@{ label = $case.label; rep = $rep; tabs = $tabs; loadedHosts = $loaded; missingHosts = @(1..$tabs | ForEach-Object { "pb$_.test" } | Where-Object { $seen -notcontains $_ }); extensionsInstalled = $extCount; alive = $alive; sample1 = $s1; sample2 = $s2 }
                Publish-Note notice "Run $($case.label) rep$rep tabs$tabs" ("loaded=$loaded alive=$alive ext=$extCount private MB: $($s1.privateMB) -> $($s2.privateMB); processes=$($s2.processes); perfRows=$($s2.perfRows); noCounter=$($s2.noCounter)")
                Stop-Browsers
            }
        }
    }
} finally {
    if ($server -and -not $server.HasExited) { Stop-Process -Id $server.Id -Force }
    Stop-Browsers
}
$results | ConvertTo-Json -Depth 10 | Set-Content (Join-Path $Out 'memory.json') -Encoding utf8

# --- summary: second sample of every run, grouped by case
$lines = @('label | tabs | runs | private MB (each run) | mean | processes (each run)')
foreach ($label in $cases | ForEach-Object { $_.label }) {
    foreach ($tabs in 1, 8) {
        $g = @($results | Where-Object { $_.label -eq $label -and $_.tabs -eq $tabs })
        if (-not $g.Count) { continue }
        $vals = @($g | ForEach-Object { $_.sample2.privateMB })
        $lines += ('{0} | {1} | {2} | {3} | {4:N0} | {5}' -f $label, $tabs, $g.Count, ($vals -join ' / '), ($vals | Measure-Object -Average).Average, (($g | ForEach-Object { $_.sample2.processes }) -join ' / '))
    }
}
Publish-Note notice 'Memory summary' ($lines -join "`n")
$bad = @($results | Where-Object { -not $_.alive -or $_.loadedHosts -lt $_.tabs })
if ($bad.Count) { Publish-Note warning 'Memory runs' ("runs with a crash or unloaded pages: " + (($bad | ForEach-Object { "$($_.label)/rep$($_.rep)/tabs$($_.tabs) missing=$($_.missingHosts -join ',') alive=$($_.alive)" }) -join '; ')) }
