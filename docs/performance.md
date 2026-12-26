# JNL 性能基准

`scripts/perf-benchmark.sh` 在 macOS 上无界面运行，使用合成负片和独立图库。基准只报告性能变化。构建、数据准备、渲染、保存或结果校验失败才会中止。它不在 `test-core.sh` 内运行。

## 重跑与对比

使用能构建 JNLApp 的 Swift 工具链，在仓库根目录执行。完整运行要同时保存原片和成品，建议预留 20 GB 临时空间。使用同一台机器和相同的电源模式，关闭其他高负载任务。多份 worktree 共享一台机器时，先按验证约定取得整机锁。

```sh
./scripts/perf-benchmark.sh --quick
./scripts/perf-benchmark.sh --output .build/perf-before
./scripts/perf-benchmark.sh --output .build/perf-after --compare .build/perf-before/results.json
./scripts/perf-benchmark.sh --only dust,detail --output .build/perf-large
./scripts/perf-benchmark.sh --only region --output .build/perf-region
./scripts/perf-benchmark.sh --only export,preview --count 36 --keep
```

- `--only` 可选 `export`、`preview`、`library`、`dust`、`detail`、`region`，默认全跑。`--count` 指定胶卷张数。单独跑预览会跳过导出预热，比较时应保持项目组合一致。
- `--quick` 用 2 张 900×600 原片、30 次预览、400 条图库记录、1700×120 和 1200×800 除尘图，整幅细节预览长边为 768。区域项用 4608×768、5120×960 和 640×384 视口，保留 4096 底图以触发真实的区域渲染。快速模式仅用于检查工具。检查点仍需跨过真实的 2 秒触发时间。
- 默认结果目录在 `.build/perf-benchmark/` 下，每次单独创建。指定 `--output` 会覆盖该目录的 `results.json` 和 `results.md`。JSON 保留机器与提交信息、每项起止和峰值字节数、逐张耗时、预览采样点和汇总指标。Markdown 列出中文表格。对比只匹配同规模项目，差值除以旧值绝对值，超过 ±15% 标 ★，旧值为零或缺少对应项目显示 —。
- 编译产物、原片、导出、图库、所有侧文件和绝对路径偏好域都在 `$TMPDIR` 下的唯一临时目录中。默认退出清理，`--keep` 保留并打印路径。需要排查某项的输入或输出时可使用此参数。

## 测量方法

脚本校验并嵌入随仓库提供的 metallib。JNLCore、除应用入口外的 JNLApp 全部 Swift 源文件和基准均用 `swiftc -O -parse-as-library` 编译。准备数据的进程先退出。整卷导出和连续预览共用一个 `LibraryStore`，大图库另起进程，每个除尘和细节场景各用一个新进程。生成输入、分析原片和回读成品的时间均不算入渲染。

耗时用 `ContinuousClock`。后台串行队列每 50 ms 调用 `task_info(TASK_VM_INFO)`，分别记录进程的 `phys_footprint` 和 `resident_size`（RSS）。两项各自取峰值，计入测前、测后读数。表中 1 MB = 1,000,000 字节。短于采样间隔的尖峰可能漏掉。结束值包含当时仍存活的缓存、队列和预览等，不能单凭正增量判定泄漏。

### 整卷导出与连续预览

- 输入为 24 张 6000×4000 的 16 位线性 sRGB TIFF。用 `JNLRenderDigest.chartNegative` 同款 C‑41 模型，给 ColorChecker 线性参考色加渐变和固定种子的纹理，逐层计算密度（γ 为 0.58、0.64、0.70），加入染料串扰和橙色片基。用 `ImagePipeline.densityAnalysis` 预先分析。每张带曝光、色温、色调和中性白平衡，一个除尘点、一条修复笔迹和一个径向蒙版。每两张中有一张套用同一个 33³ 暖调 LUT。
- 等待首张预览和缩略图加载后全选，使用 `archivalTIFF`（Display P3、16 位、原尺寸，含元数据）。从 `enqueueExportDraft()` 开始，等待 `runExportQueue()` 全部结束。总时间包括入队和队列持久化，单张取磁盘队列的 `finishedAt - startedAt`。核对任务数、LUT 快照及状态，解码原片和成品，检查尺寸、位深和像素内容。
- 循环选片，曝光在 +0.55 与 −0.15 EV 间切换。每次用 `setExposure` 后立即 `await selectAsset` 完成一次标准预览，省去滑杆防抖等待。检查新图像和降级状态，共 300 次。在第 0 次和每 50 次结束时取样，快速模式每 5 次。用所有这些点的最小二乘直线斜率换算 MB/100 次，另报结束减开始的差值。

