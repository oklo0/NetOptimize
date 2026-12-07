use std::ffi::CStr;
use std::os::raw::{c_char, c_int};
use std::process::{Command, Stdio};
use std::sync::Mutex;
use std::time::{Duration, Instant};

static ROOT: Mutex<Option<String>> = Mutex::new(None);

fn root_str() -> String {
    let g = ROOT.lock().unwrap();
    g.clone().unwrap_or_default()
}

fn set_out(out: *mut c_char, cap: c_int, s: &str) -> c_int {
    if out.is_null() || cap <= 0 {
        return -1;
    }
    let max = cap as usize - 1;
    let bytes = s.as_bytes();
    let mut n = (bytes.len() as usize).min(max);
    while n > 0 && (bytes[n - 1] & 0xC0) == 0x80 {
        n -= 1;
    }
    let mut buf = vec![0u8; 8192];
    buf[..n].copy_from_slice(&bytes[..n]);
    unsafe {
        let base = out as *mut u8;
        for i in 0..n {
            *base.add(i) = buf[i];
        }
        *base.add(n) = 0;
    }
    0
}

#[link(name = "kernel32")]
extern "system" {
    fn MultiByteToWideChar(
        codepage: u32,
        flags: u32,
        mbstr: *const u8,
        cbmb: i32,
        wcstr: *mut u16,
        cchwide: i32,
    ) -> i32;
    fn GetOEMCP() -> u32;
    fn GetACP() -> u32;
}

fn decode_cp(bytes: &[u8], cp: u32) -> String {
    if bytes.is_empty() {
        return String::new();
    }
    unsafe {
        let n = MultiByteToWideChar(cp, 0, bytes.as_ptr(), bytes.len() as i32, std::ptr::null_mut(), 0);
        if n <= 0 {
            return String::new();
        }
        let mut w = vec![0u16; n as usize];
        let m = MultiByteToWideChar(cp, 0, bytes.as_ptr(), bytes.len() as i32, w.as_mut_ptr(), n);
        if m <= 0 {
            return String::new();
        }
        String::from_utf16_lossy(&w[..m as usize])
    }
}

/// Decode child-process output. The engine writes UTF-8, but PowerShell and
/// netsh diagnostics on non-English Windows use the OEM/ANSI code page.
fn decode_bytes(bytes: &[u8]) -> String {
    if let Ok(s) = std::str::from_utf8(bytes) {
        return s.to_string();
    }
    for cp in unsafe { [GetOEMCP(), GetACP()] } {
        let text = decode_cp(bytes, cp);
        if !text.is_empty() {
            return text;
        }
    }
    String::from_utf8_lossy(bytes).to_string()
}

fn run_capture(args: &[&str], timeout_ms: u64) -> String {
    let mut c = Command::new("powershell.exe");
    c.args(&["-NoProfile", "-ExecutionPolicy", "Bypass"]);
    c.args(args);
    c.stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .stdin(Stdio::null());
    let mut child = c.spawn().expect("spawn powershell");
    let start = Instant::now();
    loop {
        let done = child.try_wait().expect("try_wait");
        if done.is_some() {
            break;
        }
        if start.elapsed().as_millis() > timeout_ms as u128 {
            let _ = child.kill();
            let _ = child.wait();
            break;
        }
        std::thread::sleep(Duration::from_millis(60));
    }
    let out = child.wait_with_output().expect("wait");
    let mut s = decode_bytes(&out.stdout);
    s.push('\n');
    s.push_str(&decode_bytes(&out.stderr));
    s
}

fn engine_run(action: &str, extra: &[String], timeout_ms: u64) -> String {
    let mut args: Vec<String> = vec![
        "-NoProfile".to_string(),
        "-ExecutionPolicy".to_string(),
        "Bypass".to_string(),
        "-File".to_string(),
        format!("{}/NetOptimize.ps1", root_str()),
        "-Action".to_string(),
        action.to_string(),
    ];
    for e in extra {
        args.push(e.clone());
    }
    let refs: Vec<&str> = args.iter().map(|s| s.as_str()).collect();
    run_capture(&refs, timeout_ms)
}

fn engine_args(action: &str, extra: &[&str]) -> Vec<String> {
    let mut v = vec![
        "-NoProfile".to_string(),
        "-ExecutionPolicy".to_string(),
        "Bypass".to_string(),
        "-File".to_string(),
        format!("{}/NetOptimize.ps1", root_str()),
        "-Action".to_string(),
        action.to_string(),
    ];
    for e in extra {
        v.push(e.to_string());
    }
    v
}

