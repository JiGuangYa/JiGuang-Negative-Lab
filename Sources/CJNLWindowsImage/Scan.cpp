#include "WIC.hpp"
#define CMS_NO_REGISTER_KEYWORD
#include <lcms2.h>

namespace {
// The Microsoft HEIF codec decodes HEVC with BT.709 coefficients even
// when the primary image specifies BT.601. Read only bounded ISO BMFF
// container boxes, never scan encoded image bytes for a marker.
bool heif601(const wchar_t *path) {
    FILE *file = nullptr;
    if (_wfopen_s(&file, path, L"rb") || !file) return false;
    std::unique_ptr<FILE, decltype(&fclose)> close(file, fclose);
    if (_fseeki64(file, 0, SEEK_END)) return false;
    __int64 start = 0, end = _ftelli64(file);
    for (auto type : {"meta", "iprp", "ipco", "colr"}) {
        bool found = false;
        for (int i = 0; i < 4096 && start <= end-8; ++i) {
            BYTE header[8];
            if (_fseeki64(file, start, SEEK_SET) || fread(header, 1, 8, file) != 8) return false;
            UINT size = (UINT(header[0]) << 24) | (header[1] << 16) | (header[2] << 8) | header[3];
            if (size < 8 || size > end-start) return false;
            if (!memcmp(header+4, type, 4)) {
                end = start + size;
                start += !strcmp(type, "meta") ? 12 : 8;
                found = true;
                break;
            }
            start += size;
        }
        if (!found) return false;
    }
    BYTE color[11];
    return end-start >= 11 && fread(color, 1, 11, file) == 11 && !memcmp(color, "nclx", 4)
           && color[8] == 0 && (color[9] == 5 || color[9] == 6);
}

struct Decoder {
    Apartment apartment;
    ComPtr<IWICImagingFactory> factory;
    ComPtr<IWICBitmapFrameDecode> frame;
    GUID format{};
    UINT adobe = 0;
    bool rec601 = false;

    void metadata(JNLScan &s) {
        ComPtr<IWICMetadataQueryReader> reader;
        if (FAILED(frame->GetMetadataQueryReader(&reader))) return;
        Property tag;
        for (auto name : {L"/xmp/xmp:Rating", L"/ifd/xmp/xmp:Rating"})
            if (tag.get(reader.Get(), name)) tag.copy(s.rating);
        for (auto name : {L"/xmp/xmp:Label", L"/ifd/xmp/xmp:Label"})
            if (tag.get(reader.Get(), name)) tag.copy(s.label);
        // JPEG APP1, TIFF and HEIF place the same IFD at different roots.
        for (auto root : {L"/app1/ifd", L"/ifd", L"/heif/ifd", L"/eXIf/ifd"}) {
            auto read = [&](int id, bool exif = true) {
                wchar_t name[96];
                swprintf_s(name, L"%ls%ls/{ushort=%d}", root, exif ? L"/exif" : L"", id);
                return tag.get(reader.Get(), name);
            };
            if (read(274, false) && tag.number() >= 1 && tag.number() <= 8) s.orientation = UINT(tag.number());
            if (read(271, false)) tag.copy(s.make);
            if (read(272, false)) tag.copy(s.model);
            if (read(42036)) tag.copy(s.lens);
            if (read(42033)) tag.copy(s.serial);
            if (read(42037)) tag.copy(s.lensSerial);
            if (read(36867)) tag.copy(s.date);
            if (read(37386)) s.focal = tag.number();
            if (read(33437)) s.aperture = tag.number();
            if (read(33434)) s.shutter = tag.number();
            if (read(34855)) s.iso = tag.number();
            if (read(40961)) adobe = tag.number() == 2;
        }
    }

