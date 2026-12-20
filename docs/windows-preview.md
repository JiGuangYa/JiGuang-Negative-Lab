> 已由 [Windows 原生宿主](windows.md) 取代。以下说明仅适用于旧版 GDI 技术预览。

# JNL 0.18.0 Windows 技术预览

这是 JiGuang Negative Lab 的 Windows 原生桌面技术预览，用于验证 Windows 图像输入、共享胶片分析、负片转正和原生窗口链路。它还不是 macOS 版完整功能的移植。

## 运行

1. 完整解压 zip，不要只把 exe 单独拖出来。
2. 运行 `JiGuangNegativeLabWindows.exe`。
3. 点击“打开底片…”，选择一张支持的图像。
4. 窗口左侧会显示一键去色罩结果，并保留齿孔和暖白纸基；右侧显示尺寸、自动画幅、置信度、片基采样与 Dmin/Dmax。

Windows SmartScreen 可能提示这是未签名应用；当前技术预览尚未购买 Windows 代码签名证书。

## 图像格式

Windows 自带 WIC 解码器可读取 BMP、JPEG、PNG、GIF、ICO、TIFF、JPEG XR 与 DDS。DNG、NEF、CR2/CR3、ARW、RAF、RW2、ORF、HEIF 和 WebP 取决于系统是否安装对应的 Microsoft Store 或相机厂商 WIC 编解码器。

`jnl-core-cli.exe analyze-image <文件路径>` 可输出相同分析的 JSON；`jnl-core-cli.exe develop-image <文件路径> <输出.ppm>` 可生成共享显影器的全尺寸 PPM 结果，便于诊断和像素级对比。

0.8.1 起，WIC/PPM 的顶行优先像素会在分析边界统一转换为左下角图像坐标，因此即使上下齿孔留白不对称，显影预览也不会上下互换。

0.10.0 起，Windows 构建同时编译与 macOS 一致的 `FilmAdjustments`、`DevelopmentPresetDocument`、`FilmStripAnalyzer` 与 `FilmStripLayout`，并运行预设持久化、横/竖长条识别和手动分帧几何测试。当前 Win32 技术预览尚未提供预设菜单或长条分帧图库 UI。

0.11.0 起，Windows 共享核心还会编译任意四边移动、相邻画格防交叉、`FilmStripTemplateDocument` 和 35mm/120 内置模板，并执行 30 项共享测试（加上 3 项 Windows WIC 测试共 33 项）。Win32 窗口本身仍未接入模板或长条图库 UI。

0.12.0 起，Windows 共享核心新增三向调色、严格的 `.cube` 解析/三线性采样、`ColorLookDocument` 和 12 个胶片型号建议，并执行 38 项共享测试（加上 3 项 Windows WIC 测试共 41 项）。当前 Win32 窗口仍使用默认共享显影设置，尚未提供色轮或 LUT 管理界面。

0.13.0 起，Windows 共享核心新增平台无关的 `ExportRecipe`，可以稳定读写 JPEG/TIFF、8/16-bit、sRGB/Display P3/Adobe RGB (1998)、品质和后缀设置，并执行 41 项共享测试（加上 3 项 Windows WIC 测试共 44 项）。当前 Win32 技术预览尚未接入 Windows 编码器与后台队列 UI。

0.14.0 起，Windows 共享核心新增区域白平衡、最多 8 个径向局部蒙版、肤色保护、裁切/方向坐标映射与旧图库兼容，并执行 52 项共享测试（加上 3 项 Windows WIC 测试共 55 项）。这些能力目前是确定性的 CPU 参考、数据模型与持久化契约；Win32 技术预览仍未提供交互式白平衡、蒙版或肤色保护控件。

0.15.0 起，Windows 共享核心新增 Float32 线性密度统计、Dmin 片基/Dmax 最大密度双参考模型、相对光学密度计算、可选去串扰矩阵、指数相纸曲线与 `0.14 兼容` 路径。旧 JSON 缺少显影方法字段时会保持旧外观；新调整默认使用密度模型。工作流执行 60 项共享测试，加上 3 项 Windows WIC 测试共 63 项。Win32 窗口尚未完整暴露 Dmin/Dmax 点取、卷内同步或显影方法切换 UI。

0.16.0 起，Windows 继续共享平台无关的平场配置/校准数据模型、版本化持久化契约、线性 RGB 逐通道增益量化与 CPU 参考校正算法，并保持旧 JSON 缺少平场字段时的兼容行为。当前 Win32 技术预览没有导入空白灯箱参考、生成/选择平场配置、按卷同步或预览/导出应用平场的应用层 UI；这一版只是共享底层模型、算法和兼容契约。

## 当前限制

- 尚无胶卷图库、缩略图、评分、回收站或批处理。
- 尚无双锚点密度标定、平场参考导入/按卷应用、手动画幅界面、白平衡/蒙版/肤色保护、其他非破坏调整/预设菜单和导出。
- 窗口预览使用 8-bit sRGB CPU 参考显影器；尚无显示器 ICC 颜色管理与 GPU 加速。
- 技术预览为 x86_64 Windows 构建，未签名。

这些限制会在后续版本逐项收敛；macOS 完整工作流不受影响。

0.17.0 起，Windows 同样获得平台无关的显影设置分组复制（`AdjustmentSyncGroups` / `FilmAdjustments.pasting`）、导出配方长边限制与拉直/梯形几何（`StraightenGeometry`、`GeometryCorrection`、`PreviewCoordinateMapper`）的数据契约；Win32 技术预览尚未提供对应界面，CPU 参考显影器也暂不应用方向、拉直与梯形校正。共享密度分析同时加入片边校验、同卷片基参考（`RollDensityReference`）与识别彩色高光的自动 Dmax；Win32 窗口尚无胶卷图库，因此只使用单帧结果。色卡校准的求解器（`ColorCheckerCalibrator`）与校准后的密度归一化同样位于共享核心，CPU 参考显影器会按校准结果渲染。0.18.0 新增的裁剪几何（`FrameCrop`）与除尘修复、自动选源和红外/可见光灰尘检测（`HealSpotRenderer`、`HealSourceFinder`、`DustDetector`）同样是纯 Foundation 代码，Windows 可直接调用；Win32 技术预览尚未提供对应界面。工作流执行 144 项共享测试，加上 3 项 Windows WIC 测试共 147 项。
