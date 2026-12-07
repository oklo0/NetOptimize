// NetOptimize GUI 3.1.1 - modern Win32 front-end for netopt_core.dll (Rust).
// Everything except text inputs and output panes is custom drawn with GDI+.
#define UNICODE
#define _UNICODE
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <windowsx.h>
#include <commctrl.h>
#include <shellapi.h>
#include <algorithm>
using std::min;
using std::max;
#include <objidl.h>
#include <propidl.h>
#include <gdiplus.h>
using namespace Gdiplus;
#include <string>
#include <vector>
#include <queue>
#include <mutex>
#include <condition_variable>
#include <thread>
#include <sstream>
#include <cstdlib>
#include <cstdio>
#include <cctype>
#include <cwchar>

#ifndef WM_NETOPT_RESULT
#define WM_NETOPT_RESULT (WM_APP + 1)
#endif

// ---------------------------------------------------------------- ids
enum BtnId {
    B_REFRESH = 1, B_DETAILS, B_RENEW, B_FLUSH,
    B_SETDNS, B_RESETDNS,
    B_SETMTU, B_RESETMTU, B_ENABLE, B_DISABLE,
    B_PING, B_HOST1, B_HOST2, B_HOST3,
    B_RATE, B_NETTEST,
    B_OPTIMIZE, B_FINETUNE, B_GAME, B_RESTORE,
    B_TIMER_ON, B_TIMER_OFF, B_TIMER_Q,
    B_SRV_START, B_SRV_STOP, B_SRV_STATUS,
    B_LOG_COPY, B_LOG_CLEAR,
    B_LANG_RU, B_LANG_EN
};
enum EditId { E_DNS1 = 900, E_DNS2, E_MTU, E_HOST, E_INFO, E_TEST, E_OPT, E_LOG };

// ---------------------------------------------------------------- core ABI
typedef int (*T_no_init)(const char*);
typedef int (*T_no_version)(char*, int);
typedef int (*T_no_is_admin)(void);
typedef int (*T_no_adapters)(char*, int);
typedef int (*T_no_adapter_info)(int, char*, int);
typedef int (*T_no_set_dns)(int, const char*, const char*, char*, int);
typedef int (*T_no_reset_dns)(int, char*, int);
typedef int (*T_no_set_mtu)(int, int, char*, int);
typedef int (*T_no_reset_mtu)(int, char*, int);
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

static T_no_init fn_no_init = nullptr;
static T_no_version fn_no_version = nullptr;
static T_no_is_admin fn_no_is_admin = nullptr;
static T_no_adapters fn_no_adapters = nullptr;
static T_no_adapter_info fn_no_adapter_info = nullptr;
static T_no_set_dns fn_no_set_dns = nullptr;
static T_no_reset_dns fn_no_reset_dns = nullptr;
static T_no_set_mtu fn_no_set_mtu = nullptr;
static T_no_reset_mtu fn_no_reset_mtu = nullptr;
static T_no_adapter_enable fn_no_adapter_enable = nullptr;
static T_no_static_ip fn_no_static_ip = nullptr;
static T_no_dhcp_ip fn_no_dhcp_ip = nullptr;
static T_no_renew fn_no_renew = nullptr;
static T_no_flush_dns fn_no_flush_dns = nullptr;
static T_no_ping fn_no_ping = nullptr;
static T_no_run_ps fn_no_run_ps = nullptr;
static T_no_server fn_no_server = nullptr;
static T_no_timer fn_no_timer = nullptr;
static T_no_timer_query fn_no_timer_query = nullptr;

static HMODULE g_hDll = nullptr;
static bool g_coreReady = false;

static void* Sym(const char* name) { return g_hDll ? (void*)GetProcAddress(g_hDll, name) : nullptr; }

static bool LoadCore() {
    if (g_coreReady) return true;
    g_hDll = LoadLibraryW(L"netopt_core.dll");
    if (!g_hDll) {
        // Fall back to the folder of the running exe: the DLL lives next to the
        // executable, so this also works when the current directory differs
        // (for example `NetOptimize-GUI.exe --selftest` started from the repo root).
        wchar_t exePath[MAX_PATH] = { 0 };
        DWORD n = GetModuleFileNameW(nullptr, exePath, MAX_PATH);
        if (n > 0 && n < MAX_PATH) {
            std::wstring p(exePath, n);
            size_t cut = p.find_last_of(L"\\/");
            if (cut != std::wstring::npos) {
                p = p.substr(0, cut + 1) + L"netopt_core.dll";
                g_hDll = LoadLibraryW(p.c_str());
            }
        }
    }
    if (!g_hDll) return false;
    fn_no_init = (T_no_init)Sym("no_init");
    fn_no_version = (T_no_version)Sym("no_version");
    fn_no_is_admin = (T_no_is_admin)Sym("no_is_admin");
    fn_no_adapters = (T_no_adapters)Sym("no_adapters");
    fn_no_adapter_info = (T_no_adapter_info)Sym("no_adapter_info");
    fn_no_set_dns = (T_no_set_dns)Sym("no_set_dns");
    fn_no_reset_dns = (T_no_reset_dns)Sym("no_reset_dns");
    fn_no_set_mtu = (T_no_set_mtu)Sym("no_set_mtu");
    fn_no_reset_mtu = (T_no_reset_mtu)Sym("no_reset_mtu");
    fn_no_adapter_enable = (T_no_adapter_enable)Sym("no_adapter_enable");
    fn_no_static_ip = (T_no_static_ip)Sym("no_static_ip");
    fn_no_dhcp_ip = (T_no_dhcp_ip)Sym("no_dhcp_ip");
    fn_no_renew = (T_no_renew)Sym("no_renew");
    fn_no_flush_dns = (T_no_flush_dns)Sym("no_flush_dns");
    fn_no_ping = (T_no_ping)Sym("no_ping");
    fn_no_run_ps = (T_no_run_ps)Sym("no_run_ps");
    fn_no_server = (T_no_server)Sym("no_server");
    fn_no_timer = (T_no_timer)Sym("no_timer");
    fn_no_timer_query = (T_no_timer_query)Sym("no_timer_query");
    g_coreReady = fn_no_init && fn_no_version && fn_no_adapters && fn_no_ping &&
                  fn_no_run_ps && fn_no_server && fn_no_timer && fn_no_is_admin;
    return g_coreReady;
}

// ---------------------------------------------------------------- utf helpers
static std::string WToU8(const std::wstring& ws) {
    if (ws.empty()) return std::string();
    int n = WideCharToMultiByte(CP_UTF8, 0, ws.c_str(), (int)ws.size(), nullptr, 0, nullptr, nullptr);
    std::string out(n, '\0');
    WideCharToMultiByte(CP_UTF8, 0, ws.c_str(), (int)ws.size(), &out[0], n, nullptr, nullptr);
    return out;
}
static std::wstring U8ToW(const std::string& s) {
    if (s.empty()) return std::wstring();
    int n = MultiByteToWideChar(CP_UTF8, 0, s.c_str(), (int)s.size(), nullptr, 0);
    std::wstring out(n, L'\0');
    MultiByteToWideChar(CP_UTF8, 0, s.c_str(), (int)s.size(), &out[0], n);
    return out;
}
static std::string GetTextU8(HWND h) {
    if (!h) return std::string();
    int len = GetWindowTextLengthW(h);
    std::wstring ws(len + 1, L'\0');
    GetWindowTextW(h, &ws[0], len + 1);
    ws.resize(wcslen(ws.c_str()));
    return WToU8(ws);
}

// ---------------------------------------------------------------- jobs
enum JobKind {
    JK_REFRESH, JK_INFO, JK_SETDNS, JK_RESETDNS, JK_RENEW, JK_FLUSH,
    JK_SETMTU, JK_RESETMTU, JK_ENABLE, JK_DISABLE, JK_PING, JK_RATE,
    JK_RUN, JK_TIMER_ON, JK_TIMER_OFF, JK_TIMER_Q, JK_SRV
};
struct Job { JobKind kind = JK_REFRESH; int ifindex = 0; int mtu = 1500; int count = 5; std::string a, b; };
struct JobResult { JobKind kind = JK_REFRESH; int rc = 0; std::string text; };

static std::mutex g_m;
static std::condition_variable g_cv;
static std::queue<Job> g_jobs;
static std::queue<JobResult> g_results;
static bool g_stop = false;
static std::thread g_worker;
static HWND g_hMain = nullptr;

static void PostJob(const Job& j) {
    { std::lock_guard<std::mutex> lk(g_m); g_jobs.push(j); }
    g_cv.notify_one();
}

static JobResult DoJob(const Job& j) {
    JobResult r; r.kind = j.kind; r.rc = -1; r.text = "core not ready";
    if (!g_coreReady) return r;
    char buf[65536]; buf[0] = 0;
    switch (j.kind) {
    case JK_REFRESH:   r.rc = fn_no_adapters(buf, sizeof(buf)); r.text = buf; break;
    case JK_INFO:      r.rc = fn_no_adapter_info(j.ifindex, buf, sizeof(buf)); r.text = buf; break;
    case JK_SETDNS:    r.rc = fn_no_set_dns(j.ifindex, j.a.c_str(), j.b.empty() ? nullptr : j.b.c_str(), buf, sizeof(buf)); r.text = buf; break;
    case JK_RESETDNS:  r.rc = fn_no_reset_dns(j.ifindex, buf, sizeof(buf)); r.text = buf; break;
    case JK_RENEW:     r.rc = fn_no_renew(buf, sizeof(buf)); r.text = buf; break;
    case JK_FLUSH:     r.rc = fn_no_flush_dns(buf, sizeof(buf)); r.text = buf; break;
    case JK_SETMTU:    r.rc = fn_no_set_mtu(j.ifindex, j.mtu, buf, sizeof(buf)); r.text = buf; break;
    case JK_RESETMTU:  r.rc = fn_no_reset_mtu(j.ifindex, buf, sizeof(buf)); r.text = buf; break;
    case JK_ENABLE:    r.rc = fn_no_adapter_enable(j.ifindex, 1, buf, sizeof(buf)); r.text = buf; break;
    case JK_DISABLE:   r.rc = fn_no_adapter_enable(j.ifindex, 0, buf, sizeof(buf)); r.text = buf; break;
    case JK_PING:      r.rc = fn_no_ping(j.a.c_str(), j.count, buf, sizeof(buf)); r.text = buf; break;
    case JK_RATE:      r.rc = fn_no_run_ps("-Action\nrate", buf, sizeof(buf)); r.text = buf; break;
    case JK_RUN:       r.rc = fn_no_run_ps(j.a.c_str(), buf, sizeof(buf)); r.text = buf; break;
    case JK_TIMER_ON:  r.rc = fn_no_timer(1, buf, sizeof(buf)); r.text = buf; break;
    case JK_TIMER_OFF: r.rc = fn_no_timer(0, buf, sizeof(buf)); r.text = buf; break;
    case JK_TIMER_Q:   r.rc = fn_no_timer_query(buf, sizeof(buf)); r.text = buf; break;
    case JK_SRV:       r.rc = fn_no_server(j.a.c_str(), buf, sizeof(buf)); r.text = buf; break;
    }
    if (r.text.empty()) r.text = (r.rc == 0 ? "ok" : "err");
    return r;
}

static void WorkerLoop() {
    for (;;) {
        Job j;
        {
            std::unique_lock<std::mutex> lk(g_m);
            g_cv.wait(lk, [] { return g_stop || !g_jobs.empty(); });
            if (g_stop && g_jobs.empty()) break;
            j = g_jobs.front(); g_jobs.pop();
        }
        JobResult r;
        try { r = DoJob(j); }
        catch (...) { r.kind = j.kind; r.rc = -1; r.text = "worker exception"; }
        { std::lock_guard<std::mutex> lk(g_m); g_results.push(r); }
        if (g_hMain) PostMessageW(g_hMain, WM_NETOPT_RESULT, 0, 0);
    }
}

