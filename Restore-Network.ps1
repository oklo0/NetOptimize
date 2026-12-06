#requires -version 5
<#
  Restore-Network.ps1
  Reverts every change made by Optimize-Network.ps1 using its JSON backup.
  Restores: registry values (or deletes the ones that did not exist),
  NIC advanced properties, NIC power management, power-plan values and
  the original power scheme.

  Usage:
    .\Restore-Network.ps1              # latest backup, interactive
    .\Restore-Network.ps1 -List        # list backups
    .\Restore-Network.ps1 -Path .\backups\backup-20261206-144021.json
    .\Restore-Network.ps1 -DryRun      # show what would be restored
#>

[CmdletBinding()]
param(
    [string]$Path,
    [switch]$DryRun,
    [switch]$List,
    [switch]$SkipAdapterRestart
)

$ErrorActionPreference = 'Continue'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}

$root = $PSScriptRoot
$backupDir = Join-Path $root 'backups'

function Head($t) { Write-Host ""; Write-Host "=== $t ===" -ForegroundColor Cyan }
function Ok($t)   { Write-Host "  [OK] $t" -ForegroundColor Green }
function Dry($t)  { Write-Host "  [DRY] $t" -ForegroundColor DarkCyan }
function Warn($t) { Write-Host "  [--] $t" -ForegroundColor DarkYellow }
function Fail($t) { Write-Host "  [!!] $t" -ForegroundColor Red }

if ($List) {
    Head "Backups"
    if (-not (Test-Path $backupDir)) { Write-Host "  No backups folder." -ForegroundColor Yellow; return }
    Get-ChildItem -Path $backupDir -Filter 'backup-*.json' | Sort-Object LastWriteTime -Descending |
        ForEach-Object { Write-Host ("  {0}  {1}" -f $_.Name, $_.LastWriteTime) }
    return
}

if (-not $Path) {
    if (-not (Test-Path $backupDir)) { Write-Host "No backups found." -ForegroundColor Red; return }
    $latest = Get-ChildItem -Path $backupDir -Filter 'backup-*.json' | Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if (-not $latest) { Write-Host "No backups found." -ForegroundColor Red; return }
    $Path = $latest.FullName
}
if (-not (Test-Path $Path)) { Write-Host ("Backup not found: {0}" -f $Path) -ForegroundColor Red; return }

$data = $null
try {
    $data = Get-Content -Path $Path -Raw -Encoding UTF8 | ConvertFrom-Json
} catch {
    Write-Host ("Cannot read backup: {0}" -f $_.Exception.Message) -ForegroundColor Red
    return
}

# ---------- Self-elevation ----------
$wid = [Security.Principal.WindowsIdentity]::GetCurrent()
$isAdmin = (New-Object Security.Principal.WindowsPrincipal($wid)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin -and -not $DryRun) {
    Write-Host "Administrator rights required. Relaunching via UAC..." -ForegroundColor Yellow
    $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"{0}"' -f $PSCommandPath), '-Path', ('"{0}"' -f $Path))
    if ($SkipAdapterRestart) { $a += '-SkipAdapterRestart' }
    Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList $a
    return
}

Head "Restore plan"
Write-Host ("Backup : {0}" -f $Path) -ForegroundColor Gray
Write-Host ("Created: {0}  on {1}" -f $data.created, $data.computer) -ForegroundColor Gray
Write-Host ("Registry entries: {0}, NIC tweaks: {1}, power values: {2}" -f `
    @($data.registry).Count, @($data.advanced).Count, @($data.power).Count) -ForegroundColor Gray
if ($DryRun) { Write-Host "DRY RUN: nothing will be changed." -ForegroundColor Yellow }

if (-not $DryRun) {
    $ans = Read-Host "Restore these settings? (y/n)"
    if ($ans -notmatch '^[YyДд]') { Write-Host "Cancelled."; return }
}

# ---------- Registry ----------
$regDone = 0; $regFail = 0
if ($data.registry) {
    Head "Registry"
    foreach ($r in @($data.registry)) {
        if ($null -eq $r -or -not $r.path -or -not $r.name) { continue }
        try {
            if ($r.existed) {
                if ($DryRun) {
                    Dry ("{0}\{1} = {2}" -f $r.path, $r.name, $r.value)
                } else {
                    if (-not (Test-Path $r.path)) { New-Item -Path $r.path -Force | Out-Null }
                    $type = if ($r.type) { [string]$r.type } else { 'String' }
                    $value = $r.value
                    if ($type -eq 'String' -and $null -eq $value) { $value = '' }
                    if ($type -eq 'DWord' -and $null -eq $value) { $value = 0 }
                    New-ItemProperty -Path $r.path -Name $r.name -Value $value -PropertyType $type -Force | Out-Null
                    $regDone++
                }
            } else {
                if ($DryRun) {
                    Dry ("remove {0}\{1}" -f $r.path, $r.name)
                } else {
                    Remove-ItemProperty -Path $r.path -Name $r.name -ErrorAction SilentlyContinue
                    $regDone++
                }
            }
        } catch {
            $regFail++
            Warn ("{0}\{1}: {2}" -f $r.path, $r.name, $_.Exception.Message)
        }
    }
    if (-not $DryRun) { Ok ("restored {0} registry values ({1} failed)" -f $regDone, $regFail) }
}

# ---------- NIC advanced ----------
if ($data.advanced) {
    Head "NIC advanced properties"
    foreach ($a in @($data.advanced)) {
        if ($null -eq $a -or -not $a.name) { continue }
        try {
            if ($DryRun) {
                Dry ("{0}: {1} -> {2}" -f $a.name, $a.keyword, $a.displayValue)
            } else {
                Set-NetAdapterAdvancedProperty -Name $a.name -RegistryKeyword $a.keyword `
                    -RegistryValue $a.registryValue -NoRestart -ErrorAction Stop | Out-Null
                Ok ("{0}: {1}" -f $a.label, $a.displayValue)
            }
        } catch {
            Warn ("{0}: {1}" -f $a.label, $_.Exception.Message)
        }
    }
}

