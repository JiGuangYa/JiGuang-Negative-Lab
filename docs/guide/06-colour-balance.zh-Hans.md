# 颜色和灰平衡
先让整卷大致正确，再调单张。

<!-- topic: grey -->
## 白平衡
- [白平衡](app:panel/whiteBalance)里的色温向右更暖，色调向右更偏洋红。
- [自动白平衡](app:command/autoBalance)比较同卷的照片，去掉它们共有的偏色。去色罩时默认就会做，可以调强度，也可以移除。
- [点选中性白平衡](app:command/neutralBalance)：点一处本来应该是灰色或白色的地方，比如水泥、白衬衫。不要点过曝的高光，也不要点带颜色的东西。

<!-- topic: grey-pair -->
## 亮部和暗部偏色不一样
过期胶片常常亮部偏黄、暗部偏蓝，只调色温总有一头不对。选[两点校灰](app:command/greyPair)，先后点一处暗的灰色和一处亮的灰色。结果写进红、绿、蓝三条曲线，灰点可以拖动。

<!-- topic: see-cast -->
## 看不出偏什么色
选[放大偏色](app:command/castView)。它把很淡的偏色放大给你看，并说明偏向哪种颜色。它只影响查看，不会改动照片。

<!-- topic: test-strip -->
## 试条：九格里挑一格
[试条](app:command/testStrip)把同一张照片的九种颜色或九种明暗排在一起。点更好的那一格，它会移到中间，再继续比较。按回车选用，按 Esc 放弃。

<!-- topic: match -->
## 让几张照片一致
- [按参考照片统一](app:command/matchReference)：先选中要改的照片，再预览最满意的一张。其他照片的明暗和冷暖会向它靠近，应用前可以先看效果。
- [整卷一致性](app:command/consistency)画出每一格与整卷的差别，不一致的可以一次选中。
- [光线分组](app:command/lightGroups)把光线相近的画格归在一起，适合一卷里既有室内又有户外。

<!-- topic: whites -->
## 整卷都没有白色
画面里没有白色，JNL 就不容易判断白点。[按整卷校正白点](app:command/rollWhites)使用同卷其他照片的白点。整卷都没有时，用[白点取自另一卷](app:command/whiteSource)，借用同型号胶卷的白点。先看三张照片的前后对比，再决定。

<!-- topic: faded -->
## 褪色的旧底片
[还原褪色](app:command/restoreFade)根据画面里的灰色，分别校正青、品红、黄三层染料。一起保存的照片褪色相近，可以一起处理。染料几乎褪完的，只能恢复一部分。

<!-- topic: tools -->
## 更多颜色工具
- [色调曲线](app:panel/curve)：可以直接在照片上拖动。
- [混色器](app:panel/mixer)：单独调整某一种颜色的色相、饱和度和明亮度。
- [三向调色](app:panel/grading)：给阴影、中间调和高光分别加一点颜色。
- [3D LUT](app:panel/lut)：导入 .cube 文件。
- [色卡校准](app:command/calibrate)：同一卷里拍过标准色卡，就能校准整卷的颜色。
- 显影页的“相纸响应”可以选中性、柔和或反差，模拟不同的彩色相纸。
