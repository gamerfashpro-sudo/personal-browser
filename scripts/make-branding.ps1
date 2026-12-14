# Creates browser/branding/pb in a Firefox source tree from the "unofficial" branding,
# with our names and icons. Run before configure.
param([Parameter(Mandatory)][string]$Source)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$name = 'Personal Browser'

$from = Join-Path $Source 'browser/branding/unofficial'
$to = Join-Path $Source 'browser/branding/pb'
if (Test-Path $to) { Remove-Item $to -Recurse -Force }
Copy-Item $from $to -Recurse

function Edit-File([string]$Path, [scriptblock]$Edit) {
    $text = [IO.File]::ReadAllText($Path)
    $new = & $Edit $text
    if ($new -eq $text) { throw "branding edit changed nothing: $Path" }
    [IO.File]::WriteAllText($Path, $new, (New-Object Text.UTF8Encoding $false))
}

Edit-File (Join-Path $to 'configure.sh') {
    param($t) $t -replace 'MOZ_APP_DISPLAYNAME=Nightly', "MOZ_APP_DISPLAYNAME=`"$name`""
}

# Names shown in the interface. The vendor line must not claim to be Mozilla.
$ftl = Join-Path $to 'locales/en-US/brand.ftl'
Edit-File $ftl {
    param($t)
    $t = $t -replace '(?m)^-brand-shorter-name = .*$', "-brand-shorter-name = $name"
    $t = $t -replace '(?m)^-brand-short-name = .*$', "-brand-short-name = $name"
    $t = $t -replace '(?m)^-brand-shortcut-name = .*$', "-brand-shortcut-name = $name"
    $t = $t -replace '(?m)^-brand-full-name = .*$', "-brand-full-name = $name"
    $t = $t -replace '(?m)^-brand-product-name = .*$', "-brand-product-name = $name"
    $t = $t -replace '(?m)^-vendor-short-name = .*$', "-vendor-short-name = $name"
    $t
}
$props = Join-Path $to 'locales/en-US/brand.properties'
Edit-File $props {
    param($t)
    $t = $t -replace '(?m)^brandShorterName=.*$', "brandShorterName=$name"
    $t = $t -replace '(?m)^brandShortName=.*$', "brandShortName=$name"
    $t = $t -replace '(?m)^brandFullName=.*$', "brandFullName=$name"
    $t
}

# Our icons replace the ones from the unofficial branding.
$b = Join-Path $root 'branding'
Get-ChildItem $b -Filter 'default*.png' | Copy-Item -Destination $to -Force
Copy-Item (Join-Path $b 'VisualElements_150.png') $to -Force
Copy-Item (Join-Path $b 'VisualElements_70.png') $to -Force
foreach ($ico in 'firefox.ico', 'firefox64.ico', 'document.ico', 'document_pdf.ico', 'newtab.ico', 'newwindow.ico') {
    Copy-Item (Join-Path $b 'pb.ico') (Join-Path $to $ico) -Force
}
# Logo and wordmark pictures (start page, about dialog): the unofficial branding ships another product's wordmark.
$content = Join-Path $to 'content'
foreach ($f in Get-ChildItem (Join-Path $b 'content') -File) { Copy-Item $f.FullName (Join-Path $content $f.Name) -Force }
Write-Host "branding created: $to"

