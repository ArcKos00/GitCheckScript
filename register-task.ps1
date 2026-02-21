#Requires -Version 5.1
<#
.SYNOPSIS
    Реєстрація Scheduled Task для автоматичного запуску update-repo.ps1 кожні 30 хвилин.

.DESCRIPTION
    Створює задачу у Windows Task Scheduler від імені поточного користувача (без admin).
    Якщо задача вже існує — перезаписує її.

.PARAMETER TaskName
    Назва задачі в Task Scheduler.

.PARAMETER ScriptPath
    Повний шлях до update-repo.ps1. За замовчуванням — поруч з цим скриптом.

.PARAMETER IntervalMinutes
    Інтервал запуску в хвилинах (default: 30).
#>

[CmdletBinding()]
param(
    [string]$TaskName = 'GitAutoUpdate',
    [string]$ScriptPath = (Join-Path $PSScriptRoot 'update-repo.ps1'),
    [int]$IntervalMinutes = 30
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not (Test-Path $ScriptPath)) {
    Write-Host "[ERROR] Скрипт не знайдено: $ScriptPath" -ForegroundColor Red
    exit 1
}

# Знайти PowerShell executable (pwsh.exe для PS7+ або powershell.exe для PS5.1)
$pwsh = Get-Command pwsh -ErrorAction SilentlyContinue
if ($pwsh) {
    $pwshPath = $pwsh.Source
} else {
    $pwsh = Get-Command powershell -ErrorAction SilentlyContinue
    if (-not $pwsh) {
        Write-Host '[ERROR] Не знайдено ні pwsh.exe, ні powershell.exe у PATH.' -ForegroundColor Red
        exit 1
    }
    $pwshPath = $pwsh.Source
}

$arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$ScriptPath`""

Write-Host "Task Name      : $TaskName"
Write-Host "Script         : $ScriptPath"
Write-Host "pwsh           : $pwshPath"
Write-Host "Interval       : every $IntervalMinutes min"
Write-Host ''

# ── Створення задачі через schtasks.exe (не потребує admin) ────────────────────

# Видалити існуючу задачу, якщо є
$oldEAP = $ErrorActionPreference
$ErrorActionPreference = 'SilentlyContinue'
$null = schtasks.exe /Query /TN $TaskName 2>&1
$taskExists = ($LASTEXITCODE -eq 0)
$ErrorActionPreference = $oldEAP

if ($taskExists) {
    schtasks.exe /Delete /TN $TaskName /F | Out-Null
    Write-Host "Попередню задачу '$TaskName' видалено." -ForegroundColor Yellow
}

# schtasks /Create з параметром /SC MINUTE не потребує elevation для поточного користувача
$createArgs = @(
    '/Create'
    '/TN', $TaskName
    '/TR', "`"$pwshPath`" $arguments"
    '/SC', 'MINUTE'
    '/MO', $IntervalMinutes.ToString()
    '/ST', '00:00'
    '/F'                          # перезаписати, якщо існує
    '/RL', 'LIMITED'              # без підвищених прав
)

$result = & schtasks.exe @createArgs 2>&1

if ($LASTEXITCODE -ne 0) {
    Write-Host "[ERROR] Не вдалося створити задачу:" -ForegroundColor Red
    Write-Host $result -ForegroundColor Red
    exit 1
}

Write-Host ''
Write-Host "Задачу '$TaskName' зареєстровано." -ForegroundColor Green
Write-Host "Перевірити: schtasks.exe /Query /TN '$TaskName' /V /FO LIST"
Write-Host "Запустити вручну: schtasks.exe /Run /TN '$TaskName'"
