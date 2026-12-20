# Third-party notices

## Application icon

Since 0.17.0 the application icon (`Support/AppIcon.icon`, a layered Icon
Composer document) is original JNL artwork; earlier releases used the MIT
licensed Bootstrap Icons `film` glyph, which is no longer included.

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
  1.3.329.19 (Microsoft Software License Terms, CI only), SHA-256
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
