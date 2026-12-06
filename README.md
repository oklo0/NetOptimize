# NetOptimize

A small, transparent Windows toolkit to **shave latency and jitter** off your network and to **watch latency continuously** — no magic, no "0 ms" snake oil.

Two things in one folder:

| File | What it does |
|---|---|
| `Optimize-Network.ps1` / `Запустить-оптимизацию-от-админа.bat` | Applies safe local optimizations (Wi‑Fi 5 GHz preference, power‑saving off, Nagle off, RSS/WMM). Self‑elevates via UAC. |
| `Ping-Monitor.ps1` / `Запустить-монитор.bat` | Live ping monitor: per‑second latency to router + public anycast, rolling min/avg/max/loss, CSV log. `Ctrl+C` to stop. |

Everything is reversible. Nothing is sent anywhere. DNS is left untouched by default.

---

## The honest part: what latency can and cannot be

- **0 ms is physically impossible.** Signals do not travel faster than light.
- **10 ms is only reachable to servers in your own city / region.**
- Cross‑country latency is geography, not a setting. Light in fiber travels ~200 km per ms, both ways, so a server 2000 km away has a hard floor of ~20 ms plus routing/queuing.

If your local hop (PC → router) is ~1–3 ms and stable, your Wi‑Fi is fine and the rest is distance. This toolkit squeezes the local hop and removes jitter; it will not bend the speed of light.

Rule of thumb:

| Target | Realistic floor |
|---|---|
| PC → your router (wired) | 0–1 ms |
| PC → your router (Wi‑Fi 5 GHz) | 1–4 ms |
| Same city server | 3–10 ms |
| Same region | 10–25 ms |
| Cross‑country | 25–60 ms |

---

## What the optimizer changes

All changes are **local to this PC** and reversible:

1. **Wi‑Fi preferred band → 5 GHz** — stops the adapter silently dropping to 2.4 GHz.
2. **RSS (Receive Side Scaling)** enabled and **WMM/TXOP** enabled — better throughput/latency handling.
3. **Wi‑Fi power saving disabled** (power plan + `PnPCapabilities`) — removes micro‑stutters and packet loss caused by the radio sleeping.
4. **Nagle's algorithm disabled** (`TcpAckFrequency=1`, `TCPNoDelay=1`) — lower interactive latency in games, calls, RDP.
5. **DNS cache flushed.** DNS itself is **not** changed — your ISP resolver is usually the lowest‑latency one anyway.

Requires Windows 10/11 and an elevated (Admin) PowerShell — the script asks for UAC by itself.

### How to run

1. Double‑click `Запустить-оптимизацию-от-админа.bat` (accept the UAC prompt).
2. If asked whether to restart the Wi‑Fi adapter, answer `Y` (network drops ~5 s).
3. Double‑click `Запустить-монитор.bat` to watch live latency.

Or run manually:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\Optimize-Network.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File .\Ping-Monitor.ps1
```

Monitor options:

```powershell
# custom targets, 500 ms interval, warn above 60 ms
.\Ping-Monitor.ps1 -Targets 192.168.1.1,1.1.1.1,8.8.8.8 -IntervalMs 500 -HighMs 60
```

---

## How to revert

- **Wi‑Fi power saving:** Control Panel → Power Options → Change plan settings → Wireless Adapter Settings → Power Saving Mode.
- **Nagle off:** delete the `TcpAckFrequency` and `TCPNoDelay` values under
  `HKLM\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\<your-interface-GUID>`.
- **Adapter advanced settings:** Device Manager → Wi‑Fi adapter → Advanced → reset the changed values.
- **Power plan:** `powercfg /restoredefaultschemes`

---

## Going further (real wins)

- **Use Ethernet** instead of Wi‑Fi for the lowest, most stable latency.
- **Pick servers in your region** in games/apps — latency is mostly distance.
- **Enable QoS/SQM and WMM on your router**, use 5 GHz channels 36–48 at 80 MHz.
- **Close background downloads** (torrents, game updates) — they add latency even without bufferbloat.

---

## По‑русски (кратко)

- `Запустить-оптимизацию-от-админа.bat` — применяет локальные оптимизации (5 ГГц, отключение энергосбережения Wi‑Fi, отключение алгоритма Нагла, RSS/WMM). Запускать от администратора (UAC спросит сам).
- `Запустить-монитор.bat` — живой пинг каждую секунду, сводка мин/сред/макс/потери и лог `ping-log-*.csv`. Остановка — `Ctrl+C`.
- **0 мс и часто 10 мс недостижимы** — это физика (скорость света). 10 мс реальны только до своего города/региона. Локальная сеть и джиттер — вот что реально оптимизируется.
- Все изменения обратимы. DNS по умолчанию не меняется.

---

## License

[MIT](LICENSE) © 2026 oklo0