// ---------------------------------------------------------------- ui entry points
static void UiOnResult(JobKind kind, int rc, const std::string& text);
static void UiLog(const std::string& s);
static void UiStatus(const std::string& s);
static void UiRefreshLayout(HWND h);

// ================================================================ theme
static UINT g_dpi = 96;
static float g_scale = 1.0f;
static int S(int v) { return (int)(v * g_scale + 0.5f); }

#define C_BG      RGB(23,24,30)
#define C_SIDEBAR RGB(17,18,23)
#define C_CARD    RGB(32,34,42)
#define C_CARDHOT RGB(39,42,51)
#define C_FIELD   RGB(43,46,56)
#define C_INPUT   RGB(21,22,28)
#define C_BORDER  RGB(48,52,63)
#define C_TEXT    RGB(236,238,244)
#define C_MUTED   RGB(146,152,168)
#define C_FAINT   RGB(99,105,120)
#define C_ACCENT  RGB(96,134,255)
#define C_ACCENT2 RGB(126,157,255)
#define C_OK      RGB(52,211,153)
#define C_WARN    RGB(250,191,90)
#define C_DANGER  RGB(248,113,113)

static Color GC(COLORREF c, BYTE a = 255) { return Color(a, GetRValue(c), GetGValue(c), GetBValue(c)); }

static Font* g_fH1 = nullptr;
static Font* g_fBody = nullptr;
static Font* g_fSm = nullptr;
static Font* g_fTitle = nullptr;
static Font* g_fBtn = nullptr;
static Font* g_fMono = nullptr;
static Font* g_fBig = nullptr;
static HFONT g_hEditFont = nullptr;
static HFONT g_hMonoFont = nullptr;

static void InitFonts() {
    if (g_fBody) return;
    g_fH1 = new Font(L"Segoe UI", (REAL)S(23), FontStyleRegular, UnitPixel);
    g_fBody = new Font(L"Segoe UI", (REAL)S(15), FontStyleRegular, UnitPixel);
    g_fSm = new Font(L"Segoe UI", (REAL)S(12), FontStyleRegular, UnitPixel);
    g_fTitle = new Font(L"Segoe UI", (REAL)S(15), FontStyleBold, UnitPixel);
    g_fBtn = new Font(L"Segoe UI", (REAL)S(13), FontStyleRegular, UnitPixel);
    g_fMono = new Font(L"Consolas", (REAL)S(13), FontStyleRegular, UnitPixel);
    g_fBig = new Font(L"Segoe UI", (REAL)S(19), FontStyleBold, UnitPixel);
    g_hEditFont = CreateFontW(-S(15), 0, 0, 0, FW_NORMAL, 0, 0, 0, DEFAULT_CHARSET,
                              OUT_TT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY,
                              VARIABLE_PITCH | FF_DONTCARE, L"Segoe UI");
    g_hMonoFont = CreateFontW(-S(14), 0, 0, 0, FW_NORMAL, 0, 0, 0, DEFAULT_CHARSET,
                              OUT_TT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY,
                              FIXED_PITCH | FF_MODERN, L"Consolas");
}

static void FreeFonts() {
    delete g_fH1; delete g_fBody; delete g_fSm; delete g_fTitle;
    delete g_fBtn; delete g_fMono; delete g_fBig;
    g_fH1 = g_fBody = g_fSm = g_fTitle = g_fBtn = g_fMono = g_fBig = nullptr;
    if (g_hEditFont) DeleteObject(g_hEditFont);
    if (g_hMonoFont) DeleteObject(g_hMonoFont);
    g_hEditFont = g_hMonoFont = nullptr;
}

// ---------------------------------------------------------------- drawing helpers
static void RoundPath(GraphicsPath& p, const RECT& r, float rad) {
    float x = (float)r.left, y = (float)r.top;
    float w = (float)(r.right - r.left), h = (float)(r.bottom - r.top);
    float d = rad * 2.0f;
    if (d > w) d = w;
    if (d > h) d = h;
    if (d <= 1.0f) { p.AddRectangle(RectF(x, y, w, h)); return; }
    p.AddArc(x, y, d, d, 180.0f, 90.0f);
    p.AddArc(x + w - d, y, d, d, 270.0f, 90.0f);
    p.AddArc(x + w - d, y + h - d, d, d, 0.0f, 90.0f);
    p.AddArc(x, y + h - d, d, d, 90.0f, 90.0f);
    p.CloseFigure();
}

struct Rc {
    int x = 0, y = 0, w = 0, h = 0;
    RECT r() const { RECT q{ x, y, x + w, y + h }; return q; }
    int right() const { return x + w; }
    int bottom() const { return y + h; }
    bool has(int px, int py) const { return px >= x && px < x + w && py >= y && py < y + h; }
};
static Rc RC(int x, int y, int w, int h) { Rc q; q.x = x; q.y = y; q.w = w; q.h = h; return q; }

static void FillRound(Graphics& g, const RECT& r, float rad, Color c) {
    GraphicsPath p; RoundPath(p, r, rad);
    SolidBrush b(c);
    g.FillPath(&b, &p);
}

static void StrokeRound(Graphics& g, const RECT& r, float rad, Color c, float w = 1.0f) {
    GraphicsPath p; RoundPath(p, r, rad);
    Pen pen(c, w);
    g.DrawPath(&pen, &p);
}

static void FillRoundBorder(Graphics& g, const RECT& r, float rad, Color fill, Color border) {
    GraphicsPath p; RoundPath(p, r, rad);
    SolidBrush b(fill);
    g.FillPath(&b, &p);
    Pen pen(border, 1.0f);
    g.DrawPath(&pen, &p);
}

// align: 0 = left, 1 = center, 2 = right
static void DrawStr(Graphics& g, const std::wstring& s, const RECT& r, Font* f, Color c,
                    int align = 0, bool vcenter = true) {
    if (s.empty() || !f) return;
    StringFormat sf;
    sf.SetAlignment(align == 1 ? StringAlignmentCenter : (align == 2 ? StringAlignmentFar : StringAlignmentNear));
    sf.SetLineAlignment(vcenter ? StringAlignmentCenter : StringAlignmentNear);
    sf.SetTrimming(StringTrimmingEllipsisCharacter);
    sf.SetFormatFlags(StringFormatFlagsNoWrap);
    SolidBrush b(c);
    RectF box((REAL)r.left, (REAL)r.top, (REAL)(r.right - r.left), (REAL)(r.bottom - r.top));
    g.DrawString(s.c_str(), (INT)s.size(), f, box, &sf, &b);
}

static void DrawWrap(Graphics& g, const std::wstring& s, const RECT& r, Font* f, Color c) {
    if (s.empty() || !f) return;
    StringFormat sf;
    sf.SetLineAlignment(StringAlignmentNear);
    sf.SetTrimming(StringTrimmingEllipsisWord);
    sf.SetFormatFlags(StringFormatFlagsNoWrap);
    SolidBrush b(c);
    RectF box((REAL)r.left, (REAL)r.top, (REAL)(r.right - r.left), (REAL)(r.bottom - r.top));
    g.DrawString(s.c_str(), (INT)s.size(), f, box, &sf, &b);
}

static void DrawStr(Graphics& g, const std::wstring& s, const Rc& r, Font* f, Color c,
                    int align = 0, bool vcenter = true) {
    DrawStr(g, s, r.r(), f, c, align, vcenter);
}
static void DrawWrap(Graphics& g, const std::wstring& s, const Rc& r, Font* f, Color c) {
    DrawWrap(g, s, r.r(), f, c);
}

// ---------------------------------------------------------------- ui state
enum Page { PG_CONN = 0, PG_TEST, PG_OPT, PG_LOG, PG_COUNT };
static Page g_page = PG_CONN;

struct Btn { Rc rc; int id = 0; std::wstring label; int style = 1; };
static std::vector<Btn> g_btns;

struct NavItem { Rc rc; Page page; std::wstring label; };
static std::vector<NavItem> g_nav;

struct Adapter { int idx = 0; std::wstring name, desc, status, speed; };
static std::vector<Adapter> g_adapters;
static int g_sel = -1;
static int g_scroll = 0;

static HWND g_eDns1 = nullptr, g_eDns2 = nullptr, g_eMtu = nullptr, g_eHost = nullptr;
static HWND g_eInfo = nullptr, g_eTest = nullptr, g_eOpt = nullptr, g_eLog = nullptr;

static Rc g_side, g_head, g_status, g_body;
static Rc g_cardAdapters, g_cardDns, g_cardMtu, g_cardInfo;
static Rc g_cardPing, g_cardThru, g_cardTest;
static Rc g_cardProfiles, g_cardTimer, g_cardServer, g_cardOpt;
static Rc g_cardLog;
static Rc g_listArea;
static Rc g_fDns1, g_fDns2, g_fMtu, g_fHost;
static Rc g_hostChip[3];

static std::wstring g_statusText = L"Starting up...";
static int g_statusKind = 0;             // 0 neutral, 1 ok, 2 error
static int g_hoverBtn = 0, g_pressedBtn = 0;
static int g_hoverRow = -1, g_hoverNav = -1;
static int g_hoverLang = 0;
static bool g_coreOk = false;
static int g_admin = 0;
static std::wstring g_version = L"3.1.1";
static std::wstring g_srvState = L"down";
static std::wstring g_srvExtra;
static std::wstring g_timerVal = L"-";
static bool g_langRu = true;   // the engine ships Russian by default
// UI label lookup: English / Russian (UTF-8 source) chosen by active language.
static std::wstring L(const char* en, const char* ru) {
    return U8ToW(g_langRu ? ru : en);
}
static bool g_tracking = false;
static int g_focusId = 0;
static HWND g_editFocus = nullptr;

static void UiStatus(const std::wstring& s, int kind) {
    g_statusText = s;
    g_statusKind = kind;
    if (g_hMain) InvalidateRect(g_hMain, nullptr, FALSE);
}
static void UiStatus(const std::string& s) { UiStatus(U8ToW(s), 0); }
static void UiLog(const std::string& s);
static void UiLogW(const std::wstring& s) { UiLog(WToU8(s)); }

static int SelIfIndex() {
    if (g_sel < 0 || g_sel >= (int)g_adapters.size()) return -1;
    return g_adapters[g_sel].idx;
}

static std::string SelNameU8() {
    if (g_sel < 0 || g_sel >= (int)g_adapters.size()) return "adapter";
    return WToU8(g_adapters[g_sel].name);
}

static void PlaceEdit(HWND e, const Rc& f, int padX, int padY) {
    if (!e) return;
    MoveWindow(e, f.x + S(padX), f.y + S(padY), f.w - 2 * S(padX), f.h - 2 * S(padY), TRUE);
}

static void SetEdit(HWND e, const std::wstring& s) {
    if (e) SetWindowTextW(e, s.c_str());
}
static void SetEdit(HWND e, const std::string& s) { SetEdit(e, U8ToW(s)); }

