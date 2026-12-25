# Pulse for Windows 使用与构建发布指南

**Pulse for Windows v3.2.7-beta.1（Build 35）** 是基于 **C# 12 + .NET 8 + WinUI 3 + Fluent Design + SQLite (Schema v6) + Velopack** 构建的纯原生 Windows 11 应用，与 Pulse macOS v3.2.7 共享数据库契约 (`Contracts/schema.sql`)、定价规则 (`Contracts/pricing-overrides.json`) 和英文本地化资源 (`Resources/Localization/en.lproj/Localizable.strings`)，但拥有完全独立的工程目录与更新通道。

---

## 一、日常使用

1. **安装与首次启动**：运行 `Pulse-win-Setup.exe`（由 Velopack 安装到 `%LOCALAPPDATA%\PulseApp`，无需管理员权限）或解压 portable ZIP 直接运行 `Pulse.exe`。
2. **系统托盘操作**：
   - **单击托盘图标**：仅展开轻量快速面板（Acrylic 材质，支持 `额度` / `今日用量`、`剩余` / `已用` 切换、Antigravity 按 `Gemini → Claude / GPT` 展示、Codex 5h/周+只读重置卡、DeepSeek 仅用量与费用）。
   - **Alt + 单击**：立即强制刷新所有已追踪平台。
   - **右键菜单**：打开总览、实时配额、会话与项目、切换口径、立即刷新、桌面悬浮小组件开关、检查更新、设置、退出。
   - **关闭/最小化主窗口**：12 秒后自动释放视图与图表资源，调用 GC 压缩与 `EmptyWorkingSet` 降低托盘常驻内存。
3. **小组件（六款完整保留）**：
   - **Windows 11 原生小组件面板（Win+W）**：在开发者模式下执行 `./Windows/scripts/register-win11-widgets.ps1` 注册 `PulseWidgetProvider`（共享 `%LOCALAPPDATA%\Pulse\pulse-widget-snapshot.json`，零重复扫描与请求）。
   - **可选轻量桌面悬浮组件**：默认**关闭**（零额外窗口/进程）。可在「设置 → 桌面小组件」或托盘右键开启，支持拖动、缩放、锁定位置、透明度调节与多显示器。
4. **WSL 与自定义目录**：
   - 在「设置 → 数据源与 WSL」可切换 `自动合并` / `仅 Windows 原生` / `仅 WSL`。
   - WSL 内的 SQLite 数据库（如 `opencode.db`、`conversation_summaries.db`）会先安全复制到临时本地目录后再只读查询，避免 UNC 文件锁损坏。
5. **数据安全、多语言与 Claude Code StatusLine（v3.2.1 新增）**：
   - **语言切换**：在「设置 → 通用」支持 `跟随系统 / 简体中文 / English`（现有老用户默认保持中文），实时更新主窗口、快速面板、设置、托盘菜单与 Windows 11 小组件卡片。
   - **Claude Code / Desktop 数据源**：联网查询**默认关闭**，可在「设置 → 数据源与 WSL」按需开启或添加额外日志目录；也可点击「复制 StatusLine 配置」将 `"<Pulse.exe>" --claude-statusline` 写入 Claude Code 配置以本地零联网接收 5h/7d 额度。
   - **自定义总览与总结卡片**：总览页右上角支持调整模块顺序、半宽与显隐；新增「总结 (`Ctrl+7`)」页支持按周/月/年回顾与导出 PNG 分享卡片。
   - 用户数据位于 `%LOCALAPPDATA%\Pulse\`：`pulse.sqlite`、`settings.json`、`secrets.dpapi`、`pulse-widget-snapshot.json`、`ClaudeStatusLine\quota.json`、`backups\`。
   - 凭据优先存入 **Windows Credential Manager**（目标前缀 `Pulse:`），超长项使用 **DPAPI (CurrentUser)** 加密存储，绝不写入明文。
   - **Velopack 更新/回滚绝不会触碰 `%LOCALAPPDATA%\Pulse\`。**

---

## 二、构建与打包

在 Windows 11 / Windows Server 开发机（已安装 .NET 8 SDK 与 `vpk 1.2.161`）：

```powershell
# 安装 Velopack CLI
dotnet tool install -g vpk --version 1.2.161

# 构建并打包 x64（含测试 + WinUI 3 + Widgets + Velopack Setup.exe + Portable ZIP）
./Windows/scripts/build-windows.ps1 -Runtime win-x64 -Configuration Release