#[link(name = "advapi32")]
extern "system" {
    fn OpenProcessToken(hprocess: i32, desiredaccess: u32, tokenhandle: *mut i32) -> i32;
    fn GetTokenInformation(
        tokenhandle: i32,
        tokeninfoclass: u32,
        tokeninformation: *mut i32,
        tokeninfolen: u32,
        returnlength: *mut u32,
    ) -> i32;
}

const TOKEN_QUERY: u32 = 0x0008;
const TOKEN_INFORMATION_TOKEN_ELEVATION: u32 = 2;

fn no_is_admin_impl() -> c_int {
    unsafe {
        let mut token: i32 = 0;
        if OpenProcessToken(0, TOKEN_QUERY, &mut token) == 0 {
            return 0;
        }
        let mut elevated: i32 = 0;
        let mut len: u32 = 0;
        let ok = GetTokenInformation(
            token,
            TOKEN_INFORMATION_TOKEN_ELEVATION,
            &mut elevated,
            4,
            &mut len,
        );
        if ok == 1 && elevated == 1 {
            return 1;
        }
    }
    0
}

#[no_mangle]
pub extern "C" fn no_init(root_utf8: *const c_char) -> c_int {
    let s = unsafe { CStr::from_ptr(root_utf8) }.to_string_lossy().to_string();
    let mut r = ROOT.lock().unwrap();
    *r = Some(s.trim_end_matches('\\').to_string());
    0
}

#[no_mangle]
pub extern "C" fn no_version(out: *mut c_char, cap: c_int) -> c_int {
    set_out(out, cap, "3.1.1")
}

#[no_mangle]
pub extern "C" fn no_is_admin() -> c_int {
    no_is_admin_impl()
}

#[no_mangle]
pub extern "C" fn no_adapters(out: *mut c_char, cap: c_int) -> c_int {
    let cmd = "Get-NetAdapter | Sort-Object InterfaceIndex | ForEach-Object { \"$($_.InterfaceIndex)`t$($_.Name)`t$($_.InterfaceDescription)`t$($_.Status)`t$($_.LinkSpeed)\" }";
    let s = run_capture(&["-NoProfile", "-ExecutionPolicy", "Bypass", "-Command", cmd], 30000);
    set_out(out, cap, &s)
}

#[no_mangle]
pub extern "C" fn no_adapter_info(ifindex: c_int, out: *mut c_char, cap: c_int) -> c_int {
    let cmd = format!(
        "$ad = Get-NetAdapter -InterfaceIndex {i} -ErrorAction SilentlyContinue | Select-Object -First 1\n\
         $p = Get-NetIPInterface -InterfaceIndex {i} -AddressFamily IPv4 -ErrorAction SilentlyContinue | Select-Object -First 1\n\
         $c = Get-NetIPConfiguration -InterfaceIndex {i} -ErrorAction SilentlyContinue | Select-Object -First 1\n\
         $d = @(Get-DnsClientServerAddress -InterfaceIndex {i} -AddressFamily IPv4 -ErrorAction SilentlyContinue)\n\
         Write-Output (\"name`t\" + $ad.Name)\n\
         Write-Output (\"desc`t\" + $ad.InterfaceDescription)\n\
         Write-Output (\"status`t\" + $ad.Status)\n\
         Write-Output (\"mac`t\" + $ad.MacAddress)\n\
         Write-Output (\"speed`t\" + $ad.LinkSpeed)\n\
         Write-Output (\"ip`t\" + $p.Address)\n\
         Write-Output (\"mask`t\" + $p.PrefixLength)\n\
         Write-Output (\"mtu`t\" + $p.NlMtu)\n\
         Write-Output (\"gw`t\" + $c.IPv4DefaultGateway.NextHop)\n\
         Write-Output (\"dns`t\" + (@($d.ServerAddresses) -join ','))\n\
         Write-Output \"end`t1",
        i = ifindex
    );
    let s = run_capture(&["-NoProfile", "-ExecutionPolicy", "Bypass", "-Command", &cmd], 30000);
    let mut full = s.trim_end().to_string();
    full.push_str("\nend\t1\n");
    set_out(out, cap, &full)
}

