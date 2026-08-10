# JNL 0.7 Windows 技术预览

这是 JiGuang Negative Lab 的第一个 Windows 原生桌面切片，用于验证 Windows 图像输入、共享胶片分析和原生窗口链路。它还不是 macOS 版完整功能的移植。

## 运行

1. 完整解压 zip，不要只把 exe 单独拖出来。
2. 运行 `JiGuangNegativeLabWindows.exe`。
3. 点击“打开底片…”，选择一张支持的图像。
4. 窗口会显示尺寸、自动画幅、置信度、片基采样与 Dmin/Dmax。

Windows SmartScreen 可能提示这是未签名应用；当前技术预览尚未购买 Windows 代码签名证书。

## 图像格式

Windows 自带 WIC 解码器可读取 BMP、JPEG、PNG、GIF、ICO、TIFF、JPEG XR 与 DDS。DNG、NEF、CR2/CR3、ARW、RAF、RW2、ORF、HEIF 和 WebP 取决于系统是否安装对应的 Microsoft Store 或相机厂商 WIC 编解码器。

`jnl-core-cli.exe analyze-image <文件路径>` 可输出相同分析的 JSON，便于诊断。

## 当前限制

- 尚无负片转正预览或共享显影内核。
- 尚无胶卷图库、缩略图、评分、回收站或批处理。
- 尚无手动画幅界面、非破坏调整和导出。
- 技术预览为 x86_64 Windows 构建，未签名。

这些限制会在后续版本逐项收敛；macOS 完整工作流不受影响。
