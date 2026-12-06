#requires -version 5
<#
  Measure-Latency.ps1
  Measures what actually affects ping and input lag:
    - RTT / jitter / p95 / packet loss to the router and public targets;
    - Windows timer resolution (affects input-to-photon latency);
    - DPC / ISR load (driver interrupts can cause micro-stutter);
    - relevant settings: Nagle, interrupt moderation, RSS, power plan,
      HAGS, Game Mode, Game DVR, mouse acceleration;
    - optional bufferbloat test under load (-Bufferbloat).

  Gives a 0-100 score and saves a JSON report in reports\.
  Compare runs with -Compare <file> or automatically against reports\baseline.json.

  Examples:
    .\Measure-Latency.ps1
    .\Measure-Latency.ps1 -Bufferbloat
    .\Measure-Latency.ps1 -Baseline
    .\Measure-Latency.ps1 -Compare .\reports\baseline.json
#>

[CmdletBinding()]
param(
    [string[]]$Targets,
    [int]$Count = 30,
    [int]$TimeoutMs = 1000,
    [int]$IntervalMs = 40,
    [switch]$Bufferbloat,
    [switch]$Baseline,
    [string]$Compare,
    [switch]$NoSave
)

$ErrorActionPreference = 'Continue'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}

$script:Version = '2.0.0'

$script:Notes = New-Object System.Collections.Generic.List[string]
$script:Root  = $PSScriptRoot
function Head($t) { Write-Host ""; Write-Host "=== $t ===" -ForegroundColor Cyan }
function Val($v, $d = 1) {
    if ($null -eq $v) { return 'n/a' }
    try { return [string][math]::Round([double]$v, $d) } catch { return [string]$v }
}

# ----------------------------------------------------------------------
# Targets
# ----------------------------------------------------------------------
$gateway = $null
try {
    $gateway = (Get-NetIPConfiguration | Where-Object { $_.IPv4DefaultGateway -ne $null } |
                Select-Object -First 1).IPv4DefaultGateway.NextHop
} catch {}

if (-not $Targets -or $Targets.Count -eq 0) {
    $Targets = @()
    if ($gateway) { $Targets += $gateway }
    $Targets += @('1.1.1.1', '8.8.8.8', 'ya.ru')
}
$Targets = @($Targets | Select-Object -Unique)

function Resolve-Target([string]$t) {
    if ($t -match '^\d{1,3}(\.\d{1,3}){3}$') { return $t }
    try {
        $a = [System.Net.Dns]::GetHostAddresses($t) |
             Where-Object { $_.AddressFamily -eq 'InterNetwork' } |
             Select-Object -First 1
        if ($a) { return $a.IPAddressToString }
    } catch {}
    return $t
}

function Measure-PingStats {
    param([string]$Target, [int]$N = 30, [int]$Timeout = 1000, [int]$Interval = 40)
    $rtts = New-Object System.Collections.Generic.List[double]
    $lost = 0
    if ($N -lt 1) { $N = 1 }
    for ($i = 0; $i -lt $N; $i++) {
        try {
            $ping = New-Object System.Net.NetworkInformation.Ping
            $r = $ping.Send($Target, $Timeout)
            $ping.Dispose()
            if ($r.Status -eq 'Success') { $rtts.Add([double]$r.RoundtripTime) }
            else { $lost++ }
        } catch { $lost++ }
        if ($Interval -gt 0 -and $i -lt $N - 1) { Start-Sleep -Milliseconds $Interval }
    }
    $min = $null; $max = $null; $avg = $null; $jitter = $null; $p95 = $null
    if ($rtts.Count -gt 0) {
        $min = ($rtts | Measure-Object -Minimum).Minimum
        $max = ($rtts | Measure-Object -Maximum).Maximum
        $avg = ($rtts | Measure-Object -Average).Average
        if ($rtts.Count -gt 1) {
            $d = New-Object System.Collections.Generic.List[double]
            for ($i = 1; $i -lt $rtts.Count; $i++) { $d.Add([math]::Abs($rtts[$i] - $rtts[$i - 1])) }
            $jitter = ($d | Measure-Object -Average).Average
        } else { $jitter = 0 }
        $sorted = @($rtts | Sort-Object)
        $idx = [int][math]::Ceiling(0.95 * $sorted.Count) - 1
        if ($idx -lt 0) { $idx = 0 }
        if ($idx -ge $sorted.Count) { $idx = $sorted.Count - 1 }
        $p95 = $sorted[$idx]
    }
    $lossPct = if ($N -gt 0) { [math]::Round(100.0 * $lost / $N, 1) } else { 0 }
    return [pscustomobject]@{
        target  = $Target
        sent    = $N
        lost    = $lost
        lossPct = $lossPct
        min     = $min
        avg     = $avg
        max     = $max
        jitter  = $jitter
        p95     = $p95
    }
}