// ================================================================ layout
static void Layout(HWND h) {
    RECT cr; GetClientRect(h, &cr);
    int W = cr.right, H = cr.bottom;
    g_side = RC(0, 0, S(236), H);
    g_head = RC(g_side.right(), 0, W - g_side.right(), S(88));
    g_status = RC(g_side.right(), H - S(40), W - g_side.right(), S(40));
    g_body = RC(g_side.right() + S(26), g_head.h, W - g_side.right() - S(52),
                H - g_head.h - g_status.h - S(8));

    g_nav.clear();
    std::wstring names[PG_COUNT] = {
        L("Connections", "Подключения"),
        L("Tests", "Тесты"),
        L("Optimization", "Оптимизация"),
        L("Activity log", "Журнал") };
    int ny = S(116);
    for (int i = 0; i < PG_COUNT; ++i) {
        NavItem it; it.rc = RC(S(14), ny, S(208), S(46)); it.page = (Page)i; it.label = names[i];
        g_nav.push_back(it);
        ny += S(52);
    }

    g_btns.clear();
    const int gap = S(18);
    const int fam = S(18); // card inner padding

    if (g_page == PG_CONN) {
        int leftW = (g_body.w - gap) * 45 / 100;
        if (leftW < S(400)) leftW = S(400);
        if (leftW > g_body.w - S(300)) leftW = g_body.w - S(300);
        g_cardAdapters = RC(g_body.x, g_body.y, leftW, g_body.h);
        int rx = g_body.x + leftW + gap;
        int rw = g_body.right() - rx;
        g_cardDns = RC(rx, g_body.y, rw, S(172));
        g_cardMtu = RC(rx, g_cardDns.bottom() + gap, rw, S(196));
        g_cardInfo = RC(rx, g_cardMtu.bottom() + gap, rw,
                        g_body.bottom() - (g_cardMtu.bottom() + gap));

        g_listArea = RC(g_cardAdapters.x + S(14), g_cardAdapters.y + S(58),
                        g_cardAdapters.w - S(28), g_cardAdapters.h - S(58) - S(64));

        int fy = g_cardAdapters.bottom() - S(52);
        int fx = g_cardAdapters.x + fam;
        g_btns.push_back({ RC(fx, fy, S(92), S(34)), B_DETAILS, L("Details", "Подробнее"), 1 });
        g_btns.push_back({ RC(fx + S(100), fy, S(118), S(34)), B_RENEW, L("Renew DHCP", "Обновить DHCP"), 2 });
        g_btns.push_back({ RC(fx + S(226), fy, S(104), S(34)), B_FLUSH, L("Flush DNS", "Сброс DNS-кэша"), 2 });
        g_btns.push_back({ RC(g_cardAdapters.right() - fam - S(92), g_cardAdapters.y + S(13), S(92), S(32)), B_REFRESH, L("Refresh", "Обновить"), 1 });

        int fw = (g_cardDns.w - 2 * fam - S(12)) / 2;
        g_fDns1 = RC(g_cardDns.x + fam, g_cardDns.y + S(60), fw, S(38));
        g_fDns2 = RC(g_fDns1.right() + S(12), g_fDns1.y, fw, S(38));
        g_btns.push_back({ RC(g_cardDns.x + fam, g_cardDns.y + S(112), S(104), S(36)), B_SETDNS, L("Set DNS", "Задать DNS"), 0 });
        g_btns.push_back({ RC(g_cardDns.x + fam + S(112), g_cardDns.y + S(112), S(152), S(36)), B_RESETDNS, L("Reset to DHCP", "Вернуть DHCP"), 2 });

        g_fMtu = RC(g_cardMtu.x + fam, g_cardMtu.y + S(62), S(96), S(38));
        g_btns.push_back({ RC(g_fMtu.right() + S(8), g_fMtu.y, S(84), S(38)), B_SETMTU, L("Set MTU", "Задать MTU"), 1 });
        g_btns.push_back({ RC(g_fMtu.right() + S(100), g_fMtu.y, S(92), S(38)), B_RESETMTU, L("Reset 1500", "Сброс 1500"), 2 });
        int by = g_cardMtu.y + S(146);
        g_btns.push_back({ RC(g_cardMtu.x + fam, by, S(102), S(36)), B_ENABLE, L("Enable", "Включить"), 1 });
        g_btns.push_back({ RC(g_cardMtu.x + fam + S(110), by, S(102), S(36)), B_DISABLE, L("Disable", "Отключить"), 2 });
    } else if (g_page == PG_TEST) {
        g_cardPing = RC(g_body.x, g_body.y, g_body.w, S(148));
        g_cardThru = RC(g_body.x, g_cardPing.bottom() + gap, g_body.w, S(138));
        g_cardTest = RC(g_body.x, g_cardThru.bottom() + gap, g_body.w,
                        g_body.bottom() - (g_cardThru.bottom() + gap));
        g_fHost = RC(g_cardPing.x + fam, g_cardPing.y + S(64), S(320), S(40));
        g_btns.push_back({ RC(g_fHost.right() + S(12), g_fHost.y, S(104), S(40)), B_PING, L("Ping", "Пинг"), 0 });
        int cx0 = g_cardPing.x + fam, cy0 = g_cardPing.y + S(112);
        g_hostChip[0] = RC(cx0, cy0, S(84), S(26));
        g_hostChip[1] = RC(cx0 + S(92), cy0, S(84), S(26));
        g_hostChip[2] = RC(cx0 + S(184), cy0, S(104), S(26));
        g_btns.push_back({ g_hostChip[0], B_HOST1, L"1.1.1.1", 5 });
        g_btns.push_back({ g_hostChip[1], B_HOST2, L"8.8.8.8", 5 });
        g_btns.push_back({ g_hostChip[2], B_HOST3, L"google.com", 5 });
        g_btns.push_back({ RC(g_cardThru.x + fam, g_cardThru.y + S(84), S(132), S(38)), B_RATE, L("Rate test", "Тест скорости"), 0 });
        g_btns.push_back({ RC(g_cardThru.x + fam + S(140), g_cardThru.y + S(84), S(144), S(38)), B_NETTEST, L("Network test", "Тест сети"), 1 });
    } else if (g_page == PG_OPT) {
        int profW = S(410);
        if (profW > (g_body.w - gap) * 52 / 100) profW = (g_body.w - gap) * 52 / 100;
        int rowH = S(258);
        g_cardProfiles = RC(g_body.x, g_body.y, profW, rowH);
        int ox = g_body.x + profW + gap;
        int ow = g_body.right() - ox;
        g_cardTimer = RC(ox, g_body.y, ow, S(122));
        g_cardServer = RC(ox, g_cardTimer.bottom() + gap, ow, rowH - S(122) - gap);
        g_cardOpt = RC(g_body.x, g_body.y + rowH + gap, g_body.w,
                       g_body.bottom() - (g_body.y + rowH + gap));
        int bw = g_cardProfiles.w - 2 * fam;
        int y0 = g_cardProfiles.y + S(52);
        g_btns.push_back({ RC(g_cardProfiles.x + fam, y0, bw, S(42)), B_OPTIMIZE, L("Optimize now", "Оптимизировать"), 0 });
        g_btns.push_back({ RC(g_cardProfiles.x + fam, y0 + S(50), bw, S(42)), B_FINETUNE, L("Fine-tune", "Тонкая настройка"), 1 });
        g_btns.push_back({ RC(g_cardProfiles.x + fam, y0 + S(100), bw, S(42)), B_GAME, L("Game mode", "Игровой режим"), 1 });
        g_btns.push_back({ RC(g_cardProfiles.x + fam, y0 + S(150), bw, S(42)), B_RESTORE, L("Restore defaults", "Сброс настроек"), 3 });
        int ty = g_cardTimer.y + S(56);
        g_btns.push_back({ RC(g_cardTimer.x + fam, ty, S(72), S(36)), B_TIMER_ON, L("On", "Вкл"), 0 });
        g_btns.push_back({ RC(g_cardTimer.x + fam + S(80), ty, S(72), S(36)), B_TIMER_OFF, L("Off", "Выкл"), 1 });
        g_btns.push_back({ RC(g_cardTimer.x + fam + S(160), ty, S(86), S(36)), B_TIMER_Q, L("Query", "Запрос"), 2 });
        int sy = g_cardServer.y + S(70);
        g_btns.push_back({ RC(g_cardServer.x + fam, sy, S(84), S(36)), B_SRV_START, L("Start", "Запуск"), 0 });
        g_btns.push_back({ RC(g_cardServer.x + fam + S(92), sy, S(84), S(36)), B_SRV_STOP, L("Stop", "Стоп"), 1 });
        g_btns.push_back({ RC(g_cardServer.x + fam + S(184), sy, S(92), S(36)), B_SRV_STATUS, L("Status", "Статус"), 2 });
    } else {
        g_cardLog = RC(g_body.x, g_body.y, g_body.w, g_body.h);
        g_btns.push_back({ RC(g_cardLog.right() - fam - S(88), g_cardLog.y + S(13), S(88), S(32)), B_LOG_COPY, L("Copy", "Копировать"), 1 });
        g_btns.push_back({ RC(g_cardLog.right() - fam - S(184), g_cardLog.y + S(13), S(88), S(32)), B_LOG_CLEAR, L("Clear", "Очистить"), 2 });
    }

    // language pills are always present (drawn in the sidebar)
    int langY = g_side.h - S(52) - S(34);
    g_btns.push_back({ RC(S(16), langY, S(98), S(34)), B_LANG_RU, L"RU", 4 });
    g_btns.push_back({ RC(S(122), langY, S(98), S(34)), B_LANG_EN, L"EN", 4 });
}

static void ApplyEdits(HWND h) {
    (void)h;
    PlaceEdit(g_eDns1, g_fDns1, 11, 9);
    PlaceEdit(g_eDns2, g_fDns2, 11, 9);
    PlaceEdit(g_eMtu, g_fMtu, 11, 9);
    PlaceEdit(g_eHost, g_fHost, 12, 9);

    Rc i1 = RC(g_cardInfo.x + S(14), g_cardInfo.y + S(46), g_cardInfo.w - S(28), g_cardInfo.h - S(62));
    Rc t1 = RC(g_cardTest.x + S(14), g_cardTest.y + S(46), g_cardTest.w - S(28), g_cardTest.h - S(62));
    Rc o1 = RC(g_cardOpt.x + S(14), g_cardOpt.y + S(46), g_cardOpt.w - S(28), g_cardOpt.h - S(62));
    Rc l1 = RC(g_cardLog.x + S(14), g_cardLog.y + S(52), g_cardLog.w - S(28), g_cardLog.h - S(66));

    struct E { HWND hw; Page pg; Rc rc; } list[] = {
        { g_eDns1, PG_CONN, g_fDns1 }, { g_eDns2, PG_CONN, g_fDns2 },
        { g_eMtu, PG_CONN, g_fMtu },   { g_eInfo, PG_CONN, i1 },
        { g_eHost, PG_TEST, g_fHost }, { g_eTest, PG_TEST, t1 },
        { g_eOpt, PG_OPT, o1 },        { g_eLog, PG_LOG, l1 },
    };
    for (auto& e : list) {
        if (!e.hw) continue;
        MoveWindow(e.hw, e.rc.x, e.rc.y, e.rc.w, e.rc.h, TRUE);
        ShowWindow(e.hw, e.pg == g_page ? SW_SHOW : SW_HIDE);
    }
}

// Rebuild every label after the language changes, keeping the current page.
static void ApplyLang(HWND h) {
    Layout(h);
    ApplyEdits(h);
    if (h) InvalidateRect(h, nullptr, FALSE);
}

// ================================================================ paint helpers
static void CardFrame(Graphics& g, const Rc& c, const std::wstring& title) {
    FillRoundBorder(g, c.r(), (float)S(14), GC(C_CARD), GC(C_BORDER));
    RECT tr{ c.x + S(18), c.y + S(12), c.right() - S(18), c.y + S(36) };
    DrawStr(g, title, tr, g_fTitle, GC(C_TEXT), 0, true);
}

static void FieldBox(Graphics& g, const Rc& f) {
    FillRoundBorder(g, f.r(), (float)S(9), GC(C_FIELD), GC(RGB(57,61,74)));
}

