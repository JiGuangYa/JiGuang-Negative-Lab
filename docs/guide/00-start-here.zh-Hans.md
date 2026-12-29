# 五分钟得到第一张正片
JNL 把翻拍或扫描的底片变成正片。原片始终留在原处，JNL 不会改动它，每一步都能撤销。

1. 在“文件”菜单里选[导入胶片](app:command/importPhotos)，选中放底片照片的文件夹。也可以把文件夹直接拖进窗口。一个文件夹就是一卷。
2. 点一张照片，再选[去色罩](app:command/convert)。橙色消失，负片变成正片。
3. 画面歪了，或者露出片边，选[框到画格](app:command/fitFrame)。
4. 颜色偏了，打开[白平衡](app:panel/whiteBalance)移动色温和色调；太亮或太暗，在[基础调整](app:panel/tone)里移动曝光。
5. 选[导出当前照片](app:command/exportSelection)，确认格式和保存位置。

一张满意了，再选[全部去色罩](app:command/batch)处理其余的照片。

<!-- topic: window -->
## 认识窗口
- 左边是胶卷和相簿，旁边是接触印样，中间是大图，右边是检查器。
- 检查器分五页：显影、色彩、局部、画幅和信息。
- 找不到某个功能时，打开[命令面板](app:command/palette)，输入它的名字。不记得名字，就在这本手册里搜索。
- 点按手册里的蓝色文字，会显示对应的命令或面板，不会改动照片。

<!-- topic: undo -->
## 改错了怎么办
- 选[撤销](app:command/undo)，一次退回一步。整卷操作也只算一步。
- [撤销](app:command/undo)和[重做](app:command/redo)会显示下一步操作的名称。打开显影页的“历史记录”，可以在最近 200 步之间跳转。撤销后再做新的调整，会替换后面的步骤。
- [重置调整](app:command/reset)清掉这张照片的所有调整。负片会回到橙色的样子，再去一次色罩就行。
- 满意的照片可以[锁定显影](app:command/lock)，之后任何调整和整卷操作都不会改动它。
- 想试另一种效果，先[存储显影快照](app:command/saveSnapshot)，或者[创建虚拟副本](app:command/virtualCopy)，两种效果并存。