# ----------------------------------------------------------------------
# Timer resolution
# ----------------------------------------------------------------------
if (-not ('NtTimerInfo' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class NtTimerInfo {
    [DllImport("ntdll.dll")]
    public static extern int NtQueryTimerResolution(out uint minimum, out uint maximum, out uint current);
}
'@
}
[uint32]$tmin = 0; [uint32]$tmax = 0; [uint32]$tcur = 0
$timerCurMs = $null; $timerMaxMs = $null
try {
    if ([NtTimerInfo]::NtQueryTimerResolution([ref]$tmin, [ref]$tmax, [ref]$tcur) -eq 0) {
        $timerCurMs = [math]::Round($tcur / 10000.0, 3)
        $timerMaxMs = [math]::Round($tmax / 10000.0, 3)
    }
} catch {}

# ----------------------------------------------------------------------
# DPC / ISR via language-neutral WMI perf class
# ----------------------------------------------------------------------
function Get-PerfPercent([string]$Property) {
    try {
        $inst = Get-CimInstance Win32_PerfFormattedData_PerfOS_Processor -ErrorAction Stop |
                Where-Object { $_.Name -eq '_Total' } | Select-Object -First 1
        if ($inst -and $null -ne $inst.$Property) { return [double]$inst.$Property }
    } catch {}
    return $null
}
$dpc = Get-PerfPercent 'PercentDPCTime'
$isr = Get-PerfPercent 'PercentInterruptTime'

# ----------------------------------------------------------------------
# Adapter + settings
# ----------------------------------------------------------------------
$adapter = $null
try {
    $adapter = Get-NetAdapter | Where-Object {
        $_.Status -eq 'Up' -and $_.InterfaceDescription -match 'Wi-Fi|Wireless|WLAN|802\.11|FastConnect'
    } | Select-Object -First 1
    if (-not $adapter) {
        $adapter = Get-NetAdapter | Where-Object { $_.Status -eq 'Up' } | Select-Object -First 1
    }
} catch {}

$nagleOff = $null
$tcpAck = $null
if ($adapter -and $adapter.InterfaceGuid) {
    try {
        $ipk = "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\$($adapter.InterfaceGuid)"
        $p = Get-ItemProperty -Path $ipk -ErrorAction Stop
        $tcpAck = $p.TcpAckFrequency
        if ($null -ne $p.TcpAckFrequency -and $null -ne $p.TCPNoDelay) {
            $nagleOff = ($p.TcpAckFrequency -eq 1 -and $p.TCPNoDelay -eq 1)
        } else {
            $nagleOff = $false
        }
    } catch {}
}

$intMod = $null
$rssDisplay = $null
if ($adapter) {
    foreach ($kw in @('*InterruptModeration', 'InterruptModeration')) {
        try {
            $p = Get-NetAdapterAdvancedProperty -Name $adapter.Name -RegistryKeyword $kw -ErrorAction Stop |
                 Select-Object -First 1
            if ($p) { $intMod = [string]$p.DisplayValue; break }
        } catch {}
    }
    try {
        $p = Get-NetAdapterAdvancedProperty -Name $adapter.Name -RegistryKeyword '*RSS' -ErrorAction Stop |
             Select-Object -First 1
        if ($p) { $rssDisplay = [string]$p.DisplayValue }
    } catch {}
}

function Get-LinkMbps($a) {
    try {
        $s = [string]$a.LinkSpeed
        if ($s -match '([\d]+(?:[\.,][\d]+)?)') {
            return [math]::Round([double](($matches[1]) -replace ',', '.'), 0)
        }
        if ($null -ne $a.Speed) { return [math]::Round(([double]$a.Speed) / 1e6, 0) }
    } catch {}
    return $null
}

$powerSchemeName = $null
$powerSchemeGuid = $null
try {
    $line = (& powercfg /getactivescheme) -join ' '
    $m = [regex]::Match($line, '([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})\s*\(([^)]+)\)')
    if ($m.Success) {
        $powerSchemeGuid = $m.Groups[1].Value
        $powerSchemeName = $m.Groups[2].Value.Trim()
    }
} catch {}

$autoTuning = $null
try {
    $autoTuning = [string](Get-NetTCPSetting -SettingName Internet -ErrorAction Stop).AutoTuningLevelLocal
} catch {}
if (-not $autoTuning) {
    try {
        $g = (& netsh int tcp show global) -join "`n"
        $line = ($g -split "`n" | Where-Object { $_ -match 'autotun|автонастрой' } | Select-Object -First 1)
        if ($line) { $autoTuning = $line.Trim() }
    } catch {}
}

$win32prio = $null
try {
    $win32prio = (Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\PriorityControl' -ErrorAction Stop).Win32PrioritySeparation
} catch {}

$gameMode = $null
try {
    $gameMode = (Get-ItemProperty -Path 'HKCU:\Software\Microsoft\GameBar' -Name 'AutoGameModeEnabled' -ErrorAction Stop).AutoGameModeEnabled
} catch {}

$gameDvr = $null
try {
    $gameDvr = (Get-ItemProperty -Path 'HKCU:\System\GameConfigStore' -Name 'GameDVR_Enabled' -ErrorAction Stop).GameDVR_Enabled
} catch {}

$hags = $null
try {
    $hags = (Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers' -Name 'HwSchMode' -ErrorAction Stop).HwSchMode
} catch {}

$mouseSpeed = $null
try {
    $mouseSpeed = (Get-ItemProperty -Path 'HKCU:\Control Panel\Mouse' -Name 'MouseSpeed' -ErrorAction Stop).MouseSpeed
} catch {}

$wifiLine = $null
if ($adapter -and $adapter.InterfaceDescription -match 'Wi-Fi|Wireless|WLAN|802\.11|FastConnect') {
    try {
        $w = (& netsh wlan show interfaces) -join "`n"
        $parts = @()
        foreach ($k in @('SSID', 'Signal|Сигнал', 'Channel|Канал', 'Radio type|Тип радио', 'Receive rate|Скорость приема')) {
            $l = ($w -split "`n" | Where-Object { $_ -match "^\s*($k)" } | Select-Object -First 1)
            if ($l) { $parts += $l.Trim() }
        }
        if ($parts.Count -gt 0) { $wifiLine = $parts -join ' | ' }
    } catch {}
}

# ----------------------------------------------------------------------
# Measurements
# ----------------------------------------------------------------------
Head ("Latency measurement  (NetOptimize {0})" -f $script:Version)
Write-Host ("Targets : {0}" -f ($Targets -join ', ')) -ForegroundColor Gray
Write-Host ("Packets : {0} per target, timeout {1} ms" -f $Count, $TimeoutMs) -ForegroundColor Gray

$results = @()
foreach ($t in $Targets) {
    $addr = Resolve-Target $t
    Write-Host ("  {0} ..." -f $t) -ForegroundColor DarkGray -NoNewline
    $s = Measure-PingStats -Target $addr -N $Count -Timeout $TimeoutMs -Interval $IntervalMs
    $s | Add-Member -NotePropertyName name -NotePropertyValue $t
    $results += $s
    Write-Host (" avg={0} ms  jitter={1} ms  loss={2}%" -f (Val $s.avg), (Val $s.jitter), $s.lossPct) -ForegroundColor Green
}

# ----------------------------------------------------------------------
# Bufferbloat (optional)
# ----------------------------------------------------------------------
$bb = $null
if ($Bufferbloat) {
    Head "Bufferbloat (latency under load)"
    $curl = Get-Command curl.exe -ErrorAction SilentlyContinue
    if (-not $curl) {
        Write-Host "  curl.exe not found - skipped" -ForegroundColor Yellow
    } else {
        Write-Host "  idle..." -ForegroundColor DarkGray
        $idle = Measure-PingStats -Target '1.1.1.1' -N 10 -Timeout 1000 -Interval 60
        Write-Host "  loading the link at 50 MB/s..." -ForegroundColor DarkGray
        $url = 'https://speed.cloudflare.com/__down?bytes=200000000'
        $proc = $null
        try {
            $proc = Start-Process -FilePath $curl.Source `
                -ArgumentList @('-s', '--limit-rate', '50m', '-o', 'NUL', $url) `
                -PassThru -WindowStyle Hidden
            Start-Sleep -Milliseconds 1200
            $loaded = Measure-PingStats -Target '1.1.1.1' -N 12 -Timeout 1000 -Interval 60
        } catch {
            $loaded = $null
        } finally {
            if ($proc) { try { Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue } catch {} }
        }
        if ($loaded -and $null -ne $idle.avg -and $null -ne $loaded.avg) {
            $bb = [ordered]@{
                idle     = [math]::Round($idle.avg, 1)
                loaded   = [math]::Round($loaded.avg, 1)
                increase = [math]::Round($loaded.avg - $idle.avg, 1)
            }
            Write-Host ("  idle={0} ms, loaded={1} ms, increase={2} ms" -f $bb.idle, $bb.loaded, $bb.increase) -ForegroundColor Green
        } else {
            Write-Host "  could not measure under load" -ForegroundColor Yellow
        }
    }
}

# ----------------------------------------------------------------------
# Score
# ----------------------------------------------------------------------
$primary = $results | Where-Object { $_.name -eq '1.1.1.1' } | Select-Object -First 1
if (-not $primary) { $primary = $results | Where-Object { $_.name -ne $gateway } | Select-Object -First 1 }
$gwStats = $results | Where-Object { $_.name -eq $gateway } | Select-Object -First 1

$score = 100.0
if ($primary) {
    if ($null -ne $primary.jitter -and $primary.jitter -gt 2) {
        $score -= [math]::Min(20.0, ($primary.jitter - 2) * 3.0)
        $script:Notes.Add("High jitter to $($primary.name): unstable network or router.")
    }
    if ($primary.lossPct -gt 0) {
        $score -= [math]::Min(30.0, $primary.lossPct * 10.0)
        $script:Notes.Add("Packet loss to $($primary.name): $($primary.lossPct)%.")
    }
}
if ($gwStats -and $null -ne $gwStats.avg -and $gwStats.avg -gt 4) {
    $score -= [math]::Min(15.0, ($gwStats.avg - 4) * 3.0)
    $script:Notes.Add("Router RTT is $($gwStats.avg) ms - Wi-Fi or local network is the bottleneck.")
}
if ($gwStats -and $null -ne $gwStats.jitter -and $gwStats.jitter -gt 2) {
    $score -= [math]::Min(8.0, ($gwStats.jitter - 2) * 3.0)
}
if ($null -ne $dpc -and $dpc -gt 2) {
    $score -= [math]::Min(10.0, ($dpc - 2) * 4.0)
    $script:Notes.Add("DPC time $dpc% - a driver is loading the CPU; can cause stutter.")
}
if ($null -ne $isr -and $isr -gt 2) {
    $score -= [math]::Min(6.0, ($isr - 2) * 3.0)
}
if ($null -ne $timerCurMs) {
    if ($timerCurMs -gt 1.5) {
        $score -= 8
        $script:Notes.Add("Windows timer is $timerCurMs ms - run Game-Mode.ps1 while gaming.")
    } elseif ($timerCurMs -gt 1.0) {
        $score -= 4
    }
}
if ($bb -and $bb.increase -gt 10) {
    $score -= 10
    $script:Notes.Add("Bufferbloat +$($bb.increase) ms - enable SQM on the router or close downloads.")
} elseif ($bb -and $bb.increase -gt 5) {
    $score -= 5
}
if ($nagleOff -eq $false) {
    $score -= 4
    $script:Notes.Add("Nagle is not disabled - run Optimize-Network.ps1.")
}
if ($intMod -and $intMod -match '^(Enable|Enabled|Включ)') {
    $score -= 4
    $script:Notes.Add("Interrupt moderation is on - run Optimize-Network.ps1 to lower input lag.")
}
if ($null -ne $win32prio -and $win32prio -ne 38) {
    $score -= 5
    $script:Notes.Add("Win32PrioritySeparation is $win32prio - run Optimize-Network.ps1 for a foreground CPU boost.")
}
if ($null -ne $gameDvr -and $gameDvr -eq 1) {
    $score -= 3
    $script:Notes.Add("Game DVR / background recording is on - it adds micro-stutter.")
}
if ($null -ne $mouseSpeed -and [string]$mouseSpeed -ne '0') {
    $score -= 3
    $script:Notes.Add("Mouse acceleration is on - it makes aim inconsistent.")
}
if ($score -lt 0) { $score = 0 }
$score = [int][math]::Round($score, 0)
if     ($score -ge 90) { $grade = 'A' }
elseif ($score -ge 75) { $grade = 'B' }
elseif ($score -ge 60) { $grade = 'C' }
elseif ($score -ge 40) { $grade = 'D' }
else                   { $grade = 'F' }

# ----------------------------------------------------------------------
# Report object
# ----------------------------------------------------------------------
$report = [ordered]@{
    created       = (Get-Date).ToString('s')
    computer      = $env:COMPUTERNAME
    scriptVersion = $script:Version
    targets       = @($Targets)
    score         = $score
    grade         = $grade
    timer         = [ordered]@{ currentMs = $timerCurMs; maxMs = $timerMaxMs }
    dpcPct        = $dpc
    isrPct        = $isr
    config        = [ordered]@{
        adapter         = if ($adapter) { $adapter.InterfaceDescription } else { $null }
        linkMbps        = if ($adapter) { Get-LinkMbps $adapter } else { $null }
        wifi            = $wifiLine
        nagleOff        = $nagleOff
        tcpAckFrequency = $tcpAck
        interruptMod    = $intMod
        rss             = $rssDisplay
        powerScheme     = $powerSchemeName
        autotuning      = $autoTuning
        win32Priority   = $win32prio
        gameMode        = $gameMode
        gameDvr         = $gameDvr
        hags            = $hags
        mouseSpeed      = $mouseSpeed
    }
    bufferbloat   = $bb
    results       = @($results)
    notes         = @($script:Notes)
}

# ----------------------------------------------------------------------
# Output
# ----------------------------------------------------------------------
Head "Result"
Write-Host ("{0,-12} {1,7} {2,7} {3,7} {4,7} {5,7} {6,7} {7,7}" -f 'target', 'min', 'avg', 'max', 'jitter', 'p95', 'loss%', 'sent') -ForegroundColor Cyan
foreach ($r in $results) {
    Write-Host ("{0,-12} {1,7} {2,7} {3,7} {4,7} {5,7} {6,7} {7,7}" -f `
        $r.name, (Val $r.min), (Val $r.avg), (Val $r.max), (Val $r.jitter), (Val $r.p95), $r.lossPct, $r.sent)
}

Head "System state"
Write-Host ("Timer resolution : {0}" -f $(if ($null -ne $timerCurMs) { "$timerCurMs ms (max $timerMaxMs ms)" } else { 'n/a' })) -ForegroundColor Gray
Write-Host ("DPC / ISR        : {0}% / {1}%" -f (Val $dpc 2), (Val $isr 2)) -ForegroundColor Gray
Write-Host ("Power plan       : {0}" -f $(if ($powerSchemeName) { $powerSchemeName } else { 'n/a' })) -ForegroundColor Gray
Write-Host ("Nagle            : {0}" -f $(if ($null -eq $nagleOff) { 'n/a' } elseif ($nagleOff) { 'off (good)' } else { 'on (bad for games)' })) -ForegroundColor Gray
Write-Host ("Interrupt mod.   : {0}" -f $(if ($intMod) { $intMod } else { 'n/a' })) -ForegroundColor Gray
Write-Host ("RSS              : {0}" -f $(if ($rssDisplay) { $rssDisplay } else { 'n/a' })) -ForegroundColor Gray
Write-Host ("TCP autotuning   : {0}" -f $(if ($autoTuning) { $autoTuning } else { 'n/a' })) -ForegroundColor Gray
Write-Host ("Win32PrioritySep : {0}" -f $(if ($null -ne $win32prio) { $win32prio } else { 'n/a' })) -ForegroundColor Gray
Write-Host ("Game Mode / DVR  : {0} / {1}" -f $(if ($null -ne $gameMode) { $gameMode } else { '?' }), $(if ($null -ne $gameDvr) { $gameDvr } else { '?' })) -ForegroundColor Gray
Write-Host ("HAGS (HwSchMode) : {0}" -f $(if ($null -ne $hags) { $hags } else { 'n/a' })) -ForegroundColor Gray
Write-Host ("Mouse accel      : {0}" -f $(if ($null -eq $mouseSpeed) { 'n/a' } elseif ($mouseSpeed -eq '0') { 'off (good)' } else { 'on' })) -ForegroundColor Gray
if ($wifiLine) { Write-Host ("Wi-Fi            : {0}" -f $wifiLine) -ForegroundColor Gray }

if ($script:Notes.Count -gt 0) {
    Write-Host ""
    Write-Host "What to fix:" -ForegroundColor Yellow
    foreach ($n in $script:Notes) { Write-Host ("  - {0}" -f $n) -ForegroundColor Yellow }
}

Write-Host ""
$color = if ($score -ge 75) { 'Green' } elseif ($score -ge 50) { 'Yellow' } else { 'Red' }
Write-Host ("Score: {0}/100  (grade {1})" -f $score, $grade) -ForegroundColor $color
Write-Host "Note: 0 ms is physically impossible; ~2 ms to your router and ~40 ms cross-country is the floor." -ForegroundColor DarkGray

# ----------------------------------------------------------------------
# Save + compare
# ----------------------------------------------------------------------
$outDir = Join-Path $script:Root 'reports'
$savedPath = $null
if (-not $NoSave) {
    try {
        if (-not (Test-Path $outDir)) { New-Item -Path $outDir -ItemType Directory -Force | Out-Null }
        $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
        $savedPath = Join-Path $outDir ("latency-{0}.json" -f $stamp)
        ($report | ConvertTo-Json -Depth 8) | Set-Content -Path $savedPath -Encoding UTF8
        if ($Baseline) {
            $bp = Join-Path $outDir 'baseline.json'
            ($report | ConvertTo-Json -Depth 8) | Set-Content -Path $bp -Encoding UTF8
            Write-Host ("Baseline saved: {0}" -f $bp) -ForegroundColor Cyan
            $savedPath = $bp
        }
    } catch {
        Write-Host ("Could not save report: {0}" -f $_.Exception.Message) -ForegroundColor Yellow
    }
}

$comparePath = $Compare
if (-not $comparePath -and -not $Baseline) {
    $auto = Join-Path $outDir 'baseline.json'
    if (Test-Path $auto) { $comparePath = $auto }
}
if ($comparePath -and (Test-Path $comparePath)) {
    try {
        $base = Get-Content -Path $comparePath -Raw -Encoding UTF8 | ConvertFrom-Json
        Head ("Compared to {0}" -f (Split-Path $comparePath -Leaf))
        Write-Host ("{0,-12} {1,9} {2,9} {3,9} {4,9}" -f 'target', 'avg now', 'avg base', 'delta', 'jitter') -ForegroundColor Cyan
        foreach ($r in $results) {
            $b = @($base.results) | Where-Object { $_.name -eq $r.name } | Select-Object -First 1
            if (-not $b) { continue }
            $da = $null
            if ($null -ne $r.avg -and $null -ne $b.avg) { $da = [math]::Round($r.avg - $b.avg, 1) }
            $dj = $null
            if ($null -ne $r.jitter -and $null -ne $b.jitter) { $dj = [math]::Round($r.jitter - $b.jitter, 1) }
            $deltaTxt = if ($null -eq $da) { 'n/a' } elseif ($da -eq 0) { '0' } elseif ($da -gt 0) { "+$da" } else { "$da" }
            $c = 'Gray'
            if ($null -ne $da) { if ($da -lt -0.3) { $c = 'Green' } elseif ($da -gt 0.3) { $c = 'Red' } }
            Write-Host ("{0,-12} {1,9} {2,9} {3,9} {4,9}" -f $r.name, (Val $r.avg), (Val $b.avg), $deltaTxt, (Val $dj)) -ForegroundColor $c
        }
        if ($null -ne $base.score) {
            Write-Host ("Score: {0} -> {1}  ({2})" -f $base.score, $score, $(if ($score -gt $base.score) { 'improved' } elseif ($score -lt $base.score) { 'worse' } else { 'same' })) -ForegroundColor Gray
        }
    } catch {
        Write-Host ("Compare failed: {0}" -f $_.Exception.Message) -ForegroundColor Yellow
    }
} elseif ($Compare) {
    Write-Host ("Compare file not found: {0}" -f $Compare) -ForegroundColor Yellow
}

if ($savedPath -and -not $Baseline) {
    Write-Host ("Report: {0}" -f $savedPath) -ForegroundColor DarkGray
    Write-Host "Tip: .\Measure-Latency.ps1 -Baseline  (save a before/after reference)" -ForegroundColor DarkGray
}
