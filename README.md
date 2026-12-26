<p align="center">
  <img src="Docs/assets/pulse.png" width="88" height="88" alt="Pulse">
</p>

<h1 align="center">Pulse</h1>

<p align="center">
  Pulse 是一款原生桌面应用（macOS 菜单栏 / Windows 系统托盘 Beta），集中查看 Codex、Claude Code、Antigravity 和 DeepSeek 的 AI 额度、Token 用量与预估费用。<br>
  Pulse is a native desktop app (macOS menu bar / Windows system tray Beta) for tracking AI quotas, token usage, and estimated costs across Codex, Claude Code, Antigravity, and DeepSeek.
</p>

<p align="center">
  <strong>macOS 26+ · Apple Silicon · SwiftUI · WidgetKit</strong><br>
  <strong>Windows 11 (x64) Beta · WinUI 3 · Fluent Design · Velopack</strong><br>
  <a href="https://github.com/sherlockzang/Pulse/releases/latest">下载最新版 · Download (macOS)</a>
  &nbsp; · &nbsp;
  <a href="https://github.com/sherlockzang/Pulse/releases/tag/win-v3.2.8-beta.1">下载 Windows 版 (Beta) · Windows (Beta)</a>
  &nbsp; · &nbsp;
  <a href="https://github.com/sherlockzang/Pulse/releases">版本记录 · Releases</a>
  &nbsp; · &nbsp;
  <a href="LICENSE">MIT</a>
</p>

## 用 Pulse 能看到什么？ · What can you see?

单击菜单栏图标，查看 Codex（支持多账号）和 Antigravity 的剩余额度与重置时间，以及 Codex 重置卡。切到「今日用量」查看各工具消耗的 Token，包括按量计费的 DeepSeek。想了解哪个项目花得最多，打开总览，可按工具、模型、项目或会话分析用量与费用，也可用六款桌面小组件随时查看。

Click the menu bar icon to check your remaining Codex (multi-account supported) and Antigravity quotas and reset times, plus Codex reset cards. Switch to **Today** for token counts across tools, including pay-as-you-go DeepSeek. To see where the money goes, open the dashboard to analyze usage and costs by tool, model, project, or session—or keep the numbers on your desktop with six widgets.

| 功能 · Feature | 中文 | English |
| --- | --- | --- |
| Codex | 按登录账号并排查看 5 小时和周额度、重置卡和到期时间。菜单栏可自动跟随或固定账号，支持本机备注。 | Compare five-hour and weekly limits, reset cards, and expiration dates per account. Follow the active Codex window or pin an account. Add local aliases. |
| Claude Code | 统计本机和 Claude Desktop 中的会话用量，查看额度并注明记录时间。在线查询默认关闭。 | Track usage from local and Claude Desktop sessions, and see quotas with the time they were recorded. Online queries are off by default. |
| Antigravity | 分别查看 Gemini 和 Claude / GPT 的额度与重置时间。 | See separate quota windows and reset times for Gemini and Claude / GPT. |
| DeepSeek | 查看今日用量、近 30 天用量及 API 费用估算。 | Check today’s usage, 30-day totals, and estimated API costs. |
| 额度预测 · Quota outlook | 按近期消耗速度预测额度能否用至重置，以及预计何时用尽。 | One sentence on whether a quota lasts until it resets at the current pace, and about when it runs out. |
| 分析 · Analytics | 按工具、模型、项目或会话筛选，查看热力图，导出 CSV 或 JSON。 | Filter by tool, model, project, or session. Explore the heatmap and export CSV or JSON. |
| 费用 · Costs | 对比 API 估算、实际账单和订阅月费。金额前的 `≥` 表示只计入已定价的用量。 | Compare API estimates, recorded charges, and subscriptions. A `≥` marks a lower bound when some usage lacks pricing. |
| 成本模拟 · Cost simulator | 查看同样的 Token 换成其他模型要多少钱。 | See what the same tokens would cost with other models. |
| 洞察 · Insights | 用量为什么增加或减少，来自哪些模型和项目，可以怎样优化。 | Why usage went up or down, which models and projects caused it, and what to do about it. |
| 回顾 · Recap | 周报、月报、年度报告和分享卡片。卡片只在本机生成。 | Weekly, monthly, and yearly reports with share cards made on your Mac. |
| 提醒 · Alerts | 额度偏低、预计提前用尽、额度恢复和用量异常时提醒，默认关闭。 | Alerts for low, soon exhausted, and recovered quotas, and for unusual usage. Off by default. |
| 自定义 · Customize | 调整总览模块，选择菜单栏的图标、指标、账号和顺序。 | Arrange the overview, and choose the menu bar’s icon, metrics, accounts, and order. |
| 语言 · Languages | 中文和英文，随时切换。 | English and Chinese. Switch at any time. |
| 小组件 · Widgets | 六款桌面小组件，涵盖今日用量、配额、模型排行和活跃热力图。 | Six desktop widgets cover daily usage, quotas, model rankings, and activity. |

