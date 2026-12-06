#requires -version 5
<#
  NetOptimize.ps1  (v3 engine)
  Single engine behind the 7 launchers:
    1-Optimize.bat       apply tweaks / restore from backup / dry-run
    2-Fine-Tune.bat      after reboot: RSC, LLMNR, NetBIOS, fastest DNS, MTU
    3-Game-Mode.bat      per-session 0.5 ms timer + game process priority
    4-Test-Ping.bat      multi-server ping test with a "best server" ranking
    5-Test-Network.bat   0-100 network rating + baseline compare
    Language.bat         switch RU/EN (old pack deleted, new one downloaded)
    NetBoost-Server.bat  start/stop the local NetBoost server (DNS cache + timer)

  Everything is local. Backups go to backups\, reports to reports\.
#>

[CmdletBinding()]
param(
    [ValidateSet('step1', 'optimize', 'restore', 'finetune', 'game', 'ping', 'rate',
                 'monitor', 'server', 'server-run', 'server-stop', 'lang')]
    [string]$Action = 'step1',

    [switch]$DryRun,
    [switch]$NoBackup,
    [switch]$SkipAdapterRestart,
    [switch]$Pause,

    [string[]]$GameProcesses = @(),

    [string]$BackupPath,
    [switch]$List,

    [string]$Lang,

    [string[]]$Targets,
    [switch]$Baseline,
    [string]$Compare,
    [switch]$Bufferbloat,
    [switch]$NoSave,
    [int]$Count = 0,

    [string[]]$AddServer = @(),
    [string]$RemoveServer,

    [string[]]$Process = @(),
    [ValidateSet('Normal', 'AboveNormal', 'High', 'RealTime')]
    [string]$Priority = 'High',
    [int]$Seconds = 0,

    [int]$Port = 53,
    [string[]]$Upstreams = @(),
    [switch]$NoDnsChange,
    [switch]$Yes
)

$ErrorActionPreference = 'Continue'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}

$script:Root = Split-Path -Parent $PSCommandPath
$script:Version = '3.1.1'
$script:DryRun = [bool]$DryRun
$script:NoBackup = [bool]$NoBackup
$script:SkipAdapterRestart = [bool]$SkipAdapterRestart
$script:ForceYes = [bool]$Yes
$script:Changed = 0

# ======================================================================
#  i18n
# ======================================================================
$script:LangDir = Join-Path $script:Root 'lang'
$script:ActiveDir = Join-Path $script:Root 'lang-active'

function Get-ActiveLang {
    $p = Join-Path $script:ActiveDir 'active.txt'
    if (Test-Path $p) {
        $c = ([string](Get-Content $p -Raw -ErrorAction SilentlyContinue)).Trim().ToLower()
        if ($c -in @('ru', 'en')) { return $c }
    }
    return 'ru'
}

function Get-Strings([string]$code) {
    foreach ($p in @((Join-Path $script:ActiveDir "$code.json"),
                     (Join-Path $script:LangDir "$code.json"),
                     (Join-Path $script:LangDir 'ru.json'))) {
        if (Test-Path $p) {
            try { return Get-Content $p -Raw -Encoding UTF8 | ConvertFrom-Json } catch {}
        }
    }
    return $null
}

$script:LangCode = Get-ActiveLang
$script:S = Get-Strings $script:LangCode

function T([string]$key) {
    $o = $script:S
    foreach ($part in $key.Split('.')) {
        if ($null -eq $o) { return $key }
        $o = $o.$part
    }
    if ($null -eq $o) { return $key }
    return [string]$o
}

function TF([string]$key, [object[]]$a) {
    $fmt = T $key
    try { return ($fmt -f $a) } catch { return $fmt }
}

function Section([string]$t) { Write-Host ''; Write-Host ('=== {0} ===' -f $t) -ForegroundColor Cyan }
function Ok([string]$t)      { Write-Host ('  [OK] {0}' -f $t) -ForegroundColor Green }
function Warn([string]$t)    { Write-Host ('  [--] {0}' -f $t) -ForegroundColor DarkYellow }
function Fail([string]$t)    { Write-Host ('  [!!] {0}' -f $t) -ForegroundColor Red }
function Dry([string]$t)     { Write-Host ('  [DRY] {0}' -f $t) -ForegroundColor DarkCyan }
function Info([string]$t)    { Write-Host ('  {0}' -f $t) -ForegroundColor Gray }
function Hint([string]$t)    { Write-Host ('  [i] {0}' -f $t) -ForegroundColor DarkGray }

function Wait-Exit {
    if ([Environment]::UserInteractive) {
        Write-Host ''
        try { Read-Host (T 'common.pressEnter') | Out-Null } catch {}
    }
}

function Test-Admin {
    $wid = [Security.Principal.WindowsIdentity]::GetCurrent()
    return (New-Object Security.Principal.WindowsPrincipal($wid)).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Build-ElevationArgs([string]$ForAction) {
    if (-not $ForAction) { $ForAction = $Action }
    $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"{0}"' -f $PSCommandPath),
           '-Action', $ForAction, '-Pause')
    if ($DryRun)             { $a += '-DryRun' }
    if ($NoBackup)           { $a += '-NoBackup' }
    if ($SkipAdapterRestart) { $a += '-SkipAdapterRestart' }
    if ($BackupPath)         { $a += @('-BackupPath', ('"{0}"' -f $BackupPath)) }
    if ($List)               { $a += '-List' }
    if ($Port -ne 53)        { $a += @('-Port', [string]$Port) }
    if ($Upstreams.Count -gt 0) {
        $a += '-Upstreams'
        foreach ($u in $Upstreams) { $a += ('"{0}"' -f $u) }
    }
    if ($NoDnsChange)        { $a += '-NoDnsChange' }
    if ($GameProcesses.Count -gt 0) {
        $a += '-GameProcesses'
        foreach ($g in $GameProcesses) { $a += ('"{0}"' -f $g) }
    }
    if ($Process.Count -gt 0) {
        $a += '-Process'
        foreach ($g in $Process) { $a += ('"{0}"' -f $g) }
    }
    if ($Priority -ne 'High') { $a += @('-Priority', $Priority) }
    if ($Seconds -ne 0)       { $a += @('-Seconds', [string]$Seconds) }
    return $a
}

function Invoke-Elevated([string]$ForAction) {
    Warn (T 'common.adminNeed')
    Info (T 'common.adminRelaunch')
    Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList (Build-ElevationArgs $ForAction) | Out-Null
}

function L([string]$ru, [string]$en) {
    if ($script:LangCode -eq 'en') { return $en }
    return $ru
}

function Test-Yes([string]$s) {
    $chars = T 'common.yesChars'
    if (-not $chars) { $chars = 'yY' }
    return ($s -match ('^[' + [regex]::Escape($chars) + ']'))
}

# ======================================================================
#  Generic helpers
# ======================================================================
function Get-Gateway {
    try {
        return (Get-NetIPConfiguration | Where-Object { $_.IPv4DefaultGateway -ne $null } |
                Select-Object -First 1).IPv4DefaultGateway.NextHop
    } catch {}
    return $null
}

function Get-ActiveWifi {
    try {
        $w = Get-NetAdapter | Where-Object {
            $_.Status -eq 'Up' -and $_.InterfaceDescription -match 'Wi-Fi|Wireless|WLAN|802\.11|FastConnect'
        } | Select-Object -First 1
        if ($w) { return $w }
        return (Get-NetAdapter | Where-Object {
            $_.InterfaceDescription -match 'Wi-Fi|Wireless|WLAN|802\.11|FastConnect'
        } | Select-Object -First 1)
    } catch {}
    return $null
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

function Get-TimerInfo {
    [uint32]$a = 0; [uint32]$b = 0; [uint32]$c = 0
    $o = [pscustomobject]@{ currentMs = $null; maxMs = $null }
    try {
        if ([NetOptTimer]::NtQueryTimerResolution([ref]$a, [ref]$b, [ref]$c) -eq 0) {
            $o.currentMs = [math]::Round($c / 10000.0, 3)
            $o.maxMs = [math]::Round($b / 10000.0, 3)
        }
    } catch {}
    return $o
}

if (-not ('NetOptTimer' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class NetOptTimer {
    [DllImport("winmm.dll")] public static extern uint timeBeginPeriod(uint period);
    [DllImport("winmm.dll")] public static extern uint timeEndPeriod(uint period);
    [DllImport("ntdll.dll")] public static extern int NtSetTimerResolution(uint desired, bool set, out uint current);
    [DllImport("ntdll.dll")] public static extern int NtQueryTimerResolution(out uint minimum, out uint maximum, out uint current);
}
'@
}

function Test-PingStats {
    param([string]$Target, [int]$N = 20, [int]$Timeout = 1000, [int]$Interval = 40)
    $rtts = New-Object System.Collections.Generic.List[double]
    $lost = 0
    if ($N -lt 1) { $N = 1 }
    for ($i = 0; $i -lt $N; $i++) {
        try {
            $ping = New-Object System.Net.NetworkInformation.Ping
            $r = $ping.Send($Target, $Timeout)
            $ping.Dispose()
            if ($r.Status -eq 'Success') { $rtts.Add([double]$r.RoundtripTime) } else { $lost++ }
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
        target = $Target; sent = $N; lost = $lost; lossPct = $lossPct
        min = $min; avg = $avg; max = $max; jitter = $jitter; p95 = $p95
    }
}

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

function Val($v, [int]$d = 1) {
    if ($null -eq $v) { return 'n/a' }
    try { return [string][math]::Round([double]$v, $d) } catch { return [string]$v }
}

function Get-BackupDir {
    $d = Join-Path $script:Root 'backups'
    if (-not (Test-Path $d)) { New-Item -Path $d -ItemType Directory -Force | Out-Null }
    return $d
}

function Get-ReportsDir {
    $d = Join-Path $script:Root 'reports'
    if (-not (Test-Path $d)) { New-Item -Path $d -ItemType Directory -Force | Out-Null }
    return $d
}

# ======================================================================
#  Registry backup/write
# ======================================================================
$script:RegBackup = New-Object System.Collections.ArrayList
$script:AdvBackup = New-Object System.Collections.ArrayList
$script:PowerBackup = New-Object System.Collections.ArrayList
$script:NicPowerBackup = $null
$script:QosPolicies = New-Object System.Collections.ArrayList
$script:RscBackup = New-Object System.Collections.ArrayList
$script:DnsBackup = New-Object System.Collections.ArrayList
$script:MtuBackup = New-Object System.Collections.ArrayList

function Save-RegBackup([string]$Path, [string]$Name, $OldValue, [string]$OldType, [bool]$Existed) {
    $null = $script:RegBackup.Add([ordered]@{
        path = $Path; name = $Name; type = $OldType; existed = $Existed; value = $OldValue
    })
}

function Set-RegValue {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)]$Value,
        [string]$Type = 'DWord',
        [string]$Label = ''
    )
    if ([string]::IsNullOrWhiteSpace($Label)) { $Label = $Name }
    $existed = $false; $old = $null; $oldType = $Type
    if (Test-Path $Path) {
        try {
            $item = Get-ItemProperty -Path $Path -Name $Name -ErrorAction Stop
            $existed = $true; $old = $item.$Name
            try { $oldType = (Get-Item -Path $Path).GetValueKind($Name).ToString() } catch {}
        } catch {}
    }
    Save-RegBackup $Path $Name $old $oldType $existed
    if ($script:DryRun) { Dry ('{0}  [{1}\{2}]' -f $Label, $Path, $Name); return }
    try {
        if (-not (Test-Path $Path)) { New-Item -Path $Path -Force | Out-Null }
        New-ItemProperty -Path $Path -Name $Name -Value $Value -PropertyType $Type -Force | Out-Null
        Ok ('{0} = {1}' -f $Label, $Value)
        $script:Changed++
    } catch {
        Fail ('{0}: {1}' -f $Label, $_.Exception.Message)
    }
}

