// NetOptimize GUI - v3.1.1 (C++ / Win32 + Rust core)
#include <windows.h>
#include <commctrl.h>
#include <winuser.h>
#include <shlwapi.h>
#include <string>
#include <vector>
#include <queue>
#include <mutex>
#include <condition_variable>
#include <thread>
#include <stdio.h>

#include "core.h"

#define WM_NETOPT_RESULT (WM_APP + 0x500)

#define IDC_STATIC_ADMIN   -65001
#define IDC_ADAPTERS        -65010
#define IDC_BTN_INFO        -65020
#define IDC_STATIC_INFO     -65021
#define IDC_EDIT_DNS1       -65030
#define IDC_EDIT_DNS2       -65031
#define IDC_BTN_SETDNS      -65040
#define IDC_BTN_RESETDNS    -65041
#define IDC_BTN_RENEW       -65050
#define IDC_EDIT_MTU        -65060
#define IDC_BTN_SETMTU      -65070
#define IDC_BTN_RESETMTU    -65071
#define IDC_BTN_ADM_ENABLE  -65080
#define IDC_EDIT_HOST       -65090
#define IDC_BTN_PING        -65091
#define IDC_STATIC_PING     -65092
#define IDC_BTN_RATE        -65095
#define IDC_BTN_APPLY       -65096
#define IDC_BTN_RESTORE     -65097
#define IDC_BTN_FINETUNE    -65098
#define IDC_BTN_TIMER       -65099
#define IDC_BTN_SERVER      -65100
#define IDC_BTN_LANG        -65101
#define IDC_EDIT_LOG        -65110

// ---------------- C ABI typedefs ----------------
typedef int (*T_no_init)(const char*);
typedef int (*T_no_version)(char*, int);
typedef int (*T_no_is_admin)(char*, int);
typedef int (*T_no_adapters)(char*, int);
typedef int (*T_no_adapter_info)(int, char*, int);
typedef int (*T_no_set_dns)(int, const char*, const char*, char*, int);
typedef int (*T_no_reset_dns)(int, char*, int);
typedef int (*T_no_set_mtu)(int, int, char*, int);
typedef int (*T_no_reset_mtu)(int, int, char*, int);
typedef int (*T_no_adapter_enable)(int, int, char*, int);
typedef int (*T_no_static_ip)(int, const char*, int, const char*, char*, int);
typedef int (*T_no_dhcp_ip)(int, char*, int);
typedef int (*T_no_renew)(char*, int);
typedef int (*T_no_flush_dns)(char*, int);
typedef int (*T_no_ping)(const char*, int, char*, int);
typedef int (*T_no_run_ps)(const char*, char*, int);
typedef int (*T_no_server)(const char*, char*, int);
typedef int (*T_no_timer)(int, char*, int);
typedef int (*T_no_timer_query)(char*, int);

static T_no_init        fn_no_init;
static T_no_version     fn_no_version;
static T_no_is_admin    fn_no_is_admin;
static T_no_adapters    fn_no_adapters;
static T_no_adapter_info fn_no_adapter_info;
static T_no_set_dns     fn_no_set_dns;
static T_no_reset_dns   fn_no_reset_dns;
static T_no_set_mtu     fn_no_set_mtu;
static T_no_reset_mtu   fn_no_reset_mtu;
static T_no_adapter_enable fn_no_adapter_enable;
static T_no_static_ip   fn_no_static_ip;
static T_no_dhcp_ip     fn_no_dhcp_ip;
static T_no_renew       fn_no_renew;
static T_no_flush_dns   fn_no_flush_dns;
static T_no_ping        fn_no_ping;
static T_no_run_ps      fn_no_run_ps;
static T_no_server      fn_no_server;
static T_no_timer       fn_no_timer;
static T_no_timer_query fn_no_timer_query;

static bool g_coreReady = false;
static char g_coreErr[1024];
static HMODULE g_hDll = nullptr;

