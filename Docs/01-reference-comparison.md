# 01 · 三款开源参考项目对照、代码复用与合规评估报告

> 阶段 0 研究交付物（只读分析，未修改、退出或卸载任何现有应用，未复制其图标、私有数据库、缓存或二进制代码）。

---

## 一、仓库快照与版本对照

| 项目 | 本机已安装版本 | GitHub 克隆版本 / Commit | 许可证 | 构建与运行时 |
| --- | --- | --- | --- | --- |
| **AI Token Meter** (`prefect12/codex-token-meter`) | `0.2.27` (build `41`, `local.codex-token-meter`) | `v0.2.31` (`e9253a20`, shallow `--depth 1`) | **MIT** (`Copyright (c) 2026 prefect12`) | 零第三方依赖，纯 Swift + `swiftc` 脚本 (`build.sh`)，手工 AppKit 绘图 |
| **AI Usage** (`burakgon/ai-usage-menubar`) | `0.6.1` (build `19`, `com.burakgon.aiusage`) | `v0.6.1` (`718a9c3d`, 完全一致) | **MIT** (`Copyright (c) 2026 Burak Gon`，`NOTICE` 含 OpenUsage MIT + CodexBar MIT) | Xcode Swift 6 + SwiftUI + AppKit，macOS 26+，仅依赖 Sparkle（更新） |
| **TokenTracker** (`xiufengsun/TokenTracker`) | `1.5.62` (build `1`, `com.tokentracker.bar`) | `main` (`e993d1a6`，领先 tag `v1.5.62`/`a31f352d` 两个提交) | **MIT** (`Copyright (c) 2026 xiufengsun`，第三方依赖含 **Commons Clause** 组件需避开) | macOS Swift 5.9 + `WKWebView` + 内置 **183 MB 通用 Node.js v22** (`EmbeddedServer/`)；另有 Windows (.NET 8 WinForms+WPF+WebView2) 与 Linux (Tauri 2) |

---

## 二、11 维度详细功能对照表

