<p align="center">
  <img src="Docs/assets/pulse.png" width="88" height="88" alt="Pulse">
</p>

<h1 align="center">Pulse</h1>

<p align="center">
  Pulse 是一款原生 macOS 菜单栏应用，集中查看 Codex、Antigravity 和 DeepSeek 的 AI 额度、Token 用量与预估费用。<br>
  Pulse is a native macOS menu bar app for tracking AI quotas, token usage, and estimated costs across Codex, Antigravity, and DeepSeek.
</p>

<p align="center">
  <strong>macOS 26+ · Apple Silicon · SwiftUI · WidgetKit</strong><br>
  <a href="https://github.com/sherlockzang/Pulse/releases/latest">下载最新版 · Download</a>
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
| Antigravity | 分别查看 Gemini 和 Claude / GPT 的额度与重置时间。 | See separate quota windows and reset times for Gemini and Claude / GPT. |
| DeepSeek | 查看今日用量、近 30 天用量及 API 费用估算。 | Check today’s usage, 30-day totals, and estimated API costs. |
| 分析 · Analytics | 按工具、模型、项目或会话筛选，查看热力图，导出 CSV 或 JSON。 | Filter by tool, model, project, or session. Explore the heatmap and export CSV or JSON. |
| 费用 · Costs | 对比 API 估算、实际账单和订阅月费。金额前的 `≥` 表示只计入已定价的用量。 | Compare API estimates, recorded charges, and subscriptions. A `≥` marks a lower bound when some usage lacks pricing. |
| 小组件 · Widgets | 六款桌面小组件，涵盖今日用量、配额、模型排行和活跃热力图。 | Six desktop widgets cover daily usage, quotas, model rankings, and activity. |

## 3.0 用量分析 · Usage analytics

在「总览」点击热力格查看模型占比和每小时用量，或打开「放大分析」，从月、日一路查看到 30 分钟。点击项目的会话数查看匹配记录。时间范围按本机时区计算，包含开始、不含结束。费用为 API 估价，缺少记录时不补零。

Select a heatmap day for its hourly and model breakdown, zoom from months to half hours, or select a project's session count. Local time ranges include the start and exclude the end. Costs are API estimates. Missing observations stay unknown.

[3.0 变更记录与安装说明 · Release notes](Docs/releases/3.0.0.md) · [数据口径与兼容性 · Data and compatibility](Docs/14-Pulse-3.0.md)

## 多账号 · Multiple accounts

Pulse 可读取标准 Codex 登录和 AI Switcher 中已连接的桌面账号。相同账号只显示一次。点击菜单栏的账号行查看明细、编辑备注或固定账号。退出后该账号自动隐藏，重新登录后恢复备注。只改变 Pulse 的显示，不切换 Codex 登录。「今日用量」仍按工具汇总。

Pulse recognizes the default Codex login and connected AI Switcher desktop profiles. Duplicate logins appear once. Expand an account in the menu bar to view details, rename it locally, or pin it. Signed-out accounts disappear and regain their aliases on return. This selection only affects Pulse. Daily usage stays grouped by tool.

## 安装与更新 · Install and update

- **首次安装 · First install**　从 [Releases](https://github.com/sherlockzang/Pulse/releases/latest) 下载 DMG，打开后将 Pulse 拖至「应用程序」。<br>Download the DMG, open it, and drag Pulse to Applications.
- **已有用户 · Existing users**　在「设置 → 软件更新」检查更新，下载后选择安装并重新启动。<br>Open **Settings → Software Update** in Pulse, check for updates, then install and relaunch.
- **签名 · Signing**　3.0.0 使用本地临时签名，未经 Apple 公证。macOS 可能阻止首次打开。应用内更新包另有 Sparkle EdDSA 签名。<br>Version 3.0.0 is ad hoc signed and has not been notarized by Apple. macOS may block the first launch. In-app update archives carry a separate Sparkle EdDSA signature.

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
