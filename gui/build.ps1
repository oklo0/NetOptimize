# NetOptimize GUI build (PowerShell)
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$gui = Join-Path $root 'gui'
$src = Join-Path $gui 'src'
$bin = Join-Path $gui 'bin'
New-Item -ItemType Directory -Path $bin -Force | Out-Null

$core = Join-Path $gui 'rust-core'
cargo build --release --manifest-path (Join-Path $core 'Cargo.toml')
Copy-Item -Force (Join-Path $core 'target\release\netopt_core.dll') (Join-Path $bin 'netopt_core.dll')

g++ -std=c++17 -O2 -municode -mwindows -I$src -c (Join-Path $src 'main.cpp') -o (Join-Path $bin 'main.o')
g++ -o (Join-Path $bin 'NetOptimize-GUI.exe') (Join-Path $bin 'main.o') -mwindows -lcomctl32 -lshell32 -luser32 -lgdi32 -lgdiplus -lcomdlg32 -lole32 -loleaut32 -lwinmm -lshlwapi

Write-Host "NetOptimize GUI built:"
Write-Host ("  exe:   " + (Join-Path $bin 'NetOptimize-GUI.exe'))
Write-Host ("  core:  " + (Join-Path $bin 'netopt_core.dll'))
