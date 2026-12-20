#define COBJMACROS
#include <windows.h>
#include <wincodec.h>
#include "JNLJPEG.h"

#define CHECK(expr) do { hr = (expr); if (FAILED(hr)) goto cleanup; } while (0)
#define RELEASE(o) do { if (o) IUnknown_Release((IUnknown *)(o)); } while (0)

int32_t jnl_jpeg(const uint8_t *rgba, uint32_t width, uint32_t height,
                 float quality, uint8_t **output, uint32_t *length) {
    IWICImagingFactory *factory = NULL;
    IWICBitmapEncoder *encoder = NULL;
    IWICBitmapFrameEncode *frame = NULL;
    IPropertyBag2 *properties = NULL;
    IStream *stream = NULL;
    BYTE *row = NULL;
    HRESULT init = CoInitializeEx(NULL, COINIT_MULTITHREADED);
    if (FAILED(init) && init != RPC_E_CHANGED_MODE) return init;
    HRESULT hr;
    CHECK(CoCreateInstance(&CLSID_WICImagingFactory, NULL, CLSCTX_INPROC_SERVER,
                           &IID_IWICImagingFactory, (void **)&factory));
    CHECK(CreateStreamOnHGlobal(NULL, TRUE, &stream));
    CHECK(IWICImagingFactory_CreateEncoder(factory, &GUID_ContainerFormatJpeg, NULL, &encoder));
    CHECK(IWICBitmapEncoder_Initialize(encoder, stream, WICBitmapEncoderNoCache));
    CHECK(IWICBitmapEncoder_CreateNewFrame(encoder, &frame, &properties));
    PROPBAG2 property = {0};
    property.pstrName = L"ImageQuality";
    VARIANT value = {0};
    V_VT(&value) = VT_R4;
    V_R4(&value) = quality;
    CHECK(IPropertyBag2_Write(properties, 1, &property, &value));
    CHECK(IWICBitmapFrameEncode_Initialize(frame, properties));
    CHECK(IWICBitmapFrameEncode_SetSize(frame, width, height));
    WICPixelFormatGUID format = GUID_WICPixelFormat24bppBGR;
    CHECK(IWICBitmapFrameEncode_SetPixelFormat(frame, &format));
    if (!IsEqualGUID(&format, &GUID_WICPixelFormat24bppBGR)) { hr = E_FAIL; goto cleanup; }
    row = malloc((size_t)width * 3);
    if (!row) { hr = E_OUTOFMEMORY; goto cleanup; }
    for (uint32_t y = 0; y < height; y++) {
        for (uint32_t x = 0; x < width; x++, rgba += 4) {
            row[x*3] = rgba[2];
            row[x*3+1] = rgba[1];
            row[x*3+2] = rgba[0];
        }
        CHECK(IWICBitmapFrameEncode_WritePixels(frame, 1, width*3, width*3, row));
    }
    CHECK(IWICBitmapFrameEncode_Commit(frame));
    CHECK(IWICBitmapEncoder_Commit(encoder));
    STATSTG stat;
    CHECK(IStream_Stat(stream, &stat, STATFLAG_NONAME));
    if (stat.cbSize.HighPart) { hr = E_OUTOFMEMORY; goto cleanup; }
    *length = stat.cbSize.LowPart;
    LARGE_INTEGER start = {0};
    CHECK(IStream_Seek(stream, start, STREAM_SEEK_SET, NULL));
    *output = malloc(*length);
    if (!*output) { hr = E_OUTOFMEMORY; goto cleanup; }
    ULONG actual;
    CHECK(IStream_Read(stream, *output, *length, &actual));
    if (actual != *length) hr = E_FAIL;
cleanup:
    free(row);
    RELEASE(properties);
    RELEASE(frame);
    RELEASE(encoder);
    RELEASE(stream);
    RELEASE(factory);
    if (SUCCEEDED(init)) CoUninitialize();
    return hr;
}

void jnl_jpeg_free(void *data) { free(data); }
