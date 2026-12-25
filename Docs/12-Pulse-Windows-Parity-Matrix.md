# Pulse for Windows — macOS v3.2.7 (Build 35) 功能对照清单

> 基准版本：**Pulse macOS v3.2.7（Build 35）**，仍有差异的界面功能见第八节  
> 目标产品：**Pulse for Windows v3.2.7-beta.1（Build 35）**  
> 技术栈：**C# 12 + .NET 8 + WinUI 3（Windows App SDK 1.6）+ Fluent Design（Mica / Acrylic）+ SQLite (Schema v6) + Velopack 1.2 + 原生 Win11 Widgets Board + 可选轻量原生悬浮小组件**  
> 红线约束：零 Electron、零 Chromium、零 WebView2 主界面、零 Node.js 常驻服务、不修改现有 macOS 代码及 `appcast.xml` 更新通道。

---

## 一、核心引擎与数据层 (`Pulse.Core`)

| 模块 / 功能 | macOS v2.6.2 基准 | Pulse for Windows 实现 | 验证方式 |
| --- | --- | --- | --- |
| SQLite Schema v4 (12 表 / 5 索引) | `Contracts/schema.sql`, `PulseSQLiteStore.swift` | 直接共享 `Contracts/schema.sql`，`PulseSqliteStore.cs`（WAL、`cache_size=-1536`、`quick_check` 损坏自愈与备份恢复） | xUnit + Windows CI |
| Schema 迁移 `v1→v2→v3→v4` | 在线备份后迁移（v4 仅重置 Codex 事件与游标） | `PulseSqliteStore.MigrateWithBackup` 完整对齐 | xUnit 迁移测试 |
| 增量游标与流式解析 | 64 KB 分块 + `zstd` 流式 + 512B 预筛 + 4MB 行上限 | `StreamingLineScanner.cs`（`ZstdSharp.Port` + 64 KB 流式 + 尾部未完成行保护） | xUnit 增量/截断/zst |
| 定价引擎（33 条内置规则） | `Contracts/pricing-overrides.json`, `PricingEngine.swift` | 直接共享 `Contracts/pricing-overrides.json`，`PricingEngine.cs` 精确还原候选项归一化、长上下文 2x/1.5x、DeepSeek 谷期 0.5x（含 2026-08-23 起周末全天谷期）、Codex `fast`/`priority` 2x & `ultrafast` 6x、5m/1h 缓存写价格 | xUnit 黄金计价对拍 |
| OpenRouter 实时价格同步 | `openrouter-pricing.json`（24h 缓存） | `PricingEngine.ParseOpenRouterModelsJson` + `%LOCALAPPDATA%\Pulse\openrouter-pricing.json` | xUnit |
| 多货币与汇率同步 | 9 币种 + `open.er-api.com/v6/latest/USD`（24h 缓存） | `CurrencyCode` + `LiveExchangeRateStore` | xUnit |
| Codex 解析（TUR + 混杂 pre-TUR + 子代理隔离） | `CodexJSONLParser.swift` | `CodexJsonlParser.cs`（优先 `payload.id`，防止子代理覆盖父会话；保留 pre-TUR；跳过心跳重复） | xUnit |
| Codex 配额 & 重置卡（只读） | `wham/usage` + `wham/rate-limit-reset-credits`（1h/5m 缓存，不存卡号，只读不兑换） | `CodexQuotaMapper.cs` + `CodexProviderAdapter.cs`（区分确认 0 张 / 未开启 / 未提供 / 未同步，逐张本地到期时间，24h 内高亮） | xUnit |
| Antigravity 解析与双池配额 | Brain `transcript.jsonl` + `conversation_summaries.db` + `agy usage --json` → Cloud Code（`daily` 优先 + 故障守卫）→ JSON/statusline | `AntigravityScanner.cs` + `AntigravityQuotaMapper.cs` + `AntigravityProviderAdapter.cs`；**严格按 Gemini → Claude / GPT (`3p`) 顺序展示**，独立统计不平均 | xUnit |
| DeepSeek Harness (`.dsh`) | 3 层重放去重（`end-seed`、`seedLength`、`dsh_message_owners`）+ 分离推理 Token + 仅用量与费用 | `DeepSeekHarnessParser.cs` + `DeepSeekProviderAdapter.cs`（`ShowsQuota = false`，绝不伪造额度） | xUnit |
| Claude Code / Gemini CLI / OpenCode / Command Code / Token Harbor / Custom Gateway / Muse | `AdditionalParsers.swift`, `OtherProviderAdapters.swift` | 全部移植（含 OpenCode 与 Antigravity SQLite 的 WSL/WAL 安全本地快照拷贝） | xUnit |
| Cursor / Copilot / 豆包 | 占位 / 不支持 | 低优先级占位（`Cursor`/`Copilot` 清晰标示未连接，`Doubao` 不支持私有 Cookie） | 静态检查 + UI |
| 额度消耗速度预测 | ≤24h 窗口且经过 ≥10% 后线性外推 `ProjectedExhaustion` / `IsAtRisk` | `QuotaWindowSnapshot.ProjectedExhaustion` & `ExpectedUsedFraction` | xUnit |
| 预警引擎（默认关闭） | `low5` > `low20` + 预测耗尽 + 恢复提醒（1h 冷却 + Antigravity 滑动截止防误报） | `QuotaAlertEngine.cs`（完整对接 Win11 原生 Toast 通知） | xUnit |
| 刷新调度 | 60s 默认（15s 下限）、指数退避 `[60,120,300,900]`、2 次失败标记过期、跨重置确认 | `RefreshCoordinator.cs` | xUnit |
| 外部只读共享 `usage.json` | opt-in，含 `runsOutAt` / `credits` / `resetsAvailableCount` | `UsageSharingExporter.cs`（`%LOCALAPPDATA%\Pulse\Shared\usage.json` + 当前用户 ACL） | xUnit |

