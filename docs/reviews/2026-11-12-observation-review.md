# 0.20.0 Observation 迁移与显影/导出管线评审（2026-11-12）

范围：`c60e73f`（界面数据流迁移到 Swift Observation）、`86551df`（打开文档不再逐个重新显示主窗口），并顺带检查 `Sources` 中的显影/导出管线与 `LibraryStore` 异步任务。三个子代理分别审查异步任务、视图层与管线；下列每条结论都由我重新读代码、写探针或跑诊断复核过。行号以本分支提交前的代码为准。

验证：`swift build` 通过；`swift test` 148 项通过（原 144 项 + 新增 4 项）；`scripts/test-core.sh` 中的图库存储、核心与更新诊断全部通过（公开样片与私有 RAW 检查因未缓存而跳过，与本次改动无关）。

## 结论：Observation 迁移本身没有发现正确性问题

已复核、确认不是问题的点：

- `@Observable` 的 `didSet`（Swift 6.4 工具链实测）：`init` 中赋值也会触发 `didSet`（`@Published` 不会），`LibraryStore.init()` 因此把排序、粘贴分组与导出文件夹的同一值写回偏好设置，无害；赋相等值不发通知但仍执行 `didSet`，应用内所有 `Equatable` 都是合成实现，不会吞掉真实变化。
- `Commands` 能跟踪 `@Observable`：无窗口的探针应用中，普通属性与 `@Bindable` 的菜单在打开（`menuNeedsUpdate`）时都会更新标题、禁用状态与勾选，和 `@ObservedObject` 对照组一致。
- 环境注入：每个 `@Environment(T.self)` 读者都有注入（主窗口、设置、四个 sheet 显式 `.environment(store)`；`ThumbnailImageView` 只在接触印样与底部胶片条中）。
- 被 `@ObservationIgnored` 的缓存（可见列表、侧栏计数、原片在线状态）都由被跟踪的修订号或 `rolls` 承担依赖；视图更新期间只写被忽略的缓存，不写被跟踪状态。
- 窗口关闭再打开：`updater.start()` 有 `periodicCheck == nil` 保护，键盘与滚动监视器会移除，`attach` 检查同一 store。
- `86551df`：启动时的打开文件导入不会抢在 `bootstrap()` 读图库之前（主队列先后顺序）。
- 只影响性能、未修改：工具栏与菜单仍读取 `isRendering`/`previewImage`（菜单只在打开时重建，代价很小，但与 CHANGELOG“工具栏和菜单不再整体重算”的说法不完全一致）；侧栏 `ForEach(store.rolls)` 随任何照片编辑重算；每张缩略图完成都会让所有可见缩略图视图重算（与 0.19 相同）。

## 已修复

