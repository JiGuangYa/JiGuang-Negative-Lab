# 备份和换电脑
<!-- topic: backup -->
## 哪些东西需要备份
- 原片：由你自己保管，JNL 的备份不包含它。请至少再存一份到另一块硬盘。
- 图库：所有的调整、评分、记录和相簿。

在[设置](app:settings)的“图库”里选择备份文件夹，最好在另一块硬盘上。JNL 每天会备份图库、显影预设、分帧模板、LUT、相簿、翻拍台设置和导出队列。想立刻备份，选[现在备份](app:command/backupNow)。

<!-- topic: new-computer -->
## 搬到新电脑
macOS 和 Windows 的图库格式相同，可以互相搬。

1. 在旧电脑上选[现在备份](app:command/backupNow)，等它说核对完成。
2. 把备份文件夹和原片拷到新电脑。
3. 在新电脑上安装 JNL，选[从备份文件夹恢复](app:command/restoreArchive)，选中带日期的那个文件夹。
4. 退出并重新打开 JNL。
5. 选[找回原片](app:command/findOriginals)，选中原片的新位置。

恢复以前，JNL 会先保留当前图库的副本。

<!-- topic: damaged -->
## 图库打不开
JNL 会先问你，不会直接覆盖。你可以从最近的备份恢复，也可以先以只读方式打开看看。损坏的文件会留下一份副本。
