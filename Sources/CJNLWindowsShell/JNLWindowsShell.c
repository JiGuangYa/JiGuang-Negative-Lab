#define UNICODE
#define _UNICODE

#include "CJNLWindowsShell.h"

#include <commdlg.h>
#include <dwmapi.h>
#include <stdlib.h>
#include <windows.h>

#ifndef DWMWA_USE_IMMERSIVE_DARK_MODE
#define DWMWA_USE_IMMERSIVE_DARK_MODE 20
#endif

#define JNL_OPEN_BUTTON 1001

static const wchar_t JNL_WINDOW_CLASS[] = L"JiGuangNegativeLabWindowsShell";
static JNLAnalyzeFileCallback jnl_analysis_callback = NULL;
static HWND jnl_title = NULL;
static HWND jnl_subtitle = NULL;
static HWND jnl_open_button = NULL;
static HWND jnl_output = NULL;
static HWND jnl_status = NULL;
static HFONT jnl_title_font = NULL;
static HFONT jnl_body_font = NULL;

static wchar_t *jnl_utf8_to_wide(const char *source) {
    if (source == NULL) {
        return NULL;
    }
    int count = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, source, -1, NULL, 0);
    if (count == 0) {
        return NULL;
    }
    wchar_t *wide = (wchar_t *)malloc((size_t)count * sizeof(wchar_t));
    if (wide == NULL) {
        return NULL;
    }
    if (MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, source, -1, wide, count) == 0) {
        free(wide);
        return NULL;
    }
    return wide;
}

static char *jnl_wide_to_utf8(const wchar_t *source) {
    if (source == NULL) {
        return NULL;
    }
    int count = WideCharToMultiByte(CP_UTF8, 0, source, -1, NULL, 0, NULL, NULL);
    if (count == 0) {
        return NULL;
    }
    char *utf8 = (char *)malloc((size_t)count);
    if (utf8 == NULL) {
        return NULL;
    }
    if (WideCharToMultiByte(CP_UTF8, 0, source, -1, utf8, count, NULL, NULL) == 0) {
        free(utf8);
        return NULL;
    }
    return utf8;
}

static void jnl_apply_font(HWND control, HFONT font) {
    if (control != NULL && font != NULL) {
        SendMessageW(control, WM_SETFONT, (WPARAM)font, TRUE);
    }
}

static void jnl_layout_controls(HWND window) {
    RECT client;
    GetClientRect(window, &client);
    int width = client.right - client.left;
    int height = client.bottom - client.top;
    int margin = 32;
    int button_width = 148;
    int title_width = width - margin * 2 - button_width - 16;

    MoveWindow(jnl_title, margin, 26, title_width, 38, TRUE);
    MoveWindow(jnl_subtitle, margin, 67, title_width, 24, TRUE);
    MoveWindow(jnl_open_button, width - margin - button_width, 34, button_width, 38, TRUE);
    MoveWindow(jnl_output, margin, 112, width - margin * 2, height - 176, TRUE);
    MoveWindow(jnl_status, margin, height - 48, width - margin * 2, 22, TRUE);
}

static void jnl_open_image(HWND owner) {
    wchar_t path[32768] = {0};
    static const wchar_t filters[] =
        L"胶片与图像\0*.bmp;*.jpg;*.jpeg;*.png;*.tif;*.tiff;*.dng;*.nef;*.cr2;*.cr3;*.arw;*.raf;*.rw2;*.orf;*.heic;*.heif;*.webp\0"
        L"所有文件\0*.*\0\0";

    OPENFILENAMEW dialog = {0};
    dialog.lStructSize = sizeof(dialog);
    dialog.hwndOwner = owner;
    dialog.lpstrFilter = filters;
    dialog.lpstrFile = path;
    dialog.nMaxFile = (DWORD)(sizeof(path) / sizeof(path[0]));
    dialog.Flags = OFN_EXPLORER | OFN_FILEMUSTEXIST | OFN_PATHMUSTEXIST;
    dialog.lpstrTitle = L"打开底片或扫描图像";

    if (!GetOpenFileNameW(&dialog)) {
        return;
    }
    if (jnl_analysis_callback == NULL) {
        SetWindowTextW(jnl_status, L"分析回调尚未连接");
        return;
    }

    char *utf8_path = jnl_wide_to_utf8(path);
    if (utf8_path == NULL) {
        SetWindowTextW(jnl_status, L"无法读取所选文件名");
        return;
    }

    char summary[8192] = {0};
    SetWindowTextW(jnl_status, L"正在通过 WIC 解码并运行 JNLCore 分析…");
    int32_t result = jnl_analysis_callback(utf8_path, summary, sizeof(summary));
    free(utf8_path);

    wchar_t *wide_summary = jnl_utf8_to_wide(summary);
    if (wide_summary != NULL) {
        SetWindowTextW(jnl_output, wide_summary);
        free(wide_summary);
    }
    SetWindowTextW(
        jnl_status,
        result == 0 ? L"分析完成 · 当前为 Windows 技术预览" : L"无法分析该文件"
    );
}