static void DrawNavIcon(Graphics& g, int kind, const Rc& b, Color c) {
    Pen pen(c, (REAL)max(1, S(2)));
    pen.SetLineCap(LineCapRound, LineCapRound, DashCapRound);
    pen.SetLineJoin(LineJoinRound);
    SolidBrush br(c);
    float cx = b.x + b.w / 2.0f, cy = b.y + b.h / 2.0f;
    if (kind == 0) {
        GraphicsPath p;
        float rad = (float)S(4);
        RECT rr = b.r();
        RoundPath(p, rr, rad);
        g.DrawPath(&pen, &p);
        g.FillEllipse(&br, (REAL)(b.x + S(3)), (REAL)(b.y + b.h / 2 - S(3)), (REAL)S(5), (REAL)S(5));
        g.FillEllipse(&br, (REAL)(b.x + b.w - S(8)), (REAL)(b.y + b.h / 2 - S(3)), (REAL)S(5), (REAL)S(5));
    } else if (kind == 1) {
        GraphicsPath p;
        p.AddLine((REAL)b.x, cy + S(3), (REAL)(b.x + b.w * 35 / 100), cy + S(3));
        p.AddLine((REAL)(b.x + b.w * 35 / 100), cy + S(3), (REAL)(b.x + b.w * 48 / 100), (REAL)(b.y + S(3)));
        p.AddLine((REAL)(b.x + b.w * 48 / 100), (REAL)(b.y + S(3)), (REAL)(b.x + b.w * 58 / 100), (REAL)(b.y + b.h - S(3)));
        p.AddLine((REAL)(b.x + b.w * 58 / 100), (REAL)(b.y + b.h - S(3)), (REAL)(b.x + b.w * 72 / 100), cy + S(3));
        p.AddLine((REAL)(b.x + b.w * 72 / 100), cy + S(3), (REAL)(b.right()), cy + S(3));
        g.DrawPath(&pen, &p);
    } else if (kind == 2) {
        GraphicsPath p;
        PointF pts[6] = {
            { cx + S(3), (REAL)b.y },
            { (REAL)b.x, cy + S(3) },
            { cx - S(1), cy + S(3) },
            { cx - S(3), (REAL)b.bottom() },
            { (REAL)b.right(), cy - S(3) },
            { cx + S(1), cy - S(3) }
        };
        p.AddPolygon(pts, 6);
        g.FillPath(&br, &p);
    } else {
        for (int i = 0; i < 3; ++i) {
            float y = b.y + S(4) + (float)i * (b.h - S(8)) / 2.0f;
            float x2 = (float)(b.right() - (i == 1 ? S(6) : 0));
            g.DrawLine(&pen, (REAL)b.x, y, x2, y);
        }
    }
}

static void DrawButton(Graphics& g, const Btn& b) {
    RECT r = b.rc.r();
    bool hot = (g_hoverBtn == b.id);
    bool down = (g_pressedBtn == b.id);
    bool activeLang = (b.id == B_LANG_RU && g_langRu) || (b.id == B_LANG_EN && !g_langRu);

    if (b.style == 4) { // language pill
        if (activeLang) {
            FillRoundBorder(g, r, (float)S(9), GC(RGB(38,44,62)), GC(RGB(74,98,150)));
            DrawStr(g, b.label, r, g_fBtn, GC(C_ACCENT2), 1, true);
        } else {
            if (hot) FillRound(g, r, (float)S(9), GC(RGB(25,27,34)));
            DrawStr(g, b.label, r, g_fBtn, GC(hot ? C_MUTED : C_FAINT), 1, true);
        }
        return;
    }
    if (b.style == 5) { // chip
        FillRound(g, r, (float)S(13), GC(hot ? RGB(44,48,59) : RGB(37,40,49)));
        DrawStr(g, b.label, r, g_fSm, GC(hot ? C_TEXT : C_MUTED), 1, true);
        return;
    }

    COLORREF bg, fg, bd;
    bool filled = true;
    switch (b.style) {
    case 0: bg = hot ? C_ACCENT2 : C_ACCENT; fg = RGB(255, 255, 255); bd = 0; break;
    case 3: filled = hot; bg = RGB(58, 34, 40); fg = C_DANGER; bd = RGB(96, 51, 59); break;
    case 2: filled = hot; bg = RGB(37, 40, 50); fg = hot ? C_TEXT : C_MUTED; bd = 0; break;
    default: bg = hot ? RGB(50, 54, 66) : RGB(43, 46, 57); fg = C_TEXT; bd = C_BORDER; break;
    }
    if (down && b.style == 0) bg = RGB(76, 112, 226);
    if (filled) FillRound(g, r, (float)S(9), GC(bg));
    if (bd) StrokeRound(g, r, (float)S(9), GC(bd));
    DrawStr(g, b.label, r, g_fBtn, GC(fg), 1, true);
}

// ================================================================ paint: chrome
static void PaintSidebar(Graphics& g) {
    SolidBrush sb(GC(C_SIDEBAR));
    g.FillRectangle(&sb, g_side.x, g_side.y, g_side.w, g_side.h);
    SolidBrush edge(GC(RGB(29, 31, 38)));
    g.FillRectangle(&edge, g_side.right() - 1, 0, 1, g_side.h);

    Rc mk = RC(S(22), S(24), S(40), S(40));
    FillRound(g, mk.r(), (float)S(12), GC(C_ACCENT));
    DrawStr(g, L"N", mk.r(), g_fBig, GC(RGB(255, 255, 255)), 1, true);
    DrawStr(g, L"NetOptimize", RC(S(74), S(22), S(154), S(26)), g_fTitle, GC(C_TEXT), 0, true);
    DrawStr(g, L("network toolkit", "сетевой инструмент"), RC(S(74), S(45), S(154), S(16)), g_fSm, GC(C_FAINT), 0, true);

    for (int i = 0; i < (int)g_nav.size(); ++i) {
        const NavItem& n = g_nav[i];
        bool active = n.page == g_page;
        if (active) FillRound(g, n.rc.r(), (float)S(11), GC(RGB(33, 37, 48)));
        else if (g_hoverNav == i) FillRound(g, n.rc.r(), (float)S(11), GC(RGB(24, 26, 33)));
        if (active) FillRound(g, RC(n.rc.x - S(6), n.rc.y + S(15), S(3), S(16)).r(), S(2), GC(C_ACCENT));
        DrawNavIcon(g, (int)n.page, RC(n.rc.x + S(16), n.rc.y + S(13), S(20), S(20)),
                    GC(active ? C_TEXT : C_MUTED));
        DrawStr(g, n.label, RC(n.rc.x + S(50), n.rc.y, n.rc.w - S(60), n.rc.h), g_fBody,
                GC(active ? C_TEXT : C_MUTED), 0, true);
    }

    int langY = g_side.h - S(52) - S(34);
    DrawStr(g, L("LANGUAGE", "ЯЗЫК"), RC(S(18), langY - S(23), S(140), S(14)), g_fSm, GC(C_FAINT), 0, true);
    DrawStr(g, L"v" + g_version, RC(S(18), g_side.h - S(34), S(110), S(16)), g_fSm, GC(RGB(74, 79, 92)), 0, true);
    if (g_coreOk) DrawStr(g, L("Rust core", "ядро Rust"), RC(g_side.w - S(120), g_side.h - S(34), S(102), S(16)),
                          g_fSm, GC(RGB(74, 79, 92)), 2, true);

    int admH = S(58);
    int admY = langY - S(23) - S(14) - admH;
    Rc adm = RC(S(14), admY, S(208), admH);
    FillRoundBorder(g, adm.r(), (float)S(12), GC(RGB(25, 27, 34)), GC(RGB(36, 39, 48)));
    SolidBrush db(GC(g_admin ? C_OK : C_WARN));
    g.FillEllipse(&db, (REAL)(adm.x + S(16)), (REAL)(adm.y + S(16)), (REAL)S(8), (REAL)S(8));
    DrawStr(g, g_admin ? L("Administrator", "Администратор") : L("Standard user", "Без прав админа"),
            RC(adm.x + S(34), adm.y + S(7), adm.w - S(44), S(20)), g_fBody, GC(C_TEXT), 0, true);
    DrawStr(g, g_admin ? L("full network control", "полный доступ к сети") : L("run as admin to change", "запустите от админа"),
            RC(adm.x + S(34), adm.y + S(28), adm.w - S(44), S(16)), g_fSm, GC(C_FAINT), 0, true);
}

static void PaintHeader(Graphics& g) {
    std::wstring titles[PG_COUNT] = {
        L("Connections", "Подключения"), L("Tests", "Тесты"),
        L("Optimization", "Оптимизация"), L("Activity log", "Журнал")
    };
    std::wstring subs[PG_COUNT] = {
        L("Adapters, DNS, MTU and link state", "Адаптеры, DNS, MTU и состояние канала"),
        L("Latency and throughput measurements", "Замеры задержки и пропускной способности"),
        L("One-click tuning, timer resolution and the local DNS cache server",
          "Один клик, таймер и локальный DNS-кэш"),
        L("Everything the toolkit did, in order", "Всё, что сделал toolkit, по порядку")
    };
    int cy = S(30), ch = S(29);
    int right = g_head.right() - S(26);
    int vw = S(72);
    int aw = S(148);
    Rc vc = RC(right - vw, cy, vw, ch);
    Rc ac = RC(vc.x - S(10) - aw, cy, aw, ch);

    // Keep the titles clear of the header chips.
    int textW = ac.x - S(20) - g_body.x;
    if (textW < S(220)) textW = S(220);
    DrawStr(g, titles[g_page], RC(g_body.x, S(18), textW, S(34)), g_fH1, GC(C_TEXT), 0, false);
    DrawStr(g, subs[g_page], RC(g_body.x, S(52), textW, S(18)), g_fSm, GC(C_FAINT), 0, false);

    FillRoundBorder(g, vc.r(), (float)(ch / 2), GC(RGB(28, 30, 38)), GC(C_BORDER));
    std::wstring ver = L"v" + g_version;
    DrawStr(g, ver, vc.r(), g_fSm, GC(C_MUTED), 1, true);
    FillRoundBorder(g, ac.r(), (float)(ch / 2), GC(RGB(28, 30, 38)), GC(C_BORDER));
    SolidBrush d(GC(g_admin ? C_OK : C_WARN));
    g.FillEllipse(&d, (REAL)(ac.x + S(14)), (REAL)(ac.y + ch / 2 - S(3)), (REAL)S(6), (REAL)S(6));
    DrawStr(g, g_admin ? L("Administrator", "Администратор") : L("Standard user", "Без прав админа"),
            RC(ac.x + S(26), ac.y, ac.w - S(34), ch), g_fSm, GC(C_MUTED), 0, true);
}

static void PaintStatus(Graphics& g) {
    SolidBrush ln(GC(RGB(32, 34, 42)));
    g.FillRectangle(&ln, g_status.x, g_status.y, g_status.w, 1);
    COLORREF c = g_statusKind == 1 ? C_OK : (g_statusKind == 2 ? C_DANGER : RGB(120, 126, 142));
    SolidBrush d(GC(c));
    g.FillEllipse(&d, (REAL)g_body.x, (REAL)(g_status.y + g_status.h / 2 - S(3)), (REAL)S(6), (REAL)S(6));
    DrawStr(g, g_statusText, RC(g_body.x + S(14), g_status.y, g_status.w - S(240), g_status.h),
            g_fSm, GC(C_MUTED), 0, true);
    DrawStr(g, L("changes apply immediately", "изменения применяются сразу"), RC(g_status.right() - S(240), g_status.y, S(214), g_status.h),
            g_fSm, GC(RGB(72, 77, 90)), 2, true);
}

// ================================================================ paint: adapters
static int RowHeight() { return S(62); }
static int VisibleRows() { int v = g_listArea.h / RowHeight(); return v < 1 ? 1 : v; }

