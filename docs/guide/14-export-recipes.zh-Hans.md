# 导出
<!-- topic: export -->
## 导出照片
选中照片，选[导出当前照片](app:command/exportSelection)。

<!-- table: export -->
| 选项 | 可选 |
| --- | --- |
| 格式 | JPEG, TIFF |
| 位深 | 8, 16 |
| 色彩空间 | sRGB, Display P3, Adobe RGB (1998) |
| 冲印分辨率（dpi） | 200, 240, 300, 360, 600 |
<!-- end -->

- 发到网上：JPEG、sRGB。
- 存档或者继续修图：16 位 TIFF、Adobe RGB。
- JNL 不会放大照片。原片不够大时，按原片的大小导出。
- JPEG 只有 8 位。
- 还没有去色罩的和离线的照片会跳过，并列出来。

要在别的软件里调色，在“画面”中选“平光母片”。JNL 只为已去色罩的负片写出文件名以 `-flat.tif` 结尾的 16 位 TIFF。保留画框、裁剪、拉直、旋转和除尘，略去白平衡、影调、曲线、混色、调色、LUT、蒙版、黑白调色、锐化和留白。打开时保留嵌入的密度配置文件。将母片存成方案，切回“成品”选 JPEG，再勾选母片方案，即可一次导出两份。

下次用同样的设置，选[按上次设置导出](app:command/exportPrevious)。

<!-- topic: print-size -->
## 送去冲印
在导出设置里打开“冲印尺寸”，选纸张和 dpi，或者自己填写长边和短边。照片完整放进这张纸，不裁切；像素不够时会告诉你实际有多少 dpi。

<!-- topic: plans -->
## 导出方案
常用的设置可以存成方案，勾选几个就能一次导出几种规格。文件名可以用字段拼出来，例如胶卷名加帧号。

<!-- topic: queue -->
## 导出队列
[显示导出队列](app:command/exportQueue)可以看到进度和失败的原因。磁盘满了或硬盘断开时，队列会暂停，处理好以后可以继续。导出后又改过的照片，用[重新导出改过的照片](app:command/reexportChanged)。

如果同一路径下换成了另一个文件夹，JNL 会保留导出设置。请重新连接原来的磁盘后重试，或重新选择文件夹来确认新位置。确认替换前，请检查同名文件的处理方式。

单张原片离线时，其他照片会继续导出。[找回原片](topic:relink)后，重试失败的照片。如果导出位置断开，请重新连接磁盘，或给等待中的文件换个文件夹。如果只有最后保存队列这一步失败，请检查磁盘空间和写入权限，然后点“重试保存”。已导出的文件会保留。

<!-- topic: editor -->
## 用其他软件修图
[用其他软件修图](app:command/externalEdit)把照片存成 16 位 TIFF，在你选定的软件里打开。在那个软件里存储以后，JNL 里会自动更新，成品放在原照片旁边。

<!-- topic: share -->
## 快速分享
[拷贝照片](app:command/copyPhotos)以后，可以直接粘贴到聊天或邮件里。也可以把缩略图拖到其他程序。拷贝出去的图片不含位置、备注和相机信息。

<!-- topic: notify -->
## 完成时通知我
导出、去色罩或打印超过 20 秒，而你正在用其他软件时，系统会通知你。可以在[设置](app:settings)里关闭“后台完成时通知”。

<!-- topic: command-line -->
## 从命令行去色罩
在 macOS 上运行 `'/Applications/JiGuang Negative Lab.app/Contents/MacOS/jnl' --help`，在 Windows PowerShell 中运行 `& (Join-Path $env:LOCALAPPDATA 'Programs\JiGuang Negative Lab\jnl.exe') --help`。安装时不会更改 PATH。

把 `jnl develop scans --out prints --roll` 中的 `jnl` 换成上面的路径。这样会把 scans 里的照片当作同一卷，在条件允许时共用片基和白点，去色罩后把 JPEG 写入 prints，不打开图库。用 `jnl presets` 查看预设名称。只有加上 `--overwrite` 才会替换已有文件，原片始终保留。

按 Ctrl-C 可以取消，已导出的照片会保留。写脚本时可加上 `--json`，读到标准输出的最后一行即可看到汇总。诊断信息写到标准错误。如果接收端提前关闭管道，下一次写入时会停止处理。

<!-- topic: shortcuts-export -->
## 用快捷指令去色罩并导出
在 Mac 的快捷指令 App 中添加“去色罩并导出”，传入照片，选好导出文件夹，还可以选一个显影预设。导出的 JPEG 会传给下一个操作。已有同名文件时，那张照片不会导出。只要有一张失败，操作就会报错，已导出的照片会保留。

在 Windows 的 PowerShell 中运行[命令行](topic:command-line)并加上 `--json`，把每张成功照片的 `output` 路径传给下一条命令。
