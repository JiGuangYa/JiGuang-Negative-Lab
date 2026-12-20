// Windows SDK only. Bind to the exact JNL HWND, never to its monitor or bounds.
#include <windows.h>
#include <d3d11.h>
#include <windows.graphics.capture.interop.h>
#include <windows.graphics.directx.direct3d11.interop.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Graphics.Capture.h>
#include <winrt/Windows.Graphics.Imaging.h>
#include <winrt/Windows.Graphics.DirectX.Direct3D11.h>
#include <winrt/Windows.Storage.h>
#include <winrt/Windows.Storage.Streams.h>
#include <filesystem>
#include <iostream>

using namespace winrt;
using namespace winrt::Windows::Graphics;
using namespace winrt::Windows::Graphics::Capture;
using namespace winrt::Windows::Graphics::Imaging;
namespace fs = std::filesystem;

static bool matches(HWND window, DWORD pid) {
    DWORD owner = 0;
    wchar_t name[100]{};
    GetWindowThreadProcessId(window, &owner);
    GetClassNameW(window, name, ARRAYSIZE(name));
    return pid && owner == pid && IsWindowVisible(window) && !IsIconic(window) &&
        (!wcscmp(name, L"JiGuang.NegativeLab.Shell.v1") ||
         !wcscmp(name, L"JiGuang.NegativeLab.Shell.v1.Diagnostics"));
}

static GraphicsCaptureItem jnlWindow(DWORD pid) {
    handle process{ OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid) };
    check_bool(bool(process));
    wchar_t exe[32768];
    DWORD count = ARRAYSIZE(exe);
    check_bool(QueryFullProcessImageNameW(process.get(), 0, exe, &count));
    if (_wcsicmp(fs::path(exe).filename().c_str(), L"JiGuangNegativeLabWindows.exe"))
        throw std::runtime_error("Expected the JNL Windows executable");
    HWND hwnd = nullptr;
    do {
        hwnd = FindWindowExW(nullptr, hwnd, nullptr, nullptr);
        if (!hwnd) throw std::runtime_error("No visible JNL window for this process");
    } while (!matches(hwnd, pid));
    auto interop = get_activation_factory<GraphicsCaptureItem, IGraphicsCaptureItemInterop>();
    GraphicsCaptureItem item{nullptr};
    check_hresult(interop->CreateForWindow(hwnd, guid_of<GraphicsCaptureItem>(), put_abi(item)));
    if (!matches(hwnd, pid)) throw std::runtime_error("JNL closed during capture setup");
    return item;
}

static void saveWindow(GraphicsCaptureItem const& item, fs::path path) {
    com_ptr<ID3D11Device> device;
    check_hresult(D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr,
        D3D11_CREATE_DEVICE_BGRA_SUPPORT, nullptr, 0, D3D11_SDK_VERSION, device.put(), nullptr, nullptr));
    com_ptr<IInspectable> inspectable;
    check_hresult(CreateDirect3D11DeviceFromDXGIDevice(device.as<IDXGIDevice>().get(), inspectable.put()));
    auto size = item.Size();
    auto pool = Direct3D11CaptureFramePool::CreateFreeThreaded(
        inspectable.as<winrt::Windows::Graphics::DirectX::Direct3D11::IDirect3DDevice>(),
        winrt::Windows::Graphics::DirectX::DirectXPixelFormat::B8G8R8A8UIntNormalized, 2, size);
    auto session = pool.CreateCaptureSession(item);
    session.IsCursorCaptureEnabled(false);
    session.StartCapture();
    // One bounded read on the calling MTA avoids a dispatcher and callback races.
    for (int retry = 0; retry < 500; ++retry) {
        auto frame = pool.TryGetNextFrame();
        if (!frame) { Sleep(10); continue; }
        if (frame.ContentSize() != size) throw std::runtime_error("Window resized during capture");
        auto pixels = SoftwareBitmap::CreateCopyFromSurfaceAsync(frame.Surface()).get();
        frame.Close();
        session.Close();
        pool.Close();
        auto folder = winrt::Windows::Storage::StorageFolder::GetFolderFromPathAsync(path.parent_path().c_str()).get();
        auto file = folder.CreateFileAsync(path.filename().c_str(),
            winrt::Windows::Storage::CreationCollisionOption::ReplaceExisting).get();
        auto stream = file.OpenAsync(winrt::Windows::Storage::FileAccessMode::ReadWrite).get();
        auto encoder = BitmapEncoder::CreateAsync(BitmapEncoder::PngEncoderId(), stream).get();
        encoder.SetSoftwareBitmap(pixels);
        encoder.FlushAsync().get();
        stream.Close();
        std::wcout << size.Width << L"x" << size.Height << L" " << path << std::endl;
        return;
    }
    throw std::runtime_error("Timed out waiting for JNL composition");
}

int wmain(int argc, wchar_t** argv) try {
    if (argc != 3 || fs::path(argv[2]).extension() != L".png")
        throw std::runtime_error("Usage: capture.exe JNL_PROCESS_ID destination.png");
    init_apartment(apartment_type::multi_threaded);
    if (!GraphicsCaptureSession::IsSupported()) throw std::runtime_error("Window capture unavailable");
    saveWindow(jnlWindow(std::stoul(argv[1])), fs::absolute(argv[2]));
    return 0;
} catch (hresult_error const& e) {
    std::wcerr << e.message().c_str() << L" HRESULT " << std::hex << e.code().value << std::endl;
    return 1;
} catch (std::exception const& e) {
    std::cerr << e.what() << std::endl;
    return 1;
}
