#include "Shell.h"

void jnl_free(void *memory) { free(memory); }

int32_t jnl_memory_is_short(void) {
    MEMORYSTATUSEX status = {sizeof(status)};
    return GlobalMemoryStatusEx(&status) && (status.dwMemoryLoad >= 92 || status.ullAvailPhys < 768ull * 1024 * 1024);
}

int32_t jnl_path(int32_t kind, WCHAR **path) {
    if (kind == 2) {
        WCHAR temp[32768];
        DWORD length = GetTempPathW(ARRAYSIZE(temp), temp);
        if (!length || length >= ARRAYSIZE(temp)) return last_error();
        *path = _wcsdup(temp);
    } else {
        PWSTR base = NULL;
        HRESULT hr = SHGetKnownFolderPath(kind == 0 ? &FOLDERID_RoamingAppData :
            kind == 1 ? &FOLDERID_Pictures : &FOLDERID_LocalAppData, KF_FLAG_DONT_VERIFY, NULL, &base);
        if (FAILED(hr)) return hr;
        size_t length = wcslen(base) + ARRAYSIZE(APP) + 1;
        *path = calloc(length, sizeof(WCHAR));
        if (*path) swprintf(*path, length, L"%ls%ls", base, kind == 1 ? L"" : L"\\" APP);
        CoTaskMemFree(base);
    }
    return *path ? S_OK : E_OUTOFMEMORY;
}

static HRESULT append_item(IShellItem *item, WCHAR **paths, size_t *used) {
    PWSTR path = NULL;
    HRESULT hr = IShellItem_GetDisplayName(item, SIGDN_FILESYSPATH, &path);
    if (SUCCEEDED(hr)) {
        size_t count = wcslen(path) + 1;
        WCHAR *next = realloc(*paths, (*used + count + 1) * sizeof(WCHAR));
        if (next) {
            *paths = next;
            memcpy(next + *used, path, count * sizeof(WCHAR));
            *used += count;
            next[*used] = 0;
        } else hr = E_OUTOFMEMORY;
        CoTaskMemFree(path);
    }
    return hr;
}

int32_t jnl_dialog(int32_t kind, LPCWSTR name, LPCWSTR filter, WCHAR **paths) {
    IFileDialog *dialog = NULL;
    *paths = NULL;
    BOOL save = kind == 2;
    BOOL frameLog = !kind && filter && wcsstr(filter, L"*.gpx") != NULL;
    HRESULT hr = CoCreateInstance(save ? &CLSID_FileSaveDialog : &CLSID_FileOpenDialog, NULL,
        CLSCTX_INPROC_SERVER, &IID_IFileDialog, (void **)&dialog);
    if (FAILED(hr)) return hr;
    FILEOPENDIALOGOPTIONS options;
    hr = IFileDialog_GetOptions(dialog, &options);
    if (SUCCEEDED(hr)) hr = IFileDialog_SetOptions(dialog, options | FOS_FORCEFILESYSTEM |
        (save ? FOS_OVERWRITEPROMPT : kind == 1 ? FOS_PICKFOLDERS :
         frameLog ? FOS_FILEMUSTEXIST : FOS_ALLOWMULTISELECT | FOS_FILEMUSTEXIST));
    WCHAR images[1024];
    if (SUCCEEDED(hr) && !kind && !*filter) {
        if (!LoadStringW(GetModuleHandleW(NULL), 102, images, ARRAYSIZE(images))) hr = last_error();
        filter = images;
    }
    if (SUCCEEDED(hr) && kind != 1) {
        UINT label = frameLog ? IDS_FRAMELOG : !wcscmp(filter, L"*.cube") ? IDS_CUBE : !wcscmp(filter, L"*.exe") ? IDS_APPS :
            !wcscmp(filter, L"*.json") ? IDS_PRESET : IDS_IMAGES;
        COMDLG_FILTERSPEC types[] = {{localized(label), filter}, {localized(IDS_FILES), L"*.*"}};
        hr = IFileDialog_SetFileTypes(dialog, save ? 1 : 2, types + (save ? 1 : 0));
    }
    if (SUCCEEDED(hr) && save && *name) hr = IFileDialog_SetFileName(dialog, name);
    if (SUCCEEDED(hr)) hr = IFileDialog_Show(dialog, shell.hwnd);
    size_t used = 0;
    if (SUCCEEDED(hr) && !kind) {
        IFileOpenDialog *open = NULL;
        IShellItemArray *items = NULL;
        DWORD count = 0;
        hr = IFileDialog_QueryInterface(dialog, &IID_IFileOpenDialog, (void **)&open);
        if (SUCCEEDED(hr)) hr = IFileOpenDialog_GetResults(open, &items);
        if (SUCCEEDED(hr)) hr = IShellItemArray_GetCount(items, &count);
        for (DWORD i = 0; SUCCEEDED(hr) && i < count; ++i) {
            IShellItem *item = NULL;
            hr = IShellItemArray_GetItemAt(items, i, &item);
            if (SUCCEEDED(hr)) {
                hr = append_item(item, paths, &used);
                IShellItem_Release(item);
            }
        }
        if (items) IShellItemArray_Release(items);
        if (open) IFileOpenDialog_Release(open);
    } else if (SUCCEEDED(hr)) {
        IShellItem *item = NULL;
        hr = IFileDialog_GetResult(dialog, &item);
        if (SUCCEEDED(hr)) {
            hr = append_item(item, paths, &used);
            IShellItem_Release(item);
        }
    }
    IFileDialog_Release(dialog);
    if (FAILED(hr)) {
        free(*paths);
        *paths = NULL;
    }
    return hr == HRESULT_FROM_WIN32(ERROR_CANCELLED) ? S_FALSE : hr;
}