static void PaintAdapterList(Graphics& g) {
    FillRound(g, g_listArea.r(), (float)S(10), GC(RGB(25, 27, 34)));
    int n = (int)g_adapters.size();
    int rh = RowHeight();
    int vis = VisibleRows();
    if (g_scroll > n - vis) g_scroll = n - vis;
    if (g_scroll < 0) g_scroll = 0;
    g.SetClip(Rect(g_listArea.x, g_listArea.y, g_listArea.w, g_listArea.h));
    for (int i = 0; i < vis; ++i) {
        int idx = g_scroll + i;
        if (idx >= n) break;
        const Adapter& a = g_adapters[idx];
        Rc row = RC(g_listArea.x + S(4), g_listArea.y + S(4) + i * rh, g_listArea.w - S(16), rh - S(4));
        bool sel = idx == g_sel, hot = idx == g_hoverRow;
        if (sel) FillRoundBorder(g, row.r(), (float)S(10), GC(RGB(39, 48, 72)), GC(RGB(66, 86, 134)));
        else if (hot) FillRound(g, row.r(), (float)S(10), GC(RGB(32, 35, 44)));
        COLORREF sc = C_FAINT;
        if (a.status == L"Up") sc = C_OK;
        else if (a.status == L"Disconnected") sc = C_FAINT;
        else if (!a.status.empty() && a.status != L"Not Present" && a.status != L"Disabled") sc = C_WARN;
        SolidBrush db(GC(sc));
        g.FillEllipse(&db, (REAL)(row.x + S(14)), (REAL)(row.y + S(22)), (REAL)S(8), (REAL)S(8));
        int textW = row.w - S(160);
        DrawStr(g, a.name, RC(row.x + S(32), row.y + S(7), textW, S(22)), g_fBody,
                GC(sel ? C_TEXT : RGB(222, 225, 233)), 0, true);
        DrawStr(g, a.desc, RC(row.x + S(32), row.y + S(30), textW, S(18)), g_fSm, GC(C_FAINT), 0, true);
        DrawStr(g, a.status, RC(row.right() - S(126), row.y + S(7), S(112), S(20)), g_fSm, GC(sc), 2, true);
        DrawStr(g, a.speed, RC(row.right() - S(126), row.y + S(29), S(112), S(18)), g_fSm, GC(C_FAINT), 2, true);
    }
    g.ResetClip();
    if (n > vis) {
        int trackX = g_listArea.right() - S(7);
        FillRound(g, RC(trackX, g_listArea.y + S(6), S(4), g_listArea.h - S(12)).r(), S(2), GC(RGB(34, 37, 45)));
        int th = max(S(24), (g_listArea.h - S(12)) * vis / n);
        int ty = g_listArea.y + S(6) + (g_listArea.h - S(12) - th) * g_scroll / max(1, n - vis);
        FillRound(g, RC(trackX, ty, S(4), th).r(), S(2), GC(RGB(66, 71, 86)));
    }
}

static void FieldBox(Graphics& g, const Rc& f, HWND e) {
    bool focus = e && e == g_editFocus;
    FillRoundBorder(g, f.r(), (float)S(9), GC(C_FIELD), GC(focus ? C_ACCENT : RGB(58, 62, 76)));
}

// ================================================================ paint: pages
static void PaintConn(Graphics& g) {
    CardFrame(g, g_cardAdapters, L("Network adapters", "Сетевые адаптеры"));
    wchar_t cnt[64];
    swprintf(cnt, 64, g_langRu ? L"%d найдено" : L"%d found", (int)g_adapters.size());
    DrawStr(g, cnt, RC(g_cardAdapters.x + S(180), g_cardAdapters.y + S(12), S(120), S(24)),
            g_fSm, GC(C_FAINT), 0, true);
    PaintAdapterList(g);

    CardFrame(g, g_cardDns, L("DNS servers", "DNS-серверы"));
    DrawStr(g, L("Primary", "Основной"), RC(g_fDns1.x, g_fDns1.y - S(18), S(140), S(14)), g_fSm, GC(C_FAINT), 0, true);
    DrawStr(g, L("Secondary", "Дополнительный"), RC(g_fDns2.x, g_fDns2.y - S(18), S(140), S(14)), g_fSm, GC(C_FAINT), 0, true);
    FieldBox(g, g_fDns1, g_eDns1);
    FieldBox(g, g_fDns2, g_eDns2);

    CardFrame(g, g_cardMtu, L("MTU and adapter state", "MTU и состояние адаптера"));
    DrawStr(g, L("MTU (bytes)", "MTU (байты)"), RC(g_fMtu.x, g_fMtu.y - S(18), S(140), S(14)), g_fSm, GC(C_FAINT), 0, true);
    FieldBox(g, g_fMtu, g_eMtu);
    SolidBrush ln(GC(RGB(43, 46, 56)));
    g.FillRectangle(&ln, g_cardMtu.x + S(18), g_cardMtu.y + S(116), g_cardMtu.w - S(36), 1);
    DrawStr(g, L("Adapter state", "Состояние адаптера"), RC(g_cardMtu.x + S(18), g_cardMtu.y + S(124), S(180), S(16)),
            g_fSm, GC(C_FAINT), 0, true);

    CardFrame(g, g_cardInfo, L("Adapter details", "Сведения об адаптере"));
    Rc i1 = RC(g_cardInfo.x + S(14), g_cardInfo.y + S(46), g_cardInfo.w - S(28), g_cardInfo.h - S(62));
    FillRound(g, i1.r(), (float)S(10), GC(C_INPUT));
}

static void PaintTest(Graphics& g) {
    CardFrame(g, g_cardPing, L("Ping and latency", "Пинг и задержка"));
    DrawStr(g, L("Host", "Хост"), RC(g_fHost.x, g_fHost.y - S(18), S(140), S(14)), g_fSm, GC(C_FAINT), 0, true);
    FieldBox(g, g_fHost, g_eHost);
    DrawStr(g, L("quick targets", "быстрые цели"), RC(g_hostChip[0].x, g_hostChip[0].y - S(17), S(180), S(14)),
            g_fSm, GC(RGB(80, 85, 99)), 0, true);

    CardFrame(g, g_cardThru, L("Throughput", "Пропускная способность"));
    DrawWrap(g, L("Measures download and upload speed with the engine's own rate test. It can take up to a minute; results appear below.",
                  "Измеряет скорость скачивания и отдачи встроенным тестом. Это может занять до минуты, результат появится ниже."),
             RC(g_cardThru.x + S(18), g_cardThru.y + S(40), g_cardThru.w - S(36), S(40)),
             g_fSm, GC(C_MUTED));

    CardFrame(g, g_cardTest, L("Results", "Результаты"));
    Rc t1 = RC(g_cardTest.x + S(14), g_cardTest.y + S(46), g_cardTest.w - S(28), g_cardTest.h - S(62));
    FillRound(g, t1.r(), (float)S(10), GC(C_INPUT));
}

static void PaintOpt(Graphics& g) {
    CardFrame(g, g_cardProfiles, L("One-click profiles", "Профили в один клик"));

    CardFrame(g, g_cardTimer, L("Timer resolution", "Разрешение таймера"));
    bool up = g_timerVal != L"-";
    DrawStr(g, g_timerVal, RC(g_cardTimer.x + S(258), g_cardTimer.y + S(56), g_cardTimer.w - S(278), S(36)),
            g_fMono, GC(up ? C_ACCENT2 : RGB(90, 95, 110)), 2, true);

    CardFrame(g, g_cardServer, L("DNS cache server", "Локальный DNS-сервер"));
    SolidBrush db(GC(g_srvState == L"up" ? C_OK : (g_srvState == L"stale" ? C_WARN : C_FAINT)));
    g.FillEllipse(&db, (REAL)(g_cardServer.x + S(18)), (REAL)(g_cardServer.y + S(44)), (REAL)S(8), (REAL)S(8));
    std::wstring st = L("stopped", "остановлен");
    if (g_srvState == L"up") st = L("running on 127.0.0.1:53", "работает на 127.0.0.1:53");
    else if (g_srvState == L"stale") st = L("stale process found", "найден старый процесс");
    DrawStr(g, st, RC(g_cardServer.x + S(34), g_cardServer.y + S(36), g_cardServer.w - S(54), S(20)),
            g_fSm, GC(C_MUTED), 0, true);

    CardFrame(g, g_cardOpt, L("Output", "Вывод"));
    Rc o1 = RC(g_cardOpt.x + S(14), g_cardOpt.y + S(46), g_cardOpt.w - S(28), g_cardOpt.h - S(62));
    FillRound(g, o1.r(), (float)S(10), GC(C_INPUT));
}

static void PaintLogPage(Graphics& g) {
    CardFrame(g, g_cardLog, L("Activity log", "Журнал действий"));
    Rc l1 = RC(g_cardLog.x + S(14), g_cardLog.y + S(52), g_cardLog.w - S(28), g_cardLog.h - S(66));
    FillRound(g, l1.r(), (float)S(10), GC(C_INPUT));
}

static void PaintAll(Graphics& g) {
    SolidBrush bg(GC(C_BG));
    g.FillRectangle(&bg, 0, 0, g_side.w + g_head.w, g_side.h);
    PaintSidebar(g);
    PaintHeader(g);
    switch (g_page) {
    case PG_CONN: PaintConn(g); break;
    case PG_TEST: PaintTest(g); break;
    case PG_OPT: PaintOpt(g); break;
    default: PaintLogPage(g); break;
    }
    for (auto& b : g_btns) DrawButton(g, b);
    PaintStatus(g);
}

static void PaintWindow(HWND h, HDC dc) {
    RECT cr; GetClientRect(h, &cr);
    int W = cr.right, H = cr.bottom;
    if (W <= 0 || H <= 0) return;
    HDC mem = CreateCompatibleDC(dc);
    HBITMAP bmp = CreateCompatibleBitmap(dc, W, H);
    HGDIOBJ old = SelectObject(mem, bmp);
    {
        Graphics g(mem);
        g.SetSmoothingMode(SmoothingModeAntiAlias);
        g.SetTextRenderingHint(TextRenderingHintClearTypeGridFit);
        g.SetPixelOffsetMode(PixelOffsetModeHalf);
        PaintAll(g);
        g.Flush();
    }
    BitBlt(dc, 0, 0, W, H, mem, 0, 0, SRCCOPY);
    SelectObject(mem, old);
    DeleteObject(bmp);
    DeleteDC(mem);
}

// ================================================================ data helpers
static std::vector<std::string> SplitTabs(const std::string& s) {
    std::vector<std::string> out;
    size_t start = 0;
    for (;;) {
        size_t p = s.find('\t', start);
        if (p == std::string::npos) { out.push_back(s.substr(start)); break; }
        out.push_back(s.substr(start, p - start));
        start = p + 1;
    }
    return out;
}

static std::wstring PadKey(const std::wstring& k) {
    std::wstring s = k;
    while (s.size() < 9) s += L' ';
    return s + L": ";
}