### 大图库

500 卷 × 每卷 40 张。原片离线，每条记录保留实测分析，JSON 沿用应用的缩进和键排序。加载从创建 `LibraryStore` 到首张记录被选中。等首次备份完成，修改首张评分，测 `flushPendingSave()` 的完整编码与原子写入。回读 20,000 条记录及评分并统计文件字节数。

沿用 [0.22 的探针](reviews/2026-12-19-export-editing-raw-orientation-review.md)，主执行器每次修改评分后等待 50 ms，记录相邻循环间隔的最大值，**包括 50 ms 等待**。持续编辑至少 2.1 秒，直到观察到检查点原子替换文件，随即解码确认连续编辑中的评分已落盘，最后清零评分、同步保存并再次验证。完整同步保存耗时与连续编辑时的主线程间隔分开报告。

### 超大图除尘与放大预览

- 17000×1200 和 12000×8000 各测三次全尺寸 `ImagePipeline.export`，输出 16 位 TIFF，含编码与写盘。三种输入分别是 5×4 分散的 20 个小点、从对角附近取样的一条仿制笔迹、沿全宽相邻的 20 条修复笔迹。密集笔迹半径为短边 1/80，覆盖中间半幅，按笔刷外缘计。与 [0.23 评审](reviews/2026-12-19-dust-memory-library-safety-review.md) 的 90% 覆盖率不同。
- 6000×4000 和 12000×8000 分别调用一次 `detailPreview`，长边 4096，使用已有分析，拒绝降级，核对输出尺寸和像素。测量整幅细节预览，未启用可见区域渲染。
- 从下文「0.24 修复后」开始，完整模式在这 8 个场景各自结束 2 秒后、校验成品前补采一次内存。此时仍保留渲染管线和返回的预览，便于区分同步释放与系统延后回收。等待只发生在基准里，不计入耗时，也不改变原来的结束值和峰值。旧结果缺少这一项时，对比显示 —。

### 区域细节（`--only region`）

- 每个输入和倍率组合独立启动一个进程，分别用 6000×4000、12000×8000 的合成 TIFF，以及加上同款 20 条半幅密集修复笔迹的 12000×8000 TIFF。保留片边。视口固定为 1920×1280 个物理像素，居中时 1:1 覆盖 1920×1280 个原片像素，200% 覆盖 960×640 个。两者均使用原生采样，四周各预取四分之一视口。
- 普通预览（长边 1800）就绪后开始采样。通过 `LibraryStore.requestDetailPreview` 同时请求 4096 底图和首个区域，首次耗时计至区域任务退出并确认已提交，含等待同一管线处理底图的时间。三层齐备时再次读取内存。没有 SwiftUI 的手势、防抖或上屏时间。
- 在中心和右移 1/8 视口之间往返 100 次，逐次确认沿用同一张区域图且没有启动新任务，报告平均每次请求的微秒数。再从中心右移 0.8 个视口，测至跨区提交。在新旧区域图都存活时取样，随后释放对旧区域的额外引用。
- 请求回到中心，等渲染管线读到原片身份并发出开始信号，再返回刚缓存的位置，测从返回请求到被取消任务退出的时间。若管线已自然结束，记录并重采，最多尝试 3 次。检查取消确实发生、三层图像均保留，结束采样。峰值也计入三层和新旧区域共存两次读数。计时后检查三层像素并用独立的 `ImagePipeline.detailRegion` 重绘最终区域，逐字节核对结果。
- 2026-12-19 在 M4 上复测 X 批（`5a3909c` 加工作树改动，负载均值 1.42、2.57、2.71）。按 1:1、200% 的顺序，6000×4000、12000×8000、12000×8000 密集笔迹的取消耗时分别为 41.32 / 40.28、169.64 / 162.82、171.27 / 172.95 ms，六组均未重采。起点改用管线信号，不能与旧版等待 1 ms 的数据直接比较。

