# JiGuang Negative Lab (JNL)

JNL 是一款面向数码相机胶片翻拍的跨平台图库与负片显影工具。当前版本为 `0.13.0`：macOS 端新增完整色彩管理、真实 16-bit TIFF 与可恢复后台导出队列；Windows 共享同一导出配方、确定性调色、LUT 采样和胶片建议核心。

## 已实现

- 链接式图库：导入 RAW、JPEG、PNG、HEIC 和 TIFF，不复制大型原片。
- 原生 RAW 解码：使用 Core Image `CIRAWFilter` 解码 NEF 等常见相机格式。
- 一键去色罩：自动分析每通道黑白点、中间调与片基颜色，完成负片转正。
- 自动画幅识别：纯像素检测主体与片基内沿，保存画幅、Dmin/Dmax、片基色、采样数和置信度。
- 可检查分析：在大图上显示自动画幅边界，可随旋转/翻转同步，并支持一键重新分析。
- 非破坏手动画幅：直接拖动大图四边或使用精确滑杆修正自动识别，结果按照片保存，并可一键恢复原始自动画幅。
- 长条自动分帧：识别横向/竖向扫描中的纹理画格与低细节帧间隔，输出 2–24 个按阅读顺序排列的边界和置信度。
- 可视化手动分帧：原生 Liquid Glass sheet 可切换方向、格数、首尾留边、横向留边和帧间隔，并在长条上实时显示编号边界。
- 任意边界精调：自动或手动布局都可直接拖动所选画格四边，也可使用百分比滑杆精确调整，不会让相邻画格交叉。
- 分帧模板：内置 35mm 6 格、35mm 4 格和 120 3 格，可保存或删除自己翻拍机位的精调布局。
- 批量长条切片：多选同一机位的原长条后，一次将当前布局应用到全部来源。
- 无损虚拟画格：原长条永远保留，子画格只记录归一化裁切框；缩略图、去色罩、预览与全尺寸 JPEG/TIFF 导出使用同一边界。
- 齿孔保留：主画面与外圈片基分开处理，保留暖白齿孔，不裁切画面主体。
- 非破坏调整：曝光、对比度、高光、阴影、黑白色阶、色温和色调。
- 胶片型号建议：内置 Kodak Gold/Portra/ColorPlus/UltraMax、Fujicolor/Superia、CineStill 以及 Ilford HP5、Kodak Tri-X 等 12 个起点，可应用到单张或多选照片。
- 三向色彩分级：阴影、中间调和高光分别提供可拖动色轮，并保留色相/强度滑杆和辅助功能精调路径。
- 3D Cube LUT：导入 2–65 网格 `.cube` 文件，支持 DOMAIN_MIN/MAX 与三线性采样；LUT 只存一份，照片保存轻量引用。
- 主体蒙版调色：三向调色和 LUT 只作用于识别到的画幅，保留齿孔时不会改变边框与齿孔颜色。
- 全链路一致：胶片建议、三向调色和 LUT 同时进入缩略图、中央预览、批量处理、单张与批量全尺寸导出。
- 显影预设：内置自然暖调、清透日光、柔和人像、高对比街拍和中性扫描五种外观。
- 个人预设：存储当前显影参数，并支持 JSON 导入、导出、更新和删除。
- 预设批量应用：可一次更新整卷或多选照片，同时保留每张照片各自的旋转和翻转。
- 图库交互：接触印样表、底部胶片条、收藏、评分、搜索、直方图和元数据。
- 多胶卷管理：胶卷重命名、重新定位、移出图库，以及跨胶卷的全部照片、最近导入和最近编辑。
- 安全回收站：移入、恢复和清空都只操作图库记录，绝不删除磁盘原片。
- 离线原片恢复：保留断开连接的图库记录，并按文件名重新关联移动后的胶卷文件夹。
- 多选：⌘ 增减选择、Shift 连选、⌘A 全选，选择在接触印样和底部胶片条同步。
- 整卷工作流：所选/本卷批量去色罩，带进度、失败计数和取消。
- 大图预览：适合窗口、100–600% 缩放、放大后拖动、双击切换，以及未调整原片对比。
- 非破坏方向调整：90° 左右旋转与水平翻转，可随图库持久保存。
- 色彩管理导出：JPEG 与 8/16-bit TIFF 可选择 sRGB、Display P3 或 Adobe RGB (1998)，写入匹配的 ICC 配置并自动避免覆盖同名文件。
- 后台导出队列：单张和多选使用同一输出设置，可在独立渲染管线连续执行；任务固定保存当时的调整和 LUT 快照。
- 可靠任务状态：队列持久化到 `export-queue.json`，支持逐项/全部取消、失败重试、显示结果、清理历史，并在异常退出后自动恢复未完成任务。
- macOS 27 原生 Liquid Glass 界面。
- 已验证的跨平台核心：`JNLCore` 不依赖 AppKit、SwiftUI 或 Core Image，同一份画幅/片基算法已在 macOS 与 Windows Server 2022 上编译和运行通过。
- Windows 图像输入：WIC 原生读取 JPEG、PNG、TIFF 等内置格式，并自动使用系统已安装的 DNG/相机 RAW/HEIF/WebP 扩展。
- 确定性共享显影器：纯 Swift CPU 实现与 macOS 负片内核相同的反相、通道伽马、曲线、降饱和齿孔纸基规则。
- 统一图像坐标：显式区分 Core Image 与 WIC/PPM 的上下行顺序，所有画幅与齿孔区域都按左下角原点传递。
- Windows 桌面技术预览：原生 Win32 窗口左侧显示共享显影器的一键去色罩结果，右侧显示自动画幅、置信度、片基采样与 Dmin/Dmax。
- 跨平台验证器：`jnl-core-cli` 可运行自检和输出 PPM 转正图；Windows 额外支持 `analyze-image` 与 `develop-image`，44 项测试覆盖共享导出配方、调色/LUT、胶片建议、任意分帧几何、模板/显影预设文档与 WIC 像素解码。

