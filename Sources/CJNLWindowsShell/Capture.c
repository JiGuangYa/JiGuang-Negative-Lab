#include "Shell.h"
#include <wincodec.h>

// A service desktop can report success while PrintWindow returns a completely
// blank backing store. Check the non-client and browser regions independently.
static BOOL has_detail(const DWORD *bits, UINT width, RECT area) {
    if (IsRectEmpty(&area)) return FALSE;
    DWORD first = bits[area.top * width + area.left] & 0xffffff;
    for (LONG y = area.top; y < area.bottom; ++y)
        for (LONG x = area.left; x < area.right; ++x)
            if ((bits[y * width + x] & 0xffffff) != first) return TRUE;
    return FALSE;
}

// DirectComposition children can be absent from WM_PRINT. Use the PNG from
// this exact CapturePreview, at native pixel size, over the solid fallback.
// WIC supplies premultiplied BGRA. A fractional CSS pixel may round up by one.
static HRESULT copy_preview(IWICImagingFactory *factory, IStream *png, RECT client,
                            DWORD *bits, UINT width) {
    IWICBitmapDecoder *decoder = NULL;
    IWICBitmapFrameDecode *frame = NULL;
    IWICFormatConverter *converter = NULL;
    LARGE_INTEGER start = {0};
    HRESULT hr = IStream_Seek(png, start, STREAM_SEEK_SET, NULL);
    if (SUCCEEDED(hr)) hr = IWICImagingFactory_CreateDecoderFromStream(factory, png, NULL,
        WICDecodeMetadataCacheOnLoad, &decoder);
    if (SUCCEEDED(hr)) hr = IWICBitmapDecoder_GetFrame(decoder, 0, &frame);
    if (SUCCEEDED(hr)) hr = IWICImagingFactory_CreateFormatConverter(factory, &converter);
    if (SUCCEEDED(hr)) hr = IWICFormatConverter_Initialize(converter, (IWICBitmapSource *)frame,
        &GUID_WICPixelFormat32bppPBGRA, WICBitmapDitherTypeNone, NULL, 0, WICBitmapPaletteTypeCustom);
    UINT w = 0, h = 0;
    if (SUCCEEDED(hr)) hr = IWICFormatConverter_GetSize(converter, &w, &h);
    int cw = client.right-client.left, ch = client.bottom-client.top;
    if (SUCCEEDED(hr) && (abs((int)w-cw) > 2 || abs((int)h-ch) > 2)) hr = E_UNEXPECTED;
    if (SUCCEEDED(hr)) {
        WICRect box = {0, 0, min((int)w,cw), min((int)h,ch)};
        BYTE *dst = (BYTE *)(bits + client.top * width + client.left);
        hr = IWICFormatConverter_CopyPixels(converter, &box, width*4,
                                            ((box.Height-1)*width + box.Width)*4, dst);
        BYTE background = shell.theme.dark ? 32 : 243;
        for (int y = 0; SUCCEEDED(hr) && y < box.Height; ++y) {
            BYTE *pixel = dst + y*width*4;
            for (int x = 0; x < box.Width; ++x, pixel += 4) {
                int base = (background * (255-pixel[3]) + 127)/255;
                for (int i = 0; i < 3; ++i) pixel[i] = (BYTE)min(255, pixel[i]+base);
            }
        }
    }
    if (converter) IWICFormatConverter_Release(converter);
    if (frame) IWICBitmapFrameDecode_Release(frame);
    if (decoder) IWICBitmapDecoder_Release(decoder);
    return hr;
}

