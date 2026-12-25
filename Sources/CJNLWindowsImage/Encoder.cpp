#include "WIC.hpp"
#include "Encoder.h"

struct JNLWriter {
    Apartment apartment;
    ComPtr<IWICImagingFactory> factory;
    ComPtr<IWICStream> file;
    ComPtr<IWICBitmapEncoder> encoder;
    ComPtr<IWICBitmapFrameEncode> frame;
    ComPtr<IWICColorContext> profile;
    UINT width, bytes;
    std::vector<BYTE> rgb;

    HRESULT open(const wchar_t *path, int kind, UINT w, UINT h, int bits, float quality, double resolution,
                 const BYTE *icc, UINT length) {
        CHECK(apartment.factory(factory));
        CHECK(factory->CreateStream(&file));
        CHECK(file->InitializeFromFilename(path, GENERIC_WRITE));
        const GUID &container = kind == 0 ? GUID_ContainerFormatJpeg :
                                kind == 1 ? GUID_ContainerFormatTiff : GUID_ContainerFormatPng;
        CHECK(factory->CreateEncoder(container, nullptr, &encoder));
        CHECK(encoder->Initialize(file.Get(), WICBitmapEncoderNoCache));
        ComPtr<IPropertyBag2> options;
        CHECK(encoder->CreateNewFrame(&frame, &options));
        if (kind != 2) {
            PROPBAG2 key{};
            VARIANT value{};
            if (kind == 0) {
                key.pstrName = const_cast<wchar_t *>(L"ImageQuality");
                value.vt = VT_R4;
                value.fltVal = quality;
            } else {
                key.pstrName = const_cast<wchar_t *>(L"TiffCompressionMethod");
                value.vt = VT_UI1;
                value.bVal = bits == 16 ? WICTiffCompressionNone : WICTiffCompressionLZW;
            }
            CHECK(options->Write(1, &key, &value));
        }
        CHECK(frame->Initialize(options.Get()));
        CHECK(frame->SetSize(w, h));
        CHECK(frame->SetResolution(resolution, resolution));
        GUID requested = bits == 16 ? GUID_WICPixelFormat48bppRGB : GUID_WICPixelFormat24bppBGR;
        GUID actual = requested;
        CHECK(frame->SetPixelFormat(&actual));
        if (actual != requested) return WINCODEC_ERR_UNSUPPORTEDPIXELFORMAT;
        CHECK(factory->CreateColorContext(&profile));
        CHECK(profile->InitializeFromMemory(const_cast<BYTE *>(icc), length));
        IWICColorContext *context = profile.Get();
        CHECK(frame->SetColorContexts(1, &context));
        width = w;
        bytes = bits / 8;
        return S_OK;
    }
};

int32_t jnl_writer_create(const uint16_t *path, int kind, uint32_t width, uint32_t height,
                          int bits, float quality, double resolution, const uint8_t *icc, uint32_t length, JNLWriter **writer) {
    *writer = new(std::nothrow) JNLWriter;
    if (!*writer) return E_OUTOFMEMORY;
    return (*writer)->open(reinterpret_cast<const wchar_t *>(path), kind, width, height, bits, quality, resolution, icc, length);
}

int32_t jnl_writer_write(JNLWriter *writer, const uint8_t *rgba, uint32_t rows) {
    size_t count = size_t(writer->width) * rows;
    if (!count || count > UINT_MAX / 6) return E_INVALIDARG;
    UINT stride = writer->width*3*writer->bytes;
    try { writer->rgb.resize(stride*rows); }
    catch (...) { return E_OUTOFMEMORY; }
    BYTE *dest = writer->rgb.data();
    for (size_t i = 0; i < count; ++i) {
        if (writer->bytes == 2) {
            memcpy(dest+6*i, rgba+8*i, 6);
        } else {
            dest[3*i] = rgba[4*i+2];
            dest[3*i+1] = rgba[4*i+1];
            dest[3*i+2] = rgba[4*i];
        }
    }
    return writer->frame->WritePixels(rows, stride, stride*rows, dest);
}

int32_t jnl_writer_commit(JNLWriter *writer) {
    CHECK(writer->frame->Commit());
    CHECK(writer->encoder->Commit());
    return writer->file->Commit(STGC_DEFAULT);
}

void jnl_writer_close(JNLWriter *writer) { delete writer; }
