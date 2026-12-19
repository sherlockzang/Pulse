# 06 · Pulse 自动更新（Sparkle 2）与本机一键部署指南

> 更新日期：`2026-12-19`
> 适用版本：Pulse `v1.0.0`（`Build 1`）及以上，`Bundle ID: com.pulse.menubar`

---

## 一、双轨更新体系概览

| 机制 | 适用场景 | 依赖 | 数据保留与安全保障 |
| --- | --- | --- | --- |
| **Sparkle 2.11.0 原生自动更新** | 面向日常使用与对外分发，首次安装后无需手动重装 | GitHub Releases + HTTPS `appcast.xml` + EdDSA 签名 | 保持 `com.pulse.menubar` 不变，保留全部数据库、设置与价格规则；下载前/解压前强制 EdDSA 校验 |
| **`./scripts/deploy-local.sh` 本机一键部署** | 高频开发迭代，不依赖 GitHub 或外网 | 本机 SwiftPM Release 构建 | 自动执行 WAL 安全 SQLite 备份 + 旧版 `.app` 备份（保留最近 3 份）+ 原子替换 + 启动健康检查 + **失败自动回滚** |

---

## 二、Sparkle 2.11.0 集成详情

- **框架来源**：通过 `./scripts/fetch-sparkle.sh` 从官方 GitHub Releases 下载 `Sparkle 2.11.0`（`Sparkle.xcframework` + `bin/{generate_keys,sign_update,generate_appcast}` + `LICENSE`），放置于 `Vendor/Sparkle/`。
- **应用集成**：
  - `Package.swift` 通过 `.binaryTarget` 引入 `Sparkle.xcframework`。
  - `scripts/build-app.sh` 将 `Sparkle.framework` 嵌入 `Pulse.app/Contents/Frameworks/`，添加 `@executable_path/../Frameworks` rpath，并将许可证复制至 `Contents/Resources/Licenses/Sparkle-LICENSE.txt`。
  - **由内向外签名**：依次对 `Installer.xpc`、`Downloader.xpc`、`Autoupdate`、`Updater.app`、`Sparkle.framework`、`Pulse.app` 执行签名（有 Developer ID 时自动启用 `--options runtime --timestamp`，无证书时使用兼容 Sparkle 加载的 ad-hoc 签名）。
- **EdDSA 密钥管理（严禁入库）**：
  - Pulse 专属密钥对已通过 `generate_keys --account com.pulse.menubar` 生成，**私钥仅安全保存在 macOS 登录钥匙串**（账户名 `com.pulse.menubar`），仓库与 `.gitignore` 均已阻断 `*.key` / `*.pem` / `*.p12`。
  - **公钥**（已写入 `Config/version.json` 与 `Info.plist` 的 `SUPublicEDKey`）：
    ```text
    zrA5T/9JKXByN6z/q14k8wbMKRjk78Z4TIKbvLC87Hw=
    ```
  - **强烈建议备份私钥**：在迁移发布机前，请手动在终端导出备份至密码管理器（不要放在仓库内）：
    ```bash
    ./Vendor/Sparkle/bin/generate_keys --account com.pulse.menubar -x ~/.pulse-signing/sparkle_ed25519.key
    ```
- **原生功能与界面入口**：
  - **菜单栏右键菜单** → 「检查更新…」（发现更新时动态变为「发现新版本 vX.Y.Z…」）
  - **主菜单** → 「检查更新…」
  - **Popover 顶栏**：仅在发现可用更新时显示原生胶囊按钮 `vX.Y.Z`
  - **设置 → 软件更新**：展示当前版本号/Build、Bundle ID、EdDSA 校验状态、上次检查时间、「立即检查更新…」、「重置已跳过的版本」、「启动时自动检查」、「定期自动检查（默认每 24 小时，可选 12h / 24h / 3d / 7d）」、「后台自动下载可用更新」、**Stable / Beta 双通道切换**与更新源地址。
  - 原生 Sparkle 更新对话框自动提供更新日志、下载进度条、稍后提醒、跳过此版本以及「安装并重新启动」。

---

## 三、开发阶段本机一键部署：`./scripts/deploy-local.sh`

```bash
# 标准部署至 /Applications/Pulse.app（自动跑测试 + Release 构建 + 备份 + 替换 + 启动校验）
./scripts/deploy-local.sh

# 常用选项
./scripts/deploy-local.sh --skip-tests              # 仅在测试刚通过时跳过重复测试
./scripts/deploy-local.sh --install-dir <自定义目录>  # 部署到测试目录
./scripts/deploy-local.sh --no-launch               # 仅替换不启动
./scripts/deploy-local.sh --simulate-launch-failure # 演练启动失败自动回滚
```

执行流程：
1. 运行 `./scripts/run-tests.sh`（除非 `--skip-tests`）与 `./scripts/build-app.sh`。
2. 校验 `CFBundleIdentifier == com.pulse.menubar`、`codesign --verify --deep --strict` 与架构 `arm64`。
3. 按**精确可执行文件路径**优雅退出旧版 `Pulse.app`（`SIGTERM`，最长等待 5s）。
4. 使用 `sqlite3 .backup` 对数据库执行 **WAL 安全在线快照备份**至 `~/Library/Application Support/Pulse/backups/db/`（保留最近 5 份）。
5. 使用 `ditto` 备份旧版 `Pulse.app` 至 `~/Library/Application Support/Pulse/backups/apps/`（保留最近 3 份）。
6. 先复制到同目录临时位置并校验签名，再原子替换目标 `Pulse.app`。
7. 启动新版本并验证存活超过 3 秒；**若任何环节失败或进程异常退出，立即从备份恢复旧版并重新拉起旧版**。

---

## 四、正式版本发布自动化：`./scripts/release.sh`

