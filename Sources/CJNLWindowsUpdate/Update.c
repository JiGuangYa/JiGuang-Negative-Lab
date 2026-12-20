#include <stdlib.h>
#include <wchar.h>
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <winhttp.h>
#include <bcrypt.h>
#include <stdio.h>
#include "CJNLWindowsUpdate.h"

struct JNLHTTP { HINTERNET session, server, request; };
#define REQUIRE(call) do { if (!(call)) return GetLastError(); } while (0)

uint32_t jnl_http_open(const uint16_t *address, int timeout, uint32_t offset, uint32_t total,
                       JNLHTTP **connection, uint32_t *status) {
    JNLHTTP *c = *connection = calloc(1, sizeof(JNLHTTP));
    if (!c) return ERROR_NOT_ENOUGH_MEMORY;
    wchar_t host[256], path[4096];
    URL_COMPONENTS url = {sizeof(url)};
    url.lpszHostName = host;
    url.dwHostNameLength = ARRAYSIZE(host);
    url.lpszUrlPath = path;
    url.dwUrlPathLength = ARRAYSIZE(path);
    REQUIRE(WinHttpCrackUrl((LPCWSTR)address, 0, 0, &url));
    BOOL secure = url.nScheme == INTERNET_SCHEME_HTTPS;
    if (!secure && (url.nScheme != INTERNET_SCHEME_HTTP ||
        (wcscmp(host, L"127.0.0.1") && wcscmp(host, L"localhost") && wcscmp(host, L"::1"))))
        return ERROR_ACCESS_DENIED;
    c->session = WinHttpOpen(L"JNL Windows Updater", WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY,
                              WINHTTP_NO_PROXY_NAME, WINHTTP_NO_PROXY_BYPASS, 0);
    REQUIRE(c->session);
    REQUIRE(WinHttpSetTimeouts(c->session, timeout, timeout, timeout, timeout));
    c->server = WinHttpConnect(c->session, host, url.nPort, 0);
    REQUIRE(c->server);
    c->request = WinHttpOpenRequest(c->server, L"GET", path, NULL, WINHTTP_NO_REFERER,
        WINHTTP_DEFAULT_ACCEPT_TYPES, WINHTTP_FLAG_REFRESH | (secure ? WINHTTP_FLAG_SECURE : 0));
    REQUIRE(c->request);
    DWORD disabled = WINHTTP_DISABLE_REDIRECTS | WINHTTP_DISABLE_COOKIES;
    REQUIRE(WinHttpSetOption(c->request, WINHTTP_OPTION_DISABLE_FEATURE, &disabled, sizeof(disabled)));
    if (offset) {
        wchar_t range[64];
        swprintf_s(range, ARRAYSIZE(range), L"Range: bytes=%u-", offset);
        REQUIRE(WinHttpAddRequestHeaders(c->request, range, -1L, WINHTTP_ADDREQ_FLAG_ADD));
    }
    REQUIRE(WinHttpSendRequest(c->request, NULL, 0, NULL, 0, 0, 0));
    REQUIRE(WinHttpReceiveResponse(c->request, NULL));
    DWORD size = sizeof(*status);
    REQUIRE(WinHttpQueryHeaders(c->request, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
                                NULL, status, &size, NULL));
    if (*status == 206) {
        if (!offset) return ERROR_INVALID_DATA;
        wchar_t range[128], expected[128];
        size = sizeof(range);
        REQUIRE(WinHttpQueryHeaders(c->request, WINHTTP_QUERY_CONTENT_RANGE, NULL, range, &size, NULL));
        swprintf_s(expected, ARRAYSIZE(expected), L"bytes %u-%u/%u", offset, total-1, total);
        if (wcscmp(range, expected)) return ERROR_INVALID_DATA;
    }
    return 0;
}

uint32_t jnl_http_read(JNLHTTP *c, uint8_t *data, uint32_t capacity, uint32_t *count) {
    DWORD n = 0;
    REQUIRE(WinHttpReadData(c->request, data, capacity, &n));
    *count = n;
    return 0;
}

void jnl_http_close(JNLHTTP *c) {
    if (!c) return;
    if (c->request) WinHttpCloseHandle(c->request);
    if (c->server) WinHttpCloseHandle(c->server);
    if (c->session) WinHttpCloseHandle(c->session);
    free(c);
}

int jnl_sha256(const uint8_t *data, uint32_t length, uint8_t *digest) {
    BCRYPT_ALG_HANDLE algorithm;
    if (BCryptOpenAlgorithmProvider(&algorithm, BCRYPT_SHA256_ALGORITHM, NULL, 0) < 0) return 0;
    NTSTATUS status = BCryptHash(algorithm, NULL, 0, (PUCHAR)data, length, digest, 32);
    BCryptCloseAlgorithmProvider(algorithm, 0);
    return status >= 0;
}

uint32_t jnl_file_version(const uint16_t *path, uint16_t *numbers) {
    DWORD size = GetFileVersionInfoSizeW((LPCWSTR)path, NULL);
    if (!size) return ERROR_BAD_FORMAT;
    void *data = malloc(size);
    if (!data) return ERROR_NOT_ENOUGH_MEMORY;
    UINT length;
    VS_FIXEDFILEINFO *info;
    BOOL valid = GetFileVersionInfoW((LPCWSTR)path, 0, size, data)
        && VerQueryValueW(data, L"\\", (LPVOID *)&info, &length)
        && length >= sizeof(*info) && info->dwSignature == VS_FFI_SIGNATURE;
    if (valid) {
        numbers[0] = HIWORD(info->dwFileVersionMS);
        numbers[1] = LOWORD(info->dwFileVersionMS);
        numbers[2] = HIWORD(info->dwFileVersionLS);
        numbers[3] = LOWORD(info->dwFileVersionLS);
    }
    free(data);
    return valid ? 0 : ERROR_BAD_FORMAT;
}

void *jnl_lock_installer(const uint16_t *path) {
    HANDLE file = CreateFileW((LPCWSTR)path, GENERIC_READ, FILE_SHARE_READ, NULL, OPEN_EXISTING,
                              FILE_FLAG_OPEN_REPARSE_POINT, NULL);
    if (file == INVALID_HANDLE_VALUE) return NULL;
    BY_HANDLE_FILE_INFORMATION info;
    if (!GetFileInformationByHandle(file, &info) || (info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT)) {
        CloseHandle(file);
        return NULL;
    }
    return file;
}

void jnl_unlock_installer(void *file) { CloseHandle(file); }

uint32_t jnl_install(const uint16_t *path, int restart) {
    STARTUPINFOW startup = {sizeof(startup)};
    PROCESS_INFORMATION process = {0};
    // Explicit application path. No shell, no elevation and no force-close
    // of a Studio process which may still be checkpointing the catalog.
    wchar_t arguments[256];
    swprintf_s(arguments, ARRAYSIZE(arguments),
        L"setup.exe /VERYSILENT /SUPPRESSMSGBOXES /NORESTART /CLOSEAPPLICATIONS "
        L"/NORESTARTAPPLICATIONS /CURRENTUSER /JNLWAIT=%lu /JNLRESTART=%d",
        GetCurrentProcessId(), restart);
    REQUIRE(CreateProcessW((LPCWSTR)path, arguments, NULL, NULL, FALSE, 0, NULL, NULL, &startup, &process));
    CloseHandle(process.hProcess);
    CloseHandle(process.hThread);
    return 0;
}
