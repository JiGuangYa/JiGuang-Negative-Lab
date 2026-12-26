# JiGuang Negative Lab 图标调研与设计记录

调研日期为 2026-12-26。目标是在 macOS 与 Windows 继续使用同一个识别符号，同时让它在 Dock、任务栏、启动页和安装包中保持清楚。

## Apple 的图标设计语言

Apple 在 2025 年的图标设计资料里反复强调几个约束。

- 使用更简单、间距更均匀的网格，圆角更圆，主图形留出呼吸空间。
- 采用正面、平整的视角。真实 3D 物体和强透视会和系统材质竞争。
- 让图形承担识别，使用少量圆角形状和较粗的线条，避免尖角和细线。
- 把阴影、模糊、折射和高光交给 Icon Composer。源图层保持平整、清楚、简洁。
- 减少重叠层数和固定装饰。系统材质会给简单形状带来足够的层次。
- 使用柔和的明暗渐变和有颜色的背景，在浅色、深色和单色模式中保持辨识度。
- 以 Default、Dark、Mono 三种外观检查图标，必要时为暗色和单色版本调整前景颜色。

Apple 的 Icon Composer 文档建议图标最多使用四个组，源图层优先使用 SVG，背景颜色和简单渐变直接在 Icon Composer 中设置。

## 软件关系与主隐喻

Apple 的成熟图标会把软件最独特的工作对象变成主图形。Photos 使用花瓣表达照片集合，Final Cut Pro 使用场记板表达视频剪辑，Preview 使用放大镜和文档表达查看与标注，Image Capture 使用相机与扫描语义表达导入。这些图形都能在不看应用名称的情况下说明产品类别。

JNL 的独特关系是负片胶片经过显影得到成片。相框和斜线只能表达“一个窗口”和“一个光束”，无法说明负片、胶卷和显影流程。新的主方向改为正面的胶片条，橙色胶片代表底片色罩，中间蓝色画格代表显影结果，齿孔和画格负责建立胶片识别。

## 重新设计的约束

- 只保留一个主隐喻。JNL 的方向限定为负片画幅、光圈、接触印样或扫描光带。
- 前景保持正面和居中，不使用自由旋转、伪 3D 透视或装饰性透镜光斑。
- 每个候选最多使用两层前景形状和三种主要颜色，视觉重点依靠比例、留白和重叠关系建立。
- 不放应用名称、缩写或按钮。应用名称已经出现在 Dock、任务栏和窗口标题附近。
- macOS 使用 Icon Composer 分层资源，Windows 从同一份扁平化 ICNS 生成 ICO，WebView 启动画面使用同一份 PNG。

## 参考产品

| 产品 | 图标语言 | 对 JNL 的启发 |
| --- | --- | --- |
| Adobe Lightroom | 深色圆角方形加高对比度的 Lr 字标 | 远距离识别依靠单一主标记和稳定的色彩对比 |
| Capture One | 白底圆角方形加两个同心 C 形 | 几何形状可以直接承担专业感，不需要场景插画 |
| Darkroom | 深色底上重叠的彩色三角形 | 两个简单的重叠形状就能表达影像处理和层次 |
| Affinity Photo | 紫色渐变底加几何光圈 | 光圈是摄影语义中可缩放、可抽象的核心形状 |
| darktable | 深色底加多色光圈 | 开源摄影软件也能用一个强烈的形状建立识别度 |
| RawTherapee | 跨平台 RAW 显影工具，图标在不同系统尺寸中保持独立识别 | 跨平台产品需要一套不依赖平台控件的主标记 |