int32_t jnl_reveal(LPCWSTR path) {
    PIDLIST_ABSOLUTE pidl = NULL;
    HRESULT hr = SHParseDisplayName(path, NULL, &pidl, 0, NULL);
    if (SUCCEEDED(hr)) {
        hr = SHOpenFolderAndSelectItems(pidl, 0, NULL, 0);
        CoTaskMemFree((void *)pidl);
    }
    return hr;
}

int32_t jnl_external(LPCWSTR url) {
    if (_wcsnicmp(url, L"https://", 8) && _wcsnicmp(url, L"http://", 7)) return E_INVALIDARG;
    return (INT_PTR)ShellExecuteW(shell.hwnd, L"open", url, NULL, NULL, SW_SHOWNORMAL) > 32 ? S_OK : E_FAIL;
}

static HRESULT start_program(LPCWSTR program, LPCWSTR arguments) {
    SHELLEXECUTEINFOW info = {sizeof(info)};
    info.fMask = SEE_MASK_NOASYNC | SEE_MASK_FLAG_NO_UI;
    info.hwnd = shell.hwnd;
    info.lpVerb = L"open";
    info.lpFile = program;
    info.lpParameters = arguments;
    info.nShow = SW_SHOWNORMAL;
    return ShellExecuteExW(&info) ? S_OK : last_error();
}

int32_t jnl_open_with(LPCWSTR program, LPCWSTR files) {
    size_t extension = wcslen(program);
    if (extension < 5 || _wcsicmp(program + extension - 4, L".exe") || !*files) return E_INVALIDARG;
    // Windows takes a command line of 32767 characters.
    const size_t limit = 30000;
    WCHAR *arguments = malloc((limit + 1) * sizeof(WCHAR));
    if (!arguments) return E_OUTOFMEMORY;
    HRESULT hr = S_OK;
    size_t used = 0;
    for (LPCWSTR file = files; SUCCEEDED(hr) && *file; file += wcslen(file) + 1) {
        size_t length = wcslen(file) + 3;
        // A file name cannot hold a quotation mark.
        if (length > limit || wcschr(file, L'"')) { hr = E_INVALIDARG; break; }
        if (used + length > limit) {
            hr = start_program(program, arguments);
            used = 0;
        }
        used += swprintf(arguments + used, limit + 1 - used, used ? L" \"%ls\"" : L"\"%ls\"", file);
    }
    if (SUCCEEDED(hr) && used) hr = start_program(program, arguments);
    free(arguments);
    return hr;
}

// Clipboard history, a remote desktop or another program often holds it open
// for a moment, most of all right after it changed.
static BOOL open_clipboard(void) {
    for (int attempt = 0; !OpenClipboard(shell.hwnd); attempt++) {
        if (attempt == 20) return FALSE;
        Sleep(25);
    }
    return TRUE;
}

int32_t jnl_clipboard_write(LPCWSTR text) {
    size_t bytes = (wcslen(text) + 1) * sizeof(WCHAR);
    HGLOBAL data = GlobalAlloc(GMEM_MOVEABLE, bytes);
    if (!data) return E_OUTOFMEMORY;
    void *start = GlobalLock(data);
    HRESULT hr = E_FAIL;
    if (start) {
        memcpy(start, text, bytes);
        GlobalUnlock(data);
        if (open_clipboard()) {
            if (EmptyClipboard() && SetClipboardData(CF_UNICODETEXT, data)) hr = S_OK;
            CloseClipboard();
        }
    }
    if (FAILED(hr)) GlobalFree(data);
    return hr;
}

int32_t jnl_clipboard_read(WCHAR **text) {
    if (!open_clipboard()) return last_error();
    HANDLE data = GetClipboardData(CF_UNICODETEXT);
    LPCWSTR value = data ? GlobalLock(data) : NULL;
    if (value) {
        size_t n = GlobalSize(data) / sizeof(WCHAR);
        if (wmemchr(value, 0, n)) *text = _wcsdup(value);
        GlobalUnlock(data);
    } else if (!data) *text = _wcsdup(L"");
    CloseClipboard();
    return *text ? S_OK : E_FAIL;
}

