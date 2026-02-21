#Requires -Version 5.1
<#
.SYNOPSIS
    Автоматичне оновлення всіх клонів цільового git-репозиторію.

.DESCRIPTION
    1. Перевіряє наявність нових комітів в еталонному клоні (ReferenceClone).
    2. Якщо нові коміти є — рекурсивно шукає всі інші клони у SearchRoot і оновлює їх.
    3. Логи пишуться в консоль і файл (один на добу), автоочистка > LogRetentionDays діб.
    4. State зберігається у JSON-файлі (шлях → останній хеш).

.NOTES
    Сумісний з PowerShell 5.1 та 7+. Запуск через Task Scheduler кожні 30 хвилин.
#>

[CmdletBinding()]
param(
    [string]$ConfigPath = (Join-Path $PSScriptRoot 'config.json')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# ── Globals ──────────────────────────────────────────────────────────────────
$script:LogFilePath = $null
$script:Summary = @{ Updated = 0; Skipped = 0; Errors = 0 }

# ── Logging ──────────────────────────────────────────────────────────────────
function Write-Log {
    param(
        [Parameter(Mandatory)][string]$Message,
        [ValidateSet('INFO','WARN','ERROR')][string]$Level = 'INFO'
    )
    $timestamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $line = "[$timestamp] [$Level] $Message"
    $color = switch ($Level) { 'ERROR' { 'Red' } 'WARN' { 'Yellow' } default { 'Gray' } }
    Write-Host $line -ForegroundColor $color
    if ($script:LogFilePath) {
        Add-Content -Path $script:LogFilePath -Value $line -Encoding UTF8
    }
}

# ── Log rotation ─────────────────────────────────────────────────────────────
function Remove-OldLogs {
    param(
        [Parameter(Mandatory)][string]$LogDir,
        [int]$RetentionDays = 3
    )
    $cutoff = (Get-Date).AddDays(-$RetentionDays)
    $old = Get-ChildItem -Path $LogDir -Filter '*.log' -File -ErrorAction SilentlyContinue |
           Where-Object { $_.LastWriteTime -lt $cutoff }
    if ($old) {
        $old | Remove-Item -Force
        Write-Log "Автоочистка логів: видалено $($old.Count) файл(ів) старших за $RetentionDays діб"
    }
}

# ── Normalise remote URL for comparison ──────────────────────────────────────
function Get-NormalizedUrl {
    param([string]$Url)
    $Url = $Url.Trim()
    # Remove trailing .git and trailing slash
    $Url = $Url -replace '\.git$', '' -replace '/$', ''
    # Lowercase for case-insensitive comparison
    return $Url.ToLowerInvariant()
}

# ── Run git and capture output ───────────────────────────────────────────────
function Invoke-Git {
    param(
        [Parameter(Mandatory)][string]$WorkDir,
        [Parameter(Mandatory)][string[]]$Arguments
    )
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'git'
    $psi.WorkingDirectory = $WorkDir
    $psi.Arguments = $Arguments -join ' '
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true

    $proc = [System.Diagnostics.Process]::Start($psi)
    $stdout = $proc.StandardOutput.ReadToEnd()
    $stderr = $proc.StandardError.ReadToEnd()
    $proc.WaitForExit()

    return [PSCustomObject]@{
        ExitCode = $proc.ExitCode
        StdOut   = $stdout.Trim()
        StdErr   = $stderr.Trim()
    }
}

# ── Update a single clone ────────────────────────────────────────────────────
function Update-Clone {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Branch,
        [Parameter(Mandatory)][hashtable]$State
    )
    Write-Log "── Обробка: $Path"

    # Fetch
    $fetch = Invoke-Git -WorkDir $Path -Arguments @('fetch', '--prune')
    if ($fetch.ExitCode -ne 0) {
        Write-Log "  git fetch помилка: $($fetch.StdErr)" -Level ERROR
        $script:Summary.Errors++
        return $State
    }

    # Hashes
    $local  = (Invoke-Git -WorkDir $Path -Arguments @('rev-parse', 'HEAD')).StdOut
    $remote = (Invoke-Git -WorkDir $Path -Arguments @('rev-parse', "origin/$Branch")).StdOut

    if (-not $remote) {
        Write-Log "  Не вдалося отримати origin/$Branch" -Level ERROR
        $script:Summary.Errors++
        return $State
    }

    $knownHash = if ($State.ContainsKey($Path)) { $State[$Path] } else { '' }

    if ($remote -eq $knownHash -and $remote -eq $local) {
        Write-Log "  Без змін (HEAD: $($local.Substring(0,8)))"
        $script:Summary.Skipped++
        return $State
    }

    # Pull
    $pull = Invoke-Git -WorkDir $Path -Arguments @('pull', 'origin', $Branch)
    if ($pull.ExitCode -ne 0) {
        Write-Log "  git pull помилка: $($pull.StdErr)" -Level ERROR
        $script:Summary.Errors++
        return $State
    }

    $newHash = (Invoke-Git -WorkDir $Path -Arguments @('rev-parse', 'HEAD')).StdOut
    $State[$Path] = $newHash
    Write-Log "  Оновлено: $($local.Substring(0,8)) → $($newHash.Substring(0,8))"
    $script:Summary.Updated++
    return $State
}