    HRESULT open(const wchar_t *path, UINT limit, JNLScan &s) {
        CHECK(apartment.factory(factory));
        ComPtr<IWICBitmapDecoder> decoder;
        CHECK(factory->CreateDecoderFromFilename(path, nullptr, GENERIC_READ,
                                                WICDecodeMetadataCacheOnDemand, &decoder));
        CHECK(decoder->GetFrame(0, &frame));
        GUID container{};
        CHECK(decoder->GetContainerFormat(&container));
        if (container == GUID_ContainerFormatHeif) rec601 = heif601(path);
        UINT w, h;
        CHECK(frame->GetSize(&w, &h));
        if (!w || !h || w > INT_MAX / 16 || h > INT_MAX) return WINCODEC_ERR_IMAGESIZEOUTOFRANGE;
        s.orientation = 1;
        metadata(s);
        if (container == GUID_ContainerFormatPng || container == GUID_ContainerFormatWebp)
            jnl_exif(reinterpret_cast<const uint16_t *>(path), &s);
        CHECK(frame->GetPixelFormat(&format));
        ComPtr<IWICComponentInfo> component;
        ComPtr<IWICPixelFormatInfo2> info;
        BOOL alpha = FALSE;
        if (SUCCEEDED(factory->CreateComponentInfo(format, &component)) && SUCCEEDED(component.As(&info)))
            info->SupportsTransparency(&alpha);
        s.infrared = alpha || format == GUID_WICPixelFormat64bpp4Channels ||
                             format == GUID_WICPixelFormat32bpp4Channels;
        s.nativeWidth = s.orientation >= 5 ? h : w;
        s.nativeHeight = s.orientation >= 5 ? w : h;
        double scale = limit ? std::min(1., double(limit)/std::max(w, h)) : 1.;
        s.width = std::max(1u, UINT(std::round(s.nativeWidth * scale)));
        s.height = std::max(1u, UINT(std::round(s.nativeHeight * scale)));
        return S_OK;
    }

    // Little CMS produces Float32 directly in linear sRGB. Using a UNORM
    // intermediate destination would clip wide-gamut scanner negatives.
    HRESULT profile(std::vector<BYTE> &bytes) {
        UINT count = 0;
        HRESULT hr = frame->GetColorContexts(0, nullptr, &count);
        if (hr == WINCODEC_ERR_UNSUPPORTEDOPERATION || hr == E_NOTIMPL) return S_OK;
        CHECK(hr);
        if (!count) return S_OK;
        if (count > 64) return WINCODEC_ERR_BADMETADATAHEADER;
        std::vector<ComPtr<IWICColorContext>> contexts(count);
        std::vector<IWICColorContext *> pointers;
        for (auto &cc : contexts) {
            CHECK(factory->CreateColorContext(&cc));
            pointers.push_back(cc.Get());
        }
        CHECK(frame->GetColorContexts(count, pointers.data(), &count));
        for (auto &cc : contexts) {
            WICColorContextType type;
            CHECK(cc->GetType(&type));
            if (type == WICColorContextExifColorSpace) {
                UINT value;
                CHECK(cc->GetExifColorSpace(&value));
                if (value == 2) adobe = 1;
            }
            if (type != WICColorContextProfile) continue;
            UINT size;
            CHECK(cc->GetProfileBytes(0, nullptr, &size));
            if (!size || size > 32 * 1024 * 1024) return WINCODEC_ERR_BADMETADATAHEADER;
            bytes.resize(size);
            CHECK(cc->GetProfileBytes(size, bytes.data(), &size));
            return S_OK;
        }
        return S_OK;
    }

