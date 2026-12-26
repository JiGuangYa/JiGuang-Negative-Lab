#define COBJMACROS
#define UNICODE
#define _UNICODE
#define WIN32_LEAN_AND_MEAN
#define _WIN32_WINNT 0x0A00
#include <windows.h>
#include <shlobj.h>
#include <shobjidl.h>
#include <shellapi.h>
#include <wincodec.h>
#include <wchar.h>
#include "CJNLWindowsShare.h"

static HRESULT last_error(void) {
    DWORD error = GetLastError();
    return error ? HRESULT_FROM_WIN32(error) : E_FAIL;
}

uint32_t jnl_share_revision(void) { return GetClipboardSequenceNumber(); }

int32_t jnl_share_file_list(const uint16_t *paths, void **memory) {
    *memory = NULL;
    size_t length = 0;
    while (paths[length]) length += wcslen(paths + length) + 1;
    if (!length) return E_INVALIDARG;
    // Zero-initialised, so the list ends with its second NUL.
    HGLOBAL data = GlobalAlloc(GHND, sizeof(DROPFILES) + (length + 1) * sizeof(WCHAR));
    if (!data) return E_OUTOFMEMORY;
    DROPFILES *files = GlobalLock(data);
    if (!files) {
        GlobalFree(data);
        return E_OUTOFMEMORY;
    }
    files->pFiles = sizeof(DROPFILES);
    files->fWide = TRUE;
    WCHAR *text = (WCHAR *)(files + 1);
    memcpy(text, paths, length * sizeof(WCHAR));
    for (size_t i = 0; i < length; i++) if (text[i] == L'/') text[i] = L'\\';
    GlobalUnlock(data);
    *memory = data;
    return S_OK;
}

// Rows from the bottom up, as every program understands them.
static HRESULT bitmap(IWICBitmapSource *source, HGLOBAL *memory) {
    UINT width = 0, height = 0;
    HRESULT hr = IWICBitmapSource_GetSize(source, &width, &height);
    if (FAILED(hr)) return hr;
    if (!width || !height || width > 30000 || height > 30000) return E_INVALIDARG;
    size_t stride = ((size_t)width * 3 + 3) & ~(size_t)3, size = stride * height;
    if (size > 0x7fffffff) return E_OUTOFMEMORY;
    HGLOBAL data = GlobalAlloc(GHND, sizeof(BITMAPINFOHEADER) + size);
    if (!data) return E_OUTOFMEMORY;
    BITMAPINFOHEADER *header = GlobalLock(data);
    if (!header) {
        GlobalFree(data);
        return E_OUTOFMEMORY;
    }
    header->biSize = sizeof(*header);
    header->biWidth = (LONG)width;
    header->biHeight = (LONG)height;
    header->biPlanes = 1;
    header->biBitCount = 24;
    header->biCompression = BI_RGB;
    header->biSizeImage = (DWORD)size;
    BYTE *pixels = (BYTE *)(header + 1), *row = malloc(stride);
    hr = row ? IWICBitmapSource_CopyPixels(source, NULL, (UINT)stride, (UINT)size, pixels) : E_OUTOFMEMORY;
    for (UINT y = 0; SUCCEEDED(hr) && y < height / 2; y++) {
        BYTE *top = pixels + y * stride, *bottom = pixels + (height - 1 - y) * stride;
        memcpy(row, top, stride);
        memcpy(top, bottom, stride);
        memcpy(bottom, row, stride);
    }
    free(row);
    GlobalUnlock(data);
    if (FAILED(hr)) GlobalFree(data);
    else *memory = data;
    return hr;
}