| # | 维度 | AI Token Meter (`v0.2.31`) | AI Usage (`v0.6.1`) | TokenTracker (`v1.5.62` / `main`) | Pulse 择优方案 |
| --- | --- | --- | --- | --- | --- |
| 1 | **支持的 AI 平台与模型** | Codex、Claude Code、Gemini/Antigravity、OpenCode/OpenChamber、Aiberm（API 账单）、US VPS Claude 中继；支持 GPT-6.2/6.1/5.6、Claude 5.x/4.x、Gemini 4 Neon/Hydrogen/Carbon/Argon、DeepSeek V4 | 11 个额度平台：Antigravity、Claude、Codex、CommandCode、Copilot、Cursor、Devin、Grok、Kiro、TokenHarbor、Z.AI | 23 个额度平台 ID + 53 个增量用量解析器（覆盖 Codex、Claude、Gemini、Antigravity、Muse、Doubao、DeepSeek、CommandCode、CustomCredits 等；**不含 TokenHarbor**） | 统一平台协议 `ProviderAdapter`，核心先打通 **Codex + Antigravity**，按用户实际启用与授权逐步补齐 CommandCode、TokenHarbor、Gemini、Claude、DeepSeek、Muse、Doubao、CustomCredits |
| 2 | **额度获取机制** | Codex: `wham/usage` + `wham/rate-limit-reset-credits` + `status.openai.com`；Claude: OAuth + `statusline` 合并；Gemini/Antigravity: `agy usage --json`（沙盒受限子进程）+ 状态栏快照 | Codex: `wham/usage` + `rate-limit-reset-credits`（含 Flex 积分与 Spark 池）；Antigravity: ①本机 `language_server` loopback RPC（`--csrf_token`）② `daily-cloudcode-pa.googleapis.com`（内部 OAuth）；CommandCode: `/alpha/whoami` & `/alpha/billing/credits`；TokenHarbor: `/api/cli/free-tier` | Codex: `wham/usage`；Antigravity: 官方 `agy usage --json`（先 `--help` 探测）+ `local-statusline`（已移除旧 OAuth 路径）；DeepSeek: 官方 `/user/balance`；Muse: 官方 `muse usage --json`；Doubao: Chromium Cookie + Keychain 解密；CustomCredits: 通用网关 `/v1/usage/*` | 优先**受支持/官方机制**：Codex 离线读取会话 `rate_limits` 快照 + 可选授权 `wham/usage`；Antigravity 优先官方 `agy usage --json` / 状态栏快照，明确区分非官方内部通道风险并保持默认关闭/需显式确认 |
| 3 | **Token 用量统计与日志解析** | `CodexTokenScanner` + `RolloutDataReader`（支持 `.jsonl.zst` 流式 `zstd` 解压，不展开到磁盘）；`ClaudeTokenScanner` 按消息 ID 去重；`GeminiTokenScanner` 读取 `transcript.jsonl`（**注意：Codex 只读 `token_count`，未读 `token_usage_record`！**） | 不做本地 Token 日志统计，仅实时额度百分比、credits 与重置次数 | `src/lib/rollout.js`（28,469 行 JS）含 53 个增量解析器；`codex-usage-record.js` / `codex-token-usage.js`；Antigravity 原生 protobuf 解码 | **自研强化版 Swift 增量解析器**：优先按 `token_usage_record`（`response_id` 去重）计费，仅对缺失 `token_usage_record` 的旧/归档文件回退 `token_count` 防交错增量；兼容 `.jsonl.zst` 流式读取；按文件 inode+dev+offset 持久化；支持 Gemini `transcript.jsonl` 的独立口径（`input + cache_read`） |
| 4 | **多账户支持与账户识别** | 单机安装 UUID (`machineUsageInstallationID`)；Codex/Claude 订阅配置按平台隔离 | 读取各 CLI 当前登录；请求带 `ChatGPT-Account-Id`；不持久多账户切换历史 | 按 `scryptSync` 指纹隔离 DeepSeek/Muse 缓存；Codex 账户变化时仅清理 `codex.*` 重置检测基线 | 统一 `accountKey`（仅存单向哈希/匿名标识，绝不落盘邮箱或 token），快照与用量事件按 `(provider, accountKey, pool, window)` 严格隔离 |
| 5 | **API 价格与成本计算** | `BuiltInAPIModelRates.swift`（缺 `gpt-6.3-astra` 与 `gemini-helium`）+ `OpenRouterPricingCatalog`（24h 缓存，前缀/变体规范化）+ `ManualModelPriceStore` | 无模型价格表（仅 Codex flex credit `$0.04`/credit 换算） | 最完备：`curated-overrides.json`（167 exact / 76 fuzzy）+ LiteLLM 24h 拉取 + 种子快照；支持 DeepSeek 峰谷分时（含北京时间周末全天半价）、OpenAI `272K` 长上下文分层、速度倍率与促销生效日、`reasoningFoldsIntoOutput` | **融合二者之长**：移植 TokenTracker 的分时/分层/生效日/来源覆盖模型与 `curated-overrides` 规则（含 `gpt-6.3-astra`、`gemini-helium`、`gemini-4-helium`、`glm-5.4` 等），叠加 AI Token Meter 的自定义规则存储与可选 OpenRouter 离线兜底；严格区分实付账单、API 等值估算与固定订阅费 |
| 6 | **历史数据存储与查询** | JSON 缓存文件（`ParsedRollouts`、`dashboard-report-cache.json`、`details-snapshot-cache.json`、`live-limits-cache.json`） | 仅内存态 + `UserDefaults` 偏好设置 | `~/.tokentracker/queue.jsonl` 追加日志 + `@journeyapps/wa-sqlite` + 多份 JSON 缓存 | **原生 SQLite (`libsqlite3`)**（无第三方运行时）分离 `quota_snapshots`、`usage_events`、`file_cursors`、`pricing_rules`、`project_aliases`、`alert_dedup` 表；支持本地自然日与滚动窗口独立查询 |
| 7 | **菜单栏显示与交互** | 单个 `NSStatusItem` + 环形图/子弹图 popover；AppKit 自绘弹窗 | 单个 `NSStatusItem` + `MenuBarStatusImageRenderer`（等宽数字、模板图标、风险沙漏/过期标识）+ `PanelToggleGate` + `application.activate()` 激活 Liquid Glass 外观；弹窗 392pt 宽，`.safeAreaBar` + `GlassEffectContainer` | 单个 `NSStatusItem` + RunCat/Bot 动画图标 + SwiftUI popover + 灵动岛浮窗 + 4 个 WidgetKit 小组件 | **借鉴 AI Usage 的单 `NSStatusItem` 与 `PanelToggleGate` 细节**，用纯 SwiftUI + macOS 26/27 Liquid Glass 重绘约 360pt 宽原生弹出面板，默认等宽 `C 55%  A 42%`，支持单平台/图标/追加今日 Token 与 USD 估值、点击外部/Esc 关闭 |
| 8 | **Dashboard 数据可视化** | 手工 AppKit 绘图（无 Swift Charts），含概览/小时/日历/模型/洞察/路由/空间/诊断/设置 | 无历史趋势图表，仅当前额度卡片列表 | React 19 + Vite + Tailwind 4 Web SPA，经 `WKWebView` 加载本地 Node HTTP `:7680` | **纯原生 SwiftUI + Swift Charts**：默认近 30 天（可切今日/7d/30d/自定义），小时/日趋势点击联动模型、项目与会话列表，支持多目录手动归并为单一项目（如 APEX44 各版本）及未归类用量筛选 |
| 9 | **通知、预警与重置提醒** | `UserNotifications` 配额预警 | 无系统通知（仅菜单栏沙漏风险提示） | `WeeklyLimitResetDetector.swift`（`minDrop=5%`、`resetAdvanceTolerance=60s`、`cooldown=3600s`、空 `resetAt` 跳过、账户切换重置、Antigravity 滑动期限防误报）+ `UNUserNotificationCenter` | **默认关闭**；采用并强化 `WeeklyLimitResetDetector` 状态机，支持 `<20%`、`<5%` 与额度恢复提醒；严格按 `(account, pool, window, threshold)` 去重，且倒计时归零后必须重新读取确认（断网/过期禁发恢复通知） |
| 10 | **自定义模型与第三方 API** | `ManualModelPriceStore`（自定义单价）+ Aiberm 实际账单 + 外部 `api-usage.json` | 无自定义模型单价（仅固定平台列表） | `customCredits` 通用网关合同（`/v1/usage/by-model`, `/v1/usage/daily-credit`）+ `curated-overrides.json` | 原生设置中心支持自定义模型单价（含生效日与来源备注）、货币换算、外部账单/自定义网关配置、以及项目路径分组规则 |
| 11 | **后台资源占用及刷新机制** | 300s 周期扫描 + Codex 15/120s 分频 + 失败退避 1/5/15m + `DispatchSource` 文件监听；纯原生低占用 | `UsageStore` Swift Concurrency `Task.sleep` 周期（支持 1 分钟）+ 取消代次防竞态 | 常驻 **Node.js v22 进程**（通用二进制 **183 MB**）+ HTTP 健康轮询 + 打开面板时启动 `WKWebView` 进程；休眠/锁屏暂停 | **极轻量原生**：零 Node、零 WebView；FSEvents/DispatchSource 增量触发日志解析 + 统一调度器（默认 60s 额度刷新、失败指数退避、遵守 `Retry-After`、睡眠唤醒/网络切换后自动刷新），空闲 CPU 趋近 0% |

