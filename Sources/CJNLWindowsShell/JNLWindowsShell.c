#include "Shell.h"
#include <roapi.h>
#include <windows.ui.viewmanagement.h>
#pragma comment(lib, "runtimeobject.lib")

// WinUI AccentFillColorDefaultBrush uses AccentLight2 on dark surfaces
// and AccentDark1 on light ones. DWM colorization alone is the frame tint.
static BOOL system_accent(BOOL dark, DWORD *rgb) {
    static const WCHAR name[] = L"Windows.UI.ViewManagement.UISettings";
    static const IID settings3 = {0x03021be4,0x5254,0x4781,{0x81,0x94,0x51,0x68,0xf7,0xd0,0x6d,0x7b}};
    HSTRING_HEADER header;
    HSTRING type;
    IInspectable *instance = NULL;
    __x_ABI_CWindows_CUI_CViewManagement_CIUISettings3 *settings = NULL;
    struct __x_ABI_CWindows_CUI_CColor color;
    HRESULT hr = WindowsCreateStringReference(name, ARRAYSIZE(name)-1, &header, &type);
    if (SUCCEEDED(hr)) hr = RoActivateInstance(type, &instance);
    if (SUCCEEDED(hr)) hr = instance->lpVtbl->QueryInterface(instance, &settings3, (void **)&settings);
    if (SUCCEEDED(hr)) hr = settings->lpVtbl->GetColorValue(settings,
        dark ? UIColorType_AccentLight2 : UIColorType_AccentDark1, &color);
    if (SUCCEEDED(hr)) *rgb = RGB(color.B, color.G, color.R);
    if (settings) settings->lpVtbl->Release(settings);
    if (instance) instance->lpVtbl->Release(instance);
    return SUCCEEDED(hr);
}

#define CLASS_NAME L"JiGuang.NegativeLab.Shell.v1"
#define COPY_PATHS 0x4a4e4c31
#define PERSONALIZE L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize"

JNLShell shell;
static UINT taskbarCreated;
static BOOL closing;
static BOOL browserReady;
static BOOL isolated;

void jnl_wake(void) { PostMessageW(shell.hwnd, WM_APP + 3, 0, 0); }

void jnl_keep_awake(int32_t active) {
    SetThreadExecutionState(ES_CONTINUOUS | (active ? ES_SYSTEM_REQUIRED : 0));
}

void jnl_attention(void) {
    FLASHWINFO info = { sizeof(info), shell.hwnd, FLASHW_TRAY, 2, 0 };
    if (GetForegroundWindow() != shell.hwnd) FlashWindowEx(&info);
}

static DWORD setting(LPCWSTR key, LPCWSTR name, DWORD fallback) {
    DWORD result, size = sizeof(result);
    return RegGetValueW(HKEY_CURRENT_USER, key, name, RRF_RT_REG_DWORD, NULL,
                        &result, &size) == ERROR_SUCCESS ? result : fallback;
}

static LSTATUS save(LPCWSTR key, LPCWSTR name, DWORD type, const void *data, DWORD bytes) {
    return RegSetKeyValueW(HKEY_CURRENT_USER, key, name, type, data, bytes);
}

JNLTheme jnl_theme(void) { return shell.theme; }

