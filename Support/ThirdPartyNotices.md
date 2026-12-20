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
