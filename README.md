# JiGuang Negative Lab (JNL)

JNL 是一款面向数码相机胶片翻拍的跨平台图库与负片显影工具。当前版本为 `0.27.0`：新增联机翻拍、色调曲线、密度计与分区、整卷自动扶正、逐格拍摄记录表、自定义智能相簿、胶片年鉴、网页相册、导出方案和输出锐化。0.26.1：新增显影快照与虚拟副本、拉帘与并排对比、全屏灯箱看片、整卷一致性分析、可打印的接触印样、画廊留白、黑白滤镜与暗房调色、配方卡，以及高光 / 暗部溢出警告；按胶片摄影者的习惯重做了裁剪、缩放、筛片和数值输入的手感（[30 项使用习惯测试](docs/usability.md)）。0.25.0：首个 Windows 11 版本与 macOS 同步发布，同一版本号、同一个 GitHub Release，两端 313 项功能逐项对齐，共用图库格式、显影引擎和导出配方；Windows 版采用 Fluent 2 界面与云母、玻璃材质，支持 WIC/LibRaw 高精度解码与 ICC 色彩管理、按用户安装和签名自动更新，Mac 发布页另提供带安装说明的 DMG。0.24.0：放大查看可达到原片分辨率（停下后按需渲染可见区域，⌥⌘0 查看实际像素），细节层只来自与当前预览相同的原片与显影输入；整卷导出内存不再持续上涨（24 张 6000×4000 导出的峰值从 5.7 GB 降到 1.5 GB，也更快），TIFF 文件与 0.23 逐字节相同；补上可重复的性能基准，以及用模拟彩负、独立色卡参考值和 CIEDE2000 标准数据校验的色彩准确性测试。0.23.0：大图除尘按实际碰到的区域分块，内存大幅下降，拉直后跨块的笔迹不再漏修；同一图库只由一个 JNL 保存，图库文件夹被移动或替换后停止写入，备份状态可见，LUT、预设和模板写入成功才生效；导出所需的显影步骤失败时停止并点名，不再写出少一步的成品；重新定位核对拍摄时间、相机和平场，无法确定的保持离线；发布核对构建提交、应用标识和更新公钥。0.22.0：白色色阶、黑色色阶与正向高光成为真正独立的色阶控件（旧照片渲染不变，调整这些滑杆时才改用新曲线），直方图按显示编码值统计；新导入的相机 RAW 按方向标记只转正一次，每卷可改为忽略方向标记（翻拍台）；新的径向蒙版在线性光下调整曝光；导出先写临时文件再独占提交，不再覆盖或误删同名文件，并支持 exFAT/FAT32 与网络共享；修正右键与选择落到别的照片、保存失败后丢失修改、读不出的预设/模板/LUT 目录被覆盖、导出队列与重新定位、除尘分组互相覆盖、RAW 长条虚拟画格分辨率、平场边缘、色卡透视等一批问题；此前已有自动画幅与平场的方向修正、Swift Observation 数据流（只重绘读取变化数据的视图）、从 apps.jiguang.fun 自动更新、原生 Liquid Glass 界面、全图库撤销/重做、拷贝粘贴显影设置、色标与筛选、单键快捷键、分享尺寸导出、除尘与按比例裁剪；Windows 继续共享密度显影、平场、设置同步与导出配方的数据模型和持久化契约。

## 已实现

### macOS 原生 Liquid Glass 工作区

