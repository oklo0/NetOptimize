#requires -version 5
<#
  Optimize-Network.ps1  (v2 "latency edition")
  Максимально снижает вклад ПК в пинг и инпут-лаг:
    - Wi-Fi: 5 ГГц, отключение энергосбережения/сна радио, interrupt moderation,
      EEE, flow control, U-APSD, MIMO power save, packet coalescing;
    - TCP: отключение алгоритма Нагла (TcpAckFrequency/TCPNoDelay/TcpDelAckTicks);
    - MMCSS: Games = High priority + GPU Priority 8, SystemResponsiveness 10;
    - Питание: Ultimate/High performance, 100% CPU, core parking off, USB/PCIe ASPM off;
    - Инпут: отключение акселерации мыши, Win32PrioritySeparation=38, Game DVR off;
    - QoS/буферы: отключение P2P Delivery Optimization.

  Всё, что меняется, сохраняется в backups\backup-*.json.
  Откат: Restore-Network.ps1 (или Откатить-настройки.bat).

  Параметры:
    -DryRun              только показать, что будет сделано (без прав администратора)
    -SkipAdapterRestart  не перезапускать Wi-Fi адаптер в конце
    -NoBackup            не сохранять резервную копию (не рекомендуется)
#>

[CmdletBinding()]
param(
    [switch]$DryRun,
    [switch]$SkipAdapterRestart,
    [switch]$NoBackup,
    # Optional: mark these game executables with DSCP 46 (EF) so Wi-Fi/WMM
    # and the router can prioritise their packets, e.g. -GameProcesses cs2,valorant
    [string[]]$GameProcesses = @()
)

$ErrorActionPreference = 'Continue'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}

$script:DryRun = [bool]$DryRun
$script:RegBackup = New-Object System.Collections.ArrayList
$script:AdvBackup = New-Object System.Collections.ArrayList
$script:PowerBackup = New-Object System.Collections.ArrayList
$script:NicPowerBackup = $null
$script:ActiveScheme = $null
$script:QosPolicies = New-Object System.Collections.ArrayList
$script:Changed = 0
$script:Version = '2.0.0'

# Accept both "-GameProcesses cs2,valorant" (one string) and "-GameProcesses cs2 valorant"
if ($GameProcesses) {
    $GameProcesses = @($GameProcesses |
        ForEach-Object { ([string]$_) -split ',' } |
        ForEach-Object { $_.Trim() } |
        Where-Object { $_ })
}

function Section($t) { Write-Host ""; Write-Host "=== $t ===" -ForegroundColor Cyan }
function Ok($t)      { Write-Host "  [OK] $t" -ForegroundColor Green;  $script:Changed++ }
function Warn($t)    { Write-Host "  [--] $t" -ForegroundColor DarkYellow }
function Fail($t)    { Write-Host "  [!!] $t" -ForegroundColor Red }
function Dry($t)     { Write-Host "  [DRY] $t" -ForegroundColor DarkCyan; $script:Changed++ }