> **安全边界**：`release.sh` **绝不会自动上传或公开发布**，所有产物仅暂存于 `dist/releases/<version>/` 供人工审核。

1. **首次对外发布前配置真实仓库地址**：编辑 [version.json](../Config/version.json)，将 `githubRepo` 与 `feedURL` 改为您的实际 GitHub 仓库。
2. **执行发布打包**：
   ```bash
   # 稳定版（默认递增 Build Number）
   ./scripts/release.sh 1.1.0

   # Beta 测试通道
   ./scripts/release.sh 1.2.0-beta.1 --channel beta

   # 干跑预览（不修改版本号）
   ./scripts/release.sh 1.1.0 --dry-run
   ```
   脚本会自动完成：仓库私钥泄密检查 → 更新 `Config/version.json`（版本号 + 递增 `buildNumber`）→ 创建/检查 `Docs/releases/<version>.md` → 全量测试 → Release 构建与由内向外签名 → 冒烟启动 → 打包 `Pulse-<version>.zip`（Sparkle OTA）与 `Pulse-<version>.dmg`（首次下载）→ `.sha256` 校验和 →（若配置了 Developer ID + `NOTARYTOOL_PROFILE`）提交 Apple 公证与装订票据 → **EdDSA 签名与回验** → 生成并通过 `xmllint` 校验的 `appcast.xml`。
3. **人工审核后发布**：
   ```bash
   gh release create "v1.1.0" \
     "dist/releases/1.1.0/Pulse-1.1.0.zip" \
     "dist/releases/1.1.0/Pulse-1.1.0.zip.sha256" \
     "dist/releases/1.1.0/Pulse-1.1.0.dmg" \
     "dist/releases/1.1.0/Pulse-1.1.0.dmg.sha256" \
     --title "Pulse 1.1.0" \
     --notes-file "Docs/releases/1.1.0.md"
   ```
   随后将审核后的 `dist/releases/1.1.0/appcast.xml` 提交推送至 `feedURL` 对应的 HTTPS 地址即可。

> **关于公证（Notarization）**：本机当前无 Apple Developer ID 证书（`0 valid identities found`），因此现阶段采用 ad-hoc 签名与 Sparkle EdDSA 校验，公证步骤会明确提示 `skipped`。后续配置 Developer ID Application 证书与 `xcrun notarytool store-credentials` 后，脚本将自动启用 Hardened Runtime、时间戳签名、公证与 `stapler`。

---

## 五、数据库安全迁移与恢复机制

- 当前数据库 Schema 版本：`v2`（`Contracts/schema.sql`）。
- 每次打开数据库时：
  1. 执行 `PRAGMA quick_check(1)`；若检测损坏，先将损坏文件移至 `pulse-corrupt-<ts>.sqlite`，再尝试从 `backups/` 最新有效备份自动恢复。
  2. 若检测到 `schema_version < 2`，先通过 SQLite 官方在线备份 API (`sqlite3_backup_*`) 创建 `backups/pulse-v<old>-<ts>.sqlite`（保留最近 5 份），再在事务内去重 `quota_snapshots`、创建 `idx_quota_unique` 并更新版本号。
  3. 迁移失败自动 `ROLLBACK`，不破坏原文件。

---

## 六、双版本端到端实测验收记录（`2026-12-19`）

| 测试项 | 验证过程 | 实测结果 |
| --- | --- | --- |
| **本地部署升级 (`v1.0.0 → v1.1.0`)** | 隔离目录 `/tmp/pulse-e2e-apps` 部署 `v1.0.0 (Build 1)` → 写入 `10,336` 条真实事件、`935` 条配额、`codex-auto-review` 自定义价格、`APEX44` 项目组、`Pro:200.0` 订阅 → 运行 `deploy-local.sh` 升级至 `v1.1.0 (Build 2)` | **通过**：版本升至 `1.1.0 (2)`，Bundle ID 保持 `com.pulse.menubar`；生成 DB 备份 `6.1 MB` 与旧版应用备份 `Pulse-1.0.0-b1-*.app`；全部 5 类数据 100% 保留 |
| **启动失败自动回滚** | 对 `/tmp/pulse-e2e-apps` 执行 `deploy-local.sh --simulate-launch-failure` | **通过**：返回非零退出码，自动从备份恢复上一版本并成功拉起（PID `15366`） |
| **发布打包与 EdDSA 签名** | 执行 `./scripts/release.sh 1.1.0 --skip-tests` | **通过**：暂存 `Pulse-1.1.0.zip`（`2.1 MB`）、`Pulse-1.1.0.dmg`（`2.4 MB`）、`appcast.xml`（`1.0 KB`），`xmllint` 通过 |
| **EdDSA 正向校验 & 篡改拦截** | 用 `sign_update --verify` 验证原包与反转 1 字节的篡改包 | **通过**：原包退出码 **`0`**；篡改包退出码 **`1`**（立即拒绝） |
| **Sparkle 2 双通道检测（真实 `SPUUpdater`）** | 本地 HTTP 服务托管含 `1.1.0 (Build 2, stable)` 与 `1.2.0-beta.1 (Build 3, beta)` 的 `appcast.xml`，用 `v1.0.0 (Build 1)` 实测 | **通过**：`stable` 识别 **`1.1.0 (2)`**；`beta` 识别 **`1.2.0-beta.1 (3)`**；`error: null` |
| **v1 → v2 数据库迁移** | Swift Testing 单测 `schemaV1ToV2MigrationWithBackup` | **通过**：自动生成 `pulse-v1-*.sqlite` 备份、重复配额去重、自定义价格规则完整保留 |

> **当前仓库状态说明**：本仓库已配置为 `sherlockzang/Pulse` 并托管 HTTPS `appcast.xml`；详情见 [version.json](../Config/version.json)。