function Set-NicAdvanced {
    param([string]$Nic, [string[]]$Keyword, [string]$Pattern, [string]$Label)
    try {
        $p = $null
        foreach ($kw in $Keyword) {
            $cur = Get-NetAdapterAdvancedProperty -Name $Nic -RegistryKeyword $kw -ErrorAction SilentlyContinue |
                   Select-Object -First 1
            if ($cur) { $p = $cur; break }
        }
        if (-not $p) { Warn ('{0}: {1}' -f $Label, (T 'common.unsupported')); return }
        $display = @($p.ValidDisplayValues)
        $regs = @($p.ValidRegistryValues)
        for ($i = 0; $i -lt $display.Count; $i++) {
            if ($display[$i] -match $Pattern -and $regs.Count -gt $i) {
                $null = $script:AdvBackup.Add([ordered]@{
                    name = $Nic; keyword = $Keyword; registryValue = $p.RegistryValue
                    displayValue = $p.DisplayValue; label = $Label
                })
                if ($script:DryRun) { Dry ('{0} -> {1}' -f $Label, $display[$i]); return }
                Set-NetAdapterAdvancedProperty -Name $Nic -RegistryKeyword $Keyword `
                    -RegistryValue $regs[$i] -NoRestart -ErrorAction Stop
                Ok ('{0} -> {1}' -f $Label, $display[$i])
                $script:Changed++
                return
            }
        }
        Warn ('{0}: {1}' -f $Label, (T 'common.novalue'))
    } catch {
        Warn ('{0}: {1}' -f $Label, $_.Exception.Message)
    }
}

# ---------- Power ----------
$script:PowerRoot = 'HKLM:\SYSTEM\CurrentControlSet\Control\Power\User\PowerSchemes'
$script:ActiveScheme = $null
try {
    $script:ActiveScheme = (Get-ItemProperty -Path $script:PowerRoot -Name 'ActivePowerScheme' -ErrorAction Stop).ActivePowerScheme
} catch {}

function Get-PowerValue([string]$Sub, [string]$Setting, [string]$Scheme) {
    $path = Join-Path $script:PowerRoot (Join-Path $Scheme (Join-Path $Sub $Setting))
    $ac = $null; $dc = $null; $acEx = $false; $dcEx = $false
    if (Test-Path $path) {
        try {
            $p = Get-ItemProperty -Path $path -ErrorAction Stop
            if ($null -ne $p.ACSettingIndex) { $ac = [uint32]$p.ACSettingIndex; $acEx = $true }
            if ($null -ne $p.DCSettingIndex) { $dc = [uint32]$p.DCSettingIndex; $dcEx = $true }
        } catch {}
    }
    return [pscustomobject]@{ Ac = $ac; Dc = $dc; AcExisted = $acEx; DcExisted = $dcEx }
}

function Set-PowerValue {
    param([string]$Sub, [string]$Setting, $Ac, $Dc, [string]$Label)
    if (-not $script:ActiveScheme) { Warn ('{0}: {1}' -f $Label, (T 'common.noPowerScheme')); return }
    $old = Get-PowerValue $Sub $Setting $script:ActiveScheme
    $null = $script:PowerBackup.Add([ordered]@{
        scheme = $script:ActiveScheme; sub = $Sub; setting = $Setting
        ac = $old.Ac; dc = $old.Dc; acExisted = $old.AcExisted; dcExisted = $old.DcExisted; label = $Label
    })
    if ($script:DryRun) { Dry ('{0} (AC={1} DC={2})' -f $Label, $Ac, $Dc); return }
    try {
        if ($null -ne $Ac) { & powercfg /setacvalueindex SCHEME_CURRENT $Sub $Setting $Ac | Out-Null }
        if ($null -ne $Dc) { & powercfg /setdcvalueindex SCHEME_CURRENT $Sub $Setting $Dc | Out-Null }
        Ok ('{0} (AC={1})' -f $Label, $Ac)
        $script:Changed++
    } catch {
        Warn ('{0}: {1}' -f $Label, $_.Exception.Message)
    }
}

function Save-Backup([string]$Kind, $Extra) {
    if ($script:NoBackup -or $script:DryRun -or $script:Changed -eq 0) { return $null }
    try {
        $dir = Get-BackupDir
        $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
        $path = Join-Path $dir ('{0}-{1}.json' -f $Kind, $stamp)
        $obj = [ordered]@{
            kind = $Kind
            created = (Get-Date).ToString('s')
            computer = $env:COMPUTERNAME
            scriptVersion = $script:Version
            powerScheme = $script:ActiveScheme
            nicPower = $script:NicPowerBackup
            advanced = @($script:AdvBackup)
            registry = @($script:RegBackup)
            power = @($script:PowerBackup)
            qos = @($script:QosPolicies)
            rsc = @($script:RscBackup)
            dns = @($script:DnsBackup)
            mtu = @($script:MtuBackup)
        }
        if ($Extra) { foreach ($k in $Extra.Keys) { $obj[$k] = $Extra[$k] } }
        $obj | ConvertTo-Json -Depth 8 | Set-Content -Path $path -Encoding UTF8
        return $path
    } catch {
        Warn ('{0}: {1}' -f (T 'common.backupFailed'), $_.Exception.Message)
        return $null
    }
}

# ======================================================================
#  ACTION: step1 (menu)
# ======================================================================
function Invoke-Step1 {
    while ($true) {
        Write-Host ''
        Write-Host ('=== {0} ===' -f (T 'step1.title')) -ForegroundColor Cyan
        Write-Host ('NetOptimize {0}  |  {1}' -f $script:Version, $script:LangCode.ToUpper()) -ForegroundColor DarkGray
        Write-Host ''
        if (Test-Admin) { Info (T 'step1.adminYes') } else { Info (T 'step1.adminNo') }
        Write-Host ''
        Write-Host (T 'step1.menu')
        Write-Host ''
        $c = Read-Host (T 'step1.prompt')
        switch ($c) {
            '1' {
                if (Test-Admin) { Invoke-Optimize; Wait-Exit } else { Invoke-Elevated 'optimize'; return }
            }
            '2' {
                if (Test-Admin) { Invoke-Restore; Wait-Exit } else { Invoke-Elevated 'restore'; return }
            }
            '3' {
                $script:DryRun = $true
                Invoke-Optimize
                $script:DryRun = $false
                Wait-Exit
            }
            '0' { return }
            default { }
        }
    }
}

# ======================================================================
#  ACTION: optimize
# ======================================================================
function Invoke-Optimize {
    if (-not (Test-Admin) -and -not $script:DryRun) { Invoke-Elevated; return }
    Write-Host ('NetOptimize {0}' -f $script:Version) -ForegroundColor DarkGray
    if ($script:DryRun) { Write-Host (T 'common.dryRun') -ForegroundColor Yellow }

    Section (T 'opt.sec.adapter')
    $wifi = Get-ActiveWifi
    $activeNics = @(Get-NetAdapter | Where-Object { $_.Status -eq 'Up' })
    if ($wifi) { Ok (TF 'opt.wifiFound' @($wifi.Name, $wifi.InterfaceDescription)) }
    else { Warn (T 'opt.wifiNone') }
    if ($activeNics.Count -gt 0) { Info ((T 'opt.activeNics') + ' ' + (($activeNics | ForEach-Object { $_.Name }) -join ', ')) }

    if ($wifi) {
        Section (T 'opt.sec.wifiPower')
        try {
            $pm = Get-NetAdapterPowerManagement -Name $wifi.Name -ErrorAction Stop
            $script:NicPowerBackup = [ordered]@{
                name = $wifi.Name
                allowComputerToTurnOffDevice = [string]$pm.AllowComputerToTurnOffDevice
            }
            if ($script:DryRun) { Dry (T 'opt.wifiPowerOff') }
            else {
                Set-NetAdapterPowerManagement -Name $wifi.Name -AllowComputerToTurnOffDevice Disabled -ErrorAction Stop
                Ok (T 'opt.wifiPowerOff')
                $script:Changed++
            }
        } catch { Warn ('{0}: {1}' -f (T 'opt.sec.wifiPower'), $_.Exception.Message) }

        Section (T 'opt.sec.wifiRadio')
        $tweaks = @(
            @{ K = 'StaPreferredBand'; P = '5\s*GHz|5\s*ГГц'; L = 'Preferred band = 5 GHz' },
            @{ K = '*RSS'; P = '^(Enable|Enabled|Включ)'; L = 'RSS = on' },
            @{ K = 'enableWmmTxop'; P = '^(Enable|Enabled|Включ)'; L = 'WMM / TXOP = on' },
            @{ K = @('InterruptModeration', '*InterruptModeration'); P = '^(Disabled|Off|Отключ|Выкл)'; L = 'Interrupt moderation = off' },
            @{ K = 'EnableEEEE'; P = '^(Disabled|Off|Отключ|Выкл)'; L = 'EEE = off' },
            @{ K = 'EEEE'; P = '^(Disabled|Off|Отключ|Выкл)'; L = 'EEE = off' },
            @{ K = 'FlowControl'; P = '^(Disabled|Off|Отключ|Выкл)'; L = 'Flow control = off' },
            @{ K = 'uAPSD'; P = '^(Disabled|Off|Отключ|Выкл)'; L = 'U-APSD = off' },
            @{ K = 'UAPSD'; P = '^(Disabled|Off|Отключ|Выкл)'; L = 'U-APSD = off' },
            @{ K = 'MIMOPowerSaveMode'; P = 'No SMPS|Disable|Отключ'; L = 'MIMO power save = off' },
            @{ K = 'PowerSaveMode'; P = 'CAM|Max.*Performance|Максим'; L = 'Wi-Fi power save = CAM' },
            @{ K = 'PacketCoalescing'; P = '^(Disabled|Off|Отключ)'; L = 'Packet coalescing = off' },
            @{ K = 'EnableDynamicMimoPowerSave'; P = '^(Disabled|Off|Отключ)'; L = 'Dynamic MIMO = off' },
            @{ K = @('RoamingAggressiveness', 'roamPolicy'); P = '^(1|Lowest|Наименьш)'; L = 'Roaming = lowest' },
            @{ K = '*IdleRestriction'; P = '^(Disabled|Off|Отключ|Выкл)'; L = 'Idle power down = off' }
        )
        foreach ($t in $tweaks) { Set-NicAdvanced -Nic $wifi.Name -Keyword $t.K -Pattern $t.P -Label $t.L }
    }

    Section (T 'opt.sec.tcp')
    $tcpGuids = New-Object System.Collections.Generic.List[string]
    if ($wifi -and $wifi.InterfaceGuid) { $tcpGuids.Add([string]$wifi.InterfaceGuid) }
    foreach ($cfg in @(Get-NetIPConfiguration)) {
        if ($cfg.NetAdapter -and $cfg.NetAdapter.Status -eq 'Up' -and
            $cfg.NetAdapter.InterfaceGuid -and $cfg.NetAdapter.HardwareInterface) {
            $g = [string]$cfg.NetAdapter.InterfaceGuid
            if (-not $tcpGuids.Contains($g)) { $tcpGuids.Add($g) }
        }
    }
    if ($tcpGuids.Count -eq 0) { Warn (T 'opt.tcpNoIfaces') }
    foreach ($g in $tcpGuids) {
        $ipKey = "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\$g"
        if (Test-Path $ipKey) {
            Set-RegValue -Path $ipKey -Name 'TcpAckFrequency' -Value 1 -Type DWord -Label 'TcpAckFrequency=1 (Nagle off)'
            Set-RegValue -Path $ipKey -Name 'TCPNoDelay' -Value 1 -Type DWord -Label 'TCPNoDelay=1'
            Set-RegValue -Path $ipKey -Name 'TcpDelAckTicks' -Value 0 -Type DWord -Label 'TcpDelAckTicks=0'
        } else { Warn ('{0} {1}' -f (T 'opt.tcpKeyMissing'), $ipKey) }
    }
    if (-not $script:DryRun) {
        try { & netsh int tcp set global autotuninglevel=normal | Out-Null; Ok 'TCP autotuning = normal'; $script:Changed++ } catch {}
        try { & netsh int tcp set global rss=enabled | Out-Null; Ok 'TCP RSS = enabled'; $script:Changed++ } catch {}
    }

    # Receive Segment Coalescing off (adds latency, saves CPU)
    Section (T 'opt.sec.rsc')
    $rscNics = @(Get-NetAdapter | Where-Object { $_.Status -eq 'Up' -and $_.HardwareInterface })
    foreach ($n in $rscNics) {
        try {
            $r = Get-NetAdapterRsc -Name $n.Name -ErrorAction Stop | Select-Object -First 1
            if (-not $r) { continue }
            if ($r.IPv4Enabled -or $r.IPv6Enabled) {
                $null = $script:RscBackup.Add([ordered]@{
                    name = $n.Name; ipv4 = [bool]$r.IPv4Enabled; ipv6 = [bool]$r.IPv6Enabled
                })
                if ($script:DryRun) { Dry ('RSC off: {0}' -f $n.Name) }
                else {
                    Disable-NetAdapterRsc -Name $n.Name -ErrorAction Stop
                    Ok ('RSC off: {0}' -f $n.Name)
                    $script:Changed++
                }
            }
        } catch { Warn ('RSC {0}: {1}' -f $n.Name, $_.Exception.Message) }
    }

    if ($GameProcesses.Count -gt 0) {
        Section (T 'opt.sec.qos')
        foreach ($g in $GameProcesses) {
            $exe = [string]$g
            if ($exe -notmatch '\.exe$') { $exe = "$exe.exe" }
            $policyName = "NetOptimize-$exe"
            if ($script:DryRun) { Dry ('QoS {0} -> DSCP 46 (EF)' -f $exe); continue }
            try {
                Get-NetQosPolicy -Name $policyName -ErrorAction SilentlyContinue |
                    Remove-NetQosPolicy -Confirm:$false -ErrorAction SilentlyContinue
                New-NetQosPolicy -Name $policyName -AppPathNameMatchCondition $exe `
                    -DSCPAction 46 -NetworkProfile All -ErrorAction Stop | Out-Null
                $null = $script:QosPolicies.Add($policyName)
                Ok ('QoS: {0} -> DSCP 46 (EF)' -f $exe)
                $script:Changed++
            } catch { Warn ('QoS {0}: {1}' -f $exe, $_.Exception.Message) }
        }
    } else {
        Hint (T 'opt.qosHint')
    }

    Section (T 'opt.sec.sched')
    $sp = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile'
    Set-RegValue -Path $sp -Name 'NetworkThrottlingIndex' -Value (-1) -Type DWord -Label 'NetworkThrottlingIndex = off'
    Set-RegValue -Path $sp -Name 'SystemResponsiveness' -Value 10 -Type DWord -Label 'SystemResponsiveness = 10'
    $games = Join-Path $sp 'Tasks\Games'
    Set-RegValue -Path $games -Name 'GPU Priority' -Value '8' -Type String -Label 'MMCSS GPU priority = 8'
    Set-RegValue -Path $games -Name 'Priority' -Value '6' -Type String -Label 'MMCSS priority = 6'
    Set-RegValue -Path $games -Name 'Scheduling Category' -Value 'High' -Type String -Label 'MMCSS scheduling = High'
    Set-RegValue -Path $games -Name 'SFIO Priority' -Value 'High' -Type String -Label 'MMCSS SFIO = High'
    Set-RegValue -Path $games -Name 'Affinity' -Value '0' -Type String -Label 'MMCSS affinity = 0'
    Set-RegValue -Path $games -Name 'Background Only' -Value 'False' -Type String -Label 'MMCSS background = False'
    Set-RegValue -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\PriorityControl' `
        -Name 'Win32PrioritySeparation' -Value 38 -Type DWord -Label 'Win32PrioritySeparation = 38'
    Set-RegValue -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Power\PowerThrottling' `
        -Name 'PowerThrottlingOff' -Value 1 -Type DWord -Label 'Power throttling = off'
    Set-RegValue -Path 'HKCU:\Software\Microsoft\GameBar' `
        -Name 'AutoGameModeEnabled' -Value 1 -Type DWord -Label 'Game Mode = on'
    Set-RegValue -Path 'HKCU:\Software\Microsoft\GameBar' `
        -Name 'AllowAutoGameMode' -Value 1 -Type DWord -Label 'Auto Game Mode = on'
    Set-RegValue -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Psched' `
        -Name 'NonBestEffortLimit' -Value 0 -Type DWord -Label 'QoS reserved bandwidth = 0'

    Section (T 'opt.sec.dvr')
    Set-RegValue -Path 'HKCU:\System\GameConfigStore' -Name 'GameDVR_Enabled' -Value 0 -Type DWord -Label 'GameDVR = 0'
    Set-RegValue -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR' `
        -Name 'AppCaptureEnabled' -Value 0 -Type DWord -Label 'AppCapture = 0'
    Set-RegValue -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\GameDVR' `
        -Name 'AllowGameDVR' -Value 0 -Type DWord -Label 'Policy AllowGameDVR = 0'

    Section (T 'opt.sec.input')
    Set-RegValue -Path 'HKCU:\Control Panel\Mouse' -Name 'MouseSpeed' -Value '0' -Type String -Label 'Mouse acceleration = off'
    Set-RegValue -Path 'HKCU:\Control Panel\Mouse' -Name 'MouseThreshold1' -Value '0' -Type String -Label 'MouseThreshold1 = 0'
    Set-RegValue -Path 'HKCU:\Control Panel\Mouse' -Name 'MouseThreshold2' -Value '0' -Type String -Label 'MouseThreshold2 = 0'
    if (-not $script:DryRun) {
        try {
            if (-not ('NetOptMouse' -as [type])) {
                Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class NetOptMouse {
    [DllImport("user32.dll", SetLastError = true)]
    public static extern bool SystemParametersInfo(uint uiAction, uint uiParam, int[] pvParam, uint fWinIni);
}
'@
            }
            $accel = New-Object int[] 3
            $accel[0] = 0; $accel[1] = 0; $accel[2] = 0
            [void][NetOptMouse]::SystemParametersInfo(0x0004, 0, $accel, 0x0001)
            Ok (T 'opt.mouseLive')
        } catch { Warn ('{0}: {1}' -f (T 'opt.mouseLive'), $_.Exception.Message) }
    }

    Section (T 'opt.sec.power')
    $prevScheme = $script:ActiveScheme
    if ($script:DryRun) { Dry (T 'opt.powerUltimate') }
    else {
        $ultimate = 'e9a42b02-d5df-448d-aa00-03f14749eb61'
        $out = & powercfg /setactive $ultimate 2>&1
        if ($LASTEXITCODE -ne 0) {
            $dup = & powercfg -duplicatescheme $ultimate 2>&1 | Out-String
            $m = [regex]::Match($dup, '([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})')
            if ($m.Success) { & powercfg /setactive $m.Groups[1].Value | Out-Null }
            if ($LASTEXITCODE -ne 0) {
                & powercfg /setactive SCHEME_HIGH | Out-Null
                if ($LASTEXITCODE -eq 0) { Ok (T 'opt.powerHigh') } else { Warn (T 'opt.powerFailed') }
            } else { Ok (T 'opt.powerUltimate') }
        } else { Ok (T 'opt.powerUltimate') }
        $script:Changed++
        $script:ActiveScheme = $prevScheme
    }

    $SUB_PROC = '54533251-82be-4824-96c1-47b60b740d00'
    $SET_PROCMIN = '893dee8e-2bef-41e0-89c6-b55d0929964c'
    $SET_CPMIN = '0cc5b647-c1df-4637-891a-dec35c318583'
    $SET_BOOST = 'be337238-0d82-4146-a960-4f3749d470c7'
    $SUB_SLEEP = '238c9fa8-0aad-41ed-83f4-97be242c8f20'
    $SET_USBSUSP = '48e6b7a6-50f5-4782-a5d4-53bb8f07e226'
    $SUB_PCIE = '501a4d13-42af-4429-9fd1-a8218c268e20'
    $SET_ASPM = 'ee12f906-d277-404b-b6da-e5fa1a576df5'
    $SUB_WIRELESS = '19cbb8fa-5279-450e-9fac-8a3d5fedd0c1'
    $SET_WIFIPWR = '12bbebe6-58d6-4636-95bb-3217ef867c1a'

    Set-PowerValue -Sub $SUB_PROC -Setting $SET_PROCMIN -Ac 100 -Dc $null -Label 'CPU min state = 100% (AC)'
    Set-PowerValue -Sub $SUB_PROC -Setting $SET_CPMIN -Ac 100 -Dc $null -Label 'Core parking = off (AC)'
    Set-PowerValue -Sub $SUB_PROC -Setting $SET_BOOST -Ac 2 -Dc $null -Label 'CPU boost = aggressive (AC)'
    Set-PowerValue -Sub $SUB_SLEEP -Setting $SET_USBSUSP -Ac 0 -Dc $null -Label 'USB selective suspend = off (AC)'
    Set-PowerValue -Sub $SUB_PCIE -Setting $SET_ASPM -Ac 0 -Dc $null -Label 'PCIe ASPM = off (AC)'
    Set-PowerValue -Sub $SUB_WIRELESS -Setting $SET_WIFIPWR -Ac 0 -Dc 0 -Label 'Wi-Fi power saving = max'

    Section (T 'opt.sec.background')
    Set-RegValue -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\DeliveryOptimization\Config' `
        -Name 'DODownloadMode' -Value 0 -Type DWord -Label 'Delivery Optimization P2P = off'

    Section (T 'opt.sec.dns')
    if ($script:DryRun) { Dry 'ipconfig /flushdns' }
    else { ipconfig /flushdns | Out-Null; Ok (T 'opt.dnsFlushed'); $script:Changed++ }

    $backup = Save-Backup 'backup' @{ powerScheme = $prevScheme }

    Section (T 'opt.sec.check')
    if ($wifi) {
        try {
            $link = Get-NetAdapter -Name $wifi.Name
            Info ('Wi-Fi: {0} Mbps, {1}' -f (Get-LinkMbps $link), $link.LinkSpeed)
        } catch {}
    }
    try {
        $gw = Get-Gateway
        if ($gw) { Info ((ping -n 2 $gw | Select-String 'Reply|Ответ|Average|средн|Minimum|мин') -join ' ') }
    } catch {}

    if ($wifi -and -not $script:SkipAdapterRestart -and -not $script:DryRun) {
        Write-Host ''
        $ans = Read-Host (T 'opt.restartAsk')
        if (Test-Yes $ans) {
            Info (T 'opt.restarting')
            try {
                Disable-NetAdapter -Name $wifi.Name -Confirm:$false -ErrorAction Stop
                Start-Sleep -Seconds 3
                Enable-NetAdapter -Name $wifi.Name -Confirm:$false -ErrorAction Stop
                Start-Sleep -Seconds 4
                Ok (T 'opt.restarted')
            } catch { Warn ('{0}: {1}' -f (T 'opt.restartFailed'), $_.Exception.Message) }
        }
    }

    Section (T 'common.done')
    if ($script:DryRun) { Info (T 'common.dryRun') }
    else {
        Write-Host (TF 'common.changes' @($script:Changed)) -ForegroundColor White
        if ($backup) { Info (TF 'common.backup' @((Split-Path $backup -Leaf))) }
        Write-Host (T 'common.restoreHint') -ForegroundColor Gray
        Write-Host (T 'common.rebootHint') -ForegroundColor Green
    }
    if ($Pause) { Wait-Exit }
}

