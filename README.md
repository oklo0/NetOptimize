# NetOptimize

**Version 2.0.0** · [Releases](https://github.com/oklo0/NetOptimize/releases) · [Changelog](CHANGELOG.md)

A small, transparent Windows toolkit to **shave latency and jitter** off a PC and to **measure the result** — no magic, no "0 ms" snake oil.

It does three things:

1. **Optimizes** the parts of Windows that actually add latency (Wi‑Fi power saving, Nagle, timer granularity, CPU parking, Game DVR, mouse acceleration).
2. **Measures** real RTT, jitter, p95, packet loss, DPC/ISR load, timer resolution and bufferbloat, and gives a 0–100 score.
3. **Reverts** every change from a JSON backup.

---

## Quick start

```bat
:: 1. measure the "before" state
Run-Baseline.bat

:: 2. apply tweaks (self-elevates via UAC), then reboot
Run-Optimize.bat

:: 3. measure again and compare with the baseline
Run-Measure.bat

:: 4. before gaming: temporary 0.5 ms timer + game process priority
Run-Game-Mode.bat -Process cs2
```

Russian launchers with the same behavior: `Запустить-оптимизацию-от-админа.bat`, `Замерить-задержку.bat`, `Откатить-настройки.bat`, `Игровой-режим.bat`.

**Быстрый старт:** `Run-Baseline.bat` → `Run-Optimize.bat` (от администратора) → перезагрузка → `Run-Measure.bat` → перед игрой `Run-Game-Mode.bat -Process имя_игры`.

Requirements: Windows 10/11, PowerShell 5.1+, administrator rights for `Optimize`/`Restore`/`Game-Mode`.

---

## Files

| File | What it does |
|---|---|
| `Optimize-Network.ps1` | Applies all tweaks. Self-elevates. Writes `backups\backup-*.json`. `-DryRun` shows the plan without changing anything. Optional `-GameProcesses cs2,valorant` adds DSCP 46 (EF) QoS policies. |
| `Measure-Latency.ps1` | Live RTT/jitter/p95/loss, timer resolution, DPC/ISR, relevant settings, optional `-Bufferbloat`. Saves `reports\latency-*.json`; `-Baseline` stores a reference; `-Compare` or an existing baseline shows deltas. |
| `Game-Mode.ps1` | Process-scoped session: sets the system timer to 0.5–1 ms (`timeBeginPeriod` + `NtSetTimerResolution`), optionally raises a game's priority, restores everything on exit. No registry changes, no reboot. |
| `Restore-Network.ps1` | Restores registry, NIC properties, power values and the original power plan from a backup. `-List` shows backups, `-DryRun` previews. |
| `Ping-Monitor.ps1` | Lightweight continuous monitor: per-second RTT to router + anycast targets, rolling min/avg/max/loss, CSV log. `Ctrl+C` to stop. |

Everything is local. Nothing is sent anywhere. `reports\` and `backups\` are git-ignored because they contain machine-specific data.

---

## What actually gets changed

**Wi‑Fi adapter**
- Prefer the 5 GHz band; roaming aggressiveness → lowest; idle power-down off; WMM/TXOP on; RSS on.
- Disable adapter power saving; on supported drivers also interrupt moderation, EEE, U‑APSD, MIMO power save, packet coalescing.

**TCP / network stack**
- Disable Nagle per interface (`TcpAckFrequency=1`, `TCPNoDelay=1`, `TcpDelAckTicks=0`) — matters for small request/response TCP traffic, not for UDP FPS games.
- TCP autotuning = normal, RSS = enabled.
- Optional QoS: DSCP 46 (EF) for chosen game executables; only helps if the router/AP honors WMM/DSCP.

**Scheduler / multimedia**
- `NetworkThrottlingIndex = 0xFFFFFFFF`, `SystemResponsiveness = 10`.
- MMCSS `Games` task: High scheduling, GPU priority 8.
- `Win32PrioritySeparation = 38` (short, fixed quantum with foreground boost).
- Power Throttling (EcoQoS) off; Game Mode on; Game DVR / background recording off.

**Input**
- Mouse acceleration off (`MouseSpeed=0`, thresholds 0), applied live via `SystemParametersInfo`.

**Power**
- Ultimate/High performance plan, CPU min state 100 %, core parking off, aggressive boost, USB selective suspend off, PCIe ASPM off, Wi‑Fi power saving off (AC only).

---

## Example measurement (one machine, before tweaks)

| Target | min | avg | max | jitter | p95 | loss |
|---|---:|---:|---:|---:|---:|---:|
| Local router | 2 | 2.3 | 3 | 0.4 | 3 | 0 % |
| `1.1.1.1` (Cloudflare) | 45 | 45.5 | 46 | 0.6 | 46 | 0 % |
| `8.8.8.8` (Google) | 38 | 40.0 | 44 | 2.6 | 44 | 0 % |
| `ya.ru` | 49 | 50.7 | 53 | 1.8 | 53 | 0 % |

Score before: **89/100 (B)** — only because `Win32PrioritySeparation` was still default, Game DVR was on and mouse acceleration was on. After `Optimize-Network.ps1` + reboot those three flip, and the score reaches 100; the *network* numbers barely move, because they are already near the physical floor.

Your numbers will differ. That is the point: measure, change, measure again.

---

## The honest part: what latency can and cannot be

- **0 ms is physically impossible.** Signals do not travel faster than light.
- **10 ms is only reachable to a server in your own city / region.**
- Cross-country latency is geography, not a setting. Light in fiber travels ~200 km/ms, both ways, so a server 2000 km away has a hard floor of ~20 ms plus routing and queuing.
- **Wi‑Fi adds ~1–3 ms and jitter** compared with Ethernet. If a cable is possible, use it — it beats every registry tweak.
- **No setting can lower your RTT to a distant game server below physics.** What the tweaks remove is the *extra* latency on top of physics: power-save spikes, Nagle delays, 15.6 ms scheduler granularity, background recording, CPU parking.

### What each tweak is actually worth

| Change | Realistic effect |
|---|---|
| Disable Nagle | Up to tens of ms on small TCP request/response traffic; **0 ms for UDP games**. |
| Timer 15.6 → 0.5 ms | 0–5 ms of input latency in engines that sleep; often 0 in modern engines. |
| Mouse acceleration off | Consistency and aim, not lower latency. |
| Power plan / Wi‑Fi power saving | Removes periodic 20–100 ms spikes; lowers jitter noticeably. |
| Game DVR off | Removes occasional frame-time spikes. |
| QoS / DSCP | Helps only when the router/AP honors it; many ISPs strip DSCP. |

If someone promises "ping 0 ms" or "−300 ms", they are selling a placebo.

---

## For the lowest possible input lag

1. Use Ethernet, not Wi‑Fi.
2. Run `Game-Mode.ps1` before playing (0.5 ms timer + game priority).
3. In the game: fullscreen (or exclusive fullscreen), V‑Sync **off**, FPS cap below the refresh rate only when needed, NVIDIA Reflex / AMD Anti‑Lag **on**.
4. Set the monitor to its real refresh rate; enable VRR if available.
5. Use a wired mouse at 1000 Hz; keep Windows pointer speed at 6/11 with acceleration off.
6. Close background recording, overlays and heavy downloads. Game DVR is disabled by the optimizer.
7. Run `Measure-Latency.ps1 -Bufferbloat`; if latency rises more than ~10 ms under load, enable SQM/QoS on the router.

---

## Safety and revert

- Every changed value is saved to `backups\backup-YYYYMMDD-HHmmss.json` **before** it is written.
- `Restore-Network.ps1` (or `Run-Restore.bat`) puts back the exact prior values, deletes values that did not exist, restores NIC properties and the old power plan, and removes `NetOptimize-*` QoS policies.
- `Optimize-Network.ps1 -DryRun` prints every planned change without touching the system.
- A reboot is recommended after optimizing (TCP/Nagle and scheduler changes), and after restoring.
- No game files are touched. No kernel driver, no DLL injection, no anti-cheat interaction.

---

## FAQ

**Will this lower my ping to 5 ms?** No. It removes avoidable latency; it cannot beat the speed of light. Expect better *stability* first, smaller RTT second.

**Does it work on Ethernet?** Yes. Wi‑Fi-specific tweaks are skipped automatically; TCP, scheduler, power, input and QoS still apply.

**Do I need to run it again after Windows updates?** Usually not; Windows updates can reset some power/NIC values, so re-running the optimizer is harmless.

**Is `-GameProcesses` safe?** It only creates a Windows QoS policy matching an executable name. Remove it any time with `Remove-NetQosPolicy -Name "NetOptimize-<exe>"`.

**Does it work on a laptop?** Power tweaks are AC-only (`DC` values are left untouched). Game Mode is temporary.

**Can I trust the score?** It is a heuristic, not a benchmark. Use it to compare *your own* before/after runs on the same machine, same time of day.

---

## License

MIT. See [LICENSE](LICENSE).

## Versioning

The suite follows [Semantic Versioning](https://semver.org/). The current version
is stored in [`VERSION`](VERSION) and embedded in every JSON backup/report as
`scriptVersion`. Release history is in [CHANGELOG.md](CHANGELOG.md), tagged
releases are on the [Releases](https://github.com/oklo0/NetOptimize/releases) page.
