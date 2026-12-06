# NetOptimize GUI (v3.1.1)

Native desktop GUI for NetOptimize, implemented in **C++ (Win32) + Rust (cdylib core)**.

The GUI drives the single PowerShell engine (`NetOptimize.ps1`) and the native
core (`netopt_core.dll`, Rust) that wraps OS-level calls.

## Layout

```
gui/
  src/main.cpp        Win32 GUI (tabs: Подключения / Тесты / Оптимизация / Журнал)
  src/core.h          C ABI of the Rust core
  src/app.manifest    comctl v6 manifest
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

Selftest (console):

```
gui\bin\NetOptimize-GUI.exe --selftest
```

Writes `selftest.txt` next to the exe with version / admin / adapters / ping / server status.

## Tabs

1. **Подключения** — adapter selection, adapter info, DNS (primary/secondary set/reset),
   DHCP renew, MTU set/reset, adapter enable/disable.
2. **Тесты** — host + ping (native .NET ICMP via the engine core), rating action.
3. **Оптимизация** — apply (step1), restore, fine-tune, timer toggle, NetBoost server
   start/stop, language switch (RU/EN).
4. **Журнал** — engine output log.

## Notes

- The GUI never mutates the network directly for the full pipeline; OS-level pieces
  (DNS/MTU/adapters/timer/server) go through the Rust core.
- Real mutations (optimize / restore / finetune / server) require elevation; the GUI
  surfaces the admin state via the engine when needed.
- Version: 3.1.1.