## 0.24 开发基线

2026-12-19，`codex/0.24-q` 的 `b08bf3b`，有未提交的基准与文档改动。`Sources/` 与 0.23.0（`b863114`）一致。Mac16,10，Apple M4，10 核，16 GiB，macOS 27.3（26C60）。取得整机验证锁后运行一次 `nice -n 10 ./scripts/perf-benchmark.sh --output .build/perf-full`，含编译、准备、校验和清理共 3 分 11 秒。同机单独运行 `--quick` 共 41.41 秒。

每格内存读数依次为 **开始 / 峰值 / 结束**，单位 MB。各段之间可能有检查、回读或缓存释放，前一项结束值与下一项起始值可能不同。

| 项目 | 耗时 ms | footprint（MB） | RSS（MB） |
|---|---:|---:|---:|
| 整卷导出 24 张 | 11697.94 | 865.59 / 5699.18 / 5549.43 | 1573.22 / 3756.67 / 2641.15 |
| 连续预览 300 次 | 91551.73 | 5193.49 / 5771.78 / 1869.14 | 2640.51 / 3393.27 / 2505.62 |
| 加载 20,000 张 | 527.18 | 2.83 / 363.23 / 363.23 | 8.49 / 373.18 / 373.18 |
| 完整保存 20,000 张 | 538.58 | 363.25 / 543.84 / 372.61 | 373.31 / 553.84 / 500.11 |
| 连续编辑至检查点 | 2550.32 | 482.35 / 482.89 / 366.13 | 609.76 / 610.48 / 544.00 |
| 17000×1200 分散点 | 541.23 | 193.41 / 817.45 / 600.28 | 202.62 / 960.38 / 960.38 |
| 17000×1200 远距离仿制 | 308.39 | 193.38 / 798.41 / 798.39 | 202.59 / 960.05 / 960.05 |
| 17000×1200 密集笔迹 | 4201.57 | 193.32 / 1517.09 / 1066.85 | 202.54 / 1500.05 / 1500.05 |
| 12000×8000 分散点 | 1531.03 | 193.33 / 2003.13 / 1710.56 | 202.54 / 3033.14 / 3033.14 |
| 12000×8000 远距离仿制 | 975.57 | 193.35 / 2033.55 / 1717.72 | 202.56 / 3055.75 / 3032.51 |
| 12000×8000 密集笔迹 | 16329.30 | 193.32 / 3965.29 / 3672.71 | 202.52 / 4468.21 / 4463.53 |
| 6000×4000 → 4096 细节 | 468.24 | 193.33 / 696.60 / 669.37 | 202.52 / 828.82 / 828.82 |
| 12000×8000 → 4096 细节 | 327.22 | 193.30 / 2242.32 / 1782.43 | 202.49 / 2414.13 / 2414.13 |

- 整卷单张中位数 **509.17 ms**，最慢 **608.36 ms**（第 24 张，`6000×4000-23-JNL.tif`）。导出结束比开始多 **4683.85 MB** footprint。
- 图库文件 53,802,319 字节（53.80 MB）。连续编辑期间主线程最大间隔 **60.24 ms**，含 50 ms 探针等待。
- 导出后连续预览的 footprint 首尾差 **−3324.35 MB**，斜率 **−793.01 MB/100 次**。各点如下。

| 完成次数 | 0 | 50 | 100 | 150 | 200 | 250 | 300 |
|---|---:|---:|---:|---:|---:|---:|---:|
| footprint（MB） | 5193.49 | 2442.79 | 2445.71 | 2448.27 | 2450.30 | 1875.94 | 1869.14 |
| RSS（MB） | 2640.51 | 2617.82 | 2852.68 | 2524.92 | 2286.24 | 2995.08 | 2505.62 |
| 未先导出时的 footprint（MB） | 865.64 | 828.84 | 835.78 | 838.06 | 839.96 | 841.95 | 835.54 |

