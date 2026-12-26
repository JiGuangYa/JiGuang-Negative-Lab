#include "Shell.h"
#include <commdlg.h>
#include <math.h>

// The printer and its settings stay as they were chosen until JNL quits.
static HGLOBAL devmode, devnames;

static HRESULT ask(PRINTDLGEXW *dialog) {
    ZeroMemory(dialog, sizeof(*dialog));
    dialog->lStructSize = sizeof(*dialog);
    dialog->hwndOwner = shell.hwnd;
    dialog->hDevMode = devmode;
    dialog->hDevNames = devnames;
    dialog->Flags = PD_RETURNDC | PD_NOPAGENUMS | PD_NOSELECTION | PD_NOCURRENTPAGE | PD_USEDEVMODECOPIESANDCOLLATE;
    dialog->nCopies = 1;
    dialog->nStartPage = START_PAGE_GENERAL;
    return PrintDlgExW(dialog);
}

int32_t jnl_print_begin(LPCWSTR title, JNLPrinter *printer) {
    ZeroMemory(printer, sizeof(*printer));
    PRINTDLGEXW dialog;
    HRESULT hr = ask(&dialog);
    if (FAILED(hr) && (devmode || devnames)) {
        // The printer of last time may be gone.
        if (devmode) GlobalFree(devmode);
        if (devnames) GlobalFree(devnames);
        devmode = devnames = NULL;
        hr = ask(&dialog);
    }
    if (FAILED(hr)) return hr;
    devmode = dialog.hDevMode;
    devnames = dialog.hDevNames;
    HDC dc = dialog.hDC;
    if (dialog.dwResultAction != PD_RESULT_PRINT) {
        if (dc) DeleteDC(dc);
        return S_FALSE;
    }
    if (!dc) return E_FAIL;
    // A printer that writes files asks for their name here.
    DOCINFOW document = {sizeof(document)};
    document.lpszDocName = title;
    if (StartDocW(dc, &document) <= 0) {
        DWORD error = GetLastError();
        DeleteDC(dc);
        if (error == ERROR_CANCELLED || error == ERROR_PRINT_CANCELLED) return S_FALSE;
        return error ? HRESULT_FROM_WIN32(error) : E_FAIL;
    }
    double x = GetDeviceCaps(dc, LOGPIXELSX) / 25.4, y = GetDeviceCaps(dc, LOGPIXELSY) / 25.4;
    printer->dc = dc;
    printer->width = GetDeviceCaps(dc, PHYSICALWIDTH) / x;
    printer->height = GetDeviceCaps(dc, PHYSICALHEIGHT) / y;
    printer->left = GetDeviceCaps(dc, PHYSICALOFFSETX) / x;
    printer->top = GetDeviceCaps(dc, PHYSICALOFFSETY) / y;
    printer->right = max(0, printer->width - printer->left - GetDeviceCaps(dc, HORZRES) / x);
    printer->bottom = max(0, printer->height - printer->top - GetDeviceCaps(dc, VERTRES) / y);
    return S_OK;
}

int32_t jnl_print_page(void *handle, const uint8_t *rgba, int32_t width, int32_t height,
                       double left, double top, double wide, double high) {
    HDC dc = handle;
    // Printer drivers all take 24 bits, not all of them 32.
    size_t row = ((size_t)width * 3 + 3) & ~(size_t)3;
    uint8_t *pixels = malloc(row * height);
    if (!pixels) return E_OUTOFMEMORY;
    for (int32_t y = 0; y < height; y++) {
        const uint8_t *from = rgba + (size_t)y * width * 4;
        uint8_t *to = pixels + (size_t)y * row;
        for (int32_t x = 0; x < width; x++, from += 4, to += 3) {
            to[0] = from[2];
            to[1] = from[1];
            to[2] = from[0];
        }
    }
    BITMAPINFO info = {{sizeof(BITMAPINFOHEADER), width, -height, 1, 24, BI_RGB}};
    double x = GetDeviceCaps(dc, LOGPIXELSX) / 25.4, y = GetDeviceCaps(dc, LOGPIXELSY) / 25.4;
    // The drawing begins where the printer can reach the paper.
    double originX = GetDeviceCaps(dc, PHYSICALOFFSETX), originY = GetDeviceCaps(dc, PHYSICALOFFSETY);
    HRESULT hr = StartPage(dc) > 0 ? S_OK : last_error();
    if (SUCCEEDED(hr)) {
        SetStretchBltMode(dc, HALFTONE);
        SetBrushOrgEx(dc, 0, 0, NULL);
        int lines = StretchDIBits(dc, (int)floor(left * x - originX + 0.5), (int)floor(top * y - originY + 0.5),
            (int)floor(wide * x + 0.5), (int)floor(high * y + 0.5), 0, 0, width, height, pixels, &info, DIB_RGB_COLORS, SRCCOPY);
        if (lines == 0 || lines == (int)GDI_ERROR) hr = last_error();
        if (EndPage(dc) <= 0 && SUCCEEDED(hr)) hr = last_error();
    }
    free(pixels);
    return hr;
}

int32_t jnl_print_end(void *handle, int32_t complete) {
    HDC dc = handle;
    HRESULT hr = (complete ? EndDoc(dc) : AbortDoc(dc)) > 0 ? S_OK : last_error();
    DeleteDC(dc);
    return hr;
}
