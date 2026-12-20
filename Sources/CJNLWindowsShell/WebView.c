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
            fail(L"Could not load the bundled UI", HRESULT_FROM_WIN32(status));
    }
    return S_OK;
}

static HRESULT queue_message(BOOL drop, LPCWSTR text) {
    WCHAR *copy = _wcsdup(text);
    if (!copy) return E_OUTOFMEMORY;
    if (PostMessageW(shell.hwnd, WEB_MESSAGE, drop, (LPARAM)copy)) return S_OK;
    free(copy);
    return last_error();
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

static HRESULT configure_settings(void) {
    ICoreWebView2Settings *settings = NULL;
    CHECK(web->lpVtbl->get_Settings(web, &settings));
    HRESULT hr = settings->lpVtbl->put_AreDevToolsEnabled(settings, shell.devtools);
    if (SUCCEEDED(hr)) hr = settings->lpVtbl->put_AreDefaultContextMenusEnabled(settings, shell.devtools);
    if (SUCCEEDED(hr)) hr = settings->lpVtbl->put_IsStatusBarEnabled(settings, FALSE);
    if (SUCCEEDED(hr)) hr = settings->lpVtbl->put_IsZoomControlEnabled(settings, FALSE);
    ICoreWebView2Settings3 *keys = NULL;
    if (SUCCEEDED(hr)) hr = QUERY(settings, ICoreWebView2Settings3, keys);
    if (SUCCEEDED(hr)) hr = keys->lpVtbl->put_AreBrowserAcceleratorKeysEnabled(keys, shell.devtools);
    ICoreWebView2Settings9 *regions = NULL;
    if (SUCCEEDED(hr) && shell.integrated && SUCCEEDED(QUERY(settings, ICoreWebView2Settings9, regions)))
        hr = regions->lpVtbl->put_IsNonClientRegionSupportEnabled(regions, TRUE);
    RELEASE(regions);
    RELEASE(keys);
    RELEASE(settings);
    return hr;
}

void resize_browser(void) {
    if (!controller) return;
    RECT bounds;
    GetClientRect(shell.hwnd, &bounds);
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
    if (FAILED(error)) fail(L"Cannot navigate to the UI", error);
    return S_OK;
}

static HRESULT configure(void) {
    CHECK(controller->lpVtbl->get_CoreWebView2(controller, &web));
    ICoreWebView2Controller2 *background = NULL;
    CHECK(QUERY(controller, ICoreWebView2Controller2, background));
    HRESULT hr = background->lpVtbl->put_DefaultBackgroundColor(background, (COREWEBVIEW2_COLOR){0});
    RELEASE(background);
    CHECK(hr);
    if (shell.mode == SMOKE) CHECK(set_scale());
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
    return web->lpVtbl->AddScriptToExecuteOnDocumentCreated(web,
        L"if (window === top && location.origin === 'https://app.jnl.local') {"
        L" addEventListener('dragover', e => {if(e.dataTransfer.types.includes('Files')) e.preventDefault()}, true);"
        L" addEventListener('drop', e => {const files=Array.from(e.dataTransfer.files);"
        L" if(files.length){e.preventDefault();e.stopImmediatePropagation();"
        L" chrome.webview.postMessageWithAdditionalObjects({v:1,kind:'event',event:'ui.drop',payload:{}},files)}}"
        L" ,true);}", &scriptReady);
}

HANDLER(created, ICoreWebView2CreateCoreWebView2ControllerCompletedHandler,
        HRESULT error, ICoreWebView2Controller *value) {
    if (SUCCEEDED(error) && value) {
        controller = value;
        controller->lpVtbl->AddRef(controller);
        error = configure();
    } else if (SUCCEEDED(error)) error = E_FAIL;
    if (FAILED(error)) fail(L"Cannot configure WebView2. Update the Evergreen Runtime.", error);
    return S_OK;
}

HANDLER(available, ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler,
        HRESULT error, ICoreWebView2Environment *value) {
    if (SUCCEEDED(error) && value) {
        environment = value;
        environment->lpVtbl->AddRef(environment);
        error = environment->lpVtbl->CreateCoreWebView2Controller(environment, shell.hwnd, &created);
    } else if (SUCCEEDED(error)) error = E_FAIL;
    if (FAILED(error)) fail(L"Cannot create the WebView2 controller", error);
    return S_OK;
}

HRESULT start_browser(void) {
    LPWSTR version = NULL;
    HRESULT hr = GetAvailableCoreWebView2BrowserVersionString(NULL, &version);
    if (FAILED(hr) || !version) {
        if (shell.mode != NORMAL) return FAILED(hr) ? hr : E_FAIL;
        if (MessageBoxW(shell.hwnd, APP L" requires the Microsoft Edge WebView2 Runtime.\n"
            L"Download the Evergreen installer from Microsoft? Run it and then reopen the app.",
            APP, MB_YESNO | MB_ICONINFORMATION) == IDYES && FAILED(jnl_external(BOOTSTRAPPER)))
            fail(L"Cannot open the WebView2 download", E_FAIL);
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
        fail(L"Missing ui\\index.html. Install the complete application.", HRESULT_FROM_WIN32(ERROR_FILE_NOT_FOUND));
        return E_FAIL;
    }
    wcscpy_s(base, ARRAYSIZE(folder) - (base - folder), L"\\ui");
    page = shell.mode == SELF_TEST ? ORIGIN L"jnl-bridge-test.html" :
        shell.mode == NORMAL ? ORIGIN L"index.html" :
        hasUI ? ORIGIN L"index.html?mock=1" : ORIGIN L"jnl-bridge-test.html?mock=1";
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
    if (shell.mode) SetEnvironmentVariableW(L"WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS",
        L"--disable-gpu --disable-backgrounding-occluded-windows --disable-renderer-backgrounding");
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
}

HANDLER(captured, ICoreWebView2CapturePreviewCompletedHandler, HRESULT error) {
    RELEASE(capture);
    WCHAR path[32768];
    if (swprintf(path, ARRAYSIZE(path), L"%ls\\window-%d.png", shell.output, shell.scale) < 0)
        error = E_INVALIDARG;
    if (SUCCEEDED(error)) error = capture_window(path);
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
    HRESULT hr = SHCreateStreamOnFileEx(path, STGM_CREATE | STGM_WRITE | STGM_SHARE_EXCLUSIVE,
                                        FILE_ATTRIBUTE_NORMAL, TRUE, NULL, &capture);
    if (SUCCEEDED(hr)) hr = web->lpVtbl->CapturePreview(web, COREWEBVIEW2_CAPTURE_PREVIEW_IMAGE_FORMAT_PNG,
                                                       capture, &captured);
    if (FAILED(hr)) fail(L"Cannot capture WebView2", hr);
}