最后一行是同机、同代码追加运行 `--only preview,detail --compare .build/perf-full/results.json` 的对照。未先导出时，300 次预览共 41.70 秒，峰值 footprint 1097.98 MB，首尾差 −30.10 MB，斜率 −4.28 MB/100 次。两次运行的前置工作不同，耗时差不能归因于单一因素。

## 区域细节基线（U 批修复前）

2026-12-19，`codex/0.24-v` 的 `e726021`，含未提交的测试和基准改动，`Sources/` 未改。Mac16,10，Apple M4，10 核，16 GiB，macOS 27.3（26C60）。取得整机锁，运行一次 `nice -n 10 ./scripts/perf-benchmark.sh --only region --output .build/perf-region`。运行前 `uptime` 的 1、5、15 分钟负载均值为 2.62、2.56、2.80。

耗时除复用按 **μs/次** 计外均为 ms。三层、新旧区域共存及最后一列均为进程 footprint（十进制 MB），包括管线、缓存和图像。开始时已有普通预览，结束时已等待取消任务退出，仍保留普通预览、底图和最后一次成功提交的区域图。

| 输入与倍率 | 首次 ms | 复用 μs/次 | 跨区 ms | 取消 ms | 三层 MB | 新旧共存 MB | 开始 / 峰值 / 结束 MB |
|---|---:|---:|---:|---:|---:|---:|---:|
| 6000×4000 1:1 | 144.85 | 3.74 | 65.22 | 40.67 | 791.66 | 832.03 | 514.34 / 835.63 / 832.03 |
| 6000×4000 200% | 126.40 | 3.68 | 59.40 | 39.03 | 774.88 | 780.47 | 514.26 / 780.47 / 780.47 |
| 12000×8000 1:1 | 514.40 | 3.55 | 210.02 | 5.22 | 2782.73 | 2804.99 | 1199.39 / 2820.67 / 2228.44 |
| 12000×8000 200% | 462.13 | 3.61 | 181.42 | 3.73 | 2765.93 | 2771.60 | 1199.31 / 3102.07 / 2195.03 |
| 12000×8000 密集笔迹 1:1 | 29976.55 | 4.13 | 14616.93 | 3.93 | 2986.27 | 3016.95 | 3284.65 / 4098.26 / 2440.38 |
| 12000×8000 密集笔迹 200% | 30690.30 | 8.79 | 15460.36 | 19.25 | 2986.46 | 2993.47 | 3283.62 / 4197.88 / 2416.89 |

六组各 100 次小幅平移均复用原图，反向请求均被取消。96 MP 密集修复的首次区域约需 30 秒，跨区仍需 14.62–15.46 秒，峰值约 4.10–4.20 GB。200% 时可见原片像素数减至四分之一，密集修复的耗时没有相应下降。当前管线在区域裁取前处理除尘。单轮数据不足以量化各步骤成本，取消时间也取决于请求到达时任务进展。这里只测合成 TIFF，未测 RAW。

## 发现

以下是 0.24 开发基线的发现，整卷导出问题已在下文「0.24 修复后」解决。

- **整卷导出后内存占用较高（已修复）。** 前 12 张与后 12 张的单张中位耗时分别为 363.39 和 587.36 ms。队列完成时 footprint 仍达 5.55 GB，随后的前 50 次预览中回落约 2.75 GB。导出后的回落会影响预览斜率。单独预览的复测没有观察到持续增长，这两轮数据仍不足以排除泄漏。
- **密集除尘仍有明显的时间和内存成本。** 9600 万像素上，半幅密集修复耗时 16.33 秒，峰值 footprint 3.97 GB，分别约为分散点的 10.7 倍和 2.0 倍。两种尺寸的远距离仿制峰值均接近分散点。
- **细节预览的耗时波动较大。** 完整基准中，9600 万像素输入的峰值 footprint 约为 2400 万像素输入的 3.2 倍。按小图、大图顺序，第一次分别耗时 468.24 和 327.22 ms，对照运行分别为 92.32 和 694.15 ms。相同代码也会出现超过 15% 的变化，判断回归时应保持项目组合一致并重复测量。