static LRESULT CALLBACK jnl_window_proc(
    HWND window,
    UINT message,
    WPARAM wparam,
    LPARAM lparam
) {
    switch (message) {
    case WM_CREATE:
        jnl_title_font = CreateFontW(
            -28, 0, 0, 0, FW_SEMIBOLD, FALSE, FALSE, FALSE,
            DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS,
            CLEARTYPE_QUALITY, DEFAULT_PITCH | FF_DONTCARE, L"Segoe UI"
        );
        jnl_body_font = CreateFontW(
            -18, 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE,
            DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS,
            CLEARTYPE_QUALITY, DEFAULT_PITCH | FF_DONTCARE, L"Segoe UI"
        );
        jnl_title = CreateWindowExW(
            0, L"STATIC", L"JiGuang Negative Lab",
            WS_CHILD | WS_VISIBLE | SS_LEFT,
            0, 0, 0, 0, window, NULL, NULL, NULL
        );
        jnl_subtitle = CreateWindowExW(
            0, L"STATIC", L"Windows 技术预览 · WIC 解码 + JNLCore 自动画幅",
            WS_CHILD | WS_VISIBLE | SS_LEFT,
            0, 0, 0, 0, window, NULL, NULL, NULL
        );
        jnl_open_button = CreateWindowExW(
            0, L"BUTTON", L"打开底片…",
            WS_CHILD | WS_VISIBLE | WS_TABSTOP | BS_PUSHBUTTON,
            0, 0, 0, 0, window, (HMENU)(INT_PTR)JNL_OPEN_BUTTON, NULL, NULL
        );
        jnl_output = CreateWindowExW(
            WS_EX_CLIENTEDGE, L"EDIT",
            L"选择一张 JPEG、PNG、TIFF 或系统已安装编解码器支持的 RAW 文件。\r\n\r\n"
            L"这一阶段用于验证 Windows 原生输入、JNLCore 片基分析和桌面窗口链路；完整图库与显影预览仍在迭代中。",
            WS_CHILD | WS_VISIBLE | WS_VSCROLL | ES_LEFT | ES_MULTILINE |
                ES_AUTOVSCROLL | ES_READONLY,
            0, 0, 0, 0, window, NULL, NULL, NULL
        );
        jnl_status = CreateWindowExW(
            0, L"STATIC", L"准备就绪",
            WS_CHILD | WS_VISIBLE | SS_LEFT,
            0, 0, 0, 0, window, NULL, NULL, NULL
        );
        jnl_apply_font(jnl_title, jnl_title_font);
        jnl_apply_font(jnl_subtitle, jnl_body_font);
        jnl_apply_font(jnl_open_button, jnl_body_font);
        jnl_apply_font(jnl_output, jnl_body_font);
        jnl_apply_font(jnl_status, jnl_body_font);
        return 0;

    case WM_SIZE:
        jnl_layout_controls(window);
        return 0;

    case WM_COMMAND:
        if (LOWORD(wparam) == JNL_OPEN_BUTTON && HIWORD(wparam) == BN_CLICKED) {
            jnl_open_image(window);
            return 0;
        }
        break;

    case WM_DESTROY:
        if (jnl_title_font != NULL) {
            DeleteObject(jnl_title_font);
            jnl_title_font = NULL;
        }
        if (jnl_body_font != NULL) {
            DeleteObject(jnl_body_font);
            jnl_body_font = NULL;
        }
        PostQuitMessage(0);
        return 0;
    }

    return DefWindowProcW(window, message, wparam, lparam);
}

static BOOL jnl_register_window_class(HINSTANCE instance) {
    WNDCLASSEXW window_class = {0};
    window_class.cbSize = sizeof(window_class);
    window_class.style = CS_HREDRAW | CS_VREDRAW;
    window_class.lpfnWndProc = jnl_window_proc;
    window_class.hInstance = instance;
    window_class.hCursor = LoadCursorW(NULL, IDC_ARROW);
    window_class.hbrBackground = (HBRUSH)(COLOR_WINDOW + 1);
    window_class.lpszClassName = JNL_WINDOW_CLASS;

    if (RegisterClassExW(&window_class) != 0) {
        return TRUE;
    }
    return GetLastError() == ERROR_CLASS_ALREADY_EXISTS;
}

static HWND jnl_create_window(HINSTANCE instance) {
    HWND window = CreateWindowExW(
        0,
        JNL_WINDOW_CLASS,
        L"JiGuang Negative Lab · Windows Preview",
        WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN,
        CW_USEDEFAULT,
        CW_USEDEFAULT,
        920,
        640,
        NULL,
        NULL,
        instance,
        NULL
    );
    if (window != NULL) {
        BOOL dark_title_bar = TRUE;
        DwmSetWindowAttribute(
            window,
            DWMWA_USE_IMMERSIVE_DARK_MODE,
            &dark_title_bar,
            sizeof(dark_title_bar)
        );
    }
    return window;
}

int32_t jnl_windows_run(JNLAnalyzeFileCallback callback) {
    jnl_analysis_callback = callback;
    HINSTANCE instance = GetModuleHandleW(NULL);
    if (instance == NULL || !jnl_register_window_class(instance)) {
        return (int32_t)GetLastError();
    }

    HWND window = jnl_create_window(instance);
    if (window == NULL) {
        return (int32_t)GetLastError();
    }
    ShowWindow(window, SW_SHOWDEFAULT);
    UpdateWindow(window);

    MSG message;
    while (GetMessageW(&message, NULL, 0, 0) > 0) {
        TranslateMessage(&message);
        DispatchMessageW(&message);
    }
    UnregisterClassW(JNL_WINDOW_CLASS, instance);
    return (int32_t)message.wParam;
}

int32_t jnl_windows_shell_smoke_test(void) {
    jnl_analysis_callback = NULL;
    HINSTANCE instance = GetModuleHandleW(NULL);
    if (instance == NULL || !jnl_register_window_class(instance)) {
        return (int32_t)GetLastError();
    }

    HWND window = jnl_create_window(instance);
    if (window == NULL) {
        return (int32_t)GetLastError();
    }
    BOOL controls_created = jnl_title != NULL && jnl_subtitle != NULL &&
        jnl_open_button != NULL && jnl_output != NULL && jnl_status != NULL;
    DestroyWindow(window);
    UnregisterClassW(JNL_WINDOW_CLASS, instance);
    return controls_created ? 0 : 1;
}
