# Changelog

All notable changes to NetOptimize are documented here.
The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/)
and the project adheres to [Semantic Versioning](https://semver.org/).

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

[2.0.0]: https://github.com/oklo0/NetOptimize/releases/tag/v2.0.0
[1.0.0]: https://github.com/oklo0/NetOptimize/releases/tag/v1.0.0
