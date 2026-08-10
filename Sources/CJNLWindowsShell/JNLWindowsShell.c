#define UNICODE
#define _UNICODE

#include "CJNLWindowsShell.h"

#include <limits.h>
#include <stdlib.h>
#include <windows.h>
#include <commdlg.h>
#include <dwmapi.h>

#ifndef DWMWA_USE_IMMERSIVE_DARK_MODE
#define DWMWA_USE_IMMERSIVE_DARK_MODE 20
#endif

#define JNL_OPEN_BUTTON 1001

static const wchar_t JNL_WINDOW_CLASS[] = L"JiGuangNegativeLabWindowsShell";
static JNLProcessFileCallback jnl_process_callback = NULL;
static JNLReleasePreviewCallback jnl_release_preview = NULL;
static HWND jnl_title = NULL;
static HWND jnl_subtitle = NULL;
static HWND jnl_open_button = NULL;
static HWND jnl_output = NULL;
static HWND jnl_status = NULL;
static HFONT jnl_title_font = NULL;
static HFONT jnl_body_font = NULL;
static HBITMAP jnl_preview_bitmap = NULL;
static uint32_t jnl_preview_width = 0;
static uint32_t jnl_preview_height = 0;
static RECT jnl_preview_bounds = {0};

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
    int content_top = 112;
    int content_bottom = height - 64;
    int content_height = max(80, content_bottom - content_top);
    int summary_width = min(380, max(300, width / 3));
    int preview_right = max(margin + 120, width - margin - summary_width - 18);

    MoveWindow(jnl_title, margin, 26, title_width, 38, TRUE);
    MoveWindow(jnl_subtitle, margin, 67, title_width, 24, TRUE);
    MoveWindow(jnl_open_button, width - margin - button_width, 34, button_width, 38, TRUE);
    MoveWindow(
        jnl_output,
        preview_right + 18,
        content_top,
        width - margin - preview_right - 18,
        content_height,
        TRUE
    );
    MoveWindow(jnl_status, margin, height - 48, width - margin * 2, 22, TRUE);

    jnl_preview_bounds.left = margin;
    jnl_preview_bounds.top = content_top;
    jnl_preview_bounds.right = preview_right;
    jnl_preview_bounds.bottom = content_bottom;
}

static void jnl_clear_preview(void) {
    if (jnl_preview_bitmap != NULL) {
        DeleteObject(jnl_preview_bitmap);
        jnl_preview_bitmap = NULL;
    }
    jnl_preview_width = 0;
    jnl_preview_height = 0;
}

static BOOL jnl_set_preview_rgba(
    const uint8_t *rgba,
    uint32_t width,
    uint32_t height,
    size_t length
) {
    if (rgba == NULL || width == 0 || height == 0 ||
        width > INT_MAX || height > INT_MAX ||
        (size_t)width > SIZE_MAX / (size_t)height / 4u ||
        length != (size_t)width * (size_t)height * 4u) {
        return FALSE;
    }

    BITMAPINFO bitmap_info = {0};
    bitmap_info.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
    bitmap_info.bmiHeader.biWidth = (LONG)width;
    bitmap_info.bmiHeader.biHeight = -(LONG)height;
    bitmap_info.bmiHeader.biPlanes = 1;
    bitmap_info.bmiHeader.biBitCount = 32;
    bitmap_info.bmiHeader.biCompression = BI_RGB;

    void *bitmap_pixels = NULL;
    HBITMAP bitmap = CreateDIBSection(
        NULL,
        &bitmap_info,
        DIB_RGB_COLORS,
        &bitmap_pixels,
        NULL,
        0
    );
    if (bitmap == NULL || bitmap_pixels == NULL) {
        if (bitmap != NULL) {
            DeleteObject(bitmap);
        }
        return FALSE;
    }

    uint8_t *bgra = (uint8_t *)bitmap_pixels;
    size_t pixel_count = (size_t)width * (size_t)height;
    for (size_t index = 0; index < pixel_count; ++index) {
        size_t offset = index * 4u;
        bgra[offset] = rgba[offset + 2u];
        bgra[offset + 1u] = rgba[offset + 1u];
        bgra[offset + 2u] = rgba[offset];
        bgra[offset + 3u] = 255;
    }

    jnl_clear_preview();
    jnl_preview_bitmap = bitmap;
    jnl_preview_width = width;
    jnl_preview_height = height;
    return TRUE;
}