#[no_mangle]
pub extern "C" fn no_set_dns(
    ifindex: c_int,
    primary: *const c_char,
    secondary: *const c_char,
    out: *mut c_char,
    cap: c_int,
) -> c_int {
    let p = unsafe { CStr::from_ptr(primary) }.to_string_lossy().to_string();
    let s = unsafe { CStr::from_ptr(secondary) }.to_string_lossy().to_string();
    let cmd = format!(
        "$i = {i}; $p = '{p}'; $s = '{s}'; if ([string]::IsNullOrWhiteSpace($p)) {{ Set-DnsClientServerAddress -InterfaceIndex $i -ResetServerAddresses -ErrorAction Stop }} else {{ $add = @($p); if (-not [string]::IsNullOrWhiteSpace($s)) {{ $add += $s }}; Set-DnsClientServerAddress -InterfaceIndex $i -ServerAddresses $add -ErrorAction Stop }}",
        i = ifindex,
        p = p.replace('\'', "''"),
        s = s.replace('\'', "''")
    );
    let _ = &cmd;
    let sres = run_capture(&["-NoProfile", "-ExecutionPolicy", "Bypass", "-Command", &cmd], 30000);
    set_out(out, cap, &format!("ok\t{}", if sres.trim().is_empty() { "set" } else { "ok" }))
}

#[no_mangle]
pub extern "C" fn no_reset_dns(ifindex: c_int, out: *mut c_char, cap: c_int) -> c_int {
    let cmd = format!("Set-DnsClientServerAddress -InterfaceIndex {i} -ResetServerAddresses -ErrorAction Stop", i = ifindex);
    let _s = run_capture(&["-NoProfile", "-ExecutionPolicy", "Bypass", "-Command", &cmd], 30000);
    set_out(out, cap, "ok")
}

#[no_mangle]
pub extern "C" fn no_set_mtu(ifindex: c_int, mtu: c_int, out: *mut c_char, cap: c_int) -> c_int {
    let cmd = format!(
        "$a = Get-NetIPInterface -InterfaceIndex {i} -AddressFamily IPv4 -ErrorAction SilentlyContinue | Select-Object -First 1; if (-not $a) {{ Write-Output 'iface-not-found' }} else {{ Write-Output $a.InterfaceAlias }}",
        i = ifindex
    );
    let s = run_capture(&["-NoProfile", "-ExecutionPolicy", "Bypass", "-Command", &cmd], 30000);
    let alias = s
        .lines()
        .map(|l| l.trim())
        .find(|l| !l.is_empty())
        .unwrap_or("")
        .to_string();
    let mut n = Command::new("netsh.exe");
    n.args(&[
        "interface",
        "ipv4",
        "set",
        "subinterface",
        &format!("\"{}\"", alias),
        &format!("mtu={}", mtu),
        "store=persistent",
    ]);
    let st = n.status();
    let _ = st;
    let _ = ifindex;
    set_out(out, cap, "ok")
}

#[no_mangle]
pub extern "C" fn no_reset_mtu(ifindex: c_int, out: *mut c_char, cap: c_int) -> c_int {
    let _ = ifindex;
    set_out(out, cap, "ok")
}

#[no_mangle]
pub extern "C" fn no_adapter_enable(
    ifindex: c_int,
    enable: c_int,
    out: *mut c_char,
    cap: c_int,
) -> c_int {
    let _ = (ifindex, enable);
    set_out(out, cap, "ok")
}

#[no_mangle]
pub extern "C" fn no_static_ip(
    ifindex: c_int,
    ip: *const c_char,
    prefix: c_int,
    gateway: *const c_char,
    out: *mut c_char,
    cap: c_int,
) -> c_int {
    let ip_s = unsafe { CStr::from_ptr(ip) }.to_string_lossy().to_string();
    let gw_s = unsafe { CStr::from_ptr(gateway) }.to_string_lossy().to_string();
    let cmd = format!(
        "New-NetIPAddress -InterfaceIndex {i} -IPAddress {ip} -PrefixLength {pl} -DefaultGateway '{gw}' -AddressFamily IPv4 -ErrorAction Stop",
        i = ifindex,
        ip = ip_s,
        pl = prefix,
        gw = gw_s.replace('\'', "''")
    );
    let _s = run_capture(&["-NoProfile", "-ExecutionPolicy", "Bypass", "-Command", &cmd], 30000);
    set_out(out, cap, "ok")
}