---

## 三、本机已安装版本与 GitHub 源码差异（Helium 与个性化配置）

> 通过只读检查并脱敏过滤所有敏感键（排除 `token/key/secret/auth/cookie/password/credential/bearer/jwt/email/account_id/user_id/session`）。

### 3.1 `TokenTracker.app` vs `TokenTracker.app.pre-helium-1.5.62`（Helium 差异）

比对 `/Applications/TokenTracker.app` 与备份 `.pre-helium-1.5.62` 内的 `EmbeddedServer/tokentracker` 目录，**唯一差异文件**为：
- `src/lib/pricing/curated-overrides.json`（修改时间 `2026-12-19 17:25:58`）

具体差异：
```diff
+ "gemini-helium":   { "input": 1.5, "output": 7.5, "cache_read": 0.075, "cache_write": 0, "note": "Google Standard https://aistudio.google.com/docs/pricing#gemini-helium" },
+ "gemini-4-helium": { "input": 1.5, "output": 7.5, "cache_read": 0.075, "cache_write": 0, "note": "Google Standard https://aistudio.google.com/docs/pricing#gemini-helium" },
```
与 GitHub 上游 `TokenTracker` `main` (`e993d1a6`, 2026-12-19 17:35) 对比：
1. 上游 tag `v1.5.62` **不含** `gemini-helium` 或 `gemini-4-helium`。
2. 上游 `main` 在 commit `a4f93d30` (`#1318`) 已加入 `gemini-helium`（`$1.50 / $7.50 / $0.075`，替代 `gemini-4-hydrogen`，1M 窗口统一价，覆盖 `minimal/low/medium/high/xhigh` 思考档位），但**没有 `gemini-4-helium` 别名**。
3. 上游 `main` 在 commit `e993d1a6` (`#1319`) 还新增了 `glm-5.4` (`$1.40 / $4.40 / $0.26`)、`glm-5.3-flashx` 和 `glm-5.3-flashx-legal` (`$0.37 / $1.25 / $0.075`)。
4. **Pulse 结论**：内置价格库必须同时支持 **`gemini-helium` 和 `gemini-4-helium`** 两个键（及思考档位后缀规范化），并同步合入 `gpt-6.3-astra`、`gpt-6.2-sol`、`gpt-6.1-terra`、`gemini-4-neon/carbon/hydrogen`、`deepseek-v4.1-flash`、`muse-wonder-1.0` 和 `glm-5.4`/`glm-5.3-flashx`。