## 0.24 修复后

### 逐张定位

在同机 `e726021` 的临时诊断构建中，用同一卷合成原片，在编码前后、写入 XMP 后、`clearCaches()` 前后和每张任务落盘时取 `TASK_VM_INFO`，并在指定帧用 `vmmap --summary` 和 `footprint` 检查进程。外部取样会暂停进程，以下数据只用于定位，不用于耗时对比。第一列内存用十进制 MB，后三列沿用系统工具的二进制单位。

| 已导出 | footprint（MB） | Malloc Large (empty) 虚拟大小 | DefaultMallocZone 已分配 | CoreImage |
|---:|---:|---:|---:|---:|
| 1 | 697 | 514.7 MiB | 186.5 MiB | 12.1 MiB |
| 12 | 2811 | 2.5 GiB | 186.7 MiB | 12.1 MiB |
| 24 | 5119 | 4.6 GiB | 186.8 MiB | 12.1 MiB |

- 第 1 到 24 张平均每张增加 192.3 MB，与一张 6000×4000 RGBA16 的 192 MB 相符。`footprint` 的 Malloc Large 从 615 增至 4827 MiB，`vmmap` 把末张空闲大块的 1.6 GiB 列为 dirty、3.0 GiB 列为 swapped。同期 IOSurface 的不可回收部分只有几十 KiB。活跃堆分配没有相应增长，证据指向已释放但仍计入进程的分配器页面，不能据此认定图库或队列泄漏。
- 原来的 `writeTIFFRepresentation` 返回时，活跃分配多出约一幅图。每张排空自动释放池后活跃分配回落，footprint 仍按张增加。跳过 XMP、调用 `clearCaches()` 或请求分配器释放空闲内存都没有消除增长。现在用延迟绘制的 `CGImage` 交给 ImageIO 直接写文件，同时写入 XMP，省去第二次整幅复制。立即绘制在带几何校正的扫描上会改变像素，因此保留延迟绘制。
- 另一个减速因素是文件缓存。用同一组合成原片另起进程，原片准备阶段前、后半卷中位数为 391 和 437.5 ms，编码阶段为 218 和 210 ms。仅关闭 ImageIO 源缓存没有改善。向系统提示预读当前本地 TIFF 后，原片准备阶段降至 44.5 和 45 ms。提示最多覆盖文件开头 256 MiB，失败时仍照原路径解码，不额外保留输入副本。
- 大图还有两类临时资源。9600 万像素的细节图返回时，原先的 Image IO 和 IOSurface 分别占 549 和 875 MiB。现在在清理上下文前排空自动释放池，解码资源先释放，系统稍后回收空闲表面。降低 Core Image 的内存预算会改变这张图的像素摘要，因此没有采用。密集除尘的浮点工作区改用匿名映射，补丁复制完即可解除映射，取消和出错也会释放。用同一组 9600 万像素密集笔迹对照，仅此项就使返回时的 footprint 从 2622 降至 1560 MB。

### 完整对照

2026-12-19，在同一台 16 GiB M4 上，`e726021` 加本批改动。取得验证锁时 `uptime` 的 1、5、15 分钟负载分别为 3.30、2.81、2.85。运行 `nice -n 10 ./scripts/perf-benchmark.sh --output .build/perf-final --compare ../perf/baseline-b08bf3b/results.json --keep`。内存单位为 MB，三项读数仍为开始 / 峰值 / 结束。最后一列是单独补采的 footprint。