static std::wstring PrettyInfo(const std::string& raw) {
    std::vector<std::pair<std::string, std::string>> kv;
    std::istringstream ss(raw);
    std::string line;
    while (std::getline(ss, line)) {
        if (!line.empty() && line.back() == '\r') line.pop_back();
        if (line.empty()) continue;
        std::vector<std::string> f = SplitTabs(line);
        if (f.size() >= 2) kv.push_back({ f[0], f[1] });
    }
    auto get = [&](const char* key) -> std::string {
        for (auto& p : kv) if (p.first == key) return p.second;
        return std::string();
    };
    std::wstring out;
    auto add = [&](const wchar_t* label, const std::string& val) {
        if (val.empty()) return;
        out += PadKey(label) + U8ToW(val) + L"\r\n";
    };
    add(L"Name", get("name"));
    add(L"Type", get("desc"));
    add(L"Status", get("status"));
    add(L"Speed", get("speed"));
    add(L"MAC", get("mac"));
    std::string ip = get("ip"), mask = get("mask");
    if (!ip.empty()) {
        std::wstring v = U8ToW(ip);
        if (!mask.empty()) v += L" / " + U8ToW(mask);
        out += PadKey(L"IPv4") + v + L"\r\n";
    }
    add(L"Gateway", get("gw"));
    add(L"DNS", get("dns"));
    add(L"MTU", get("mtu"));
    add(L"DHCP", get("origin"));
    std::string ssid = get("ssid");
    if (!ssid.empty()) {
        std::wstring v = U8ToW(ssid);
        std::string sig = get("signal"), ch = get("channel");
        if (!sig.empty()) v += L"  signal " + U8ToW(sig);
        if (!ch.empty()) v += L"  ch " + U8ToW(ch);
        out += PadKey(L"Wi-Fi") + v + L"\r\n";
    }
    if (out.empty()) out = U8ToW(raw);
    return out;
}

static std::wstring PrettyPing(const std::string& raw) {
    std::vector<std::string> f = SplitTabs(raw);
    if (!f.empty() && f[0] == "ok" && f.size() >= 9) {
        std::wstring out;
        out += PadKey(L"Host") + U8ToW(f[8]) + L"\r\n";
        out += PadKey(L"Average") + U8ToW(f[2]) + L" ms\r\n";
        out += PadKey(L"Min/Max") + U8ToW(f[1]) + L" / " + U8ToW(f[3]) + L" ms\r\n";
        out += PadKey(L"Jitter") + U8ToW(f[4]) + L" ms\r\n";
        out += PadKey(L"P95") + U8ToW(f[5]) + L" ms\r\n";
        out += PadKey(L"Loss") + U8ToW(f[6]) + L" %  (" + U8ToW(f[7]) + L" sent)";
        return out;
    }
    if (f.size() >= 2 && f[0] == "err") {
        std::wstring out = L"Ping failed (code " + U8ToW(f[1]) + L")";
        if (f.size() >= 3) out += L" for " + U8ToW(f[2]);
        return out;
    }
    return U8ToW(raw);
}

static std::wstring PrettyServer(const std::string& raw) {
    std::vector<std::string> f = SplitTabs(raw);
    if (f.size() >= 2) g_srvState = U8ToW(f[1]);
    std::wstring out;
    if (f.size() >= 2) out += PadKey(L"State") + U8ToW(f[1]) + L"\r\n";
    if (f.size() >= 4) out += PadKey(L"PID") + U8ToW(f[2]) + L"\r\n" + PadKey(L"Port") + U8ToW(f[3]) + L"\r\n";
    if (f.size() >= 5 && !f[4].empty()) out += PadKey(L"Started") + U8ToW(f[4]) + L"\r\n";
    if (f.size() >= 6 && !f[5].empty()) out += PadKey(L"Note") + U8ToW(f[5]);
    if (out.empty()) out = U8ToW(raw);
    return out;
}

static std::wstring PrettyTimer(const std::string& raw) {
    std::vector<std::string> f = SplitTabs(raw);
    std::string s = f.empty() ? raw : f[0];
    long long v = atoll(s.c_str());
    if (v <= 0) return U8ToW(raw);
    wchar_t buf[64];
    double ms = v / 10000.0;
    if (ms < 0.01) ms = 0.01;
    int whole = (int)ms;
    int frac = (int)((ms - whole) * 1000 + 0.5);
    if (frac >= 1000) { whole += 1; frac -= 1000; }
    // avoid printf formatting differences: build by hand
    std::wstring out = std::to_wstring(whole) + L".";
    if (frac < 100) out += L"0";
    if (frac < 10) out += L"0";
    out += std::to_wstring(frac) + L" ms";
    (void)buf;
    return out;
}

static void EnsureSelVisible() {
    int vis = VisibleRows();
    if (g_sel < g_scroll) g_scroll = g_sel;
    else if (g_sel >= g_scroll + vis) g_scroll = g_sel - vis + 1;
    if (g_scroll < 0) g_scroll = 0;
}

static void ParseAdapters(const std::string& text) {
    int keep = SelIfIndex();
    std::vector<Adapter> v;
    std::istringstream ss(text);
    std::string line;
    while (std::getline(ss, line)) {
        if (!line.empty() && line.back() == '\r') line.pop_back();
        if (line.empty()) continue;
        std::vector<std::string> f = SplitTabs(line);
        if (f.size() < 4) continue;
        Adapter a;
        a.idx = atoi(f[0].c_str());
        a.name = U8ToW(f[1]);
        a.desc = U8ToW(f[2]);
        a.status = U8ToW(f[3]);
        if (f.size() > 4) a.speed = U8ToW(f[4]);
        v.push_back(a);
    }
    g_adapters.swap(v);
    g_sel = -1;
    for (int i = 0; i < (int)g_adapters.size(); ++i)
        if (g_adapters[i].idx == keep) g_sel = i;
    if (g_sel < 0) {
        for (int i = 0; i < (int)g_adapters.size(); ++i)
            if (g_adapters[i].status == L"Up") { g_sel = i; break; }
    }
    if (g_sel < 0 && !g_adapters.empty()) g_sel = 0;
    EnsureSelVisible();
}

static void UiLog(const std::string& s) {
    if (!g_eLog) return;
    std::wstring w = U8ToW(s);
    while (!w.empty() && (w.back() == L'\n' || w.back() == L'\r')) w.pop_back();
    if (w.empty()) return;
    SYSTEMTIME st; GetLocalTime(&st);
    std::wstring hh = (st.wHour < 10 ? L"0" : L"") + std::to_wstring(st.wHour);
    std::wstring mm = (st.wMinute < 10 ? L"0" : L"") + std::to_wstring(st.wMinute);
    std::wstring ss = (st.wSecond < 10 ? L"0" : L"") + std::to_wstring(st.wSecond);
    std::wstring line = hh + L":" + mm + L":" + ss + L"  " + w + L"\r\n";
    if (GetWindowTextLengthW(g_eLog) > 200000) SetWindowTextW(g_eLog, L"");
    int len = GetWindowTextLengthW(g_eLog);
    SendMessageW(g_eLog, EM_SETSEL, (WPARAM)len, (LPARAM)len);
    SendMessageW(g_eLog, EM_REPLACESEL, FALSE, (LPARAM)line.c_str());
    SendMessageW(g_eLog, EM_SCROLLCARET, 0, 0);
}

static void UiOnResult(JobKind kind, int rc, const std::string& text) {
    switch (kind) {
    case JK_REFRESH: {
        ParseAdapters(text);
        std::wstring s = std::to_wstring(g_adapters.size()) + L(" adapters found", " адаптеров найдено");
        UiStatus(s, 1);
        UiLogW(L("Adapters refreshed (", "Адаптеры обновлены (") + std::to_wstring(g_adapters.size()) + L")");
        break; }
    case JK_INFO:
        SetEdit(g_eInfo, PrettyInfo(text));
        UiStatus(rc == 0 ? L("Adapter details loaded", "Сведения об адаптере загружены") : L("Could not read adapter details", "Не удалось прочитать сведения"), rc == 0 ? 1 : 2);
        break;
    case JK_PING:
        SetEdit(g_eTest, PrettyPing(text));
        UiStatus(U8ToW(text).substr(0, 60), text.rfind("ok", 0) == 0 ? 1 : 2);
        UiLogW(L("Ping: ", "Пинг: ") + U8ToW(text));
        break;
    case JK_RATE:
        SetEdit(g_eTest, text);
        UiStatus(rc == 0 ? L("Rate test finished", "Тест скорости завершён") : L("Rate test failed", "Тест скорости не удался"), rc == 0 ? 1 : 2);
        UiLogW(L("Rate test finished (rc=", "Тест скорости завершён (rc=") + std::to_wstring(rc) + L")");
        break;
    case JK_SRV:
        SetEdit(g_eOpt, PrettyServer(text));
        UiStatus(g_srvState == L"up" ? L("DNS cache server is running", "DNS-сервер запущен") : L("DNS cache server is not running", "DNS-сервер не запущен"),
                 g_srvState == L"up" ? 1 : 0);
        UiLogW(L("Server: ", "Сервер: ") + U8ToW(text));
        break;
    case JK_TIMER_ON:
    case JK_TIMER_OFF:
    case JK_TIMER_Q:
        g_timerVal = PrettyTimer(text);
        SetEdit(g_eOpt, U8ToW(text));
        UiStatus(std::wstring(kind == JK_TIMER_Q ? L("Timer resolution: ", "Разрешение таймера: ") : L("Timer set: ", "Таймер: ")) + g_timerVal, 1);
        UiLogW(L("Timer: ", "Таймер: ") + U8ToW(text));
        break;
    case JK_RUN:
        SetEdit(g_eOpt, text);
        UiStatus(rc == 0 ? L("Done", "Готово") : L("Command finished with errors", "Команда завершилась с ошибками"), rc == 0 ? 1 : 2);
        UiLog("---- output ----\r\n" + text);
        break;
    default:
        SetEdit(g_eInfo, text);
        UiStatus(rc == 0 ? L("Done", "Готово") : L("Operation failed", "Операция не удалась"), rc == 0 ? 1 : 2);
        UiLog(text);
        break;
    }
    InvalidateRect(g_hMain, nullptr, FALSE);
}

// ================================================================ init
static HINSTANCE g_hInst = nullptr;
static HBRUSH g_brField = nullptr, g_brInput = nullptr;
static std::wstring g_rootW;

// The engine keeps the active language code in <root>\lang-active\active.txt
// ("ru" or "en", Russian by default).
static void LoadLangFromRoot() {
    std::wstring p = g_rootW + L"\\lang-active\\active.txt";
    FILE* f = _wfopen(p.c_str(), L"rb");
    if (!f) return;
    char buf[32] = { 0 };
    size_t n = fread(buf, 1, sizeof(buf) - 1, f);
    fclose(f);
    std::string s(buf, n);
    for (auto& ch : s) ch = (char)tolower((unsigned char)ch);
    if (s.find("en") != std::string::npos) g_langRu = false;
    else if (s.find("ru") != std::string::npos) g_langRu = true;
}

static std::wstring DirOf(const std::wstring& path) {
    size_t p = path.find_last_of(L"\\/");
    return p == std::wstring::npos ? path : path.substr(0, p);
}

static bool FileExistsW(const std::wstring& p) {
    DWORD a = GetFileAttributesW(p.c_str());
    return a != INVALID_FILE_ATTRIBUTES && !(a & FILE_ATTRIBUTE_DIRECTORY);
}

// The engine lives next to the exe only in a source checkout layout:
// <root>\gui\bin\NetOptimize-GUI.exe. Walk up from the exe so the app also
// works when it is started by double-click from gui\bin.
static std::wstring FindRootDir() {
    wchar_t exe[MAX_PATH] = { 0 };
    GetModuleFileNameW(nullptr, exe, MAX_PATH);
    std::wstring probe = DirOf(exe);
    for (int i = 0; i < 5; ++i) {
        if (FileExistsW(probe + L"\\NetOptimize.ps1")) return probe;
        std::wstring up = DirOf(probe);
        if (up == probe || up.empty()) break;
        probe = up;
    }
    wchar_t cwd[MAX_PATH] = { 0 };
    GetCurrentDirectoryW(MAX_PATH, cwd);
    return cwd;
}

static void InitDpi(HWND h) {
    UINT dpi = 96;
    if (h) {
        typedef UINT(WINAPI* T_GetDpiForWindow)(HWND);
        static T_GetDpiForWindow pDpi = (T_GetDpiForWindow)(void*)GetProcAddress(
            GetModuleHandleW(L"user32.dll"), "GetDpiForWindow");
        if (pDpi) dpi = pDpi(h);
    } else {
        HDC dc = GetDC(nullptr);
        if (dc) { dpi = (UINT)GetDeviceCaps(dc, LOGPIXELSX); ReleaseDC(nullptr, dc); }
    }
    if (dpi < 72 || dpi > 480) dpi = 96;
    g_dpi = dpi;
    g_scale = dpi / 96.0f;
}