### 3.2 本机三款应用的非敏感偏好配置

| 应用 | 关键非敏感配置 | Pulse 应保留的默认习惯 |
| --- | --- | --- |
| **TokenTracker** (`com.tokentracker.bar`) | `LimitsDisplayMode: "remaining"`；`MenuBarCurrency: "USD"` (`$`)；`MenuBarShowStats: true`；`LimitsShowSubscriptions: true`；**已启用 (`true`) 的 8 个平台**：`codex`, `gemini`, `muse`, `doubao`, `claude`, `antigravity`, `customCredits`, `deepseek`（其余 15 个为 `false`，含 `commandCode`） | 默认简体中文、剩余模式、显示统计、USD；平台显隐与排序可配置 |
| **AI Usage** (`com.burakgon.aiusage`) | `usageDisplayMode: "remaining"`；`refreshInterval: "oneMinute"`；`trackedProviderIDs.v1`: `["antigravity","codex","commandCode","tokenHarbor"]`；`menuBarVisibleProviders.v3`: `["antigravity","codex"]`；`menuBarMetricSelections.v3`: `claude:[weekly]`, `codex:[session]`, `antigravity:[session]` | 默认每分钟刷新、剩余模式、菜单栏并列常显 Codex + Antigravity 的当前 5h 会话窗口 |
| **AI Token Meter** (`local.codex-token-meter`) | `appLanguage: "zh"`；`visibleUsageSources: ["codex", "api"]`；`selectedQuotaView: "codex"`；`selectedWindowHours: 720`（近 30 天） | 默认简体中文、近 30 天、展示 Codex 与 API |

---

## 四、技术复用与拒绝清单

### 建议复用 / 改编（均转为模块化的纯原生 Swift）
1. **来自 AI Usage (`ai-usage-menubar`)**：
   - `CodexUsageMapper`（`wham/usage` + `additional_rate_limits` Spark + `credits` `$0.04` 换算 + `rate_limit_reset_credits` 剩余重置次数与过期时间一致性校验）
   - `AntigravityUsageMapper`（按桶 ID 独立映射 `gemini-5h`/`gemini-weekly`/`3p-5h`/`3p-weekly`/`Gemini 4 Argon`，**严禁平均多池**）
   - `CommandCodeUsageClient` & `TokenHarborUsageClient` 接口定义
   - `MenuBarController` 的 `PanelToggleGate` 防抖逻辑与 `LSUIElement` 弹窗打开前 `application.activate()`（确保 macOS 26/27 Liquid Glass 渲染为活跃材质）