| 项目 | 耗时 ms | footprint（MB） | RSS（MB） | 空闲 2 秒（MB） |
|---|---:|---:|---:|---:|
| 整卷导出 24 张 6000×4000 | 8049.55 | 867.22 / 1517.49 / 744.92 | 1939.93 / 2397.91 / 479.54 | — |
| 预览 300 次（24 张 6000×4000） | 32938.35 | 745.15 / 981.75 / 765.10 | 481.89 / 4677.76 / 3272.62 | — |
| 加载 20000 张 | 664.22 | 2.80 / 363.22 / 363.22 | 8.52 / 373.29 / 373.29 | — |
| 完整保存 20000 张 | 510.05 | 363.27 / 543.90 / 372.66 | 373.46 / 554.04 / 500.30 | — |
| 连续编辑 20000 张 | 2592.26 | 482.38 / 482.90 / 366.13 | 609.94 / 610.60 / 544.10 | — |
| 17000×1200 20 个分散点 | 312.27 | 193.50 / 716.05 / 563.76 | 202.70 / 827.34 / 552.76 | 308.84 |
| 17000×1200 远距离仿制 | 232.53 | 193.48 / 643.99 / 515.11 | 202.69 / 801.42 / 554.65 | 310.89 |
| 17000×1200 密集笔迹 50% | 3817.78 | 193.50 / 1185.30 / 1032.60 | 202.70 / 1167.54 / 892.57 | 530.92 |
| 12000×8000 20 个分散点 | 1376.84 | 193.50 / 1244.97 / 638.55 | 202.70 / 2275.34 / 1093.24 | 309.40 |
| 12000×8000 远距离仿制 | 819.82 | 193.54 / 1252.54 / 646.09 | 202.75 / 2275.16 / 1093.04 | 319.41 |
| 12000×8000 密集笔迹 50% | 15173.73 | 193.46 / 3677.74 / 1564.49 | 202.69 / 3849.96 / 1135.69 | 447.69 |
| 细节 6000×4000 → 4096 | 124.30 | 193.50 / 525.14 / 525.14 | 202.67 / 674.32 / 540.70 | 282.87 |
| 细节 12000×8000 → 4096 | 295.59 | 193.53 / 1875.71 / 1205.93 | 202.69 / 2324.61 / 1262.03 | 279.55 |

- **整卷导出**从 11.70 秒降至 8.05 秒，单张中位 325.36 ms，最慢 432.11 ms。结束减开始从 +4683.85 MB 变为 −122.31 MB。前、后 12 张中位数分别为 311.75 和 329.89 ms，相差 5.82%，原来相差 61.63%。另一次完整运行只改写入和回收、尚未加预读时，内存增量已降到 −124.11 MB，前后半卷仍为 295.93 和 570.33 ms。文件缓存状态和系统负载都会影响计时。
- **单次大图**在返回瞬间只有 9600 万像素密集除尘低于本次峰值的一半。相同尺寸的分散点、远距离仿制和细节预览分别为 51.3%、51.6% 和 64.3%。保留管线并空闲 2 秒后，8 项中有 7 项低于一半，6000×4000 细节图仍为 53.9%。这些读数包含约 193 MB 的进程起始占用和仍需显示的预览。没有为等系统回收而延迟交付图像。
- **导出后的预览**首尾相差 +19.96 MB，斜率 +16.10 MB/100 次。峰值 footprint 下降了 83.0%，峰值 RSS 却增加了 37.9%，两种指标不能互换。此次大图库加载慢了 26.0%，连续编辑的主线程最大间隔为 60.46 ms。各项只作同机单次比较。

## 0.33 round 5 speed changes

2026-12-26, `JiGuangYa/jnl-r5-speed`. This entry records machine-independent
measurements and the conditions of the attempted wall-clock run. The portable
encoder now writes each output row directly into the final `Data` buffer. A
128-row tile therefore no longer retains its temporary SIMD array or performs a
second full-tile copy. The removed temporary is exactly 0.9216 MB for an
1800-pixel-wide 8-bit tile and 1.8432 MB for a 16-bit tile. Pixel bytes remain
identical, as checked by the existing byte-equality render tests.

The bridge keeps the asset and roll maps when a delta changes one or more
photos. It updates the private maps in place and walks only affected rolls, so a one-photo edit in a 50,000 photo catalog touches one roll's entries instead of copying or rebuilding 50,000 map entries. Shared-buffer thumbnail requests use the same six-request lane as URL
fallback requests, which bounds decode and canvas work while scrolling.