参考页面包括 [Lightroom App Store 页面](https://apps.apple.com/us/app/adobe-lightroom-for-ipad/id804177739)、[Capture One App Store 页面](https://apps.apple.com/us/app/capture-one/id1514081672)、[Darkroom App Store 页面](https://apps.apple.com/us/app/darkroom-photo-video-editor/id953286746)、[Affinity Photo App Store 页面](https://apps.apple.com/kr/app/affinity-photo-2-image-editor/id1616822987?mt=12)、[darktable GitHub 仓库](https://github.com/darktable-org/darktable) 和 [RawTherapee 官方网站](https://www.rawtherapee.com/)。

## 平台规范

- [Apple App icons HIG](https://developer.apple.com/design/human-interface-guidelines/app-icons) 建议以一个简单概念为核心，使用少量形状和简单背景，优先使用矢量和分层 Icon Composer，并把阴影、高光等系统效果交给系统处理。
- [Windows App icons](https://learn.microsoft.com/en-us/windows/apps/design/iconography/app-icons) 强调简单、通用和少做更好。图标会出现在开始菜单、任务栏、标题栏、搜索、通知和设置等多个位置。
- [Fluent 2 Iconography](https://fluent2.microsoft.design/iconography) 建议产品图标在小于 48 px 时减少细节，并为具体尺寸准备清晰的像素结果。

## 第一轮候选方向

候选图稿保存在 `output/icon-explorations/`。它们是独立的 SVG 设计稿，尚未替换正式应用资源。

1. `v1-aperture-bloom.svg` 使用六瓣光圈，摄影语义直接，适合做品牌主标。
2. `v2-negative-frame.svg` 使用负片画幅和一束扫描光，胶片语义最清楚。
3. `v3-light-split.svg` 使用两张错位画幅，强调底片到成片的转换。
4. `v4-spectrum-roll.svg` 使用一条彩色胶片条，适合突出批量胶卷和色彩工作流。
5. `v5-halo-aperture.svg` 使用粗环形光圈和暗房光晕，最接近极简的 Apple 风格。

`output/icon-explorations/contact-sheet.png` 是第一轮五个版本的并排预览。第一轮已被第二轮取代，只保留作对照。

上一轮候选已经证明了自由旋转、静态投影、多重高光和高饱和多色渐变会产生明显的生成式概念图感觉。这些效果不再进入下一轮。

## 第二轮 Apple 语言候选

按 Apple 的网格、正面视角、少量形状和系统材质原则重画的版本位于 `output/icon-explorations/apple-v2/`。这组稿件去掉了静态投影、伪 3D 透视、装饰性光斑和过多前景层。

1. `v1-frame-window.svg` 用一个正面的负片画幅和一束平面扫描光。
2. `v2-aperture.svg` 用六个规则叶片构成光圈，中心保持清楚的负空间。
3. `v3-contact-frames.svg` 用两张错位画幅表达接触印样和编辑前后关系。
4. `v4-film-strip.svg` 用一条低细节胶片条表达胶卷工作流。
5. `v5-light-table.svg` 用暗色翻拍台、暖色画幅和白色窗口表达扫描过程。

`output/icon-explorations/apple-v2/contact-sheet.png` 是第二轮并排预览，`apple-icon-philosophy.md` 记录了这轮的视觉取舍。

## 第三轮配色收敛

第三轮位于 `output/icon-explorations/apple-v3/`。每个版本只使用一个主色背景、一个中性前景和一个小面积强调色，取消彩虹和多色渐变。

1. `v1-ink-frame.svg` 是深蓝、奶油白和陶土色。
2. `v2-terracotta-aperture.svg` 是陶土色和奶油白。
3. `v3-blue-contact.svg` 是蓝灰、奶油白和深蓝。
4. `v4-plum-film.svg` 是紫色和奶油白。
5. `v5-warm-light-table.svg` 是暖白、深蓝和橙色。

`output/icon-explorations/apple-v3/contact-sheet.png` 是第三轮并排预览。当前更接近 Apple 的颜色逻辑，适合作为最终图标的起点。

## 正式采用方案

当前采用 Antigravity 重建的加宽版胶卷暗盒图标，交付物位于 `output/icon-explorations/antigravity/formal-wide/`。它使用正面 35mm 胶卷暗盒和 C-41 琥珀片头，暗盒相对原版加宽 15.29%，在 Dock、任务栏和小尺寸下保持更平衡的视觉重心。

- `illustrator/jnl-film-canister-wide-master.ai` 是 Illustrator 矢量源文件。
- `JNLFilmCanisterWide.icon` 是 Icon Composer 分层源文件。
- `compiled/JNLFilmCanisterWide.icns` 是 macOS 编译结果。
- `previews/appearances-sheet.png` 和 `previews/small-sizes-sheet.png` 是外观与小尺寸验证。

正式资源已经同步到 `Support/AppIcon.icon`、`Support/JNLIcon.icns`、`packaging/windows/JNL.ico` 和 `ui/public/icon.png`。

## 验收重点

1. 在 64 px、32 px 和 16 px 预览中，先看到主轮廓，再看到次要细节。
2. Default、Dark 和 Mono 外观都保留同一个主轮廓。
3. macOS 侧使用 Icon Composer 编译出的 `AppIcon.icns`，命令行工具构建继续使用 `Support/JNLIcon.icns` 回退。
4. Windows 安装包、窗口标题栏和 WebView 启动画面都使用同一个主标记。
5. 不新增第三方字体、图标或图片，因此不需要更新第三方许可清单。