    HRESULT read(const JNLScan &s, float *out, float *ir, UINT left = 0, UINT first = 0) {
        UINT w = s.orientation >= 5 ? s.height : s.width;
        UINT h = s.orientation >= 5 ? s.width : s.height;
        ComPtr<IWICBitmapSource> source;
        CHECK(frame.As(&source));
        if (s.width != s.nativeWidth || s.height != s.nativeHeight) {
            // WIC's scaler negotiates native IWICBitmapSourceTransform
            // scaling (including JPEG DCT reduction) before residual resize.
            ComPtr<IWICBitmapScaler> scaler;
            CHECK(factory->CreateBitmapScaler(&scaler));
            CHECK(scaler->Initialize(frame.Get(), w, h, WICBitmapInterpolationModeFant));
            CHECK(scaler.As(&source));
        }
        std::vector<BYTE> icc;
        CHECK(profile(icc));
        cmsCIExyY d65{.3127, .3290, 1};
        cmsCIExyYTRIPLE primaries{{.64,.33,1},{.30,.60,1},{.15,.06,1}};
        auto rgbProfile = [&](double gamma, bool wide) {
            auto colors = primaries;
            if (wide) colors.Green = {.21,.71,1};
            auto curve = cmsBuildGamma(nullptr, gamma);
            if (!curve) return cmsHPROFILE(nullptr);
            cmsToneCurve *curves[] = {curve, curve, curve};
            auto p = cmsCreateRGBProfile(&d65, &colors, curves);
            cmsFreeToneCurve(curve);
            return p;
        };
        using Profile = std::unique_ptr<void, decltype(&cmsCloseProfile)>;
        Profile input(icc.empty() ? (adobe ? rgbProfile(563./256, true) : cmsCreate_sRGBProfile())
                                  : cmsOpenProfileFromMem(icc.data(), UINT(icc.size())), cmsCloseProfile);
        Profile output(rgbProfile(1, false), cmsCloseProfile);
        if (!input || !output) return HRESULT_FROM_WIN32(ERROR_INVALID_PROFILE);
        auto space = cmsGetColorSpace(input.get());
        bool gray = space == cmsSigGrayData;
        bool cmyk = space == cmsSigCmykData;
        if (!gray && !cmyk && space != cmsSigRgbData) return HRESULT_FROM_WIN32(ERROR_INVALID_PROFILE);
        std::unique_ptr<void, decltype(&cmsDeleteTransform)> transform(
            cmsCreateTransform(input.get(), gray ? TYPE_GRAY_16 : cmyk ? TYPE_CMYK_16 : TYPE_RGBA_16,
                               output.get(), TYPE_RGBA_FLT, INTENT_RELATIVE_COLORIMETRIC, cmsFLAGS_NOCACHE),
            cmsDeleteTransform);
        if (!transform) return HRESULT_FROM_WIN32(ERROR_INVALID_PROFILE);
        GUID native;
        CHECK(source->GetPixelFormat(&native));
        bool extra8 = native == GUID_WICPixelFormat32bpp4Channels;
        bool extra16 = native == GUID_WICPixelFormat64bpp4Channels;
        if (!extra8 && !extra16) {
            ComPtr<IWICFormatConverter> converter;
            CHECK(factory->CreateFormatConverter(&converter));
            CHECK(converter->Initialize(source.Get(), cmyk ? GUID_WICPixelFormat64bppCMYK :
                    GUID_WICPixelFormat64bppRGBA, WICBitmapDitherTypeNone, nullptr, 0, WICBitmapPaletteTypeCustom));
            CHECK(converter.As(&source));
        }

        // Untagged sRGB and the linear output have identical primaries.
        // Tabulate the actual Little CMS transform at *every* input code
        // once. Never separate channels for an embedded ICC or Adobe RGB.
        const float *curve = nullptr;
        if (icc.empty() && !adobe && size_t(w)*h > 65536) {
            static const auto table = [&] {
                std::vector<USHORT> ramp(65536*4);
                for (UINT i = 0; i < 65536; ++i)
                    ramp[4*i] = ramp[4*i+1] = ramp[4*i+2] = USHORT(i);
                std::vector<float> values(65536*4);
                cmsDoTransform(transform.get(), ramp.data(), values.data(), 65536);
                return values;
            }();
            curve = table.data();
        }
        UINT rows = std::min(h, std::max(1u, (1u<<18)/w));
        std::vector<USHORT> rgba(size_t(rows)*w*4);
        std::vector<float> linear(size_t(rows)*w*4);
        std::vector<USHORT> mono(gray ? size_t(rows)*w : 0);
        for (UINT top = 0; top < h; top += rows) {
            UINT n = std::min(rows, h-top), count = n*w;
            WICRect rect{int(left), int(first + top), int(w), int(n)};
            BYTE *bytes = reinterpret_cast<BYTE *>(rgba.data());
            UINT stride = w * (extra8 ? 4 : 8);
            CHECK(source->CopyPixels(&rect, stride, stride*n, bytes));
            if (extra8) for (UINT i=count*4; i--;) rgba[i] = bytes[i]*257u;
            if (rec601 && !gray && !cmyk) {
                // M_601 * inverse(M_709) in encoded RGB before the ICC TRC.
                auto sample = [](double n) { return USHORT(std::max(0., std::min(65535., n + .5))); };
                for (UINT i=0; i<count; ++i) {
                    USHORT *p = &rgba[4*i];
                    double r=p[0], g=p[1], b=p[2];
                    p[0] = sample(.9136*r + .07847762*g + .00792238*b);
                    p[1] = sample(-.10503972*r + 1.1721668*g - .06712707*b);
                    p[2] = sample(.00957823*r + .03222177*g + .9582*b);
                }
            }
            if (gray) for (UINT i=0; i<count; ++i) mono[i] = rgba[i*4];
            if (!curve) cmsDoTransform(transform.get(), gray ? mono.data() : rgba.data(), linear.data(), count);
            for (UINT i = 0; i < count; ++i) {
                UINT x = i%w, y = top+i/w;
                if (s.orientation == 2 || s.orientation == 3 || s.orientation == 7 || s.orientation == 8) x = w-1-x;
                if (s.orientation == 3 || s.orientation == 4 || s.orientation == 6 || s.orientation == 7) y = h-1-y;
                size_t j = s.orientation >= 5 ? size_t(x)*h+y : size_t(y)*w+x;
                if (curve) {
                    for (unsigned c = 0; c < 3; ++c) out[4*j+c] = curve[4*rgba[4*i+c]+c];
                } else memcpy(out+4*j, linear.data()+4*i, 3*sizeof(float));
                out[4*j+3] = 1;
                if (ir) ir[j] = rgba[4*i+3]/65535.f;
            }
        }
        return S_OK;
    }
};
}