static void jnl_paint_preview(HWND window) {
    PAINTSTRUCT paint;
    HDC destination = BeginPaint(window, &paint);
    if (destination == NULL) {
        return;
    }

    HBRUSH background = CreateSolidBrush(RGB(21, 24, 26));
    FillRect(destination, &jnl_preview_bounds, background);
    DeleteObject(background);

    int available_width = jnl_preview_bounds.right - jnl_preview_bounds.left;
    int available_height = jnl_preview_bounds.bottom - jnl_preview_bounds.top;
    if (jnl_preview_bitmap != NULL && available_width > 0 && available_height > 0) {
        double scale_x = (double)available_width / (double)jnl_preview_width;
        double scale_y = (double)available_height / (double)jnl_preview_height;
        double scale = min(scale_x, scale_y);
        int draw_width = max(1, (int)((double)jnl_preview_width * scale));
        int draw_height = max(1, (int)((double)jnl_preview_height * scale));
        int draw_x = jnl_preview_bounds.left + (available_width - draw_width) / 2;
        int draw_y = jnl_preview_bounds.top + (available_height - draw_height) / 2;

        HDC source = CreateCompatibleDC(destination);
        if (source != NULL) {
            HGDIOBJ previous = SelectObject(source, jnl_preview_bitmap);
            SetStretchBltMode(destination, HALFTONE);
            StretchBlt(
                destination,
                draw_x,
                draw_y,
                draw_width,
                draw_height,
                source,
                0,
                0,
                (int)jnl_preview_width,
                (int)jnl_preview_height,
                SRCCOPY
            );
            SelectObject(source, previous);
            DeleteDC(source);
        }
    } else {
        SetBkMode(destination, TRANSPARENT);
        SetTextColor(destination, RGB(176, 181, 184));
        DrawTextW(
            destination,
            L"打开一张底片以查看共享显影器预览",
            -1,
            &jnl_preview_bounds,
            DT_CENTER | DT_VCENTER | DT_SINGLELINE
        );
    }

    HBRUSH frame = CreateSolidBrush(RGB(66, 70, 73));
    FrameRect(destination, &jnl_preview_bounds, frame);
    DeleteObject(frame);
    EndPaint(window, &paint);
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
    if (jnl_process_callback == NULL) {
        SetWindowTextW(jnl_status, L"显影回调尚未连接");
        return;
    }

    char *utf8_path = jnl_wide_to_utf8(path);
    if (utf8_path == NULL) {
        SetWindowTextW(jnl_status, L"无法读取所选文件名");
        return;
    }

    char summary[8192] = {0};
    uint8_t *preview_rgba = NULL;
    uint32_t preview_width = 0;
    uint32_t preview_height = 0;
    size_t preview_length = 0;
    SetWindowTextW(jnl_status, L"正在通过 WIC 解码并运行 JNLCore 去色罩显影…");
    int32_t result = jnl_process_callback(
        utf8_path,
        summary,
        sizeof(summary),
        &preview_rgba,
        &preview_width,
        &preview_height,
        &preview_length
    );
    free(utf8_path);

    BOOL preview_ready = FALSE;
    if (result == 0) {
        preview_ready = jnl_set_preview_rgba(
            preview_rgba,
            preview_width,
            preview_height,
            preview_length
        );
    } else {
        jnl_clear_preview();
    }
    if (preview_rgba != NULL && jnl_release_preview != NULL) {
        jnl_release_preview(preview_rgba);
    }

    wchar_t *wide_summary = jnl_utf8_to_wide(summary);
    if (wide_summary != NULL) {
        SetWindowTextW(jnl_output, wide_summary);
        free(wide_summary);
    }
    SetWindowTextW(
        jnl_status,
        result == 0 && preview_ready
            ? L"去色罩显影完成 · Windows 共享核心预览"
            : (result == 0 ? L"分析完成，但无法创建预览" : L"无法显影该文件")
    );
    InvalidateRect(owner, &jnl_preview_bounds, TRUE);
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
            0, L"STATIC", L"Windows 技术预览 · WIC 解码 + JNLCore 共享显影",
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
            L"JNL 将在左侧显示一键去色罩结果，并保留齿孔和画面主体。\r\n\r\n"
            L"完整图库、批量操作与高质量导出仍在迭代中。",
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
        InvalidateRect(window, &jnl_preview_bounds, TRUE);
        return 0;

    case WM_PAINT:
        jnl_paint_preview(window);
        return 0;

    case WM_COMMAND:
        if (LOWORD(wparam) == JNL_OPEN_BUTTON && HIWORD(wparam) == BN_CLICKED) {
            jnl_open_image(window);
            return 0;
        }
        break;

    case WM_DESTROY:
        jnl_clear_preview();
        if (jnl_title_font != NULL) {
            DeleteObject(jnl_title_font);
            jnl_title_font = NULL;
        }
        if (jnl_body_font != NULL) {
            DeleteObject(jnl_body_font);
            jnl_body_font = NULL;
        }
        jnl_title = NULL;
        jnl_subtitle = NULL;
        jnl_open_button = NULL;
        jnl_output = NULL;
        jnl_status = NULL;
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
        1200,
        760,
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

int32_t jnl_windows_run(
    JNLProcessFileCallback callback,
    JNLReleasePreviewCallback release_preview
) {
    jnl_process_callback = callback;
    jnl_release_preview = release_preview;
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
    jnl_process_callback = NULL;
    jnl_release_preview = NULL;
    HINSTANCE instance = GetModuleHandleW(NULL);
    if (instance == NULL || !jnl_register_window_class(instance)) {
        return (int32_t)GetLastError();
    }

    HWND window = jnl_create_window(instance);
    if (window == NULL) {
        return (int32_t)GetLastError();
    }
    const uint8_t fixture[] = {
        255, 0, 0, 255,
        0, 255, 0, 255,
        0, 0, 255, 255,
        255, 255, 255, 255
    };
    BOOL preview_created = jnl_set_preview_rgba(fixture, 2, 2, sizeof(fixture));
    BOOL controls_created = jnl_title != NULL && jnl_subtitle != NULL &&
        jnl_open_button != NULL && jnl_output != NULL && jnl_status != NULL;
    DestroyWindow(window);
    UnregisterClassW(JNL_WINDOW_CLASS, instance);
    return controls_created && preview_created ? 0 : 1;
}