static void DarkTitle(HWND h) {
    HMODULE dwm = LoadLibraryW(L"dwmapi.dll");
    if (!dwm) return;
    typedef HRESULT(WINAPI* T_DwmSet)(HWND, DWORD, LPCVOID, DWORD);
    T_DwmSet p = (T_DwmSet)(void*)GetProcAddress(dwm, "DwmSetWindowAttribute");
    if (!p) return;
    BOOL on = TRUE;
    p(h, 20, &on, sizeof(on));
    p(h, 19, &on, sizeof(on));
    COLORREF cap = C_BG, txt = C_TEXT, bd = RGB(32, 34, 42);
    p(h, 35, &cap, sizeof(cap));
    p(h, 34, &bd, sizeof(bd));
    p(h, 36, &txt, sizeof(txt));
}

static HWND MakeEdit(int id, DWORD extra, bool mono) {
    HWND e = CreateWindowExW(0, L"EDIT", L"", WS_CHILD | WS_VISIBLE | extra,
                             0, 0, 10, 10, g_hMain, (HMENU)(INT_PTR)id, g_hInst, nullptr);
    if (!e) return nullptr;
    SendMessageW(e, WM_SETFONT, (WPARAM)(mono ? g_hMonoFont : g_hEditFont), TRUE);
    typedef HRESULT(WINAPI* T_SetTheme)(HWND, LPCWSTR, LPCWSTR);
    static T_SetTheme pTheme = (T_SetTheme)(void*)GetProcAddress(
        LoadLibraryW(L"uxtheme.dll"), "SetWindowTheme");
    if (pTheme) pTheme(e, L"DarkMode_Explorer", nullptr);
    return e;
}

static void CreateEdits() {
    DWORD one = ES_AUTOHSCROLL;
    DWORD multi = ES_MULTILINE | ES_READONLY | ES_AUTOVSCROLL | WS_VSCROLL | ES_NOHIDESEL;
    g_eDns1 = MakeEdit(E_DNS1, one, false);
    g_eDns2 = MakeEdit(E_DNS2, one, false);
    g_eMtu = MakeEdit(E_MTU, one, false);
    g_eHost = MakeEdit(E_HOST, one, false);
    g_eInfo = MakeEdit(E_INFO, multi, true);
    g_eTest = MakeEdit(E_TEST, multi, true);
    g_eOpt = MakeEdit(E_OPT, multi, true);
    g_eLog = MakeEdit(E_LOG, multi, true);
    SetWindowTextW(g_eDns1, L"1.1.1.1");
    SetWindowTextW(g_eDns2, L"1.0.0.1");
    SetWindowTextW(g_eMtu, L"1500");
    SetWindowTextW(g_eHost, L"1.1.1.1");
}

static void StartEngine() {
    char ver[64] = { 0 };
    if (!LoadCore()) {
        g_coreOk = false;
        UiStatus(L("netopt_core.dll was not found next to the exe", "netopt_core.dll не найден рядом с exe"), 2);
        UiLog("ERROR: could not load netopt_core.dll");
        return;
    }
    g_coreOk = true;
    fn_no_version(ver, sizeof(ver));
    g_version = U8ToW(ver);
    g_admin = fn_no_is_admin ? fn_no_is_admin() : 0;
    fn_no_init(WToU8(g_rootW).c_str());
    UiLogW(std::wstring(L"NetOptimize GUI ") + U8ToW(ver) +
           (g_admin ? L(" | administrator", " | администратор") : L(" | standard user", " | обычный пользователь")));
    UiStatus(g_admin ? L("Ready - administrator rights detected", "Готово - права администратора обнаружены") : L("Ready - run as administrator to apply changes", "Готово - запустите от администратора, чтобы менять настройки"),
             g_admin ? 1 : 0);
}

// ================================================================ commands
static void RunEngine(const std::string& args, const std::wstring& status) {
    Job j; j.kind = JK_RUN; j.a = args;
    PostJob(j);
    UiStatus(status, 0);
}

static void OnBtn(int id) {
    int ifx = SelIfIndex();
    std::wstring needSel = L("Select an adapter first", "Сначала выберите адаптер");
    switch (id) {
    case B_REFRESH: { Job j; j.kind = JK_REFRESH; PostJob(j); UiStatus(L("Refreshing adapters...", "Обновление адаптеров..."), 0); break; }
    case B_DETAILS:
        if (ifx < 0) { UiStatus(needSel, 2); break; }
        { Job j; j.kind = JK_INFO; j.ifindex = ifx; PostJob(j); UiStatus(L("Reading adapter details...", "Чтение сведений об адаптере..."), 0); }
        break;
    case B_RENEW: { Job j; j.kind = JK_RENEW; PostJob(j); UiStatus(L("Renewing DHCP lease...", "Обновление аренды DHCP..."), 0); break; }
    case B_FLUSH: { Job j; j.kind = JK_FLUSH; PostJob(j); UiStatus(L("Flushing the DNS cache...", "Очистка DNS-кэша..."), 0); break; }
    case B_SETDNS: {
        if (ifx < 0) { UiStatus(needSel, 2); break; }
        std::string d1 = GetTextU8(g_eDns1), d2 = GetTextU8(g_eDns2);
        if (d1.empty()) { UiStatus(L("Enter a primary DNS address", "Введите основной DNS-адрес"), 2); break; }
        Job j; j.kind = JK_SETDNS; j.ifindex = ifx; j.a = d1; j.b = d2;
        PostJob(j);
        UiStatus(L("Applying DNS servers...", "Применение DNS-серверов..."), 0);
        break; }
    case B_RESETDNS: {
        if (ifx < 0) { UiStatus(needSel, 2); break; }
        Job j; j.kind = JK_RESETDNS; j.ifindex = ifx; PostJob(j);
        UiStatus(L("Returning DNS to DHCP...", "Возврат DNS к DHCP..."), 0);
        break; }
    case B_SETMTU: {
        if (ifx < 0) { UiStatus(needSel, 2); break; }
        int mtu = atoi(GetTextU8(g_eMtu).c_str());
        if (mtu < 576 || mtu > 9000) { UiStatus(L("MTU must be between 576 and 9000", "MTU должен быть от 576 до 9000"), 2); break; }
        Job j; j.kind = JK_SETMTU; j.ifindex = ifx; j.mtu = mtu; PostJob(j);
        UiStatus(L("Setting MTU...", "Установка MTU..."), 0);
        break; }
    case B_RESETMTU:
        if (ifx < 0) { UiStatus(needSel, 2); break; }
        { Job j; j.kind = JK_RESETMTU; j.ifindex = ifx; PostJob(j); UiStatus(L("Resetting MTU to 1500...", "Сброс MTU к 1500..."), 0); }
        break;
    case B_ENABLE:
        if (ifx < 0) { UiStatus(needSel, 2); break; }
        { Job j; j.kind = JK_ENABLE; j.ifindex = ifx; PostJob(j); UiStatus(L("Enabling adapter...", "Включение адаптера..."), 0); }
        break;
    case B_DISABLE:
        if (ifx < 0) { UiStatus(needSel, 2); break; }
        { Job j; j.kind = JK_DISABLE; j.ifindex = ifx; PostJob(j); UiStatus(L("Disabling adapter...", "Отключение адаптера..."), 0); }
        break;
    case B_PING: {
        std::string host = GetTextU8(g_eHost);
        if (host.empty()) host = "1.1.1.1";
        Job j; j.kind = JK_PING; j.a = host; j.count = 5;
        PostJob(j);
        UiStatus(L("Pinging...", "Пинг..."), 0);
        g_timerVal = g_timerVal;
        break; }
    case B_HOST1: SetWindowTextW(g_eHost, L"1.1.1.1"); SetFocus(g_eHost); break;
    case B_HOST2: SetWindowTextW(g_eHost, L"8.8.8.8"); SetFocus(g_eHost); break;
    case B_HOST3: SetWindowTextW(g_eHost, L"google.com"); SetFocus(g_eHost); break;
    case B_RATE: { Job j; j.kind = JK_RATE; PostJob(j); UiStatus(L("Running the rate test (up to a minute)...", "Тест скорости (до минуты)..."), 0); break; }
    case B_NETTEST: RunEngine("-Action\nmonitor", L("Running the network test...", "Тест сети...")); break;
    case B_OPTIMIZE: RunEngine("-Action\nstep1\n-Yes", L("Applying the optimization profile...", "Применение профиля оптимизации...")); break;
    case B_FINETUNE: RunEngine("-Action\nfinetune\n-Yes", L("Applying fine-tune...", "Применение тонкой настройки...")); break;
    case B_GAME: RunEngine("-Action\ngame\n-Yes", L("Starting game mode...", "Включение игрового режима...")); break;
    case B_RESTORE: {
        std::wstring bat = g_rootW + L"\\1-Optimize.bat";
        HINSTANCE r = ShellExecuteW(nullptr, L"open", bat.c_str(), nullptr, g_rootW.c_str(), SW_SHOWNORMAL);
        UiStatus((INT_PTR)r > 32 ? L("Opened the restore launcher", "Открыт мастер восстановления") : L("Could not open 1-Optimize.bat", "Не удалось открыть 1-Optimize.bat"), (INT_PTR)r > 32 ? 1 : 2);
        UiLogW(L("Restore: opened 1-Optimize.bat", "Восстановление: открыт 1-Optimize.bat"));
        break; }
    case B_TIMER_ON: { Job j; j.kind = JK_TIMER_ON; PostJob(j); UiStatus(L("Raising timer resolution...", "Повышение разрешения таймера..."), 0); break; }
    case B_TIMER_OFF: { Job j; j.kind = JK_TIMER_OFF; PostJob(j); UiStatus(L("Restoring timer resolution...", "Возврат разрешения таймера..."), 0); break; }
    case B_TIMER_Q: { Job j; j.kind = JK_TIMER_Q; PostJob(j); UiStatus(L("Reading timer resolution...", "Чтение разрешения таймера..."), 0); break; }
    case B_SRV_START: { Job j; j.kind = JK_SRV; j.a = "start"; PostJob(j); UiStatus(L("Starting the DNS cache server...", "Запуск DNS-сервера..."), 0); break; }
    case B_SRV_STOP: { Job j; j.kind = JK_SRV; j.a = "stop"; PostJob(j); UiStatus(L("Stopping the DNS cache server...", "Остановка DNS-сервера..."), 0); break; }
    case B_SRV_STATUS: { Job j; j.kind = JK_SRV; j.a = "status"; PostJob(j); UiStatus(L("Checking the server...", "Проверка сервера..."), 0); break; }
    case B_LOG_COPY: {
        if (!g_eLog) break;
        int len = GetWindowTextLengthW(g_eLog);
        if (len <= 0) { UiStatus(L"The log is empty", 0); break; }
        std::wstring buf(len + 1, L'\0');
        GetWindowTextW(g_eLog, &buf[0], len + 1);
        buf.resize(wcslen(buf.c_str()));
        if (OpenClipboard(g_hMain)) {
            EmptyClipboard();
            size_t bytes = (buf.size() + 1) * sizeof(wchar_t);
            HGLOBAL mem = GlobalAlloc(GMEM_MOVEABLE, bytes);
            if (mem) {
                void* p = GlobalLock(mem);
                if (p) { memcpy(p, buf.c_str(), bytes); GlobalUnlock(mem); SetClipboardData(CF_UNICODETEXT, mem); }
            }
            CloseClipboard();
        }
        UiStatus(L("Activity log copied to the clipboard", "Журнал скопирован в буфер обмена"), 1);
        break; }
    case B_LOG_CLEAR: if (g_eLog) SetWindowTextW(g_eLog, L""); UiStatus(L("Log cleared", "Журнал очищен"), 0); break;
    case B_LANG_RU:
        g_langRu = true;
        ApplyLang(g_hMain);
        RunEngine("-Action\nlang\n-Lang\nru", L("Switching the engine to Russian...", "Переключение движка на русский..."));
        break;
    case B_LANG_EN:
        g_langRu = false;
        ApplyLang(g_hMain);
        RunEngine("-Action\nlang\n-Lang\nen", L("Switching the engine to English...", "Переключение движка на английский..."));
        break;
    default: break;
    }
    InvalidateRect(g_hMain, nullptr, FALSE);
}