# ---------- Само-повышение прав (кроме DryRun) ----------
$wid = [Security.Principal.WindowsIdentity]::GetCurrent()
$isAdmin = (New-Object Security.Principal.WindowsPrincipal($wid)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
Write-Host ("NetOptimize {0}" -f $script:Version) -ForegroundColor DarkGray
if (-not $isAdmin -and -not $script:DryRun) {
    Write-Host "Нужны права администратора. Перезапускаю через UAC..." -ForegroundColor Yellow
    $argsList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"{0}"' -f $PSCommandPath))
    if ($SkipAdapterRestart) { $argsList += '-SkipAdapterRestart' }
    if ($NoBackup)           { $argsList += '-NoBackup' }
    if ($GameProcesses -and $GameProcesses.Count -gt 0) {
        $argsList += '-GameProcesses'
        foreach ($g in $GameProcesses) { $argsList += ('"{0}"' -f $g) }
    }
    Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList $argsList
    exit
}
if ($script:DryRun) {
    Write-Host "Режим DRY RUN: настройки только показываются, ничего не меняется." -ForegroundColor Yellow
}

# ======================================================================
#  Вспомогательные функции
# ======================================================================
function Save-RegBackup([string]$Path, [string]$Name, $OldValue, [string]$OldType, [bool]$Existed) {
    $null = $script:RegBackup.Add([ordered]@{
        path    = $Path
        name    = $Name
        type    = $OldType
        existed = $Existed
        value   = $OldValue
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
    if ([string]::IsNullOrWhiteSpace($Label)) { $Label = "$Name" }

    $existed = $false
    $old = $null
    $oldType = $Type
    if (Test-Path $Path) {
        try {
            $item = Get-ItemProperty -Path $Path -Name $Name -ErrorAction Stop
            $existed = $true
            $old = $item.$Name
            try { $oldType = (Get-Item -Path $Path).GetValueKind($Name).ToString() } catch {}
        } catch {}
    }
    Save-RegBackup $Path $Name $old $oldType $existed

    if ($script:DryRun) {
        Dry ("{0}  [{1}\{2}]" -f $Label, $Path, $Name)
        return
    }
    try {
        if (-not (Test-Path $Path)) { New-Item -Path $Path -Force | Out-Null }
        New-ItemProperty -Path $Path -Name $Name -Value $Value -PropertyType $Type -Force | Out-Null
        Ok ("{0} = {1}" -f $Label, $Value)
    } catch {
        Fail ("{0}: {1}" -f $Label, $_.Exception.Message)
    }
}

function Set-NicAdvanced {
    param(
        [string]$Nic,
        [string[]]$Keyword,
        [string]$Pattern,
        [string]$Label
    )
    try {
        $p = $null
        foreach ($kw in $Keyword) {
            $cur = Get-NetAdapterAdvancedProperty -Name $Nic -RegistryKeyword $kw -ErrorAction SilentlyContinue |
                   Select-Object -First 1
            if ($cur) { $p = $cur; break }
        }
        if (-not $p) { Warn ("{0}: параметр не поддерживается" -f $Label); return }
        $display = @($p.ValidDisplayValues)
        $regs    = @($p.ValidRegistryValues)
        for ($i = 0; $i -lt $display.Count; $i++) {
            if ($display[$i] -match $Pattern -and $regs.Count -gt $i) {
                $targetReg = $regs[$i]
                $null = $script:AdvBackup.Add([ordered]@{
                    name          = $Nic
                    keyword       = $Keyword
                    registryValue = $p.RegistryValue
                    displayValue  = $p.DisplayValue
                    label         = $Label
                })
                if ($script:DryRun) {
                    Dry ("{0} -> {1}" -f $Label, $display[$i])
                    return
                }
                Set-NetAdapterAdvancedProperty -Name $Nic -RegistryKeyword $Keyword `
                    -RegistryValue $targetReg -NoRestart -ErrorAction Stop
                Ok ("{0} -> {1}" -f $Label, $display[$i])
                return
            }
        }
        Warn ("{0}: подходящее значение не найдено" -f $Label)
    } catch {
        Warn ("{0}: {1}" -f $Label, $_.Exception.Message)
    }
}

# ---------- Питание через реестр (чтобы корректно откатывать) ----------
$script:PowerRoot = 'HKLM:\SYSTEM\CurrentControlSet\Control\Power\User\PowerSchemes'
try {
    $script:ActiveScheme = (Get-ItemProperty -Path $script:PowerRoot -Name 'ActivePowerScheme' -ErrorAction Stop).ActivePowerScheme
} catch {
    $script:ActiveScheme = $null
}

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
    param(
        [string]$Sub, [string]$Setting, $Ac, $Dc, [string]$Label
    )
    if (-not $script:ActiveScheme) { Warn ("{0}: активная схема питания не определена" -f $Label); return }
    $old = Get-PowerValue $Sub $Setting $script:ActiveScheme
    $null = $script:PowerBackup.Add([ordered]@{
        scheme     = $script:ActiveScheme
        sub        = $Sub
        setting    = $Setting
        ac         = $old.Ac
        dc         = $old.Dc
        acExisted  = $old.AcExisted
        dcExisted  = $old.DcExisted
        label      = $Label
    })
    if ($script:DryRun) { Dry ("{0} (AC={1} DC={2})" -f $Label, $Ac, $Dc); return }
    try {
        if ($null -ne $Ac) {
            & powercfg /setacvalueindex SCHEME_CURRENT $Sub $Setting $Ac | Out-Null
        }
        if ($null -ne $Dc) {
            & powercfg /setdcvalueindex SCHEME_CURRENT $Sub $Setting $Dc | Out-Null
        }
        Ok ("{0} (AC={1})" -f $Label, $Ac)
    } catch {
        Warn ("{0}: {1}" -f $Label, $_.Exception.Message)
    }
}

# ======================================================================
#  1. Wi-Fi адаптер
# ======================================================================
Section "Поиск активного сетевого адаптера"
$wifi = Get-NetAdapter | Where-Object {
    $_.Status -eq 'Up' -and $_.InterfaceDescription -match 'Wi-Fi|Wireless|WLAN|802\.11|FastConnect'
} | Select-Object -First 1
if (-not $wifi) {
    $wifi = Get-NetAdapter | Where-Object {
        $_.InterfaceDescription -match 'Wi-Fi|Wireless|WLAN|802\.11|FastConnect'
    } | Select-Object -First 1
}
$activeNics = @(Get-NetAdapter | Where-Object { $_.Status -eq 'Up' })
if ($wifi) {
    Ok ("Wi-Fi: {0}  ({1})" -f $wifi.Name, $wifi.InterfaceDescription)
} else {
    Warn "Wi-Fi адаптер не найден (возможно, Ethernet). Wi-Fi твики будут пропущены."
}
if ($activeNics.Count -gt 0) {
    Ok ("Активные адаптеры: " + (($activeNics | ForEach-Object { $_.Name }) -join ', '))
}

# ---------- Энергосбережение адаптера ----------
if ($wifi) {
    Section "Wi-Fi: энергосбережение адаптера"
    try {
        $pm = Get-NetAdapterPowerManagement -Name $wifi.Name -ErrorAction Stop
        $script:NicPowerBackup = [ordered]@{
            name = $wifi.Name
            allowComputerToTurnOffDevice = [string]$pm.AllowComputerToTurnOffDevice
        }
        if ($script:DryRun) {
            Dry "Запрет отключения адаптера для экономии энергии"
        } else {
            Set-NetAdapterPowerManagement -Name $wifi.Name -AllowComputerToTurnOffDevice Disabled -ErrorAction Stop
            Ok "Запрет отключения адаптера для экономии энергии"
        }
    } catch {
        Warn ("Управление питанием адаптера: {0}" -f $_.Exception.Message)
    }
}

# ---------- Продвинутые настройки ----------
if ($wifi) {
    Section "Wi-Fi: настройки радио и прерываний"
    $tweaks = @(
        @{ K = 'StaPreferredBand';            P = '5\s*GHz|5\s*ГГц';                 L = 'Приоритет диапазона 5 ГГц' },
        @{ K = '*RSS';                        P = '^(Enable|Enabled|Включ)';        L = 'Receive Side Scaling (RSS)' },
        @{ K = 'enableWmmTxop';               P = '^(Enable|Enabled|Включ)';        L = 'WMM / TXOP' },
        @{ K = @('InterruptModeration','*InterruptModeration'); P = '^(Disabled|Off|Отключ|Выкл)'; L = 'Interrupt Moderation = off' },
        @{ K = 'EnableEEEE';                  P = '^(Disabled|Off|Отключ|Выкл)';    L = 'Energy Efficient Ethernet = off' },
        @{ K = 'EEEE';                        P = '^(Disabled|Off|Отключ|Выкл)';    L = 'EEE = off' },
        @{ K = 'FlowControl';                 P = '^(Disabled|Off|Отключ|Выкл)';    L = 'Flow Control = off' },
        @{ K = 'uAPSD';                       P = '^(Disabled|Off|Отключ|Выкл)';    L = 'U-APSD = off' },
        @{ K = 'UAPSD';                       P = '^(Disabled|Off|Отключ|Выкл)';    L = 'U-APSD = off' },
        @{ K = 'MIMOPowerSaveMode';           P = 'No SMPS|Disable|Отключ';        L = 'MIMO Power Save = No SMPS' },
        @{ K = 'PowerSaveMode';               P = 'CAM|Max.*Performance|Максим';   L = 'Wi-Fi Power Save = CAM/max' },
        @{ K = 'PacketCoalescing';            P = '^(Disabled|Off|Отключ)';         L = 'Packet Coalescing = off' },
        @{ K = 'EnableDynamicMimoPowerSave';  P = '^(Disabled|Off|Отключ)';         L = 'Dynamic MIMO Power Save = off' },
        @{ K = @('RoamingAggressiveness','roamPolicy'); P = '^(1|Lowest|Наименьш)'; L = 'Roaming Aggressiveness = lowest' },
        @{ K = '*IdleRestriction';            P = '^(Disabled|Off|Отключ|Выкл)';    L = 'Idle Power Down = off' }
    )
    foreach ($t in $tweaks) {
        Set-NicAdvanced -Nic $wifi.Name -Keyword $t.K -Pattern $t.P -Label $t.L
    }
}

# ======================================================================
#  2. TCP: Нагл и оконные буферы
# ======================================================================
Section "TCP: отключение алгоритма Нагла"
$tcpGuids = New-Object System.Collections.Generic.List[string]
if ($wifi -and $wifi.InterfaceGuid) { $tcpGuids.Add([string]$wifi.InterfaceGuid) }
foreach ($cfg in @(Get-NetIPConfiguration)) {
    if ($cfg.NetAdapter -and $cfg.NetAdapter.Status -eq 'Up' -and
        $cfg.NetAdapter.InterfaceGuid -and $cfg.NetAdapter.HardwareInterface) {
        $g = [string]$cfg.NetAdapter.InterfaceGuid
        if (-not $tcpGuids.Contains($g)) { $tcpGuids.Add($g) }
    }
}
if ($tcpGuids.Count -eq 0) { Warn "Не найдено активных интерфейсов TCP" }

foreach ($g in $tcpGuids) {
    $ipKey = "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\$g"
    if (Test-Path $ipKey) {
        Set-RegValue -Path $ipKey -Name 'TcpAckFrequency' -Value 1 -Type DWord -Label 'TcpAckFrequency=1'
        Set-RegValue -Path $ipKey -Name 'TCPNoDelay'      -Value 1 -Type DWord -Label 'TCPNoDelay=1'
        Set-RegValue -Path $ipKey -Name 'TcpDelAckTicks'  -Value 0 -Type DWord -Label 'TcpDelAckTicks=0'
    } else {
        Warn "Ключ TCP-интерфейса не найден: $ipKey"
    }
}

if (-not $script:DryRun) {
    try {
        & netsh int tcp set global autotuninglevel=normal | Out-Null
        Ok "TCP autotuning = normal"
    } catch { Warn "netsh autotuninglevel: $($_.Exception.Message)" }
    try {
        & netsh int tcp set global rss=enabled | Out-Null
        Ok "TCP global RSS = enabled"
    } catch { Warn "netsh rss: $($_.Exception.Message)" }
}

# ======================================================================
#  2b. QoS: приоритет игрового трафика (DSCP 46, EF)
# ======================================================================
if ($GameProcesses.Count -gt 0) {
    Section "QoS: приоритет игрового трафика"
    foreach ($g in $GameProcesses) {
        $exe = [string]$g
        if ($exe -notmatch '\.exe$') { $exe = "$exe.exe" }
        $policyName = "NetOptimize-$exe"
        if ($script:DryRun) {
            Dry ("QoS {0} -> DSCP 46 (EF)" -f $exe)
            continue
        }
        try {
            Get-NetQosPolicy -Name $policyName -ErrorAction SilentlyContinue |
                Remove-NetQosPolicy -Confirm:$false -ErrorAction SilentlyContinue
            New-NetQosPolicy -Name $policyName `
                -AppPathNameMatchCondition $exe `
                -DSCPAction 46 -NetworkProfile All -ErrorAction Stop | Out-Null
            $null = $script:QosPolicies.Add($policyName)
            Ok ("QoS: {0} -> DSCP 46 (EF)" -f $exe)
        } catch {
            Warn ("QoS {0}: {1}" -f $exe, $_.Exception.Message)
        }
    }
} else {
    Write-Host "  [i] QoS не включён. Пример: -GameProcesses cs2,valorant,dota2" -ForegroundColor DarkGray
}

# ======================================================================
#  3. Планировщик: MMCSS, приоритеты, Game DVR
# ======================================================================
Section "Планировщик Windows и multimedia"
$sp = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile'
Set-RegValue -Path $sp -Name 'NetworkThrottlingIndex' -Value (-1) -Type DWord `
    -Label 'NetworkThrottlingIndex = disabled (0xFFFFFFFF)'
Set-RegValue -Path $sp -Name 'SystemResponsiveness' -Value 10 -Type DWord `
    -Label 'SystemResponsiveness = 10'

$games = Join-Path $sp 'Tasks\Games'
Set-RegValue -Path $games -Name 'GPU Priority'       -Value '8'    -Type String -Label 'MMCSS Games: GPU Priority=8'
Set-RegValue -Path $games -Name 'Priority'           -Value '6'    -Type String -Label 'MMCSS Games: Priority=6'
Set-RegValue -Path $games -Name 'Scheduling Category' -Value 'High' -Type String -Label 'MMCSS Games: Scheduling=High'
Set-RegValue -Path $games -Name 'SFIO Priority'      -Value 'High' -Type String -Label 'MMCSS Games: SFIO=High'
Set-RegValue -Path $games -Name 'Affinity'           -Value '0'    -Type String -Label 'MMCSS Games: Affinity=0'
Set-RegValue -Path $games -Name 'Background Only'    -Value 'False' -Type String -Label 'MMCSS Games: Background=False'

Set-RegValue -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\PriorityControl' `
    -Name 'Win32PrioritySeparation' -Value 38 -Type DWord `
    -Label 'Win32PrioritySeparation=38 (foreground boost)'

Set-RegValue -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Power\PowerThrottling' `
    -Name 'PowerThrottlingOff' -Value 1 -Type DWord `
    -Label 'Power throttling = off (no EcoQoS throttling)'

Set-RegValue -Path 'HKCU:\Software\Microsoft\GameBar' `
    -Name 'AutoGameModeEnabled' -Value 1 -Type DWord -Label 'Windows Game Mode = on'
Set-RegValue -Path 'HKCU:\Software\Microsoft\GameBar' `
    -Name 'AllowAutoGameMode' -Value 1 -Type DWord -Label 'Auto Game Mode = allowed'

Section "Game DVR / фоновая запись (убирает микро-фризы)"
Set-RegValue -Path 'HKCU:\System\GameConfigStore' -Name 'GameDVR_Enabled' -Value 0 -Type DWord `
    -Label 'GameDVR_Enabled=0'
Set-RegValue -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR' `
    -Name 'AppCaptureEnabled' -Value 0 -Type DWord -Label 'AppCaptureEnabled=0'
Set-RegValue -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\GameDVR' `
    -Name 'AllowGameDVR' -Value 0 -Type DWord -Label 'Policy AllowGameDVR=0'

# ======================================================================
#  4. Инпут: акселерация мыши
# ======================================================================
Section "Инпут: точность мыши"
Set-RegValue -Path 'HKCU:\Control Panel\Mouse' -Name 'MouseSpeed'      -Value '0' -Type String -Label 'Mouse acceleration = off'
Set-RegValue -Path 'HKCU:\Control Panel\Mouse' -Name 'MouseThreshold1' -Value '0' -Type String -Label 'MouseThreshold1=0'
Set-RegValue -Path 'HKCU:\Control Panel\Mouse' -Name 'MouseThreshold2' -Value '0' -Type String -Label 'MouseThreshold2=0'

# Применяем без перезагрузки через SystemParametersInfo(SPI_SETMOUSE)
if (-not $script:DryRun) {
    try {
        if (-not ('NetOptimizeMouse' -as [type])) {
            Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class NetOptimizeMouse {
    [DllImport("user32.dll", SetLastError = true)]
    public static extern bool SystemParametersInfo(uint uiAction, uint uiParam, int[] pvParam, uint fWinIni);
}
'@
        }
        $accel = New-Object int[] 3   # threshold1, threshold2, acceleration
        $accel[0] = 0; $accel[1] = 0; $accel[2] = 0
        [void][NetOptimizeMouse]::SystemParametersInfo(0x0004, 0, $accel, 0x0001)
        Ok "Акселерация мыши применена сразу (без перезагрузки)"
    } catch {
        Warn ("Живое применение: {0} (применится после входа в систему)" -f $_.Exception.Message)
    }
}

# ======================================================================
#  5. Питание
# ======================================================================
Section "Питание: максимальная производительность"
$prevScheme = $script:ActiveScheme
if ($script:DryRun) {
    Dry "Активировать Ultimate Performance (или High performance)"
} else {
    $ultimate = 'e9a42b02-d5df-448d-aa00-03f14749eb61'
    $out = & powercfg /setactive $ultimate 2>&1
    if ($LASTEXITCODE -ne 0) {
        $dup = & powercfg -duplicatescheme $ultimate 2>&1 | Out-String
        $m = [regex]::Match($dup, '([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})')
        if ($m.Success) {
            & powercfg /setactive $m.Groups[1].Value | Out-Null
            if ($LASTEXITCODE -eq 0) { Ok "Схема питания: Ultimate Performance" }
        }
        if ($LASTEXITCODE -ne 0) {
            & powercfg /setactive SCHEME_HIGH | Out-Null
            if ($LASTEXITCODE -eq 0) { Ok "Схема питания: High performance" }
            else { Warn "Не удалось переключить схему питания" }
        }
    } else {
        Ok "Схема питания: Ultimate Performance"
    }
}

# GUID групп и параметров питания
$SUB_PROC        = '54533251-82be-4824-96c1-47b60b740d00'
$SET_PROCMIN     = '893dee8e-2bef-41e0-89c6-b55d0929964c'  # min processor state
$SET_CPMIN       = '0cc5b647-c1df-4637-891a-dec35c318583'  # core parking min cores
$SET_BOOST       = 'be337238-0d82-4146-a960-4f3749d470c7'  # boost mode
$SUB_SLEEP       = '238c9fa8-0aad-41ed-83f4-97be242c8f20'
$SET_USBSUSP     = '48e6b7a6-50f5-4782-a5d4-53bb8f07e226'  # USB selective suspend
$SUB_PCIE        = '501a4d13-42af-4429-9fd1-a8218c268e20'
$SET_ASPM        = 'ee12f906-d277-404b-b6da-e5fa1a576df5'  # PCIe ASPM
$SUB_WIRELESS    = '19cbb8fa-5279-450e-9fac-8a3d5fedd0c1'
$SET_WIFIPWR     = '12bbebe6-58d6-4636-95bb-3217ef867c1a'  # wireless power saving

Set-PowerValue -Sub $SUB_PROC -Setting $SET_PROCMIN -Ac 100 -Dc $null -Label 'CPU min state = 100% (AC)'
Set-PowerValue -Sub $SUB_PROC -Setting $SET_CPMIN   -Ac 100 -Dc $null -Label 'Core parking = off (AC)'
Set-PowerValue -Sub $SUB_PROC -Setting $SET_BOOST   -Ac 2   -Dc $null -Label 'CPU boost = aggressive (AC)'
Set-PowerValue -Sub $SUB_SLEEP -Setting $SET_USBSUSP -Ac 0  -Dc $null -Label 'USB selective suspend = off (AC)'
Set-PowerValue -Sub $SUB_PCIE  -Setting $SET_ASPM   -Ac 0   -Dc $null -Label 'PCIe ASPM = off (AC)'
Set-PowerValue -Sub $SUB_WIRELESS -Setting $SET_WIFIPWR -Ac 0 -Dc 0 -Label 'Wi-Fi power saving = max performance'

# ======================================================================
#  6. Фоновая сеть
# ======================================================================
Section "Фоновая сеть"
Set-RegValue -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\DeliveryOptimization\Config' `
    -Name 'DODownloadMode' -Value 0 -Type DWord `
    -Label 'Delivery Optimization: P2P upload = off'

# ======================================================================
#  7. DNS-кэш
# ======================================================================
Section "DNS-кэш"
if ($script:DryRun) {
    Dry "ipconfig /flushdns"
} else {
    ipconfig /flushdns | Out-Null
    Ok "DNS-кэш очищен (DNS провайдера в 2 мс — менять не нужно)"
}

# ======================================================================
#  8. Резервная копия
# ======================================================================
$backupPath = $null
if (-not $NoBackup -and -not $script:DryRun -and $script:Changed -gt 0) {
    Section "Резервная копия"
    try {
        $dir = Join-Path $PSScriptRoot 'backups'
        if (-not (Test-Path $dir)) { New-Item -Path $dir -ItemType Directory -Force | Out-Null }
        $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
        $backupPath = Join-Path $dir ("backup-{0}.json" -f $stamp)
        $obj = [ordered]@{
            created        = (Get-Date).ToString('s')
            computer       = $env:COMPUTERNAME
            scriptVersion  = $script:Version
            powerScheme    = $prevScheme
            nicPower       = $script:NicPowerBackup
            advanced       = @($script:AdvBackup)
            registry       = @($script:RegBackup)
            power          = @($script:PowerBackup)
            qos            = @($script:QosPolicies)
        }
        $obj | ConvertTo-Json -Depth 8 | Set-Content -Path $backupPath -Encoding UTF8
        Ok ("Сохранено: {0}" -f $backupPath)
    } catch {
        Warn ("Не удалось сохранить backup: {0}" -f $_.Exception.Message)
    }
}

# ======================================================================
#  9. Проверка и перезапуск адаптера
# ======================================================================
Section "Проверка"
if ($wifi) {
    try {
        $link = Get-NetAdapter -Name $wifi.Name
        Write-Host ("  Wi-Fi: {0:N0} Мбит/с, {1}" -f ($link.LinkSpeed / 1e6), $link.LinkSpeed) -ForegroundColor Gray
        $gi = netsh wlan show interfaces 2>$null | Select-String 'Signal|Сигнал|Channel|Канал|Radio type|Тип радио'
        foreach ($l in $gi) { Write-Host ("  " + $l.Line.Trim()) -ForegroundColor Gray }
    } catch {}
}

Write-Host ""
Write-Host "Пинг до шлюза и 1.1.1.1:" -ForegroundColor Cyan
try {
    $gw = (Get-NetIPConfiguration | Where-Object { $_.IPv4DefaultGateway -ne $null } |
           Select-Object -First 1).IPv4DefaultGateway.NextHop
    if ($gw) { ping -n 3 $gw | Select-String 'Ответ|Reply|средн|Average|мин|Minimum' }
    ping -n 3 1.1.1.1 | Select-String 'Ответ|Reply|средн|Average|мин|Minimum'
} catch {}

if ($wifi -and -not $SkipAdapterRestart -and -not $script:DryRun) {
    Write-Host ""
    $ans = Read-Host "Перезапустить Wi-Fi адаптер сейчас? Сеть пропадёт на ~5 сек (y/n)"
    if ($ans -match '^[YyДд]') {
        Write-Host "Перезапускаю адаптер..." -ForegroundColor Yellow
        try {
            Disable-NetAdapter -Name $wifi.Name -Confirm:$false -ErrorAction Stop
            Start-Sleep -Seconds 3
            Enable-NetAdapter  -Name $wifi.Name -Confirm:$false -ErrorAction Stop
            Start-Sleep -Seconds 4
            Ok "Адаптер перезапущен"
        } catch { Warn "Не удалось перезапустить адаптер: $($_.Exception.Message)" }
    }
}

Section "Готово"
Write-Host ("Применено изменений: {0}" -f $script:Changed) -ForegroundColor White
if ($backupPath) {
    Write-Host ("Откат: .\Restore-Network.ps1  (backup: {0})" -f (Split-Path $backupPath -Leaf)) -ForegroundColor Gray
}
Write-Host "Дальше: 'Замерить-задержку.bat' и 'Игровой-режим.bat'." -ForegroundColor Green
if (-not $script:DryRun) { Read-Host "Нажми Enter, чтобы закрыть" }