void apply_theme(void) {
    HIGHCONTRASTW contrast = {sizeof(contrast)};
    SystemParametersInfoW(SPI_GETHIGHCONTRAST, sizeof(contrast), &contrast, 0);
    BOOL high = !!(contrast.dwFlags & HCF_HIGHCONTRASTON);
    BOOL animations = TRUE;
    SystemParametersInfoW(SPI_GETCLIENTAREAANIMATION, 0, &animations, 0);
    BOOL dark = shell.theme.mode == 2 ? !setting(PERSONALIZE, L"AppsUseLightTheme", 1) : shell.theme.mode == 0;
    if (high) {
        COLORREF color = GetSysColor(COLOR_WINDOW);
        dark = GetRValue(color) + GetGValue(color) + GetBValue(color) < 384;
    }
    DWORD accent = 0;
    BOOL opaque;
    if (high || (!system_accent(dark, &accent) && FAILED(DwmGetColorizationColor(&accent, &opaque)))) {
        COLORREF color = GetSysColor(COLOR_HIGHLIGHT);
        accent = RGB(GetBValue(color), GetGValue(color), GetRValue(color));
    }
    BOOL transparent = !high && setting(PERSONALIZE, L"EnableTransparency", 1);
    // Numeric attributes keep this buildable on the Windows 10 SDK.
    int corners = shell.fullscreen ? 1 : 2; // DWMWCP_DONOTROUND / ROUND
    DwmSetWindowAttribute(shell.hwnd, 20, &dark, sizeof(dark));
    shell.integrated = SUCCEEDED(DwmSetWindowAttribute(shell.hwnd, 33, &corners, sizeof(corners)));
    // DWM cannot supply material outside the virtual desktop. Even a
    // successful PrintWindow would show white in the off-screen portion.
    BOOL offscreen = shell.mode == SMOKE &&
        (GetSystemMetrics(SM_CXSCREEN) < 1600 || GetSystemMetrics(SM_CYSCREEN) < 1000);
    BOOL useMaterial = transparent && !offscreen;
    int backdrop = useMaterial ? 2 : 1; // DWMSBT_MAINWINDOW / NONE
    HRESULT hr = DwmSetWindowAttribute(shell.hwnd, 38, &backdrop, sizeof(backdrop));
    if (shell.integrated && FAILED(hr)) { // Windows 11 build 22000
        hr = DwmSetWindowAttribute(shell.hwnd, 1029, &useMaterial, sizeof(useMaterial));
    }
    BOOL mica = shell.integrated && useMaterial && SUCCEEDED(hr);
    MARGINS margins = mica ? (MARGINS){-1, -1, -1, -1} : (MARGINS){0};
    if (FAILED(DwmExtendFrameIntoClientArea(shell.hwnd, &margins))) mica = FALSE;
    shell.theme = (JNLTheme){shell.theme.mode, dark, high, transparent, animations, mica, shell.fullscreen, accent & 0xffffff,
        (int32_t)setting(L"Software\\Microsoft\\Accessibility", L"TextScaleFactor", 100)};
    InvalidateRect(shell.hwnd, NULL, TRUE);
    if (shell.ready) shell.notify(shell.context, "theme", NULL, NULL);
}

int32_t jnl_set_theme(int32_t mode) {
    if (shell.mode == NORMAL && !isolated) {
        LSTATUS result = save(SETTINGS, L"Theme", REG_DWORD, &mode, sizeof(mode));
        if (result) return HRESULT_FROM_WIN32(result);
    }
    shell.theme.mode = mode;
    apply_theme();
    return S_OK;
}

// The order of InterfaceLanguage; 0 follows Windows.
static const struct { LPCWSTR tag; LANGID id; LPCWSTR windows; } languages[] = {
    {NULL}, {L"zh-Hans", MAKELANGID(LANG_CHINESE, SUBLANG_CHINESE_SIMPLIFIED), L"zh-CN\0"},
    {L"en", MAKELANGID(LANG_ENGLISH, SUBLANG_ENGLISH_US), L"en-US\0"},
    {L"zh-Hant", MAKELANGID(LANG_CHINESE, SUBLANG_CHINESE_TRADITIONAL), L"zh-TW\0"},
    {L"ja", MAKELANGID(LANG_JAPANESE, SUBLANG_JAPANESE_JAPAN), L"ja-JP\0"},
};
static int language = 1;

int32_t jnl_set_language(int32_t value) {
    if (value < 0 || value >= (int32_t)ARRAYSIZE(languages)) return E_INVALIDARG;
    if (shell.mode != NORMAL || isolated) return S_OK;
    return HRESULT_FROM_WIN32(save(SETTINGS, L"Language", REG_DWORD, &value, sizeof(value)));
}

int32_t jnl_restart(void) {
    static WCHAR program[32768], command[32768 + 64];
    if (shell.mode != NORMAL) return E_ACCESSDENIED;
    DWORD length = GetModuleFileNameW(NULL, program, ARRAYSIZE(program));
    if (!length || length == ARRAYSIZE(program)) return last_error();
    swprintf(command, ARRAYSIZE(command), L"\"%ls\" --after %lu", program, GetCurrentProcessId());
    STARTUPINFOW startup = {sizeof(startup)};
    PROCESS_INFORMATION process;
    if (!CreateProcessW(program, command, NULL, NULL, FALSE, 0, NULL, NULL, &startup, &process)) return last_error();
    AllowSetForegroundWindow(process.dwProcessId);
    CloseHandle(process.hThread);
    CloseHandle(process.hProcess);
    return S_OK;
}

