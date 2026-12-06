#requires -version 5
<#
  Game-Mode.ps1
  Temporary, process-scoped input-lag reduction for a gaming session:
    - raises the system timer resolution to 0.5-1 ms (timeBeginPeriod +
      NtSetTimerResolution). Default Windows granularity is ~15.6 ms, which
      adds up to one extra frame of input latency in some engines;
    - optionally raises the priority of the game process(es);
    - restores everything when you stop it (Ctrl+C or -Seconds).

  No permanent changes, no registry edits, no reboot.
  Run it before launching/while playing; keep the window open.

  Examples:
    .\Game-Mode.ps1
    .\Game-Mode.ps1 -Process cs2,dota2 -Seconds 3600
    .\Game-Mode.ps1 -Process valorant -Priority AboveNormal
#>

[CmdletBinding()]
param(
    [string[]]$Process = @(),
    [int]$Seconds = 0,
    [ValidateSet('Normal', 'AboveNormal', 'High', 'RealTime')]
    [string]$Priority = 'High',
    [switch]$NoTimerBoost,
    [switch]$Quiet
)

$ErrorActionPreference = 'Continue'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}

function Head($t) { Write-Host ""; Write-Host "=== $t ===" -ForegroundColor Cyan }
function Info($t) { if (-not $Quiet) { Write-Host "  $t" -ForegroundColor Gray } }
function Ok($t)   { Write-Host "  [OK] $t" -ForegroundColor Green }
function Warn($t) { Write-Host "  [--] $t" -ForegroundColor DarkYellow }

if (-not ('GameModeNative' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class GameModeNative {
    [DllImport("winmm.dll")]
    public static extern uint timeBeginPeriod(uint period);
    [DllImport("winmm.dll")]
    public static extern uint timeEndPeriod(uint period);
    [DllImport("ntdll.dll")]
    public static extern int NtSetTimerResolution(uint desired, bool set, out uint current);
    [DllImport("ntdll.dll")]
    public static extern int NtQueryTimerResolution(out uint minimum, out uint maximum, out uint current);
}
'@
}

function Get-TimerMs {
    [uint32]$a = 0; [uint32]$b = 0; [uint32]$c = 0
    try {
        if ([GameModeNative]::NtQueryTimerResolution([ref]$a, [ref]$b, [ref]$c) -eq 0) {
            return [math]::Round($c / 10000.0, 3)
        }
    } catch {}
    return $null
}

$timerRequested = $false
$winmmRequested = $false
$originalPriority = @{}

function Stop-GameMode {
    foreach ($id in @($originalPriority.Keys)) {
        try {
            $p = Get-Process -Id $id -ErrorAction SilentlyContinue
            if ($p) { $p.PriorityClass = $originalPriority[$id] }
        } catch {}
    }
    if ($winmmRequested) {
        try { [GameModeNative]::timeEndPeriod(1) | Out-Null } catch {}
    }
    if ($timerRequested) {
        try {
            [uint32]$cur = 0
            [GameModeNative]::NtSetTimerResolution(0, $false, [ref]$cur) | Out-Null
        } catch {}
    }
}

try {
    Head "Game Mode"
    $before = Get-TimerMs
    Info ("timer before: {0} ms" -f $(if ($null -ne $before) { $before } else { 'n/a' }))

    if (-not $NoTimerBoost) {
        try {
            [GameModeNative]::timeBeginPeriod(1) | Out-Null
            $winmmRequested = $true
        } catch { Warn ("timeBeginPeriod: {0}" -f $_.Exception.Message) }
        try {
            [uint32]$cur = 0
            if ([GameModeNative]::NtSetTimerResolution(5000, $true, [ref]$cur) -eq 0) {
                $timerRequested = $true
            }
        } catch {}
        $after = Get-TimerMs
        Ok ("timer now: {0} ms (was {1} ms)" -f $(if ($null -ne $after) { $after } else { 'n/a' }), $(if ($null -ne $before) { $before } else { 'n/a' }))
        if ($null -ne $after -and $after -gt 1.1) {
            Warn "Timer did not drop below 1 ms; some systems clamp it. It is still lower than default."
        }
    } else {
        Info "timer boost skipped (-NoTimerBoost)"
    }

    # Apply priority to currently running matches and keep watching for new ones.
    function Update-GamePriority {
        if ($Process.Count -eq 0) { return }
        foreach ($name in $Process) {
            $clean = ($name -replace '\.exe$', '')
            $procs = @(Get-Process -Name $clean -ErrorAction SilentlyContinue)
            foreach ($p in $procs) {
                if ($originalPriority.ContainsKey($p.Id)) { continue }
                try {
                    $originalPriority[$p.Id] = $p.PriorityClass
                    $p.PriorityClass = $Priority
                    Ok ("{0} (pid {1}) -> {2}" -f $p.ProcessName, $p.Id, $Priority)
                } catch {
                    Warn ("{0}: {1}" -f $clean, $_.Exception.Message)
                }
            }
        }
    }

    Update-GamePriority

    if ($Process.Count -gt 0) {
        Info ("watching: {0}" -f (($Process | ForEach-Object { $_ -replace '\.exe$', '' }) -join ', '))
    } else {
        Info "no -Process given; only the timer boost is active"
    }
    Info "Ctrl+C to stop and restore." 

    $start = Get-Date
    $lastPrint = Get-Date
    while ($true) {
        Start-Sleep -Milliseconds 500
        Update-GamePriority
        $elapsed = (Get-Date) - $start
        if ($Seconds -gt 0 -and $elapsed.TotalSeconds -ge $Seconds) { break }
        if (-not $Quiet -and ((Get-Date) - $lastPrint).TotalSeconds -ge 15) {
            $t = Get-TimerMs
            Write-Host ("  [{0:hh\:mm\:ss}] timer={1} ms, boosted procs={2}" -f $elapsed, $(if ($null -ne $t) { $t } else { 'n/a' }), $originalPriority.Count) -ForegroundColor DarkGray
            $lastPrint = Get-Date
        }
    }
} finally {
    Head "Restoring"
    Stop-GameMode
    $now = Get-TimerMs
    Ok ("timer restored: {0} ms" -f $(if ($null -ne $now) { $now } else { 'n/a' }))
    Ok "process priorities restored"
}
