#include "Browser.h"

// The photo on another display. The page of the workspace opens this window
// under its own name and draws in it, so it has the same state and needs no
// messages of its own. It is one borderless window that fills the display.
#define SECOND_CLASS L"JiGuang.NegativeLab.SecondDisplay"
#define SECOND_NAME L"jnl-second-display"
#define SECOND_CLOSE (WM_APP + 1)

typedef struct {
    WCHAR device[CCHDEVICENAME], id[128], name[64];
    RECT area;
    BOOL workspace;
} Display;
typedef struct { Display items[16]; int count; } Displays;

// Only the isolated CDP display provider can substitute a monitor layout.
// Without the property the test sees the machine's actual enumeration.
// The fixture numbers are shared with ui/e2e-real/second-display.spec.ts.
enum { TEST_SINGLE = 1, TEST_WALL, TEST_SCALED, TEST_MOVED, TEST_PROJECTOR, TEST_RECONNECTED };

static int display_fixture(void) {
    return shell.displayTest ? (int)(INT_PTR)GetPropW(shell.hwnd, L"JNL.E2E.Displays") : 0;
}

static void test_displays(Displays *all, int layout) {
    *all = (Displays){0};
    RECT desk;
    if (!GetWindowRect(shell.hwnd, &desk)) return;
    // Keep all destinations clear of the workspace even on small runners.
    LONG x = desk.right + 16;
    BOOL moved = layout == TEST_MOVED;
    all->items[all->count++] = (Display){.id = L"desk", .name = L"Desk", .workspace = !moved,
        .area = {x, 0, x + 800, 600}};
    if (layout == TEST_PROJECTOR || layout == TEST_RECONNECTED)
        all->items[all->count++] = (Display){.id = L"other", .name = L"Projector", .area = {x, 0, x + 900, 600}};
    if (layout == TEST_WALL || layout == TEST_SCALED || moved || layout == TEST_RECONNECTED)
        all->items[all->count++] = (Display){.id = L"wall", .name = L"Wall", .workspace = moved,
            .area = layout == TEST_SCALED ? (RECT){x, 0, x + 1000, 750} : (RECT){x, 0, x + 960, 640}};
}

static BOOL CALLBACK add_display(HMONITOR monitor, HDC dc, LPRECT area, LPARAM context) {
    Displays *all = (Displays *)context;
    MONITORINFOEXW info = {sizeof(info)};
    if (all->count == ARRAYSIZE(all->items) || !GetMonitorInfoW(monitor, (MONITORINFO *)&info)) return TRUE;
    Display *item = &all->items[all->count++];
    wcscpy_s(item->device, ARRAYSIZE(item->device), info.szDevice);
    wcscpy_s(item->id, ARRAYSIZE(item->id), info.szDevice);
    wcscpy_s(item->name, ARRAYSIZE(item->name), wcsncmp(info.szDevice, L"\\\\.\\", 4) ? info.szDevice : info.szDevice + 4);
    item->area = info.rcMonitor;
    item->workspace = monitor == MonitorFromWindow(shell.hwnd, MONITOR_DEFAULTTOPRIMARY);
    return TRUE;
}

// Device names change with every plug. The path of the monitor does not, and
// comes with the name that its maker gave it.
static void list_displays(Displays *all) {
    int layout = display_fixture();
    if (layout) {
        test_displays(all, layout);
        return;
    }
    all->count = 0;
    EnumDisplayMonitors(NULL, NULL, add_display, (LPARAM)all);
    UINT32 pathCount = 0, modeCount = 0;
    if (GetDisplayConfigBufferSizes(QDC_ONLY_ACTIVE_PATHS, &pathCount, &modeCount)) return;
    DISPLAYCONFIG_PATH_INFO *paths = calloc(pathCount + 1, sizeof(*paths));
    DISPLAYCONFIG_MODE_INFO *modes = calloc(modeCount + 1, sizeof(*modes));
    if (paths && modes && !QueryDisplayConfig(QDC_ONLY_ACTIVE_PATHS, &pathCount, paths, &modeCount, modes, NULL)) {
        // The first path of a duplicated picture stays.
        for (UINT32 i = pathCount; i-- > 0;) {
            DISPLAYCONFIG_SOURCE_DEVICE_NAME source = {{DISPLAYCONFIG_DEVICE_INFO_GET_SOURCE_NAME, sizeof(source),
                paths[i].sourceInfo.adapterId, paths[i].sourceInfo.id}};
            DISPLAYCONFIG_TARGET_DEVICE_NAME target = {{DISPLAYCONFIG_DEVICE_INFO_GET_TARGET_NAME, sizeof(target),
                paths[i].targetInfo.adapterId, paths[i].targetInfo.id}};
            if (DisplayConfigGetDeviceInfo(&source.header) || DisplayConfigGetDeviceInfo(&target.header)) continue;
            for (int n = 0; n < all->count; ++n) {
                Display *item = &all->items[n];
                if (wcscmp(item->device, source.viewGdiDeviceName)) continue;
                if (target.monitorDevicePath[0]) wcscpy_s(item->id, ARRAYSIZE(item->id), target.monitorDevicePath);
                if (target.monitorFriendlyDeviceName[0])
                    wcscpy_s(item->name, ARRAYSIZE(item->name), target.monitorFriendlyDeviceName);
            }
        }
    }
    free(paths);
    free(modes);
}