void jnl_wait_for_exit(uint32_t id) {
    HANDLE process = OpenProcess(SYNCHRONIZE, FALSE, id);
    if (!process) return;
    WaitForSingleObject(process, 90000);
    CloseHandle(process);
}

LPCWSTR interface_language(void) { return languages[language].tag; }

// Before any text is loaded: messages, notifications and the web UI agree.
static void apply_language(void) {
    DWORD chosen = shell.mode == NORMAL && !isolated ? setting(SETTINGS, L"Language", 0) : 0;
    WCHAR review[8];
    DWORD count = shell.review ? GetEnvironmentVariableW(L"JNL_REVIEW_LANGUAGE", review, ARRAYSIZE(review)) : 0;
    if (count && count < ARRAYSIZE(review)) {
        if (!wcscmp(review, L"zh")) chosen = 1;
        for (DWORD i = 1; i < ARRAYSIZE(languages); i++) if (!wcscmp(review, languages[i].tag)) chosen = i;
    }
    if (chosen && chosen < ARRAYSIZE(languages)) {
        // File dialogs follow as well when Windows has the language.
        ULONG used = 1;
        SetProcessPreferredUILanguages(MUI_LANGUAGE_NAME, languages[chosen].windows, &used);
        language = (int)chosen;
    } else {
        LANGID system = GetUserDefaultUILanguage();
        WORD region = SUBLANGID(system);
        if (PRIMARYLANGID(system) == LANG_JAPANESE) language = 4;
        else if (PRIMARYLANGID(system) != LANG_CHINESE) language = 2;
        else language = region == SUBLANG_CHINESE_TRADITIONAL || region == SUBLANG_CHINESE_HONGKONG ||
            region == SUBLANG_CHINESE_MACAU ? 3 : 1;
    }
    SetThreadUILanguage(languages[language].id);
}

static void save_placement(void) {
    if (isolated || shell.mode != NORMAL || shell.fullscreen) return;
    WINDOWPLACEMENT placement = {sizeof(placement)};
    MONITORINFOEXW monitor = {sizeof(monitor)};
    if (!GetWindowPlacement(shell.hwnd, &placement) ||
        !GetMonitorInfoW(MonitorFromWindow(shell.hwnd, MONITOR_DEFAULTTONEAREST), (MONITORINFO *)&monitor)) return;
    if (placement.showCmd == SW_SHOWMINIMIZED)
        placement.showCmd = placement.flags & WPF_RESTORETOMAXIMIZED ? SW_SHOWMAXIMIZED : SW_SHOWNORMAL;
    save(SETTINGS, L"Display", REG_SZ, monitor.szDevice, (DWORD)(wcslen(monitor.szDevice) + 1)*sizeof(WCHAR));
    save(SETTINGS L"\\Placement", monitor.szDevice, REG_BINARY, &placement, sizeof(placement));
}

static BOOL CALLBACK restore_monitor(HMONITOR handle, HDC dc, LPRECT area, LPARAM target) {
    MONITORINFOEXW monitor = {sizeof(monitor)};
    if (!GetMonitorInfoW(handle, (MONITORINFO *)&monitor) || wcscmp(monitor.szDevice, (LPCWSTR)target))
        return TRUE;
    WINDOWPLACEMENT placement;
    DWORD bytes = sizeof(placement);
    RECT intersection;
    if (RegGetValueW(HKEY_CURRENT_USER, SETTINGS L"\\Placement", monitor.szDevice, RRF_RT_REG_BINARY,
                     NULL, &placement, &bytes) == ERROR_SUCCESS && bytes == sizeof(placement) &&
        IntersectRect(&intersection, &placement.rcNormalPosition, area)) {
        placement.length = sizeof(placement);
        placement.flags = 0;
        placement.showCmd = placement.showCmd == SW_SHOWMAXIMIZED ? SW_SHOWMAXIMIZED : SW_SHOWNORMAL;
        if (SetWindowPlacement(shell.hwnd, &placement)) return FALSE;
    }
    return TRUE;
}

