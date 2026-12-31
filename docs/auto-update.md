# 自动更新

从 0.19.0 起，各台 Mac 上安装的 JiGuang Negative Lab 会自己从 `https://apps.jiguang.fun/updates/negative-lab/update.json` 取得新版本，不需要再手动覆盖安装包。0.18.0 及更早的副本没有这套机制，需要手动安装一次 0.19.0 或更新的版本。

## 工作方式

`UpdateController`（`Sources/JNLStudio/Services/UpdateController.swift`，两端共用）在启动 5 秒后检查一次，之后每 4 小时检查一次；因网络失败时 15 分钟后重试。`update.json`（`UpdateManifest`）包含：

| 字段 | 含义 |
| --- | --- |
| `version` | 显示用的版本号，如 `0.19.0` |
| `build` | 整数 build 号，与已安装副本的 `CFBundleVersion` 比较 |
| `minimumSystemVersion` | 最低 macOS 版本 |
| `archive` | 与 `update.json` 同目录的 zip 文件名；只能是纯文件名，不能带路径，不能以 `.` 开头 |
| `length` | zip 的字节数 |
| `signature` | 对 zip 全部字节的 Ed25519 签名，Base64 |
| `notes` | 可选的更新说明，显示在提示的悬停说明和“检查更新…”的对话框里 |

只有 `build` 大于正在运行的 `CFBundleVersion`、并且满足最低系统版本时才下载。下载中的文件是 `~/Library/Caches/com.jiguang.negative-lab/UpdatesPartial/<archive>.part`（`UpdateDownload`），断线或退出后用 HTTP `Range` 从断开处继续，只保留最新一个包；下完后移到同级的 `Updates`，这个目录在每次启动时清空。连续几次没有新进展才算失败。`UpdateInstaller.stage` 只在下列条件全部满足时接受更新：

1. zip 长度等于 `length`；
2. 签名能用应用内置的公钥（`UpdateConfiguration.publicKey`）验证；
3. 用 `/usr/bin/ditto` 解压后正好有一个 `.app`；
4. 它的 bundle ID 是 `com.jiguang.negative-lab`；
5. 它的 `CFBundleVersion` 恰好等于 `build`，且大于当前 build（Info.plist 直接从磁盘读取，不经过会按路径缓存的 `Bundle`）；
6. `SecStaticCodeCheckValidity` 通过（所有架构、strict、嵌套代码）；
7. 若当前副本是 Developer ID 签名的，新包必须由同一个 Team ID 签名（目前是 ad-hoc 签名，没有 Team ID）。

验证通过后，接触印样上方出现“JiGuang Negative Lab x.y.z 已下载 · 退出时自动安装 · 当前版本 a.b.c”的玻璃提示，带“重新启动以更新”和关闭按钮；关闭只是隐藏提示。正在批量去色罩、导出队列里还有任务，或图库处于只读且有未保存修改时，“重新启动以更新”不可用，退出时照常安装。

安装时先把新包移到应用旁边，改名为隐藏的 `.JiGuang Negative Lab.app.update`，再用 `renamex_np(RENAME_SWAP)` 一步原子交换，最后删除换下来的旧包，应用不会出现缺失或写了一半的状态：

- 退出时（`applicationWillTerminate`）静默安装；
- 点“重新启动以更新”立即安装，并启动一个等当前进程退出后再 `open` 应用的辅助进程；
- 应用属于 root（例如从 .pkg 安装）时，退出时不安装；点按钮时通过 `NSAppleScript` 的 `with administrator privileges` 要一次管理员密码，取消则不做任何事。新包仍属于当前用户，以后不再需要密码；
- 在只读卷上运行（直接从磁盘映像打开）或被 Gatekeeper 转移（路径含 `/AppTranslocation/`）时不更新；手动“检查更新…”会提示先移到「应用程序」文件夹。

“JNL › 检查更新…”紧跟在“关于”之后：先在接触印样上方显示进度（大小、进度条、预计剩余时间；关闭后在后台继续下载），没有新版本时提示已是最新，出错时说明原因，下载完成后换成上面的玻璃提示；新版本早已下载好时直接询问是否现在重新启动。同一时间只有一次检查，自动检查正在下载时手动检查会接上它的进度。自动检查失败一律静默。更新相关文案在 `Support/Localization/<语言>.lproj/Localizable.strings`（简体中文与英文），由 `build-app.sh` 复制进应用。

测试时可用命令行参数 `-UpdateFeedURL <url>` 把打包好的应用指向别的更新源，只接受 HTTPS 或本机 HTTP；更新包仍须带真实签名。

## build 号

更新只比较 `CFBundleVersion`，所以它必须单调递增：`build-app.sh` 写入 `git rev-list --count HEAD`，`Support/Info.plist` 不再手写 build。版本号仍以 `VERSION` 为准。`APP_VERSION` / `APP_BUILD` 可以覆盖两者，只用于更新测试；`release-preflight.sh`（因而 `package-release.sh`）拒绝这两个覆盖。

## 发布更新

