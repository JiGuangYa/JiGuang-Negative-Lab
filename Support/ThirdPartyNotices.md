# Third-party notices

## Adobe Digital Negative (DNG)

**This product includes DNG technology under license by Adobe.**

The shared LinearRaw writer implements the [published DNG specification](https://helpx.adobe.com/camera-raw/desktop/dng-and-file-formats/digital-negative.html#dng-specification-patent-license).
No Adobe SDK or converter is included.

## Application icon

Since 0.17.0 the application icon (`Support/AppIcon.icon`, a layered Icon
Composer document) is original JNL artwork; earlier releases used the MIT
licensed Bootstrap Icons `film` glyph, which is no longer included.

## AVIF encoder

The optional AVIF export path statically links **libavif 1.2.1** and
**libaom 3.9.1**. Both source archives are pinned in `Vendor/AVIF` and are
built without a dynamic codec or operating-system Store component.

| Source | Revision | SHA-256 | Licence notice |
|---|---|---|---|
| [libavif](https://github.com/AOMediaCodec/libavif/tree/v1.2.1) | v1.2.1 | `9c859c7c12ccb0f407511bfe303e6a7247f5f6738f54852662c6df8048daddf4` | `Support/AVIF-Licenses/libavif-LICENSE.txt` |
| [libaom](https://aomedia.googlesource.com/aom/+/refs/tags/v3.9.1) | v3.9.1 | `1e86d8a5ab7b901e94bab535808964ad430bb4b3b916e2a1c49a3afabfa22dfd` | `Support/AVIF-Licenses/libaom-LICENSE.txt` and `libaom-PATENTS.txt` |
| Committed macOS arm64 `libavif.a` | generated from the rows above | `9d5c3bbca041e424769f540e121954b67d383025f092c8537848b979aa0b4104` | `Vendor/AVIF/macos-arm64/libavif.a` |

The compiled source graph also includes the BSD libyuv conversion routines,
fastfeat (BSD-3-Clause), vector (MIT) and x86inc (MIT-style) files. Their
complete notices are in `Support/AVIF-Licenses`. The notice files are copied
from the pinned source trees, except the libyuv notice which reproduces the
BSD-style notice carried in each bundled libyuv source header. The AOM patent
licence is reproduced verbatim and is included with every package that carries
the static encoder. AV1 patent clearance beyond that licence is not inferred.

## simple-inversion

JNL's density-domain normalization and exponential paper curve are adapted from `simple-inversion`.

Source: https://github.com/amoslu-photo/simple-inversion (reference revision `40979806b88ff942f07c38655265e104a1af82ad`)

MIT License

Copyright (c) 2025 amoslu-photo

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.

## LightCraft

How a crop is held inside a turned scan while one of its corners is dragged
(`ScanCanvas.dragged` in `Sources/JNLCore/ScanLevel.swift`) follows
`crates/geom/src/crop_drag.rs` of LightCraft. The code is JNL's own.

Source: https://github.com/storytold/lightcraft (reference revision `4621ebe`),
MIT OR Apache-2.0, used under the MIT License.

MIT License

Copyright (c) 2026 ArtCraft Team and the LightCraft contributors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.

## Render test images

The parity diagnostic uses two 960-pixel Wikimedia Commons previews under
[CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/). The local cache is
excluded from distribution. The pins below refer to decoded pixel data because
the service can change PNG metadata when it regenerates a preview.
See `Tests/Fixtures/manifest.json` and `scripts/png-pixel-digest.py`.

| Image | Creator | Source revision | Preview pixel SHA-256 |
|---|---|---|---|
| Kodak Ektar 100 Grain Scan 04 | Wiley.andrew.r | [1119587591](https://commons.wikimedia.org/w/index.php?title=File:KodakEktar100GrainScan04.tif&oldid=1119587591) | `a130e815fe5aae055c2df2b34b4f13866a674c42f7ac97b84571cd9652ad53ae` |
| DirtPath ColorChecker | Alexander Scholten / Poly Haven | [1165967962](https://commons.wikimedia.org/w/index.php?title=File:DirtPath_colorChecker_source_RAW-Export.png&oldid=1165967962) | `dd7cd8abce7ea9ee0924ca2d69af2ab3d93b2c87b359a7735cd7af74b99fa8f3` |
## Windows

- [Microsoft.Web.WebView2 1.0.3650.58](https://www.nuget.org/packages/Microsoft.Web.WebView2/1.0.3650.58)
  (BSD-3-Clause, Win32 headers and x64 static loader). NuGet SHA-256
  `911a472128c82ac8baa0c486c23342cc9dd6e7dc50d754e676726642ca065c60`.
  See `Vendor/WebView2/LICENSE.txt` or the bundled `WebView2-LICENSE.txt`.
  Microsoft distributes the Evergreen Runtime separately.
- [Inno Setup 6.4.3](https://github.com/jrsoftware/issrc/releases/tag/is-6_4_3)
  ([Inno Setup License](https://github.com/jrsoftware/issrc/blob/is-6_4_3/license.txt)),
  installer compiler SHA-256
  `f3c42116542c4cc57263c5ba6c4feabfc49fe771f2f98a79d2f7628b8762723b`.
- Windows UI build tools only. [Node.js 23.11.1](https://nodejs.org/dist/v23.11.1/)
  (MIT and included notices), win-x64 zip SHA-256
  `d22640060e1911efaede4ecc5820f94b613bc196868289cd34f56d46e4709b71`.
  [pnpm 10.15.1](https://www.npmjs.com/package/pnpm/v/10.15.1) (MIT), npm tarball SHA-256
  `8c53af02ae3ec1fb0ae75377f8d4d6217c2d7cbe6f03c16350cabf7493de6eff`.
- [Swift 6.3.2](https://www.swift.org/install/windows/) (Apache 2.0 with Runtime
  Library Exception), Windows x64 toolchain installer SHA-256
  `f5158308a937c0e9cbaa538993f7c2e46bd77ce56f271659f7a0629e6037092e`.
- [Microsoft WebView2 Evergreen bootstrapper](https://developer.microsoft.com/microsoft-edge/webview2/)
  1.3.329.19 (Microsoft Software License Terms, CI and installer prerequisite), SHA-256
  `8d44f412d5e751fa5b8c894c4454897f575a9be2872d6a50a50df41bf9639309`.

### Windows runtime files

The Swift 6.3.2 x64 toolchain above supplies Swift, Foundation, Dispatch and
BlocksRuntime (Apache-2.0 WITH Swift-exception). The [Swift licence](https://github.com/swiftlang/swift/blob/swift-6.3.2-RELEASE/LICENSE.txt)
is included as `Swift-LICENSE.txt` (SHA-256
`770af8291f708538d8ff885a0bbc4e045cd700531741c4f99528d435c14d7f55`).
Foundation ICU 76.1 uses [Unicode License v3 and included notices](https://github.com/unicode-org/icu/blob/release-76-1/LICENSE)
in `ICU-LICENSE.txt` (SHA-256
`01edac20612b1e590c1c1cfb02b7218c6adc7b0a944eda7a1e03aeee10725aed`).
The same toolchain includes the Microsoft Visual C++ 2022 x64 redistributable
14.42.34433.0 (Microsoft Visual Studio 2022 redistributable licence terms).
The package includes the SHA-256 of each runtime DLL in `Runtime.sha256`.

## Windows Studio UI

Fluent UI System Icons © Microsoft Corporation (MIT). React and React DOM © Meta Platforms, Inc. and affiliates (MIT). The table includes development tools, optional platform binaries and transitive dependencies. Checksums are npm registry tarball integrity values verified against `ui/pnpm-lock.yaml`.

MIT License

Copyright (c) Meta Platforms, Inc. and affiliates
Copyright (c) Microsoft Corporation

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.


| npm component | Version | License | Integrity |
|---|---|---|---|
| @asamuzakjp/css-color | 3.2.0 | MIT | `sha512-K1A6z8tS3XsmCMM86xoWdn7Fkdn9m6RSVtocUrJYIwZnFVkng/PvkEoWtOWmP+Scc6saYWHWZYbndEEXxl24jw==` |
| @axe-core/playwright | 4.10.2 | MPL-2.0 | `sha512-6/b5BJjG6hDaRNtgzLIfKr5DfwyiLHO4+ByTLB0cJgWSM8Ll7KqtdblIS6bEkwSF642/Ex91vNqIl3GLXGlceg==` |
| @babel/code-frame | 7.29.20 | MIT | `sha512-ftjFDL2cqMzvvK/x59SijatQjZM4E3T3bPdE7SyLerjEKvoVwQ6KZHGNqadPM75GWCIWNf6oH5HhF+0zP1bVIA==` |
| @babel/helper-validator-identifier | 7.29.20 | MIT | `sha512-k1kpe/n+l8pQW3pgxjRZQbnesfk1DSQpVV7pQ98VEe0EtK4LD79cFg576z6epzA/5WsKv5Gm866TD2tkH2+kvA==` |
| @babel/runtime | 7.29.20 | MIT | `sha512-Q7uQeXR2XfuvErVZpkPQR71QDIuQ7jNCDgERD8JWLWyREcNj3MGHnt8DMstJPlCnwx5SwNcDsg7ZB/5GqcW+LQ==` |
| @csstools/color-helpers | 5.1.0 | MIT-0 | `sha512-S11EXWJyy0Mz5SYvRmY8nJYTFFd1LCNV+7cXyAgQtOOuzb4EsgfqDufL+9esx72/eLhsRdGZwaldu/h+E4t4BA==` |
| @csstools/css-calc | 2.1.4 | MIT | `sha512-3N8oaj+0juUw/1H3YwmDDJXCgTB1gKU6Hc/bB502u9zR0q2vd786XJH9QfrKIEgFlZmhZiq6epXl4rHqhzsIgQ==` |
| @csstools/css-color-parser | 3.1.0 | MIT | `sha512-nbtKwh3a6xNVIp/VRuXV64yTKnb1IjTAEEh3irzS+HkKjAOYLTGNb9pmVNntZ8iVBHcWDA2Dof0QtPgFI1BaTA==` |
| @csstools/css-parser-algorithms | 3.0.5 | MIT | `sha512-DaDeUkXZKjdGhgYaHNJTV9pV7Y9B3b644jCLs9Upc3VeNGg6LWARAT6O+Q+/COo+2gg/bM5rhpMAtf70WqfBdQ==` |
| @csstools/css-tokenizer | 3.0.4 | MIT | `sha512-Vd/9EVDiu6PPJt9yAh6roZP6El1xHrdvIVGjyBsHR0RYwNHgL7FJPyIIW4fANJNG6FtyZfvlRPpFI4ZM/lubvw==` |
| @emotion/hash | 0.9.2 | MIT | `sha512-MyqliTZGuOm3+5ZRSaaBGP3USLw6+EGykkwZns2EPC5g8jJ4z9OrdZY9apkl3+UP9+sdz76YYkwCKP5gh8iY3g==` |
| @esbuild/aix-ppc64 | 0.25.12 | MIT | `sha512-Hhmwd6CInZ3dwpuGTF8fJG6yoWmsToE+vYgD4nytZVxcu1ulHpUQRAB1UJ8+N1Am3Mz4+xOByoQoSZf4D+CpkA==` |
| @esbuild/android-arm64 | 0.25.12 | MIT | `sha512-6AAmLG7zwD1Z159jCKPvAxZd4y/VTO0VkprYy+3N2FtJ8+BQWFXU+OxARIwA46c5tdD9SsKGZ/1ocqBS/gAKHg==` |
| @esbuild/android-arm | 0.25.12 | MIT | `sha512-VJ+sKvNA/GE7Ccacc9Cha7bpS8nyzVv0jdVgwNDaR4gDMC/2TTRc33Ip8qrNYUcpkOHUT5OZ0bUcNNVZQ9RLlg==` |
| @esbuild/android-x64 | 0.25.12 | MIT | `sha512-5jbb+2hhDHx5phYR2By8GTWEzn6I9UqR11Kwf22iKbNpYrsmRB18aX/9ivc5cabcUiAT/wM+YIZ6SG9QO6a8kg==` |
| @esbuild/darwin-arm64 | 0.25.12 | MIT | `sha512-N3zl+lxHCifgIlcMUP5016ESkeQjLj/959RxxNYIthIg+CQHInujFuXeWbWMgnTo4cp5XVHqFPmpyu9J65C1Yg==` |
| @esbuild/darwin-x64 | 0.25.12 | MIT | `sha512-HQ9ka4Kx21qHXwtlTUVbKJOAnmG1ipXhdWTmNXiPzPfWKpXqASVcWdnf2bnL73wgjNrFXAa3yYvBSd9pzfEIpA==` |
| @esbuild/freebsd-arm64 | 0.25.12 | MIT | `sha512-gA0Bx759+7Jve03K1S0vkOu5Lg/85dou3EseOGUes8flVOGxbhDDh/iZaoek11Y8mtyKPGF3vP8XhnkDEAmzeg==` |
| @esbuild/freebsd-x64 | 0.25.12 | MIT | `sha512-TGbO26Yw2xsHzxtbVFGEXBFH0FRAP7gtcPE7P5yP7wGy7cXK2oO7RyOhL5NLiqTlBh47XhmIUXuGciXEqYFfBQ==` |
| @esbuild/linux-arm64 | 0.25.12 | MIT | `sha512-8bwX7a8FghIgrupcxb4aUmYDLp8pX06rGh5HqDT7bB+8Rdells6mHvrFHHW2JAOPZUbnjUpKTLg6ECyzvas2AQ==` |
| @esbuild/linux-arm | 0.25.12 | MIT | `sha512-lPDGyC1JPDou8kGcywY0YILzWlhhnRjdof3UlcoqYmS9El818LLfJJc3PXXgZHrHCAKs/Z2SeZtDJr5MrkxtOw==` |
| @esbuild/linux-ia32 | 0.25.12 | MIT | `sha512-0y9KrdVnbMM2/vG8KfU0byhUN+EFCny9+8g202gYqSSVMonbsCfLjUO+rCci7pM0WBEtz+oK/PIwHkzxkyharA==` |
| @esbuild/linux-loong64 | 0.25.12 | MIT | `sha512-h///Lr5a9rib/v1GGqXVGzjL4TMvVTv+s1DPoxQdz7l/AYv6LDSxdIwzxkrPW438oUXiDtwM10o9PmwS/6Z0Ng==` |
| @esbuild/linux-mips64el | 0.25.12 | MIT | `sha512-iyRrM1Pzy9GFMDLsXn1iHUm18nhKnNMWscjmp4+hpafcZjrr2WbT//d20xaGljXDBYHqRcl8HnxbX6uaA/eGVw==` |
| @esbuild/linux-ppc64 | 0.25.12 | MIT | `sha512-9meM/lRXxMi5PSUqEXRCtVjEZBGwB7P/D4yT8UG/mwIdze2aV4Vo6U5gD3+RsoHXKkHCfSxZKzmDssVlRj1QQA==` |
| @esbuild/linux-riscv64 | 0.25.12 | MIT | `sha512-Zr7KR4hgKUpWAwb1f3o5ygT04MzqVrGEGXGLnj15YQDJErYu/BGg+wmFlIDOdJp0PmB0lLvxFIOXZgFRrdjR0w==` |
| @esbuild/linux-s390x | 0.25.12 | MIT | `sha512-MsKncOcgTNvdtiISc/jZs/Zf8d0cl/t3gYWX8J9ubBnVOwlk65UIEEvgBORTiljloIWnBzLs4qhzPkJcitIzIg==` |
| @esbuild/linux-x64 | 0.25.12 | MIT | `sha512-uqZMTLr/zR/ed4jIGnwSLkaHmPjOjJvnm6TVVitAa08SLS9Z0VM8wIRx7gWbJB5/J54YuIMInDquWyYvQLZkgw==` |
| @esbuild/netbsd-arm64 | 0.25.12 | MIT | `sha512-xXwcTq4GhRM7J9A8Gv5boanHhRa/Q9KLVmcyXHCTaM4wKfIpWkdXiMog/KsnxzJ0A1+nD+zoecuzqPmCRyBGjg==` |
| @esbuild/netbsd-x64 | 0.25.12 | MIT | `sha512-Ld5pTlzPy3YwGec4OuHh1aCVCRvOXdH8DgRjfDy/oumVovmuSzWfnSJg+VtakB9Cm0gxNO9BzWkj6mtO1FMXkQ==` |
| @esbuild/openbsd-arm64 | 0.25.12 | MIT | `sha512-fF96T6KsBo/pkQI950FARU9apGNTSlZGsv1jZBAlcLL1MLjLNIWPBkj5NlSz8aAzYKg+eNqknrUJ24QBybeR5A==` |
| @esbuild/openbsd-x64 | 0.25.12 | MIT | `sha512-MZyXUkZHjQxUvzK7rN8DJ3SRmrVrke8ZyRusHlP+kuwqTcfWLyqMOE3sScPPyeIXN/mDJIfGXvcMqCgYKekoQw==` |
| @esbuild/openharmony-arm64 | 0.25.12 | MIT | `sha512-rm0YWsqUSRrjncSXGA7Zv78Nbnw4XL6/dzr20cyrQf7ZmRcsovpcRBdhD43Nuk3y7XIoW2OxMVvwuRvk9XdASg==` |
| @esbuild/sunos-x64 | 0.25.12 | MIT | `sha512-3wGSCDyuTHQUzt0nV7bocDy72r2lI33QL3gkDNGkod22EsYl04sMf0qLb8luNKTOmgF/eDEDP5BFNwoBKH441w==` |
| @esbuild/win32-arm64 | 0.25.12 | MIT | `sha512-rMmLrur64A7+DKlnSuwqUdRKyd3UE7oPJZmnljqEptesKM8wx9J8gx5u0+9Pq0fQQW8vqeKebwNXdfOyP+8Bsg==` |
| @esbuild/win32-ia32 | 0.25.12 | MIT | `sha512-HkqnmmBoCbCwxUKKNPBixiWDGCpQGVsrQfJoVGYLPT41XWF8lHuE5N6WhVia2n4o5QK5M4tYr21827fNhi4byQ==` |
| @esbuild/win32-x64 | 0.25.12 | MIT | `sha512-alJC0uCZpTFrSL0CCDjcgleBXPnCrEAhTBILpeAp7M/OFgoqtAetfBzX0xM00MUsVVPpVjlPuMbREqnZCXaTnA==` |
| @fluentui/react-icons | 2.0.348 | MIT | `sha512-mSjR0jEWXXf9yp3pqFQ45ArCF8LiQlufOW06orZ2mZ4WS3qg+P/+P6tfYeP2MCy/NPN6LAwVoHAqziycN35GRw==` |
| @griffel/core | 1.21.4 | MIT | `sha512-Pt6tjaBCOYYC76L7U5yl3r+UqOGXEbeskvYuqUsUzaVQR2ueoMErA2+bRjvVPFr8NvvhPVU+QNBqd9Deg5st2A==` |
| @griffel/react | 1.7.8 | MIT | `sha512-kTegyzZoRqpRNUQ8Fd6QWLC8MUqSyO+/GDC/ffbEG8Y6JDole98rBrOVA/NN9PDD61/ktsd2UqtsTNwtAG6q3w==` |
| @griffel/style-types | 1.4.3 | MIT | `sha512-sFxMK19oFUPQSmyCKT1Pvj5Nu/ODvhMczqhGjVAoksDTXUj1za40WA0CXqV3o+xxKWPec+K/rbS78jJLmomsQA==` |
| @jridgewell/sourcemap-codec | 1.6.0 | MIT | `sha512-T7jf+5zgsZHwNJ4lvQ7/aezbyk0nNX+zJVWpmHA7VYsEx7a7qr5Rg5IbtJFqkgze5Y2sruq1RUY8Q837Od7iFw==` |
| @playwright/test | 1.56.1 | Apache-2.0 | `sha512-vSMYtL/zOcFpvJCW71Q/OEGQb7KYBPAdKh35WNSkaZA75JlAO8ED8UN6GUNTm3drWomcbcqRPFqQbLae8yBTdg==` |
| @rollup/rollup-android-arm-eabi | 4.71.1 | MIT | `sha512-fjrqCsxCK3mDnavo+hryrEbNpQFq2OzxPdYRPbJMnZ6462VKyv2Y+z8fWh/CZq+ET/vFmluDCRn8qkxt3ZpPUQ==` |
| @rollup/rollup-android-arm64 | 4.71.1 | MIT | `sha512-iKhyIycmVFTY0brmT7Ht/LzO4yUQQdKowWI7CXpjGXX4RmD7NpifO158LbEneDuOKVnjXCxbBahuNV/CG+oAdg==` |
| @rollup/rollup-android-x64 | 4.71.1 | MIT | `sha512-73+KsBIRg5Q7C8G88LV4kyj5ZNKBa7iUim2/GwcsH3rCUIlDQSORU9DfPvjx2NZhVB1fQBoTxrVOUigS3jcjiQ==` |
| @rollup/rollup-darwin-arm64 | 4.71.1 | MIT | `sha512-FHyAoBKingANmbD/b0Wjq9MxK4oy3x2j/0ewMthgyG06A44gb7h+BZIVw34hmSvlJdmjxYUWgHfqYSSzw6fqRQ==` |
| @rollup/rollup-darwin-x64 | 4.71.1 | MIT | `sha512-wliuy7lnWh/x108qibnsa/5uRLKSFUhglV9AKMl8yHCzTpINbj95QjfJXSzsWhrTQQj8mA82lBRukQazRxv3mA==` |
| @rollup/rollup-freebsd-arm64 | 4.71.1 | MIT | `sha512-/xJZcBAzP+H60LJ4OjZDvsGUoPsDvGgLsabetXTxyiE7uyPSFEM58A0wCQVIWCBL3093xqQ3WQ+m0tVl4PvdrA==` |
| @rollup/rollup-freebsd-x64 | 4.71.1 | MIT | `sha512-NteDe2ZJQTNr9zGYnHn/RleLshjjlMp0/aaz9T7PTAl3KnDRx42iSXWqRZrDwJds05y9W3XnaqDii8sox/GAVQ==` |
| @rollup/rollup-linux-arm-gnueabihf | 4.71.1 | MIT | `sha512-b3Ac6ceH7MONNLygO0hFACEfm+t4hfquu3Qo9i+Bq34l0Gg1zffBdcut639wx4UhISLnzr+wAN3BmmsWSJcYXw==` |
| @rollup/rollup-linux-arm-musleabihf | 4.71.1 | MIT | `sha512-ehe7bdOI3lF+t0A1MBfKmfJeB1MsA/+iu7NIGwijFRxfXHD018sfnpTSczhlejfeD5gor40jmgxveBdoaXxL4w==` |
| @rollup/rollup-linux-arm64-gnu | 4.71.1 | MIT | `sha512-6Iwen4xKerrzWHUwwyxIERx8YiPce3KXD0buLNrhyx+ErEFBXS7B/c3sMA5q6C2LBy+Qh3G7SgN7wbWgN5QiOQ==` |
| @rollup/rollup-linux-arm64-musl | 4.71.1 | MIT | `sha512-NA+pAfbiFwYlME7qE/BHKWht7/y3wCxpkwSmiJ5OW2+Ofux2hY0smWbSye42Dby8CggXHIDzghUfcI3cvjtSbg==` |
| @rollup/rollup-linux-loong64-gnu | 4.71.1 | MIT | `sha512-uJxkfNn9TprNzxdvn1E/0oaYzpAkeu9EfIGK6wsAiZj13Xc0neV3/pyBfGkXfF/Ay+le7qBjfhSMVk/V15X9Xw==` |
| @rollup/rollup-linux-loong64-musl | 4.71.1 | MIT | `sha512-Tzs+MKtKCwKcHLw1Sd3iRJxK3Lb2dqjbkhA2BPvTjph/UvRBhUwqOjo3hzLxT7j2gh87f1G72JGP0kD6x4KH6w==` |
| @rollup/rollup-linux-ppc64-gnu | 4.71.1 | MIT | `sha512-b8RrQWKF917qd6tiViqEiIJcEEKHKEoHhaErAwgCdyifYRmAZLG/FWyYGyTas0h6Q1lrU1OuSXqQLL1AzY544g==` |
| @rollup/rollup-linux-ppc64-musl | 4.71.1 | MIT | `sha512-VVndaQZhb1ZSOuh/GeHqyRVJJ+ThYkLfY+drKgOuN6cMo1HTBcbLp5o5QiOXcIA87OpcHqqSLJjhOwKXaDSPVw==` |
| @rollup/rollup-linux-riscv64-gnu | 4.71.1 | MIT | `sha512-LehnrnI6x2L3afZPZltECU5TBDLR8SDqJ9HcgC2C9dsdDUZsaQUhcMiihSt0c13NLSmhStgA7ENT/jn1nMG8Kw==` |
| @rollup/rollup-linux-riscv64-musl | 4.71.1 | MIT | `sha512-20fj2AMKQkY20lD4aS12UndiHHAoruJLRPzeGWAOjXWC7OAMNpXkC3Q1bX9vc2KaoHY7z9URHY0lahp5PEGBTg==` |
| @rollup/rollup-linux-s390x-gnu | 4.71.1 | MIT | `sha512-HyuWTKxamkXkIsl3tubGd+lrxr3popiJ3v96hYBCHLPTbwGymjVD4d/TC5I6K61R9nxX74L92heFu0lub0s6uA==` |
| @rollup/rollup-linux-x64-gnu | 4.71.1 | MIT | `sha512-fY3Xg/5OXMbBVGsVkXfHE5qrVeKOFX02+VXhrU0mYXO2583c4cXYaXYpFLuhNFmuXt2xjff074Vwptb3SrojVg==` |
| @rollup/rollup-linux-x64-musl | 4.71.1 | MIT | `sha512-XnU6zgMUGg/Wz17ByU7nvBv2ZZ+ckf4dbjlNHf6VoQGOq/B3/w27KOCE9tAHNdnmV79YnfNpxQc1f8bq34k3Ow==` |
| @rollup/rollup-openbsd-x64 | 4.71.1 | MIT | `sha512-zXNu7ZFZpjvGblDH2urAm9Ued6wgY7lULgJ6iQQXljIuT96MkR7aouORtKhq873VWoNwzEMfIA3l2aD9fKSJPQ==` |
| @rollup/rollup-openharmony-arm64 | 4.71.1 | MIT | `sha512-qOCv9tnXy1SMLkojF1h4hLTZB02CorS3mKzN+a7/q5g7iqZBdVTXzlDk/6yPzvJdaMmamRGLnc+O5kx9ulmcPQ==` |
| @rollup/rollup-win32-arm64-msvc | 4.71.1 | MIT | `sha512-VDXSfAHbFtFCVAUSxktlj5fjQEjoEfyp4+waR1t/AGV71hJrm/EFT2q2GwExhS7MZ7nFljMPZnld/WBTKBXePQ==` |
| @rollup/rollup-win32-ia32-msvc | 4.71.1 | MIT | `sha512-auU34+gvKT+xKM3Z82q3wpBgQwVsD+XGKt7A66tuLZ126vcmrEDHEKK8ml3OOTGai9bnuqcg8z2jngv9e9nSHw==` |
| @rollup/rollup-win32-x64-gnu | 4.71.1 | MIT | `sha512-1/uH2o6WnCEvlNDy58H1bxR6MCFECfBxKPTenBgnVoG5EhC15xjsRYiDri+lnZXdxLMNJ2pSEDH85tML5S9WAA==` |
| @rollup/rollup-win32-x64-msvc | 4.71.1 | MIT | `sha512-YYcodNoko0rmfbnCZIy5m9TXIHNy1c5AxtQBANLZqvUQCVY5EmV4rZNQes15IIk/xJg9ISV0FVie4IzdWTOe8Q==` |
| @testing-library/dom | 10.4.2 | MIT | `sha512-yzr2S9HyAIdhz2/6qHgbs665Q7PKVcDF05vsOlHPxG1mo36gKVesdYVeDLnXgfjJ03CrKRk08knc6+E/9m8v2Q==` |
| @testing-library/react | 16.3.0 | MIT | `sha512-kFSyxiEDwv1WLl2fgsq6pPBbw5aWKrsY2/noi1Id0TK0UParSF62oFQFGHXIyaG4pp2tEub/Zlel+fjjZILDsw==` |
| @types/aria-query | 5.0.4 | MIT | `sha512-rfT93uj5s0PRL7EzccGMs3brplhcrghnDoV26NqKhCAS1hVo+WdNsPvE/yb6ilfr5hi2MEk6d5EWJTKdxg8jVw==` |
| @types/chai | 5.2.3 | MIT | `sha512-Mw558oeA9fFbv65/y4mHtXDs9bPnFMZAL/jxdPFUpOHHIXX91mcgEHbS5Lahr+pwZFR8A7GQleRWeI6cGFC2UA==` |
| @types/deep-eql | 4.0.2 | MIT | `sha512-c9h9dVVMigMPc4bwTvC5dxqtqJZwQPePsWjPlpSOnojbor6pGqdk541lfA7AqFQr5pB1BRdq0juY9db81BwyFw==` |
| @types/estree | 1.0.11 | MIT | `sha512-YBdNe5JcjYR0sPhJW1QIeRCmI11YhYvaRuGCs9+WCeTTb+Yhb2BE2XMe5/wAqF10FK5g3+q1PDhQABfT7aX0gg==` |
| @types/node | 22.15.30 | MIT | `sha512-6Q7lr06bEHdlfplU6YRbgG1SFBdlsfNC4/lX+SkhiTs0cpJkOElmWls8PxDFv4yY/xKb8Y6SO0OmSX4wgqTZbA==` |
| @types/react-dom | 19.2.3 | MIT | `sha512-jp2L/eY6fn+KgVVQAOqYItbF0VY/YApe5Mz2F0aykSO8gx31bYCZyvSeYxCHKvzHG5eZjc+zyaS5BrBWya2+kQ==` |
| @types/react | 19.2.7 | MIT | `sha512-MWtvHrGZLFttgeEj28VXHxpmwYbor/ATPYbBfSFZEIRK0ecCFLl2Qo55z52Hss+UV9CRN7trSeq1zbgx7YDWWg==` |
| @vitest/expect | 3.2.6 | MIT | `sha512-1+7q9BtaKzEmO+fmNT3kYvoNn5Y71XWAx2Q5HRim4tTVRQVRv4uJFAQ5FbK0OPUeNP/WmVCpxYxoJdvuHVjzBQ==` |
| @vitest/mocker | 3.2.6 | MIT | `sha512-EZOrpDbkKotFAP7wPAQV1UIyoGOk4oX7ynWhBhLB7v+meMHbQhU16oPpIYGTTe4oFlhpryGpgpcZP/sin3hYuw==` |
| @vitest/pretty-format | 3.2.6 | MIT | `sha512-lb7XXXzmm2h2ASzFnRvQpDo6onT1NmMJA3tkGTWiBFtRJ9lxGY3d3mm/Apt36gej2bkkOVLL/yTOtufDaFa/jA==` |
| @vitest/pretty-format | 3.2.7 | MIT | `sha512-KUHlwqVu0sRlhCdyPdQ/wBoTfRahjUky1MubOmYw9fWfIZy1gNoHpuaaQBPAaMaVYdQYHJLurzj8ECCj5OwTqA==` |
| @vitest/runner | 3.2.6 | MIT | `sha512-HYcoSj1w5tcgUnzoF0HcyaAQjpA1gj9ftUJ7iSJSuipc02jW9gKkigwZbjFldAfYHA1fa8UZVRftdMY5msWM9Q==` |
| @vitest/snapshot | 3.2.6 | MIT | `sha512-H+ZjNTWGpObenh0YnlBctAPnJSI20P81PL8BPzWpx54YXLLTm8hEsWawtcYLMrwvpK48hGxLLbCS+1KRXhsKhw==` |
| @vitest/spy | 3.2.6 | MIT | `sha512-oq6BbH68WzcWmwtBrU9nqLeaXTR4XwJF7FSLkKEZo4i6eoXcrxjcwSuTvWBIRUTC6VC72nXYunzqgZA+IKdtxg==` |
| @vitest/utils | 3.2.6 | MIT | `sha512-lI23nIs4bnT3T8NIoh+vFaz5s2/DdP0Jgt2jxwgWljvwn82cLJtyi/If+fjFyoLMGIOz0U/fKvWE0d4jsNQEfg==` |
| agent-base | 7.1.4 | MIT | `sha512-MnA+YT8fwfJPgBx3m60MNqakm30XOkyIoH1y6huTQvC0PwZG7ki8NacLBcrPbNoo8vEZy7Jpuk7+jMO+CUovTQ==` |
| ansi-regex | 5.0.1 | MIT | `sha512-quJQXlTSUGL2LH9SUXo8VwsY4soanhgo6LNSm84E1LBcE8s3O0wpdiRzyR9z/ZZJMlMWv37qOOb9pdJlMUEKFQ==` |
| ansi-styles | 5.2.0 | MIT | `sha512-Cxwpt2SfTzTtXcfOlzGEee8O+c+MmUgGrNiBcXnuWxuFJHe6a5Hz7qwhwe5OgaSYI0IJvkLqWX1ASG+cJOkEiA==` |
| aria-query | 5.3.0 | Apache-2.0 | `sha512-b0P0sZPKtyu8HkeRAfCq0IfURZK+SuwMjY1UXGBU27wpAiTwQAIlq56IbIO+ytk/JjS1fMR14ee5WBBfKi5J6A==` |
| assertion-error | 2.0.1 | MIT | `sha512-Izi8RQcffqCeNVgFigKli1ssklIbpHnCYc6AknXGYoB6grJqyeby7jv12JUQgmTAnIDnbck1uxksT4dzN3PWBA==` |
| axe-core | 4.10.3 | MPL-2.0 | `sha512-Xm7bpRXnDSX2YE2YFfBk2FnF0ep6tmG7xPh8iHee8MIcrgq762Nkce856dYtJYLkuIoYZvGfTs/PbZhideTcEg==` |
| cac | 6.7.14 | MIT | `sha512-b6Ilus+c3RrdDk+JhLKUAQfzzgLEPy6wcXqS7f/xe1EETvsDP6GORG7SFuOs6cID5YkqchW/LXZbX5bc8j7ZcQ==` |
| chai | 5.3.3 | MIT | `sha512-4zNhdJD/iOjSH0A05ea+Ke6MU5mmpQcbQsSOkgdaUMJ9zTlDTD/GYlwohmIE2u0gaxHYiVHEn1Fw9mZ/ktJWgw==` |
| check-error | 2.1.3 | MIT | `sha512-PAJdDJusoxnwm1VwW07VWwUN1sl7smmC3OKggvndJFadxxDRyFJBX/ggnu/KE4kQAB7a3Dp8f/YXC1FlUprWmA==` |
| cssstyle | 4.6.0 | MIT | `sha512-2z+rWdzbbSZv6/rhtvzvqeZQHrBaqgogqt85sqFNbabZOuFbCVFb8kPeEtZjiKkbrm395irpNKiYeFeLiQnFPg==` |
| csstype | 3.2.4 | MIT | `sha512-PoKaoPzQapnEoqUSnHx1u6W6ku8CVEgKsnpmmzU3m1nwkidpPBQ8V/Zq2+bWNrsOKoKLwTGdbx6xF7BXP1zLVQ==` |
| data-urls | 5.0.0 | MIT | `sha512-ZYP5VBHshaDAiVZxjbRVcFJpc+4xGgT0bK3vzy1HLN8jTO975HEbuYzZJcHoQEY5K1a0z8YayJkyVETa08eNTg==` |
| debug | 4.4.3 | MIT | `sha512-RGwwWnwQvkVfavKVt22FGLw+xYSdzARwm0ru6DhTVA3umU5hZc28V3kO4stgYryrTlLpuvgI9GiijltAjNbcqA==` |
| decimal.js | 10.6.0 | MIT | `sha512-YpgQiITW3JXGntzdUmyUR1V812Hn8T1YVXhCu+wO3OpS4eU9l4YdD3qjyiKdV6mvV29zapkMeD390UVEf2lkUg==` |
| deep-eql | 5.0.2 | MIT | `sha512-h5k/5U50IJJFpzfL6nO9jaaumfjO/f2NjK/oYB2Djzm4p9L+3T9qWpZqZ2hAbLPuuYq9wrU08WQyBTL5GbPk5Q==` |
| dequal | 2.0.3 | MIT | `sha512-0je+qPKHEMohvfRTCEo3CrPG6cAzAYgmzKyxRiYSSDkS6eGJdyVJm7WaYA5ECaAD9wLB2T4EEeymA5aFVcYXCA==` |
| dom-accessibility-api | 0.5.16 | MIT | `sha512-X7BJ2yElsnOJ30pZF4uIIDfBEVgF4XEBxL9Bxhy6dnrm5hkzqmsWHGTiHqRiITNhMyFLyAiWndIJP7Z1NTteDg==` |
| entities | 6.0.1 | BSD-2-Clause | `sha512-aN97NXWF6AWBTahfVOIrB/NShkzi5H7F9r1s9mD3cDj4Ko5f2qhhVoYMibXF7GlLveb/D2ioWay8lxI97Ven3g==` |
| es-module-lexer | 1.7.0 | MIT | `sha512-jEQoCwk8hyb2AZziIOLhDqpm5+2ww5uIE6lkO/6jcOCusfk6LhMHpXXfBLXTZ7Ydyt0j4VoUQv6uGNYbdW+kBA==` |
| esbuild | 0.25.12 | MIT | `sha512-bbPBYYrtZbkt6Os6FiTLCTFxvq4tt3JKall1vRwshA3fdVztsLAatFaZobhkBC8/BrPetoa0oksYoKXoG4ryJg==` |
| estree-walker | 3.0.3 | MIT | `sha512-7RUKfXgSMMkzt6ZuXmqapOurLGPPfgj6l9uRZ7lRGolvk0y2yocc35LdcxKC5PQZdn2DMqioAQ2NoWcrTKmm6g==` |
| expect-type | 1.4.0 | Apache-2.0 | `sha512-KfYbmpRm0VbLjEvVa9yGwCi9GI34xvi7A/HXYWQO65CSD2u3MczUJSuwXKFIxlGsgBQizV9q5J9NHj4VG0n+pA==` |
| fdir | 6.5.0 | MIT | `sha512-tIbYtZbucOs0BRGqPJkshJUYdL+SDH7dVM8gjy+ERp3WAUjLEFJE+02kanyHtwjWOnwrKYBiwAmM0p4kLJAnXg==` |
| fsevents | 2.3.2 | MIT | `sha512-xiqMQR4xAeHTuB9uWm+fFRcIOgKBMiOBP+eXiyT7jsgVCq1bkVygt00oASowB7EdtpOHaaPgKt812P9ab+DDKA==` |
| fsevents | 2.3.3 | MIT | `sha512-5xoDfX+fL7faATnagmWPpbFtwh/R77WmMMqqHGS65C3vvB0YHrgF+B1YmZ3441tMj5n63k0212XNoJwzlhffQw==` |
| html-encoding-sniffer | 4.0.0 | MIT | `sha512-Y22oTqIU4uuPgEemfz7NDJz6OeKf12Lsu+QC+s3BVpda64lTiMYCyGwg5ki4vFxkMwQdeZDl2adZoqUgdFuTgQ==` |
| http-proxy-agent | 7.0.2 | MIT | `sha512-T1gkAiYYDWYx3V5Bmyu7HcfcvL7mUrTWiM6yOfa3PIphViJ/gFPbvidQ+veqSOHci/PxBcDabeUNCzpOODJZig==` |
| https-proxy-agent | 7.0.6 | MIT | `sha512-vK9P5/iUfdl95AI+JVyUuIcVtd4ofvtrOr3HNtM2yxC9bnMbEdp3x01OhQNnjb8IJYi38VlTE3mBXwcfvywuSw==` |
| iconv-lite | 0.6.3 | MIT | `sha512-4fCk79wshMdzMp2rH06qWrJE4iolqLhCUH+OiuIgU++RB0+94NlDL81atO7GX55uUKueo0txHNtvEyI6D7WdMw==` |
| is-potential-custom-element-name | 1.0.1 | MIT | `sha512-bCYeRA2rVibKZd+s2625gGnGF/t7DSqDs4dP7CrLA1m7jKWz6pps0LpYLJN8Q64HtmPKJ1hrN3nzPNKFEKOUiQ==` |
| js-tokens | 4.0.0 | MIT | `sha512-RdJUflcE3cUzKiMqQgsCu06FPu9UdIJO0beYbPhHN4k6apgJtifcoCtT9bcxOpYBtpD2kCM6Sbzg4CausW/PKQ==` |
| js-tokens | 9.0.1 | MIT | `sha512-mxa9E9ITFOt0ban3j6L5MpjwegGz6lBQmM1IJkWeBZGcMxto50+eWdjC/52xDbS2vy0k7vIMK0Fe2wfL9OQSpQ==` |
| jsdom | 26.1.0 | MIT | `sha512-Cvc9WUhxSMEo4McES3P7oK3QaXldCfNWp7pl2NNeiIFlCoLr3kfq9kb1fxftiwk1FLV7CvpvDfonxtzUDeSOPg==` |
| loupe | 3.2.1 | MIT | `sha512-CdzqowRJCeLU72bHvWqwRBBlLcMEtIvGrlvef74kMnV2AolS9Y8xUv1I0U/MNAWMhBlKIoyuEgoJ0t/bbwHbLQ==` |
| lru-cache | 10.4.3 | ISC | `sha512-JNAzZcXrCt42VGLuYz0zfAzDfAvJWW6AfYlDBQyDV5DClI2m5sAmK+OIO7s59XfsRsWHp02jAJrRadPRGTt6SQ==` |
| lz-string | 1.5.0 | MIT | `sha512-h5bgJWpxJNswbU7qCrV0tIKQCaS3blPDrqKWx+QxzuzL1zGUzij9XCWLrSLsJPu5t+eWA/ycetzYAO5IOMcWAQ==` |
| magic-string | 0.30.21 | MIT | `sha512-vd2F4YUyEXKGcLHoq+TEyCjxueSeHnFxyyjNp80yg0XV4vUhnDer/lvvlqM/arB5bXQN5K2/3oinyCRyx8T2CQ==` |
| ms | 2.1.3 | MIT | `sha512-6FlzubTLZG3J2a/NVCAleEhjzq5oxgHyaCU9yYXvcLsvoVaHJq/s5xXI6/XXP6tz7R9xAOtHnSO/tXtF3WRTlA==` |
| nanoid | 3.3.20 | MIT | `sha512-uKdg2G3GNCKQn9byYOpxbGqrT2fGO5KRt5J/8b3pok8rT6qxGWF6hxMyJiEYtAf+FVyYuD9hRaDqX5uPFYJ4ZQ==` |
| nwsapi | 2.2.28 | MIT | `sha512-IlVB7OS7qrOsVYlpnFIkETjMwT9jwvmocJmmM+GZU/PAB3uGi9Ezd7vcWhWBUnSc0ya4ppmQITOyP1ez9gg8cg==` |
| parse5 | 7.3.0 | MIT | `sha512-IInvU7fabl34qmi9gY8XOVxhYyMyuH2xUNpb2q8/Y+7552KlejkRvqvD19nMoUW/uQGGbqNpA6Tufu5FL5BZgw==` |
| pathe | 2.0.3 | MIT | `sha512-WUjGcAqP1gQacoQe+OBJsFA7Ld4DyXuUIjZ5cc75cLHvJ7dtNsTugphxIADwspS+AraAUePCKrSVtPLFj/F88w==` |
| pathval | 2.0.1 | MIT | `sha512-//nshmD55c46FuFw26xV/xFAaB5HF9Xdap7HJBBnrKdAd6/GxDBaNA1870O79+9ueg61cZLSVc+OaFlfmObYVQ==` |
| picocolors | 1.1.1 | ISC | `sha512-xceH2snhtb5M9liqDsmEw56le376mTZkEX/jEb/RxNFyegNul7eNslCXP9FDj/Lcu0X8KEyMceP2ntpaHrDEVA==` |
| picomatch | 4.0.7 | MIT | `sha512-qcJu88Q2IWqJsDD529JKMdwGm/dvInW4HvQnRwiH9JtihJvzGOscDtHE3x1pBKeUOTysQ8kVmLnJ2kJu7yhcGA==` |
| playwright-core | 1.56.1 | Apache-2.0 | `sha512-hutraynyn31F+Bifme+Ps9Vq59hKuUCz7H1kDOcBs+2oGguKkWTU50bBWrtz34OUWmIwpBTWDxaRPXrIXkgvmQ==` |
| playwright | 1.56.1 | Apache-2.0 | `sha512-aFi5B0WovBHTEvpM3DzXTUaeN6eN0qWnTkKx4NQaH4Wvcmc153PdaY2UBdSYKaGYw+UyWXSVyxDUg5DoPEttjw==` |
| postcss | 8.5.35 | MIT | `sha512-BcO2AITrmcLMT9E6ePMePF2b8zIO3bDQrwcojnCZFncJ0V5cdITS09TOST7mj1wm/lCCMPmwkYUX3kY5zdLifA==` |
| prettier | 3.6.2 | MIT | `sha512-I7AIg5boAr5R0FFtJ6rCfD+LFsWHp81dolrFD8S79U9tb8Az2nGrJncnMSnys+bpQJfRUzqs9hnA81OAA3hCuQ==` |
| pretty-format | 27.5.1 | MIT | `sha512-Qb1gy5OrP5+zDf2Bvnzdl3jsTf1qXVMazbvCoKhtKqVs4/YK4ozX4gKQJJVyNe+cajNPn0KoC0MC3FUmaHWEmQ==` |
| punycode | 2.3.1 | MIT | `sha512-vYt7UD1U9Wg6138shLtLOvdAu+8DsC/ilFtEVHcH+wydcSpNE20AfSOduf6MkRFahL5FY7X1oU7nKVZFtfq8Fg==` |
| react-dom | 19.2.3 | MIT | `sha512-yELu4WmLPw5Mr/lmeEpox5rw3RETacE++JgHqQzd2dg+YbJuat3jH4ingc+WPZhxaoFzdv9y33G+F7Nl5O0GBg==` |
| react-is | 17.0.2 | MIT | `sha512-w2GsyukL62IJnlaff/nRegPQR94C/XXamvMWmSHRJ4y7Ts/4ocGRmTHvOs8PSE6pB3dWOrD/nueuU5sduBsQ4w==` |
| react | 19.2.3 | MIT | `sha512-Ku/hhYbVjOQnXDZFv2+RibmLFGwFdeeKHFcOTlrt7xplBnya5OGn/hIRDsqDiSUcfORsDC7MPxwork8jBwsIWA==` |
| rollup | 4.71.1 | MIT | `sha512-5Wu/klxqKQmw8Nm0fihfD8bLQjvHMxaqp1sfJlfWg1mMkKpHcvxeBte2r3Jl1H9Dedm+BheVRtF6Arfsy0+0AQ==` |
| rrweb-cssom | 0.8.0 | MIT | `sha512-guoltQEx+9aMf2gDZ0s62EcV8lsXR+0w8915TC3ITdn2YueuNjdAYh/levpU9nFaoChh9RUS5ZdQMrKfVEN9tw==` |
| rtl-css-js | 1.16.1 | MIT | `sha512-lRQgou1mu19e+Ya0LsTvKrVJ5TYUbqCVPAiImX3UfLTenarvPUl1QFdvu5Z3PYmHT9RCcwIfbjRQBntExyj3Zg==` |
| safer-buffer | 2.1.2 | MIT | `sha512-YZo3K82SD7Riyi0E1EQPojLz7kpepnSQI9IyPbHHg1XXXevb5dJI7tpyN2ADxGcQbHG7vcyRHk0cbwqcQriUtg==` |
| saxes | 6.0.0 | ISC | `sha512-xAg7SOnEhrm5zI3puOOKyy1OMcMlIJZYNJY7xLBwSze0UjhPLnWfj2GF2EpT0jmzaJKIWKHLsaSSajf35bcYnA==` |
| scheduler | 0.27.0 | MIT | `sha512-eNv+WrVbKu1f3vbYJT/xtiF5syA5HPIMtf9IgY/nKg0sWqzAUEvqY/xm7OcZc/qafLx/iO9FgOmeSAp4v5ti/Q==` |
| siginfo | 2.0.0 | ISC | `sha512-ybx0WO1/8bSBLEWXZvEd7gMW3Sn3JFlW3TvX1nREbDLRNQNaeNN8WK0meBwPdAaOI7TtRRRJn/Es1zhrrCHu7g==` |
| source-map-js | 1.3.0 | BSD-3-Clause | `sha512-pdUVfIWcK0kCgK831ibqkZDcL7I9zljjOu0TQFnA+fiQ6y1CYqYB7RkTOHHO45FGMg5P/Mvk/+4ToQ7gAYAL5Q==` |
| stackback | 0.0.2 | MIT | `sha512-1XMJE5fQo1jGH6Y/7ebnwPOBEkIEnT4QF32d5R1+VXdXveM0IBMJt8zfaxX1P3QhVwrYe+576+jkANtSS2mBbw==` |
| std-env | 3.10.0 | MIT | `sha512-5GS12FdOZNliM5mAOxFRg7Ir0pWz8MdpYm6AY6VPkGpbA7ZzmbzNcBJQ0GPvvyWgcY7QAhCgf9Uy89I03faLkg==` |
| strip-literal | 3.1.0 | MIT | `sha512-8r3mkIM/2+PpjHoOtiAW8Rg3jJLHaV7xPwG+YRGrv6FP0wwk/toTpATxWYOW0BKdWwl82VT2tFYi5DlROa0Mxg==` |
| stylis | 4.4.0 | MIT | `sha512-5Z9ZpRzfuH6l/UAvCPAPUo3665Nk2wLaZU3x+TLHKVzIz33+sbJqbtrYoC3KD4/uVOr2Zp+L0LySezP9OHV9yA==` |
| symbol-tree | 3.2.4 | MIT | `sha512-9QNk5KwDF+Bvz+PyObkmSYjI5ksVUYtjW7AU22r2NKcfLJcXp96hkDWU3+XndOsUb+AQ9QhfzfCT2O+CNWT5Tw==` |
| tinybench | 2.9.0 | MIT | `sha512-0+DUvqWMValLmha6lr4kD8iAMK1HzV0/aKnCtWb9v9641TnP/MFb7Pc2bxoxQjTXAErryXVgUOfv2YqNllqGeg==` |
| tinyexec | 0.3.2 | MIT | `sha512-KQQR9yN7R5+OSwaK0XQoj22pwHoTlgYqmUscPYoknOoWCWfj/5/ABTMRi69FrKU5ffPVh5QcFikpWJI/P1ocHA==` |
| tinyglobby | 0.2.17 | MIT | `sha512-wXR/dYpcqKmfWpEdZjiKJOwCNFndD0DMnrW/cYjVGttEkBfVgcLFHoNrlj47mjOVic9yyNu65alsgF4NQyTa2g==` |
| tinypool | 1.1.1 | MIT | `sha512-Zba82s87IFq9A9XmjiX5uZA/ARWDrB03OHlq+Vw1fSdt0I+4/Kutwy8BP4Y/y/aORMo61FQ0vIb5j44vSo5Pkg==` |
| tinyrainbow | 2.0.0 | MIT | `sha512-op4nsTR47R6p0vMUUoYl/a+ljLFVtlfaXkLQmqfLR1qHma1h/ysYk4hEXZ880bf2CYgTskvTa/e196Vd5dDQXw==` |
| tinyspy | 4.0.6 | MIT | `sha512-u8KszXvGfU68hVcZpRHKG28T0krMuv2G5nDhiHaMLen/gIuFEgIJhaJuO69qjnXg5paSrbPMFfx3brNuN8eVSg==` |
| tldts-core | 6.1.86 | MIT | `sha512-Je6p7pkk+KMzMv2XXKmAE3McmolOQFdxkKw0R8EYNr7sELW46JqnNeTX8ybPiQgvg1ymCoF8LXs5fzFaZvJPTA==` |
| tldts | 6.1.86 | MIT | `sha512-WMi/OQ2axVTf/ykqCQgXiIct+mSQDFdH2fkwhPwgEwvJ1kSzZRiinb0zF2Xb8u4+OqPChmyI6MEu4EezNJz+FQ==` |
| tough-cookie | 5.1.2 | BSD-3-Clause | `sha512-FVDYdxtnj0G6Qm/DhNPSb8Ju59ULcup3tuJxkFb5K8Bv2pUXILbf0xZWU8PX8Ov19OXljbUyveOFwRMwkXzO+A==` |
| tr46 | 5.1.1 | MIT | `sha512-hdF5ZgjTqgAntKkklYw0R03MG2x/bSzTtkxmIRw/sTNV8YXsCJ1tfLAX23lhxhHJlEf3CRCOCGGWw3vI3GaSPw==` |
| tslib | 2.9.1 | 0BSD | `sha512-a4Ux9VKuIMHsOS7ENbEq6hK2ZGYIT27Rtl0E4eD9KqwxhKiQeMZE/9xb3IdYwWaSOyIBQLExhQgXDTYoiCxnWA==` |
| typescript | 5.9.3 | Apache-2.0 | `sha512-jl1vZzPDinLr9eUt3J/t7V6FgNEw9QjvBPdysz9KfQDD41fQrC2Y4vKQdiaUpFT4bXlb1RHhLpp8wtm6M5TgSw==` |
| undici-types | 6.21.0 | MIT | `sha512-iwDZqg0QAGrg9Rav5H4n0M64c3mkR59cJ6wQp+7C4nI0gsmExaedaYLNO44eT4AtBBwjbTiGPMlt2Md0T9H9JQ==` |
| vite-node | 3.2.4 | MIT | `sha512-EbKSKh+bh1E1IFxeO0pg1n4dvoOTt0UDiXMd/qn++r98+jPO1xtJilvXldeuQ8giIB5IkpjCgMleHMNEsGH6pg==` |
| vite | 6.4.3 | MIT | `sha512-NTKlcQjlAK7MlQoyb6LgaqHc8sso/pVyUJYWMws3jg21uTJw/LddqIFPcPqP6PzpgbIcZyKI85sFE4HBrQDA8A==` |
| vitest | 3.2.6 | MIT | `sha512-xejya+bT/j/+R/AGa1XOfRxLmNUlLtlwjRsFUILF+xHfzElmGcmFydy2gqqIrd62ptIEfwVMofd19uNWD9L7Nw==` |
| w3c-xmlserializer | 5.0.0 | MIT | `sha512-o8qghlI8NZHU1lLPrpi2+Uq7abh4GGPpYANlalzWxyWteJOCsr/P+oPBA49TOLu5FTZO4d3F9MnWJfiMo4BkmA==` |
| webidl-conversions | 7.0.0 | BSD-2-Clause | `sha512-VwddBukDzu71offAQR975unBIGqfKZpM+8ZX6ySk8nYhVoo5CYaZyzt3YBvYtRtO+aoGlqxPg/B87NGVZ/fu6g==` |
| whatwg-encoding | 3.1.1 | MIT | `sha512-6qN4hJdMwfYBtE3YBTTHhoeuUrDBPZmbQaxWAqSALV/MeEnR5z1xd8UKud2RAkFoPkmB+hli1TZSnyi84xz1vQ==` |
| whatwg-mimetype | 4.0.0 | MIT | `sha512-QaKxh0eNIi2mE9p2vEdzfagOKHCcj1pJ56EEHGQOVxp8r9/iszLUUV7v89x9O1p/T+NlTM5W7jW6+cz4Fq1YVg==` |
| whatwg-url | 14.2.0 | MIT | `sha512-De72GdQZzNTUBBChsXueQUnPKDkg/5A5zp7pFDuQAj5UFoENpiACU0wlCvzpAGnTkj++ihpKwKyYewn/XNUbKw==` |
| why-is-node-running | 2.3.0 | MIT | `sha512-hUrmaWBdVDcxvYqnyh09zunKzROWjbZTiNy8dBEjkS7ehEDQibXJ7XvlmtbwuTclUiIyN+CyXQD4Vmko8fNm8w==` |
| ws | 8.23.4 | MIT | `sha512-fCvBW950sCPQdxt9hnxMvBNfEuoVX+yoX47AfFV1lrNkH2UVa51ek9M44MbNYqJ8yL6akB3JNdzSYGjeDv3DMw==` |
| xml-name-validator | 5.0.0 | Apache-2.0 | `sha512-EvGK8EJ3DhaHfbRlETOWAS5pO9MZITeauHKJyb8wyajUfQUenkIg2MvLDTZ4T/TgIcm3HU0TFBgWWboAZ30UHg==` |
| xmlchars | 2.2.0 | MIT | `sha512-JZnDKK8B0RCDw84FNdDAIpZK+JuJw+s7Lz8nksI7SIuU3UXJJslUthsi+uWBUYOwPFwW7W7PRLRfUKpxjtjFCw==` |
| pnpm | 10.15.1 | MIT | `sha512-NOU4wym1VTAUyo6PRTWZf5YYCh0PYUM5NXRJk1NQ2STiL4YUaCGRJk7DPRRirCFWGv+X9rsYBlNRwWLH6PbeZw==` |

### Windows mock negatives

The photographs in `ui/public/scans` are [CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/) dedications on Wikimedia Commons. File pages link to the creators and licenses. The input versions are the 1920 px JPEG renditions fetched on 2026-12-20. WebP derivatives are framed and processed in the mock worker.

| File and attribution page | Author | Source | Source SHA-256 | WebP SHA-256 |
| --- | --- | --- | --- | --- |
| [0.webp](https://commons.wikimedia.org/wiki/File:View_from_Fujimisaka%2C_Mount_Fuji_in_evening.jpg) | Yoshi Canopus | [1920 px](https://upload.wikimedia.org/wikipedia/commons/thumb/8/84/View_from_Fujimisaka%2C_Mount_Fuji_in_evening.jpg/1920px-View_from_Fujimisaka%2C_Mount_Fuji_in_evening.jpg) | `b5bee2ac67349e1cc0a5bd5ddb72bfd47d1f6d744269db14119daafd4a645f32` | `9abac4b3dde7b823092eaa8b900ee70149208f625939554a2a405ab2e48f00aa` |
| [1.webp](https://commons.wikimedia.org/wiki/File:Fujikyuko-Line_Series6000-6551_Mt.Fuji.jpg) | MaedaAkihiko | [1920 px](https://upload.wikimedia.org/wikipedia/commons/thumb/1/19/Fujikyuko-Line_Series6000-6551_Mt.Fuji.jpg/1920px-Fujikyuko-Line_Series6000-6551_Mt.Fuji.jpg) | `f79c2bfd146fec960787df3cef3a817e1ee200a7b8965ec20f53abac9a48385a` | `52c2038a996143eca1321d6315294538e197c60cc22fdf3e9203a80595821a87` |
| [2.webp](https://commons.wikimedia.org/wiki/File:Fuji%2C_assorted_-_FujiAssorted6854.jpg) | lumoplank | [1920 px](https://upload.wikimedia.org/wikipedia/commons/thumb/b/b1/Fuji%2C_assorted_-_FujiAssorted6854.jpg/1920px-Fuji%2C_assorted_-_FujiAssorted6854.jpg) | `2bc171ffa2f392ddcfcdd8d1956c4c313de5fbd5023415fa5cf546d6b9bf7e94` | `8ad2085d2c5e324dc1252bba6e5dfcfe379cf1828a7e12a6823adc3963fe2b61` |
| [3.webp](https://commons.wikimedia.org/wiki/File:Evening_view_-_Kagurazaka%2C_Tokyo_-_DSC04447.jpg) | Daderot | [1920 px](https://upload.wikimedia.org/wikipedia/commons/thumb/c/c9/Evening_view_-_Kagurazaka%2C_Tokyo_-_DSC04447.jpg/1920px-Evening_view_-_Kagurazaka%2C_Tokyo_-_DSC04447.jpg) | `0de91232b3e01f148086c0195938257eac34e2c7055be5989ab2061071fbc6b5` | `16b3ed16f422d2c63e9723b9df08d6b593bfeb26451037a7757195be4a6a30d5` |
| [4.webp](https://commons.wikimedia.org/wiki/File:Kawaguchiko%2C_Part_III_-_Kawaguchiko6782.jpg) | lumoplank | [1920 px](https://upload.wikimedia.org/wikipedia/commons/thumb/5/51/Kawaguchiko%2C_Part_III_-_Kawaguchiko6782.jpg/1920px-Kawaguchiko%2C_Part_III_-_Kawaguchiko6782.jpg) | `3cbc57cbca86ec9d093cde7ce11eb74f80b0a49088c1875beea2f92458a0e1e6` | `14c3f42339a91acae60e03c0b7d4a475e45f12b4ef74436c4633b0aeda86505d` |
| [5.webp](https://commons.wikimedia.org/wiki/File:Train_at_Kamakura_Station_2018-04-09.jpg) | jessedyck | [1920 px](https://upload.wikimedia.org/wikipedia/commons/thumb/7/72/Train_at_Kamakura_Station_2018-04-09.jpg/1920px-Train_at_Kamakura_Station_2018-04-09.jpg) | `5d85be5e312dc242b9eee43743b941e06ab908432e3375b5a4dd993341ab38f5` | `9df484b2107b4d595fe619665bb3d00079bb4f9ed5d7c5b5613e950f69cd8fb4` |
| [6.webp](https://commons.wikimedia.org/wiki/File:Street_views_in_Tokyo.jpg) | Levi Clancy | [1920 px](https://upload.wikimedia.org/wikipedia/commons/thumb/1/1f/Street_views_in_Tokyo.jpg/1920px-Street_views_in_Tokyo.jpg) | `d7587f016058b8028396520a255f7d4babf37f23e95cf352acdf72c68e055d09` | `9ffbe8cfd063f7a64041cdf24543bc1990daa52ce2bd502b2ba01dfea8f6e18b` |
| [10.webp](https://commons.wikimedia.org/wiki/File:Sunset_over_Tokyo_%2848838951562%29.jpg) | Pierre Blaché | [1920 px](https://upload.wikimedia.org/wikipedia/commons/thumb/5/59/Sunset_over_Tokyo_%2848838951562%29.jpg/1920px-Sunset_over_Tokyo_%2848838951562%29.jpg) | `5492c513e30a1767282b29b23ad7cf88b2df5d4e1f3c7aa57e6941e2d97ce2c9` | `1cf8eabc1355bca148c311e689375bf682160adce9bb8c7f5b400aa1adc05d0c` |
| [11.webp](https://commons.wikimedia.org/wiki/File:Tokyo_Gate_Bridge_at_sunset.jpg) | Shellparakeet | [1920 px](https://upload.wikimedia.org/wikipedia/commons/thumb/9/93/Tokyo_Gate_Bridge_at_sunset.jpg/1920px-Tokyo_Gate_Bridge_at_sunset.jpg) | `e1c706bd5b646727084d1636c285c82928b091dabdf33a9501304db2c2828c52` | `63570dd302101f2eed882e4fc769325305589052fbb0bdfb1af383f88b0dc025` |
| [12.webp](https://commons.wikimedia.org/wiki/File:Enoden_1101F_seabreeze_color_1991.jpg) | Kirin7739 | [1920 px](https://upload.wikimedia.org/wikipedia/commons/thumb/d/d2/Enoden_1101F_seabreeze_color_1991.jpg/1920px-Enoden_1101F_seabreeze_color_1991.jpg) | `b110429de4ad982059a00087baa1bcb2dcaba2a14f3ca6b475bf28921e262433` | `e5e4f2be93eb134289e2fbba10fe3ae346ac5ded654ce13aab4d0c3e4051da33` |

Pillow 11.3.0 (HPND, [license](https://github.com/python-pillow/Pillow/blob/11.3.0/LICENSE)) is used to decode the ten CC0 WebPs for the disposable C-41 review scans, inspect TIFF tags and compress Windows QA captures. The [CPython 3.12 Windows x64 wheel](https://pypi.org/project/pillow/11.3.0/#files) has SHA-256 `a6444696fce635783440b7f7a9fc24b3ad10a9ea3f0ab66c5905be1c19ccf17d`. It is not bundled.

### Windows image and update services

* [LibRaw 0.22.3](https://www.libraw.org/data/LibRaw-0.22.3.tar.gz) © 2008–2025 LibRaw LLC. JNL elects **CDDL 1.0**. SHA-256 `789f3c33466210a1a0907f747a97c715d21bbf4af712f257fcbbd90111b227e4`. The installer and portable zip include the complete, unmodified corresponding source, with all upstream and incorporated notices, in `LibRaw-0.22.3.tar.gz` beside the application, plus `LibRaw-LICENSE.txt` and `LibRaw-COPYRIGHT.txt`. Rebuild from a Windows checkout with `packaging/windows/codecs.ps1` (MSVC x64, USE_JPEG and USE_ZLIB).
* [Little CMS 2.18](https://codeload.github.com/mm2/Little-CMS/tar.gz/refs/tags/lcms2.18), MIT, © 2023 Marti Maria Saguer. SHA-256 `4f52a4459a93ac02b88e49b04dc0679e52fc92d36d3b722e5a1a44dbe8118236`. See LittleCMS-LICENSE.txt.
* [Monocypher 4.0.3](https://monocypher.org/download/monocypher-4.0.3.tar.gz), BSD-2-Clause option. SHA-256 `8cc9bc341a66249016db9bd70e9142d8d0aef9945973744b1ac05dbc55d8ee66`. Vendor/Monocypher contains the unmodified core and optional Ed25519 C sources and headers. Attribution and terms ship in Monocypher-LICENSE.md.
* [raw.pixls.us](https://raw.pixls.us/) CC0 camera samples 799 (Canon EOS 6D), 958 (Nikon D7000), 1346 (Canon EOS 5D), 1971 (Sony ILCE-6000), 828 (Pentax K-7), 865 (Fujifilm X-T2), 880 (Panasonic DMC-GF1), 912 (Nikon Coolpix P330), 939 (Apple iPhone 7 Plus), 1084 (Olympus E-M5), 2663 (Canon EOS M50), 4272 (Plustek OpticFilm 8200i SE). Exact URLs and SHA-256 in Tests/WindowsServices/raw.json. Test only, no redistribution.
* [Inno Setup Simplified Chinese translation](https://github.com/jrsoftware/issrc/blob/97c4aa92235f44d0ee6617d739eb9ab0bdb404bf/Files/Languages/ChineseSimplified.isl), Zhenghan Yang, Inno Setup License, revision 97c4aa92235f44d0ee6617d739eb9ab0bdb404bf. Original SHA-256 `e6320b32d29054aa9b79ff701569323d78e91169dd7123deb876bf5a18b5f120`. The local copy has normalized whitespace and a UTF-8 BOM for ISCC 6.4.3. `ChineseTraditional.isl` is a Traditional Chinese (Taiwan) adaptation of it under the same licence.

* [Independent JPEG Group 9f](https://www.ijg.org/files/jpegsrc.v9f.tar.gz), IJG License, © 1991–2024 Thomas G. Lane and Guido Vollbeding. SHA-256 `04705c110cb2469caa79fb71fba3d7bf834914706e9641a4589485c1f832565b`. This software is based in part on the work of the Independent JPEG Group. See IJG-README.txt.
* [zlib 1.4](https://zlib.net/zlib-1.4.tar.gz), zlib License, © 1995–2026 Jean-loup Gailly and Mark Adler. SHA-256 `02dd159783677a749c04adbdd02b55b8a2bcc7e054f51b76b549199a916ad584`. See zlib-LICENSE.txt.
* Fixture creation only, no binaries redistributed. Homebrew cwebp 1.6.0 (BSD-3-Clause, executable SHA-256 `46f37f040f9f248ab5225a0dea0d92b697d08bdb712c8677f5cea922bde3b8e7`) and FFmpeg 7.1.1 (GPL build, executable SHA-256 `edab6bcbbd5ee1d34be9dd088b52faf6bc75f1bf4d4693506b748f12d5526e81`).