static void show_window(void) {
    if (shell.mode == SELF_TEST) return;
    if (shell.mode == SMOKE || shell.review) {
        int w = shell.review ? MulDiv(1440, shell.scale, 100) : 1600;
        int h = shell.review ? MulDiv(900, shell.scale, 100) : 1000;
        SetWindowPos(shell.hwnd, NULL, 0, 0, w, h, SWP_NOZORDER | SWP_SHOWWINDOW | SWP_NOACTIVATE);
    } else {
        WCHAR device[CCHDEVICENAME];
        DWORD size = sizeof(device);
        if (!isolated && RegGetValueW(HKEY_CURRENT_USER, SETTINGS, L"Display", RRF_RT_REG_SZ, NULL,
                         device, &size) == ERROR_SUCCESS)
            EnumDisplayMonitors(NULL, NULL, restore_monitor, (LPARAM)device);
        if (!IsWindowVisible(shell.hwnd)) {
            // Fit the initial rectangle to the working area, including on
            // smaller laptops where the default 1440 x 920 would hide controls.
            MONITORINFO info = {sizeof(info)};
            if (GetMonitorInfoW(MonitorFromWindow(shell.hwnd, MONITOR_DEFAULTTONEAREST), &info)) {
                RECT r = info.rcWork;
                int width = r.right - r.left, height = r.bottom - r.top;
                UINT dpi = GetDpiForWindow(shell.hwnd);
                int w = min(width, MulDiv(1440, dpi, 96));
                int h = min(height, MulDiv(920, dpi, 96));
                SetWindowPos(shell.hwnd, NULL, r.left + (width-w)/2, r.top + (height-h)/2,
                             w, h, SWP_NOACTIVATE | SWP_NOZORDER);
            }
            ShowWindow(shell.hwnd, SW_SHOWNORMAL);
        }
    }
    UpdateWindow(shell.hwnd);
}

int32_t jnl_window(int32_t action) {
    HWND w = shell.hwnd;
    if (action == 3) {
        // host.close is the UI's acknowledgement after its protection check.
        // Sending WM_CLOSE here would ask it to confirm again.
        if (shell.mode != NORMAL) return E_ACCESSDENIED;
        jnl_finish(1);
        return S_OK;
    }
    if (action == 4 || (shell.fullscreen && (action == 1 || action == 2))) {
        MONITORINFO info = {sizeof(info)};
        if (!GetMonitorInfoW(MonitorFromWindow(w, MONITOR_DEFAULTTONEAREST), &info)) return last_error();
        if (!shell.fullscreen) {
            shell.prior.length = sizeof(shell.prior);
            if (!GetWindowPlacement(w, &shell.prior)) return last_error();
            shell.fullscreen = TRUE;
            SetWindowLongPtrW(w, GWL_STYLE, GetWindowLongPtrW(w, GWL_STYLE) & ~WS_OVERLAPPEDWINDOW);
            RECT r = info.rcMonitor;
            SetWindowPos(w, HWND_TOP, r.left, r.top, r.right-r.left, r.bottom-r.top, SWP_FRAMECHANGED);
        } else {
            // WM_NCCALCSIZE must see the restored caption layout while
            // SetWindowPlacement recalculates the client rectangle.
            shell.fullscreen = FALSE;
            SetWindowLongPtrW(w, GWL_STYLE, GetWindowLongPtrW(w, GWL_STYLE) | WS_OVERLAPPEDWINDOW);
            SetWindowPlacement(w, &shell.prior);
            SetWindowPos(w, NULL, 0, 0, 0, 0, SWP_NOSIZE | SWP_NOMOVE | SWP_NOZORDER | SWP_FRAMECHANGED);
        }
        apply_theme();
    }
    if (action != 4) ShowWindow(w, action == 0 ? SW_MINIMIZE : action == 1 ? SW_MAXIMIZE : SW_RESTORE);
    return S_OK;
}