- 单窗口三栏 `NavigationSplitView`：来源列表（图库、胶卷、智能相簿、回收站，带数量徽标）、可调缩略图大小的接触印样、大图预览；原生检查器栏与统一 Liquid Glass 工具栏，工具栏内置搜索（文件名、胶卷名、胶片型号）。
- 检查器分为显影、色彩、局部、画幅、信息五页；直方图置顶；滑杆双击恢复默认值。
- 预览悬浮玻璃控制条：上一张/下一张、旋转/翻转、缩放、评分、色标、收藏；触控板双指平移放大的照片，⌘ 滚动或鼠标滚轮缩放；放大停止后按屏幕像素重新渲染更清晰的细节图，超过 4096 px 时只渲染可见区域，最高到原片分辨率；“显示 › 实际像素（100%）”（⌥⌘0）一步缩放到 1:1，缩放比例以实际像素的百分比显示，回到适合窗口即释放。
- 深色（默认）、浅色、跟随系统三种外观，颜色全部为系统语义色并跟随强调色；可选底部胶片条（⌥⌘F），边栏与检查器均可收起。
- 全图库撤销/重做，连续拖动合并为一步；拷贝/粘贴/选择性粘贴显影设置（⇧⌘C、⇧⌘V、⌥⇧⌘V）。
- 真实色标（六色）、评分/色标/收藏/显影状态筛选、六种排序。
- 单键快捷键：← → 浏览、0–5 评分、6–9 色标、. 或 P 收藏、↑ ↓ 按行移动、`\` 对比原片（按住时松开即返回）、Z 缩放、R 裁剪、Q 除尘，输入文字时不拦截；完整列表见“帮助 › 快捷键”（⌘/）。
- 访达“打开方式”、拖到程序坞图标导入；程序坞图标显示导出队列待处理/失败数。
- 对比与版本：Y 拉帘查看显影前后、C 并排比较两张照片；⌘S 存储显影快照，⌘' 创建共用底片的虚拟副本。J 标出死白与死黑。
- 灯箱看片（F）：全屏纯黑或中性灰底色，A / D 切换、数字键评分并自动前进，按住空格用放大镜检焦，S 自动放映。
- 整卷一致性（⇧⌘K）：以折线、柱形和色条逐格对比片基密度、相对曝光与光线色温，一键选中异常画格。
- 联机翻拍（⌘T）：监视相机联机软件保存照片的文件夹，每拍一张就自动导入、去色罩，并沿用上一张的显影设置和底片朝向。RAW + JPEG 只取 RAW，硬盘断开后重新接上会继续接收。
- 密度计（D）：指针处显示 RGB、明度、分区和片基以上密度，可留 8 个取样点；直方图下方按 0–X 区统计画面，点按分区可在照片上标出。
- 手感：裁剪框抓哪儿停哪儿，框外拖动即拉直，方向键微移，Esc 放弃整次裁剪；双击在指针处 100% 检焦，切换照片保留倍率，按住空格随时拖动画面；滑杆数值可直接输入。
- 自动更新：启动 5 秒后和每 4 小时检查 apps.jiguang.fun，下载并核对 Ed25519 签名、bundle ID、build 与代码签名后，在接触印样上方提示“已下载 · 退出时自动安装”，退出时原子替换，也可“重新启动以更新”；菜单“JNL › 检查更新…”可手动检查。详见 [自动更新](docs/auto-update.md)。

### Windows 11 工作区

- 与 macOS 版功能一致：图库、胶卷、智能相簿、接触印样、五页检查器、除尘、蒙版、裁剪拉直、色卡校准、长条分帧、预设、LUT、平场、选择性粘贴、导出队列和自动更新都在 Windows 上可用。`parity/features.json` 登记的 504 项功能在两个平台上逐项标记并有测试覆盖，缺一边就不能发布。
- 按 Windows 11 自带应用的新设计实现：Fluent 2 控件与间距、Mica 窗口背景、Acrylic 弹出层、Segoe UI Variable、Fluent 系统图标、跟随系统强调色与深浅色，标题栏与菜单、常用命令合为一行并保留系统贴靠布局；照片上方的控制条是随画面明暗调整的浮动液态玻璃。支持高分辨率缩放与键盘操作。
- 与 macOS 共用同一份 Swift 图库与编辑逻辑（`JNLStudio`）和便携渲染器（`JNLRender`），界面由 Win32 宿主、WebView2 与 React 呈现；同一编辑在两端的画面差异受色差预算约束（平均 ΔE00 ≤ 1.0，p99 ≤ 3.0）。
- 高精度读取：WIC、Little CMS 与 LibRaw 解码 8/16-bit TIFF、PNG、JPEG、HEIF、AVIF、WebP 与相机 RAW，转换内嵌 ICC，读取红外除尘通道、RAW 方向与拍摄信息。
- 流式导出：TIFF、JPEG 与 PNG 分块写出，可选 sRGB、Display P3 或 Adobe RGB 并内嵌 ICC、目录 XMP，JPEG 保留原片拍摄 EXIF。
- 按用户安装（无需管理员权限）或使用便携 zip；安装包注册“打开方式”而不改默认程序，卸载时保留图库。已安装的副本从 apps.jiguang.fun 下载经 Ed25519 签名核对的安装包自动更新。

### 两个平台同步

- 一次提交、一个版本号、一个标签、一个 GitHub Release 同时发布 macOS 与 Windows 版。功能逻辑、选项列表、撤销、导出队列和更新流程写在共享 Swift 模块里，两端只负责呈现。
- 新功能必须在同一个 PR 里同时落地两端：在 `parity/features.json` 登记，在 macOS 与 Windows 代码中标记并引用测试；`scripts/check-parity.mjs --strict` 在 CI 与发布预检中把关。Windows 界面使用的 TypeScript 接口由 Swift 类型生成，不手写。
- 每次推送都由 GitHub Actions 分别在 macOS 与 Windows 上构建和测试；发布前要求同一提交的 Windows 工作流通过。贡献规则见 [AGENTS.md](AGENTS.md)，架构约定见 [跨平台架构](docs/cross-platform-architecture.md)。

### 显影与图库

- 链接式图库：导入 RAW、JPEG、PNG、HEIC 和 TIFF，不复制大型原片。
- 原生 RAW 解码：使用 Core Image `CIRAWFilter` 解码 NEF 等常见相机格式。新导入的 RAW 按传感器坐标解码，相机方向标记变为照片的初始旋转/镜像；胶卷右键菜单可选“忽略方向标记（翻拍台）”，此前导入的照片保持原样。
- 翻拍平场校正：从同一相机/镜头/光圈/对焦/灯箱机位拍摄的无胶片参考图生成低频逐通道增益图，修正暗角和灯面色彩不均。配置随胶卷持久化，可启停、替换或移除。
- 非破坏平场契约：保留原片，在虚拟画格裁切前应用整幅平场；缩略图、预览与导出使用同一修订，导出队列保存入队时的平场快照。
- 一键密度显影：默认在线性 RGB 中根据片基 Dmin 与最大密度 Dmax 计算相对光学密度，经指数相纸曲线转正；也可切换到 `0.14 兼容` 显影。
- Float32 线性分析：保留 8-bit 以下的高密度暗部信号，并稳健过滤异常数值、灰尘与中性高亮齿孔。
- 色卡校准：用本卷拍下的 24 色 ColorChecker 拟合串色矩阵与三通道反差，修正胶片与相机的串色，可调强度并同步整卷。
- 双锚点标定：macOS 可直接在未转正的线性原图上点取片基 Dmin 和全曝光片头 Dmax，并将去除空间坐标的实测 RGB 参考同步到固定机位的同卷底片。
- 稳健的自动锚点：只有贴着图像边缘、均匀且比画面内任何像素都亮的外圈才算片边，紧裁切扫描中的天空、草地或灰背景不会被当作片基；没有片边的画格自动沿用同卷、同一翻拍设置下至少两张一致的片边画格的片基（自动参考，不写入手动标定），都没有时检查器明确提示取样 Dmin。画面最亮处是大面积彩色高光（如晚霞）且有同样明亮的中性高光时，白点改用该中性高光；小块白色和平滑的肤色、天空渐变不会改变白点。
- 自动画幅识别：纯像素检测主体与片基内沿，保存画幅、自动密度锚点、片基色、采样数和置信度。
- 可检查分析：在大图上显示自动画幅边界，可随旋转/翻转同步，并支持一键重新分析。
- 非破坏手动画幅：直接拖动大图四边或使用精确滑杆修正自动识别，结果按照片保存，并可一键恢复原始自动画幅。
- 长条自动分帧：识别横向/竖向扫描中的纹理画格与低细节帧间隔，输出 2–24 个按阅读顺序排列的边界和置信度。
- 可视化手动分帧：原生 Liquid Glass sheet 可切换方向、格数、首尾留边、横向留边和帧间隔，并在长条上实时显示编号边界。
- 任意边界精调：自动或手动布局都可直接拖动所选画格四边，也可使用百分比滑杆精确调整，不会让相邻画格交叉。
- 分帧模板：内置 35mm 6 格、35mm 4 格和 120 3 格，可保存或删除自己翻拍机位的精调布局。
- 批量长条切片：多选同一机位的原长条后，一次将当前布局应用到全部来源。
- 无损虚拟画格：原长条永远保留，子画格只记录归一化裁切框；缩略图、去色罩、预览与全尺寸 JPEG/TIFF 导出使用同一边界。
- 齿孔保留：外圈片基与暖白齿孔在全部全局、局部、调色与 LUT 之后最终合成，不受主画面调整污染，也不裁切主体。
- 非破坏调整：曝光、对比度、高光、阴影、白色色阶与黑色色阶（独立的白点/黑点曲线，正向高光提亮中高调）、色温和色调；直方图按预览显示的编码值统计。
- 区域白平衡：在主体画幅内点选有细节的中性灰/白区域，保存中性点、采样颜色、RGB 增益与可调强度。
- 径向局部校正：每张照片最多 8 个可羽化椭圆蒙版，可直接拖动中心和半径，并独立调整曝光（新蒙版为线性光下的真实 EV，±4；旧蒙版保持原外观并标为“旧版”）、对比度、饱和度、冷暖与绿/洋红。
- 自动肤色保护：本机按像素色域保护局部色彩、三向调色与 LUT，不做人脸识别，也不削弱局部曝光和对比度。
- 除尘：点按灰尘自动在附近取样修复，拖动可沿划痕或发丝涂抹，可手动选源；每个除尘点可调半径、羽化、不透明度，并在“修复”和“仿制”之间切换。修复在转正前的线性负片上进行，随旋转、拉直、梯形与裁剪变换，预览、缩略图与导出一致。
- 自动除尘：带红外第四通道的扫描直接用红外通道定位灰尘、发丝与划痕（类似 ICE）并立即修复为可逐个检查、删除的除尘点；黑白银盐胶片不透红外，红外通道显示的是画面本身时会被识别并拒用。没有可信红外时使用保守的可见光检测，结果只作为候选，确认后才修复。灵敏度可调。
- 裁剪：原始、3:2、4:3、5:4、1:1、16:9、6:7 与自由比例，横竖切换、三分法网格与拖柄；裁剪在拉直与梯形之后、位于画幅内，随导出生效。保留齿孔时保持片边并以边框色遮挡裁去的画面，关闭时直接输出裁剪后的画面。
- 安全空间坐标：局部点位、蒙版与除尘点会随裁切、旋转和翻转正确映射；不会被预设或长条虚拟画格错误跨片复用，除尘点与裁剪也只在选择性粘贴中显式勾选时复制。
- 自动扶正：在画面中寻找地平线与墙角，找不到时按底片画格边缘扶正（⌘L）；整卷先逐格预览再一次应用（⇧⌘L），可一次撤销。
- 色调曲线：RGB 总曲线与红、绿、蓝单色曲线，附四种样式；黑白照片只用总曲线，不会染色。
- 拍摄记录表：逐格记录帧号、日期、光圈、快门、镜头、地点和备注，支持 CSV 导入导出、倒序编号与向下填充，可用于搜索、排序、文件名、边框说明和 XMP。
- 自定义智能相簿与胶片年鉴：按评分、型号、机身、镜头、日期等条件自动收集照片；按年或按月统计卷数、张数、留用率和常用器材。
- 胶片型号建议：内置 Kodak Gold/Portra/ColorPlus/UltraMax、Fujicolor/Superia、CineStill 以及 Ilford HP5、Kodak Tri-X 等 12 个起点，可应用到单张或多选照片。
- 三向色彩分级：阴影、中间调和高光分别提供可拖动色轮，并保留色相/强度滑杆和辅助功能精调路径。
- 黑白与暗房调色：黄、橙、红、绿镜头滤镜，硒调、棕褐调、冷调与纸基色温；不改变中性灰。
- 配方卡：把当前显影做成带照片、参数和二维码的卡片，或拷贝一行 `jnl-recipe:` 链接；导入时可粘贴链接或直接读取卡片图片，应用前可对比。
- 3D Cube LUT：导入 2–65 网格 `.cube` 文件，支持 DOMAIN_MIN/MAX 与三线性采样；LUT 只存一份，照片保存轻量引用。
- 主体蒙版调色：三向调色和 LUT 只作用于识别到的画幅，保留齿孔时不会改变边框与齿孔颜色。
- 全链路一致：胶片建议、三向调色和 LUT 同时进入缩略图、中央预览、批量处理、单张与批量全尺寸导出。
- 显影预设：内置自然暖调、清透日光、柔和人像、高对比街拍和中性扫描五种外观。
- 个人预设：存储当前显影参数，并支持 JSON 导入、导出、更新和删除。
- 预设批量应用：可一次更新整卷或多选照片，同时保留每张照片各自的旋转和翻转。
- 图库交互：接触印样表、底部胶片条、收藏、评分、搜索、直方图和元数据。
- 多胶卷管理：胶卷重命名、重新定位、移出图库，以及跨胶卷的全部照片、最近导入和最近编辑。
- 安全回收站：移入、恢复和清空都只操作图库记录，绝不删除磁盘原片。
- 离线原片恢复：保留断开连接的图库记录，并按文件名重新关联移动后的胶卷文件夹。
- 多选：⌘ 增减选择、Shift 连选、⌘A 全选，选择在接触印样和底部胶片条同步。
- 整卷工作流：所选/本卷批量去色罩，带进度、失败计数和取消。
- 大图预览：适合窗口、100–600% 缩放、放大后拖动、双击切换，以及未调整原片对比。
- 非破坏方向调整：90° 左右旋转、水平翻转、任意角度拉直（滑杆或沿地平线画线）与垂直/水平梯形校正（修正翻拍时相机与底片不平行），自动裁去空白区域，可随图库持久保存。
- 色彩管理导出：JPEG 与 8/16-bit TIFF 可选择 sRGB、Display P3 或 Adobe RGB (1998)，写入匹配的 ICC 配置并自动避免覆盖同名文件；可限制长边（6000–1080 px，绝不放大），全分辨率渲染后 Lanczos 降采样；默认写入评分、色标、标题与胶片信息的 XMP 元数据，并支持 {name}/{roll}/{stock}/{seq}/{date}/{rating} 命名模板。
- 画廊留白：导出时为照片加上纯白、暖白或炭黑留边，可选等宽、4:5、1:1 或拍立得版式，并印上胶片型号、机身、镜头和帧号。
- 导出方案：把格式、尺寸、色域、锐化、留白和文件名存为方案，一次为每张照片写出多种规格，每个方案可存入各自的子文件夹。
- 输出锐化：按屏幕、光面相纸或绒面相纸选择轻、标准、强三档，在缩放之后进行，不放大颗粒。
- 网页相册：把整卷或所选照片做成可直接发送的单个 HTML 文件，或带照片的文件夹；不联网，不含 EXIF 与位置信息。
- 接触印样：整卷按 35mm 5×7、6×6 或 120 3×4 排在 A4 或 8×10 英寸相纸上，带齿孔与边字，输出 300/600 ppi 的 PDF、JPEG 或 TIFF。
- 拍摄档案：按卷记录胶片机身、镜头、设定感光度和备注，可搜索，也可写入文件名和 XMP。
- 后台导出队列：单张和多选使用同一输出设置，可在独立渲染管线连续执行；任务固定保存当时的调整和 LUT 快照（相同快照只存一份）。成品先写入目标文件夹的临时文件再独占提交，重名自动另取名，意外退出后按任务标记认领，不覆盖或删除其他文件。
- 可靠任务状态：队列持久化到 `export-queue.json`，支持逐项/全部取消、失败重试、显示结果、清理历史，并在异常退出后自动恢复未完成任务。
- 图库安全：只链接原片；`library.json` 无法读取时保持原文件不动并进入写保护，可从每日 `library.backup.json` 恢复、开始新图库（先保留原文件副本）或只读打开；编辑合并为原子写入并在退出前落盘。
- 已验证的跨平台核心：`JNLCore` 不依赖 AppKit、SwiftUI 或 Core Image，同一份画幅/片基算法在 macOS、Windows Server 2025 与 Windows 11 上编译和运行通过。
- 确定性共享显影器：纯 Swift CPU 实现同一密度归一化、可选去串扰矩阵、相纸曲线与旧版兼容路径。
- 统一图像坐标：显式区分 Core Image 与 WIC/PPM 的上下行顺序，所有画幅与齿孔区域都按左下角原点传递。
- 交互内存边界：预览取消采用 latest-wins，Core Image 不保留跨帧中间纹理；缩略图真实降采样至 240 像素并使用 384 项 LRU；照片位置索引、可见列表、侧栏计数与原片在线状态均有缓存。
- 跨平台验证器：`jnl-core-cli` 可运行自检和输出 PPM 转正图；180 项共享测试包含色彩准确性矩阵（4 类模拟彩负 × 6 档曝光 × 3 种光源）与独立的色卡参考值、CIEDE2000 标准数据，以及色阶曲线、线性局部曝光、传感器坐标平场与分帧模板坐标、裁剪比例与拖柄几何、除尘修复/自动选源/红外与可见光检测、色卡校准、梯形与拉直几何、导出命名模板、设置同步、平场校准/量化/行序/兼容性、密度显影、Float32 分析、非循环 C-41 模拟下的片边校验/同卷片基/无色卡渐变/彩色高光白点、旧 JSON 兼容、局部调整、导出配方与长边、调色/LUT（含解码校验与 Resolve 输入范围）、平场方向迁移与分帧几何；Windows 另有 WIC/LibRaw 解码、流式导出、更新签名与宿主桥接测试。macOS 另有无界面的图库存储诊断，覆盖撤销/重做、拷贝粘贴、筛选、导航、回收站、延迟保存、同卷片基共享、除尘点与裁剪编辑、损坏图库恢复、渲染与取样的时序、导出中断恢复、旧平场迁移、选择与右键操作的对象、保存失败与读不出的侧文件、重新定位、导出文件归属与 exFAT/FAT32 磁盘映像上的实际导出、后台保存、RAW 方向选项、单写者锁与锁失效、必要渲染步骤逐个失效、分块除尘的取消/读回失败/补丁接缝、拖动取消，可见区域细节与同比例整图的逐像素一致、细节与预览的渲染指纹和原片身份、整卷导出的内存增长，以及哪些图库变化会让哪些视图重绘（Observation）。`scripts/perf-benchmark.sh` 另可测量整卷导出、连续预览、大图库、超大图除尘与放大的耗时和内存（见[性能基准](docs/performance.md)）。

## 运行与构建

需要 macOS 27 SDK 与能读取 Swift tools 6.3 包的工具链；当前本地验证使用 macOS 27 与 Apple Swift 6.4 Command Line Tools。

```bash
./scripts/test-core.sh
xcrun swift run jnl-core-cli self-test
./scripts/build-app.sh release
open "Build/JiGuang Negative Lab.app"
```

正式候选包先运行发布预检。默认要求 Git 工作树干净，但仅在 GitHub tag 构建或显式给出 `--require-tag` 时要求 `v<VERSION>` 标签：

```bash
./scripts/release-preflight.sh --with-public-fixtures
./scripts/release-preflight.sh --with-public-fixtures --real-raw /path/to/private-sample.NEF --require-tag
./scripts/package-release.sh
./scripts/publish-update.sh [release-notes.txt]
```

`package-release.sh` 自动强制公开样片、annotated tag、完整预检与独立 SHA-256 文件，并生成 zip 和安装用的 `.dmg`：打开后把应用拖到 Applications 即可安装，里面附《安装说明》（做法见 [发布与 macOS CI](docs/releasing.md#installer-disk-image)）。`--allow-dirty` 只是本地诊断的显式逃生口，不应用于正式发布。完整策略见 [发布与 macOS CI](docs/releasing.md)。

`CFBundleVersion` 由 `build-app.sh` 按 `git rev-list --count HEAD` 写入，只增不减，自动更新据此判断新旧；版本号仍以 `VERSION` 为准。`publish-update.sh` 把打好的包签名并上传到更新服务器，已安装的副本随后自动更新，并把 `.dmg` 放到 apps.jiguang.fun 下载按钮指向的固定地址；步骤、签名密钥与备份见 [自动更新](docs/auto-update.md)。

发布诊断不依赖私人底片。下载固定版本与哈希的 CC0 紧凑样片后，`test-core.sh` 会默认使用真实 Kodak Ektar 100 负片扫描：

```bash
./scripts/fetch-public-fixtures.sh
./scripts/test-core.sh
```

GPU 显影使用预编译的 Metal Core Image 内核（`Sources/JNLApp/Kernels/JNLKernels.ci.metal`，`[[stitchable]]`）。仓库提交了编译好的 `JNLKernels.metallib`，SwiftPM 把它直接嵌入二进制，因此只有 Command Line Tools 也能构建与测试；运行时不再从内核语言源码编译内核（Core Image 仍会把预编译的 Metal 库编译为 GPU 指令）。`test-core.sh` 与 `build-app.sh` 会先用 `JNLKernels.sha256` 确认 metallib 与源码一致。修改内核需要 Xcode 的 Metal Toolchain，重新编译后用全管线逐像素对比确认与基线一致：

```bash
xcodebuild -downloadComponent MetalToolchain
./scripts/build-metal-kernels.sh
./scripts/gpu-render-parity.sh --baseline main --with-public-fixtures
```

`gpu-render-parity.sh` 分别从基线修订和工作树编译同一渲染工具，对合成齿孔条、ColorChecker 校准、平场、创意调整与 CC0 样片共 32 个预览/16-bit TIFF 输出逐像素比较，任一差异超过 1/255 即失败。

`./scripts/fetch-public-fixtures.sh --full` 只用于手动或夜间内存验证；下载文件位于被 Git 忽略的 `Tests/.fixture-cache` 中。素材来源、许可与校验值见 [Tests/Fixtures/README.md](Tests/Fixtures/README.md) 和 [Tests/Fixtures/manifest.json](Tests/Fixtures/manifest.json)。

公开 fixture 用于解码、通道、Float32 统计与已知数学变换回归；它们不是 JNL 对不同相机/RAW 组合的色度准确性认证。`--real-raw` 只能证明该文件在当前 Core Image/OS 解码栈上完成工程流程。

当前构建是供本机使用的 ad-hoc 签名版本。面向其他 Mac 分发时，还需使用完整 Xcode、Apple Developer 证书和 notarization。

Windows 版由 GitHub Actions 在 Windows Server 2025 上构建、测试并打包；标签构建把安装包 `JiGuang-Negative-Lab-<版本>-Windows-x64-Setup.exe` 与便携版 `JiGuang-Negative-Lab-<版本>-Windows-x64.zip`（各带 `.sha256`）附到同一个 GitHub Release，`publish-windows-update.sh` 再把这个安装包发布到 Windows 更新源。需要 Windows 10 1809 或更新版本与 WebView2 运行时（安装包会自动补装）。在 Windows 上构建（PowerShell 7、Swift 6.3 或更新、Visual Studio C++ 生成工具与 Windows 11 SDK、Node 与 pnpm）：

```powershell
./packaging/windows/codecs.ps1
./packaging/windows/resources.ps1
(cd ui; pnpm install --frozen-lockfile; pnpm build)
swift build -c release
./packaging/windows/package.ps1
```

完整说明见 [Windows 版](docs/windows.md) 与 [Windows 界面开发](docs/windows-ui.md)。当前 Windows 构建未做 Authenticode 签名，首次运行时 SmartScreen 可能提示。

macOS GitHub Actions 使用两层托管门禁：`macos-26` 运行可移植核心，`xcode-27` 使用 macOS 27 SDK 编译 app。由于 `xcode-27` 当前宿主仍是 macOS 26，完整 AppKit/Core Image 运行诊断只在本地 macOS 27，或开启仓库变量 `JNL_ENABLE_MACOS27_SELF_HOSTED=true` 后的自托管门禁中执行。

## 开发缓存

```bash
./scripts/clean-dev-cache.sh
./scripts/clean-dev-cache.sh --swiftpm
./scripts/clean-dev-cache.sh --build-products --keep-fixtures
./scripts/clean-dev-cache.sh --all
```

默认清理 `.build`、JNL 自身缓存、公开 fixture 缓存与项目内 DerivedData。

界面 QA 可用 `JNL_LIBRARY_PATH`、`JNL_PRESETS_PATH`、`JNL_FILM_STRIP_TEMPLATES_PATH`、`JNL_COLOR_LOOKS_PATH`、`JNL_SMART_ALBUMS_PATH`、`JNL_EXPORT_QUEUE_PATH`、`JNL_EXPORT_DESTINATION_PATH` 与 `JNL_DEFAULTS_SUITE` 把图库、预设、模板、LUT、智能相簿、导出队列、导出目录和偏好设置全部指向隔离位置，正式个人图库与偏好设置不会被读写。`.swiftpm` 和本地 `Build/` 只在显式选项下删除；脚本不删除图库或原始底片。

## 平场拍摄限制

平场不是自动镜头配置库。参考图应移除胶片，并保持与本卷翻拍相同的相机、镜头、光圈、对焦距离、方向和灯箱位置；更换任一项后应重拍。曝光应充足但不剪切，灯面应无胶片、标记或可见纹理。灰尘、刮痕、频闪或与底片不匹配的旋转/长宽比可导致校准被拒绝或产生伪影。

## 路线图

1. Windows 版 Authenticode 代码签名与 ARM64 构建。
2. 继续加强非 35mm 翻拍机位的自动画幅分析。
3. 根据[色彩准确性测试](docs/colour-accuracy.md)的发现，改进过期胶片欠曝暗部与多光源下整卷色卡校准的迁移，并用实拍色卡负片验证。
4. 降低超大扫描密集除尘与放大查看的内存占用（见[性能基准](docs/performance.md)）。

## 第三方资产

应用图标是 JNL 原创的分层 Liquid Glass 图标（`Support/AppIcon.icon`，可用 Xcode 的 Icon Composer 编辑，完整 Xcode 构建时由 actool 编译，仅有命令行工具时使用预渲染的 `JNLIcon.icns`）；密度归一化与指数相纸曲线参考了 MIT 许可的 `simple-inversion`。完整声明见 [Support/ThirdPartyNotices.md](Support/ThirdPartyNotices.md)。

跨平台架构与当前限制见 [docs/cross-platform-architecture.md](docs/cross-platform-architecture.md) 与 [docs/cross-platform-core.md](docs/cross-platform-core.md)；Windows 版用到的第三方组件（LibRaw、Little CMS、Monocypher、WebView2、Fluent UI 图标等）及许可同样列在 ThirdPartyNotices 中。
