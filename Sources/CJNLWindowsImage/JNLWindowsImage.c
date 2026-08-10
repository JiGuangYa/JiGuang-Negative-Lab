#define COBJMACROS

#include "CJNLWindowsImage.h"

#include <limits.h>
#include <stdlib.h>
#include <windows.h>
#include <wincodec.h>

static HRESULT jnl_utf8_to_wide(const char *source, wchar_t **destination) {
    if (source == NULL || destination == NULL) {
        return E_INVALIDARG;
    }

    int character_count = MultiByteToWideChar(
        CP_UTF8,
        MB_ERR_INVALID_CHARS,
        source,
        -1,
        NULL,
        0
    );
    if (character_count == 0) {
        return HRESULT_FROM_WIN32(GetLastError());
    }

    wchar_t *wide = (wchar_t *)malloc((size_t)character_count * sizeof(wchar_t));
    if (wide == NULL) {
        return E_OUTOFMEMORY;
    }

    if (MultiByteToWideChar(
            CP_UTF8,
            MB_ERR_INVALID_CHARS,
            source,
            -1,
            wide,
            character_count
        ) == 0) {
        HRESULT result = HRESULT_FROM_WIN32(GetLastError());
        free(wide);
        return result;
    }

    *destination = wide;
    return S_OK;
}

int32_t jnl_wic_decode_rgba8(
    const char *utf8_path,
    uint8_t **pixels,
    uint32_t *width,
    uint32_t *height,
    size_t *length
) {
    if (utf8_path == NULL || pixels == NULL || width == NULL ||
        height == NULL || length == NULL) {
        return (int32_t)E_INVALIDARG;
    }

    *pixels = NULL;
    *width = 0;
    *height = 0;
    *length = 0;

    HRESULT result = CoInitializeEx(NULL, COINIT_MULTITHREADED);
    BOOL should_uninitialize = SUCCEEDED(result);
    if (result == RPC_E_CHANGED_MODE) {
        result = S_OK;
    }
    if (FAILED(result)) {
        return (int32_t)result;
    }

    wchar_t *wide_path = NULL;
    IWICImagingFactory *factory = NULL;
    IWICBitmapDecoder *decoder = NULL;
    IWICBitmapFrameDecode *frame = NULL;
    IWICFormatConverter *converter = NULL;
    uint8_t *decoded_pixels = NULL;

    result = jnl_utf8_to_wide(utf8_path, &wide_path);
    if (FAILED(result)) {
        goto cleanup;
    }

    result = CoCreateInstance(
        &CLSID_WICImagingFactory,
        NULL,
        CLSCTX_INPROC_SERVER,
        &IID_IWICImagingFactory,
        (void **)&factory
    );
    if (FAILED(result)) {
        goto cleanup;
    }

    result = IWICImagingFactory_CreateDecoderFromFilename(
        factory,
        wide_path,
        NULL,
        GENERIC_READ,
        WICDecodeMetadataCacheOnLoad,
        &decoder
    );
    if (FAILED(result)) {
        goto cleanup;
    }

    result = IWICBitmapDecoder_GetFrame(decoder, 0, &frame);
    if (FAILED(result)) {
        goto cleanup;
    }

    result = IWICImagingFactory_CreateFormatConverter(factory, &converter);
    if (FAILED(result)) {
        goto cleanup;
    }

    result = IWICFormatConverter_Initialize(
        converter,
        (IWICBitmapSource *)frame,
        &GUID_WICPixelFormat32bppRGBA,
        WICBitmapDitherTypeNone,
        NULL,
        0.0,
        WICBitmapPaletteTypeCustom
    );
    if (FAILED(result)) {
        goto cleanup;
    }

    UINT decoded_width = 0;
    UINT decoded_height = 0;
    result = IWICFormatConverter_GetSize(converter, &decoded_width, &decoded_height);
    if (FAILED(result)) {
        goto cleanup;
    }
    if (decoded_width == 0 || decoded_height == 0 || decoded_width > UINT_MAX / 4) {
        result = E_INVALIDARG;
        goto cleanup;
    }

    UINT stride = decoded_width * 4;
    if (decoded_height > UINT_MAX / stride) {
        result = E_OUTOFMEMORY;
        goto cleanup;
    }
    UINT byte_count = stride * decoded_height;
    decoded_pixels = (uint8_t *)malloc((size_t)byte_count);
    if (decoded_pixels == NULL) {
        result = E_OUTOFMEMORY;
        goto cleanup;
    }

    result = IWICFormatConverter_CopyPixels(
        converter,
        NULL,
        stride,
        byte_count,
        decoded_pixels
    );
    if (FAILED(result)) {
        goto cleanup;
    }

    *pixels = decoded_pixels;
    *width = decoded_width;
    *height = decoded_height;
    *length = (size_t)byte_count;
    decoded_pixels = NULL;

cleanup:
    free(decoded_pixels);
    if (converter != NULL) {
        IWICFormatConverter_Release(converter);
    }
    if (frame != NULL) {
        IWICBitmapFrameDecode_Release(frame);
    }
    if (decoder != NULL) {
        IWICBitmapDecoder_Release(decoder);
    }
    if (factory != NULL) {
        IWICImagingFactory_Release(factory);
    }
    free(wide_path);
    if (should_uninitialize) {
        CoUninitialize();
    }

    return (int32_t)result;
}

void jnl_wic_free(void *buffer) {
    free(buffer);
}
