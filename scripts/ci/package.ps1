# Assembles the release files from the built package: portable zip, installer, checksums.
# Outputs go to -Out. Prints GITHUB_ENV values INSTALLER, PORTABLE, APPDIR.
param(
    [Parameter(Mandatory)][string]$Src,
    [Parameter(Mandatory)][string]$Work,
    [Parameter(Mandatory)][string]$Label,
    [Parameter(Mandatory)][string]$Out
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/common.ps1"
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent

$zip = Get-ChildItem "$Src\obj-artifact\dist" -Filter '*.win64.zip' | Select-Object -First 1
if (-not $zip) { throw 'no win64 zip in dist' }
$unz = Join-Path $Work 'unz'
if (Test-Path $unz) { Remove-Item $unz -Recurse -Force }
Expand-Archive $zip.FullName $unz
$exe = Get-ChildItem $unz -Recurse -Filter firefox.exe | Select-Object -First 1
if (-not $exe) { throw ('firefox.exe not found in ' + $zip.Name + '; files: ' + ((Get-ChildItem $unz -Recurse -File | Select-Object -First 15 | ForEach-Object { $_.FullName.Substring($unz.Length) }) -join ', ')) }
$appDir = Join-Path $Work 'app'
if (Test-Path $appDir) { Remove-Item $appDir -Recurse -Force }
Move-Item $exe.DirectoryName $appDir

$ini = Get-Content (Join-Path $appDir 'application.ini') -Raw
$version = [regex]::Match($ini, '(?m)^Version=(.+)$').Groups[1].Value.Trim()
Publish-Note notice 'application.ini' (($ini -split "`r?`n" | Where-Object { $_ -match '^(Name|Vendor|Version|BuildID|RemotingName|Profile)=' }) -join '; ')

# Our own profile folder and remoting name in application.ini. firefox.exe reads this file only when it is started
# with "-app"; the normal start uses data compiled into the exe, which is patched further down.
$iniPath = Join-Path $appDir 'application.ini'
$iniText = [IO.File]::ReadAllText($iniPath)
$iniNl = if ($iniText.Contains("`r`n")) { "`r`n" } else { "`n" }
$iniText = [regex]::Replace($iniText, '(?m)^Profile=[^\r\n]*\r?\n', '')
$iniText = ([regex]'(?m)^(Name=[^\r\n]*)').Replace($iniText, ('${1}' + $iniNl + 'Profile=PersonalBrowser'), 1)
$iniText = [regex]::Replace($iniText, '(?m)^RemotingName=[^\r\n]*', 'RemotingName=PersonalBrowser')
[IO.File]::WriteAllText($iniPath, $iniText, (New-Object Text.UTF8Encoding $false))
$iniCheck = [IO.File]::ReadAllText($iniPath)
if ($iniCheck -notmatch '(?m)^Profile=PersonalBrowser\r?$' -or $iniCheck -notmatch '(?m)^RemotingName=PersonalBrowser\r?$') { throw 'application.ini edit failed' }
Publish-Note notice 'Profile folder' (($iniCheck -split "`r?`n" | Where-Object { $_ -match '^(Name|Vendor|RemotingName|Profile)=' }) -join '; ')

# Russian language pack from Mozilla, checked against the published SHA512 sums.
$base = "https://archive.mozilla.org/pub/firefox/releases/${version}esr"
$sums = Invoke-RestMethod "$base/SHA512SUMS"
$line = ($sums -split "`n" | Where-Object { $_ -match '\swin64/xpi/ru\.xpi\s*$' } | Select-Object -First 1)
if (-not $line) { throw "no ru.xpi in $base/SHA512SUMS" }
$wanted = ($line -split '\s+')[0].ToLower()
$xpi = Join-Path $Work 'ru.xpi'
Invoke-WebRequest "$base/win64/xpi/ru.xpi" -OutFile $xpi
$have = (Get-FileHash $xpi -Algorithm SHA512).Hash.ToLower()
if ($have -ne $wanted) { throw "ru.xpi checksum mismatch: $have vs $wanted" }
Add-Type -AssemblyName System.IO.Compression.FileSystem
$z = [IO.Compression.ZipFile]::OpenRead($xpi)
try {
    $entry = $z.GetEntry('manifest.json')
    $manifest = (New-Object IO.StreamReader $entry.Open()).ReadToEnd() | ConvertFrom-Json
    $langId = $manifest.browser_specific_settings.gecko.id
} finally { $z.Dispose() }
if (-not $langId) { throw 'language pack has no add-on id' }
$ext = Join-Path $appDir 'distribution\extensions'
New-Item -ItemType Directory -Force $ext | Out-Null
Copy-Item $xpi (Join-Path $ext "$langId.xpi")

# Default ad blocker: uBlock Origin from addons.mozilla.org. It is installed on the first start as an ordinary add-on,
# so the user can remove it (a policy-installed add-on could not be removed). Firefox checks the signature on install.
$uboId = 'uBlock0@raymondhill.net'
$uboFile = Join-Path $ext "$uboId.xpi"
Invoke-WebRequest 'https://addons.mozilla.org/firefox/downloads/latest/ublock-origin/latest.xpi' -OutFile $uboFile -UserAgent 'Mozilla/5.0' -MaximumRedirection 5
$z = [IO.Compression.ZipFile]::OpenRead($uboFile)
try {
    $uboManifest = (New-Object IO.StreamReader ($z.GetEntry('manifest.json')).Open()).ReadToEnd() | ConvertFrom-Json
    $signed = [bool]($z.Entries | Where-Object { $_.FullName -eq 'META-INF/mozilla.rsa' })
} finally { $z.Dispose() }
$uboGeckoId = $uboManifest.browser_specific_settings.gecko.id
if (-not $uboGeckoId) { $uboGeckoId = $uboManifest.applications.gecko.id }
if ($uboGeckoId -ne $uboId) { throw "unexpected add-on id in the uBlock Origin file: '$uboGeckoId'" }
if (-not $signed) { throw 'uBlock Origin file has no Mozilla signature' }
Publish-Note notice 'uBlock Origin' "version $($uboManifest.version), sha256 $((Get-FileHash $uboFile -Algorithm SHA256).Hash.ToLower()), signed"
Copy-Item (Join-Path $repo 'distribution\policies.json') (Join-Path $appDir 'distribution\policies.json')
# Our product name over the Russian language pack (read at startup by PbBrand.sys.mjs).
$brandSrc = Join-Path $Src 'browser\branding\pb\locales\en-US'
$brandDir = Join-Path $appDir 'distribution\pb-brand\ru'
New-Item -ItemType Directory -Force (Join-Path $brandDir 'branding') | Out-Null
Copy-Item (Join-Path $brandSrc 'brand.properties') $brandDir
Copy-Item (Join-Path $brandSrc 'brand.ftl') (Join-Path $brandDir 'branding\brand.ftl')

# The Fluent files of the verified language pack become our own source with our brand.ftl.
Add-Type -AssemblyName System.IO.Compression.FileSystem
$l10nTmp = Join-Path $Work 'langpack-unpacked'
if (Test-Path $l10nTmp) { Remove-Item $l10nTmp -Recurse -Force }
[IO.Compression.ZipFile]::ExtractToDirectory($xpi, $l10nTmp)
$l10nOut = Join-Path $appDir 'distribution\pb-l10n'
$sourceCount = 0
$brandPlaced = $false
$copied = @()
$wordsReplaced = 0
$wordFiles = 0
# Every <base>/localization/ru folder of the pack is a Fluent source: a window needs ALL its resources from one source,
# so the copy has to contain toolkit files as well, not only browser ones.
Get-ChildItem $l10nTmp -Recurse -Directory -Filter ru | Where-Object { $_.Parent.Name -eq 'localization' } | ForEach-Object {
    $baseRel = $_.Parent.Parent.FullName.Substring($l10nTmp.Length).Trim('\', '/')
    $name = if ($baseRel) { $baseRel -replace '[\\/]', '-' } else { 'root' }
    $to = Join-Path $l10nOut "$name\ru"
    New-Item -ItemType Directory -Force (Split-Path $to) | Out-Null
    Copy-Item $_.FullName $to -Recurse
    $brandTarget = Join-Path $to 'branding\brand.ftl'
    if (Test-Path $brandTarget) { Copy-Item (Join-Path $brandSrc 'brand.ftl') $brandTarget -Force; $brandPlaced = $true }
    # The word Firefox in the copied Fluent strings becomes our name; names of Mozilla services stay as they are.
    $pattern = '(?<![\w/.\-])(?:Mozilla\s+)?Firefox(?![\w/.\-])(?!\s+(?:Relay|Monitor|Focus|Suggest|Sync|Send|Translations|Account|Accounts|Nightly|Beta))'
    Get-ChildItem $to -Recurse -Filter *.ftl | Where-Object { $_.Name -ne 'brand.ftl' } | ForEach-Object {
        $text = [IO.File]::ReadAllText($_.FullName)
        $hits = [regex]::Matches($text, $pattern)
        if ($hits.Count) {
            [IO.File]::WriteAllText($_.FullName, [regex]::Replace($text, $pattern, 'Personal Browser'), (New-Object Text.UTF8Encoding $false))
            $script:wordsReplaced += $hits.Count
            $script:wordFiles += 1
        }
    }
    $sourceCount++
    $copied += "$name ($baseRel)"
}
if ($sourceCount -eq 0) { throw 'language pack has no Fluent sources' }
if (-not $brandPlaced) { throw 'language pack has no branding/brand.ftl, our product name cannot be applied' }
Remove-Item $l10nTmp -Recurse -Force
Publish-Note notice 'Product name' "Fluent sources from the language pack: $sourceCount [$($copied -join '; ')], manifest sources: $(($manifest.sources | ConvertTo-Json -Compress -Depth 4)), brand.ftl replaced"
Copy-Item (Join-Path $repo 'branding\pb.ico') $appDir
Publish-Note notice 'Language pack' "$langId, sha512 verified"
Publish-Note notice 'Firefox word' "replaced $wordsReplaced times in $wordFiles Fluent files"

New-Item -ItemType Directory -Force $Out | Out-Null
$Out = (Resolve-Path $Out).Path

# The window and taskbar icon and the name in Task Manager come from the resources of firefox.exe.
$rc = Join-Path $Work 'rcedit'
Invoke-Logged rcedit-install { npm install --prefix $rc rcedit@4.0.1 --no-audit --no-fund }
$rcexe = Join-Path $rc 'node_modules\rcedit\bin\rcedit-x64.exe'
if (-not (Test-Path $rcexe)) { throw "rcedit not found at $rcexe" }
foreach ($pair in @(@('firefox.exe', 'Personal Browser'), @('private_browsing.exe', 'Personal Browser (private window)'))) {
    $target = Join-Path $appDir $pair[0]
    if (-not (Test-Path $target)) { continue }
    & $rcexe $target --set-icon "$repo\branding\pb.ico" --set-version-string FileDescription $pair[1] --set-version-string ProductName 'Personal Browser' --set-version-string CompanyName 'Personal Browser' --set-version-string InternalName 'Personal Browser'
    if ($LASTEXITCODE -ne 0) { throw "rcedit failed on $($pair[0]): $LASTEXITCODE" }
}
# firefox.exe takes the vendor / name / profile folder from data compiled into the file, not from application.ini
# (that file is only read with "-app"). Without this, every start without arguments (taskbar, start menu, links
# from other programs) opens the profile list of an installed Firefox. Fails the build if the layout is unexpected.
$py = if (Test-Path 'C:\mozilla-build\python3\python.exe') { 'C:\mozilla-build\python3\python.exe' } else { 'python' }
$patchOut = & $py (Join-Path $repo 'scripts\ci\patch-appdata.py') (Join-Path $appDir 'firefox.exe') 2>&1
if ($LASTEXITCODE -ne 0) { throw ('patch-appdata failed: ' + (($patchOut | ForEach-Object { "$_" }) -join ' | ')) }
Publish-Note notice 'App data patch' (($patchOut | ForEach-Object { "$_" }) -join "`n")
Add-Type -AssemblyName System.Drawing
function Get-MeanColor([System.Drawing.Bitmap]$Bitmap) {
    $r = 0; $g = 0; $b = 0; $n = 0
    for ($x = 0; $x -lt $Bitmap.Width; $x++) { for ($y = 0; $y -lt $Bitmap.Height; $y++) {
        $c = $Bitmap.GetPixel($x, $y); $a = $c.A / 255.0
        $r += $c.R * $a + 128 * (1 - $a); $g += $c.G * $a + 128 * (1 - $a); $b += $c.B * $a + 128 * (1 - $a); $n++
    } }
    return @([math]::Round($r / $n), [math]::Round($g / $n), [math]::Round($b / $n))
}
$exeIcon = [System.Drawing.Icon]::ExtractAssociatedIcon("$appDir\firefox.exe").ToBitmap()
$exeIcon.Save((Join-Path $Out 'exe-icon.png'), [System.Drawing.Imaging.ImageFormat]::Png)
$refIcon = (New-Object System.Drawing.Icon("$repo\branding\pb.ico", 32, 32)).ToBitmap()
$m1 = Get-MeanColor $exeIcon; $m2 = Get-MeanColor $refIcon
$delta = ($m1[0] - $m2[0]), ($m1[1] - $m2[1]), ($m1[2] - $m2[2]) | ForEach-Object { [math]::Abs($_) } | Measure-Object -Maximum | ForEach-Object Maximum
Publish-Note notice 'Exe icon' "mean colour of the icon in firefox.exe: $($m1 -join ','), of our icon: $($m2 -join ','), largest difference $delta"
if ($delta -gt 14) { throw "firefox.exe still has another icon (colour difference $delta)" }
$fv = (Get-Item "$appDir\firefox.exe").VersionInfo
Publish-Note notice 'Exe name' "FileDescription=$($fv.FileDescription); ProductName=$($fv.ProductName); CompanyName=$($fv.CompanyName)"
if ($fv.FileDescription -ne 'Personal Browser') { throw "FileDescription is '$($fv.FileDescription)'" }

# Portable: app files plus a launcher that keeps the profile next to them.
$portRoot = Join-Path $Work 'portable'
if (Test-Path $portRoot) { Remove-Item $portRoot -Recurse -Force }
$port = Join-Path $portRoot 'PersonalBrowser'
New-Item -ItemType Directory -Force $port | Out-Null
Copy-Item $appDir (Join-Path $port 'app') -Recurse
$launcher = "@echo off`r`nif not exist `"%~dp0data\profile`" mkdir `"%~dp0data\profile`"`r`nstart `"`" `"%~dp0app\firefox.exe`" -no-remote -profile `"%~dp0data\profile`"`r`n"
[IO.File]::WriteAllText((Join-Path $port 'PersonalBrowser.cmd'), $launcher, [Text.Encoding]::ASCII)
$readme = "Personal Browser (portable)`r`nЗапуск: PersonalBrowser.cmd. Профиль хранится в папке data рядом с программой.`r`nНеофициальная сборка на основе Firefox $version ESR. Не связана с Mozilla.`r`n"
[IO.File]::WriteAllText((Join-Path $port 'README.txt'), $readme, (New-Object Text.UTF8Encoding $true))
$portable = Join-Path $Out "PersonalBrowser-$Label-win64-portable.zip"
Compress-Archive -Path $port -DestinationPath $portable -CompressionLevel Optimal

# Installer
$iscc = Join-Path ${env:ProgramFiles(x86)} 'Inno Setup 6\ISCC.exe'
if (-not (Test-Path $iscc)) { throw "Inno Setup not found: $iscc" }
$outName = "PersonalBrowser-$Label-win64-setup"
Invoke-Logged iscc { & $iscc "/DAppVersion=$Label" "/DSourceDir=$appDir" "/DOutDir=$Out" "/DOutName=$outName" "/DIconFile=$repo\branding\pb.ico" "$repo\installer\personal-browser.iss" }
$installer = Join-Path $Out "$outName.exe"
if (-not (Test-Path $installer)) { throw 'installer was not created' }

$sumLines = Get-ChildItem $Out -File | Where-Object { $_.Extension -in '.exe', '.zip' } | ForEach-Object {
    '{0}  {1}' -f (Get-FileHash $_.FullName -Algorithm SHA256).Hash.ToLower(), $_.Name
}
$sumLines | Set-Content (Join-Path $Out 'SHA256SUMS.txt') -Encoding ASCII
"INSTALLER=$installer" >> $env:GITHUB_ENV
"PORTABLE=$portable" >> $env:GITHUB_ENV
"APPDIR=$appDir" >> $env:GITHUB_ENV
Get-ChildItem $Out | ForEach-Object { Publish-Note notice 'Output' ('{0}  {1:N1} MB' -f $_.Name, ($_.Length / 1MB)) }
