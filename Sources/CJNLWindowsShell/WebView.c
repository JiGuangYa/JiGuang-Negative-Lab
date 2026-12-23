#include "Shell.h"
#include "../../Vendor/WebView2/include/WebView2.h"

#define ORIGIN L"https://app.jnl.local/"
#define PIXELS L"https://pixels.jnl.local/"
#define BOOTSTRAPPER L"https://go.microsoft.com/fwlink/p/?LinkId=2124703"
#define QUERY(p, type, out) (p)->lpVtbl->QueryInterface(p, &IID_##type, (void **)&(out))
#define RELEASE(p) do { if (p) { (p)->lpVtbl->Release(p); (p) = NULL; } } while (0)
#define CHECK(call) do { HRESULT result_ = (call); if (FAILED(result_)) return result_; } while (0)

static ICoreWebView2Environment *environment;
static ICoreWebView2Controller *controller;
static ICoreWebView2 *web;
static ICoreWebView2Environment12 *sharedEnvironment;
static ICoreWebView2_17 *sharedWeb;
static IStream *capture;
static HWND container;
static BOOL workspace;
static WCHAR folder[32768];
static LPCWSTR page;

// The process has one WebView. Its immutable callback objects have static
// storage duration, so no COM release can outlive or invalidate a handler.
#define HANDLER(name, type, ...) \
    static HRESULT STDMETHODCALLTYPE name##Query(type *self, REFIID iid, void **out) { \
        if (!out) return E_POINTER; \
        *out = NULL; \
        if (!IsEqualIID(iid, &IID_IUnknown) && !IsEqualIID(iid, &IID_##type)) return E_NOINTERFACE; \
        *out = self; return S_OK; \
    } \
    static ULONG STDMETHODCALLTYPE name##Add(type *self) { return 2; } \
    static ULONG STDMETHODCALLTYPE name##Release(type *self) { return 1; } \
    static HRESULT STDMETHODCALLTYPE name##Invoke(type *self, __VA_ARGS__); \
    static type##Vtbl name##Table = {name##Query, name##Add, name##Release, name##Invoke}; \
    static type name = {&name##Table}; \
    static HRESULT STDMETHODCALLTYPE name##Invoke(type *self, __VA_ARGS__)

static BOOL trusted(LPCWSTR uri) {
    return uri && !wcsncmp(uri, ORIGIN, ARRAYSIZE(ORIGIN) - 1);
}

HANDLER(navigation, ICoreWebView2NavigationStartingEventHandler,
        ICoreWebView2 *sender, ICoreWebView2NavigationStartingEventArgs *args) {
    LPWSTR url = NULL;
    HRESULT hr = args->lpVtbl->get_Uri(args, &url);
    if (FAILED(hr) || !trusted(url)) args->lpVtbl->put_Cancel(args, TRUE);
    else {
        shell.ready = FALSE;
        shell.notify(shell.context, "reset", NULL, NULL);
    }
    CoTaskMemFree(url);
    return S_OK;
}

HANDLER(newWindow, ICoreWebView2NewWindowRequestedEventHandler,
        ICoreWebView2 *sender, ICoreWebView2NewWindowRequestedEventArgs *args) {
    return args->lpVtbl->put_Handled(args, TRUE);
}

HANDLER(navigated, ICoreWebView2NavigationCompletedEventHandler,
        ICoreWebView2 *sender, ICoreWebView2NavigationCompletedEventArgs *args) {
    BOOL ok = FALSE;
    COREWEBVIEW2_WEB_ERROR_STATUS status = COREWEBVIEW2_WEB_ERROR_STATUS_UNKNOWN;
    args->lpVtbl->get_IsSuccess(args, &ok);
    if (!ok) {
        args->lpVtbl->get_WebErrorStatus(args, &status);
        if (status != COREWEBVIEW2_WEB_ERROR_STATUS_OPERATION_CANCELED)
            fail(localized(IDS_LOAD), HRESULT_FROM_WIN32(status));
    }
    return S_OK;
}

// Keep ownership on the WebView STA. A posted window message only wakes
// the dispatcher and never carries a pointer supplied by a window sender.
typedef struct Message {
    struct Message *next;
    BOOL drop;
    WCHAR text[];
} Message;
static Message *firstMessage, *lastMessage;

static HRESULT queue_message(BOOL drop, LPCWSTR text) {
    size_t bytes = (wcslen(text)+1)*sizeof(WCHAR);
    Message *item = malloc(sizeof(*item) + bytes);
    if (!item) return E_OUTOFMEMORY;
    item->next = NULL;
    item->drop = drop;
    memcpy(item->text, text, bytes);
    if (!PostMessageW(shell.hwnd, WEB_MESSAGE, 0, 0)) {
        HRESULT hr = last_error();
        free(item);
        return hr;
    }
    if (lastMessage) lastMessage->next = item;
    else firstMessage = item;
    lastMessage = item;
    return S_OK;
}

void dispatch_browser_message(void) {
    Message *item = firstMessage;
    if (!item) return;
    firstMessage = item->next;
    if (!firstMessage) lastMessage = NULL;
    shell.notify(shell.context, item->drop ? "drop" : "message", item->text, NULL);
    free(item);
}

static HRESULT dropped_files(ICoreWebView2ObjectCollectionView *objects) {
    UINT count = 0;
    CHECK(objects->lpVtbl->get_Count(objects, &count));
    if (!count) return S_FALSE;
    // Newlines cannot occur in Windows file names.
    WCHAR *paths = NULL;
    size_t used = 0;
    HRESULT hr = S_OK;
    for (UINT i = 0; SUCCEEDED(hr) && i < count; ++i) {
        IUnknown *object = NULL;
        ICoreWebView2File *file = NULL;
        LPWSTR path = NULL;
        hr = objects->lpVtbl->GetValueAtIndex(objects, i, &object);
        if (SUCCEEDED(hr)) hr = QUERY(object, ICoreWebView2File, file);
        if (SUCCEEDED(hr)) hr = file->lpVtbl->get_Path(file, &path);
        if (SUCCEEDED(hr)) {
            size_t length = wcslen(path);
            WCHAR *next = realloc(paths, (used + length + 2) * sizeof(WCHAR));
            if (next) {
                paths = next;
                if (used) paths[used++] = L'\n';
                memcpy(paths + used, path, (length + 1) * sizeof(WCHAR));
                used += length;
            } else hr = E_OUTOFMEMORY;
        }
        CoTaskMemFree(path);
        RELEASE(file);
        RELEASE(object);
    }
    if (SUCCEEDED(hr)) hr = queue_message(TRUE, paths);
    free(paths);
    return hr;
}

HANDLER(message, ICoreWebView2WebMessageReceivedEventHandler,
        ICoreWebView2 *sender, ICoreWebView2WebMessageReceivedEventArgs *args) {
    LPWSTR source = NULL;
    CHECK(args->lpVtbl->get_Source(args, &source));
    BOOL allowed = trusted(source);
    CoTaskMemFree(source);
    if (!allowed) return E_ACCESSDENIED;
    ICoreWebView2WebMessageReceivedEventArgs2 *args2 = NULL;
    ICoreWebView2ObjectCollectionView *objects = NULL;
    HRESULT hr = S_FALSE;
    if (SUCCEEDED(QUERY(args, ICoreWebView2WebMessageReceivedEventArgs2, args2))) {
        if (SUCCEEDED(args2->lpVtbl->get_AdditionalObjects(args2, &objects)) && objects)
            hr = dropped_files(objects);
        RELEASE(objects);
        RELEASE(args2);
    }
    if (hr != S_FALSE) return hr;
    LPWSTR json = NULL;
    CHECK(args->lpVtbl->get_WebMessageAsJson(args, &json));
    hr = queue_message(FALSE, json);
    CoTaskMemFree(json);
    return hr;
}

int32_t jnl_post(LPCWSTR json) {
    return web ? web->lpVtbl->PostWebMessageAsJson(web, json) : E_PENDING;
}

int32_t jnl_can_share(void) { return sharedEnvironment && sharedWeb; }

int32_t jnl_buffer_create(size_t size, void **handle, void **bytes) {
    if (!jnl_can_share()) return E_NOINTERFACE;
    ICoreWebView2SharedBuffer *buffer = NULL;
    CHECK(sharedEnvironment->lpVtbl->CreateSharedBuffer(sharedEnvironment, size, &buffer));
    HRESULT hr = buffer->lpVtbl->get_Buffer(buffer, (BYTE **)bytes);
    if (FAILED(hr)) RELEASE(buffer);
    else *handle = buffer;
    return hr;
}

int32_t jnl_buffer_post(void *handle, LPCWSTR metadata) {
    return sharedWeb->lpVtbl->PostSharedBufferToScript(sharedWeb, handle,
        COREWEBVIEW2_SHARED_BUFFER_ACCESS_READ_ONLY, metadata);
}

void jnl_buffer_release(void *handle) {
    ICoreWebView2SharedBuffer *buffer = handle;
    buffer->lpVtbl->Close(buffer);
    RELEASE(buffer);
}

int32_t jnl_pixel_response(void *request, const void *data, size_t size) {
    ICoreWebView2WebResourceRequestedEventArgs *args = request;
    if (size > UINT_MAX) return E_INVALIDARG;
    IStream *stream = data ? SHCreateMemStream(data, (UINT)size) : NULL;
    if (data && !stream) return E_OUTOFMEMORY;
    ICoreWebView2WebResourceResponse *response = NULL;
    HRESULT hr = environment->lpVtbl->CreateWebResourceResponse(environment, stream,
        data ? 200 : 404, data ? L"OK" : L"Not Found",
        L"Content-Type: application/octet-stream\r\nCache-Control: no-store\r\n"
        L"Access-Control-Allow-Origin: https://app.jnl.local\r\n", &response);
    if (SUCCEEDED(hr)) hr = args->lpVtbl->put_Response(args, response);
    RELEASE(response);
    RELEASE(stream);
    return hr;
}

HANDLER(resource, ICoreWebView2WebResourceRequestedEventHandler,
        ICoreWebView2 *sender, ICoreWebView2WebResourceRequestedEventArgs *args) {
    ICoreWebView2WebResourceRequest *request = NULL;
    CHECK(args->lpVtbl->get_Request(args, &request));
    LPWSTR uri = NULL;
    HRESULT hr = request->lpVtbl->get_Uri(request, &uri);
    if (SUCCEEDED(hr) && !wcsncmp(uri, PIXELS, ARRAYSIZE(PIXELS)-1))
        shell.notify(shell.context, "pixel", uri + ARRAYSIZE(PIXELS)-1, args);
    else hr = jnl_pixel_response(args, NULL, 0);
    CoTaskMemFree(uri);
    RELEASE(request);
    return hr;
}

// Query DWM's actual non-client layout. Remote sessions can accept backdrop
// attributes while lacking a caption provider. In that case leave the entire
// native frame intact, including keyboard system menu and maximize handling.
static void configure_caption(void) {
    HWND w = shell.hwnd;
    DWORD policy = DWMNCRP_ENABLED;
    DwmSetWindowAttribute(w, DWMWA_NCRENDERING_POLICY, &policy, sizeof(policy));
    shell.overlay = TRUE;
    // DWM must know the extended top margin before the non-client layout
    // changes, otherwise the first hit test can see the previous caption.
    apply_theme();
    UINT flags = SWP_FRAMECHANGED | SWP_NOACTIVATE | SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER;
    SetWindowPos(w, NULL, 0, 0, 0, 0, flags);
    DwmFlush();
    RECT r;
    GetWindowRect(w, &r);
    UINT dpi = GetDpiForWindow(w);
    LRESULT hit = 0;
    LPARAM center = MAKELPARAM(r.right - MulDiv(76,dpi,96), r.top + MulDiv(18,dpi,96));
    DwmDefWindowProc(w, WM_NCHITTEST, 0, center, &hit);
    // Never leave a custom caption in place without a native Snap target.
    RECT buttons = {0};
    DwmGetWindowAttribute(w, DWMWA_CAPTION_BUTTON_BOUNDS, &buttons, sizeof(buttons));
    if (hit != HTMAXBUTTON) {
        shell.overlay = FALSE;
        SetWindowPos(w, NULL, 0, 0, 0, 0, flags);
        apply_theme();
    }
    if (shell.review) {
        WCHAR status[160];
        LRESULT probe = SendMessageW(w, WM_NCHITTEST, 0, center);
        swprintf(status, ARRAYSIZE(status),
            L"overlay=%d DWM=%ld hit=%ld buttons=%ld,%ld,%ld,%ld dpi=%u mica=%d", shell.overlay,
            (long)hit, (long)probe, buttons.left, buttons.top, buttons.right, buttons.bottom, dpi, shell.theme.mica);
        shell.notify(shell.context, "caption", status, NULL);
    } else shell.notify(shell.context, "caption", shell.overlay ? L"DWM HTMAXBUTTON" : L"System caption", NULL);
}

static HRESULT configure_settings(void) {
    ICoreWebView2Settings *settings = NULL;
    CHECK(web->lpVtbl->get_Settings(web, &settings));
    HRESULT hr = settings->lpVtbl->put_AreDevToolsEnabled(settings, shell.devtools);
    if (SUCCEEDED(hr)) hr = settings->lpVtbl->put_AreDefaultContextMenusEnabled(settings, shell.devtools);
    if (SUCCEEDED(hr)) hr = settings->lpVtbl->put_IsStatusBarEnabled(settings, FALSE);
    if (SUCCEEDED(hr)) hr = settings->lpVtbl->put_IsZoomControlEnabled(settings, FALSE);
    ICoreWebView2Settings3 *keys = NULL;
    if (SUCCEEDED(hr)) hr = QUERY(settings, ICoreWebView2Settings3, keys);
    // The keys belong to JNL, also with --devtools: Ctrl+Shift+C copies the
    // development and must not open the element picker.
    if (SUCCEEDED(hr)) hr = keys->lpVtbl->put_AreBrowserAcceleratorKeysEnabled(keys, FALSE);
    ICoreWebView2Settings9 *regions = NULL;
    if (SUCCEEDED(hr) && container && SUCCEEDED(QUERY(settings, ICoreWebView2Settings9, regions))) {
        hr = regions->lpVtbl->put_IsNonClientRegionSupportEnabled(regions, TRUE);
        if (SUCCEEDED(hr)) configure_caption();
    }
    RELEASE(regions);
    RELEASE(keys);
    RELEASE(settings);
    return hr;
}

void resize_browser(void) {
    if (!controller) return;
    RECT bounds;
    GetClientRect(shell.hwnd, &bounds);
    if (container && !IsIconic(shell.hwnd)) {
        // Clip our own parent HWND, never WebView2's private child windows.
        // Leave a four-DIP top resize strip and the native caption hit targets
        // exposed, even while the browser has focus or is loading.
        if (shell.overlay && !shell.fullscreen) {
            UINT dpi = GetDpiForWindow(shell.hwnd);
            int edge = IsZoomed(shell.hwnd) ? 0 : MulDiv(4, dpi, 96);
            HRGN area = CreateRectRgn(0, edge, bounds.right, bounds.bottom);
            HRGN buttons = CreateRectRgn(bounds.right-MulDiv(142,dpi,96), 0, bounds.right, MulDiv(32,dpi,96));
            CombineRgn(area, area, buttons, RGN_DIFF);
            DeleteObject(buttons);
            if (!SetWindowRgn(container, area, TRUE)) DeleteObject(area);
        } else SetWindowRgn(container, NULL, TRUE);
        SetWindowPos(container, NULL, 0, 0, bounds.right, bounds.bottom, SWP_NOZORDER | SWP_NOACTIVATE);
    }
    controller->lpVtbl->put_Bounds(controller, bounds);
    controller->lpVtbl->put_IsVisible(controller, !IsIconic(shell.hwnd));
}

void move_browser(void) {
    if (controller) controller->lpVtbl->NotifyParentWindowPositionChanged(controller);
}

void focus_browser(void) {
    if (controller) controller->lpVtbl->MoveFocus(controller, COREWEBVIEW2_MOVE_FOCUS_REASON_PROGRAMMATIC);
}

static HRESULT set_scale(void) {
    ICoreWebView2Controller3 *scale = NULL;
    CHECK(QUERY(controller, ICoreWebView2Controller3, scale));
    HRESULT hr = scale->lpVtbl->put_ShouldDetectMonitorScaleChanges(scale, FALSE);
    if (SUCCEEDED(hr)) hr = scale->lpVtbl->put_RasterizationScale(scale, shell.scale / 100.0);
    RELEASE(scale);
    return hr;
}

HANDLER(scriptReady, ICoreWebView2AddScriptToExecuteOnDocumentCreatedCompletedHandler,
        HRESULT error, LPCWSTR id) {
    if (SUCCEEDED(error) && web) error = web->lpVtbl->Navigate(web, page);
    if (FAILED(error)) fail(localized(IDS_LOAD), error);
    return S_OK;
}

static HRESULT configure(void) {
    CHECK(controller->lpVtbl->get_CoreWebView2(controller, &web));
    ICoreWebView2Controller2 *background = NULL;
    CHECK(QUERY(controller, ICoreWebView2Controller2, background));
    COREWEBVIEW2_COLOR color = {0};
    if (shell.mode == SMOKE && !shell.review && !shell.theme.mica) {
        BYTE value = shell.theme.dark ? 32 : 243;
        color = (COREWEBVIEW2_COLOR){255, value, value, value};
    }
    HRESULT hr = background->lpVtbl->put_DefaultBackgroundColor(background, color);
    RELEASE(background);
    CHECK(hr);
    if (shell.mode == SMOKE || shell.review) CHECK(set_scale());
    CHECK(configure_settings());
    ICoreWebView2_3 *local = NULL;
    CHECK(QUERY(web, ICoreWebView2_3, local));
    hr = local->lpVtbl->SetVirtualHostNameToFolderMapping(local, L"app.jnl.local", folder,
                                                         COREWEBVIEW2_HOST_RESOURCE_ACCESS_KIND_DENY);
    RELEASE(local);
    CHECK(hr);
    QUERY(environment, ICoreWebView2Environment12, sharedEnvironment);
    QUERY(web, ICoreWebView2_17, sharedWeb);
    EventRegistrationToken token;
    CHECK(web->lpVtbl->add_NavigationStarting(web, &navigation, &token));
    CHECK(web->lpVtbl->add_NavigationCompleted(web, &navigated, &token));
    CHECK(web->lpVtbl->add_NewWindowRequested(web, &newWindow, &token));
    CHECK(web->lpVtbl->add_WebMessageReceived(web, &message, &token));
    CHECK(web->lpVtbl->AddWebResourceRequestedFilter(web, PIXELS L"*", COREWEBVIEW2_WEB_RESOURCE_CONTEXT_ALL));
    CHECK(web->lpVtbl->add_WebResourceRequested(web, &resource, &token));
    resize_browser();
    // Use File objects, never paths supplied as text by a drag source.
    // Let the UI receive the DOM event too, so it can dismiss its drop
    // indicator. Only the native host imports files in WebView2.
    LPCWSTR hooks =
        L"if (window === top && location.origin === 'https://app.jnl.local') {"
        L" addEventListener('dragover', e => {if(e.dataTransfer.types.includes('Files')) e.preventDefault()}, true);"
        L" addEventListener('drop', e => {const files=Array.from(e.dataTransfer.files);"
        L" if(files.length){e.preventDefault();"
        L" chrome.webview.postMessageWithAdditionalObjects({v:1,kind:'event',event:'ui.drop',payload:{}},files)}}"
        L" ,true);}";
    WCHAR script[4096];
    wcscpy_s(script, ARRAYSIZE(script), hooks);
    if (shell.overlay) {
        // WebView2 tracks the monitor in production. During scale review
        // reserve the physical DWM targets even at a smaller web pixel ratio.
        if (shell.review) {
            WCHAR reserve[200];
            swprintf(reserve, ARRAYSIZE(reserve),
                L"addEventListener('DOMContentLoaded',()=>document.documentElement.style.setProperty('--caption-width','%dpx'));",
                MulDiv(14800, GetDpiForWindow(shell.hwnd), 96 * shell.scale));
            wcscat_s(script, ARRAYSIZE(script), reserve);
        }
        // The padding is in DIPs. CSS drag regions leave menus and actions live.
        wcscat_s(script, ARRAYSIZE(script),
            L"if(window===top) addEventListener('DOMContentLoaded',()=>{"
            L"const s=document.createElement('style');"
            L"s.textContent='[data-jnl-titlebar]{"
            L"app-region:drag;padding-right:var(--jnl-caption-inset,var(--caption-width,148px));min-height:32px}"
            L"[data-jnl-titlebar] :is(button,nav,label,input,select,a,[role=button]){app-region:no-drag}';"
            L"document.head.append(s);"
            L"chrome.webview.addEventListener('message',({data:d})=>{if(d.event==='host.themeChanged')"
            L"document.documentElement.style.setProperty('--jnl-caption-inset',d.payload.fullscreen?'0px':'')})"
            L"});");
    } else if (workspace) {
        // The standard caption already shows the app icon and title.
        wcscat_s(script, ARRAYSIZE(script),
            L"if(window===top) addEventListener('DOMContentLoaded',()=>{"
            L"const s=document.createElement('style');"
            L"s.textContent='[data-jnl-titlebar] > :is(img:first-child,strong:nth-child(2))"
            L"{display:none}'; document.head.append(s)});");
    }
    return web->lpVtbl->AddScriptToExecuteOnDocumentCreated(web, script, &scriptReady);
}

HANDLER(created, ICoreWebView2CreateCoreWebView2ControllerCompletedHandler,
        HRESULT error, ICoreWebView2Controller *value) {
    if (SUCCEEDED(error) && value) {
        controller = value;
        controller->lpVtbl->AddRef(controller);
        error = configure();
    } else if (SUCCEEDED(error)) error = E_FAIL;
    if (FAILED(error)) fail(localized(IDS_CONFIGURE), error);
    return S_OK;
}

HANDLER(available, ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler,
        HRESULT error, ICoreWebView2Environment *value) {
    if (SUCCEEDED(error) && value) {
        environment = value;
        environment->lpVtbl->AddRef(environment);
        if (workspace && shell.integrated) {
            WNDCLASSW wc = {.lpfnWndProc = DefWindowProcW, .hInstance = GetModuleHandleW(NULL),
                            .lpszClassName = L"JiGuang.NegativeLab.WebRegion"};
            if (RegisterClassW(&wc)) container = CreateWindowExW(0, wc.lpszClassName, NULL,
                WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN, 0, 0, 1, 1, shell.hwnd, NULL, wc.hInstance, NULL);
            if (!container) error = last_error();
        }
        if (SUCCEEDED(error)) error = environment->lpVtbl->CreateCoreWebView2Controller(environment,
            container ? container : shell.hwnd, &created);
    } else if (SUCCEEDED(error)) error = E_FAIL;
    if (FAILED(error)) fail(localized(IDS_BROWSER), error);
    return S_OK;
}

// Supply the test port through the loader's COM contract as well. Some
// WebView2 distributions ignore environment-only browser arguments.
// This object is immutable for the lifetime of the single test controller.
typedef ICoreWebView2EnvironmentOptions TestOptions;
static WCHAR testArgs[192];
static HRESULT STDMETHODCALLTYPE optionsQuery(TestOptions *self, REFIID iid, void **out) {
    if (!out) return E_POINTER;
    *out = NULL;
    if (!IsEqualIID(iid, &IID_IUnknown) && !IsEqualIID(iid, &IID_ICoreWebView2EnvironmentOptions))
        return E_NOINTERFACE;
    *out = self;
    return S_OK;
}
static ULONG STDMETHODCALLTYPE optionsAdd(TestOptions *self) { return 2; }
static ULONG STDMETHODCALLTYPE optionsRelease(TestOptions *self) { return 1; }
static HRESULT STDMETHODCALLTYPE arguments(TestOptions *self, LPWSTR *value) {
    return SHStrDupW(testArgs, value);
}
static HRESULT STDMETHODCALLTYPE defaultString(TestOptions *self, LPWSTR *value) { *value = NULL; return S_OK; }
static HRESULT STDMETHODCALLTYPE compatibleVersion(TestOptions *self, LPWSTR *value) {
    return SHStrDupW(L"140.0.3650.58", value);
}
static HRESULT STDMETHODCALLTYPE defaultFlag(TestOptions *self, BOOL *value) { *value = FALSE; return S_OK; }
static HRESULT STDMETHODCALLTYPE setString(TestOptions *self, LPCWSTR value) { return S_OK; }
static HRESULT STDMETHODCALLTYPE setFlag(TestOptions *self, BOOL value) { return S_OK; }
static ICoreWebView2EnvironmentOptionsVtbl testTable = {
    optionsQuery, optionsAdd, optionsRelease, arguments, setString, defaultString, setString,
    compatibleVersion, setString, defaultFlag, setFlag
};
static TestOptions testOptions = { &testTable };

HRESULT start_browser(void) {
    LPWSTR version = NULL;
    HRESULT hr = GetAvailableCoreWebView2BrowserVersionString(NULL, &version);
    if (FAILED(hr) || !version) {
        if (shell.mode != NORMAL) return FAILED(hr) ? hr : E_FAIL;
        if (MessageBoxW(shell.hwnd, localized(IDS_RUNTIME),
            APP, MB_YESNO | MB_ICONINFORMATION) == IDYES && FAILED(jnl_external(BOOTSTRAPPER)))
            fail(localized(IDS_DOWNLOAD), E_FAIL);
        jnl_finish(0);
        return S_OK;
    }
    shell.notify(shell.context, "runtime", version, NULL);
    CoTaskMemFree(version);

    DWORD length = GetModuleFileNameW(NULL, folder, ARRAYSIZE(folder));
    if (!length || length >= ARRAYSIZE(folder)-32) return E_FAIL;
    WCHAR *base = wcsrchr(folder, L'\\');
    if (!base) return E_FAIL;
    wcscpy_s(base, ARRAYSIZE(folder) - (base - folder), L"\\ui\\index.html");
    BOOL hasUI = GetFileAttributesW(folder) != INVALID_FILE_ATTRIBUTES;
    if (!hasUI && shell.mode == NORMAL) {
        fail(localized(IDS_MISSING), HRESULT_FROM_WIN32(ERROR_FILE_NOT_FOUND));
        return E_FAIL;
    }
    wcscpy_s(base, ARRAYSIZE(folder) - (base - folder), L"\\ui");
    workspace = hasUI && shell.mode != SELF_TEST;
    page = shell.mode == SELF_TEST ? ORIGIN L"jnl-bridge-test.html" :
        shell.mode == NORMAL ? ORIGIN L"index.html" :
        hasUI ? ORIGIN L"index.html?mock=1" : ORIGIN L"jnl-bridge-test.html?mock=1";
    if (workspace && shell.mode == NORMAL) {
        // Follow the native UI language. A scale review may exercise both
        // catalogues on a single display without changing any user setting.
        BOOL english = PRIMARYLANGID(GetUserDefaultUILanguage()) != LANG_CHINESE;
        WCHAR language[8];
        if (shell.review && GetEnvironmentVariableW(L"JNL_REVIEW_LANGUAGE", language, ARRAYSIZE(language)) == 2) {
            if (!wcscmp(language, L"en")) english = TRUE;
            if (!wcscmp(language, L"zh")) english = FALSE;
        }
        if (english) page = ORIGIN L"index.html?lang=en";
    }
    if (workspace && shell.mode == SMOKE && shell.review) {
        static WCHAR reviewPage[160];
        WCHAR scene[16];
        DWORD count = GetEnvironmentVariableW(L"JNL_REVIEW_SCENE", scene, ARRAYSIZE(scene));
        if (!count || count >= ARRAYSIZE(scene) || (wcscmp(scene, L"strip") &&
            wcscmp(scene, L"update") && wcscmp(scene, L"empty") && wcscmp(scene, L"zoom") &&
            wcscmp(scene, L"color") && wcscmp(scene, L"crop") && wcscmp(scene, L"mask") &&
            wcscmp(scene, L"queue") && wcscmp(scene, L"split") && wcscmp(scene, L"palette") &&
            wcscmp(scene, L"settings") && wcscmp(scene, L"export"))) scene[0] = 0;
        swprintf(reviewPage, ARRAYSIZE(reviewPage), ORIGIN L"index.html?mock=1&theme=%ls&%ls",
                 shell.theme.dark ? L"dark" : L"light", scene);
        page = reviewPage;
    }
    shell.notify(shell.context, "page", page, NULL);

    WCHAR data[32768];
    if (shell.mode) {
        DWORD n = GetTempPathW(ARRAYSIZE(data), data);
        if (!n || n > ARRAYSIZE(data)-64) return E_FAIL;
        swprintf(data+n, ARRAYSIZE(data)-n, L"JNL-WebView2-%lu", GetCurrentProcessId());
    } else {
        WCHAR *local = NULL;
        CHECK(jnl_path(3, &local));
        int n = swprintf(data, ARRAYSIZE(data), L"%ls\\WebView2", local);
        free(local);
        if (n < 0) return E_FAIL;
    }
    // Set before controller creation to cover its very first composition.
    SetEnvironmentVariableW(L"WEBVIEW2_DEFAULT_BACKGROUND_COLOR", L"00000000");
    if (shell.mode && !shell.review) SetEnvironmentVariableW(L"WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS",
        L"--disable-gpu --disable-backgrounding-occluded-windows --disable-renderer-backgrounding");
    WCHAR test[2], port[6];
    if (!shell.mode && shell.devtools && GetEnvironmentVariableW(L"JNL_DEFAULTS_SUITE", NULL, 0) > 1 &&
        GetEnvironmentVariableW(L"JNL_E2E", test, 2) == 1 && test[0] == L'1') {
        DWORD n = GetEnvironmentVariableW(L"JNL_E2E_PORT", port, ARRAYSIZE(port));
        if (n && n < ARRAYSIZE(port) && wcsspn(port, L"0123456789") == n &&
            _wtoi(port) > 0 && _wtoi(port) <= 65535) {
            swprintf(testArgs, ARRAYSIZE(testArgs),
                L"--remote-debugging-port=%ls --remote-debugging-address=127.0.0.1 "
                L"--disable-backgrounding-occluded-windows", port);
            SetEnvironmentVariableW(L"WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS", NULL);
            return CreateCoreWebView2EnvironmentWithOptions(NULL, data, &testOptions, &available);
        }
    }
    return CreateCoreWebView2EnvironmentWithOptions(NULL, data, NULL, &available);
}

void close_browser(void) {
    if (controller) controller->lpVtbl->Close(controller);
    RELEASE(capture);
    RELEASE(sharedWeb);
    RELEASE(sharedEnvironment);
    RELEASE(web);
    RELEASE(controller);
    RELEASE(environment);
    while (firstMessage) {
        Message *item = firstMessage;
        firstMessage = item->next;
        free(item);
    }
    lastMessage = NULL;
}

HANDLER(captured, ICoreWebView2CapturePreviewCompletedHandler, HRESULT error) {
    WCHAR path[32768];
    if (swprintf(path, ARRAYSIZE(path), L"%ls\\window-%d.png", shell.output, shell.scale) < 0)
        error = E_INVALIDARG;
    if (SUCCEEDED(error)) error = capture_window(path, capture);
    RELEASE(capture);
    if (SUCCEEDED(error) && shell.scale == 100) {
        shell.scale = 150;
        error = set_scale();
        resize_browser();
        if (SUCCEEDED(error)) SetTimer(shell.hwnd, CAPTURE_TIMER, 1500, NULL);
    } else if (SUCCEEDED(error)) jnl_finish(1);
    if (FAILED(error)) fail(L"Cannot capture window", error);
    return S_OK;
}

void capture_browser(void) {
    WCHAR path[32768];
    if (swprintf(path, ARRAYSIZE(path), L"%ls\\webview-%d.png", shell.output, shell.scale) < 0) {
        fail(L"Capture path too long", E_INVALIDARG);
        return;
    }
    HRESULT hr = SHCreateStreamOnFileEx(path, STGM_CREATE | STGM_READWRITE | STGM_SHARE_EXCLUSIVE,
                                        FILE_ATTRIBUTE_NORMAL, TRUE, NULL, &capture);
    if (SUCCEEDED(hr)) hr = web->lpVtbl->CapturePreview(web, COREWEBVIEW2_CAPTURE_PREVIEW_IMAGE_FORMAT_PNG,
                                                       capture, &captured);
    if (FAILED(hr)) fail(L"Cannot capture WebView2", hr);
}
