# Pulse for Windows 使用与构建发布指南

**Pulse for Windows v2.6.2（Build 18）** 是基于 **C# 12 + .NET 8 + WinUI 3 + Fluent Design + SQLite + Velopack** 构建的纯原生 Windows 11 应用，与 Pulse macOS v2.6.2 共享数据库契约 (`Contracts/schema.sql`) 和定价规则 (`Contracts/pricing-overrides.json`)，但拥有完全独立的工程目录与更新通道。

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
5. **数据安全与路径隔离**：
   - 用户数据位于 `%LOCALAPPDATA%\Pulse\`：`pulse.sqlite`、`settings.json`、`secrets.dpapi`、`pulse-widget-snapshot.json`、`backups\`。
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
4. 发布新版：推送 `win-v2.7.0` 标签或在 GitHub Actions 手动运行 **Windows Release (Velopack)**，自动产出带签名清单的 Draft Release 供审阅发布。发布后所有已安装客户端将在启动/后台自动检测更新、验证 ECDSA 签名及 SHA-256、增量下载并一键重启。

---

## 四、真实 Windows x64 CI 验证记录

- **GitHub Actions 分支**：`feat/pulse-windows`（独立工作树推送，未改动 macOS 主分支及 `appcast.xml`）
- **最新全绿 Run**：`50565780837`（`windows-latest`，.NET 8 + `vpk 1.2.161`）
  - **Pulse.Core Tests (Windows x64)**：`10/10` 通过（耗时 `40s`）
  - **Windows x64 Core 内存与吞吐基准**：
    - 1,000 条多平台事件入库 SQLite v4：**`22 ms`**
    - 30 天完整 `AnalyticsReport` + 6 款小组件聚合：**`104 ms`**
    - `ReleaseMemoryAsync` + GC 压缩后托管堆：**`1.69 MB`** / 私有内存：**`27.98 MB`** / 进程工作集：**`76.72 MB`**（含 xUnit 测试宿主进程）
  - **WinUI 3 + Widgets + Velopack 产物大小（已上传 Artifact `17340878506`）**：
    - `Pulse-win-Setup.exe`：**`138.98 MB`**
    - `Pulse-2.6.2-full.nupkg`：**`131.81 MB`**
    - `Pulse-win-Portable.zip`：**`131.81 MB`**
    - `Pulse-2.6.2-win-x64-portable.zip`：**`130.03 MB`**
    - Velopack 跨版本增量包（`2.6.2 → 2.6.3-ci.1` delta `.nupkg`）：**`0.31 MB`**
  - **Velopack 与数字签名 E2E 校验**：
    - 合法 ECDSA P-256 清单签名：**通过**
    - 伪造签名：**拒绝**
    - 篡改 `.nupkg` 字节（SHA-256 不匹配）：**拒绝**
    - 用户数据目录（`%LOCALAPPDATA%\Pulse\`）与 Velopack 应用目录隔离：**通过**
  - **Artifact 下载地址**：`https://github.com/sherlockzang/Pulse/actions/runs/50565780837/artifacts/17340878506`

### 仍需在真实 Windows 11 桌面 / 发布前完成的事项
- **交互式 Windows 11 桌面实测**：Mica/Acrylic 视觉微调、托盘常驻 `< 50 MB` 与主窗口 `< 150 MB` 的真实 GUI 工作集测量、Win11 Widgets Board（`Win+W`）固定显示与悬浮组件多屏拖动/全屏隐藏验证。
- **商业代码签名与更新私钥配置**：如需消除 Windows SmartScreen 提示，请配置 OV/EV Authenticode 证书 Secrets；首次公开 Windows Release 前请将 ECDSA P-256 私钥写入 GitHub Secrets `PULSE_WIN_UPDATE_SIGNING_KEY` 并填入公钥到 `Windows/Config/version.json`。