# 预留 ARM64 适配构建
./Windows/scripts/build-windows.ps1 -Runtime win-arm64 -Configuration Release
```

---

## 三、远程自动更新与数字签名配置（独立于 macOS Sparkle）

Pulse for Windows 使用 **Velopack 1.2.161** + **ECDSA P-256 分离签名清单**（`pulse-win-manifest.json` + `pulse-win-manifest.json.sig`），使用独立标签 `win-v*`，**不会影响 macOS `v*` 标签或 `appcast.xml`**。

1. **生成一次 ECDSA P-256 密钥对（私钥严禁提交到仓库！）**：
   ```powershell
   $ec = [System.Security.Cryptography.ECDsa]::Create([System.Security.Cryptography.ECCurve+NamedCurves]::nistP256)
   $ec.ExportECPrivateKeyPem() | Set-Content "$HOME\pulse-win-private.pem"
   $ec.ExportSubjectPublicKeyInfoPem() | Set-Content "$HOME\pulse-win-public.pem"
   ```
2. 将公钥内容填入 `Windows/Config/version.json` 的 `updateManifestPublicKeyPem`。
3. 将私钥内容存入 GitHub 仓库 Secrets：`PULSE_WIN_UPDATE_SIGNING_KEY`（可选 Authenticode 商业代码签名证书存入 `PULSE_WIN_CODESIGN_PFX_BASE64` 与 `PULSE_WIN_CODESIGN_PASSWORD`）。
4. 发布新版：推送 `win-v2.7.0` 标签或在 GitHub Actions 手动运行 **Windows Release (Velopack)**，自动产出带签名清单的 Draft Release 供审阅发布。发布后所有已安装客户端将在启动/后台自动检测更新、验证 ECDSA 签名及 SHA-256、下载完整包并一键重启。

检查更新时只看带有本通道更新列表（`releases.<通道>.json`）的发布，仓库里有多少个 macOS 发布都不影响（`WindowsReleaseSource`）。更新只用完整包：Velopack 用增量包重拼出的安装包会重新压缩，SHA-256 与签名清单对不上，所以发布时也不再生成增量包。

---

## 四、真实 Windows x64 CI 验证与 Beta 发布记录

### 最新版本：`win-v3.0.0-beta.1`（Build 20，对齐 macOS v3.0.0）
- **GitHub Actions 分支**：`feat/pulse-windows`（基于 `origin/main` `88cb42b`，未改动 macOS 主分支及 `appcast.xml`）
- **Windows x64 CI Run**：`50582900280`（`windows-latest`，.NET 8 + `vpk 1.2.161`）
  - **Pulse.Core Tests (Windows x64)**：`19/19` 通过（0 失败，耗时 `1 s`，含 5 项新增 v2.7/v3.0 回归测试）
  - **Windows x64 Core 内存与吞吐基准**：
    - 1,000 条多平台事件入库 SQLite v4：**`17 ms`**
    - 30 天完整 `AnalyticsReport` + 6 款小组件聚合：**`58 ms`**
    - 托管堆：**`2.25 MB`** / 私有内存：**`29.98 MB`** / 进程工作集：**`77.84 MB`**（含 xUnit 测试宿主进程）
  - **Velopack 与数字签名 E2E 校验**：合法 ECDSA 签名通过、伪造签名拒绝、篡改 `.nupkg` SHA-256 拒绝、用户数据目录隔离通过。
- **已发布的 Beta 预发布版本**：
  - **Release URL**：`https://github.com/sherlockzang/Pulse/releases/tag/win-v3.0.0-beta.1`（`Pre-release`，macOS `v3.0.0` 仍保持 `Latest`）
  - **发布工作流 Run**：`50583208893`
  - **发布产物大小**：
    - `Pulse-win-x64-beta-Setup.exe`：**`139.37 MB`**
    - `Pulse-3.0.0-beta.1-win-x64-beta-full.nupkg`：**`132.15 MB`**
    - `Pulse-3.0.0-beta.1-win-x64-beta-delta.nupkg`（`2.6.2-beta.1 → 3.0.0-beta.1`）：**`0.69 MB`**（14 个文件补丁、917 个未变动）
    - `Pulse-3.0.0-beta.1-win-x64-portable.zip`：**`130.27 MB`** / `Pulse-win-x64-beta-Portable.zip`：**`132.11 MB`**
  - **云端自动更新兼容性**：沿用同一 ECDSA P-256 更新签名公钥指纹 **`55E7AD4C7A98526A`** 与 `win-x64-beta` 通道（`releases.win-x64-beta.json`），已安装的 `win-v2.6.2-beta.1` 客户端可自动检测并增量升级（私钥已存入 GitHub Secrets `PULSE_WIN_UPDATE_SIGNING_KEY`，本地备份位于 `~/.config/pulse-signing/win-update-ecdsa.pem`，未提交到仓库）。

### 历史版本：`win-v2.6.2-beta.1`（Build 18）
- CI Run `50568052466`（`14/14` 测试通过，`BENCH_INGEST_1000_MS=16`、`BENCH_REPORT_AND_WIDGET_MS=56`、`BENCH_MANAGED_HEAP_MB=1.64 MB`、`BENCH_PRIVATE_MB=28.16 MB`、`BENCH_WORKING_SET_MB=75.97 MB`）
- Release Run `50568438059`：`https://github.com/sherlockzang/Pulse/releases/tag/win-v2.6.2-beta.1`

### 仍需在真实 Windows 11 桌面完成的事项
- **交互式 Windows 11 桌面实测**：Mica/Acrylic 视觉微调、托盘常驻 `< 50 MB` 与主窗口 `< 150 MB` 的真实 GUI 工作集测量、Win11 Widgets Board（`Win+W`）固定显示与悬浮组件多屏拖动/全屏隐藏验证。
- **商业代码签名证书（可选）**：如需消除 Windows SmartScreen 提示，可配置 OV/EV Authenticode 证书 Secrets（`PULSE_WIN_CODESIGN_PFX_BASE64` / `PULSE_WIN_CODESIGN_PASSWORD`）。