int32_t jnl_displays(WCHAR **list) {
    Displays all;
    list_displays(&all);
    size_t length = 1 + all.count * (ARRAYSIZE(all.items[0].id) + ARRAYSIZE(all.items[0].name) + 4);
    WCHAR *text = calloc(length, sizeof(WCHAR));
    if (!text) return E_OUTOFMEMORY;
    size_t used = 0;
    for (int i = 0; i < all.count; ++i) {
        int n = swprintf(text + used, length - used, L"%ls\t%ls\t%d\n", all.items[i].id, all.items[i].name, all.items[i].workspace);
        if (n < 0) { free(text); return E_FAIL; }
        used += n;
    }
    *list = text;
    return S_OK;
}

static WCHAR chosen[128];
static HWND window;
static ICoreWebView2Controller *controller;
static ICoreWebView2 *web;
static ICoreWebView2NewWindowRequestedEventArgs *request;
static ICoreWebView2Deferral *deferral;
// Controllers still on their way for windows that are closed already.
static int abandoned;

static BOOL place(void) {
    Displays all;
    list_displays(&all);
    for (int i = 0; i < all.count; ++i) {
        if (wcscmp(all.items[i].id, chosen)) continue;
        RECT r = all.items[i].area;
        SetWindowPos(window, HWND_TOP, r.left, r.top, r.right - r.left, r.bottom - r.top, SWP_NOACTIVATE | SWP_SHOWWINDOW);
        return TRUE;
    }
    return FALSE;
}

static void fill(void) {
    RECT bounds;
    if (!controller || !GetClientRect(window, &bounds)) return;
    if (shell.displayTest) {
        ICoreWebView2Controller3 *scale = NULL;
        if (SUCCEEDED(QUERY(controller, ICoreWebView2Controller3, scale))) {
            scale->lpVtbl->put_ShouldDetectMonitorScaleChanges(scale, FALSE);
            scale->lpVtbl->put_RasterizationScale(scale, display_fixture() == TEST_SCALED ? 1.25 : 1.0);
            RELEASE(scale);
        }
    }
    controller->lpVtbl->put_Bounds(controller, bounds);
    controller->lpVtbl->put_IsVisible(controller, !IsIconic(window));
}

static void answer(ICoreWebView2 *opened) {
    if (request) {
        if (opened) request->lpVtbl->put_NewWindow(request, opened);
        request->lpVtbl->put_Handled(request, TRUE);
    }
    if (deferral) deferral->lpVtbl->Complete(deferral);
    RELEASE(deferral);
    RELEASE(request);
}

void close_second_window(void) {
    if (!window) return;
    if (request) {
        abandoned++;
        answer(NULL);
    }
    HWND old = window;
    window = NULL;
    RELEASE(web);
    if (controller) controller->lpVtbl->Close(controller);
    RELEASE(controller);
    DestroyWindow(old);
}

int32_t jnl_second_display(LPCWSTR id) {
    if (!id || wcslen(id) >= ARRAYSIZE(chosen)) {
        chosen[0] = 0;
        close_second_window();
        return id ? E_INVALIDARG : S_OK;
    }
    wcscpy_s(chosen, ARRAYSIZE(chosen), id);
    if (window) place();
    return S_OK;
}

static LRESULT CALLBACK second_proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    if (hwnd == window) switch (msg) {
    case WM_SIZE: fill(); break;
    case WM_MOVE:
        if (controller) controller->lpVtbl->NotifyParentWindowPositionChanged(controller);
        break;
    case WM_SETFOCUS:
        if (controller) controller->lpVtbl->MoveFocus(controller, COREWEBVIEW2_MOVE_FOCUS_REASON_PROGRAMMATIC);
        break;
    // It fills its display whatever the scale is.
    case WM_DPICHANGED: place(); return 0;
    // Studio owns the state. It answers with jnl_second_display(NULL).
    case WM_CLOSE: shell.notify(shell.context, "secondClosed", NULL, NULL); return 0;
    // The browser must not be closed inside one of its own events.
    case SECOND_CLOSE: close_second_window(); return 0;
    }
    return DefWindowProcW(hwnd, msg, wp, lp);
}

HANDLER(secondNavigation, ICoreWebView2NavigationStartingEventHandler,
        ICoreWebView2 *sender, ICoreWebView2NavigationStartingEventArgs *args) {
    LPWSTR url = NULL;
    HRESULT hr = args->lpVtbl->get_Uri(args, &url);
    if (FAILED(hr) || wcscmp(url, L"about:blank")) args->lpVtbl->put_Cancel(args, TRUE);
    CoTaskMemFree(url);
    return S_OK;
}

