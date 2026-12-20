#pragma once
// VS 18.7's STL sets a Clang 22 minimum. Both Windows Swift toolchains
// (6.3 and 6.4) bundle Clang 21. Only this private adapter uses the STL,
// limited to C++14 containers, RAII and arithmetic. No STL type crosses
// the C boundary. Keep the compatibility opt-in local to this header.
#if defined(__clang__) && __clang_major__ == 21
#define _ALLOW_COMPILER_AND_STL_VERSION_MISMATCH
#endif
#define NOMINMAX
#include <windows.h>
#include <wincodec.h>
#include <wrl/client.h>
#include <algorithm>
#include <cmath>
#include <memory>
#include <vector>
#include "Scan.h"

using Microsoft::WRL::ComPtr;
#define CHECK(expr) do { HRESULT status_ = (expr); if (FAILED(status_)) return status_; } while (0)

struct Apartment {
    HRESULT status = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    ~Apartment() { if (SUCCEEDED(status)) CoUninitialize(); }
    HRESULT factory(ComPtr<IWICImagingFactory> &out) {
        if (status != RPC_E_CHANGED_MODE) CHECK(status);
        return CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER,
                                IID_PPV_ARGS(out.ReleaseAndGetAddressOf()));
    }
};

struct Property : PROPVARIANT {
    Property() { PropVariantInit(this); }
    ~Property() { PropVariantClear(this); }
    bool get(IWICMetadataQueryReader *reader, const wchar_t *name) {
        PropVariantClear(this);
        return reader && SUCCEEDED(reader->GetMetadataByName(name, this));
    }
    double number() const {
        switch (vt) {
            case VT_UI1: return bVal;
            case VT_UI2: return uiVal;
            case VT_UI4: return ulVal;
            case VT_VECTOR | VT_UI2: return caui.cElems ? caui.pElems[0] : 0;
            case VT_UI8: return uhVal.HighPart ? double(uhVal.LowPart) / uhVal.HighPart : 0;
        }
        return 0;
    }
    template<size_t N> void copy(char (&s)[N]) const {
        if (vt == VT_LPSTR && pszVal) snprintf(s, N, "%s", pszVal);
        if (vt == VT_LPWSTR && pwszVal) WideCharToMultiByte(CP_UTF8, 0, pwszVal, -1, s, N, nullptr, nullptr);
        s[N-1] = 0;
    }
};