void fail(LPCWSTR step, HRESULT hr) {
    if (closing) return;
    WCHAR text[1024];
    swprintf(text, ARRAYSIZE(text), L"%ls (HRESULT 0x%08lX)", step, (unsigned long)hr);
    if (shell.mode == NORMAL && !isolated) MessageBoxW(shell.hwnd, text, APP, MB_ICONERROR);
    else shell.notify(shell.context, "failure", text, NULL);
    jnl_finish(0);
}

void jnl_report_error(LPCWSTR message) {
    if (shell.mode == NORMAL && !isolated) MessageBoxW(shell.hwnd, message, APP, MB_ICONERROR);
    else shell.notify(shell.context, "failure", message, NULL);
    jnl_finish(0);
}

void jnl_finish(int32_t success) {
    closing = TRUE;
    if (shell.hwnd) PostMessageW(shell.hwnd, WEB_EXIT, !success, 0);
}

// The watchdog guards WebView2 startup alone. Keep shell.ready false
// until Studio can receive imports, drops and interactive close requests.
void jnl_browser_ready(void) {
    browserReady = TRUE;
    KillTimer(shell.hwnd, TIMEOUT_TIMER);
}

void jnl_ready(void) {
    if (shell.ready) return;
    shell.ready = TRUE;
    KillTimer(shell.hwnd, TIMEOUT_TIMER);
    if (shell.mode == SMOKE) {
        SetTimer(shell.hwnd, TIMEOUT_TIMER, 45000, NULL);
        if (shell.review) {
            // A separate Windows.Graphics.Capture process reads this HWND.
            // Announce readiness only after WebView2 has signalled ui.ready.
            SetPropW(shell.hwnd, L"JNL.ReviewReady", (HANDLE)1);
        } else SetTimer(shell.hwnd, CAPTURE_TIMER, 1200, NULL);
    }
}

