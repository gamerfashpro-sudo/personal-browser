# Проверка компьютера перед сборкой Firefox. Только читает сведения, ничего не меняет.
# Требования взяты из docs/setup/windows_build.rst (Firefox 153 ESR).
$ErrorActionPreference = 'Stop'
$report = New-Object System.Collections.Generic.List[string]
$problems = New-Object System.Collections.Generic.List[string]

function Add-Line([string]$text) { $report.Add($text); Write-Host $text }

Add-Line '=== Проверка окружения для сборки Firefox ==='

$os = Get-CimInstance Win32_OperatingSystem
Add-Line "Windows: $($os.Caption), сборка $($os.BuildNumber), $($os.OSArchitecture)"
if ([int]$os.BuildNumber -lt 10240) { $problems.Add('Нужна Windows 10 или новее.') }

foreach ($cpu in @(Get-CimInstance Win32_Processor)) {
    Add-Line "Процессор: $($cpu.Name.Trim()) (ядер: $($cpu.NumberOfCores), потоков: $($cpu.NumberOfLogicalProcessors))"
}

$ram = [math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB, 1)
Add-Line "Оперативная память: $ram ГБ"
if ($ram -lt 3.5) { $problems.Add('Памяти меньше официального минимума в 4 ГБ.') }
elseif ($ram -lt 7.5) { $problems.Add('Памяти меньше рекомендуемых 8 ГБ.') }

$maxFree = 0
foreach ($disk in @(Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3')) {
    $free = [math]::Round($disk.FreeSpace / 1GB, 1)
    Add-Line "Диск $($disk.DeviceID) свободно $free ГБ, файловая система $($disk.FileSystem)"
    if ($free -gt $maxFree) { $maxFree = $free }
}
if ($maxFree -lt 40) { $problems.Add('Ни на одном диске нет 40 ГБ свободного места.') }

# Само имя пользователя в отчёт не пишется.
if ($env:USERNAME -match '\s') {
    Add-Line 'Пробел в имени пользователя: да'
    $problems.Add('Пробел в имени пользователя может ломать сборку (пути .mozbuild).')
} else { Add-Line 'Пробел в имени пользователя: нет' }

$long = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem' -ErrorAction SilentlyContinue).LongPathsEnabled
Add-Line "Длинные пути Windows включены: $(if ($long -eq 1) { 'да' } else { 'нет' })"

if ($env:PYTHON) {
    Add-Line 'Переменная PYTHON задана: да'
    $problems.Add('Переменная окружения PYTHON задана: сборка может падать.')
} else { Add-Line 'Переменная PYTHON задана: нет' }

if ($env:PATH -match '"') { $problems.Add('В PATH есть кавычки: MozillaBuild их неправильно передаёт.') }
if ($env:PATH -match 'cygwin') { $problems.Add('В PATH есть Cygwin: его инструменты могут помешать сборке.') }

$mb = Test-Path 'C:\mozilla-build\start-shell.bat'
Add-Line "MozillaBuild установлен: $(if ($mb) { 'да' } else { 'нет (это нормально на этом этапе)' })"

Add-Line ''
if ($problems.Count -eq 0) {
    Add-Line 'ИТОГ: по проверенным пунктам препятствий не найдено.'
} else {
    Add-Line 'ИТОГ: есть замечания:'
    foreach ($p in $problems) { Add-Line " - $p" }
}

$out = Join-Path $PSScriptRoot 'pc-report.txt'
$report | Set-Content -Path $out -Encoding UTF8
Write-Host ''
Write-Host "Отчёт сохранён: $out"