## 运行与构建

需要 macOS 27 与 Swift 6.4 Command Line Tools。

```bash
./scripts/test-core.sh
xcrun swift run jnl-core-cli self-test
./scripts/build-app.sh release
open "Build/JiGuang Negative Lab.app"
```

当前构建是供本机使用的 ad-hoc 签名版本。面向其他 Mac 分发时，还需使用完整 Xcode、Apple Developer 证书和 notarization。

Windows 技术预览由 GitHub Actions 在 Windows Server 2022 上构建。解压后运行 `JiGuangNegativeLabWindows.exe`；当前已可验证原生文件输入、WIC 解码、JNLCore 分析和负片转正预览，但尚不等同于 macOS 完整图库/调整/导出界面。详见 [Windows 技术预览](docs/windows-preview.md)。

## 开发缓存

```bash
./scripts/clean-dev-cache.sh
```

脚本只清理 Swift 构建缓存和 JNL 自身缓存，不删除图库或原始底片。

## 路线图

1. 局部蒙版、区域白平衡与画幅内自动肤色保护。
2. 分帧模板导入/导出、按扫描机位自动推荐，以及批量中逐条自动识别模式。
3. 为 Windows 技术预览接入原生图库、长条分帧 UI、非破坏调整与高质量导出。

> Windows 当前已具备 WIC 图像/可选 RAW 输入、共享负片显影预览和原生窗口，但尚未达到可日常使用的完整图库与导出软件。

## 第三方资产

应用图标使用 MIT 许可的 Bootstrap Icons `film` 图标。完整声明见 [Support/ThirdPartyNotices.md](Support/ThirdPartyNotices.md)。

跨平台边界与当前限制见 [docs/cross-platform-core.md](docs/cross-platform-core.md)。