static void* CoreSym(const char* name) {
    return (void*)GetProcAddress(g_hDll, (LPCSTR)name);
}
static bool LoadCore() {
    g_hDll = LoadLibraryW(L"netopt_core.dll");
    if (!g_hDll) { g_coreReady = false; return false; }
    fn_no_init        = (T_no_init)CoreSym("no_init");
    fn_no_version     = (T_no_version)CoreSym("no_version");
    fn_no_is_admin    = (T_no_is_admin)CoreSym("no_is_admin");
    fn_no_adapters    = (T_no_adapters)CoreSym("no_adapters");
    fn_no_adapter_info = (T_no_adapter_info)CoreSym("no_adapter_info");
    fn_no_set_dns     = (T_no_set_dns)CoreSym("no_set_dns");
    fn_no_reset_dns   = (T_no_reset_dns)CoreSym("no_reset_dns");
    fn_no_set_mtu     = (T_no_set_mtu)CoreSym("no_set_mtu");
    fn_no_reset_mtu   = (T_no_reset_mtu)CoreSym("no_reset_mtu");
    fn_no_adapter_enable = (T_no_adapter_enable)CoreSym("no_adapter_enable");
    fn_no_static_ip   = (T_no_static_ip)CoreSym("no_static_ip");
    fn_no_dhcp_ip     = (T_no_dhcp_ip)CoreSym("no_dhcp_ip");
    fn_no_renew       = (T_no_renew)CoreSym("no_renew");
    fn_no_flush_dns   = (T_no_flush_dns)CoreSym("no_flush_dns");
    fn_no_ping        = (T_no_ping)CoreSym("no_ping");
    fn_no_run_ps      = (T_no_run_ps)CoreSym("no_run_ps");
    fn_no_server      = (T_no_server)CoreSym("no_server");
    fn_no_timer       = (T_no_timer)CoreSym("no_timer");
    fn_no_timer_query = (T_no_timer_query)CoreSym("no_timer_query");
    g_coreReady = true;
    return true;
}

// ---------------- worker ----------------
enum JobType { J_ADAPTERS, J_INFO, J_PING, J_SERVER, J_TIMER, J_RUN };
struct Job { int type; int ifindex; int mtu; int enable; int on; int count; std::string arg; };
struct Result { int type; std::string text; };

static std::queue<Job> g_jobs;
static std::queue<Result> g_results;
static std::mutex g_qm;
static std::condition_variable g_qv;
static bool g_stopFlag = false;
static std::thread g_worker;

static void PostResult(int type, const std::string& text) {
    std::lock_guard<std::mutex> lk(g_qm);
    g_results.push(Result{type, text});
}
static bool WaitResult(int type, std::string& out) {
    std::unique_lock<std::mutex> lk(g_qm);
    while (g_results.empty()) {
        if (g_stopFlag) return false;
        g_qv.wait(lk);
    }
    if (!g_results.empty()) {
        Result r = g_results.front();
        g_results.pop();
        if (r.type == type) { out = r.text; return true; }
        return false;
    }
    return false;
}
static void ExecJob(const Job& j) {
    char buf[8192];
    std::string text;
    switch (j.type) {
    case J_ADAPTERS: fn_no_adapters(buf, sizeof(buf)); text = buf; break;
    case J_INFO:     fn_no_adapter_info(j.ifindex, buf, sizeof(buf)); text = buf; break;
    case J_PING:      fn_no_ping(j.arg.c_str(), j.count, buf, sizeof(buf)); text = buf; break;
    case J_SERVER:   fn_no_server(j.arg.c_str(), buf, sizeof(buf)); text = buf; break;
    case J_TIMER:    fn_no_timer(j.on, buf, sizeof(buf)); text = buf; break;
    case J_RUN:       fn_no_run_ps(j.arg.c_str(), buf, sizeof(buf)); text = buf; break;
    default: text = "unknown"; break;
    }
    PostResult(j.type, text);
}
static void WorkerMain() {
    while (true) {
        std::unique_lock<std::mutex> lk(g_qm);
        g_qv.wait(lk, [] { return g_stopFlag || !g_jobs.empty(); });
        if (g_stopFlag && g_jobs.empty()) break;
        if (g_jobs.empty()) continue;
        Job j = g_jobs.front();
        g_jobs.pop();
        lk.unlock();
        ExecJob(j);
    }
}

// ---------------- helpers ----------------
static std::string WideToUtf8(const wchar_t* s) {
    if (!s) return std::string();
    int n = WideCharToMultiByte(CP_UTF8, 0, s, -1, nullptr, 0, nullptr, nullptr);
    if (n <= 0) return std::string();
    std::string r(n, 0);
    WideCharToMultiByte(CP_UTF8, 0, s, -1, &r[0], n, nullptr, nullptr);
    r.resize(n - 1);
    return r;
}
static std::wstring Utf8ToWide(const std::string& s) {
    if (s.empty()) return std::wstring();
    int n = MultiByteToWideChar(CP_UTF8, 0, s.c_str(), -1, nullptr, 0);
    std::wstring r(n, 0);
    MultiByteToWideChar(CP_UTF8, 0, s.c_str(), -1, &r[0], n);
    r.resize(n - 1);
    return r;
}
static void SetTextUtf8(HWND h, const std::string& s) {
    wchar_t buf[6144];
    swprintf(buf, 6144, L"%ls", Utf8ToWide(s).c_str());
    SetWindowTextW(h, buf);
}
struct WndState { HWND hTab; HWND hEditLog; int currentPage; };
static WndState g_ws;
static void AddLog(const std::string& line) {
    if (!g_ws.hEditLog) return;
    wchar_t buf[4096];
    swprintf(buf, 4096, L"%ls", Utf8ToWide(line).c_str());
    SendMessageW(g_ws.hEditLog, EM_REPLACESEL, FALSE, (LPARAM)buf);
}