static LRESULT CALLBACK window_proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    if (shell.overlay && !shell.fullscreen) {
        // Keep the system resize border, remove the caption inset only. DWM
        // owns the original caption controls, including HTMAXBUTTON and Snap.
        if (msg == WM_NCCALCSIZE && wp) {
            RECT *client = &((NCCALCSIZE_PARAMS *)lp)->rgrc[0];
            UINT dpi = GetDpiForWindow(hwnd);
            int pad = GetSystemMetricsForDpi(SM_CXPADDEDBORDER, dpi);
            int x = GetSystemMetricsForDpi(SM_CXSIZEFRAME, dpi) + pad;
            int y = GetSystemMetricsForDpi(SM_CYSIZEFRAME, dpi) + pad;
            client->left += x;
            client->right -= x;
            client->bottom -= y;
            client->top += IsZoomed(hwnd) ? y : 0;
            return 0;
        }
        LRESULT result;
        if (DwmDefWindowProc(hwnd, msg, wp, lp, &result)) return result;
        if (msg == WM_NCHITTEST && !IsZoomed(hwnd)) {
            POINT point = {GET_X_LPARAM(lp), GET_Y_LPARAM(lp)};
            ScreenToClient(hwnd, &point);
            if (point.y >= 0 && point.y < MulDiv(4, GetDpiForWindow(hwnd), 96)) return HTTOP;
        }
    }
    switch (msg) {
    case WM_COPYDATA: {
        const COPYDATASTRUCT *data = (COPYDATASTRUCT *)lp;
        if (shell.mode || data->dwData != COPY_PATHS || data->cbData < 4 || data->cbData > 1024*1024 ||
            data->cbData % 2 || !data->lpData || ((WCHAR *)data->lpData)[data->cbData/2-1]) return FALSE;
        shell.notify(shell.context, "open", data->lpData, NULL);
        if (IsIconic(hwnd)) ShowWindow(hwnd, SW_RESTORE);
        SetForegroundWindow(hwnd);
        return TRUE;
    }
    case WM_GETMINMAXINFO:
        // Hosted runners often have a 1024x768 virtual display. Allow the
        // diagnostic HWND to extend beyond it without changing the desktop.
        if (shell.mode == SMOKE) ((MINMAXINFO *)lp)->ptMaxTrackSize = (POINT){4096, 4096};
        ((MINMAXINFO *)lp)->ptMinTrackSize = (POINT){MulDiv(980, GetDpiForWindow(hwnd), 96),
                                                    MulDiv(480, GetDpiForWindow(hwnd), 96)};
        return 0;
    case WM_DPICHANGED: {
        RECT *r = (RECT *)lp;
        SetWindowPos(hwnd, NULL, r->left, r->top, r->right-r->left, r->bottom-r->top,
                     SWP_NOZORDER | SWP_NOACTIVATE);
        if (shell.hwnd) apply_theme();
        resize_browser();
        return 0;
    }
    case WM_SIZE: resize_browser(); break;
    case WM_MOVE: move_browser(); break;
    case WM_SETFOCUS: focus_browser(); break;
    case WM_ACTIVATE:
        if (LOWORD(wp) != WA_INACTIVE) withdraw_notice();
        break;
    case NOTICE_MESSAGE: notice_event(lp); return 0;
    case WM_EXITSIZEMOVE:
        save_placement();
        shell.notify(shell.context, "displays", NULL, NULL);
        break;
    case WM_DISPLAYCHANGE:
        shell.notify(shell.context, "displays", NULL, NULL);
        break;
    case WM_SETTINGCHANGE:
    case WM_THEMECHANGED:
    case WM_SYSCOLORCHANGE:
    case WM_DWMCOLORIZATIONCOLORCHANGED:
    case WM_DWMCOMPOSITIONCHANGED:
        if (shell.hwnd) apply_theme();
        break;
    case WM_ERASEBKGND: {
        RECT r;
        GetClientRect(hwnd, &r);
        COLORREF background = shell.theme.mica ? RGB(0,0,0) :
            shell.theme.highContrast ? GetSysColor(COLOR_WINDOW) :
            shell.theme.dark ? RGB(32,32,32) : RGB(243,243,243);
        SetDCBrushColor((HDC)wp, background);
        FillRect((HDC)wp, &r, GetStockObject(DC_BRUSH));
        return TRUE;
    }
    case WM_APP + 3:
        if (!closing) shell.notify(shell.context, "drain", NULL, NULL);
        return 0;
    case WEB_MESSAGE:
        if (!closing) dispatch_browser_message();
        return 0;
    case WM_TIMER:
        if (wp == TIMEOUT_TIMER && !browserReady) fail(localized(IDS_TIMEOUT), E_ABORT);
        if (wp == CAPTURE_TIMER) {
            KillTimer(hwnd, CAPTURE_TIMER);
            capture_browser();
        }
        return 0;
    case WM_QUERYENDSESSION: {
        BOOL saved = TRUE;
        shell.notify(shell.context, "shutdownQuery", NULL, &saved);
        return saved;
    }
    case WM_ENDSESSION:
        if (wp) {
            BOOL saved = TRUE;
            shell.notify(shell.context, "shutdownQuery", NULL, &saved);
            jnl_finish(saved);
        }
        return 0;
    case WM_CLOSE:
        if (shell.ready && shell.mode == NORMAL)
            shell.notify(shell.context, "close", NULL, NULL);
        else jnl_finish(shell.mode == NORMAL || (shell.review && shell.ready));
        return 0;
    case WEB_EXIT:
        if (!closing) return 0;
        save_placement();
        withdraw_notice();
        close_browser();
        DestroyWindow(hwnd);
        PostQuitMessage((int)wp);
        return 0;
    }
    if (msg == taskbarCreated && taskbarCreated) refresh_taskbar();
    return DefWindowProcW(hwnd, msg, wp, lp);
}

static int forward_paths(LPCWSTR paths) {
    // The primary process may still be between CreateMutex and CreateWindow.
    HWND window = NULL;
    for (int i = 0; i < 100 && !window; i++) {
        window = FindWindowW(CLASS_NAME, NULL);
        if (!window) Sleep(50);
    }
    DWORD pid = 0;
    if (window && GetWindowThreadProcessId(window, &pid)) {
        AllowSetForegroundWindow(pid);
        COPYDATASTRUCT data = {COPY_PATHS, (DWORD)((wcslen(paths)+1)*sizeof(WCHAR)), (void *)paths};
        DWORD_PTR ack = 0;
        if (SendMessageTimeoutW(window, WM_COPYDATA, 0, (LPARAM)&data, SMTO_ABORTIFHUNG, 5000, &ack) && ack)
            return 0;
    }
    MessageBoxW(NULL, localized(IDS_FORWARD), APP, MB_ICONERROR);
    return 1;
}