// ================================================================ hit testing
static int BtnAt(int x, int y) {
    for (auto& b : g_btns) if (b.rc.has(x, y)) return b.id;
    return 0;
}
static int NavAt(int x, int y) {
    for (int i = 0; i < (int)g_nav.size(); ++i) if (g_nav[i].rc.has(x, y)) return i;
    return -1;
}
static int RowAt(int x, int y) {
    if (g_page != PG_CONN || !g_listArea.has(x, y)) return -1;
    int i = (y - g_listArea.y - S(4)) / RowHeight() + g_scroll;
    if (i < 0 || i >= (int)g_adapters.size()) return -1;
    return i;
}

// ================================================================ window proc
static LRESULT CALLBACK WndProc(HWND h, UINT msg, WPARAM w, LPARAM l) {
    switch (msg) {
    case WM_CREATE: {
        g_hMain = h;
        g_hInst = (HINSTANCE)GetWindowLongPtrW(h, GWLP_HINSTANCE);
        InitDpi(h);
        InitFonts();
        g_brField = CreateSolidBrush(C_FIELD);
        g_brInput = CreateSolidBrush(C_INPUT);
        g_rootW = FindRootDir();
        LoadLangFromRoot();
        UiStatus(L("Starting up...", "Запуск..."), 0);
        CreateEdits();
        StartEngine();
        Layout(h);
        ApplyEdits(h);
        g_worker = std::thread(WorkerLoop);
        Job r; r.kind = JK_REFRESH; PostJob(r);
        Job t; t.kind = JK_TIMER_Q; PostJob(t);
        Job s; s.kind = JK_SRV; s.a = "status"; PostJob(s);
        return 0;
    }
    case WM_SIZE:
        if (w != SIZE_MINIMIZED) { Layout(h); ApplyEdits(h); InvalidateRect(h, nullptr, FALSE); }
        return 0;
    case WM_GETMINMAXINFO: {
        MINMAXINFO* mm = (MINMAXINFO*)l;
        mm->ptMinTrackSize.x = S(1060);
        mm->ptMinTrackSize.y = S(700);
        return 0;
    }
    case WM_ERASEBKGND:
        return 1;
    case WM_PAINT: {
        PAINTSTRUCT ps;
        HDC dc = BeginPaint(h, &ps);
        PaintWindow(h, dc);
        EndPaint(h, &ps);
        return 0;
    }
    case WM_CTLCOLOREDIT: {
        HDC dc = (HDC)w;
        SetTextColor(dc, C_TEXT);
        SetBkColor(dc, C_FIELD);
        return (LRESULT)(g_brField ? g_brField : GetStockObject(BLACK_BRUSH));
    }
    case WM_CTLCOLORSTATIC: {
        HDC dc = (HDC)w;
        SetTextColor(dc, RGB(214, 219, 231));
        SetBkColor(dc, C_INPUT);
        return (LRESULT)(g_brInput ? g_brInput : GetStockObject(BLACK_BRUSH));
    }
    case WM_COMMAND: {
        int id = LOWORD(w), code = HIWORD(w);
        if (code == EN_SETFOCUS) { g_editFocus = (HWND)l; g_focusId = id; InvalidateRect(h, nullptr, FALSE); }
        else if (code == EN_KILLFOCUS) { if (g_editFocus == (HWND)l) g_editFocus = nullptr; InvalidateRect(h, nullptr, FALSE); }
        else if (code == BN_CLICKED) OnBtn(id);
        return 0;
    }
    case WM_MOUSEMOVE: {
        int x = GET_X_LPARAM(l), y = GET_Y_LPARAM(l);
        int hb = BtnAt(x, y);
        int hn = NavAt(x, y);
        int hr = RowAt(x, y);
        if (hb != g_hoverBtn || hn != g_hoverNav || hr != g_hoverRow) {
            g_hoverBtn = hb; g_hoverNav = hn; g_hoverRow = hr;
            InvalidateRect(h, nullptr, FALSE);
        }
        if (!g_tracking) {
            TRACKMOUSEEVENT tme = { sizeof(tme), TME_LEAVE, h, 0 };
            TrackMouseEvent(&tme);
            g_tracking = true;
        }
        return 0;
    }
    case WM_MOUSELEAVE:
        g_tracking = false;
        g_hoverBtn = 0; g_hoverNav = -1; g_hoverRow = -1;
        InvalidateRect(h, nullptr, FALSE);
        return 0;
    case WM_SETCURSOR:
        if (LOWORD(l) == HTCLIENT) {
            POINT p; GetCursorPos(&p); ScreenToClient(h, &p);
            bool hand = BtnAt(p.x, p.y) != 0 || NavAt(p.x, p.y) >= 0 || RowAt(p.x, p.y) >= 0;
            SetCursor(LoadCursorW(nullptr, hand ? IDC_HAND : IDC_ARROW));
            return TRUE;
        }
        break;
    case WM_LBUTTONDOWN: {
        int x = GET_X_LPARAM(l), y = GET_Y_LPARAM(l);
        int id = BtnAt(x, y);
        g_pressedBtn = id;
        int hn = NavAt(x, y);
        if (hn >= 0 && g_nav[hn].page != g_page) {
            g_page = g_nav[hn].page;
            g_pressedBtn = 0;
            Layout(h);
            ApplyEdits(h);
        }
        int r = RowAt(x, y);
        if (r >= 0) { g_sel = r; EnsureSelVisible(); }
        InvalidateRect(h, nullptr, FALSE);
        return 0;
    }
    case WM_LBUTTONUP: {
        int x = GET_X_LPARAM(l), y = GET_Y_LPARAM(l);
        int pressed = g_pressedBtn;
        g_pressedBtn = 0;
        if (pressed && BtnAt(x, y) == pressed) OnBtn(pressed);
        else InvalidateRect(h, nullptr, FALSE);
        return 0;
    }
    case WM_MOUSEWHEEL: {
        if (g_page == PG_CONN) {
            POINT p; p.x = GET_X_LPARAM(l); p.y = GET_Y_LPARAM(l);
            ScreenToClient(h, &p);
            if (g_listArea.has(p.x, p.y) && (int)g_adapters.size() > VisibleRows()) {
                int delta = GET_WHEEL_DELTA_WPARAM(w);
                g_scroll -= (delta > 0 ? 2 : -2);
                int maxScroll = (int)g_adapters.size() - VisibleRows();
                if (g_scroll > maxScroll) g_scroll = maxScroll;
                if (g_scroll < 0) g_scroll = 0;
                InvalidateRect(h, nullptr, FALSE);
                return 0;
            }
        }
        break;
    }
    case WM_NETOPT_RESULT: {
        std::queue<JobResult> local;
        { std::lock_guard<std::mutex> lk(g_m); std::swap(local, g_results); }
        while (!local.empty()) { UiOnResult(local.front().kind, local.front().rc, local.front().text); local.pop(); }
        return 0;
    }
    case WM_DESTROY:
        g_stop = true;
        g_cv.notify_all();
        if (g_worker.joinable()) g_worker.join();
        PostQuitMessage(0);
        return 0;
    }
    return DefWindowProcW(h, msg, w, l);
}

// ================================================================ selftest + entry
static int SelfTest() {
    if (!LoadCore()) {
        FILE* f = fopen("selftest.txt", "w");
        if (f) { fputs("core-load-failed\n", f); fclose(f); }
        return 1;
    }
    char buf[65536];
    std::string out;
    fn_no_version(buf, sizeof(buf)); out += "version=" + std::string(buf) + "\n";
    out += "admin=" + std::to_string(fn_no_is_admin ? fn_no_is_admin() : 0) + "\n";
    fn_no_adapters(buf, sizeof(buf)); out += "adapters=" + std::string(buf) + "\n";
    fn_no_ping("1.1.1.1", 3, buf, sizeof(buf)); out += "ping=" + std::string(buf) + "\n";
    fn_no_server("status", buf, sizeof(buf)); out += "server=" + std::string(buf) + "\n";
    FILE* f = fopen("selftest.txt", "w");
    if (f) { fputs(out.c_str(), f); fclose(f); }
    // Also drop a copy next to the exe, so the result is easy to find no matter
    // which working directory the app was started from.
    wchar_t exePath[MAX_PATH] = { 0 };
    DWORD n = GetModuleFileNameW(nullptr, exePath, MAX_PATH);
    if (n > 0 && n < MAX_PATH) {
        std::wstring p(exePath, n);
        size_t cut = p.find_last_of(L"\\/");
        if (cut != std::wstring::npos) {
            p = p.substr(0, cut + 1) + L"selftest.txt";
            FILE* f2 = _wfopen(p.c_str(), L"w");
            if (f2) { fputs(out.c_str(), f2); fclose(f2); }
        }
    }
    return 0;
}

static int RunApp() {
    SetProcessDPIAware();
    InitDpi(nullptr);
    GdiplusStartupInput gi;
    ULONG_PTR token = 0;
    if (GdiplusStartup(&token, &gi, nullptr) != Ok) return 1;

    g_hInst = GetModuleHandleW(nullptr);
    WNDCLASSW wc = {};
    wc.lpfnWndProc = WndProc;
    wc.hInstance = g_hInst;
    wc.lpszClassName = L"NetOptimizeGUI3";
    wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    wc.hbrBackground = CreateSolidBrush(C_BG);
    RegisterClassW(&wc);

    HWND hWnd = CreateWindowExW(0, L"NetOptimizeGUI3", L"NetOptimize 3.1.1",
                                WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN,
                                CW_USEDEFAULT, CW_USEDEFAULT, S(1180), S(790),
                                nullptr, nullptr, g_hInst, nullptr);
    if (!hWnd) return 1;
    DarkTitle(hWnd);
    ShowWindow(hWnd, SW_SHOWNORMAL);
    UpdateWindow(hWnd);

    MSG msg;
    while (GetMessageW(&msg, nullptr, 0, 0)) { TranslateMessage(&msg); DispatchMessageW(&msg); }
    GdiplusShutdown(token);
    return (int)msg.wParam;
}

static bool HasSwitch(const wchar_t* flag) {
    int argc = 0;
    LPWSTR* argv = CommandLineToArgvW(GetCommandLineW(), &argc);
    bool hit = false;
    if (argv) {
        for (int i = 1; i < argc && !hit; ++i)
            if (wcsncmp(argv[i], flag, wcslen(flag)) == 0) hit = true;
        LocalFree(argv);
    }
    return hit;
}

int WINAPI wmain(int argc, wchar_t** argv) {
    for (int i = 1; i < argc; ++i)
        if (wcsncmp(argv[i], L"--selftest", 10) == 0) return SelfTest();
    return RunApp();
}

// The binary links with the GUI subsystem, so Windows calls WinMain and never
// wmain. Command line switches have to be checked here as well.
int WINAPI WinMain(HINSTANCE, HINSTANCE, LPSTR, int) {
    if (HasSwitch(L"--selftest")) return SelfTest();
    return RunApp();
}