// ---------------- window ----------------
static const wchar_t* g_uwmResult = nullptr;
static HWND g_hWnd = nullptr;
static HINSTANCE g_hInst = nullptr;

static LRESULT CALLBACK WndProc(HWND h, UINT msg, WPARAM w, LPARAM l) {
    switch (msg) {
    case WM_CREATE: {
        g_hWnd = h;
        g_ws.hTab = (HWND)l;
        g_ws.hEditLog = CreateWindowExW(0, L"EDIT", L"", ES_MULTILINE | ES_AUTOVSCROLL | ES_WANTRETURN,
            10, 360, 900, 200, h, (HMENU)IDC_EDIT_LOG, g_hInst, nullptr);
        return 0;
    }
    case WM_SIZE: { return 0; }
    case WM_COMMAND: { return 0; }
    case WM_NOTIFY: { return 0; }
    case WM_DESTROY: {
        g_stopFlag = true;
        { std::unique_lock<std::mutex> lk(g_qm); g_qv.notify_all(); }
        if (g_worker.joinable()) g_worker.join();
        PostQuitMessage(0);
        return 0;
    }
    default: return DefWindowProcW(h, msg, w, l);
    }
}

// ---------------- selftest ----------------
static int SelfTest() {
    if (!LoadCore()) {
        FILE* f = fopen("selftest.txt", "w");
        if (f) { fputs("core-load-failed\n", f); fclose(f); }
        return 1;
    }
    char buf[8192];
    std::string out;
    fn_no_version(buf, sizeof(buf));
    out += "version=" + std::string(buf) + "\n";
    fn_no_is_admin(buf, sizeof(buf));
    out += "admin=" + std::string(buf) + "\n";
    fn_no_adapters(buf, sizeof(buf));
    out += "adapters=" + std::string(buf) + "\n";
    fn_no_ping("1.1.1.1", 3, buf, sizeof(buf));
    out += "ping=" + std::string(buf) + "\n";
    fn_no_server("status", buf, sizeof(buf));
    out += "server=" + std::string(buf) + "\n";
    FILE* f = fopen("selftest.txt", "w");
    if (f) { fputs(out.c_str(), f); fclose(f); }
    return 0;
}

// ---------------- entry ----------------
int WINAPI WinMain(HINSTANCE hInst, HINSTANCE, LPSTR lpCmdLine, int nCmdShow) {
    bool selftest = false;
    if (lpCmdLine && strstr(lpCmdLine, "--selftest")) {
        selftest = true;
    }
    if (selftest) {
        if (!LoadCore()) {
            FILE* f = fopen("selftest.txt", "w");
            if (f) { fputs("core-load-failed\n", f); fclose(f); }
            return 1;
        }
        return SelfTest();
    }
    const wchar_t CLASS_NAME[] = L"NetOptimizeGUI";
    g_hInst = hInst;
    WNDCLASSW wc;
    memset(&wc, 0, sizeof(wc));
    wc.lpfnWndProc = (WNDPROC)(LONG_PTR)WndProc;
    wc.hInstance = hInst;
    wc.lpszClassName = CLASS_NAME;
    wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    RegisterClassW(&wc);
    HWND hWnd = CreateWindowExW(0, CLASS_NAME, L"NetOptimize GUI v3.1.1", WS_OVERLAPPEDWINDOW,
        CW_USEDEFAULT, CW_USEDEFAULT, 1000, 700, nullptr, nullptr, hInst, nullptr);
    if (!hWnd) return 1;
    ShowWindow(hWnd, nCmdShow);
    UpdateWindow(hWnd);
    MSG msg;
    while (GetMessageW(&msg, nullptr, 0, 0)) {
        TranslateMessage(&msg);
        DispatchMessageW(&msg);
    }
    return (int)msg.wParam;
}

// ---------------- console entry ----------------
int WINAPI wmain(int argc, wchar_t** argv) {
    if (argc > 1 && (wcsncmp(argv[1], L"--selftest", 10) == 0)) {
        if (!LoadCore()) {
            FILE* f = fopen("selftest.txt", "w");
            if (f) { fputs("core-load-failed\n", f); fclose(f); }
            return 1;
        }
        return SelfTest();
    }
    return WinMain(GetModuleHandleW(nullptr), nullptr, (LPSTR)nullptr, SW_SHOW);
}
