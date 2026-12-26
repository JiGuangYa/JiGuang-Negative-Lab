# 胶卷
<!-- topic: rolls -->
## 整理胶卷
- 边栏里一行就是一卷，在上面点右键可以看到所有操作。
- 胶卷多了，用[筛选胶卷](app:command/filterRolls)，也可以按年份或胶片型号分组。
- 照片放错了卷，选[移到胶卷](app:command/moveToRoll)，或者直接拖到边栏的另一卷上。
- 两卷混在一起，选中第二卷的第一张，再选[从这张起拆成新胶卷](app:command/splitRoll)。
- 磁盘上的原片都不会移动。

<!-- topic: stock -->
## 胶片型号
[胶片型号](app:command/filmStock)是一条记录，也可以在显影页应用它的建议。只填写型号不会改变画面。

<!-- topic: relink -->
## 找回原片
原片移动了，或者硬盘没有接上，照片会显示“离线”。调整都还在，但不能继续显影和导出。

- 先把硬盘接上。
- 换了文件夹，选[找回原片](app:command/findOriginals)，指给 JNL 新的位置。JNL 会逐张核对，对不上的跳过。

<!-- topic: remove-roll -->
## 移除和恢复
[从图库移除](app:command/removeRoll)先把胶卷放进回收站，调整都会保留，可以恢复整卷。清空回收站以后才真正删除记录，磁盘上的原片始终不动。

<!-- topic: earlier -->
## 恢复到以前
图库每天会留一份副本。选[恢复到以前](app:command/rollHistory)，按日期看看有多少张不同，再恢复这一卷。