```bash
git tag -a v0.19.0 -m "JiGuang Negative Lab 0.19.0"
./scripts/package-release.sh
./scripts/publish-update.sh --check-only [release-notes.txt]
./scripts/publish-update.sh [release-notes.txt]
```

`publish-update.sh` 依次：

1. 要求 `Build/JiGuang-Negative-Lab-<版本>-macOS.zip` 旁有打包生成的 `.sha256` 且校验通过，核对压缩包内应用与 `Build/JiGuang Negative Lab.app` 的版本、build 和 `VERSION`，验证包内应用的代码签名。
2. 确认本地 `v<版本>` 标签指向的提交按 `git rev-list --count` 计算出的 build 与成品一致。
3. 确认钥匙串里的公钥与 `UpdateConfiguration.publicKey` 一致。
4. 要求 `Build/JiGuang-Negative-Lab-<版本>-macOS.dmg` 旁有打包生成的 `.sha256` 且校验通过，只读挂载后确认其中应用的代码目录哈希（CDHash）和 Info.plist 与 zip 里的应用相同。加 `--check-only` 时到此退出，全程离线。正式发布会重新执行以上核对。
5. 确认要发布的 build 大于服务器上已发布的 build；
6. 用 `scripts/update-signing.swift` 签名，用 `plutil` 生成 `update.json`；
7. 上传带版本号和 build 的 zip，以临时名上传磁盘映像并核对服务器上的 SHA-256。传输失败时保留原来的安装包和更新清单，修复后可用同一个 build 重试。
8. 上传临时清单，先把磁盘映像改名为网站下载按钮指向的 `JiGuang-Negative-Lab.dmg`，再把清单改名为 `update.json`。
9. 核对服务器返回的 build、zip 内容，以及磁盘映像的 SHA-256 和 `Content-Length`。

默认目标是 `root@apps.jiguang.fun:/var/www/updates/negative-lab/`。nginx 把 `https://apps.jiguang.fun/updates/` 映射到 `/var/www/updates/`（配置副本在 `../jiguang-apps/deploy/nginx/apps.jiguang.fun.conf`）：`update.json` 和固定名字的 `.dmg` 不缓存，zip 缓存一年，所以 zip 文件名必须带版本号和 build。`UPDATE_SSH_TARGET`、`UPDATE_REMOTE_DIR`（必须位于 `/var/www/updates/` 下）和 `UPDATE_FEED_URL` 可覆盖这三项，例如端到端测试用的 `negative-lab-e2e`：

```bash
UPDATE_REMOTE_DIR=/var/www/updates/negative-lab-e2e \
UPDATE_FEED_URL=https://apps.jiguang.fun/updates/negative-lab-e2e/update.json \
  ./scripts/publish-update.sh
open -g -n "/path/to/old copy/JiGuang Negative Lab.app" \
  --args -UpdateFeedURL https://apps.jiguang.fun/updates/negative-lab-e2e/update.json
```

测试完删除服务器上的 `negative-lab-e2e`，以及 `Build/` 里带测试版本号的 zip。

## 签名密钥与备份

签名密钥是 JiGuang Negative Lab 专用的 Ed25519 密钥（不与其他应用共用），私钥只存在发布用 Mac 的登录钥匙串里：服务“JiGuang Negative Lab update signing”，账户 `com.jiguang.negative-lab`；公钥写在 `UpdateConfiguration.publicKey`。

```bash
xcrun swift scripts/update-signing.swift create-key   # 没有密钥时新建，并打印公钥
xcrun swift scripts/update-signing.swift public-key   # 打印公钥
xcrun swift scripts/update-signing.swift sign <文件>  # 打印签名（Base64）
```

`sign` 和 `public-key` 找不到密钥时报错，绝不会自动新建。请把这个钥匙串条目备份到 1Password：私钥一旦丢失，已安装的副本就再也收不到更新，换用新密钥意味着每台 Mac 都要手动重装一次。私钥不要打印、写进文件或提交到仓库。

## 相关文件

```text
Sources/JNLApp/
├── JNLApp.swift                    # 检查更新… 菜单项；applicationWillTerminate 时安装
├── Localization.swift              # LocalizationKey 与 L10n
├── Models/UpdateManifest.swift     # update.json 模型
├── Services/UpdateController.swift # 定时检查、下载、退出时安装、重新启动
├── Services/UpdateInstaller.swift  # 验签、解包、校验、原子替换、管理员密码替换、重新启动
├── Views/UpdateBanner.swift        # “已下载”提示与各种对话框
└── Views/Components/ContactSheetView.swift  # 在接触印样上方显示提示
Support/Localization/
├── en.lproj/Localizable.strings
└── zh-Hans.lproj/Localizable.strings
Tests/JNLUpdateDiagnostics.swift    # 由 test-core.sh 编译运行
scripts/
├── build-app.sh                    # build 号 = 提交数，APP_VERSION / APP_BUILD 覆盖
├── publish-update.sh               # 签名并上传到更新服务器
└── update-signing.swift            # 钥匙串里的 Ed25519 签名密钥
```