## 3.0 用量分析 · Usage analytics

在「总览」点击热力格查看模型占比和每小时用量，或打开「放大分析」，从月、日一路查看到 30 分钟。点击项目的会话数查看匹配记录。时间范围按本机时区计算，包含开始、不含结束。费用为 API 估价，缺少记录时不补零。

Select a heatmap day for its hourly and model breakdown, zoom from months to half hours, or select a project's session count. Local time ranges include the start and exclude the end. Costs are API estimates. Missing observations stay unknown.

[3.2.9 额度预测文案 · Forecast wording](Docs/releases/3.2.9.md) · [3.2.8 额度用尽预测 · Quota forecast](Docs/releases/3.2.8.md) · [3.2.7 洞察与回顾的项目名 · Project names in insights and recaps](Docs/releases/3.2.7.md) · [3.2.6 更换模型的建议 · Model suggestion](Docs/releases/3.2.6.md) · [3.2.5 最多项目与会话的名字 · Top project and session names](Docs/releases/3.2.5.md) · [3.2.4 菜单栏面板高度 · Menu bar panel height](Docs/releases/3.2.4.md) · [3.2.3 侧边栏额度卡片 · Sidebar quota card](Docs/releases/3.2.3.md) · [3.2.2 设置窗口内存修复 · Settings memory fix](Docs/releases/3.2.2.md) · [3.2.1 Codex 用量修复 · Codex usage fix](Docs/releases/3.2.1.md) · [3.2.0 提醒、回顾、成本模拟与英文界面 · Alerts, recaps, cost simulator, and English](Docs/releases/3.2.0.md) · [3.1.4 常驻菜单栏修复 · Menu bar persistence fix](Docs/releases/3.1.4.md) · [3.1.3 工具栏修复 · Toolbar fix](Docs/releases/3.1.3.md) · [3.1.2 工具栏精简 · Toolbar cleanup](Docs/releases/3.1.2.md) · [3.1.1 自定义时段保留 · Persistent custom range](Docs/releases/3.1.1.md) · [3.1.0 原生 UI 重构 · Native UI refresh](Docs/releases/3.1.0.md) · [3.0.2 菜单栏密度 · Menu bar density](Docs/releases/3.0.2.md) · [3.0.1 快览修复 · Panel fix](Docs/releases/3.0.1.md) · [3.0 变更记录与安装说明 · Release notes](Docs/releases/3.0.0.md) · [数据口径与兼容性 · Data and compatibility](Docs/14-Pulse-3.0.md)

## 多账号 · Multiple accounts

Pulse 可读取标准 Codex 登录和 AI Switcher 中已连接的桌面账号。相同账号只显示一次。点击菜单栏的账号行查看明细、编辑备注或固定账号。退出后该账号自动隐藏，重新登录后恢复备注。只改变 Pulse 的显示，不切换 Codex 登录。「今日用量」仍按工具汇总。

Pulse recognizes the default Codex login and connected AI Switcher desktop profiles. Duplicate logins appear once. Expand an account in the menu bar to view details, rename it locally, or pin it. Signed-out accounts disappear and regain their aliases on return. This selection only affects Pulse. Daily usage stays grouped by tool.

## 安装与更新 · Install and update

### macOS

