#define COBJMACROS
#define UNICODE
#define _UNICODE
#define WIN32_LEAN_AND_MEAN
#define _WIN32_WINNT 0x0A00
#include <windows.h>
#include <shlobj.h>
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