# ======================================================================
#  ACTION: restore
# ======================================================================
function Invoke-Restore {
    $backupDir = Join-Path $script:Root 'backups'
    $files = @()
    if (Test-Path $backupDir) {
        $files = @(Get-ChildItem -Path $backupDir -Filter '*.json' | Sort-Object LastWriteTime -Descending)
    }

    if ($List) {
        Section (T 'restore.listTitle')
        if ($files.Count -eq 0) { Info (T 'restore.none') }
        foreach ($f in $files) { Info ('{0}  {1}' -f $f.Name, $f.LastWriteTime) }
        return
    }
    if ($files.Count -eq 0) { Warn (T 'restore.none'); return }

    if (-not $BackupPath) {
        Section (T 'restore.listTitle')
        for ($i = 0; $i -lt $files.Count; $i++) {
            Write-Host ('  {0}) {1}  {2}' -f ($i + 1), $files[$i].Name, $files[$i].LastWriteTime)
        }
        Write-Host ''
        $pick = Read-Host (TF 'restore.pick' @($files.Count))
        $n = 0
        if (-not [int]::TryParse($pick, [ref]$n) -or $n -lt 1 -or $n -gt $files.Count) { $n = 1 }
        $BackupPath = $files[$n - 1].FullName
    }
    if (-not (Test-Path $BackupPath)) { Fail (TF 'restore.notFound' @($BackupPath)); return }

    if (-not (Test-Admin) -and -not $script:DryRun) { Invoke-Elevated; return }

    $data = $null
    try { $data = Get-Content -Path $BackupPath -Raw -Encoding UTF8 | ConvertFrom-Json }
    catch { Fail (TF 'restore.readFail' @($_.Exception.Message)); return }

    Section (T 'restore.plan')
    Info ('{0}: {1}' -f (T 'restore.backup'), (Split-Path $BackupPath -Leaf))
    Info ('{0}: {1}  {2}: {3}' -f (T 'restore.created'), $data.created, (T 'restore.computer'), $data.computer)
    Info (TF 'restore.counts' @(@($data.registry).Count, @($data.advanced).Count, @($data.power).Count))
    if ($script:DryRun) { Write-Host (T 'common.dryRun') -ForegroundColor Yellow }
    elseif (-not $script:ForceYes) {
        $ans = Read-Host (T 'restore.confirm')
        if (-not (Test-Yes $ans)) { Info (T 'common.cancel'); return }
    }

    if ($data.registry) {
        Section (T 'restore.sec.registry')
        $done = 0; $failed = 0
        foreach ($r in @($data.registry)) {
            if ($null -eq $r -or -not $r.path -or -not $r.name) { continue }
            if ($r.path -like 'HKLM:*' -and -not (Test-Admin) -and -not $script:DryRun) { continue }
            try {
                if ($r.existed) {
                    if ($script:DryRun) { Dry ('{0}\{1} = {2}' -f $r.path, $r.name, $r.value) }
                    else {
                        if (-not (Test-Path $r.path)) { New-Item -Path $r.path -Force | Out-Null }
                        $type = if ($r.type) { [string]$r.type } else { 'String' }
                        $value = $r.value
                        if ($type -eq 'String' -and $null -eq $value) { $value = '' }
                        if ($type -eq 'DWord' -and $null -eq $value) { $value = 0 }
                        New-ItemProperty -Path $r.path -Name $r.name -Value $value -PropertyType $type -Force | Out-Null
                        $done++
                    }
                } else {
                    if ($script:DryRun) { Dry ('remove {0}\{1}' -f $r.path, $r.name) }
                    else { Remove-ItemProperty -Path $r.path -Name $r.name -ErrorAction SilentlyContinue; $done++ }
                }
            } catch { $failed++; Warn ('{0}\{1}: {2}' -f $r.path, $r.name, $_.Exception.Message) }
        }
        if (-not $script:DryRun) { Ok (TF 'restore.regDone' @($done, $failed)) }
    }

    if ($data.advanced) {
        Section (T 'restore.sec.nic')
        foreach ($a in @($data.advanced)) {
            if ($null -eq $a -or -not $a.name) { continue }
            try {
                if ($script:DryRun) { Dry ('{0}: {1} -> {2}' -f $a.name, $a.keyword, $a.displayValue) }
                else {
                    Set-NetAdapterAdvancedProperty -Name $a.name -RegistryKeyword $a.keyword `
                        -RegistryValue $a.registryValue -NoRestart -ErrorAction Stop | Out-Null
                    Ok ('{0}: {1}' -f $a.label, $a.displayValue)
                }
            } catch { Warn ('{0}: {1}' -f $a.label, $_.Exception.Message) }
        }
    }

    if ($data.nicPower -and $data.nicPower.name) {
        Section (T 'restore.sec.nicPower')
        try {
            if ($script:DryRun) { Dry ('{0}: power -> {1}' -f $data.nicPower.name, $data.nicPower.allowComputerToTurnOffDevice) }
            else {
                Set-NetAdapterPowerManagement -Name $data.nicPower.name `
                    -AllowComputerToTurnOffDevice $data.nicPower.allowComputerToTurnOffDevice -ErrorAction Stop
                Ok ('{0}: {1}' -f $data.nicPower.name, (T 'restore.powerRestored'))
            }
        } catch { Warn ('NIC power: {0}' -f $_.Exception.Message) }
    }

    if ($data.rsc) {
        Section (T 'restore.sec.rsc')
        foreach ($r in @($data.rsc)) {
            if (-not $r -or -not $r.name) { continue }
            try {
                if ($script:DryRun) { Dry ('RSC on: {0}' -f $r.name) }
                else { Enable-NetAdapterRsc -Name $r.name -ErrorAction SilentlyContinue; Ok ('RSC on: {0}' -f $r.name) }
            } catch { Warn ('RSC {0}: {1}' -f $r.name, $_.Exception.Message) }
        }
    }

    if ($data.dns) {
        Section (T 'restore.sec.dns')
        foreach ($d in @($data.dns)) {
            if (-not $d -or $null -eq $d.ifIndex) { continue }
            try {
                if ($script:DryRun) { Dry ('DNS {0}: {1}' -f $d.ifIndex, (@($d.servers) -join ', ')) }
                else {
                    if (@($d.servers).Count -gt 0) {
                        Set-DnsClientServerAddress -InterfaceIndex $d.ifIndex -ServerAddresses @($d.servers) -ErrorAction Stop
                    } else {
                        Set-DnsClientServerAddress -InterfaceIndex $d.ifIndex -ResetServerAddresses -ErrorAction Stop
                    }
                    Ok ('DNS {0}: {1}' -f $d.ifIndex, (T 'restore.powerRestored'))
                }
            } catch { Warn ('DNS {0}: {1}' -f $d.ifIndex, $_.Exception.Message) }
        }
    }

    if ($data.mtu) {
        Section (L 'MTU' 'MTU')
        foreach ($m in @($data.mtu)) {
            if (-not $m -or -not $m.name -or $null -eq $m.mtu) { continue }
            try {
                if ($script:DryRun) { Dry ('{0}: MTU -> {1}' -f $m.name, $m.mtu) }
                else {
                    & netsh interface ipv4 set subinterface "$($m.name)" mtu=$($m.mtu) store=persistent | Out-Null
                    Ok ('{0}: MTU {1}' -f $m.name, $m.mtu)
                }
            } catch { Warn ('MTU {0}: {1}' -f $m.name, $_.Exception.Message) }
        }
    }

    if ($data.qos) {
        Section (T 'restore.sec.qos')
        foreach ($q in @($data.qos)) {
            if (-not $q) { continue }
            if ($script:DryRun) { Dry ('remove QoS {0}' -f $q) }
            else {
                try {
                    Get-NetQosPolicy -Name $q -ErrorAction SilentlyContinue |
                        Remove-NetQosPolicy -Confirm:$false -ErrorAction SilentlyContinue
                    Ok ('{0} {1}' -f (T 'restore.qosRemoved'), $q)
                } catch { Warn ('QoS {0}: {1}' -f $q, $_.Exception.Message) }
            }
        }
    }

    if ($data.power) {
        Section (T 'restore.sec.power')
        foreach ($p in @($data.power)) {
            if ($null -eq $p -or -not $p.scheme) { continue }
            try {
                if ($null -ne $p.ac) {
                    if ($script:DryRun) { Dry ('AC {0} = {1}' -f $p.label, $p.ac) }
                    else { & powercfg /setacvalueindex $p.scheme $p.sub $p.setting $p.ac | Out-Null }
                }
                if ($null -ne $p.dc) {
                    if ($script:DryRun) { Dry ('DC {0} = {1}' -f $p.label, $p.dc) }
                    else { & powercfg /setdcvalueindex $p.scheme $p.sub $p.setting $p.dc | Out-Null }
                }
            } catch { Warn ('{0}: {1}' -f $p.label, $_.Exception.Message) }
        }
        if ($data.powerScheme) {
            if (-not $script:DryRun) { & powercfg /setactive $data.powerScheme 2>$null | Out-Null; Ok (TF 'restore.powerScheme' @($data.powerScheme)) }
        }
    }

    if (-not $script:DryRun) {
        Section (T 'restore.sec.cleanup')
        ipconfig /flushdns | Out-Null
        Ok (T 'opt.dnsFlushed')
        Section (T 'common.done')
        Write-Host (T 'restore.done') -ForegroundColor Green
    } else {
        Section (T 'common.done')
        Info (T 'common.dryRun')
    }
    if ($Pause) { Wait-Exit }
}

# ======================================================================
#  ACTION: finetune (step 2 - after reboot)
# ======================================================================
function Invoke-DnsProbe {
    param([string]$Server, [string]$Name, [int]$Timeout = 800)
    $udp = $null
    try {
        $id = Get-Random -Minimum 1 -Maximum 65535
        $q = New-Object System.Collections.Generic.List[byte]
        $q.Add([byte](($id -shr 8) -band 0xFF)); $q.Add([byte]($id -band 0xFF))
        foreach ($b in @(1, 0, 0, 1, 0, 0, 0, 0, 0, 0)) { $q.Add([byte]$b) }
        foreach ($label in $Name.Split('.')) {
            $bytes = [System.Text.Encoding]::ASCII.GetBytes($label)
            $q.Add([byte]$bytes.Length)
            foreach ($b in $bytes) { $q.Add($b) }
        }
        $q.Add(0)
        foreach ($b in @(0, 1, 0, 1)) { $q.Add([byte]$b) }
        $arr = $q.ToArray()
        $udp = New-Object System.Net.Sockets.UdpClient
        $udp.Client.ReceiveTimeout = $Timeout
        $ep = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Parse($Server), 53)
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $udp.Send($arr, $arr.Length, $ep) | Out-Null
        $remote = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Any, 0)
        $resp = $udp.Receive([ref]$remote)
        $sw.Stop()
        if ($resp -and $resp.Length -ge 12) { return [math]::Round($sw.Elapsed.TotalMilliseconds, 1) }
        return $null
    } catch { return $null }
    finally { if ($udp) { try { $udp.Close() } catch {} } }
}