static HRESULT save_png(IWICImagingFactory *factory, LPCWSTR path, DWORD *pixels, UINT width, UINT height) {
    IWICBitmapEncoder *encoder = NULL;
    IWICBitmapFrameEncode *frame = NULL;
    IWICStream *stream = NULL;
    WICPixelFormatGUID format = GUID_WICPixelFormat32bppBGRA;
    for (size_t i = 0; i < (size_t)width*height; ++i) pixels[i] |= 0xff000000;
    HRESULT hr = IWICImagingFactory_CreateStream(factory, &stream);
    if (SUCCEEDED(hr)) hr = IWICStream_InitializeFromFilename(stream, path, GENERIC_WRITE);
    if (SUCCEEDED(hr)) hr = IWICImagingFactory_CreateEncoder(factory, &GUID_ContainerFormatPng, NULL, &encoder);
    if (SUCCEEDED(hr)) hr = IWICBitmapEncoder_Initialize(encoder, (IStream *)stream, WICBitmapEncoderNoCache);
    if (SUCCEEDED(hr)) hr = IWICBitmapEncoder_CreateNewFrame(encoder, &frame, NULL);
    if (SUCCEEDED(hr)) hr = IWICBitmapFrameEncode_Initialize(frame, NULL);
    if (SUCCEEDED(hr)) hr = IWICBitmapFrameEncode_SetSize(frame, width, height);
    if (SUCCEEDED(hr)) hr = IWICBitmapFrameEncode_SetPixelFormat(frame, &format);
    if (SUCCEEDED(hr) && !IsEqualGUID(&format, &GUID_WICPixelFormat32bppBGRA)) hr = E_FAIL;
    if (SUCCEEDED(hr)) hr = IWICBitmapFrameEncode_WritePixels(frame, height, width*4, width*height*4, (BYTE *)pixels);
    if (SUCCEEDED(hr)) hr = IWICBitmapFrameEncode_Commit(frame);
    if (SUCCEEDED(hr)) hr = IWICBitmapEncoder_Commit(encoder);
    if (frame) IWICBitmapFrameEncode_Release(frame);
    if (encoder) IWICBitmapEncoder_Release(encoder);
    if (stream) IWICStream_Release(stream);
    return hr;
}

HRESULT capture_window(LPCWSTR path, IStream *preview) {
    RECT rect, client;
    POINT offset = {0};
    if (!GetWindowRect(shell.hwnd, &rect) || !GetClientRect(shell.hwnd, &client) ||
        !ClientToScreen(shell.hwnd, &offset)) return last_error();
    OffsetRect(&client, offset.x-rect.left, offset.y-rect.top);
    UINT width = rect.right - rect.left, height = rect.bottom - rect.top;
    if (client.left < 0 || client.top < (shell.overlay ? 0 : 1) || client.right > (LONG)width || client.bottom > (LONG)height)
        return E_UNEXPECTED;
    IWICImagingFactory *factory = NULL;
    HRESULT hr = CoCreateInstance(&CLSID_WICImagingFactory, NULL, CLSCTX_INPROC_SERVER,
                                  &IID_IWICImagingFactory, (void **)&factory);
    if (FAILED(hr)) return hr;
    BITMAPINFO info = {{sizeof(BITMAPINFOHEADER), width, -(LONG)height, 1, 32, BI_RGB}};
    DWORD *bits = NULL;
    HDC dc = CreateCompatibleDC(NULL);
    HBITMAP bitmap = CreateDIBSection(dc, &info, DIB_RGB_COLORS, (void **)&bits, NULL, 0);
    if (!dc || !bitmap) hr = E_OUTOFMEMORY;
    else {
        HGDIOBJ prior = SelectObject(dc, bitmap);
        RECT caption = {client.left, 0, client.right, client.top};
        if (shell.overlay) {
            caption.left = client.right - 138;
            caption.bottom = 32;
        }
        BOOL printed = PrintWindow(shell.hwnd, dc, PW_RENDERFULLCONTENT);
        GdiFlush();
        BOOL child = printed && has_detail(bits, width, client);
        LPCWSTR source = L"PrintWindow";
        if (!printed || !has_detail(bits, width, caption)) {
            // WM_PRINT draws a full classic title even on an extended frame.
            // Clip it to the actual non-client controls or it obscures menus.
            int saved = SaveDC(dc);
            IntersectClipRect(dc, caption.left, caption.top, caption.right, caption.bottom);
            SendMessageW(shell.hwnd, WM_PRINT, (WPARAM)dc, PRF_NONCLIENT);
            RestoreDC(dc, saved);
            GdiFlush();
            source = L"WM_PRINT";
            if (!has_detail(bits, width, caption)) {
                // No DWM surface in noninteractive Windows sessions. Ask
                // USER32 to render this HWND's standard non-client controls.
                if (!DrawCaption(shell.hwnd, dc, &caption, DC_ACTIVE | DC_ICON | DC_TEXT | DC_BUTTONS))
                    hr = last_error();
                source = L"DrawCaption";
                GdiFlush();
            }
        }
        SelectObject(dc, prior);
        if (SUCCEEDED(hr) && !child) hr = copy_preview(factory, preview, client, bits, width);
        if (SUCCEEDED(hr)) hr = save_png(factory, path, bits, width, height);
        WCHAR method[100];
        swprintf(method, ARRAYSIZE(method), L"%ls%ls", source, child ? L"" : L" + CapturePreview");
        shell.notify(shell.context, shell.scale == 100 ? "capture100" : "capture150", method, NULL);
    }
    DeleteObject(bitmap);
    DeleteDC(dc);
    IWICImagingFactory_Release(factory);
    return hr;
}