Checks on this branch were 21/21 `RenderingTests`, 44/44 UI Vitest tests, and a
clean `pnpm typecheck`. A same-load quick benchmark was started on a clean
pre-change worktree through `/tmp/jnl-rounds/slot.sh`, but its diagnostic Swift
compile remained in uninterruptible sleep for more than six minutes while other
round builds occupied the machine. It produced no results file, so no wall-time
or peak-memory claim is made here. Re-run
`./scripts/perf-benchmark.sh --quick --output .build/perf-speed-after --compare
.build/perf-speed-before/results.json` after the shared build queue clears.

## Round 5 measurement probes

The portable benchmark product now accepts `JNL_BENCH_MP` values such as 24,
45 and 100, `JNL_BENCH_SAMPLES`, `--speed` for a single archival TIFF stream,
and `--slider` for 125 interactive thumbnail frames. Run each megapixel size in
its own process through the shared slot and a scratch path.

```sh
JNL_BENCH_MP=24 JNL_BENCH_SAMPLES=1 /tmp/jnl-rounds/slot.sh swift \
  swift run --scratch-path .build/speed-bench jnl-render-bench --speed --slider
```

The library benchmark accepts `--library-count 10000` or `--library-count 50000`
independently of `--quick`, so load, save and checkpoint figures can be recorded
at both requested sizes. The web probe recorded 841 ms shell readiness,
14 ready thumbnails after fast leafing through 5,000 mock frames, 123,000,000
reported Chromium heap bytes, and a 4,076 KB production `dist` directory on the
same Mac. The browser probe is reporting only and has no timing gate.

## Paused measurement state

The first completed probes on 2026-12-26 recorded 24 MP archival export at
121,399.47 ms and 125 thumbnail slider frames at 365.78 ms median / 422.38 ms
p95 on the M4. The in-process peak RSS delta was zero because the source
fixture had already established the process high-water mark. The 10,000-photo
store measured 606.77 ms load, 444.32 MB peak footprint, 1,071.07 ms full save,
and a 43,929.68 ms checkpoint edit with a 78.42 ms longest main-actor interval.
The 50,000-photo, 45 MP and 100 MP runs were paused before results. The report
file records the exact partial results and next steps.

## Renderer and large-library measurements

On the M4, one cold process per renderer size with one archival TIFF sample and
125 interactive thumbnail frames measured 24 MP at **121,399.47 ms export /
365.78 ms median slider / 422.38 ms p95 slider**, 45 MP at **226,197.07 ms /
347.57 ms / 397.38 ms**, and 100 MP at **513,463.51 ms / 437.21 ms /
734.93 ms**. External `/usr/bin/time -l` peak RSS was **727,334,912 bytes** at
45 MP and **838,565,888 bytes** at 100 MP. Peak footprint at 100 MP was
**1,630,783,072 bytes**. The 24 MP and 100 MP in-process RSS deltas were zero
because source construction established the high-water mark before timed work.

The shared-store run on the same M4 measured 10,000 photos at 606.77 ms load,
1,071.07 ms save and 43,929.68 ms checkpoint with 444.32 MB peak footprint.
The 50,000-photo run measured **4,065.37 ms load**, **4,758.67 ms save**,
and **34,900.22 ms checkpoint** with **1,248.05 MB peak footprint** and a
**647.70 ms** longest main-actor interval. Its library file was **185.54 MB**.

## RAW Windows measurement

On the Windows build machine, `jnl-windows-perf.exe --ci` with the CI RAW fixture
reported **2.7809 ms** RAW header/import, **94.2375 ms** first RAW preview, and
**113.0418 ms** for the RAW thumbnail batch. The run used the existing
LibRaw/WIC sensor decode path and its three-file CI workload. The current
`LinearDecoder` has no embedded-preview extraction branch. The benchmark did
not expose peak working-set memory, so RAW memory remains a follow-up limit.