int32_t jnl_scan_open(const uint16_t *path, uint32_t limit, JNLScan *s) {
    auto decoder = new(std::nothrow) Decoder;
    if (!decoder) return E_OUTOFMEMORY;
    s->handle = decoder;
    return decoder->open(reinterpret_cast<const wchar_t *>(path), limit, *s);
}

int32_t jnl_scan_read(JNLScan *s, float *pixels, float *ir) {
    try { return static_cast<Decoder *>(s->handle)->read(*s, pixels, ir); }
    catch (...) { return E_OUTOFMEMORY; }
}

void jnl_scan_close(JNLScan *s) {
    delete static_cast<Decoder *>(s->handle);
    s->handle = nullptr;
}

// Reopen the actual WIC export. No scaler or full-resolution float plane.
// Use the same embedded ICC transform and pixel conversion as a full read.
int32_t jnl_proof_open(const uint8_t *jpeg, uint32_t count, JNLScan *s) {
    auto d = new(std::nothrow) Decoder;
    if (!d) return E_OUTOFMEMORY;
    s->handle = d;
    CHECK(d->apartment.factory(d->factory));
    ComPtr<IWICStream> stream;
    CHECK(d->factory->CreateStream(&stream));
    CHECK(stream->InitializeFromMemory(const_cast<BYTE *>(jpeg), count));
    ComPtr<IWICBitmapDecoder> decoder;
    CHECK(d->factory->CreateDecoderFromStream(stream.Get(), nullptr, WICDecodeMetadataCacheOnDemand, &decoder));
    GUID container{};
    CHECK(decoder->GetContainerFormat(&container));
    if (container != GUID_ContainerFormatJpeg) return WINCODEC_ERR_BADIMAGE;
    CHECK(decoder->GetFrame(0, &d->frame));
    CHECK(d->frame->GetSize(&s->width, &s->height));
    s->orientation = 1;
    return S_OK;
}

int32_t jnl_proof_read(JNLScan *s, uint32_t left, uint32_t top, uint32_t width, uint32_t height, float *pixels) {
    if (!width || !height || width > s->width || height > s->height ||
        left > s->width - width || top > s->height - height) return E_INVALIDARG;
    JNLScan tile{};
    tile.orientation = 1;
    tile.width = tile.nativeWidth = width;
    tile.height = tile.nativeHeight = height;
    try { return static_cast<Decoder *>(s->handle)->read(tile, pixels, nullptr, left, top); }
    catch (...) { return E_OUTOFMEMORY; }
}