int32_t jnl_share_picture(const uint16_t *path, void **memory) {
    *memory = NULL;
    IWICImagingFactory *factory = NULL;
    IWICBitmapDecoder *decoder = NULL;
    IWICBitmapFrameDecode *frame = NULL;
    IWICFormatConverter *converter = NULL;
    HRESULT hr = CoCreateInstance(&CLSID_WICImagingFactory, NULL, CLSCTX_INPROC_SERVER,
        &IID_IWICImagingFactory, (void **)&factory);
    if (SUCCEEDED(hr)) hr = IWICImagingFactory_CreateDecoderFromFilename(factory, path, NULL,
        GENERIC_READ, WICDecodeMetadataCacheOnDemand, &decoder);
    if (SUCCEEDED(hr)) hr = IWICBitmapDecoder_GetFrame(decoder, 0, &frame);
    if (SUCCEEDED(hr)) hr = IWICImagingFactory_CreateFormatConverter(factory, &converter);
    if (SUCCEEDED(hr)) hr = IWICFormatConverter_Initialize(converter, (IWICBitmapSource *)frame,
        &GUID_WICPixelFormat24bppBGR, WICBitmapDitherTypeNone, NULL, 0, WICBitmapPaletteTypeCustom);
    HGLOBAL data = NULL;
    if (SUCCEEDED(hr)) hr = bitmap((IWICBitmapSource *)converter, &data);
    if (SUCCEEDED(hr)) *memory = data;
    if (converter) IWICFormatConverter_Release(converter);
    if (frame) IWICBitmapFrameDecode_Release(frame);
    if (decoder) IWICBitmapDecoder_Release(decoder);
    if (factory) IWICImagingFactory_Release(factory);
    return hr;
}

// Another program often holds the clipboard open for a moment.
static BOOL open_clipboard(HWND owner) {
    for (int attempt = 0; !OpenClipboard(owner); attempt++) {
        if (attempt == 20) return FALSE;
        Sleep(25);
    }
    return TRUE;
}

int32_t jnl_share_copy(const uint16_t *paths) {
    void *files = NULL, *picture = NULL;
    HRESULT hr = jnl_share_file_list(paths, &files);
    if (SUCCEEDED(hr) && !paths[wcslen(paths) + 1]) hr = jnl_share_picture(paths, &picture);
    // EmptyClipboard makes the window that opened it the owner, and without
    // one no data is taken.
    HWND owner = SUCCEEDED(hr) ? CreateWindowExW(0, L"STATIC", NULL, 0, 0, 0, 0, 0, HWND_MESSAGE, NULL, NULL, NULL) : NULL;
    if (SUCCEEDED(hr) && !owner) hr = last_error();
    if (SUCCEEDED(hr) && !open_clipboard(owner)) hr = last_error();
    else if (SUCCEEDED(hr)) {
        if (!EmptyClipboard()) hr = last_error();
        // The clipboard owns what it took.
        if (SUCCEEDED(hr)) {
            if (SetClipboardData(CF_HDROP, files)) files = NULL;
            else hr = last_error();
        }
        if (SUCCEEDED(hr) && picture) {
            if (SetClipboardData(CF_DIB, picture)) picture = NULL;
            else hr = last_error();
        }
        CloseClipboard();
    }
    if (owner) DestroyWindow(owner);
    if (files) GlobalFree(files);
    if (picture) GlobalFree(picture);
    return hr;
}

static HRESULT data_object(const uint16_t *paths, void **object) {
    *object = NULL;
    UINT count = 0;
    for (const uint16_t *path = paths; *path; path += wcslen(path) + 1) count++;
    if (!count) return E_INVALIDARG;
    PIDLIST_ABSOLUTE *items = calloc(count, sizeof(*items));
    if (!items) return E_OUTOFMEMORY;
    HRESULT hr = S_OK;
    UINT parsed = 0;
    for (const uint16_t *path = paths; *path && SUCCEEDED(hr); path += wcslen(path) + 1) {
        // The shell only knows paths with backslashes.
        WCHAR *native = _wcsdup(path);
        if (!native) hr = E_OUTOFMEMORY;
        else {
            for (WCHAR *c = native; *c; c++) if (*c == L'/') *c = L'\\';
            hr = SHParseDisplayName(native, NULL, &items[parsed], 0, NULL);
            if (SUCCEEDED(hr)) parsed++;
            free(native);
        }
    }
    IShellItemArray *array = NULL;
    if (SUCCEEDED(hr)) hr = SHCreateShellItemArrayFromIDLists(count, (PCIDLIST_ABSOLUTE_ARRAY)items, &array);
    // The shell's own object offers every format programs ask Explorer for,
    // and brings the picture under the pointer with its count.
    if (SUCCEEDED(hr)) hr = IShellItemArray_BindToHandler(array, NULL, &BHID_DataObject, &IID_IDataObject, object);
    if (array) IShellItemArray_Release(array);
    for (UINT i = 0; i < parsed; i++) CoTaskMemFree(items[i]);
    free(items);
    return hr;
}

