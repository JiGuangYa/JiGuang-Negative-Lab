#include "WIC.hpp"
#include "CJNLWindowsImage.h"

#include <lcms2.h>
#include <algorithm>
#include <cstdlib>
#include <vector>

extern "C" int32_t jnl_lcms_softproof_rgba8(
    const uint8_t *src, uint8_t *dst, uint8_t *mask, size_t pixels,
    const uint8_t *profile, size_t profileLength,
    const uint8_t *inputProfile, size_t inputProfileLength, int32_t intent) {
    if (!src || !dst || !profile || profileLength == 0 || !inputProfile || inputProfileLength == 0 || pixels > SIZE_MAX / 4) {
        return -1;
    }
    cmsHPROFILE input = cmsOpenProfileFromMem(inputProfile, static_cast<cmsUInt32Number>(inputProfileLength));
    cmsHPROFILE output = cmsCreate_sRGBProfile();
    cmsHPROFILE proof = cmsOpenProfileFromMem(profile, static_cast<cmsUInt32Number>(profileLength));
    if (!input || !output || !proof || intent < 0 || intent > 3) {
        if (proof) cmsCloseProfile(proof);
        if (output) cmsCloseProfile(output);
        if (input) cmsCloseProfile(input);
        return -2;
    }
    const cmsUInt32Number flags = cmsFLAGS_SOFTPROOFING;
    cmsHTRANSFORM transform = cmsCreateProofingTransform(
        input, TYPE_RGB_8, output, TYPE_RGB_8, proof,
        static_cast<cmsUInt32Number>(intent), static_cast<cmsUInt32Number>(intent), flags);
    cmsHTRANSFORM gamut = nullptr;
    if (mask) {
        // The alarm colour is deliberately impossible to confuse with a
        // normal RGB result. It is used only for the one-byte warning mask.
        const cmsUInt16Number alarm[cmsMAXCHANNELS] = {65535, 0, 65535, 65535, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0};
        cmsSetAlarmCodes(alarm);
        gamut = cmsCreateProofingTransform(
            input, TYPE_RGB_8, output, TYPE_RGB_8, proof,
            static_cast<cmsUInt32Number>(intent), static_cast<cmsUInt32Number>(intent),
            flags | cmsFLAGS_GAMUTCHECK);
    }
    if (!transform || (mask && !gamut)) {
        if (gamut) cmsDeleteTransform(gamut);
        if (transform) cmsDeleteTransform(transform);
        cmsCloseProfile(proof); cmsCloseProfile(output); cmsCloseProfile(input);
        return -3;
    }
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
    for (size_t i = 0; i < pixels; ++i) {
        dst[i * 4] = converted[i * 3]; dst[i * 4 + 1] = converted[i * 3 + 1];
        dst[i * 4 + 2] = converted[i * 3 + 2]; dst[i * 4 + 3] = src[i * 4 + 3];
        if (mask) mask[i] = gamutRGB[i * 3] == 255 && gamutRGB[i * 3 + 1] == 0 && gamutRGB[i * 3 + 2] == 255;
    }
    if (gamut) cmsDeleteTransform(gamut);
    cmsDeleteTransform(transform);
    cmsCloseProfile(proof); cmsCloseProfile(output); cmsCloseProfile(input);
    return 0;
}
