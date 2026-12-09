# Shared helpers for CI. Errors are published as annotations so they can be read without downloading logs.
function Publish-Note([string]$Level, [string]$Title, [string]$Text) {
    $escaped = $Text.Replace('%', '%25').Replace("`r", '%0D').Replace("`n", '%0A')
    Write-Host "::$Level title=$Title::$escaped"
}

function Invoke-Logged([string]$Name, [scriptblock]$Command) {
    $log = Join-Path $env:RUNNER_TEMP "$Name.log"
    & $Command 2>&1 | Tee-Object -FilePath $log
    if ($LASTEXITCODE -ne 0) {
        Publish-Note error "$Name failed ($LASTEXITCODE)" ((Get-Content $log -Tail 60) -join "`n")
        exit 1
    }
}

function Get-DiskReport {
    (Get-PSDrive -PSProvider FileSystem | Where-Object Free | ForEach-Object {
        '{0}: free {1:N1} GB' -f $_.Name, ($_.Free / 1GB)
    }) -join '; '
}
