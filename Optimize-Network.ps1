#requires -version 5
<#
  Optimize-Network.ps1
  Локальная оптимизация сети Windows (Wi-Fi + TCP) для минимального пинга.
  Скрипт сам запрашивает права администратора (UAC).
  Всё обратимо, ничего не ломает. DNS не трогает — у провайдера он и так в 2 мс.
#>

$ErrorActionPreference = 'Continue'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}

# ---------- Само-повышение прав ----------
$wid = [Security.Principal.WindowsIdentity]::GetCurrent()
$isAdmin = (New-Object Security.Principal.WindowsPrincipal($wid)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Write-Host "Нужны права администратора. Перезапускаю с повышением (UAC)..." -ForegroundColor Yellow
    Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList @(
        '-NoProfile','-ExecutionPolicy','Bypass','-File', ('"{0}"' -f $PSCommandPath)
    )
    exit
}

function Section($t) { Write-Host ""; Write-Host "=== $t ===" -ForegroundColor Cyan }
function Ok($t)      { Write-Host "  [OK] $t" -ForegroundColor Green }
function Warn($t)    { Write-Host "  [--] $t" -ForegroundColor DarkYellow }
function Fail($t)    { Write-Host "  [!!] $t" -ForegroundColor Red }

# ---------- Находим Wi-Fi адаптер ----------
Section "Поиск Wi-Fi адаптера"
$wifi = Get-NetAdapter | Where-Object {
    $_.Status -eq 'Up' -and $_.InterfaceDescription -match 'Wi-Fi|Wireless|WLAN|802\.11|FastConnect'
} | Select-Object -First 1
if (-not $wifi) {
    $wifi = Get-NetAdapter | Where-Object {
        $_.InterfaceDescription -match 'Wi-Fi|Wireless|WLAN|802\.11|FastConnect'
    } | Select-Object -First 1
}
if ($wifi) {
    Ok ("Адаптер: {0}  ({1})" -f $wifi.Name, $wifi.InterfaceDescription)
} else {
    Fail "Wi-Fi адаптер не найден. Оптимизация Wi-Fi будет пропущена."
}

# ---------- Продвинутые настройки адаптера ----------
function Set-AdvMatch($nic, $keyword, $pattern, $label) {
    try {
        $p = Get-NetAdapterAdvancedProperty -Name $nic -RegistryKeyword $keyword -ErrorAction Stop
        for ($i = 0; $i -lt $p.ValidDisplayValues.Count; $i++) {
            if ($p.ValidDisplayValues[$i] -match $pattern) {
                Set-NetAdapterAdvancedProperty -Name $nic -RegistryKeyword $keyword `
                    -RegistryValue $p.ValidRegistryValues[$i] -ErrorAction Stop
                Ok ("{0} -> {1}" -f $label, $p.ValidDisplayValues[$i])
                return
            }
        }
        Warn ("{0}: подходящее значение не найдено" -f $label)
    } catch {
        Warn ("{0}: {1}" -f $label, $_.Exception.Message)
    }
}

if ($wifi) {
    Section "Настройки Wi-Fi адаптера"
    Set-AdvMatch $wifi.Name 'StaPreferredBand' '5\s*GHz' 'Приоритет диапазона 5 ГГц'
    Set-AdvMatch $wifi.Name '*RSS'            '^Enable'  'Receive Side Scaling (RSS)'
    Set-AdvMatch $wifi.Name 'enableWmmTxop'   '^Enable'  'Throughput Acceleration (WMM/TXOP)'
}

# ---------- Энергосбережение ----------
Section "Энергосбережение Wi-Fi"
try {
    $sub = '19cbb8fa-5279-450e-9fac-8a3d5fedd0c1'   # Wireless Adapter Settings
    $set = '12bbebe6-58d6-4636-95bb-3217ef867c1a'   # Power Saving Mode
    powercfg /setacvalueindex SCHEME_CURRENT $sub $set 0 | Out-Null
    powercfg /setdcvalueindex SCHEME_CURRENT $sub $set 0 | Out-Null
    powercfg /setactive SCHEME_CURRENT | Out-Null
    Ok "Схема питания: Wi-Fi = максимальная производительность (оба режима)"
} catch { Warn "Схема питания: $($_.Exception.Message)" }

if ($wifi) {
    try {
        $inst = $wifi.InterfaceGuid
        $base = 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e972-e325-11ce-bfc1-08002be10318}'
        $done = $false
        Get-ChildItem $base -ErrorAction SilentlyContinue | ForEach-Object {
            $props = Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue
            if ($props.NetCfgInstanceId -eq $inst) {
                New-ItemProperty -Path $_.PSPath -Name 'PnPCapabilities' -Value 24 `
                    -PropertyType DWord -Force | Out-Null
                $done = $true
            }
        }
        if ($done) { Ok "Снят флажок 'Разрешить отключение устройства для экономии энергии'" }
        else       { Warn "Ключ адаптера для PnPCapabilities не найден (не критично)" }
    } catch { Warn "PnPCapabilities: $($_.Exception.Message)" }
}

# ---------- Низкая задержка TCP (алгоритм Нагла) ----------
Section "Низкая задержка TCP (отключение алгоритма Нагла)"
if ($wifi) {
    try {
        $ipKey = "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\$($wifi.InterfaceGuid)"
        if (Test-Path $ipKey) {
            New-ItemProperty -Path $ipKey -Name 'TcpAckFrequency' -Value 1 -PropertyType DWord -Force | Out-Null
            New-ItemProperty -Path $ipKey -Name 'TCPNoDelay'     -Value 1 -PropertyType DWord -Force | Out-Null
            Ok "TcpAckFrequency=1, TCPNoDelay=1 (меньше задержка в играх/звонках)"
        } else {
            Warn "Ключ интерфейса TCP не найден: $ipKey"
        }
    } catch { Warn "TCP: $($_.Exception.Message)" }
}

try { netsh int tcp set global autotuninglevel=normal | Out-Null; Ok "TCP autotuning = normal" } catch {}

# ---------- DNS-кэш ----------
Section "Сброс DNS-кэша"
ipconfig /flushdns | Out-Null
Ok "DNS-кэш очищен (DNS провайдера в 2 мс — менять не нужно)"

# ---------- Итог ----------
Section "Готово"
Write-Host "Настройки применены. Часть из них подхватится после перезапуска Wi-Fi адаптера." -ForegroundColor White
if ($wifi) {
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

Write-Host ""
Write-Host "Быстрая проверка пинга:" -ForegroundColor Cyan
$gw = (Get-NetIPConfiguration | Where-Object { $_.IPv4DefaultGateway -ne $null } | Select-Object -First 1).IPv4DefaultGateway.NextHop
if ($gw) { ping -n 4 $gw }
ping -n 4 1.1.1.1
Write-Host ""
Write-Host "Готово. Для постоянной проверки запусти 'Запустить-монитор.bat'." -ForegroundColor Green
Read-Host "Нажми Enter, чтобы закрыть"