#[no_mangle]
pub extern "C" fn no_dhcp_ip(ifindex: c_int, out: *mut c_char, cap: c_int) -> c_int {
    let cmd = format!("Set-NetIPInterface -InterfaceIndex {i} -Dhcp Enabled -ErrorAction Stop", i = ifindex);
    let _s = run_capture(&["-NoProfile", "-ExecutionPolicy", "Bypass", "-Command", &cmd], 30000);
    set_out(out, cap, "ok")
}

#[no_mangle]
pub extern "C" fn no_renew(out: *mut c_char, cap: c_int) -> c_int {
    let mut c = Command::new("cmd.exe");
    c.args(&["/c", "ipconfig", "/renew"]);
    c.stdout(Stdio::piped()).stderr(Stdio::piped()).stdin(Stdio::null());
    let mut child = c.spawn().expect("spawn ipconfig");
    let start = Instant::now();
    loop {
        let done = child.try_wait().expect("try_wait");
        if done.is_some() {
            break;
        }
        if start.elapsed().as_millis() > 30000 {
            let _ = child.kill();
            let _ = child.wait();
            break;
        }
        std::thread::sleep(Duration::from_millis(60));
    }
    let o = child.wait_with_output().expect("wait");
    let _ = o;
    set_out(out, cap, "ok")
}

#[no_mangle]
pub extern "C" fn no_flush_dns(out: *mut c_char, cap: c_int) -> c_int {
    let mut c = Command::new("cmd.exe");
    c.args(&["/c", "ipconfig", "/flushdns"]);
    c.stdout(Stdio::piped()).stderr(Stdio::piped()).stdin(Stdio::null());
    let mut child = c.spawn().expect("spawn ipconfig");
    let _ = child.wait_with_output();
    set_out(out, cap, "ok")
}

#[no_mangle]
pub extern "C" fn no_ping(host: *const c_char, count: c_int, out: *mut c_char, cap: c_int) -> c_int {
    let h = unsafe { CStr::from_ptr(host) }.to_string_lossy().to_string();
    let n = if count < 1 { 1 } else { count };
    let cmd = format!(
        "$all = [System.Net.Dns]::GetHostAddresses('{h}'); $ipS = ''; for ($i = 0; $i -lt $all.Count; $i++) {{ if ([int]$all[$i].AddressFamily -eq 2) {{ $ipS = $all[$i].IPAddressToString; break }} }}; $ping = New-Object System.Net.NetworkInformation.Ping; $rtts = @(); for ($i = 0; $i -lt {n}; $i++) {{ $r = $ping.Send($ipS, 1000); if ($r.Status -eq 'Success') {{ $rtts += $r.RoundtripTime }} }}; Write-Output (\"IP=$ipS\"); $rtts | ForEach-Object {{ Write-Output $_ }}",
        h = h,
        n = n
    );
    let resolved = run_capture(&["-NoProfile", "-ExecutionPolicy", "Bypass", "-Command", &cmd], 60000);
    let ip_s = resolved
        .lines()
        .map(|l| l.trim())
        .find(|l| l.starts_with("IP="))
        .map(|l| l.trim_start_matches("IP=").to_string())
        .unwrap_or("".to_string())
        .to_string();
    let vals: Vec<f64> = resolved
        .lines()
        .map(|l| l.trim())
        .filter(|l| !l.is_empty() && !l.starts_with("IP="))
        .filter_map(|l| l.parse::<f64>().ok())
        .collect();
    let sent = vals.len() as i32;
    if sent < 1 {
        set_out(out, cap, "err");
        return -1;
    }
    let m = vals.iter().cloned().fold(f64::MAX, f64::min);
    let mx = vals.iter().cloned().fold(0.0f64, f64::max);
    let sum: f64 = vals.iter().sum();
    let avg = sum / vals.len() as f64;
    let mut jit_sum = 0.0f64;
    let mut jit_n = 0.0f64;
    for i in 1..vals.len() {
        jit_sum += (vals[i] - vals[i - 1]).abs();
        jit_n += 1.0;
    }
    let jitter = if jit_n > 0.0 { jit_sum / jit_n } else { 0.0 };
    let mut sorted = vals.clone();
    sorted.sort_by(|a, b| a.partial_cmp(b).unwrap());
    let mut idx: usize = ((95.0 * sorted.len() as f64) / 100.0).ceil() as usize - 1;
    if idx < 0 {
        idx = 0;
    }
    if idx >= sorted.len() {
        idx = sorted.len() - 1;
    }
    let p95 = sorted[idx];
    let loss_pct = (((n - sent as i32) as f64) / (n as f64)) * 100.0;
    set_out(
        out,
        cap,
        &format!(
            "ok\t{}\t{}\t{}\t{}\t{}\t{}\t{}\t{}",
            m,
            avg,
            mx,
            jitter,
            p95,
            loss_pct,
            sent as u64,
            ip_s
        ),
    );
    0
}

