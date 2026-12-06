# NetOptimize

**Version 3.1.1** · [Releases](https://github.com/oklo0/NetOptimize/releases) · [Changelog](CHANGELOG.md)

A small, transparent Windows toolkit to **shave latency and jitter** off a PC and to **measure the result** — no magic, no "0 ms" snake oil.

Seven `.bat` files. Five are purely about the network (two measure it, three improve it in order), plus a language switch and a local server.

---

## The 7 launchers

| # | File | What it does |
|---|---|---|
| 1 | `1-Optimize.bat` | Step 1. Self-elevates via UAC, writes a JSON backup, applies the base tweaks. Menu: apply / roll back from a backup / dry run. |
| 2 | `2-Fine-Tune.bat` | Step 2. Run after the reboot: RSC, LLMNR, NetBIOS, Teredo/ISATAP off, fastest-DNS benchmark and apply, MTU probe, DNS flush. |
| 3 | `3-Game-Mode.bat` | Step 3. Before playing: 0.5 ms system timer + game process priority. Restores everything when you press Ctrl+C. |
| 4 | `4-Test-Ping.bat` | Ping test: RTT / jitter / p95 / loss to the router, anycast DNS and `ya.ru`/`google.com`, ranked fastest-first. Saves a CSV. |
| 5 | `5-Test-Network.bat` | Network rating test: 0–100 score with letter grade, bufferbloat check, full system state, what to fix. |
| — | `Language.bat` | Switch RU/EN. Deletes the old language pack and downloads the new one from GitHub. |
| — | `NetBoost-Server.bat` | Local NetBoost server: caching DNS on `127.0.0.1:53` + 0.5 ms timer while it runs. Start, stop and status in one menu. |

**Quick start (internet path):**

```bat
5-Test-Network.bat     :: measure the "before" state
1-Optimize.bat         :: apply tweaks (UAC), then reboot
2-Fine-Tune.bat        :: after the reboot
3-Game-Mode.bat        :: before a game session
4-Test-Ping.bat        :: check the result any time
```

Requirements: Windows 10/11, PowerShell 5.1+. Administrator rights are requested automatically where needed.

---

## What actually gets changed

**Step 1 — base optimization (`1-Optimize.bat`)**

- **Wi‑Fi adapter** — prefer 5 GHz; roaming aggressiveness → lowest; idle power-down off; WMM/TXOP on; RSS on; on supported drivers interrupt moderation, EEE, U‑APSD, MIMO power save, packet coalescing off.
- **TCP / stack** — Nagle off per interface (`TcpAckFrequency=1`, `TCPNoDelay=1`, `TcpDelAckTicks=0`); autotuning normal; RSS on; optional QoS DSCP 46 (EF) for `-GameProcesses`.
- **Scheduler / multimedia** — `NetworkThrottlingIndex = 0xFFFFFFFF`, `SystemResponsiveness = 10`; MMCSS `Games` task High + GPU priority 8; `Win32PrioritySeparation = 38`; Power Throttling (EcoQoS) off; Game Mode on; Game DVR / background recording off.
- **Input** — mouse acceleration off, applied live.
- **Power** — Ultimate/High performance plan, CPU min 100 %, core parking off, aggressive boost, USB selective suspend off, PCIe ASPM off, Wi‑Fi power saving off (AC only).
- Everything is written to `backups\backup-YYYYMMDD-HHmmss.json` **before** the change, and option 2 in the menu reverts from that file.

**Step 2 — fine tune (`2-Fine-Tune.bat`)**

- Receive-side scaling (RSC) off, LLMNR off, NetBIOS over TCP/IP off, Teredo/ISATAP off.
- Benchmarks public DNS resolvers and applies the fastest; MTU probe; DNS cache flush.

**Step 3 — game mode (`3-Game-Mode.bat`)**

- System timer raised to 0.5 ms for the session (`timeBeginPeriod` + `NtSetTimerResolution`).
- Optional game process priority. No registry changes, no reboot, fully restored on exit.

---

## The local NetBoost server — honestly

`NetBoost-Server.bat` starts a **local** helper on the PC that launched it:

- a caching DNS forwarder on `127.0.0.1:53` (queries are cached, so repeated lookups of game/launcher domains skip a resolver round-trip);
- a 0.5 ms timer while it runs.

Stop it from the same menu, and your original DNS servers are restored from saved state. This removes *some* resolver latency and smoothing jitter; it **cannot** put ping at 0 ms — the distance to the game server is physics, not a setting. Nothing leaves your machine except the DNS queries that were already going out.

---

## Language switch

`Language.bat` (menu RU/EN) removes the current pack in `lang-active\` and downloads the selected one from `raw.githubusercontent.com`. If GitHub is unreachable, the built-in pack in `lang\` is used, so the toolkit always runs.

---

## The native GUI (v3.1.1)

A desktop GUI for NetOptimize, implemented in **C++ (Win32) + Rust (cdylib core)** and shipped as `gui\bin\NetOptimize-GUI.exe` (built by `gui\build.ps1`).

- **C++ side** (`gui\src\main.cpp`) — Win32 window with tabs: *Подключения* (adapters, DNS, MTU, adapter state), *Тесты* (ping / rating), *Оптимизация* (apply, restore, fine-tune, timer, server, language), *Журнал* (engine log).
- **Rust core** (`gui\rust-core\`) — `netopt_core.dll` (cdylib) that wraps OS-level calls (ICMP, DNS via engine, netsh) and invokes the single PowerShell engine.

```bat
powershell -ExecutionPolicy Bypass -File gui\build.ps1
gui\bin\NetOptimize-GUI.exe
```

Selftest (console):

```bat
gui\bin\NetOptimize-GUI.exe --selftest
```

Writes `selftest.txt` next to the exe with version / admin / adapters / ping / server status.

The GUI drives the same engine (`NetOptimize.ps1`) and the same actions as the `.bat` files — no second implementation. Real network mutations (optimize / restore / fine-tune / server start) require elevation; the GUI surfaces the admin state and hands over to the engine when needed.

---

## Files

| File | What it does |
|---|---|
| `NetOptimize.ps1` | The single engine. Every launcher calls it with `-Action step1 / finetune / game / ping / rate / server / lang`. |
| `lang\ru.json`, `lang\en.json` | Built-in fallback language packs. |
| `lang-active\` | Active downloaded pack + `active.txt`. Git-ignored. |

Everything is local. `reports\`, `backups\`, `lang-active\` and `ping-log-*.csv` are git-ignored because they contain machine-specific data.

---

## Example measurement (one machine, before tweaks)

| Target | min | avg | max | jitter | p95 | loss |
|---|---:|---:|---:|---:|---:|---:|
| Local router | 2 | 2.3 | 3 | 0.4 | 3 | 0 % |
| `1.1.1.1` (Cloudflare) | 45 | 45.5 | 46 | 0.6 | 46 | 0 % |
| `8.8.8.8` (Google) | 38 | 40.0 | 44 | 2.6 | 44 | 0 % |
| `ya.ru` | 49 | 50.7 | 53 | 1.8 | 53 | 0 % |

Score before: **89/100 (B)** — only because `Win32PrioritySeparation` was still default, Game DVR was on and mouse acceleration was on. After the optimizer + reboot those three flip, and the score reaches the low 90s; the *network* numbers barely move, because they are already near the physical floor.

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
| Caching DNS server | Removes resolver round-trips on repeated lookups; ~0 ms off an established game connection. |

If someone promises "ping 0 ms" or "−300 ms", they are selling a placebo.

---

## For the lowest possible input lag

1. Use Ethernet, not Wi‑Fi.
2. Run `3-Game-Mode.bat` before playing (0.5 ms timer + game priority).
3. In the game: fullscreen (or exclusive fullscreen), V‑Sync **off**, FPS cap below the refresh rate only when needed, NVIDIA Reflex / AMD Anti‑Lag **on**.
4. Set the monitor to its real refresh rate; enable VRR if available.
5. Use a wired mouse at 1000 Hz; keep Windows pointer speed at 6/11 with acceleration off.
6. Close background recording, overlays and heavy downloads. Game DVR is disabled by the optimizer.
7. Run `5-Test-Network.bat`; if latency rises more than ~10 ms under load, enable SQM/QoS on the router.

---

## Safety and revert

- Every changed value is saved to `backups\backup-YYYYMMDD-HHmmss.json` **before** it is written.
- **Roll back:** run `1-Optimize.bat` and pick option **2** — it restores the exact prior values, deletes values that did not exist, restores NIC properties and the old power plan, and removes `NetOptimize-*` QoS policies.
- `1-Optimize.bat` → option **3** is a dry run that prints every planned change without touching the system.
- A reboot is recommended after optimizing and after restoring.
- The local server restores your DNS servers when stopped; if it crashed, run `NetBoost-Server.bat` again and it cleans the stale state.
- No game files are touched. No kernel driver, no DLL injection, no anti-cheat interaction.

---

## FAQ

**Will this lower my ping to 5 ms?** No. It removes avoidable latency; it cannot beat the speed of light. Expect better *stability* first, smaller RTT second.

**Why three steps instead of one?** Step 1 needs a reboot, step 2 depends on the post-reboot state, and step 3 is per-session. Splitting them keeps each step reversible and predictable.

**Does it work on Ethernet?** Yes. Wi‑Fi-specific tweaks are skipped automatically; TCP, scheduler, power, input and QoS still apply.

**Does the local server really help?** It caches DNS answers and keeps a fine timer. That trims resolver and scheduling jitter, not the physical distance to the server.

**Is `-GameProcesses` safe?** It only creates a Windows QoS policy matching an executable name. Remove it any time with `Remove-NetQosPolicy -Name "NetOptimize-<exe>"`, or with the rollback.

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