int32_t jnl_run(int32_t mode, int32_t devtools, LPCWSTR output, LPCWSTR paths, void *context, JNLNotify notify) {
    shell = (JNLShell){.mode = mode, .devtools = devtools, .scale = 100, .output = output,
                    .context = context, .notify = notify};
    isolated = GetEnvironmentVariableW(L"JNL_DEFAULTS_SUITE", NULL, 0) > 1;
    // Keep monitor tracking for normal launches. An isolated CDP run can
    // use the same logical window and caption probe as the smoke matrix.
    WCHAR test[2];
    if (mode == SMOKE || (mode == NORMAL && isolated && devtools &&
        GetEnvironmentVariableW(L"JNL_E2E", test, 2) == 1 && test[0] == L'1')) {
        WCHAR value[16];
        if (GetEnvironmentVariableW(L"JNL_REVIEW_SCALE", value, ARRAYSIZE(value)) == 3 &&
            (!wcscmp(value,L"100") || !wcscmp(value,L"125") || !wcscmp(value,L"150"))) {
            shell.review = TRUE;
            shell.scale = _wtoi(value);
            shell.theme.mode = GetEnvironmentVariableW(L"JNL_REVIEW_THEME", value, ARRAYSIZE(value)) == 5 &&
                !wcscmp(value, L"light");
            WCHAR suite[64];
            DWORD n = GetEnvironmentVariableW(L"JNL_DEFAULTS_SUITE", suite, ARRAYSIZE(suite));
            shell.displayTest = mode == NORMAL && n > 9 && n < ARRAYSIZE(suite) && !wcsncmp(suite, L"jnl.real.", 9) &&
                GetEnvironmentVariableW(L"JNL_E2E_PROVIDER", value, ARRAYSIZE(value)) == 8 && !wcscmp(value, L"displays");
        }
    }
    apply_language();
    HANDLE mutex = NULL;
    // The isolated display test must never forward an import to another copy.
    if (!mode && !shell.displayTest) {
        mutex = CreateMutexW(NULL, FALSE, L"Local\\" CLASS_NAME);
        if (!mutex) { fail(localized(IDS_STARTUP), last_error()); return 1; }
        if (GetLastError() == ERROR_ALREADY_EXISTS) {
            int status = forward_paths(paths);
            CloseHandle(mutex);
            return status;
        }
        shell.theme.mode = isolated ? 0 : setting(SETTINGS, L"Theme", 0);
    }
    HRESULT hr = OleInitialize(NULL);
    if (FAILED(hr)) { fail(localized(IDS_COM), hr); return 1; }
    WNDCLASSEXW wc = {sizeof(wc)};
    wc.hInstance = GetModuleHandleW(NULL);
    wc.hIcon = LoadIconW(wc.hInstance, MAKEINTRESOURCEW(101));
    wc.hCursor = LoadCursorW(NULL, IDC_ARROW);
    wc.lpfnWndProc = window_proc;
    wc.lpszClassName = mode ? CLASS_NAME L".Diagnostics" : CLASS_NAME;
    taskbarCreated = RegisterWindowMessageW(L"TaskbarButtonCreated");
    if (RegisterClassExW(&wc)) {
        shell.hwnd = CreateWindowExW(0, wc.lpszClassName, APP, WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN,
            CW_USEDEFAULT, CW_USEDEFAULT, 1440, 920, NULL, NULL, wc.hInstance, NULL);
    }
    int status = 1;
    if (!shell.hwnd) fail(localized(IDS_WINDOW), last_error());
    else {
        apply_theme();
        show_window();
        notify(context, "open", paths, NULL);
        SetTimer(shell.hwnd, TIMEOUT_TIMER, 60000, NULL);
        hr = start_browser();
        if (FAILED(hr) && !closing) fail(localized(IDS_BROWSER), hr);
        MSG msg;
        int result;
        while ((result = GetMessageW(&msg, NULL, 0, 0)) > 0) {
            TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
        if (!result) status = (int)msg.wParam;
    }
    OleUninitialize();
    if (mutex) CloseHandle(mutex);
    return status;
}