| # | 严重程度 | 位置 | 触发场景 | 提交 |
|---|---|---|---|---|
| 1 | 高 | `ImagePipeline.swift:1841`、`:1886`、`:587`、`:769`（读回栅格的 `rowOrder: .bottomToTop`） | Core Image `render(toBitmap:)` 实为顶行优先。上下片边不等宽的画格：自动画幅上下镜像（实测 0.26–0.92 识别为 0.07–0.75），关闭齿孔时裁掉画面一侧并带进片基；手动画幅下 Dmin/Dmax 取错行；竖向长条分帧颠倒；新平场图上下颠倒（上亮的灯箱校正后 +1.13 EV） | `ebff8a2` |
| 2 | 中 | `CubeLUT.swift:3`（合成 `Codable`）、`:80–105` | 损坏或手改的 `color-looks.json`/`export-queue.json` 解码出非法网格（CPU 采样越界、GPU 除零）；Resolve 的 `LUT_3D_INPUT_RANGE` 被当作无效采样拒绝；`nan` 采样被接受 | `38a0a8f` |
| 3 | 低 | `ImagePipeline.swift:1671–1701` | 非默认 `DOMAIN_MIN/MAX` 在线性值上换算，网格按 sRGB 编码值查表：0…2 恒等 LUT 把 sRGB 128 变成 92（应为 64） | `f5ecb67` |
| 4 | 低 | `ImagePipeline.swift:1309–1318` | 关闭齿孔时按画幅裁切落在像素之间：16-bit TIFF 边缘半透明（alpha 最低 61），JPEG 边缘暗线 | `12571c7` |
| 5 | 中 | `LibraryStore.swift:3006–3041`（`performSelectedPreview`） | 按 `\` 对比原片，渲染完成前点区域白平衡/除尘/蒙版或进出裁剪、画幅编辑：迟到的原片渲染被当作显影结果显示，`filmAnalysis` 被清空 | `ee899c6` |

修复要点与回归测试：

1. 四处读回改为 `.topToBottom`；`FilmAnalysis` 升到第 2 版，载入图库/备份时与渲染前把第 1 版的自动画幅翻转回来，色调统计不变（0.14 兼容显影外观不变），手动画幅保留、只重测其密度统计。核心诊断用真实 PNG 经 `ImagePipeline` 检查画幅、片边 Dmin 与画面高光（自动/手动画幅）、竖向长条和上亮灯箱平场；逐一把四处改回会让对应检查失败。
2. 解码复用 `init` 的校验；LUT 目录逐条解码，损坏条目跳过并提示，原目录先另存为 `looks.damaged-时间.json`。4 项 Swift Testing 测试 + 1 项图库存储诊断。
3. 自定义范围按编码值换算；默认范围的滤镜链不变。核心诊断对比两种等价 LUT。
4. 裁切向内取整到整像素。核心诊断检查 TIFF 边缘 alpha 与 JPEG 边缘亮度。
5. 渲染完成时若当前模式的画面布局与开始时不同，丢弃结果并重新渲染。图库存储诊断在 `isRendering` 变为真的同一主线程回合切换模式，确定性复现。

## 未修复（原因）

- **已保存的平场配置仍是镜像的**（#1 的遗留）。翻转它们会改变渲染，并使按其修订号保存的 Dmin/Dmax 与区域白平衡取样失效（要么静默沿用偏差，要么要求重新取样且白平衡暂不生效），应由作者决定。重新导入平场图即可得到正确方向；`createdAt` 早于 `ebff8a2` 的配置都是镜像的。
- **已提交的竖向长条虚拟画格**：裁切框由用户在分割界面确认，无法区分是否手动改过，不迁移。
- **GPU 平场最外半格不外推**（`ImagePipeline.swift:1101–1132` 对比 `FlatFieldCorrection.swift:376–394`）：外缘约半格（6000 px、64 格时约 47 px）少校正 2–3%，通常落在片边上；修改会改变所有平场渲染，留待单独处理。
- **以下异步竞态已由子代理指出、我读代码确认机制成立，但额度用尽未修复**：
  - `convertRoll`/`exportRoll`（`LibraryStore.swift:4727–4753`）在 `await selectRoll(id)` 期间切换到别的胶卷，会对新胶卷批量去色罩/导出（应在 await 后检查 `selectedRollID == id`）。
  - 切换照片时 `selectedAssetID` 的 `didSet`（171–185）不清旧预览与 `filmAnalysis`；此期间点“恢复自动”（`restoreAutomaticAperture`，2261–2280）会把上一张的分析写到当前照片。
  - `addHealSpot`（5458–5489）的取样 Task 不受撤销取消：撤销后仍提交除尘点并清空重做栈。
  - 色卡校准被取代的旧任务会清掉新任务的 `isCalibratingColorChecker`（5235、5245）。
  - 较低：除尘检测结果强制进入除尘模式（5653）；密度取样覆盖期间的色卡强度修改（1480–1501）；导出中途退出后重试写到 `-2` 文件名并留下半个文件（`ExportQueueModels.swift:133`）。
- **未复核/仅界面**：`86551df` 一次打开事件在窗口需重建时可能拆成两卷（需真机后台启动验证）；放大后窗口变大不重新请求细节图（`FilmPreviewView.swift:64`，`DetailRequest` 不含尺寸，0.20 之前已存在）；拖动手势被取消时起点状态残留（`@GestureState` 更稳妥）。
- 自动画幅精度受 128×96 分析栅格限制（关闭齿孔时边缘可能多出或少掉约 1 个分析像素的片基/画面），属设计取舍，可用手动画幅修正。

## 手动验证建议

- #1：导入上下片边明显不等宽的负片，关闭“保留齿孔”，预览与导出应只含画面；画幅叠加层应贴合画面边缘；旧图库打开后同样正确。
- #5：对一张大 RAW 按 `\` 后立即点区域白平衡，预览应回到显影效果，状态与画幅叠加层正常。
