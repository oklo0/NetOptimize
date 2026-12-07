# Changelog

All notable changes to NetOptimize are documented here.
The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/)
and the project adheres to [Semantic Versioning](https://semver.org/).

## [3.1.1] - 2026-12-06

### Added

- Native desktop GUI (`NetOptimize-GUI.exe`) implemented in C++ (Win32) + Rust
  (`netopt_core.dll` cdylib), shipped as version **3.1.1**. Source in `gui/`
  (build via `gui\build.ps1`), mirrors into `sourcecode/gui/`.
- The GUI is fully custom-drawn with GDI+ (dark theme, sidebar navigation,
  rounded cards, pill buttons, DPI scaling) rather than stock Win32 controls.
- Bilingual interface (Russian/English) that follows the engine's active
  language and switches live; child-process output is decoded as UTF-8 with an
  OEM/ANSI fallback, so Cyrillic and `±` no longer render as replacement
  characters.

## [3.0.1] - 2026-12-06

### Added

- `sourcecode/` — a self-contained copy of every code file (the engine, all
  7 launchers and both language packs). It runs on its own: `lang\` is
  included, so the `.bat` files work directly from that folder.

## [3.0.0] - 2026-12-06

Restructured into **7 `.bat` entry points** (5 network, language switch, local
server) on top of one engine. Old launchers are gone; every action lives in
`NetOptimize.ps1`.

### Added

- `1-Optimize.bat` — step 1: apply / roll back from a backup / dry run, with
  UAC self-elevation and a versioned JSON backup.
- `2-Fine-Tune.bat` — step 2 after reboot: RSC, LLMNR, NetBIOS,
  Teredo/ISATAP off, fastest-DNS benchmark and apply, MTU probe, DNS flush.
- `3-Game-Mode.bat` — step 3: 0.5 ms timer + game process priority, restored
  on exit.
- `4-Test-Ping.bat` — ranked multi-server ping test (RTT / jitter / p95 /
  loss) with CSV reports and a custom server list.
- `5-Test-Network.bat` — 0–100 network rating with letter grade, bufferbloat
  check, system snapshot and "what to fix".
- `Language.bat` — RU/EN switch that deletes the previous pack in
  `lang-active\` and downloads the new one from GitHub; built-in packs in
  `lang\` are the offline fallback.
- `NetBoost-Server.bat` — local NetBoost server: caching DNS forwarder on
  `127.0.0.1:53` plus a 0.5 ms timer, with start / stop / status and automatic
  DNS restore.
- Nested i18n packs `lang\ru.json` and `lang\en.json`; an active downloaded
  pack in `lang-active\` selected by `active.txt`.

### Changed

- One engine `NetOptimize.ps1` with `-Action` replaces `Optimize-Network.ps1`,
  `Restore-Network.ps1`, `Measure-Latency.ps1`, `Game-Mode.ps1` and
  `Ping-Monitor.ps1`.
- README rewritten around the 7 launchers, the local server and the honest
  limits of what caching/timers can and cannot do.

### Fixed

- `-Targets` is now honoured by the rating and monitor actions (a local
  variable shadowed the parameter).
- Restored parameter forwarding through UAC elevation for every action.

## [2.0.0] - 2026-12-06

First tagged release. The toolkit is now measurable end to end: baseline,
optimize, compare, revert.

### Added

- `Measure-Latency.ps1` — RTT / jitter / p95 / packet loss per target, timer
  resolution, DPC/ISR load, Nagle / Game DVR / HAGS / mouse-acceleration checks,
  optional `-Bufferbloat` test, 0–100 score with a letter grade, JSON reports in
  `reports\`, `-Baseline` and automatic delta comparison against the saved
  baseline.
- `Restore-Network.ps1` — exact revert from a JSON backup: registry values
  (create or delete), NIC advanced properties, NIC power management, power-plan
  values and the original scheme, and `NetOptimize-*` QoS policies.
  `-List` and `-DryRun` supported.
- `Game-Mode.ps1` — per-session boost: system timer 0.5–1 ms
  (`timeBeginPeriod` + `NtSetTimerResolution`) and optional game process
  priority; everything is restored on exit. No registry changes, no reboot.
- Optional QoS/DSCP 46 (EF) for chosen game executables via
  `-GameProcesses cs2,valorant`.
- One-click launchers in English and Russian, including `Run-Baseline.bat`.

### Changed

- `Optimize-Network.ps1` v2: Wi-Fi radio/interrupt/power tweaks with wildcard
  keyword fallbacks, Nagle per physical interface, MMCSS `Games` task,
  `Win32PrioritySeparation=38`, Power Throttling (EcoQoS) off, Game Mode on,
  Game DVR off, mouse acceleration off (applied live), Ultimate/High power
  plan, CPU/core-parking/ASPM/USB/Wi-Fi power tuning, Delivery Optimization
  off. Writes a versioned JSON backup before touching anything.
- `Measure-Latency.ps1` no longer fails on localized `LinkSpeed` strings or
  localized `netsh` output.
- README rewritten: honest physical limits, per-tweak realistic effect, safety
  and revert, measured anonymous example.

### Fixed

- `LinkSpeed` ("866.7 Mbps") is parsed to a number instead of throwing
  `InvalidCastFromStringToDoubleOrSingle`.
- Interrupt-moderation and roaming properties are detected through both plain
  and `*`-prefixed registry keywords.
- Duplicate `DllImport` attribute in `Game-Mode.ps1`.
- `-GameProcesses` accepts both comma-separated and space-separated values and
  is forwarded correctly through UAC self-elevation.

## [1.0.0] - 2026-12-06

### Added

- Initial public version: `Optimize-Network.ps1` (latency/input-lag tweaks with
  backup) and `Ping-Monitor.ps1` (live ping monitor with CSV logging).
- MIT license and anonymous README.

[3.0.1]: https://github.com/oklo0/NetOptimize/releases/tag/v3.0.1
[3.0.0]: https://github.com/oklo0/NetOptimize/releases/tag/v3.0.0
[2.0.0]: https://github.com/oklo0/NetOptimize/releases/tag/v2.0.0
[1.0.0]: https://github.com/oklo0/NetOptimize/releases/tag/v1.0.0