# ══════════════════════════════════════════════════════════════════════════════
# MAIN
# ══════════════════════════════════════════════════════════════════════════════
try {
    # ── 1. Validate git ──────────────────────────────────────────────────────
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
        Write-Host '[FATAL] git не знайдено у PATH'
        exit 1
    }

    # ── 2. Read config ───────────────────────────────────────────────────────
    if (-not (Test-Path $ConfigPath)) {
        Write-Host "[FATAL] Конфіг не знайдено: $ConfigPath"
        exit 1
    }

    $cfgObj = Get-Content -Path $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json

    $repoUrl        = if ($cfgObj.RepoUrl)        { $cfgObj.RepoUrl }        else { '' }
    $referenceClone = if ($cfgObj.ReferenceClone) { $cfgObj.ReferenceClone } else { '' }
    $searchRoot     = if ($cfgObj.SearchRoot)     { $cfgObj.SearchRoot }     else { '' }
    $branch         = if ($cfgObj.Branch)         { $cfgObj.Branch }         else { 'main' }
    $stateFilePath  = if ($cfgObj.StateFile)      { $cfgObj.StateFile }      else { '' }
    $logDir         = if ($cfgObj.LogDir)         { $cfgObj.LogDir }         else { '' }
    $retentionDays  = if ($cfgObj.LogRetentionDays) { $cfgObj.LogRetentionDays } else { 3 }

    # Defaults relative to script root
    if ([string]::IsNullOrWhiteSpace($logDir))       { $logDir       = Join-Path $PSScriptRoot 'logs' }
    if ([string]::IsNullOrWhiteSpace($stateFilePath)) { $stateFilePath = Join-Path $PSScriptRoot 'state.json' }

    # Validate required fields
    if ([string]::IsNullOrWhiteSpace($repoUrl))        { Write-Host '[FATAL] RepoUrl порожній у конфігу';        exit 1 }
    if ([string]::IsNullOrWhiteSpace($referenceClone))  { Write-Host '[FATAL] ReferenceClone порожній у конфігу';  exit 1 }
    if ([string]::IsNullOrWhiteSpace($searchRoot))      { Write-Host '[FATAL] SearchRoot порожній у конфігу';      exit 1 }
    if (-not (Test-Path $referenceClone -PathType Container)) { Write-Host "[FATAL] ReferenceClone не існує: $referenceClone"; exit 1 }
    if (-not (Test-Path $searchRoot     -PathType Container)) { Write-Host "[FATAL] SearchRoot не існує: $searchRoot";         exit 1 }

    # ── 3. Setup logging ─────────────────────────────────────────────────────
    if (-not (Test-Path $logDir)) { New-Item -Path $logDir -ItemType Directory -Force | Out-Null }

    $script:LogFilePath = Join-Path $logDir ("update-repo_{0}.log" -f (Get-Date -Format 'yyyy-MM-dd'))

    Write-Log '═══ Запуск update-repo ═══'

    # ── 4. Rotate old logs ───────────────────────────────────────────────────
    Remove-OldLogs -LogDir $logDir -RetentionDays $retentionDays

    # ── 5. Load state ────────────────────────────────────────────────────────
    $state = @{}
    if (Test-Path $stateFilePath) {
        $raw = Get-Content -Path $stateFilePath -Raw -Encoding UTF8
        if (-not [string]::IsNullOrWhiteSpace($raw)) {
            $stateObj = $raw | ConvertFrom-Json
            foreach ($prop in $stateObj.PSObject.Properties) {
                $state[$prop.Name] = $prop.Value
            }
        }
    }

    # ── 6. Fast-path: check reference clone ──────────────────────────────────
    Write-Log "Еталонний клон: $referenceClone"

    $fetchRef = Invoke-Git -WorkDir $referenceClone -Arguments @('fetch', '--prune')
    if ($fetchRef.ExitCode -ne 0) {
        Write-Log "git fetch помилка в еталонному клоні: $($fetchRef.StdErr)" -Level ERROR
        exit 1
    }

    $refLocal  = (Invoke-Git -WorkDir $referenceClone -Arguments @('rev-parse', 'HEAD')).StdOut
    $refRemote = (Invoke-Git -WorkDir $referenceClone -Arguments @('rev-parse', "origin/$branch")).StdOut

    if (-not $refRemote) {
        Write-Log "Не вдалося отримати origin/$branch в еталонному клоні" -Level ERROR
        exit 1
    }

    if ($refLocal -eq $refRemote) {
        Write-Log "Нових комітів немає (HEAD: $($refLocal.Substring(0,8))). Рекурсивний пошук пропущено."
        Write-Log '═══ Завершено (без змін) ═══'
        exit 0
    }

    Write-Log "Виявлено нові коміти: локальний $($refLocal.Substring(0,8)) ≠ remote $($refRemote.Substring(0,8))"

    # Update reference clone first
    $state = Update-Clone -Path $referenceClone -Branch $branch -State $state

    # ── 7. Recursive search for other clones ─────────────────────────────────
    Write-Log "Рекурсивний пошук клонів у: $searchRoot"

    $normalizedTarget = Get-NormalizedUrl $repoUrl
    $refFullPath = (Resolve-Path $referenceClone).Path

    $gitDirs = Get-ChildItem -Path $searchRoot -Recurse -Directory -Filter '.git' -Force -ErrorAction SilentlyContinue

    $clones = @()
    foreach ($gd in $gitDirs) {
        $repoDir = $gd.Parent.FullName

        # Skip reference clone (already updated)
        if ((Resolve-Path $repoDir).Path -eq $refFullPath) { continue }

        $urlResult = Invoke-Git -WorkDir $repoDir -Arguments @('remote', 'get-url', 'origin')
        if ($urlResult.ExitCode -ne 0) { continue }

        $normalizedOrigin = Get-NormalizedUrl $urlResult.StdOut
        if ($normalizedOrigin -eq $normalizedTarget) {
            $clones += $repoDir
        }
    }

    Write-Log "Знайдено клонів (крім еталонного): $($clones.Count)"

    # ── 8. Update each clone ─────────────────────────────────────────────────
    foreach ($clonePath in $clones) {
        try {
            $state = Update-Clone -Path $clonePath -Branch $branch -State $state
        }
        catch {
            Write-Log "Виняток при оновленні $clonePath : $_" -Level ERROR
            $script:Summary.Errors++
        }
    }

    # ── 9. Save state ───────────────────────────────────────────────────────
    $state | ConvertTo-Json -Depth 5 | Set-Content -Path $stateFilePath -Encoding UTF8
    Write-Log "State збережено: $stateFilePath"

    # ── 10. Summary ──────────────────────────────────────────────────────────
    $s = $script:Summary
    Write-Log "═══ Підсумок: оновлено=$($s.Updated), без змін=$($s.Skipped), помилок=$($s.Errors) ═══"

    if ($s.Errors -gt 0) { exit 1 } else { exit 0 }
}
catch {
    Write-Log "FATAL: $_" -Level ERROR
    Write-Log $_.ScriptStackTrace -Level ERROR
    exit 1
}
