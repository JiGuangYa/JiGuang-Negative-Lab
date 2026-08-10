# JiGuang Negative Lab (JNL)

JNL 是一款面向数码相机胶片翻拍的原生 macOS 图库与负片显影工具。当前版本为 `0.6.0`，优先服务个人 Nikon NEF + 35mm 胶片翻拍流程。

## 已实现

- 链接式图库：导入 RAW、JPEG、PNG、HEIC 和 TIFF，不复制大型原片。
- 原生 RAW 解码：使用 Core Image `CIRAWFilter` 解码 NEF 等常见相机格式。
- 一键去色罩：自动分析每通道黑白点、中间调与片基颜色，完成负片转正。
- 自动画幅识别：纯像素检测主体与片基内沿，保存画幅、Dmin/Dmax、片基色、采样数和置信度。
- 可检查分析：在大图上显示自动画幅边界，可随旋转/翻转同步，并支持一键重新分析。
- 非破坏手动画幅：直接拖动大图四边或使用精确滑杆修正自动识别，结果按照片保存，并可一键恢复原始自动画幅。
- 齿孔保留：主画面与外圈片基分开处理，保留暖白齿孔，不裁切画面主体。
- 非破坏调整：曝光、对比度、高光、阴影、黑白色阶、色温和色调。
- 图库交互：接触印样表、底部胶片条、收藏、评分、搜索、直方图和元数据。
- 多胶卷管理：胶卷重命名、重新定位、移出图库，以及跨胶卷的全部照片、最近导入和最近编辑。
- 安全回收站：移入、恢复和清空都只操作图库记录，绝不删除磁盘原片。
- 离线原片恢复：保留断开连接的图库记录，并按文件名重新关联移动后的胶卷文件夹。
- 多选：⌘ 增减选择、Shift 连选、⌘A 全选，选择在接触印样和底部胶片条同步。
- 整卷工作流：所选/本卷批量去色罩，带进度、失败计数和取消。
- 大图预览：适合窗口、100–600% 缩放、放大后拖动、双击切换，以及未调整原片对比。
- 非破坏方向调整：90° 左右旋转与水平翻转，可随图库持久保存。
- 导出：单张或批量 JPEG/TIFF，自动避免覆盖同名文件。
- macOS 27 原生 Liquid Glass 界面。
- 已验证的跨平台核心：`JNLCore` 不依赖 AppKit、SwiftUI 或 Core Image，同一份画幅/片基算法已在 macOS 与 Windows Server 2022 上编译和运行通过。
- 跨平台验证器：`jnl-core-cli` 可读取 PPM 图像或运行自检，10 项单元测试覆盖自动/手动画幅、安全回退、全部方向坐标、旧图库持久化与文件适配。

## 运行与构建

需要 macOS 27 与 Swift 6.4 Command Line Tools。

```bash
./scripts/test-core.sh
xcrun swift run jnl-core-cli self-test
./scripts/build-app.sh release
open "Build/JiGuang Negative Lab.app"
```

当前构建是供本机使用的 ad-hoc 签名版本。面向其他 Mac 分发时，还需使用完整 Xcode、Apple Developer 证书和 notarization。

## 开发缓存

```bash
./scripts/clean-dev-cache.sh
```

脚本只清理 Swift 构建缓存和 JNL 自身缓存，不删除图库或原始底片。

## 路线图

1. 长条扫描的自动与手动分帧，以及多张底片的连续裁切工作流。
2. 特定胶片预设、LUT、区域色温和三向调色。
3. 完整颜色管理、16-bit TIFF 和导出队列。
4. 为 Windows 接入 RAW/TIFF 解码与共享显影内核，再建立原生图库界面。

> Windows 当前已完成核心算法与 CLI 的真实 CI 验证，尚未提供可日常使用的 Windows GUI 或 RAW 解码器。

## 第三方资产

应用图标使用 MIT 许可的 Bootstrap Icons `film` 图标。完整声明见 [Support/ThirdPartyNotices.md](Support/ThirdPartyNotices.md)。

跨平台边界与当前限制见 [docs/cross-platform-core.md](docs/cross-platform-core.md)。