# ---------- NIC power management ----------
if ($data.nicPower -and $data.nicPower.name) {
    Head "NIC power management"
    try {
        if ($DryRun) {
            Dry ("{0}: AllowComputerToTurnOffDevice -> {1}" -f $data.nicPower.name, $data.nicPower.allowComputerToTurnOffDevice)
        } else {
            Set-NetAdapterPowerManagement -Name $data.nicPower.name `
                -AllowComputerToTurnOffDevice $data.nicPower.allowComputerToTurnOffDevice -ErrorAction Stop
            Ok ("{0}: power saving restored" -f $data.nicPower.name)
        }
    } catch {
        Warn ("NIC power: {0}" -f $_.Exception.Message)
    }
}

# ---------- QoS policies ----------
if ($data.qos) {
    Head "QoS policies"
    foreach ($q in @($data.qos)) {
        if (-not $q) { continue }
        if ($DryRun) {
            Dry ("remove QoS policy {0}" -f $q)
        } else {
            try {
                Get-NetQosPolicy -Name $q -ErrorAction SilentlyContinue |
                    Remove-NetQosPolicy -Confirm:$false -ErrorAction SilentlyContinue
                Ok ("removed QoS policy {0}" -f $q)
            } catch {
                Warn ("QoS {0}: {1}" -f $q, $_.Exception.Message)
            }
        }
    }
}

# ---------- Power values ----------
if ($data.power) {
    Head "Power plan values"
    foreach ($p in @($data.power)) {
        if ($null -eq $p -or -not $p.scheme) { continue }
        try {
            if ($null -ne $p.ac) {
                if ($DryRun) { Dry ("AC {0} = {1}" -f $p.label, $p.ac) }
                else { & powercfg /setacvalueindex $p.scheme $p.sub $p.setting $p.ac | Out-Null }
            }
            if ($null -ne $p.dc) {
                if ($DryRun) { Dry ("DC {0} = {1}" -f $p.label, $p.dc) }
                else { & powercfg /setdcvalueindex $p.scheme $p.sub $p.setting $p.dc | Out-Null }
            }
        } catch {
            Warn ("{0}: {1}" -f $p.label, $_.Exception.Message)
        }
    }
    & powercfg /setactive $data.powerScheme 2>$null | Out-Null
    if (-not $DryRun) { Ok ("power scheme restored: {0}" -f $data.powerScheme) }
}

# ---------- Flush DNS ----------
if (-not $DryRun) {
    Head "Cleanup"
    ipconfig /flushdns | Out-Null
    Ok "DNS cache flushed"
}

Head "Done"
if ($DryRun) {
    Write-Host "DRY RUN complete - no changes were made." -ForegroundColor Cyan
} else {
    Write-Host "Settings restored. A reboot is recommended to fully undo TCP/timer changes." -ForegroundColor Green
}

# ---------- Optional adapter restart ----------
if (-not $DryRun -and -not $SkipAdapterRestart) {
    $adapter = $null
    try {
        $adapter = Get-NetAdapter | Where-Object {
            $_.Status -eq 'Up' -and $_.InterfaceDescription -match 'Wi-Fi|Wireless|WLAN|802\.11|FastConnect'
        } | Select-Object -First 1
    } catch {}
    if ($adapter) {
        Write-Host ""
        $ans = Read-Host "Restart the Wi-Fi adapter now? Network will drop for ~5 s (y/n)"
        if ($ans -match '^[YyДд]') {
            try {
                Disable-NetAdapter -Name $adapter.Name -Confirm:$false -ErrorAction Stop
                Start-Sleep -Seconds 3
                Enable-NetAdapter -Name $adapter.Name -Confirm:$false -ErrorAction Stop
                Start-Sleep -Seconds 4
                Ok "Adapter restarted"
            } catch {
                Warn ("Adapter restart failed: {0}" -f $_.Exception.Message)
            }
        }
    }
}
