# 照片不对劲
找到你看到的现象，按顺序试。

<!-- topic: cast -->
## 整张偏色
1. 确认片基取对了：在[转换](app:panel/conversion)里点“Dmin 片基”，再点画格外的片边。
2. 试[自动白平衡](app:command/autoBalance)，它需要同卷的其他照片。
3. 在灰色的地方用[点选中性白平衡](app:command/neutralBalance)。
4. 不确定偏什么颜色，打开[放大偏色](app:command/castView)。

<!-- topic: orange -->
## 还是橙色
- 照片还没有去色罩：选[去色罩](app:command/convert)。
- 照片被当成了反转片：选[按彩色负片处理](app:command/treatAsNegative)，再去色罩。
- 取样点到了画面里：在“转换”里选“恢复自动”，或者重新取一次片基。

<!-- topic: blue-shadows -->
## 暗部发蓝或发绿
1. 用[两点校灰](app:command/greyPair)，在暗部和亮部各点一处灰色。
2. 底片很薄时，暗部几乎没有影像，颜色本来就不可靠。在[基础调整](app:panel/tone)里把“黑色色阶”调低，让它沉下去。
3. 用[三向调色](app:panel/grading)给阴影加一点相反的颜色。

<!-- topic: flat -->
## 发灰、没有反差
1. 看看[画幅](app:panel/aperture)里有没有混进片边或灯光，选[框到画格](app:command/fitFrame)。
2. 把“白点余量”调回 1。
3. 提高[基础调整](app:panel/tone)里的“对比度”，调低“黑色色阶”。
4. 黑白照片换高一点的[相纸号数](app:panel/monochrome)。

<!-- topic: dark -->
## 太暗或太亮
1. 移动[基础调整](app:panel/tone)里的“曝光”。
2. 整卷忽明忽暗，用[整卷一致性](app:command/consistency)找出不一样的画格。
3. 打开了整卷共用密度范围时，暗的画格会保持暗。选[单独计算片基与密度范围](app:command/ownRange)。

<!-- topic: sky -->
## 天空一片白
1. 调低[基础调整](app:panel/tone)里的“高光”和“白色色阶”。
2. 加大“白点余量”。
3. 用线性渐变的[局部蒙版](app:panel/local)只压暗天空。
4. 打开[溢出警告](app:command/clipping)。如果翻拍时就过曝了，只能重新翻拍。

<!-- topic: bands -->
## 条纹、断层
- 平行的亮暗条纹多半是灯的频闪：用更慢的快门重拍，并做一次[翻拍光源体检](app:command/lightCheck)。
- 天空出现一层一层的断层：改用 RAW 或 16 位 TIFF，少用 8 位 JPEG。

<!-- topic: corners -->
## 四角发暗或偏色
给这一卷加上[平场](topic:flat-field)。

<!-- topic: wrong-frame -->
## 画幅框错了
1. 选[框到画格](app:command/fitFrame)。
2. 还不对，选[手动微调画幅](app:command/editAperture)，拖动四条边。
3. 边缘很暗的夜景最容易认错，手动最快。

<!-- topic: soft -->
## 不清晰
预览还在载入时会先显示小图，等一下再看。选[实际像素（100%）](app:command/actualPixels)检查颗粒。颗粒也糊，说明翻拍时没有对准焦，需要重拍。

<!-- topic: disabled -->
## 滑杆不能动
- 照片离线：看[找回原片](topic:relink)。
- 照片锁定：检查器顶部有“解锁”。
- 照片在回收站：先恢复到图库。
- 正在排队去色罩：稍等一会儿。

<!-- topic: report -->
## 还是解决不了
选[显示诊断日志](app:command/revealLog)，把日志附在反馈里。日志不含照片和文件夹的名称，只留在你的电脑上，JNL 不会自己发送。
