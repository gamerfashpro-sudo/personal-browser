# Applies our changes to a Firefox source tree: copies overlay/ (new files), then applies patches/ in order.
param([Parameter(Mandatory)][string]$Source)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent

& (Join-Path $PSScriptRoot 'make-branding.ps1') -Source $Source

$overlay = Join-Path $root 'overlay'
if (Test-Path $overlay) { Copy-Item (Join-Path $overlay '*') $Source -Recurse -Force }

# Put the real build label into the update checker (the overlay file carries a placeholder).
$updater = Join-Path $Source 'browser/modules/PbUpdater.sys.mjs'
if ($env:LABEL -and (Test-Path $updater)) {
    $text = [IO.File]::ReadAllText($updater).Replace('__PB_VERSION__', $env:LABEL)
    [IO.File]::WriteAllText($updater, $text, (New-Object Text.UTF8Encoding $false))
    Write-Host "PbUpdater version: $env:LABEL"
}

foreach ($patch in Get-ChildItem (Join-Path $root 'patches') -Filter '*.patch' | Sort-Object Name) {
    git -C $Source apply --check $patch.FullName
    if ($LASTEXITCODE -ne 0) { throw "patch does not apply: $($patch.Name)" }
    git -C $Source apply $patch.FullName
    if ($LASTEXITCODE -ne 0) { throw "patch failed: $($patch.Name)" }
    Write-Host "applied $($patch.Name)"
}