- **首次安装 · First install**　从 [Releases](https://github.com/sherlockzang/Pulse/releases/latest) 下载 DMG，打开后将 Pulse 拖至「应用程序」。<br>Download the DMG, open it, and drag Pulse to Applications.
- **已有用户 · Existing users**　在「设置 → 软件更新」检查更新，下载后选择安装并重新启动。<br>Open **Settings → Software Update** in Pulse, check for updates, then install and relaunch.
- **签名 · Signing**　3.2.9 使用本地临时签名，未经 Apple 公证。macOS 可能阻止首次打开。应用内更新包另有 Sparkle EdDSA 签名。<br>Version 3.2.9 is ad hoc signed and has not been notarized by Apple. macOS may block the first launch. In-app update archives carry a separate Sparkle EdDSA signature.

### Windows (Beta)

> [!NOTE]
> Windows 11 (x64) 版本目前为 **Beta 预发布**，源码位于独立分支 [`feat/pulse-windows`](https://github.com/sherlockzang/Pulse/tree/feat/pulse-windows)，与 macOS 版本及更新通道互不影响。<br>
> Pulse for Windows (x64) is currently in **Beta** on the separate [`feat/pulse-windows`](https://github.com/sherlockzang/Pulse/tree/feat/pulse-windows) branch and uses an independent update channel.

- **首次安装 · First install**　从 [win-v3.2.8-beta.1](https://github.com/sherlockzang/Pulse/releases/tag/win-v3.2.8-beta.1) 下载 `Pulse-win-x64-beta-Setup.exe` 安装（无需管理员权限），或解压 Portable ZIP 直接运行。<br>Download `Pulse-win-x64-beta-Setup.exe` from [win-v3.2.8-beta.1](https://github.com/sherlockzang/Pulse/releases/tag/win-v3.2.8-beta.1) (per-user install, no admin required), or extract the Portable ZIP.
- **已有用户 · Existing users**　通过独立的 **Velopack Beta 通道**自动检查并下载完整更新包，更新过程完整保留本地数据库与个人设置。如果更新失败，下载上面的 `Setup.exe` 覆盖安装即可。<br>Updates arrive as full packages via the independent **Velopack Beta** channel while preserving your local database and settings. If an update fails, install the `Setup.exe` above over the current version.
- **签名 · Signing**　安装包暂未进行 Authenticode 代码签名，首次运行可能触发 Windows SmartScreen 提示；应用内更新清单使用 ECDSA P-256 签名并校验 SHA-256。<br>The installer is not yet Authenticode-signed, so Windows SmartScreen may warn on first run. In-app update manifests are signed with ECDSA P-256 and verified with SHA-256.

## 数据来源 · Data sources

Pulse 从本机会话日志增量统计用量，记录保存在本地 SQLite 数据库中。全新安装默认启用本机登录状态读取和 Codex 联网查询，可在「设置 → 数据源」关闭。重置卡查询只读。Antigravity 实时配额优先通过已登录的 `agy usage --json` 获取，也可导入额度快照。导出文件可能含项目路径和会话标识，分享前请检查。

Pulse reads local session logs incrementally and stores usage in SQLite. New installs enable local sign-in detection and online Codex quota checks by default. Manage both under **Settings → Data Sources**. Reset card lookups are read-only. For Antigravity quotas, Pulse prefers an authenticated `agy usage --json` command and also accepts imported snapshots. Review exports before sharing, as they may include project paths and session IDs.

## 从源码构建 · Build from source

macOS 26+ · Apple Silicon · Swift 6.2+ · Xcode Command Line Tools

```bash
./scripts/fetch-sparkle.sh
./scripts/build-app.sh
```

生成的应用位于 `build/Pulse.app`。开发者可运行 `./scripts/run-tests.sh` 检查核心逻辑。<br>
The build produces `build/Pulse.app`. Developers can run `./scripts/run-tests.sh` to check the core logic.

[架构 · Architecture](Docs/03-cross-platform-architecture.md) · [更新与部署 · Updates](Docs/06-updates-and-deployment.md) · [许可证 · License](LICENSE) · [致谢 · Credits](NOTICE)