HANDLER(secondOpens, ICoreWebView2NewWindowRequestedEventHandler,
        ICoreWebView2 *sender, ICoreWebView2NewWindowRequestedEventArgs *args) {
    return args->lpVtbl->put_Handled(args, TRUE);
}

HANDLER(secondCloses, ICoreWebView2WindowCloseRequestedEventHandler, ICoreWebView2 *sender, IUnknown *args) {
    if (window && sender == web) PostMessageW(window, SECOND_CLOSE, 0, 0);
    return S_OK;
}

static HRESULT configure_second(void) {
    CHECK(controller->lpVtbl->get_CoreWebView2(controller, &web));
    ICoreWebView2Controller2 *background = NULL;
    CHECK(QUERY(controller, ICoreWebView2Controller2, background));
    HRESULT hr = background->lpVtbl->put_DefaultBackgroundColor(background, (COREWEBVIEW2_COLOR){255, 0, 0, 0});
    RELEASE(background);
    CHECK(hr);
    ICoreWebView2Settings *settings = NULL;
    CHECK(web->lpVtbl->get_Settings(web, &settings));
    settings->lpVtbl->put_AreDevToolsEnabled(settings, shell.devtools);
    settings->lpVtbl->put_AreDefaultContextMenusEnabled(settings, FALSE);
    settings->lpVtbl->put_IsStatusBarEnabled(settings, FALSE);
    settings->lpVtbl->put_IsZoomControlEnabled(settings, FALSE);
    ICoreWebView2Settings3 *keys = NULL;
    if (SUCCEEDED(QUERY(settings, ICoreWebView2Settings3, keys)))
        keys->lpVtbl->put_AreBrowserAcceleratorKeysEnabled(keys, FALSE);
    RELEASE(keys);
    RELEASE(settings);
    EventRegistrationToken token;
    CHECK(web->lpVtbl->add_NavigationStarting(web, &secondNavigation, &token));
    CHECK(web->lpVtbl->add_NewWindowRequested(web, &secondOpens, &token));
    return web->lpVtbl->add_WindowCloseRequested(web, &secondCloses, &token);
}

HANDLER(secondCreated, ICoreWebView2CreateCoreWebView2ControllerCompletedHandler,
        HRESULT error, ICoreWebView2Controller *value) {
    if (abandoned) {
        abandoned--;
        if (value) value->lpVtbl->Close(value);
        return S_OK;
    }
    if (!window) return S_OK;
    if (SUCCEEDED(error) && value) {
        controller = value;
        controller->lpVtbl->AddRef(controller);
        error = configure_second();
    } else if (SUCCEEDED(error)) error = E_FAIL;
    if (SUCCEEDED(error)) {
        fill();
        answer(web);
    } else {
        // The page finds its window closed and tells Studio.
        answer(NULL);
        close_second_window();
    }
    return S_OK;
}

BOOL second_window_requested(ICoreWebView2Environment *environment, ICoreWebView2NewWindowRequestedEventArgs *args) {
    ICoreWebView2NewWindowRequestedEventArgs2 *named = NULL;
    if (!chosen[0] || FAILED(QUERY(args, ICoreWebView2NewWindowRequestedEventArgs2, named))) return FALSE;
    LPWSTR name = NULL;
    HRESULT hr = named->lpVtbl->get_Name(named, &name);
    BOOL ours = SUCCEEDED(hr) && name && !wcscmp(name, SECOND_NAME);
    CoTaskMemFree(name);
    RELEASE(named);
    if (!ours) return FALSE;
    close_second_window();
    static BOOL registered;
    HINSTANCE instance = GetModuleHandleW(NULL);
    if (!registered) {
        WNDCLASSW wc = {.lpfnWndProc = second_proc, .hInstance = instance, .lpszClassName = SECOND_CLASS,
                        .hCursor = LoadCursorW(NULL, IDC_ARROW), .hbrBackground = GetStockObject(BLACK_BRUSH)};
        registered = RegisterClassW(&wc) != 0;
    }
    // Owned by the main window, so it has no button in the taskbar and is
    // minimized and restored together with it.
    window = CreateWindowExW(WS_EX_TOOLWINDOW, SECOND_CLASS, APP, WS_POPUP | WS_CLIPCHILDREN,
                             0, 0, 1, 1, shell.hwnd, NULL, instance, NULL);
    if (!window) return FALSE;
    if (!place() || FAILED(args->lpVtbl->GetDeferral(args, &deferral))) {
        close_second_window();
        return FALSE;
    }
    request = args;
    request->lpVtbl->AddRef(request);
    if (FAILED(environment->lpVtbl->CreateCoreWebView2Controller(environment, window, &secondCreated))) {
        answer(NULL);
        close_second_window();
    }
    return TRUE;
}
