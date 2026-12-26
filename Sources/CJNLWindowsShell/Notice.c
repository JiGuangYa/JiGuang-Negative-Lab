#include "Shell.h"

// Windows shows the balloon of a notification-area icon as a notification.
// The icon is only there while a notification waits for the user.
static BOOL waiting;

static NOTIFYICONDATAW notice_icon(void) {
    return (NOTIFYICONDATAW){.cbSize = sizeof(NOTIFYICONDATAW), .hWnd = shell.hwnd, .uID = 1};
}

int32_t jnl_in_front(void) {
    DWORD process = 0;
    HWND front = GetForegroundWindow();
    return front && GetWindowThreadProcessId(front, &process) && process == GetCurrentProcessId();
}

int32_t jnl_notice_text(LPCWSTR key, WCHAR **text) {
    static const struct { LPCWSTR key; UINT id; } words[] = {
        {L"shell.exported", IDS_EXPORTED}, {L"shell.exportfailed", IDS_EXPORTFAILED}, {L"shell.exportpaused", IDS_EXPORTPAUSED},
        {L"shell.converted", IDS_CONVERTED}, {L"shell.convertfailed", IDS_CONVERTFAILED}, {L"shell.alsofailed", IDS_ALSOFAILED},
        {L"shell.sheet", IDS_SHEET}, {L"shell.sheetfailed", IDS_SHEETFAILED},
        {L"shell.album", IDS_ALBUM}, {L"shell.albumfailed", IDS_ALBUMFAILED},
        {L"shell.printed", IDS_PRINTED}, {L"shell.printfailed", IDS_PRINTFAILED},
    };
    *text = NULL;
    for (size_t i = 0; i < ARRAYSIZE(words); i++) {
        if (wcscmp(key, words[i].key)) continue;
        *text = _wcsdup(localized(words[i].id));
        return *text ? S_OK : E_OUTOFMEMORY;
    }
    return E_INVALIDARG;
}

void withdraw_notice(void) {
    if (!waiting) return;
    waiting = FALSE;
    NOTIFYICONDATAW icon = notice_icon();
    Shell_NotifyIconW(NIM_DELETE, &icon);
}

int32_t jnl_notify(LPCWSTR text) {
    // Nobody looks at the window of a diagnostic run.
    if (shell.mode != NORMAL) return S_FALSE;
    withdraw_notice();
    NOTIFYICONDATAW icon = notice_icon();
    icon.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP | NIF_SHOWTIP;
    icon.uCallbackMessage = NOTICE_MESSAGE;
    icon.hIcon = LoadIconW(GetModuleHandleW(NULL), MAKEINTRESOURCEW(101));
    lstrcpynW(icon.szTip, APP, ARRAYSIZE(icon.szTip));
    if (!Shell_NotifyIconW(NIM_ADD, &icon)) return E_FAIL;
    waiting = TRUE;
    icon.uVersion = NOTIFYICON_VERSION_4;
    Shell_NotifyIconW(NIM_SETVERSION, &icon);
    icon.uFlags = NIF_INFO;
    icon.dwInfoFlags = NIIF_NOSOUND | NIIF_RESPECT_QUIET_TIME;
    lstrcpynW(icon.szInfo, text, ARRAYSIZE(icon.szInfo));
    if (Shell_NotifyIconW(NIM_MODIFY, &icon)) return S_OK;
    withdraw_notice();
    return E_FAIL;
}

void notice_event(LPARAM event) {
    UINT code = LOWORD(event);
    if (code != NIN_BALLOONUSERCLICK && code != NIN_SELECT && code != NIN_KEYSELECT) return;
    if (!waiting) return;
    withdraw_notice();
    if (IsIconic(shell.hwnd)) ShowWindow(shell.hwnd, SW_RESTORE);
    SetForegroundWindow(shell.hwnd);
    shell.notify(shell.context, "noticeOpened", NULL, NULL);
}
