#include "WIC.hpp"
#include "VideoEncoder.h"
#include <mfapi.h>
#include <mfidl.h>
#include <mferror.h>
#include <mfreadwrite.h>
#include <vector>

struct MFGuard {
    bool active = false;
    HRESULT start() {
        HRESULT hr = MFStartup(MF_VERSION, MFSTARTUP_FULL);
        active = SUCCEEDED(hr);
        return hr;
    }
    ~MFGuard() {
        if (active) MFShutdown();
    }
};

struct JNLVideoWriter {
    Apartment apartment;
    MFGuard mf;
    ComPtr<IMFSinkWriter> sink;
    DWORD stream = 0;
    uint32_t width = 0, height = 0, frameRate = 0;
    bool committed = false;
    bool createdFile = false;

    HRESULT open(const wchar_t *path, uint32_t w, uint32_t h, uint32_t fps) {
        if (!path || !w || !h || !fps || (w & 1) || (h & 1)) return E_INVALIDARG;
        CHECK(mf.start());
        CHECK(MFCreateSinkWriterFromURL(path, nullptr, nullptr, &sink));
        createdFile = true;
        ComPtr<IMFMediaType> output, input;
        CHECK(MFCreateMediaType(&output));
        CHECK(output->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video));
        CHECK(output->SetGUID(MF_MT_SUBTYPE, MFVideoFormat_H264));
        CHECK(MFSetAttributeSize(output.Get(), MF_MT_FRAME_SIZE, w, h));
        CHECK(MFSetAttributeRatio(output.Get(), MF_MT_FRAME_RATE, fps, 1));
        CHECK(MFSetAttributeRatio(output.Get(), MF_MT_PIXEL_ASPECT_RATIO, 1, 1));
        CHECK(output->SetUINT32(MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive));
        CHECK(output->SetUINT32(MF_MT_AVG_BITRATE, std::max<uint32_t>(500000, w * h * 4)));
        CHECK(sink->AddStream(output.Get(), &stream));

        CHECK(MFCreateMediaType(&input));
        CHECK(input->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video));
        // ARGB32 is the Windows little-endian BGRA byte layout. The Swift
        // adapter converts JNL's RGBA raster to this layout before writing.
        CHECK(input->SetGUID(MF_MT_SUBTYPE, MFVideoFormat_ARGB32));
        CHECK(MFSetAttributeSize(input.Get(), MF_MT_FRAME_SIZE, w, h));
        CHECK(MFSetAttributeRatio(input.Get(), MF_MT_FRAME_RATE, fps, 1));
        CHECK(MFSetAttributeRatio(input.Get(), MF_MT_PIXEL_ASPECT_RATIO, 1, 1));
        CHECK(input->SetUINT32(MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive));
        CHECK(input->SetUINT32(MF_MT_DEFAULT_STRIDE, w * 4));
        CHECK(sink->SetInputMediaType(stream, input.Get(), nullptr));
        CHECK(sink->BeginWriting());
        width = w; height = h; frameRate = fps;
        return S_OK;
    }
};

int32_t jnl_video_create(const uint16_t *path, uint32_t width, uint32_t height, uint32_t frame_rate, JNLVideoWriter **writer) {
    if (!writer) return E_POINTER;
    *writer = new(std::nothrow) JNLVideoWriter;
    if (!*writer) return E_OUTOFMEMORY;
    HRESULT status = (*writer)->open(reinterpret_cast<const wchar_t *>(path), width, height, frame_rate);
    if (FAILED(status)) {
        const bool created = (*writer)->createdFile;
        delete *writer;
        *writer = nullptr;
        if (created) DeleteFileW(reinterpret_cast<const wchar_t *>(path));
    }
    return status;
}

