# NetOptimize GUI (v3.1.1)

Native desktop GUI for NetOptimize, implemented in **C++ (Win32) + Rust (cdylib core)**.

The GUI drives the single PowerShell engine (`NetOptimize.ps1`) and the native
core (`netopt_core.dll`, Rust) that wraps OS-level calls. The interface is fully
custom-drawn with GDI+ (dark theme, rounded cards, pill buttons, hand-drawn
icons), so it does not depend on common controls for its look.

## Layout

```
gui/
  src/main.cpp        custom-drawn Win32 GUI + localisation (RU/EN)
  src/core.h          C ABI of the Rust core
  src/app.manifest    DPI awareness + comctl v6 manifest
  src/app.rc          version resource
  rust-core/          Rust cdylib (netopt_core)
  bin/                build output (git-ignored)
  build.ps1           build script
```

## Build

```bat
powershell -ExecutionPolicy Bypass -File gui\build.ps1
```

Requires: Rust (cargo, x86_64-pc-windows-gnu), MinGW-w64 g++ (CodeBlocks MinGW).

## Run

```
gui\bin\NetOptimize-GUI.exe
```

The engine root is discovered by walking up from the exe directory until
`NetOptimize.ps1` is found, so the app works when started from any working
directory (Explorer, a shortcut, a terminal in `gui\bin`, ...).

Selftest:

```
gui\bin\NetOptimize-GUI.exe --selftest
```

Writes `selftest.txt` in the current directory and next to the exe with
version / admin / adapters / ping / server status.

## Pages

1. **Connections / Подключения** — adapter list with live status, adapter info,
   DNS (primary/secondary set/reset), DHCP renew, DNS cache flush, MTU set/reset,
   adapter enable/disable.
2. **Tests / Тесты** — host + ping (native ICMP through the Rust core), quick
   targets, engine rate test, full network test.
3. **Optimization / Оптимизация** — one-click profiles (optimize, fine-tune, game
   mode, restore), timer resolution on/off/query, local DNS cache server
   start/stop/status.
4. **Activity log / Журнал** — timestamped log of everything the GUI did, with
   copy and clear.

## Language

The UI is bilingual. It starts in the language stored by the engine in
`lang-active\active.txt` (Russian by default) and switches immediately from the
RU/EN pills in the sidebar, which also re-run the engine's `lang` action so the
`.bat` launchers follow.

## Notes

- The GUI never mutates the network directly for the full pipeline; OS-level
  pieces (DNS/MTU/adapters/timer/server) go through the Rust core.
- Real mutations (optimize / restore / fine-tune / server) require elevation; the
  GUI shows the current admin state in the header and status bar.
- Child-process output is decoded as UTF-8 first, then with the OEM/ANSI code
  page, so Cyrillic and `±` never turn into replacement characters.
- Version: 3.1.1.