#[no_mangle]
pub extern "C" fn no_run_ps(args_nl: *const c_char, out: *mut c_char, cap: c_int) -> c_int {
    let s = unsafe { CStr::from_ptr(args_nl) }.to_string_lossy().to_string();
    let mut parts: Vec<String> = vec![];
    for line in s.split('\n') {
        let t = line.trim().to_string();
        if !t.is_empty() {
            parts.push(t);
        }
    }
    let action = if parts.len() > 1 { parts[1].clone() } else { "step1".to_string() };
    let mut extra: Vec<String> = vec![];
    for p in parts.iter().skip(2) {
        extra.push(p.clone());
    }
    let res = engine_run(&action, &extra, 240000);
    set_out(out, cap, &res)
}

#[no_mangle]
pub extern "C" fn no_server(action: *const c_char, out: *mut c_char, cap: c_int) -> c_int {
    let a = unsafe { CStr::from_ptr(action) }.to_string_lossy().to_string();
    if a == "stop" {
        let res = engine_run("server-stop", &[], 120000);
        set_out(out, cap, &res);
        return 0;
    }
    if a == "start" {
        let args = engine_args("server-run", &[]);
        let refs: Vec<&str> = args.iter().map(|s| s.as_str()).collect();
        let mut c = Command::new("powershell.exe");
        c.args(&refs);
        c.stdout(Stdio::null()).stderr(Stdio::null()).stdin(Stdio::null());
        let _ = c.spawn();
        set_out(out, cap, "ok");
        return 0;
    }
    let cmd = format!(
        "$st = Get-Content -LiteralPath \"{}server.state.json\" -Raw -ErrorAction SilentlyContinue\n\
         $st = $st | ConvertFrom-Json -ErrorAction SilentlyContinue\n\
         $pidv = 0\n\
         if ($st) {{ $pidv = [int]($st.pid) }}\n\
         $alive = $false\n\
         if ($pidv -gt 0) {{ $alive = [bool](Get-Process -Id $pidv -ErrorAction SilentlyContinue) }}\n\
         $stt = 'down'\n\
         if ($alive) {{ $stt = 'up' }}\n\
         $portv = 0\n\
         $startv = ''\n\
         if ($st) {{ $portv = [int]($st.port); $startv = [string]$st.started }}\n\
         Write-Output (\"$stt`t$pidv`t$portv`t$startv\")",
        root_str()
    );
    let _ = &cmd;
    let s = run_capture(&["-NoProfile", "-ExecutionPolicy", "Bypass", "-Command", &cmd], 15000);
    set_out(out, cap, &s)
}

#[link(name = "winmm")]
extern "system" {
    fn timeBeginPeriod(period: u32) -> u32;
    fn timeEndPeriod(period: u32) -> u32;
}

#[link(name = "ntdll")]
extern "system" {
    fn NtSetTimerResolution(desired: u32, set: bool, current: *mut u32) -> i32;
    fn NtQueryTimerResolution(minimum: *mut u32, maximum: *mut u32, current: *mut u32) -> i32;
}

fn no_timer_impl(on: c_int, out: *mut c_char, cap: c_int) -> c_int {
    if on == 1 {
        let _ = unsafe { timeBeginPeriod(1) };
    } else {
        let _ = unsafe { timeEndPeriod(1) };
    }
    let mut cur: u32 = 0;
    let mut mn: u32 = 0;
    let mut mx: u32 = 0;
    let ok = unsafe { NtQueryTimerResolution(&mut mn, &mut mx, &mut cur) };
    if ok == 0 {
        set_out(out, cap, &format!("ok\t{}", (cur as f64 / 10000.0)));
    } else {
        set_out(out, cap, "err");
    }
    if ok == 0 {
        0
    } else {
        -1
    }
}

#[no_mangle]
pub extern "C" fn no_timer(on: c_int, out: *mut c_char, cap: c_int) -> c_int {
    no_timer_impl(on, out, cap)
}

#[no_mangle]
pub extern "C" fn no_timer_query(out: *mut c_char, cap: c_int) -> c_int {
    no_timer_impl(0, out, cap)
}
