# 导出方案

“文件 › 导出当前照片…”可选择 JPEG、TIFF 或 PNG、8/16 位、sRGB、Display P3 或 Adobe RGB。JPEG 固定 8 位。长边范围是 256 到 30000 像素，JNL 不会放大原片。

导出方案保存格式、位深、色域、长边、锐化、留白、命名模板和元数据。命名模板支持 `{name}`、`{roll}`、`{stock}`、`{seq}`、`{date}`、`{rating}`、`{camera}`、`{iso}`、`{frame}`、`{shot}`、`{sleeve}`、`{developer}` 和 `{push}`。

“按上次设置导出”复用上次确认的方案和位置。导出队列会在磁盘满、文件夹离线或不可写时暂停，修复后可以继续。替换文件会先写完整临时文件，失败时保留旧文件。

导出 JPEG 和 TIFF 可写拍摄日期到 EXIF 与 XMP。网页相册是本地 HTML，不联网，也不包含位置数据。
