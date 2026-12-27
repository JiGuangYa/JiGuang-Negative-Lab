# 画幅、拉直和裁剪
顺序很重要：先扶正，再框画幅，最后裁剪。JNL 也按这个顺序计算。

<!-- topic: frame -->
## 画幅
画幅是底片上真正有影像的那一块。它的外面是片边和灯光，不参与曝光和颜色的计算。

- [框到画格](app:command/fitFrame)会沿着画格边缘扶正，并把画幅对准画格。多数时候这一步就够了。
- 不准的话，选[手动微调画幅](app:command/editAperture)，拖动大图上的四条边。
- 想恢复自动识别，选[恢复自动画幅](app:command/automaticAperture)。
- [显示画幅边界](app:command/overlay)可以看到 JNL 认出的边缘。

<!-- topic: straighten -->
## 拉直
- [自动扶正](app:command/autoLevel)先找画面里的地平线和墙角，找不到时按画格边缘。
- [画线拉直](app:command/level)：沿着应该水平或垂直的线拖一下。
- [整卷自动扶正](app:command/levelRoll)先让你看每一张的结果，再决定扶正哪些。
- 相机和底片不平行，画面会变成梯形。用[拉直与梯形校正](app:panel/geometry)里的两个滑杆修正。

<!-- topic: crop -->
## 裁剪
去色罩以后按 `R`，或者选[裁剪](app:command/crop)。

- `X` 切换横竖，`O` 切换参考线，方向键微移，按住 Shift 移得更多。
- 按回车完成，按 Esc 放弃这一次裁剪。
- 比例里有 6×4.5、6×7、XPan 等底片画幅，也有常用的相纸比例。
- 裁剪不会丢掉画面，随时可以[清除裁剪](app:command/resetCrop)。

<!-- topic: sprockets -->
## 保留齿孔
在[画幅页](app:panel/sprockets)打开“保留齿孔”，导出时带上片边和齿孔。

在“画幅”页的“片边”选择“无”“原片”或“本卷”。例如，紧裁切的画格可以选本卷，再点“用一张带齿孔的画格…”选择同卷另一张完整 35 毫米负片；测量后没有片边的画格也会沿用这张片边。