function Find-Mtu([string]$Target) {
    $ping = New-Object System.Net.NetworkInformation.Ping
    $opts = New-Object System.Net.NetworkInformation.PingOptions
    $opts.DontFragment = $true
    $low = 1200; $high = 1472; $best = $null
    while ($low -le $high) {
        $mid = [int](($low + $high) / 2)
        $ok = $false
        try {
            $r = $ping.Send($Target, 900, [byte[]]::new($mid), $opts)
            if ($r.Status -eq 'Success') { $ok = $true }
        } catch {}
        if ($ok) { $best = $mid; $low = $mid + 1 } else { $high = $mid - 1 }
    }
    $ping.Dispose()
    if ($null -ne $best) { return ($best + 28) }
    return $null
}

function Get-ActiveIfIndexes {
    $r = New-Object System.Collections.Generic.List[int]
    try {
        foreach ($c in @(Get-NetIPConfiguration -ErrorAction SilentlyContinue)) {
            if ($c.IPv4DefaultGateway -ne $null -and $null -ne $c.InterfaceIndex) {
                if (-not $r.Contains([int]$c.InterfaceIndex)) { $r.Add([int]$c.InterfaceIndex) }
            }
        }
    } catch {}
    if ($r.Count -eq 0) {
        try {
            foreach ($a in @(Get-NetAdapter | Where-Object { $_.Status -eq 'Up' })) {
                if ($null -ne $a.ifIndex -and -not $r.Contains([int]$a.ifIndex)) { $r.Add([int]$a.ifIndex) }
            }
        } catch {}
    }
    return $r
}