int32_t jnl_share_dragged_files(const uint16_t *paths, void **memory) {
    *memory = NULL;
    IDataObject *data = NULL;
    HRESULT hr = data_object(paths, (void **)&data);
    if (FAILED(hr)) return hr;
    FORMATETC format = { CF_HDROP, NULL, DVASPECT_CONTENT, -1, TYMED_HGLOBAL };
    STGMEDIUM medium = { 0 };
    hr = IDataObject_GetData(data, &format, &medium);
    if (SUCCEEDED(hr)) {
        *memory = OleDuplicateData(medium.hGlobal, CF_HDROP, GMEM_MOVEABLE);
        if (!*memory) hr = E_OUTOFMEMORY;
        ReleaseStgMedium(&medium);
    }
    IDataObject_Release(data);
    return hr;
}

int32_t jnl_share_pointer_outside(void) {
    POINT at;
    HWND hwnd = GetCursorPos(&at) ? WindowFromPoint(at) : NULL;
    if (!hwnd) return 0;
    // The page itself runs in another process, inside a window of this one.
    DWORD owner = 0;
    GetWindowThreadProcessId(GetAncestor(hwnd, GA_ROOT), &owner);
    return owner != GetCurrentProcessId();
}

enum { DRAG_MESSAGE = WM_APP + 1 };
typedef struct {
    IDataObject *data;
    jnl_share_done done;
    void *context;
} Drag;

static int32_t run_drag(const Drag *drag) {
    // The physical button, so that swapped buttons count as well.
    int button = GetSystemMetrics(SM_SWAPBUTTON) ? VK_RBUTTON : VK_LBUTTON;
    if (!(GetAsyncKeyState(button) & 0x8000)) return 2;
    DWORD effect = DROPEFFECT_NONE;
    HRESULT hr = SHDoDragDrop(GetActiveWindow(), drag->data, NULL, DROPEFFECT_COPY, &effect);
    if (FAILED(hr)) return hr;
    return hr == DRAGDROP_S_DROP && effect != DROPEFFECT_NONE ? 0 : 1;
}

static LRESULT CALLBACK drag_procedure(HWND hwnd, UINT message, WPARAM wp, LPARAM lp) {
    if (message != DRAG_MESSAGE) return DefWindowProcW(hwnd, message, wp, lp);
    Drag *drag = (Drag *)lp;
    int32_t outcome = run_drag(drag);
    drag->done(drag->context, outcome);
    IDataObject_Release(drag->data);
    free(drag);
    DestroyWindow(hwnd);
    return 0;
}

int32_t jnl_share_drag(const uint16_t *paths, jnl_share_done done, void *context) {
    static const WCHAR name[] = L"JNLShareDrag";
    WNDCLASSW type = { .lpfnWndProc = drag_procedure, .hInstance = GetModuleHandleW(NULL), .lpszClassName = name };
    if (!RegisterClassW(&type) && GetLastError() != ERROR_CLASS_ALREADY_EXISTS) return last_error();
    Drag *drag = calloc(1, sizeof(*drag));
    if (!drag) return E_OUTOFMEMORY;
    drag->done = done;
    drag->context = context;
    HRESULT hr = data_object(paths, (void **)&drag->data);
    HWND inbox = SUCCEEDED(hr) ? CreateWindowExW(0, name, NULL, 0, 0, 0, 0, 0, HWND_MESSAGE, NULL, type.hInstance, NULL) : NULL;
    if (SUCCEEDED(hr) && !inbox) hr = last_error();
    if (SUCCEEDED(hr) && !PostMessageW(inbox, DRAG_MESSAGE, 0, (LPARAM)drag)) hr = last_error();
    if (FAILED(hr)) {
        if (inbox) DestroyWindow(inbox);
        if (drag->data) IDataObject_Release(drag->data);
        free(drag);
    }
    return hr;
}
