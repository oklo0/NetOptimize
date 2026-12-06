#requires -version 5
<#
  Ping-Monitor.ps1
  Живой монитор пинга и потерь. Проверяет несколько целей каждую секунду,
  показывает сводку и пишет лог в CSV рядом со скриптом.
  Остановка: Ctrl+C.
#>
param(
    [string[]]$Targets,
    [int]$IntervalMs = 1000,
    [int]$HighMs     = 80
)

try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}

# Цели по умолчанию: роутер + два anycast-сервера
if (-not $Targets -or $Targets.Count -eq 0) {
    $Targets = @()
    $gw = (Get-NetIPConfiguration | Where-Object { $_.IPv4DefaultGateway -ne $null } |
            Select-Object -First 1).IPv4DefaultGateway.NextHop
    if ($gw) { $Targets += $gw }
    $Targets += @('1.1.1.1','8.8.8.8')
    $Targets = $Targets | Select-Object -Unique
}

$log = Join-Path $PSScriptRoot ("ping-log-{0}.csv" -f (Get-Date -Format 'yyyyMMdd'))
if (-not (Test-Path $log)) {
    "time,target,ms,status" | Set-Content -Path $log -Encoding UTF8
}

$stats = @{}
foreach ($t in $Targets) {
    $stats[$t] = [pscustomobject]@{
        Sent = 0; Lost = 0; Min = [double]::MaxValue; Max = 0; Sum = 0; Last = $null
    }
}

$ping  = New-Object System.Net.NetworkInformation.Ping
$round = 0

Write-Host ("Живой монитор пинга. Цели: {0}" -f ($Targets -join ', ')) -ForegroundColor Cyan
Write-Host "Ctrl+C — остановить.  Лог: $log" -ForegroundColor DarkGray
Write-Host ""

try {
    while ($true) {
        $round++
        $line = ("{0}  " -f (Get-Date -Format 'HH:mm:ss'))
        $bad  = $false

        foreach ($t in $Targets) {
            $s  = $stats[$t]
            $s.Sent++
            $ok = $false
            $ms = $null
            try {
                $reply = $ping.Send($t, 1500)
                if ($reply.Status -eq 'Success') {
                    $ms = [double]$reply.RoundtripTime
                    $ok = $true
                }
            } catch {}

            if ($ok) {
                $s.Sum += $ms
                if ($ms -lt $s.Min) { $s.Min = $ms }
                if ($ms -gt $s.Max) { $s.Max = $ms }
                $s.Last = $ms
                if ($ms -ge $HighMs) { $bad = $true }
                $line += ("{0}={1}ms  " -f $t, $ms)
                Add-Content -Path $log -Value ("{0},{1},{2},ok" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $t, $ms) -Encoding UTF8
            } else {
                $s.Lost++
                $bad = $true
                $line += ("{0}=LOST  " -f $t)
                Add-Content -Path $log -Value ("{0},{1},,lost" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $t) -Encoding UTF8
            }
        }

        $totalLost = ($stats.Values | Measure-Object Lost -Sum).Sum
        $line += ("| потери: {0}" -f $totalLost)
        Write-Host $line -ForegroundColor ($(if ($bad) { 'Red' } else { 'Green' }))
        if ($bad) { try { [console]::Beep(900, 120) } catch {} }

        if ($round % 20 -eq 0) {
            Write-Host ""
            Write-Host "----- Сводка (за $round сек) -----" -ForegroundColor Cyan
            Write-Host ("{0,-16}{1,8}{2,8}{3,8}{4,10}" -f 'Цель','мин','сред','макс','потери') -ForegroundColor Cyan
            foreach ($t in $Targets) {
                $s = $stats[$t]
                $recv = $s.Sent - $s.Lost
                if ($recv -gt 0) { $avg = [math]::Round($s.Sum / $recv, 1) } else { $avg = 'n/a' }
                if ($s.Min -eq [double]::MaxValue) { $min = 'n/a' } else { $min = [math]::Round($s.Min, 1) }
                if ($s.Sent -gt 0) { $lossPct = [math]::Round(100.0 * $s.Lost / $s.Sent, 1) } else { $lossPct = 0 }
                Write-Host ("{0,-16}{1,8}{2,8}{3,8}{4,9}%" -f $t, $min, $avg, [math]::Round($s.Max,1), $lossPct)
            }
            Write-Host "---------------------------------" -ForegroundColor Cyan
            Write-Host ""
        }

        Start-Sleep -Milliseconds $IntervalMs
    }
}
finally {
    Write-Host ""
    Write-Host "Мониторинг остановлен. Итог:" -ForegroundColor Cyan
    foreach ($t in $Targets) {
        $s = $stats[$t]
        $recv = $s.Sent - $s.Lost
        if ($recv -gt 0) { $avg = [math]::Round($s.Sum / $recv, 1) } else { $avg = 'n/a' }
        if ($s.Min -eq [double]::MaxValue) { $min = 'n/a' } else { $min = [math]::Round($s.Min, 1) }
        Write-Host ("  {0}: мин={1}  сред={2}  макс={3}  потери={4}/{5}" -f $t, $min, $avg, [math]::Round($s.Max,1), $s.Lost, $s.Sent)
    }
}
