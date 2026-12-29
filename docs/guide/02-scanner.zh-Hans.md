# 用扫描仪
<!-- topic: scanner -->
## 扫描软件怎么设置
- 按正片或原始方式扫描，不要让扫描软件去色罩。
- 关掉自动曝光、自动颜色和锐化。
- 存为 16 位 TIFF。JPEG 只有 8 位，大幅调整时天空可能出现断层。
- 画格四周留一点片边。
- 有红外通道的扫描仪，可以把红外通道一起存进 TIFF，JNL 用它来[除尘](10-dust.zh-Hans.md)。

已经由扫描软件转成正片的文件，请选[按反转片处理](app:command/treatAsSlide)，不要再去一次色罩。

<!-- topic: strips -->
## 一张扫描里有好几格
选[分割长条底片](app:command/split)。JNL 会找出每一格，也可以套用分帧模板，或者自己拖动边界。分割只记录画格的位置，原片不会被切开。

<!-- topic: formats -->
## 能打开哪些文件
- RAW：NEF、NRW、CR2、CR3、ARW、DNG、RAF、RW2、ORF、PEF。
- 图片：TIFF、JPEG、PNG、HEIC、HEIF、BMP。

在 Windows 上，新导入的线性 DNG 扫描件在裁切前会显示整张扫描的缩小预览。早先导入的照片沿用原来的预览范围，保留已有的显影效果。全尺寸导出仍然读取整张扫描。
