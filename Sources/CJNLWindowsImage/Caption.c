#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include "Caption.h"

// GDI stops smoothing glyphs beyond a certain size and hints small ones to
// whole pixels. Drawing at four times the size and averaging avoids both, and
// GDI still links Chinese characters to Microsoft YaHei UI.
enum { SAMPLES = 4 };

int32_t jnl_text_mask(const uint16_t *text, uint32_t length, double size, int32_t emphasized,
                      uint8_t **coverage, uint32_t *width, uint32_t *height, uint32_t *ascent) {
    if (!text || !length || length > 4096 || !coverage || !width || !height || !ascent
        || !(size > 0) || size > 2000) return E_INVALIDARG;
    *coverage = NULL;
    int32_t result = E_FAIL;
    HDC dc = CreateCompatibleDC(NULL);
    if (!dc) return E_FAIL;
    LOGFONTW description = {0};
    description.lfHeight = -(LONG)lround(size * SAMPLES);
    description.lfWeight = emphasized ? FW_SEMIBOLD : FW_NORMAL;
    description.lfCharSet = DEFAULT_CHARSET;
    description.lfOutPrecision = OUT_TT_PRECIS;
    description.lfQuality = ANTIALIASED_QUALITY;
    lstrcpynW(description.lfFaceName, L"Segoe UI", LF_FACESIZE);
    HFONT font = CreateFontIndirectW(&description);
    HGDIOBJ previousFont = font ? SelectObject(dc, font) : NULL;
    HBITMAP bitmap = NULL;
    HGDIOBJ previousBitmap = NULL;
    SIZE extent;
    TEXTMETRICW metrics;
    if (!previousFont || !GetTextExtentPoint32W(dc, (LPCWSTR)text, (int)length, &extent)
        || !GetTextMetricsW(dc, &metrics) || extent.cx <= 0) goto done;

    uint32_t w = (uint32_t)(extent.cx + SAMPLES - 1) / SAMPLES;
    uint32_t above = (uint32_t)(metrics.tmAscent + SAMPLES - 1) / SAMPLES;
    uint32_t below = (uint32_t)(metrics.tmDescent + SAMPLES - 1) / SAMPLES;
    uint32_t h = above + below;
    if (!w || !h || w > 32768 || h > 8192) { result = E_INVALIDARG; goto done; }

    BITMAPINFO info = {0};
    info.bmiHeader.biSize = sizeof(info.bmiHeader);
    info.bmiHeader.biWidth = (LONG)(w * SAMPLES);
    info.bmiHeader.biHeight = -(LONG)(h * SAMPLES);
    info.bmiHeader.biPlanes = 1;
    info.bmiHeader.biBitCount = 32;
    info.bmiHeader.biCompression = BI_RGB;
    uint8_t *pixels = NULL;
    bitmap = CreateDIBSection(dc, &info, DIB_RGB_COLORS, (void **)&pixels, NULL, 0);
    if (!bitmap || !pixels) { result = E_OUTOFMEMORY; goto done; }
    previousBitmap = SelectObject(dc, bitmap);
    if (!previousBitmap) goto done;
    size_t stride = (size_t)w * SAMPLES * 4;
    memset(pixels, 0, stride * h * SAMPLES);
    SetBkMode(dc, TRANSPARENT);
    SetTextColor(dc, RGB(255, 255, 255));
    if (!TextOutW(dc, 0, (int)(above * SAMPLES) - metrics.tmAscent, (LPCWSTR)text, (int)length)) goto done;
    GdiFlush();

    uint8_t *output = malloc((size_t)w * h);
    if (!output) { result = E_OUTOFMEMORY; goto done; }
    for (uint32_t y = 0; y < h; y++) {
        for (uint32_t x = 0; x < w; x++) {
            uint32_t sum = 0;
            for (uint32_t j = 0; j < SAMPLES; j++) {
                const uint8_t *row = pixels + ((size_t)y * SAMPLES + j) * stride + (size_t)x * SAMPLES * 4;
                for (uint32_t i = 0; i < SAMPLES; i++) sum += row[i * 4 + 1];
            }
            output[(size_t)y * w + x] = (uint8_t)((sum + SAMPLES * SAMPLES / 2) / (SAMPLES * SAMPLES));
        }
    }
    *coverage = output;
    *width = w;
    *height = h;
    *ascent = above;
    result = S_OK;

done:
    if (previousBitmap) SelectObject(dc, previousBitmap);
    if (bitmap) DeleteObject(bitmap);
    if (previousFont) SelectObject(dc, previousFont);
    if (font) DeleteObject(font);
    DeleteDC(dc);
    return result;
}

void jnl_text_free(uint8_t *coverage) { free(coverage); }