function Invoke-FineTune {
    if (-not (Test-Admin) -and -not $script:DryRun) { Invoke-Elevated 'finetune'; return }
    Write-Host ('NetOptimize {0}' -f $script:Version) -ForegroundColor DarkGray
    Write-Host (L 'Шаг 2: тонкая настройка после перезагрузки' 'Step 2: fine-tune after reboot') -ForegroundColor Cyan
    if ($script:DryRun) { Write-Host (T 'common.dryRun') -ForegroundColor Yellow }

    Section (L 'Шумовые протоколы' 'Noisy protocols')
    Set-RegValue -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\DNSClient' `
        -Name 'EnableMulticast' -Value 0 -Type DWord -Label 'LLMNR off'
    Set-RegValue -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\DNSClient' `
        -Name 'DisableSmartNameResolution' -Value 1 -Type DWord -Label 'Smart multi-homed DNS off'
    $netbt = 'HKLM:\SYSTEM\CurrentControlSet\Services\NetBT\Parameters\Interfaces'
    if (Test-Path $netbt) {
        foreach ($k in @(Get-ChildItem -Path $netbt -ErrorAction SilentlyContinue)) {
            if ($k.PSChildName -like 'Tcpip_*') {
                Set-RegValue -Path (Join-Path $netbt $k.PSChildName) -Name 'NetbiosOptions' `
                    -Value 2 -Type DWord -Label ('NetBIOS off: {0}' -f $k.PSChildName)
            }
        }
    } else {
        Hint (L 'Ветка NetBT не найдена.' 'NetBT key not found.')
    }
    if ($script:DryRun) {
        Dry 'netsh int teredo/isatap/6to4 set state disabled'
    } else {
        foreach ($cmd in @(@('int', 'teredo', 'set', 'state', 'disabled'),
                           @('int', 'isatap', 'set', 'state', 'disabled'),
                           @('int', '6to4', 'set', 'state', 'disabled'))) {
            try {
                & netsh @cmd 2>&1 | Out-Null
                if ($LASTEXITCODE -eq 0) { Ok ('netsh ' + ($cmd -join ' ')) }
            } catch {}
        }
        $script:Changed++
    }

    Section (L 'DNS: замер и выбор быстрейшего' 'DNS: benchmark and pick the fastest')
    $dnsServers = New-Object System.Collections.Generic.List[string]
    try {
        foreach ($s in @(Get-DnsClientServerAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue)) {
            foreach ($ip in @($s.ServerAddresses)) {
                if ($ip -and $ip -ne '127.0.0.1' -and -not $dnsServers.Contains($ip)) { $dnsServers.Add($ip) }
            }
        }
    } catch {}
    foreach ($ip in @('1.1.1.1', '1.0.0.1', '8.8.8.8', '8.8.4.4', '77.88.8.8', '9.9.9.9')) {
        if (-not $dnsServers.Contains($ip)) { $dnsServers.Add($ip) }
    }
    $probeNames = @('ya.ru', 'google.com', 'cloudflare.com')
    $dnsResults = New-Object System.Collections.ArrayList
    foreach ($srv in $dnsServers) {
        Write-Host ('  {0} ...' -f $srv) -ForegroundColor DarkGray -NoNewline
        $vals = @()
        foreach ($n in $probeNames) {
            $ms = Invoke-DnsProbe -Server $srv -Name $n -Timeout 900
            if ($null -ne $ms) { $vals += $ms }
        }
        if ($vals.Count -gt 0) {
            $avg = ($vals | Measure-Object -Average).Average
            Write-Host ('  {0} ms' -f (Val $avg)) -ForegroundColor Green
            $null = $dnsResults.Add([pscustomobject]@{ server = $srv; avg = [math]::Round($avg, 1); ok = $true })
        } else {
            Write-Host (L '  нет ответа' '  no answer') -ForegroundColor DarkYellow
            $null = $dnsResults.Add([pscustomobject]@{ server = $srv; avg = $null; ok = $false })
        }
    }
    $bestDns = $dnsResults | Where-Object { $_.ok } | Sort-Object avg | Select-Object -First 1
    if ($bestDns) {
        Ok ((L 'Быстрейший DNS: {0} ({1} ms)' 'Fastest DNS: {0} ({1} ms)') -f $bestDns.server, (Val $bestDns.avg))
        $applyDns = $false
        if (-not $NoDnsChange) {
            if ($script:ForceYes -or $script:DryRun) { $applyDns = $true }
            else {
                $msg = (L 'Применить {0} на всех активных интерфейсах? [Y/n]' 'Apply {0} to all active interfaces? [Y/n]') -f $bestDns.server
                $ans = Read-Host $msg
                if ([string]::IsNullOrWhiteSpace($ans) -or (Test-Yes $ans)) { $applyDns = $true }
            }
        }
        if ($applyDns) {
            foreach ($i in (Get-ActiveIfIndexes)) {
                $old = @()
                try {
                    $curDns = Get-DnsClientServerAddress -InterfaceIndex $i -AddressFamily IPv4 -ErrorAction SilentlyContinue
                    if ($curDns) { $old = @($curDns.ServerAddresses) }
                } catch {}
                $null = $script:DnsBackup.Add([ordered]@{ ifIndex = $i; servers = $old })
                if ($script:DryRun) { Dry ('DNS {0} -> {1}' -f $i, $bestDns.server) }
                else {
                    try {
                        Set-DnsClientServerAddress -InterfaceIndex $i -ServerAddresses $bestDns.server -ErrorAction Stop
                        Ok ('DNS {0} -> {1}' -f $i, $bestDns.server)
                        $script:Changed++
                    } catch { Warn ('DNS {0}: {1}' -f $i, $_.Exception.Message) }
                }
            }
        }
    } else {
        Warn (L 'Не удалось замерить DNS.' 'Could not benchmark DNS.')
    }

    Section (L 'MTU' 'MTU')
    $mtuTargets = @(Get-ActiveIfIndexes)
    $optMtu = Find-Mtu '1.1.1.1'
    if ($optMtu -and $mtuTargets.Count -gt 0) {
        Info ((L 'Оптимальный MTU до 1.1.1.1: {0}' 'Optimal MTU to 1.1.1.1: {0}') -f $optMtu)
        foreach ($i in $mtuTargets) {
            try {
                $ipif = Get-NetIPInterface -InterfaceIndex $i -AddressFamily IPv4 -ErrorAction Stop | Select-Object -First 1
                if (-not $ipif) { continue }
                $curMtu = [int]$ipif.NlMtu
                if ($curMtu -eq $optMtu) { Ok ('MTU {0} = {1}' -f $ipif.InterfaceAlias, $curMtu); continue }
                $null = $script:MtuBackup.Add([ordered]@{ ifIndex = $i; name = [string]$ipif.InterfaceAlias; mtu = $curMtu })
                if ($script:DryRun) { Dry ('MTU {0}: {1} -> {2}' -f $ipif.InterfaceAlias, $curMtu, $optMtu) }
                else {
                    & netsh interface ipv4 set subinterface "$($ipif.InterfaceAlias)" mtu=$optMtu store=persistent | Out-Null
                    Ok ('MTU {0}: {1} -> {2}' -f $ipif.InterfaceAlias, $curMtu, $optMtu)
                    $script:Changed++
                }
            } catch { Warn ('MTU {0}: {1}' -f $i, $_.Exception.Message) }
        }
    } else {
        Hint (L 'MTU не определён (ICMP может быть заблокирован).' 'MTU not determined (ICMP may be blocked).')
    }

    $backup = Save-Backup 'finetune' $null

    Section (T 'common.done')
    if (-not $script:DryRun) {
        Write-Host (TF 'common.changes' @($script:Changed)) -ForegroundColor White
        if ($backup) { Info (TF 'common.backup' @((Split-Path $backup -Leaf))) }
        try { Clear-DnsClientCache -ErrorAction SilentlyContinue } catch {}
        Ok (T 'opt.dnsFlushed')
        Write-Host (L 'Запустите 3-Game-Mode.bat перед игрой.' 'Run 3-Game-Mode.bat before playing.') -ForegroundColor Green
    } else {
        Info (T 'common.dryRun')
    }
    if ($Pause) { Wait-Exit }
}

# ======================================================================
#  ACTION: game (step 3 - per-session boost)
# ======================================================================
function Invoke-GameMode {
    $procs = @($Process)
    if ($procs.Count -eq 0) { $procs = @($GameProcesses) }
    if ($procs.Count -eq 0 -and [Environment]::UserInteractive) {
        $ans = Read-Host (L 'Процессы игры через запятую (Enter = только таймер)' 'Game processes, comma separated (Enter = timer only)')
        if ($ans) { $procs = @($ans -split '[,;\s]+' | Where-Object { $_ }) }
    }

    Section (L 'Игровой режим' 'Game Mode')
    $before = (Get-TimerInfo).currentMs
    Info ((L 'Таймер до: {0} ms' 'Timer before: {0} ms') -f (Val $before 3))

    $winmm = $false
    $ntset = $false
    $original = @{}
    try {
        try { [NetOptTimer]::timeBeginPeriod(1) | Out-Null; $winmm = $true } catch {}
        try {
            [uint32]$cur = 0
            if ([NetOptTimer]::NtSetTimerResolution(5000, $true, [ref]$cur) -eq 0) { $ntset = $true }
        } catch {}
        if (-not $NoDnsChange) { Clear-DnsClientCache -ErrorAction SilentlyContinue }
        $after = (Get-TimerInfo).currentMs
        Ok ((L 'Таймер сейчас: {0} ms' 'Timer now: {0} ms') -f (Val $after 3))
        if ($null -ne $after -and $after -gt 1.1) {
            Warn (L 'Система ограничила таймер; всё равно ниже стандартных 15.6 ms.' 'The system clamped the timer; still below the default 15.6 ms.')
        }
    } catch { Warn $_.Exception.Message }

    function Update-GamePriority {
        if ($procs.Count -eq 0) { return }
        foreach ($name in $procs) {
            $clean = ($name -replace '\.exe$', '')
            foreach ($p in @(Get-Process -Name $clean -ErrorAction SilentlyContinue)) {
                if ($original.ContainsKey($p.Id)) { continue }
                try {
                    $original[$p.Id] = $p.PriorityClass
                    $p.PriorityClass = $Priority
                    Ok ('{0} (PID {1}) -> {2}' -f $p.ProcessName, $p.Id, $Priority)
                } catch { Warn ('{0}: {1}' -f $clean, $_.Exception.Message) }
            }
        }
    }

    Update-GamePriority
    if ($procs.Count -gt 0) { Info ((L 'Слежу за: {0}' 'Watching: {0}') -f (($procs | ForEach-Object { $_ -replace '\.exe$', '' }) -join ', ')) }
    else { Info (L 'Процессы не заданы — работает только буст таймера.' 'No processes given - only the timer boost is active.') }
    Info (L 'Ctrl+C — остановить и всё вернуть.' 'Ctrl+C to stop and restore.')

    $start = Get-Date
    $lastPrint = Get-Date
    try {
        while ($true) {
            Start-Sleep -Milliseconds 500
            Update-GamePriority
            $elapsed = (Get-Date) - $start
            if ($Seconds -gt 0 -and $elapsed.TotalSeconds -ge $Seconds) { break }
            if (((Get-Date) - $lastPrint).TotalSeconds -ge 15) {
                Write-Host ('  [{0:hh\:mm\:ss}] timer={1} ms, procs={2}' -f $elapsed, (Val (Get-TimerInfo).currentMs 3), $original.Count) -ForegroundColor DarkGray
                $lastPrint = Get-Date
            }
        }
    } finally {
        foreach ($id in @($original.Keys)) {
            try {
                $p = Get-Process -Id $id -ErrorAction SilentlyContinue
                if ($p) { $p.PriorityClass = $original[$id] }
            } catch {}
        }
        if ($winmm) { try { [NetOptTimer]::timeEndPeriod(1) | Out-Null } catch {} }
        if ($ntset) { try { [uint32]$cur = 0; [NetOptTimer]::NtSetTimerResolution(0, $false, [ref]$cur) | Out-Null } catch {} }
        Section (L 'Восстановлено' 'Restored')
        Ok ((L 'Таймер: {0} ms' 'Timer: {0} ms') -f (Val (Get-TimerInfo).currentMs 3))
        Ok (L 'Приоритеты процессов возвращены.' 'Process priorities restored.')
    }
}

# ======================================================================
#  ACTION: ping (test 1 - multi-server ping)
# ======================================================================
function Get-ServerList {
    $p = Join-Path $script:Root 'servers.json'
    $arr = @()
    if (Test-Path $p) {
        try {
            $j = Get-Content $p -Raw -Encoding UTF8 | ConvertFrom-Json
            $arr = @($j.servers)
        } catch {}
    }
    return @($arr | Where-Object { $_ })
}

function Save-ServerList([string[]]$list) {
    $p = Join-Path $script:Root 'servers.json'
    @{ servers = @($list) } | ConvertTo-Json -Depth 3 | Set-Content -Path $p -Encoding UTF8
}

function Invoke-PingTest {
    $custom = @(Get-ServerList)
    foreach ($s in @($AddServer)) { if ($s -and ($custom -notcontains $s)) { $custom += $s } }
    if ($RemoveServer) { $custom = @($custom | Where-Object { $_ -ne $RemoveServer }) }
    if ($AddServer.Count -gt 0 -or $RemoveServer) { Save-ServerList $custom }

    $n = if ($Count -gt 0) { $Count } else { 20 }
    while ($true) {
        $list = New-Object System.Collections.Generic.List[string]
        if ($Targets -and $Targets.Count -gt 0) {
            foreach ($t in $Targets) { if (-not $list.Contains($t)) { $list.Add($t) } }
        } else {
            $gw = Get-Gateway
            if ($gw) { $list.Add($gw) }
            foreach ($t in @('1.1.1.1', '8.8.8.8', 'ya.ru', 'google.com')) { if (-not $list.Contains($t)) { $list.Add($t) } }
            foreach ($t in $custom) { if (-not $list.Contains($t)) { $list.Add($t) } }
        }

        Section (L 'Тест пинга' 'Ping test')
        Info ((L 'Цели: {0}' 'Targets: {0}') -f ($list -join ', '))
        Info ((L 'Пакетов на цель: {0}' 'Packets per target: {0}') -f $n)

        $results = New-Object System.Collections.ArrayList
        foreach ($t in $list) {
            $addr = Resolve-Target $t
            Write-Host ('  {0} ...' -f $t) -ForegroundColor DarkGray -NoNewline
            $s = Test-PingStats -Target $addr -N $n -Timeout 1000 -Interval 50
            $s | Add-Member -NotePropertyName name -NotePropertyValue $t
            $null = $results.Add($s)
            Write-Host (' avg={0}  jitter={1}  loss={2}%' -f (Val $s.avg), (Val $s.jitter), $s.lossPct) -ForegroundColor Green
        }

        $ordered = @($results | Sort-Object @{ Expression = { if ($null -eq $_.avg) { [double]::MaxValue } else { [double]$_.avg } } })
        Write-Host ''
        Write-Host ('{0,-4} {1,-16} {2,7} {3,7} {4,7} {5,7} {6,7} {7,7}' -f '#', (L 'сервер' 'server'), 'min', 'avg', 'max', 'jit', 'p95', 'loss%') -ForegroundColor Cyan
        $rank = 0
        foreach ($r in $ordered) {
            $rank++
            $line = '{0,-4} {1,-16} {2,7} {3,7} {4,7} {5,7} {6,7} {7,7}' -f $rank, $r.name, (Val $r.min), (Val $r.avg), (Val $r.max), (Val $r.jitter), (Val $r.p95), $r.lossPct
            if ($rank -eq 1) { Write-Host $line -ForegroundColor Green } else { Write-Host $line }
        }
        $best = $ordered | Where-Object { $null -ne $_.avg } | Select-Object -First 1
        if ($best) {
            Write-Host ''
            Ok ((L 'Быстрейший: {0} — {1} ms' 'Fastest: {0} - {1} ms') -f $best.name, (Val $best.avg))
        }
        Write-Host (L '0 ms физически невозможен; близкий сервер = меньше пинга.' '0 ms is physically impossible; a nearby server = lower ping.') -ForegroundColor DarkGray

        try {
            $dir = Get-ReportsDir
            $csv = Join-Path $dir ('ping-{0}.csv' -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
            ($ordered | Select-Object name, min, avg, max, jitter, p95, lossPct, sent) |
                Export-Csv -Path $csv -NoTypeInformation -Encoding UTF8
            Info ((L 'Отчёт: {0}' 'Report: {0}') -f (Split-Path $csv -Leaf))
        } catch {}

        if (-not [Environment]::UserInteractive) { return }
        Write-Host ''
        Write-Host (L '  Enter — ещё раз, a — добавить сервер, r — удалить, 0 — выход' '  Enter - again, a - add server, r - remove, 0 - exit') -ForegroundColor Gray
        $c = Read-Host (L 'Выбор' 'Choice')
        if ($c -eq '0') { break }
        if ($c -match '^a') {
            $new = Read-Host (L 'Адрес или имя (можно через запятую)' 'Address or host (comma separated)')
            foreach ($x in @($new -split '[,;\s]+')) {
                if ($x -and ($custom -notcontains $x)) { $custom += $x }
            }
            Save-ServerList $custom
        } elseif ($c -match '^r') {
            if ($custom.Count -eq 0) { Info (L 'Пользовательских серверов нет.' 'No custom servers.') }
            else {
                Info ((L 'Свои: {0}' 'Custom: {0}') -f ($custom -join ', '))
                $del = Read-Host (L 'Что удалить' 'Remove which')
                if ($del) { $custom = @($custom | Where-Object { $_ -ne $del }); Save-ServerList $custom }
            }
        }
    }
    if ($Pause) { Wait-Exit }
}

# ======================================================================
#  ACTION: rate (test 2 - network rating)
# ======================================================================
function Get-SystemSnapshot {
    $o = [ordered]@{
        adapter = $null; linkMbps = $null; wifi = $null
        nagleOff = $null; tcpAck = $null; intMod = $null; rss = $null
        powerScheme = $null; autotuning = $null; win32Priority = $null
        gameMode = $null; gameDvr = $null; hags = $null; mouseSpeed = $null
    }
    $a = Get-ActiveWifi
    if (-not $a) {
        try { $a = Get-NetAdapter | Where-Object { $_.Status -eq 'Up' } | Select-Object -First 1 } catch {}
    }
    if ($a) {
        $o.adapter = $a.InterfaceDescription
        $o.linkMbps = Get-LinkMbps $a
        if ($a.InterfaceGuid) {
            try {
                $ipk = "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\$($a.InterfaceGuid)"
                $p = Get-ItemProperty -Path $ipk -ErrorAction Stop
                $o.tcpAck = $p.TcpAckFrequency
                if ($null -ne $p.TcpAckFrequency -and $null -ne $p.TCPNoDelay) {
                    $o.nagleOff = ($p.TcpAckFrequency -eq 1 -and $p.TCPNoDelay -eq 1)
                } else { $o.nagleOff = $false }
            } catch {}
        }
        foreach ($kw in @('*InterruptModeration', 'InterruptModeration')) {
            try {
                $p = Get-NetAdapterAdvancedProperty -Name $a.Name -RegistryKeyword $kw -ErrorAction Stop | Select-Object -First 1
                if ($p) { $o.intMod = [string]$p.DisplayValue; break }
            } catch {}
        }
        try {
            $p = Get-NetAdapterAdvancedProperty -Name $a.Name -RegistryKeyword '*RSS' -ErrorAction Stop | Select-Object -First 1
            if ($p) { $o.rss = [string]$p.DisplayValue }
        } catch {}
        if ($a.InterfaceDescription -match 'Wi-Fi|Wireless|WLAN|802\.11|FastConnect') {
            try {
                $w = (& netsh wlan show interfaces) -join "`n"
                $parts = @()
                foreach ($k in @('SSID', 'Signal|Сигнал', 'Channel|Канал', 'Radio type|Тип радио', 'Receive rate|Скорость приема')) {
                    $l = ($w -split "`n" | Where-Object { $_ -match "^\s*($k)" } | Select-Object -First 1)
                    if ($l) { $parts += $l.Trim() }
                }
                if ($parts.Count -gt 0) { $o.wifi = $parts -join ' | ' }
            } catch {}
        }
    }
    try {
        $line = (& powercfg /getactivescheme) -join ' '
        $m = [regex]::Match($line, '([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})\s*\(([^)]+)\)')
        if ($m.Success) { $o.powerScheme = $m.Groups[2].Value.Trim() }
    } catch {}
    try { $o.autotuning = [string](Get-NetTCPSetting -SettingName Internet -ErrorAction Stop).AutoTuningLevelLocal } catch {}
    try { $o.win32Priority = (Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\PriorityControl' -ErrorAction Stop).Win32PrioritySeparation } catch {}
    try { $o.gameMode = (Get-ItemProperty -Path 'HKCU:\Software\Microsoft\GameBar' -Name 'AutoGameModeEnabled' -ErrorAction Stop).AutoGameModeEnabled } catch {}
    try { $o.gameDvr = (Get-ItemProperty -Path 'HKCU:\System\GameConfigStore' -Name 'GameDVR_Enabled' -ErrorAction Stop).GameDVR_Enabled } catch {}
    try { $o.hags = (Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers' -Name 'HwSchMode' -ErrorAction Stop).HwSchMode } catch {}
    try { $o.mouseSpeed = (Get-ItemProperty -Path 'HKCU:\Control Panel\Mouse' -Name 'MouseSpeed' -ErrorAction Stop).MouseSpeed } catch {}
    return $o
}

function Invoke-Rate {
    $n = if ($Count -gt 0) { $Count } else { 30 }
    $gw = Get-Gateway
    $tlist = @()
    if ($Targets -and $Targets.Count -gt 0) { $tlist = @($Targets) }
    else {
        if ($gw) { $tlist += $gw }
        $tlist += @('1.1.1.1', '8.8.8.8', 'ya.ru')
    }
    $tlist = @($tlist | Select-Object -Unique)

    $timer = Get-TimerInfo
    try {
        $inst = Get-CimInstance Win32_PerfFormattedData_PerfOS_Processor -ErrorAction Stop |
                Where-Object { $_.Name -eq '_Total' } | Select-Object -First 1
        $dpc = if ($inst) { [double]$inst.PercentDPCTime } else { $null }
        $isr = if ($inst) { [double]$inst.PercentInterruptTime } else { $null }
    } catch { $dpc = $null; $isr = $null }
    $snap = Get-SystemSnapshot

    Section (L 'Оценка сети' 'Network rating')
    Info ((L 'Цели: {0}' 'Targets: {0}') -f ($tlist -join ', '))
    Info ((L 'Пакетов на цель: {0}' 'Packets per target: {0}') -f $n)

    $results = New-Object System.Collections.ArrayList
    foreach ($t in $tlist) {
        $addr = Resolve-Target $t
        Write-Host ('  {0} ...' -f $t) -ForegroundColor DarkGray -NoNewline
        $s = Test-PingStats -Target $addr -N $n -Timeout 1000 -Interval 40
        $s | Add-Member -NotePropertyName name -NotePropertyValue $t
        $null = $results.Add($s)
        Write-Host (' avg={0}  jitter={1}  loss={2}%' -f (Val $s.avg), (Val $s.jitter), $s.lossPct) -ForegroundColor Green
    }

    $bb = $null
    if ($Bufferbloat) {
        Section (L 'Bufferbloat (пинг под нагрузкой)' 'Bufferbloat (latency under load)')
        $curl = Get-Command curl.exe -ErrorAction SilentlyContinue
        if (-not $curl) { Warn 'curl.exe not found - skipped' }
        else {
            $idle = Test-PingStats -Target '1.1.1.1' -N 10 -Timeout 1000 -Interval 60
            $proc = $null
            try {
                $proc = Start-Process -FilePath $curl.Source `
                    -ArgumentList @('-s', '--limit-rate', '50m', '-o', 'NUL', 'https://speed.cloudflare.com/__down?bytes=200000000') `
                    -PassThru -WindowStyle Hidden
                Start-Sleep -Milliseconds 1200
                $loaded = Test-PingStats -Target '1.1.1.1' -N 12 -Timeout 1000 -Interval 60
            } catch { $loaded = $null }
            finally { if ($proc) { try { Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue } catch {} } }
            if ($loaded -and $null -ne $idle.avg -and $null -ne $loaded.avg) {
                $bb = [ordered]@{
                    idle = [math]::Round($idle.avg, 1)
                    loaded = [math]::Round($loaded.avg, 1)
                    increase = [math]::Round($loaded.avg - $idle.avg, 1)
                }
                Ok ((L 'простой {0} ms, нагрузка {1} ms, рост {2} ms' 'idle {0} ms, loaded {1} ms, increase {2} ms') -f $bb.idle, $bb.loaded, $bb.increase)
            } else { Warn (L 'Не удалось замерить под нагрузкой.' 'Could not measure under load.') }
        }
    }

    $primary = $results | Where-Object { $_.name -eq '1.1.1.1' } | Select-Object -First 1
    if (-not $primary) { $primary = $results | Where-Object { $_.name -ne $gw } | Select-Object -First 1 }
    $gwStats = $results | Where-Object { $_.name -eq $gw } | Select-Object -First 1
    $notes = New-Object System.Collections.Generic.List[string]

    $score = 100.0
    if ($primary) {
        if ($null -ne $primary.jitter -and $primary.jitter -gt 2) {
            $score -= [math]::Min(20.0, ($primary.jitter - 2) * 3.0)
            $notes.Add((L 'Высокий джиттер до {0}.' 'High jitter to {0}.') -f $primary.name)
        }
        if ($primary.lossPct -gt 0) {
            $score -= [math]::Min(30.0, $primary.lossPct * 10.0)
            $notes.Add((L 'Потери до {0}: {1}%.' 'Packet loss to {0}: {1}%.') -f $primary.name, $primary.lossPct)
        }
    }
    if ($gwStats -and $null -ne $gwStats.avg -and $gwStats.avg -gt 4) {
        $score -= [math]::Min(15.0, ($gwStats.avg - 4) * 3.0)
        $notes.Add((L 'RTT до роутера {0} ms — узкое место Wi-Fi/локальная сеть.' 'Router RTT is {0} ms - Wi-Fi or the local network is the bottleneck.') -f $gwStats.avg)
    }
    if ($gwStats -and $null -ne $gwStats.jitter -and $gwStats.jitter -gt 2) {
        $score -= [math]::Min(8.0, ($gwStats.jitter - 2) * 3.0)
    }
    if ($null -ne $dpc -and $dpc -gt 2) {
        $score -= [math]::Min(10.0, ($dpc - 2) * 4.0)
        $notes.Add((L 'DPC {0}% — драйвер грузит CPU.' 'DPC time {0}% - a driver is loading the CPU.') -f (Val $dpc 2))
    }
    if ($null -ne $isr -and $isr -gt 2) { $score -= [math]::Min(6.0, ($isr - 2) * 3.0) }
    if ($null -ne $timer.currentMs) {
        if ($timer.currentMs -gt 1.5) { $score -= 8; $notes.Add((L 'Таймер {0} ms — запустите 3-Game-Mode.bat.' 'Windows timer is {0} ms - run 3-Game-Mode.bat.') -f $timer.currentMs) }
        elseif ($timer.currentMs -gt 1.0) { $score -= 4 }
    }
    if ($bb -and $bb.increase -gt 10) { $score -= 10; $notes.Add((L 'Bufferbloat +{0} ms — включите SQM на роутере.' 'Bufferbloat +{0} ms - enable SQM on the router.') -f $bb.increase) }
    elseif ($bb -and $bb.increase -gt 5) { $score -= 5 }
    if ($snap.nagleOff -eq $false) { $score -= 4; $notes.Add((L 'Nagle включён — запустите 1-Optimize.bat.' 'Nagle is not disabled - run 1-Optimize.bat.')) }
    if ($snap.intMod -and $snap.intMod -match '^(Enable|Enabled|Включ)') { $score -= 4; $notes.Add((L 'Interrupt moderation включён — запустите 1-Optimize.bat.' 'Interrupt moderation is on - run 1-Optimize.bat.')) }
    if ($null -ne $snap.win32Priority -and $snap.win32Priority -ne 38) { $score -= 5; $notes.Add((L 'Win32PrioritySeparation = {0} — запустите 1-Optimize.bat.' 'Win32PrioritySeparation is {0} - run 1-Optimize.bat.') -f $snap.win32Priority) }
    if ($null -ne $snap.gameDvr -and $snap.gameDvr -eq 1) { $score -= 3; $notes.Add((L 'Game DVR включён.' 'Game DVR / background recording is on.')) }
    if ($null -ne $snap.mouseSpeed -and [string]$snap.mouseSpeed -ne '0') { $score -= 3; $notes.Add((L 'Ускорение мыши включено.' 'Mouse acceleration is on.')) }
    if ($score -lt 0) { $score = 0 }
    $score = [int][math]::Round($score, 0)
    if ($score -ge 90) { $grade = 'A' }
    elseif ($score -ge 75) { $grade = 'B' }
    elseif ($score -ge 60) { $grade = 'C' }
    elseif ($score -ge 40) { $grade = 'D' }
    else { $grade = 'F' }

    $report = [ordered]@{
        created = (Get-Date).ToString('s')
        computer = $env:COMPUTERNAME
        scriptVersion = $script:Version
        targets = @($tlist)
        score = $score
        grade = $grade
        timer = [ordered]@{ currentMs = $timer.currentMs; maxMs = $timer.maxMs }
        dpcPct = $dpc
        isrPct = $isr
        config = $snap
        bufferbloat = $bb
        results = @($results)
        notes = @($notes)
    }

    Section (L 'Результат' 'Result')
    Write-Host ('{0,-12} {1,7} {2,7} {3,7} {4,7} {5,7} {6,7} {7,7}' -f (L 'цель' 'target'), 'min', 'avg', 'max', 'jit', 'p95', 'loss%', 'sent') -ForegroundColor Cyan
    foreach ($r in $results) {
        Write-Host ('{0,-12} {1,7} {2,7} {3,7} {4,7} {5,7} {6,7} {7,7}' -f `
            $r.name, (Val $r.min), (Val $r.avg), (Val $r.max), (Val $r.jitter), (Val $r.p95), $r.lossPct, $r.sent)
    }

    Section (L 'Состояние системы' 'System state')
    $lines = @(
        @((L 'Таймер' 'Timer'), $(if ($null -ne $timer.currentMs) { "$($timer.currentMs) ms" } else { 'n/a' })),
        @('DPC / ISR', ('{0}% / {1}%' -f (Val $dpc 2), (Val $isr 2))),
        @((L 'Питание' 'Power plan'), $(if ($snap.powerScheme) { $snap.powerScheme } else { 'n/a' })),
        @('Nagle', $(if ($null -eq $snap.nagleOff) { 'n/a' } elseif ($snap.nagleOff) { 'off' } else { 'ON' })),
        @((L 'Прерывания' 'Interrupt mod.'), $(if ($snap.intMod) { $snap.intMod } else { 'n/a' })),
        @('RSS', $(if ($snap.rss) { $snap.rss } else { 'n/a' })),
        @('Win32PrioritySep', $(if ($null -ne $snap.win32Priority) { $snap.win32Priority } else { 'n/a' })),
        @('Game Mode / DVR', ('{0} / {1}' -f $(if ($null -ne $snap.gameMode) { $snap.gameMode } else { '?' }), $(if ($null -ne $snap.gameDvr) { $snap.gameDvr } else { '?' }))),
        @((L 'Мышь' 'Mouse accel'), $(if ($null -eq $snap.mouseSpeed) { 'n/a' } elseif ([string]$snap.mouseSpeed -eq '0') { 'off' } else { 'on' }))
    )
    if ($snap.wifi) { $lines += , @('Wi-Fi', $snap.wifi) }
    foreach ($ln in $lines) { Write-Host ('{0,-18}: {1}' -f $ln[0], $ln[1]) -ForegroundColor Gray }

    if ($notes.Count -gt 0) {
        Write-Host ''
        Write-Host (L 'Что исправить:' 'What to fix:') -ForegroundColor Yellow
        foreach ($x in $notes) { Write-Host ('  - {0}' -f $x) -ForegroundColor Yellow }
    }
    Write-Host ''
    $color = if ($score -ge 75) { 'Green' } elseif ($score -ge 50) { 'Yellow' } else { 'Red' }
    Write-Host ((L 'Оценка: {0}/100  (класс {1})' 'Score: {0}/100  (grade {1})') -f $score, $grade) -ForegroundColor $color
    Write-Host (L '0 ms невозможно; ~2 ms до роутера и ~40 ms по стране — это физический предел.' '0 ms is impossible; ~2 ms to the router and ~40 ms cross-country is the floor.') -ForegroundColor DarkGray

    $outDir = Get-ReportsDir
    $savedPath = $null
    if (-not $NoSave) {
        try {
            $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
            $savedPath = Join-Path $outDir ('latency-{0}.json' -f $stamp)
            ($report | ConvertTo-Json -Depth 8) | Set-Content -Path $savedPath -Encoding UTF8
            if ($Baseline) {
                $bp = Join-Path $outDir 'baseline.json'
                ($report | ConvertTo-Json -Depth 8) | Set-Content -Path $bp -Encoding UTF8
                Info ((L 'База сохранена: {0}' 'Baseline saved: {0}') -f $bp)
                $savedPath = $bp
            }
        } catch { Warn ((L 'Не удалось сохранить отчёт: {0}' 'Could not save report: {0}') -f $_.Exception.Message) }
    }

    $comparePath = $Compare
    if (-not $comparePath -and -not $Baseline) {
        $auto = Join-Path $outDir 'baseline.json'
        if (Test-Path $auto) { $comparePath = $auto }
    }
    if ($comparePath -and (Test-Path $comparePath)) {
        try {
            $base = Get-Content -Path $comparePath -Raw -Encoding UTF8 | ConvertFrom-Json
            Section ((L 'Сравнение с {0}' 'Compared to {0}') -f (Split-Path $comparePath -Leaf))
            Write-Host ('{0,-12} {1,9} {2,9} {3,9} {4,9}' -f (L 'цель' 'target'), 'avg now', 'avg base', 'delta', 'jitter') -ForegroundColor Cyan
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
                Write-Host ('{0,-12} {1,9} {2,9} {3,9} {4,9}' -f $r.name, (Val $r.avg), (Val $b.avg), $deltaTxt, (Val $dj)) -ForegroundColor $c
            }
            if ($null -ne $base.score) {
                Write-Host ((L 'Оценка: {0} -> {1}' 'Score: {0} -> {1}') -f $base.score, $score) -ForegroundColor Gray
            }
        } catch { Warn ((L 'Сравнение не удалось: {0}' 'Compare failed: {0}') -f $_.Exception.Message) }
    }

    if ($savedPath -and -not $Baseline) { Info ((L 'Отчёт: {0}' 'Report: {0}') -f $savedPath) }
    if ($Pause) { Wait-Exit }
}

# ======================================================================
#  ACTION: monitor
# ======================================================================
function Invoke-Monitor {
    $tlist = @()
    if ($Targets -and $Targets.Count -gt 0) { $tlist = @($Targets) }
    else {
        $gw = Get-Gateway
        if ($gw) { $tlist += $gw }
        $tlist += @('1.1.1.1', '8.8.8.8')
    }
    $tlist = @($tlist | Select-Object -Unique)
    $log = Join-Path $script:Root ('ping-log-{0}.csv' -f (Get-Date -Format 'yyyyMMdd'))
    if (-not (Test-Path $log)) { 'time,target,ms,status' | Set-Content -Path $log -Encoding UTF8 }
    $stats = @{}
    foreach ($t in $tlist) {
        $stats[$t] = [pscustomobject]@{ Sent = 0; Lost = 0; Min = [double]::MaxValue; Max = 0; Sum = 0 }
    }
    $ping = New-Object System.Net.NetworkInformation.Ping
    $round = 0
    Write-Host ((L 'Живой монитор пинга. Цели: {0}' 'Live ping monitor. Targets: {0}') -f ($tlist -join ', ')) -ForegroundColor Cyan
    Write-Host ((L 'Ctrl+C — остановить. Лог: {0}' 'Ctrl+C to stop. Log: {0}') -f $log) -ForegroundColor DarkGray
    try {
        while ($true) {
            $round++
            $line = ('{0}  ' -f (Get-Date -Format 'HH:mm:ss'))
            $bad = $false
            foreach ($t in $tlist) {
                $s = $stats[$t]
                $s.Sent++
                $ok = $false; $ms = $null
                try {
                    $reply = $ping.Send($t, 1500)
                    if ($reply.Status -eq 'Success') { $ms = [double]$reply.RoundtripTime; $ok = $true }
                } catch {}
                if ($ok) {
                    $s.Sum += $ms
                    if ($ms -lt $s.Min) { $s.Min = $ms }
                    if ($ms -gt $s.Max) { $s.Max = $ms }
                    if ($ms -ge 80) { $bad = $true }
                    $line += ('{0}={1}ms  ' -f $t, $ms)
                    Add-Content -Path $log -Value ('{0},{1},{2},ok' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $t, $ms) -Encoding UTF8
                } else {
                    $s.Lost++; $bad = $true
                    $line += ('{0}=LOST  ' -f $t)
                    Add-Content -Path $log -Value ('{0},{1},,lost' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $t) -Encoding UTF8
                }
            }
            $lost = ($stats.Values | Measure-Object Lost -Sum).Sum
            $line += ('| lost: {0}' -f $lost)
            Write-Host $line -ForegroundColor ($(if ($bad) { 'Red' } else { 'Green' }))
            if ($bad) { try { [console]::Beep(900, 120) } catch {} }
            if ($round % 20 -eq 0) {
                Write-Host ''
                Write-Host ((L '----- Сводка за {0} сек -----' '----- Summary for {0} s -----') -f $round) -ForegroundColor Cyan
                foreach ($t in $tlist) {
                    $s = $stats[$t]
                    $recv = $s.Sent - $s.Lost
                    $avg = if ($recv -gt 0) { [math]::Round($s.Sum / $recv, 1) } else { 'n/a' }
                    $min = if ($s.Min -eq [double]::MaxValue) { 'n/a' } else { [math]::Round($s.Min, 1) }
                    $loss = if ($s.Sent -gt 0) { [math]::Round(100.0 * $s.Lost / $s.Sent, 1) } else { 0 }
                    Write-Host ('  {0}: min={1} avg={2} max={3} loss={4}%' -f $t, $min, $avg, [math]::Round($s.Max, 1), $loss)
                }
            }
            Start-Sleep -Milliseconds 1000
        }
    } finally {
        Write-Host ''
        Write-Host (L 'Мониторинг остановлен.' 'Monitor stopped.') -ForegroundColor Cyan
        $ping.Dispose()
    }
}

# ======================================================================
#  ACTION: server (local NetBoost server)
# ======================================================================
if (-not ('NetBoostDns' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Net;
using System.Net.Sockets;
using System.Threading;

public static class NetBoostDns
{
    class Entry { public byte[] Response; public DateTime Stored; public int Ttl; }

    static readonly Dictionary<string, Entry> cache = new Dictionary<string, Entry>();
    static readonly object gate = new object();
    static UdpClient listener;
    static Thread[] workers;
    static volatile bool running;
    static IPEndPoint[] upstreams;
    static int sockTimeoutMs = 900;

    public static long Queries;
    public static long Hits;
    public static string LastError;

    public static void Start(int port, string[] upstreamList)
    {
        Queries = 0; Hits = 0; LastError = null;
        upstreams = new IPEndPoint[upstreamList.Length];
        for (int i = 0; i < upstreamList.Length; i++)
            upstreams[i] = new IPEndPoint(IPAddress.Parse(upstreamList[i]), 53);

        listener = new UdpClient();
        listener.Client.SetSocketOption(SocketOptionLevel.Socket, SocketOptionName.ReuseAddress, true);
        listener.Client.Bind(new IPEndPoint(IPAddress.Loopback, port));

        running = true;
        workers = new Thread[4];
        for (int i = 0; i < workers.Length; i++)
        {
            workers[i] = new Thread(Worker);
            workers[i].IsBackground = true;
            workers[i].Start();
        }
    }

    public static void Stop()
    {
        running = false;
        try { if (listener != null) listener.Close(); } catch { }
        try { if (workers != null) foreach (Thread t in workers) t.Join(400); } catch { }
    }

    static void Worker()
    {
        while (running)
        {
            try
            {
                IPEndPoint remote = new IPEndPoint(IPAddress.Any, 0);
                byte[] req = listener.Receive(ref remote);
                if (req == null || req.Length < 12) continue;
                byte[] resp = Answer(req);
                if (resp != null) listener.Send(resp, resp.Length, remote);
            }
            catch (SocketException) { if (!running) return; }
            catch (ObjectDisposedException) { return; }
            catch (Exception ex) { LastError = ex.Message; }
        }
    }

    static string KeyOf(byte[] q)
    {
        int p = 12;
        while (p < q.Length && q[p] != 0) p += q[p] + 1;
        p += 1 + 4;
        if (p > q.Length) return null;
        return Convert.ToBase64String(q, 12, p - 12);
    }

    static byte[] Answer(byte[] query)
    {
        int qd = (query[4] << 8) | query[5];
        if (qd < 1) return null;
        Interlocked.Increment(ref Queries);
        string key = KeyOf(query);

        if (key != null)
        {
            lock (gate)
            {
                Entry e;
                if (cache.TryGetValue(key, out e))
                {
                    double age = (DateTime.UtcNow - e.Stored).TotalSeconds;
                    if (age < e.Ttl)
                    {
                        Interlocked.Increment(ref Hits);
                        byte[] r = (byte[])e.Response.Clone();
                        r[0] = query[0]; r[1] = query[1];
                        PatchTtl(r, (uint)Math.Max(1, e.Ttl - age));
                        return r;
                    }
                    cache.Remove(key);
                }
            }
        }

        byte[] resp = null;
        foreach (IPEndPoint up in upstreams)
        {
            try
            {
                using (UdpClient c = new UdpClient())
                {
                    c.Client.ReceiveTimeout = sockTimeoutMs;
                    c.Connect(up);
                    c.Send(query, query.Length);
                    IPEndPoint ep = new IPEndPoint(IPAddress.Any, 0);
                    resp = c.Receive(ref ep);
                    if (resp != null && resp.Length >= 12) break;
                }
            }
            catch { resp = null; }
        }
        if (resp == null) return null;

        int rcode = resp[3] & 0x0F;
        int an = (resp[6] << 8) | resp[7];
        if (key != null && rcode == 0 && an > 0)
        {
            uint minTtl;
            if (TryMinTtl(resp, out minTtl) && minTtl >= 5)
            {
                uint ttl = Math.Min(minTtl, 3600u);
                lock (gate)
                {
                    if (cache.Count > 4096) cache.Clear();
                    cache[key] = new Entry { Response = (byte[])resp.Clone(), Stored = DateTime.UtcNow, Ttl = (int)ttl };
                }
            }
        }
        return resp;
    }

    static int SkipName(byte[] b, int p)
    {
        while (p < b.Length)
        {
            int len = b[p];
            if (len == 0) return p + 1;
            if ((len & 0xC0) == 0xC0) return p + 2;
            p += len + 1;
        }
        return -1;
    }

    static bool TryMinTtl(byte[] b, out uint minTtl)
    {
        minTtl = uint.MaxValue;
        int p = 12;
        int qd = (b[4] << 8) | b[5];
        int an = (b[6] << 8) | b[7];
        for (int i = 0; i < qd; i++) { p = SkipName(b, p); if (p < 0 || p + 4 > b.Length) return false; p += 4; }
        for (int i = 0; i < an; i++)
        {
            p = SkipName(b, p);
            if (p < 0 || p + 10 > b.Length) return false;
            uint ttl = (uint)((b[p + 4] << 24) | (b[p + 5] << 16) | (b[p + 6] << 8) | b[p + 7]);
            int rdlen = (b[p + 8] << 8) | b[p + 9];
            if (ttl < minTtl) minTtl = ttl;
            p += 10 + rdlen;
            if (p > b.Length) return false;
        }
        return minTtl != uint.MaxValue;
    }

    static void PatchTtl(byte[] b, uint newTtl)
    {
        int p = 12;
        int qd = (b[4] << 8) | b[5];
        int an = (b[6] << 8) | b[7];
        for (int i = 0; i < qd; i++) { p = SkipName(b, p); if (p < 0) return; p += 4; }
        for (int i = 0; i < an; i++)
        {
            p = SkipName(b, p);
            if (p < 0 || p + 10 > b.Length) return;
            b[p + 4] = (byte)(newTtl >> 24); b[p + 5] = (byte)(newTtl >> 16);
            b[p + 6] = (byte)(newTtl >> 8); b[p + 7] = (byte)newTtl;
            int rdlen = (b[p + 8] << 8) | b[p + 9];
            p += 10 + rdlen;
        }
    }
}
'@
}

function Get-ServerState {
    $p = Join-Path $script:Root 'server.state.json'
    if (Test-Path $p) {
        try { return Get-Content $p -Raw -Encoding UTF8 | ConvertFrom-Json } catch {}
    }
    return $null
}

function Save-ServerState($obj) {
    $p = Join-Path $script:Root 'server.state.json'
    $obj | ConvertTo-Json -Depth 6 | Set-Content -Path $p -Encoding UTF8
}

function Remove-ServerState {
    $p = Join-Path $script:Root 'server.state.json'
    if (Test-Path $p) { Remove-Item -Path $p -Force -ErrorAction SilentlyContinue }
}

function Restore-ServerDns($state) {
    if (-not $state -or -not $state.dns) { return }
    foreach ($d in @($state.dns)) {
        if ($null -eq $d.ifIndex) { continue }
        try {
            if (@($d.servers).Count -gt 0) {
                Set-DnsClientServerAddress -InterfaceIndex $d.ifIndex -ServerAddresses @($d.servers) -ErrorAction Stop
            } else {
                Set-DnsClientServerAddress -InterfaceIndex $d.ifIndex -ResetServerAddresses -ErrorAction Stop
            }
        } catch {}
    }
    try { Clear-DnsClientCache -ErrorAction SilentlyContinue } catch {}
}

function Test-ServerAlive($state) {
    if (-not $state -or -not $state.pid) { return $false }
    return [bool](Get-Process -Id $state.pid -ErrorAction SilentlyContinue)
}

function Invoke-ServerStop {
    $st = Get-ServerState
    if (-not $st) {
        Info (L 'Сервер не запущен.' 'Server is not running.')
        return
    }
    $p = $null
    if ($st.pid) { $p = Get-Process -Id $st.pid -ErrorAction SilentlyContinue }
    if ($p) {
        try { Stop-Process -Id $st.pid -Force -ErrorAction Stop; Ok ((L 'Процесс {0} остановлен.' 'Process {0} stopped.') -f $st.pid) }
        catch { Warn $_.Exception.Message }
    }
    Restore-ServerDns $st
    Remove-ServerState
    Ok (L 'DNS восстановлен, сервер выключен.' 'DNS restored, server stopped.')
}

function Invoke-ServerRun {
    if (-not (Test-Admin) -and -not $script:DryRun) { Invoke-Elevated 'server-run'; return }
    $port = if ($Port -gt 0) { $Port } else { 53 }
    $upstreamList = @($Upstreams)
    if ($upstreamList.Count -eq 0) { $upstreamList = @('1.1.1.1', '8.8.8.8', '77.88.8.8') }

    $st = Get-ServerState
    if ($st) {
        if (Test-ServerAlive $st) {
            if ($st.pid -ne $PID) { Warn (L 'Сервер уже запущен.' 'Server is already running.'); return }
        } else {
            Info (L 'Убираю старую запись после сбоя...' 'Cleaning a stale state after a crash...')
            Restore-ServerDns $st
            Remove-ServerState
        }
    }

    Section (L 'NetBoost Server' 'NetBoost Server')
    Info ((L 'Локальный кэширующий DNS на 127.0.0.1:{0}' 'Local caching DNS on 127.0.0.1:{0}') -f $port)
    Info ((L 'Апстримы: {0}' 'Upstreams: {0}') -f ($upstreamList -join ', '))
    Info (L 'Плюс таймер 0.5 ms, пока сервер работает.' 'Plus a 0.5 ms timer while the server runs.')

    $dnsBackup = @()
    $ifs = @(Get-ActiveIfIndexes)
    if (-not $NoDnsChange) {
        foreach ($i in $ifs) {
            $srv = @()
            try {
                $cur = Get-DnsClientServerAddress -InterfaceIndex $i -AddressFamily IPv4 -ErrorAction SilentlyContinue
                if ($cur) { $srv = @($cur.ServerAddresses) }
            } catch {}
            $dnsBackup += [ordered]@{ ifIndex = $i; servers = $srv }
        }
    }

    $state = [ordered]@{
        pid = $PID
        started = (Get-Date).ToString('s')
        port = $port
        upstreams = @($upstreamList)
        dnsChanged = (-not $NoDnsChange)
        dns = @($dnsBackup)
    }
    Save-ServerState $state

    try {
        [NetBoostDns]::Start($port, [string[]]$upstreamList)
        Ok (L 'DNS-сервер запущен.' 'DNS server started.')
    } catch {
        Fail ((L 'Не удалось открыть порт {0}: {1}' 'Could not open port {0}: {1}') -f $port, $_.Exception.Message)
        Restore-ServerDns $state
        Remove-ServerState
        if ($Pause) { Wait-Exit }
        return
    }

    $winmm = $false; $ntset = $false
    try {
        try { [NetOptTimer]::timeBeginPeriod(1) | Out-Null; $winmm = $true } catch {}
        try { [uint32]$cur = 0; if ([NetOptTimer]::NtSetTimerResolution(5000, $true, [ref]$cur) -eq 0) { $ntset = $true } } catch {}

        if (-not $NoDnsChange) {
            foreach ($d in $dnsBackup) {
                try {
                    Set-DnsClientServerAddress -InterfaceIndex $d.ifIndex -ServerAddresses '127.0.0.1' -ErrorAction Stop
                    Ok ('DNS {0} -> 127.0.0.1' -f $d.ifIndex)
                } catch { Warn ('DNS {0}: {1}' -f $d.ifIndex, $_.Exception.Message) }
            }
            try { Clear-DnsClientCache -ErrorAction SilentlyContinue } catch {}
        }

        Info ((L 'Таймер: {0} ms' 'Timer: {0} ms') -f (Val (Get-TimerInfo).currentMs 3))
        Write-Host ''
        Write-Host (L 'Сервер работает. Ctrl+C — остановить и вернуть DNS.' 'Server is running. Ctrl+C to stop and restore DNS.') -ForegroundColor Green
        Write-Host (L 'Или закройте через NetBoost-Server.bat -> 2.' 'Or close it via NetBoost-Server.bat -> 2.') -ForegroundColor DarkGray

        $last = Get-Date
        while ($true) {
            Start-Sleep -Seconds 5
            if (((Get-Date) - $last).TotalSeconds -ge 15) {
                $q = [NetBoostDns]::Queries
                $h = [NetBoostDns]::Hits
                $ratio = if ($q -gt 0) { [math]::Round(100.0 * $h / $q, 1) } else { 0 }
                Write-Host ('  [{0}] queries={1} cache-hit={2}% timer={3} ms' -f (Get-Date -Format 'HH:mm:ss'), $q, $ratio, (Val (Get-TimerInfo).currentMs 3)) -ForegroundColor DarkGray
                $last = Get-Date
            }
        }
    } finally {
        try { [NetBoostDns]::Stop() } catch {}
        Restore-ServerDns $state
        Remove-ServerState
        if ($winmm) { try { [NetOptTimer]::timeEndPeriod(1) | Out-Null } catch {} }
        if ($ntset) { try { [uint32]$cur = 0; [NetOptTimer]::NtSetTimerResolution(0, $false, [ref]$cur) | Out-Null } catch {} }
        Section (L 'Сервер остановлен' 'Server stopped')
        Ok (L 'DNS и таймер восстановлены.' 'DNS and timer restored.')
        if ($Pause) { Wait-Exit }
    }
}

function Invoke-ServerMenu {
    while ($true) {
        $st = Get-ServerState
        $alive = Test-ServerAlive $st
        Write-Host ''
        Write-Host ('=== ' + (L 'NetBoost Server' 'NetBoost Server') + ' ===') -ForegroundColor Cyan
        Write-Host ('NetOptimize {0}' -f $script:Version) -ForegroundColor DarkGray
        if ($alive) {
            Ok ((L 'Работает, PID {0}, порт {1}' 'Running, PID {0}, port {1}') -f $st.pid, $st.port)
        } elseif ($st) {
            Warn (L 'Есть старая запись, процесс не найден. Выберите 2, чтобы починить DNS.' 'Stale state, process is gone. Choose 2 to repair DNS.')
        } else {
            Info (L 'Не запущен.' 'Not running.')
        }
        Write-Host ''
        Write-Host (L '  1) запустить   2) остановить   3) статус   0) выход' '  1) start   2) stop   3) status   0) exit')
        Write-Host ''
        $c = Read-Host (L 'Выбор' 'Choice')
        switch ($c) {
            '1' {
                if ($alive) { Info (L 'Уже запущен.' 'Already running.'); continue }
                if (Test-Admin) {
                    Start-Process -FilePath 'powershell.exe' -ArgumentList (Build-ElevationArgs 'server-run') -WorkingDirectory $script:Root | Out-Null
                } else {
                    Invoke-Elevated 'server-run'
                }
                Start-Sleep -Milliseconds 1500
                continue
            }
            '2' {
                if (Test-Admin) { Invoke-ServerStop }
                else { Invoke-Elevated 'server-stop' }
                Start-Sleep -Milliseconds 1500
                continue
            }
            '3' {
                $st2 = Get-ServerState
                if (Test-ServerAlive $st2) {
                    Info ((L 'PID {0}, порт {1}, запущен {2}' 'PID {0}, port {1}, started {2}') -f $st2.pid, $st2.port, $st2.started)
                } else {
                    Info (L 'Сервер не отвечает.' 'Server is not responding.')
                    if ($st2) { Restore-ServerDns $st2; Remove-ServerState; Ok (L 'DNS восстановлен.' 'DNS restored.') }
                }
                continue
            }
            '0' { return }
            default { }
        }
    }
}

# ======================================================================
#  ACTION: lang (delete old pack, download the chosen one)
# ======================================================================
function Invoke-Language {
    $repo = 'https://raw.githubusercontent.com/oklo0/NetOptimize/main/lang'
    $code = $Lang
    if (-not $code) {
        Write-Host ''
        Write-Host ('=== ' + (L 'Язык / Language' 'Language / Язык') + ' ===') -ForegroundColor Cyan
        Write-Host ('  1) ' + (L 'Русский' 'Russian'))
        Write-Host '  2) English'
        Write-Host ('  0) ' + (L 'Отмена' 'Cancel'))
        Write-Host ''
        $c = Read-Host (L 'Выбор' 'Choice')
        if ($c -eq '0') { return }
        if ($c -eq '2' -or $c -match '^en') { $code = 'en' } else { $code = 'ru' }
    }
    $code = ([string]$code).Trim().ToLower()
    if ($code -notin @('ru', 'en')) { $code = 'ru' }

    if (-not (Test-Path $script:ActiveDir)) {
        New-Item -ItemType Directory -Path $script:ActiveDir -Force | Out-Null
    }

    Section (L 'Смена языка' 'Language switch')
    Get-ChildItem -Path $script:ActiveDir -File -Force -ErrorAction SilentlyContinue |
        Remove-Item -Force -ErrorAction SilentlyContinue
    Info (L 'Старые языковые файлы удалены.' 'Old language files deleted.')

    $dest = Join-Path $script:ActiveDir "$code.json"
    $url = "$repo/$code.json"
    $ok = $false
    try {
        Invoke-WebRequest -Uri $url -OutFile $dest -UseBasicParsing -TimeoutSec 25
        $null = Get-Content -Path $dest -Raw -Encoding UTF8 | ConvertFrom-Json
        $ok = $true
        Ok ((L 'Скачано: {0}' 'Downloaded: {0}') -f $url)
    } catch {
        Warn ((L 'Скачивание не удалось: {0}' 'Download failed: {0}') -f $_.Exception.Message)
    }
    if (-not $ok) {
        $local = Join-Path $script:LangDir "$code.json"
        if (Test-Path $local) {
            Copy-Item -Path $local -Destination $dest -Force
            Info (L 'Взят встроенный языковой пакет.' 'Using the bundled language pack.')
            $ok = $true
        }
    }
    if (-not $ok) {
        Fail (L 'Нет ни скачанного, ни встроенного пакета.' 'No downloaded or bundled pack available.')
        if ($Pause) { Wait-Exit }
        return
    }

    Set-Content -Path (Join-Path $script:ActiveDir 'active.txt') -Value $code -Encoding ASCII
    $name = if ($code -eq 'en') { 'English' } else { 'Русский' }
    Ok ((L 'Язык переключён: {0}' 'Language switched: {0}') -f $name)
    Info (L 'Перезапустите нужный .bat, чтобы применить.' 'Restart any .bat to apply.')
    if ($Pause) { Wait-Exit }
}

# ======================================================================
#  Dispatcher
# ======================================================================
try {
    switch ($Action) {
        'step1'       { Invoke-Step1 }
        'optimize'    { Invoke-Optimize }
        'restore'     { Invoke-Restore }
        'finetune'    { Invoke-FineTune }
        'game'        { Invoke-GameMode }
        'ping'        { Invoke-PingTest }
        'rate'        { Invoke-Rate }
        'monitor'     { Invoke-Monitor }
        'server'      { Invoke-ServerMenu }
        'server-run'  { Invoke-ServerRun }
        'server-stop' { Invoke-ServerStop; if ($Pause) { Wait-Exit } }
        'lang'        { Invoke-Language }
    }
} catch {
    Fail ('ERROR: ' + $_.Exception.Message)
    Write-Host $_.ScriptStackTrace -ForegroundColor DarkGray
    if ($Pause) { Wait-Exit }
}