int32_t jnl_video_write(JNLVideoWriter *writer, const uint8_t *rgba, uint32_t bytes, int64_t presentation_time, int64_t duration) {
    if (!writer || !rgba || bytes != writer->width * writer->height * 4 || presentation_time < 0 || duration <= 0) return E_INVALIDARG;
    ComPtr<IMFMediaBuffer> buffer;
    CHECK(MFCreateMemoryBuffer(bytes, &buffer));
    BYTE *target = nullptr; DWORD maxLength = 0, currentLength = 0;
    CHECK(buffer->Lock(&target, &maxLength, &currentLength));
    if (maxLength < bytes) { buffer->Unlock(); return E_OUTOFMEMORY; }
    for (uint32_t i = 0; i < writer->width * writer->height; ++i) {
        target[i * 4] = rgba[i * 4 + 2];
        target[i * 4 + 1] = rgba[i * 4 + 1];
        target[i * 4 + 2] = rgba[i * 4];
        target[i * 4 + 3] = 255;
    }
    CHECK(buffer->Unlock());
    CHECK(buffer->SetCurrentLength(bytes));
    ComPtr<IMFSample> sample;
    CHECK(MFCreateSample(&sample));
    CHECK(sample->AddBuffer(buffer.Get()));
    // Shared Studio timestamps use a 600 Hz clock. Keep this conversion
    // independent of the selected frame rate so 24/25/30 fps stay exact.
    const LONGLONG ticks = presentation_time * 10000000LL / 600;
    const LONGLONG length = duration * 10000000LL / 600;
    CHECK(sample->SetSampleTime(ticks));
    CHECK(sample->SetSampleDuration(std::max<LONGLONG>(1, length)));
    return writer->sink->WriteSample(writer->stream, sample.Get());
}

int32_t jnl_video_commit(JNLVideoWriter *writer) {
    if (!writer) return E_POINTER;
    HRESULT status = writer->sink->Finalize();
    if (SUCCEEDED(status)) writer->committed = true;
    return status;
}

void jnl_video_close(JNLVideoWriter *writer) {
    delete writer;
}

int32_t jnl_video_probe(const uint16_t *path, uint32_t expected_width, uint32_t expected_height,
                        uint32_t expected_frames, int32_t *has_audio, int32_t *decoded_frames) {
    if (!path || !has_audio || !decoded_frames) return E_INVALIDARG;
    *has_audio = 0;
    *decoded_frames = 0;
    MFGuard mf;
    CHECK(mf.start());
    ComPtr<IMFSourceReader> reader;
    CHECK(MFCreateSourceReaderFromURL(reinterpret_cast<const wchar_t *>(path), nullptr, &reader));
    DWORD videoStream = MF_SOURCE_READER_INVALID_STREAM_INDEX;
    UINT32 width = 0, height = 0;
    for (DWORD stream = 0; stream < 32; ++stream) {
        ComPtr<IMFMediaType> native;
        HRESULT status = reader->GetNativeMediaType(stream, 0, &native);
        if (status == MF_E_INVALIDSTREAMNUMBER || status == MF_E_NO_MORE_TYPES) break;
        if (FAILED(status)) return status;
        GUID major{};
        if (FAILED(native->GetGUID(MF_MT_MAJOR_TYPE, &major))) continue;
        if (major == MFMediaType_Audio) *has_audio = 1;
        if (major == MFMediaType_Video && videoStream == MF_SOURCE_READER_INVALID_STREAM_INDEX) {
            videoStream = stream;
            MFGetAttributeSize(native.Get(), MF_MT_FRAME_SIZE, &width, &height);
        }
    }
    if (videoStream == MF_SOURCE_READER_INVALID_STREAM_INDEX) return MF_E_INVALIDMEDIATYPE;
    ComPtr<IMFMediaType> decoded;
    CHECK(MFCreateMediaType(&decoded));
    CHECK(decoded->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video));
    // NV12 is the inbox converter path available alongside the H.264 decoder
    // on Windows 11. We only need decoded sample count here, so no colour
    // conversion is required for the independent probe.
    CHECK(decoded->SetGUID(MF_MT_SUBTYPE, MFVideoFormat_NV12));
    CHECK(reader->SetCurrentMediaType(videoStream, nullptr, decoded.Get()));
    DWORD streamIndex = MF_SOURCE_READER_ANY_STREAM, flags = 0;
    LONGLONG timestamp = 0;
    while (true) {
        ComPtr<IMFSample> sample;
        CHECK(reader->ReadSample(MF_SOURCE_READER_ANY_STREAM, 0, &streamIndex, &flags, &timestamp, &sample));
        if (flags & MF_SOURCE_READERF_ENDOFSTREAM) break;
        if (sample && streamIndex == videoStream) ++*decoded_frames;
    }
    const bool matches = *has_audio == 0 && width == expected_width && height == expected_height &&
                         static_cast<uint32_t>(*decoded_frames) == expected_frames;
    return matches ? S_OK : S_FALSE;
}
