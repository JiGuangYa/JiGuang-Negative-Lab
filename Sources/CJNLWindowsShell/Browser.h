#pragma once
#include "Shell.h"
#include "../../Vendor/WebView2/include/WebView2.h"

#define QUERY(p, type, out) (p)->lpVtbl->QueryInterface(p, &IID_##type, (void **)&(out))
#define RELEASE(p) do { if (p) { (p)->lpVtbl->Release(p); (p) = NULL; } } while (0)
#define CHECK(call) do { HRESULT result_ = (call); if (FAILED(result_)) return result_; } while (0)

// There is one WebView of each kind. The immutable callback objects have static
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

BOOL second_window_requested(ICoreWebView2Environment *environment, ICoreWebView2NewWindowRequestedEventArgs *args);
