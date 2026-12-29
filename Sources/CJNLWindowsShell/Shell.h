#pragma once
#define COBJMACROS
#define UNICODE
#define _UNICODE
#define WIN32_LEAN_AND_MEAN
#define _WIN32_WINNT 0x0A00
#include <windows.h>
#include <windowsx.h>
#include <shellapi.h>
#include <wchar.h>
#include <shlobj.h>
#include <shlwapi.h>
#include <dwmapi.h>
#include <stdio.h>
#include <stdlib.h>
#include "CJNLWindowsShell.h"
#include "Text.h"
LPCWSTR localized(UINT id);
// The "lang" of the web UI for this run.
LPCWSTR interface_language(void);

#define APP L"JiGuang Negative Lab"
#define SETTINGS L"Software\\JiGuang\\Negative Lab"
#define WEB_MESSAGE (WM_APP + 1)
#define WEB_EXIT (WM_APP + 2)
#define NOTICE_MESSAGE (WM_APP + 4)
#define CAPTURE_TIMER 1
#define TIMEOUT_TIMER 2
enum { NORMAL, SELF_TEST, SMOKE };

// One HWND and a single STA for the lifetime of this process.
typedef struct {
    HWND hwnd;
    int mode, devtools, scale;
    BOOL review, displayTest, fullscreen, integrated, overlay, ready;
    WINDOWPLACEMENT prior;
    LPCWSTR output;
    void *context;
    JNLNotify notify;
    JNLTheme theme;
} JNLShell;
extern JNLShell shell;

void fail(LPCWSTR step, HRESULT hr);
HRESULT start_browser(void);
void close_browser(void);
void resize_browser(void);
void move_browser(void);
void focus_browser(void);
void dispatch_browser_message(void);
void capture_browser(void);
HRESULT capture_window(LPCWSTR destination, IStream *preview);
void apply_theme(void);
void refresh_taskbar(void);
void withdraw_notice(void);
void notice_event(LPARAM event);
void close_second_window(void);

static inline HRESULT last_error(void) {
    DWORD error = GetLastError();
    return error ? HRESULT_FROM_WIN32(error) : E_FAIL;
}