## 二、Windows 平台服务与安全 (`Pulse.Windows.Services`)

| 能力 | 实现方案 |
| --- | --- |
| 凭据安全存储 | Windows Credential Manager (`advapi32.dll` `CredWriteW`/`CredReadW`/`CredDeleteW`) + DPAPI (`ProtectedData`, `CurrentUser`) 兜底；禁止明文落盘 |
| 多环境目录兼容 | Windows 原生 (`%USERPROFILE%`, `%LOCALAPPDATA%`, `%APPDATA%`) + 用户自定义路径 + WSL (`wsl.exe -l -v` UTF-16LE, `\\wsl.localhost\`/`\\wsl$\`, SQLite 本地快照拷贝, POSIX→UNC CWD 映射) |
| 子进程安全 | `CreateNoWindow=true` + Windows Job Object (`KILL_ON_JOB_CLOSE`)，杜绝孤儿进程 |
| 文件监听 | `FileSystemWatcher` 多目录监听 + 2.5s 防抖与异常自恢复 |
| 睡眠唤醒与网络变化 | `SystemEvents.PowerModeChanged` + `NetworkChange.NetworkAvailabilityChanged` |
| 开机自启动 | `HKCU\Software\Microsoft\Windows\CurrentVersion\Run` 写入 `"<exe>" --startup`（静默启动到托盘） |
| 单实例与深链接 | 每用户 `Mutex` + `NamedPipe` 转发 `pulse://` + `HKCU\Software\Classes\pulse` 自愈注册 |
| 内存释放 | `LOH CompactOnce` + `GC.Collect` + `EmptyWorkingSet`（关闭/最小化/遮挡 12s 挂起视图） |
| 远程自动更新（独立于 macOS） | **Velopack 1.2.161**（GitHub Releases 或自定义 HTTPS 源，`stable`/`beta` 通道）+ **ECDSA P-256 分离签名清单 `pulse-win-manifest.json.sig` + SHA-256 包校验**（拒绝未授权/篡改包；更新不破坏 DB/设置/凭据） |

## 三、UI、交互与六大页面 (`Pulse.Windows.App`)

| 页面 / 界面 | macOS v2.6.2 对齐项 |
| --- | --- |
| 系统托盘图标 | 原生 `Shell_NotifyIconW`，自动监听 `SystemUsesLightTheme` 切换深浅图标；**单击仅展开快速面板**，Alt+单击立即刷新，右键菜单（打开总览/实时配额/会话与项目/切换剩余或已用/立即刷新/桌面悬浮小组件开关/检查更新/设置/退出） |
| 快速面板 (`QuickPanelWindow`) | 无边框 Acrylic 弹出面板（不抢主窗口焦点，Esc/点外部关闭，多屏自适应）；`额度`/`今日用量`、`剩余`/`已用`、服务故障警示、图钉过滤、可展开卡片 + `...` 快捷菜单、Codex 5h/周+重置卡及展开明细、Antigravity Gemini→Claude/GPT、DeepSeek 仅用量与费用、复制摘要、底栏状态/打开主窗口/刷新/设置 |
| 主窗口外壳 (`MainWindow`) | Win11 Mica 材质、可折叠 `NavigationView` 侧边栏（`Ctrl+Shift+S`，收起后左上角切页菜单）、底部实时额度简卡、日期预设（今天/7 天/30 天/90 天/全部）+ 自定义日期 Flyout（7 个快捷标签）+ 前后周期步进、USD/CNY 切换、JSON/CSV 导出、刷新（`Ctrl+R`）、设置（`Ctrl+,`）、最小化/关闭释放视图内存 |
| 1. 总览 (`OverviewPage`) | 等宽 Bento 双卡（Token 总量+API 估算说明/缓存节省/四项拆分/分布条；历史 2×2+Top 模型占比）、按工具/按公司分布卡 + 内联模型抽屉、趋势堆叠柱图 + 15 周周一热力图、底部四分页长表（每日细目/模型明细/项目用量+项目组编辑/对比分析+复制 CSV） |
| 2. 实时配额 (`QuotasPage`) | 上游服务状态栏、Codex 5h/周进度条（含匀速参考线）+ 重置卡数量与「到期明细」、Antigravity Gemini→Claude/GPT 独立两组 5h/周进度条、DeepSeek 按量计费独立卡（今日/API/30d） |
| 3. 会话与项目 (`SessionsPage`) | Master-Detail 分栏视图（搜索全部会话及次要模型、排序、按工具/公司筛选）、右侧检查器（2×3 KPI、五段 Token 构成条、模型列表、TTFT/TPS/压缩次数、打开目录/复制路径/复制 ID） |
| 4. 时段与热力图 (`ActivityPage`) | 按模型堆叠趋势、53 周周一热力图（点击联动详情）、24 小时单日回溯（前后日/日期选择器/今天）、昼夜四时段节律、24h 柱图、周一至周日柱图 |
| 5. 成本与订阅 (`CostsPage`) | 4 KPI（API 估算/缓存已省/固定订阅月费/API 账单）、按公司/工具成本明细（可展开单模型规则）、当前账期订阅 ROI 对比（独立于顶部日期范围）、行内固定订阅编辑（含续费日 1–31） |
| 6. 洞察与诊断 (`InsightsPage`) | 3 子标签：深度洞察（公司汇总、对比表、TTFT/tok/s、模型×推理强度 P50/P90/Max、项目压缩习惯风险）、本地存储（只读扫描+分级标签+Markdown 报告导出）、数据与诊断（OpenRouter 同步、汇率同步、清除 Pulse 数据、数据源健康状态、联网目标透明声明） |
| 设置窗口 (`SettingsWindow`) | 8 大分页：通用、托盘与快速面板、桌面小组件（Win11 原生 + 可选桌面悬浮组件默认关闭）、数据源与 WSL、模型价格、通知提醒、软件更新（Velopack + 签名验证 + 更新日志 + 进度 + 回滚说明）、关于与致谢（MIT 开源致谢） |

## 四、六款小组件（Win11 Widgets Board + 可选桌面悬浮组件）

共享 `%LOCALAPPDATA%\Pulse\pulse-widget-snapshot.json`（schema v2）与主程序内存快照，**绝不重复扫描日志或重复请求接口**。悬浮组件**默认关闭**，未启用时不创建任何额外窗口或常驻进程。

| # | 小组件 | 尺寸 | 关键内容 | 深链接 |
| --- | --- | --- | --- | --- |
| 1 | 今日用量 (`PulseSummary`) | 小 / 中 / 大 | 今日 Token+较昨日涨跌+API 估值；中号加 7d 与 14d 曲线；大号加 30d、柱图与 Top 3 模型 | `pulse://today` |
| 2 | 实时配额 (`PulseQuotas`) | 小 / 中 / 大 | 跨平台 5h/周额度条、流速预警、重置倒计时、Codex 重置卡提示、大号瓶颈标注 | `pulse://quotas` |
| 3 | Antigravity 额度 (`PulseAntigravityQuotas`) | 小 / 中 / 大 | 独立展示 Gemini（前）与 Claude / GPT（后）的 5h/周额度与重置时间 | `pulse://quotas` |
| 4 | 今日模型 (`PulseDailyModels`) | 小 / 中 / 大 | 今日 Top 3/4/6 模型占比条与 Token 数 | `pulse://models-today` |
| 5 | 热门模型 (`PulseTopModels`) | 小 / 中 / 大 | 近 7 天（或 30 天）Top 3/4/6 模型占比条与总量 | `pulse://models` |
| 6 | 活跃热力图 (`PulseHeatmap`) | 中 / 大 | 24/28 周周一热力图、连续活跃天数胶囊、历史总量与活跃天数 | `pulse://activity` |

## 五、macOS v2.7.0 + v3.0.0 新增对齐项（`win-v3.0.0-beta.1`）

| 模块 / 功能 | macOS v2.7.0 / v3.0.0 基准 | Pulse for Windows v3.0.0-beta.1 实现 | 验证方式 |
| --- | --- | --- | --- |
| Codex 多账号与独立重置卡 | `CodexAccounts.swift`, `CodexAccountViews.swift` | `CodexAccounts.cs` + `CodexProviderAdapter.cs`（发现并去重 AI Switcher / 标准目录 / 自定义 / WSL `auth.json` + CredMan；独立 WHAM & 重置卡轮询、429 独立退避、登出自动清理；置顶账号与本地备注；未知重置卡显示「未知」） | xUnit (`CodexAccounts_DeduplicatesAndResolvesPinFallback`) |
| 真实采样消耗速度预测 (`QuotaPace`) | 60 分钟窗口实时预测 | `PulseSqliteStore.ComputeQuotaPaceAsync`（≥3 样本、≥10 分钟跨度、≥2 次单调递增、间隔 ≤20 分钟、新鲜度 ≤15 分钟；UI 重置时间优先展示） | xUnit (`QuotaPace_RequiresThreeSamplesTenMinutesTwoIncreases`) |
| 自定义 Credits 网关多周期预算 | `GatewayBudget.swift`, `/v1/usage/daily-credit?days=31` | `GatewayBudget.cs` + `CustomCreditsProviderAdapter`（日/周/月预算、自动推导限额、自定义周/月起始与时区；拒绝缺失、重复与 `mock` 历史数据） | xUnit (`GatewayBudget_ComputesPeriodsDerivesLimitsAndRefusesMissingHistory`) |
| 可缩放趋势分析 (`TrendSeries`) | `Trend.swift`（30m/h/d/M、最早峰值、仅活跃均值） | `Trend.cs` + `OverviewPage` 放大分析面板（`30 分钟 / 小时 / 日 / 月`、固定柱与 `[start, end)` 下钻） | xUnit (`TrendSeries_EarliestPeakTie_ActiveOnlyMean_AndSessionMatching`) |
| 全局范围与会话/项目筛选升级 | `company` 全局作用域、`ProjectChoice`、`unpricedEvents`、`SessionSummary.matches` | `AnalyticsEngine.cs` + `MainWindow.cs` / `DashboardPages.cs`（可点击公司/项目/模型全局筛选条 + 「清除全部筛选」；项目页多维度排序 / Top-N / 未计价标识 / 会话跳转；会话页统一 `SessionSummary.Matches`） | xUnit + CI 构建 |
| 热力图检视与半开区间日期修正 | 15w/53w 检视器、完整周历开关、`exclusiveEnd`、`provider:sessionId` | `PulseDateHelpers.DateRange(..., exclusiveEnd)` + 动态 `TimeZoneInfo` 活跃天数 + `COUNT(DISTINCT provider_id \|\| ':' \|\| session_id)` | xUnit (`PulseDateHelpers_ExclusiveEnd_UsesHalfOpenInterval`) |

## 六、macOS v3.0.1 – v3.1.4 新增对齐项（`win-v3.1.4-beta.1`）

| 模块 / 功能 | macOS v3.0.1–v3.1.4 基准 | Pulse for Windows v3.1.4-beta.1 实现 | 验证方式 |
| --- | --- | --- | --- |
| 快速面板稳定切换与默认获焦 | v3.0.1 切换归零、v3.1.4 弹窗即刻获焦 | `QuickPanelWindow.SwitchTab`（收起详情并复位滚动条）+ `SetForegroundWindow` + `Activate()` | Windows CI |
| 托盘显示密度与多行悬停预览 | v3.0.2 三档密度、按密度记忆 Codex 账号名、多行 tooltip | `TrayDisplayDensity` + `TrayTooltipFormatter`（127 字符安全截断、极简省略 `%`、重置与预计用尽）+ 设置页实时预览 + 托盘右键 Codex 账号子菜单 | xUnit + Windows CI |
| 持久自定义时段与快捷区间 | v3.1.1 跨预设/页面/重启保留、临时下钻不覆盖 | `PulsePreferences.SavedCustomRange*` + `SelectPresetAsync` / `SaveAndSelectCustomIntervalAsync` / `SelectSavedCustomIntervalAsync` / `ClearSavedCustomIntervalAsync` / `SelectTemporaryIntervalAsync` + 7 快捷区间标签 | xUnit + Windows CI |
| 紧凑原生工具栏与合并日期按钮 | v3.1.2–v3.1.3 移除 `<`/`>`、5 项紧凑分段、合并日历按钮、检查器开关 | `MainWindow` 移除翻页箭头，收紧为 `今天/7天/30天/90天/全部`，合并 `📅 12/11-12/20`（单击切回、激活再点编辑、右键编辑/清除），新增 `剩余/已用` 切换、`Ctrl+Shift+C`、`Ctrl+Alt+I`、会话列表右键菜单 | Windows CI |
| 语义化 Fluent 卡片材质 | v3.1.0 原生语义色与容器 | `Card()` 优先解析 `CardBackgroundFillColorDefaultBrush` / `CardStrokeColorDefaultBrush`，默认窗口 `1240×780`、最小 `1120×660` | Windows CI |

## 七、macOS v3.2.0 – v3.2.1 新增对齐项（`win-v3.2.1-beta.1`, Build 29）

| 模块 / 功能 | macOS v3.2.0 / v3.2.1 基准 | Pulse for Windows v3.2.1-beta.1 实现 | 验证方式 |
| --- | --- | --- | --- |
| 中英文多语言（共享 `.strings`） | `Localization.swift`, `en.lproj/Localizable.strings` | `PulseLocalization.cs` + `WindowsEnglishStrings.cs`（直接嵌入 `Resources/Localization/en.lproj/Localizable.strings`，支持 `%@`/`%n$@`/`{n\|singular\|plural}`、旧版安装保持中文、实时切换界面与 Adaptive Card 小组件） | xUnit + Windows CI |
| SQLite Schema v6 与无损损坏恢复 | `v5` (`resume_state`)、`v6` (重置 Codex 游标)、不降级高版本 | `PulseSqliteStore.cs`（`DatabaseRecoveryMode`、`CheckAndRecoverIfDamaged` 同步移走 `-wal`/`-shm`、高版本只读保留、`CompactQuotaHistoryAsync`、`ModelRanking`、四分位 `HeatScale`） | xUnit (`Pulse321Tests`) |
| Codex 并行解析与 v3.2.1 孪生去重修复 | 并行读取 + 串行 `IngestAsync` + 仅限 `restatingSessions` 去重 | `CodexJsonlParser.cs`（`CodexResumeState`、`compacted` 200B 快速检测与 `Max` 去重、fork `ownsSession`）+ `CodexProviderAdapter.cs`（有界并行解析 + 作用域限定 `RemoveTwinsUnlocked`） | xUnit (`Pulse321Tests`) |
| Claude Code / Desktop / StatusLine | 默认关闭联网、1m 节奏、`Retry-After`、401 拒绝缓存、`Newest` 合并 | `ClaudeDataSources.cs` + `ClaudeProviderAdapter.cs` + `Pulse.exe --claude-statusline` 接收端（支持 Desktop `local_*.json`、额度缓存、`PacesItself = true`、过期提示与设置快捷跳转） | xUnit (`Pulse321Tests`) |
| 定价 2.0 与费用模拟 | `:variant` 隔离、OpenRouter 缺失缓存价=输入价、`CostSimulation` | `PricingEngine.cs`（v2 缓存自动升级、长上下文附加费、`PriceBook`）+ `CostSimulation.cs` + `CostsPage` 模拟器与更便宜替代建议 | xUnit (`Pulse321Tests`) |
| 预警 2.0 与用量异常检测 | 周期追踪、多账号防误报、`RecoveryOnlyAfterLow`、`ExhaustionLead.Late`、`UnusualUsage` | `QuotaAlertEngine.cs` + `UnusualUsage.cs`（合并低额度+预计用尽文案、测试通知、最近提醒记录） | xUnit (`Pulse321Tests`) |
| 模块化仪表盘与自定义总览 | 可排序/半宽/显隐模块 + `Recap` 卡片 | 拆分 `Views/Dashboard/` 9 个模块（移除 `DashboardPages.cs`），`DashboardLayout.cs`、`DashboardViewState.cs`、新增 `RecapPage`（`Ctrl+7`、周期覆盖说明、PNG 导出） | Windows CI |
| 趋势、扫描与增长归因 | `TrendScale.Week`、`HeatScale` 四分位、`SeriesSlots`、`SessionScan`、`GrowthAnalysis`、`UsageAdvice` | `Trend.cs`、`SessionScan.cs`、`GrowthAnalysis.cs`、`UsageRecap.cs`、8 色自适应色盲友好调色板（`PulseVisualControls.cs`） | xUnit (`Pulse321Tests`) |
| 状态检测与存储风险修正 | Next.js `active_changes` 解析、风险级别细化 | `ServiceStatusClient.DeepSeekHealth` + `LocalDiskStorageScanner`（`archived_sessions`/`Gemini tmp` 为 `ReviewFirst`，`Codex cache` 为 `SafeToClear`） | xUnit (`Pulse321Tests`) |
| 设置与快速面板完善 | 托盘样式/符号/多账号/卡片排序/AG 池显隐/自定义路径/Claude 目录 | `SettingsWindow.cs` + `QuickPanelWindow.cs`（24h 柱图与 Top 3、AG 隐藏池过滤、Claude 过期引导、`pwsh`→`powershell.exe` 回退） | Windows CI |

## 八、macOS v3.2.3 – v3.2.7 移植项（`win-v3.2.7-beta.1`, Build 35）

| macOS 版本 | 移植内容 | 实现 | 验证方式 |
| --- | --- | --- | --- |
| v3.2.3 | 侧边栏额度卡片显示所有已追踪、且有 5 小时或周百分比的工具，单个模型的限额不顶替工具额度 | `ProviderQuotaState.SummaryWindows`、`MainWindow.BuildQuotaCard` | xUnit (`Pulse327Tests`) + UI 冒烟 |
| v3.2.4 | 快速面板高度跟随卡片内容（220–620），按两个标签页中较高的一个计算 | `QuickPanelWindow.Fit` / `MeasureCards` | UI 冒烟 |
| v3.2.5、v3.2.7 | 使用回顾、分享卡片和「单个会话占比」提示改用能区分的项目名，DeepSeek Harness 默认文件夹不算项目 | `ProjectFolder`、`ProjectSummary.Headline`、`SessionSummary.Headline` | xUnit |
| v3.2.6 | 更换模型的建议只推荐有公开标价的模型，文案与 macOS 一致 | `PricingEngine.HasPublishedPrice` | xUnit |
| — | 清除 Pulse 数据前先确认 | `InsightsPage.BuildClearDataDialog` | UI 冒烟 |

v3.2.2（设置窗口内存）是 macOS 窗口的问题，Windows 关闭窗口时会释放，没有对应改动。

### 仍与 macOS 不同

以上各节的“对齐”以数据、计算和主要入口为准。下列界面功能 Windows 还没有，或比 macOS 简单：

- 订阅和项目组没有编辑界面，Codex 账号备注不能编辑；DeepSeek 余额可以填 Key，但没有查询。
- 没有单日 24 小时视图、按工具或公司的成本汇总、模型 × 推理强度分布。
- 总览没有「最多模型 / 项目 / 会话」，明细表只列前 12–15 行，不能排序或搜索。
- 「用量变化原因」不列项目；使用回顾页面没有排行，分享卡片不能隐藏费用或直接拷贝图片。

---

## 九、验证状态边界

- **Mac 开发机限制**：本机为 `macOS arm64` 且仅安装 `.NET 8 Runtime`（无 .NET SDK / Windows 桌面）。
- **真实 Windows x64 验证（v3.0.0-beta.1 已通过）**：GitHub Actions `windows-latest` CI Run `50582900280`（`19/19` xUnit 测试通过）及 Release Run `50583208893` 已产出并发布已签名的 `win-v3.0.0-beta.1` Pre-release（含 `2.6.2-beta.1 → 3.0.0-beta.1` **0.69 MB** 增量包，沿用 ECDSA 公钥指纹 `55E7AD4C7A98526A`，未影响 macOS `v3.0.0` Latest）。
- **历史发布记录**：`win-v2.6.2-beta.1` CI Run `50568052466`（`14/14`）、Release Run `50568438059`。
- **需交互式 Windows 11 桌面环境验收项**：Mica/Acrylic 视觉微调、真实托盘常驻与主窗口打开工作集（<50 MB / <150 MB）实测、Win11 Widgets Board 固定显示与悬浮组件全屏隐藏实测、以及商业 Authenticode 代码签名证书（EV/OV）以消除 SmartScreen 提示。