2. **来自 AI Token Meter (`codex-token-meter`)**：
   - `RolloutDataReader` 的 `.jsonl.zst` 流式 `zstd` 解压设计（改为同时保留 `token_usage_record` 与 `token_count`）
   - `GeminiTokenScanner` 的口径规则（`input_tokens` **不含** `cache_read_tokens`）
   - `ManualModelPriceStore` 与 `OpenRouterPricingCatalog` 规范化查找思路
   - `ClaudeCaptureMerge` 的双源合并原则（`oauth` 验证 vs `statusline` 快照，同周期只升不降）
3. **来自 TokenTracker (`TokenTracker`)**：
   - `WeeklyLimitResetDetector.swift` 完整状态机算法（`minDrop=5`、`resetAdvanceTolerance=60s`、`cooldown=3600s`、空 `resetAt` 跳过、Antigravity 滑动期限防误报）
   - `curated-overrides.json`、`matcher.js`、`index.js` 的定价规则与覆盖数据（含 DeepSeek 峰谷分时、OpenAI `272K` 长上下文、速度倍率、生效日、`gemini-helium`、`gpt-6.3-astra`、`glm-5.4`）
   - `NativeLocalization.swift` 的**仅检查 `Locale.preferredLanguages.first`** 中文判定规则（避免英文用户输入法含中文导致误切换）
   - 平台规范化 ID 命名与简体中文术语习惯

### 明确拒绝复用
1. TokenTracker 的 **183 MB 通用 Node.js 运行时 (`EmbeddedServer/`)** 与常驻 HTTP `:7680` 服务。
2. TokenTracker 的 **`WKWebView` / `WebView2` Web Dashboard** 及透明 CSS 注入 hack。
3. TokenTracker 的 **`dashboard/vendor/react-bits/`**（含 **Commons Clause** 限制，不可再分发）。
4. TokenTracker 的 **Doubao Chromium Cookie + Keychain 解密**（未经用户明确 opt-in 不得触发系统钥匙串弹窗）与 **Gemini `oauth2.js` 客户端密钥抓取**。
5. 三款应用的**图标、商标矢量文件、私有数据库、缓存及二进制文件**。

---

## 五、开源许可证与合规清单（用于「关于 → 开源致谢」）

| 组件 / 来源 | 版权声明 | 许可证 | 实际复用范围与合规要求 |
| --- | --- | --- | --- |
| **codex-token-meter (AI Token Meter)** | Copyright (c) 2026 prefect12 | **MIT License** | 改编日志流式读取、价格规则思路、合并规则；保留 MIT 全文与版权声明 |
| **ai-usage-menubar (AI Usage)** | Copyright (c) 2026 Burak Gon | **MIT License** | 改编 `CodexUsageMapper`、`AntigravityUsageMapper`、`PanelToggleGate` 等；保留 MIT 全文 |
| **OpenUsage**（ai-usage-menubar 上游） | Copyright (c) 2026 Robin Ebers | **MIT License** | 额度接口合同与重置映射研究源自其 `NOTICE`；保留上游 MIT 声明 |
| **CodexBar**（ai-usage-menubar 上游） | Copyright (c) 2026 Peter Steinberger | **MIT License** | 如不使用其图标矢量，仅保留参考说明；若使用须附 MIT 全文（Pulse 将全部使用 SF Symbols 与原创标识，不复制其图标） |
| **TokenTracker** | Copyright (c) 2026 xiufengsun | **MIT License** | 改编定价表结构与费率、`WeeklyLimitResetDetector` 算法、中文术语与语言判定；保留 MIT 全文 |
| **macOS 第三方依赖** | — | — | **Pulse 核心版本计划保持零外部 SPM 依赖**（仅系统框架 SwiftUI / AppKit / Charts / SQLite3 / Security / ServiceManagement / UserNotifications / WidgetKit），将合规与供应链风险降至最低 |
| **需排除的非 MIT 资产** | `menubar_runcat` (Apache-2.0)、`react-bits` (**MIT + Commons Clause**)、`devin.svg`/`factory.svg`（第三方商标） | 不可直接并入 | 明确不引入以上任何资产 |
