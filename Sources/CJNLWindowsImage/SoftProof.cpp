#include "WIC.hpp"
#include "CJNLWindowsImage.h"

#include <lcms2.h>
#include <algorithm>
#include <cstdint>
#include <cstdlib>
#include <vector>

extern "C" int32_t jnl_lcms_softproof_rgba8(
    const uint8_t *src, uint8_t *dst, uint8_t *mask, size_t pixels,
    const uint8_t *profile, size_t profileLength,
    const uint8_t *inputProfile, size_t inputProfileLength, int32_t intent) {
    if (!src || !dst || !profile || profileLength == 0 || !inputProfile || inputProfileLength == 0 ||
        pixels > UINT32_MAX / 4 || profileLength > UINT32_MAX || inputProfileLength > UINT32_MAX ||
        intent < 0 || intent > 3) {
        return -1;
    }
    cmsContext context = cmsCreateContext(nullptr, nullptr);
    if (!context) return -2;
    cmsHPROFILE input = cmsOpenProfileFromMemTHR(context, inputProfile, static_cast<cmsUInt32Number>(inputProfileLength));
    cmsHPROFILE output = cmsOpenProfileFromMemTHR(context, inputProfile, static_cast<cmsUInt32Number>(inputProfileLength));
    cmsHPROFILE proof = cmsOpenProfileFromMemTHR(context, profile, static_cast<cmsUInt32Number>(profileLength));
    if (!input || !output || !proof) {
        if (proof) cmsCloseProfile(proof);
        if (output) cmsCloseProfile(output);
        if (input) cmsCloseProfile(input);
        cmsDeleteContext(context);
        return -2;
    }
    const cmsUInt32Number flags = cmsFLAGS_SOFTPROOFING;
    const cmsUInt32Number displayIntent =
        intent == INTENT_ABSOLUTE_COLORIMETRIC ? INTENT_ABSOLUTE_COLORIMETRIC : INTENT_RELATIVE_COLORIMETRIC;
    cmsHTRANSFORM transform = cmsCreateProofingTransformTHR(
        context, input, TYPE_RGB_8, output, TYPE_RGB_8, proof,
        static_cast<cmsUInt32Number>(intent), displayIntent, flags);
    cmsHTRANSFORM gamut = nullptr;
    if (mask) {
        const cmsUInt16Number alarm[cmsMAXCHANNELS] = {65535, 0, 65535, 0};
        cmsSetAlarmCodesTHR(context, alarm);
        gamut = cmsCreateProofingTransformTHR(
            context, input, TYPE_RGB_8, output, TYPE_RGB_8, proof,
            static_cast<cmsUInt32Number>(intent), displayIntent,
            flags | cmsFLAGS_GAMUTCHECK);
    }
    if (!transform || (mask && !gamut)) {
        if (gamut) cmsDeleteTransform(gamut);
        if (transform) cmsDeleteTransform(transform);
        cmsCloseProfile(proof); cmsCloseProfile(output); cmsCloseProfile(input);
        cmsDeleteContext(context);
        return -3;
    }
    int32_t status = 0;
    try {
        std::vector<uint8_t> rgb(pixels * 3), converted(pixels * 3);
        for (size_t i = 0; i < pixels; ++i) {
            rgb[i * 3] = src[i * 4]; rgb[i * 3 + 1] = src[i * 4 + 1]; rgb[i * 3 + 2] = src[i * 4 + 2];
        }
        cmsDoTransform(transform, rgb.data(), converted.data(), static_cast<cmsUInt32Number>(pixels));
        std::vector<uint8_t> gamutRGB;
        if (mask) {
            gamutRGB.resize(pixels * 3);
            cmsDoTransform(gamut, rgb.data(), gamutRGB.data(), static_cast<cmsUInt32Number>(pixels));
        }
        cmsContext altContext = nullptr;
        cmsHPROFILE altInput = nullptr, altOutput = nullptr, altProof = nullptr;
        cmsHTRANSFORM altGamut = nullptr;
        auto cleanupAlt = [&]() {
            if (altGamut) cmsDeleteTransform(altGamut);
            if (altProof) cmsCloseProfile(altProof);
            if (altOutput) cmsCloseProfile(altOutput);
            if (altInput) cmsCloseProfile(altInput);
            if (altContext) cmsDeleteContext(altContext);
        };
        for (size_t i = 0; i < pixels; ++i) {
            const uint8_t r = converted[i * 3], g = converted[i * 3 + 1], b = converted[i * 3 + 2];
            dst[i * 4] = r; dst[i * 4 + 1] = g;
            dst[i * 4 + 2] = b; dst[i * 4 + 3] = src[i * 4 + 3];
            if (mask) {
                if (gamutRGB[i * 3] == 255 && gamutRGB[i * 3 + 1] == 0 && gamutRGB[i * 3 + 2] == 255) {
                    if (r == 255 && g == 0 && b == 255) {
                        if (!altGamut) {
                            altContext = cmsCreateContext(nullptr, nullptr);
                            if (altContext) {
                                const cmsUInt16Number altAlarm[cmsMAXCHANNELS] = {0, 65535, 0, 0};
                                cmsSetAlarmCodesTHR(altContext, altAlarm);
                                altInput = cmsOpenProfileFromMemTHR(altContext, inputProfile, static_cast<cmsUInt32Number>(inputProfileLength));
                                altOutput = cmsOpenProfileFromMemTHR(altContext, inputProfile, static_cast<cmsUInt32Number>(inputProfileLength));
                                altProof = cmsOpenProfileFromMemTHR(altContext, profile, static_cast<cmsUInt32Number>(profileLength));
                                if (altInput && altOutput && altProof) {
                                    altGamut = cmsCreateProofingTransformTHR(
                                        altContext, altInput, TYPE_RGB_8, altOutput, TYPE_RGB_8, altProof,
                                        static_cast<cmsUInt32Number>(intent), displayIntent,
                                        flags | cmsFLAGS_GAMUTCHECK);
                                }
                            }
                        }
                        if (altGamut) {
                            uint8_t check[3] = {0, 0, 0};
                            cmsDoTransform(altGamut, &rgb[i * 3], check, 1);
                            mask[i] = (check[0] == 0 && check[1] == 255 && check[2] == 0) ? 1 : 0;
                        } else {
                            mask[i] = 1;
                        }
                    } else {
                        mask[i] = 1;
                    }
                } else {
                    mask[i] = 0;
                }
            }
        }
        cleanupAlt();
    } catch (...) {
        status = -4;
    }
    if (gamut) cmsDeleteTransform(gamut);
    cmsDeleteTransform(transform);
    cmsCloseProfile(proof); cmsCloseProfile(output); cmsCloseProfile(input);
    cmsDeleteContext(context);
    return status;
}