static HICON badge_icon(int count) {
    // Render into a 32-bit DIB, then set the circle's alpha explicitly.
    BITMAPINFO info = {{sizeof(BITMAPINFOHEADER), 32, -32, 1, 32, BI_RGB}};
    DWORD *pixels = NULL;
    HDC dc = CreateCompatibleDC(NULL);
    HBITMAP image = CreateDIBSection(dc, &info, DIB_RGB_COLORS, (void **)&pixels, NULL, 0);
    HBITMAP mask = CreateBitmap(32, 32, 1, 1, NULL);
    HICON icon = NULL;
    if (dc && image && mask) {
        HGDIOBJ old = SelectObject(dc, image);
        RECT rect = {0, 0, 32, 32};
        SetDCBrushColor(dc, RGB(192, 55, 26));
        FillRect(dc, &rect, GetStockObject(DC_BRUSH));
        WCHAR label[8];
        swprintf(label, ARRAYSIZE(label), count > 99 ? L"99+" : L"%d", count);
        HFONT font = CreateFontW(count > 99 ? -15 : -21, 0, 0, 0, FW_BOLD, FALSE, FALSE, FALSE,
            DEFAULT_CHARSET, 0, 0, ANTIALIASED_QUALITY, 0, L"Segoe UI");
        HGDIOBJ oldFont = SelectObject(dc, font);
        SetBkMode(dc, TRANSPARENT);
        SetTextColor(dc, RGB(255,255,255));
        DrawTextW(dc, label, -1, &rect, DT_CENTER | DT_VCENTER | DT_SINGLELINE);
        SelectObject(dc, oldFont);
        DeleteObject(font);
        SelectObject(dc, old);
        GdiFlush();
        for (int i = 0; i < 1024; i++) {
            int x = i % 32 * 2 - 31, y = i / 32 * 2 - 31;
            pixels[i] = x*x + y*y <= 1024 ? pixels[i] | 0xff000000 : 0;
        }
        ICONINFO ii = {TRUE, 0, 0, mask, image};
        icon = CreateIconIndirect(&ii);
    }
    DeleteObject(mask);
    DeleteObject(image);
    DeleteDC(dc);
    return icon;
}

static int savedState, savedPercent, savedCount;

int32_t jnl_taskbar(int32_t state, int32_t percent, int32_t count) {
    savedState = state;
    savedPercent = percent;
    savedCount = count;
    ITaskbarList3 *bar = NULL;
    HRESULT hr = CoCreateInstance(&CLSID_TaskbarList, NULL, CLSCTX_INPROC_SERVER,
        &IID_ITaskbarList3, (void **)&bar);
    if (FAILED(hr)) return hr;
    hr = ITaskbarList3_HrInit(bar);
    if (SUCCEEDED(hr) && state >= TBPF_NORMAL)
        hr = ITaskbarList3_SetProgressValue(bar, shell.hwnd, percent, 100);
    if (SUCCEEDED(hr)) hr = ITaskbarList3_SetProgressState(bar, shell.hwnd, state);
    HICON icon = count > 0 ? badge_icon(count) : NULL;
    if (count > 0 && !icon) hr = E_FAIL;
    if (SUCCEEDED(hr)) hr = ITaskbarList3_SetOverlayIcon(bar, shell.hwnd, icon, L"JiGuang Negative Lab");
    if (icon) DestroyIcon(icon);
    ITaskbarList3_Release(bar);
    return hr;
}

void refresh_taskbar(void) {
    if (!savedState && !savedCount) return;
    HRESULT hr = jnl_taskbar(savedState, savedPercent, savedCount);
    if (FAILED(hr)) {
        WCHAR detail[80];
        swprintf(detail, ARRAYSIZE(detail), L"host.badge (HRESULT 0x%08lX)", (unsigned long)hr);
        shell.notify(shell.context, "shellError", detail, NULL);
    }
}

int32_t jnl_version(WCHAR **version) {
    WCHAR path[32768];
    if (!GetModuleFileNameW(NULL, path, ARRAYSIZE(path))) return last_error();
    DWORD bytes = GetFileVersionInfoSizeW(path, NULL);
    if (!bytes) return last_error();
    void *data = malloc(bytes);
    if (!data) return E_OUTOFMEMORY;
    WCHAR *value = NULL;
    UINT count;
    if (GetFileVersionInfoW(path, 0, bytes, data) &&
        VerQueryValueW(data, L"\\StringFileInfo\\040904b0\\FileVersion", (void **)&value, &count))
        *version = _wcsdup(value);
    free(data);
    return *version ? S_OK : E_FAIL;
}

LPCWSTR localized(UINT id) {
    // LoadString uses the current UI language and the resource fallback chain.
    static WCHAR strings[IDS_FRAMELOG - IDS_IMAGES + 1][512];
    WCHAR *value = strings[id - IDS_IMAGES];
    if (!*value && !LoadStringW(GetModuleHandleW(NULL), id, value, 512)) return APP;
    return value;
}
