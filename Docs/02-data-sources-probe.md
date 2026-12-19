# 02 · 数据源只读探测与正确性验证报告

> 探测时间：`2026-12-19 18:17–18:25 +08:00`。全程只读探测，未读取/打印/导出任何凭据、Token、Cookie、API Key、`~/.codex/auth.json`、对话正文或源码；未探测未公开的本机端口或内部服务。

---

## 一、各平台数据源可用性总览

| 平台 | 本地环境探测结果 | 状态 | 额度来源（及是否官方） | 用量 / Token 来源 | 主要缺口与限制 |
| --- | --- | --- | --- | --- | --- |
| **Codex** (`codex`) | `~/.codex/sessions` (196 个活跃 `.jsonl`) + `archived_sessions` (1 个 `.jsonl.zst`) + `models_cache.json` + `auth.json` 存在（未读取） | **可用** | ① **本地离线**：`event_msg:token_count` 的 `rate_limits`（零网络请求）<br>② **可选联网**：`GET https://chatgpt.com/backend-api/wham/usage` + `wham/rate-limit-reset-credits`（未公开内部端点，需用户授权读取登录态） | `~/.codex/sessions/**/*.jsonl`（及 `.jsonl.zst` 流式解压），优先 `token_usage_record` | 若仅用本地日志，会话空闲期间额度刷新有滞后；实时剩余重置次数与过期时间仅在线端点提供 |
| **Antigravity** (`antigravity`) | `~/.gemini/antigravity` 目录存在（沙盒无权列出），`Antigravity.app 2.42.0` 已安装；**本机未安装官方 `agy` CLI** | **部分可用 / 待验证** | ① **官方推荐**：`agy usage --json` CLI 或状态栏快照（本机缺失 `agy` CLI）<br>② *非官方（`ai-usage-menubar` 方案，需决策）*：本机 `language_server` loopback RPC（`--csrf_token`）或 `daily-cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary` | `codex-token-meter` 的 `GeminiTokenScanner` 支持 `~/.gemini/antigravity*/brain/.../transcript.jsonl`（本机沙盒受限，实际运行需用户授权目录） | 仅百分比配额时**严禁推算 Token**；多模型组（`gemini-5h`/`gemini-weekly`/`3p-5h`/`3p-weekly`/`Gemini 4 Argon`）**严禁平均**；安装 `agy` 前无法通过官方路径刷新 |
| **Command Code** (`commandCode`) | `AI Usage` 已加入追踪列表；本机无 `~/.commandcode`、无 CLI | **待验证（未连接）** | `GET https://api.commandcode.ai/alpha/whoami?limits=1` 与 `/alpha/billing/credits`（CLI alpha 接口） | `~/.commandcode/projects/**/*.jsonl` | 需用户安装登录或提供 API Key 后验证 |
| **Token Harbor** (`tokenHarbor`) | `AI Usage` 已加入追踪列表；本机无 `~/.tokenharbor`、无 CLI | **待验证（未连接）** | `GET https://tokenharbor.ai/api/cli/free-tier`（官方文档接口，需 API Key） | 无本地日志（仅额度） | TokenTracker 不支持该平台；需用户提供 Key 后验证 |
| **Gemini CLI** (`gemini`) | `TokenTracker` 中启用；`~/.gemini/settings.json` 存在；`~/.gemini/oauth_creds.json` 缺失 | **待验证（未连接）** | TokenTracker 依赖 `oauth_creds.json` + 抓取 `gemini-cli-core` 客户端 ID 调 `cloudcode-pa`（非官方） | `~/.gemini/tmp/<project>/chats/session-*.json*`（如存在） | 缺失 OAuth 文件，且不建议抓取第三方客户端密钥 |
| **Claude Code** (`claude`) | `TokenTracker` 中启用；本机无 `~/.claude`、无 CLI | **待验证（未连接）** | `GET https://api.anthropic.com/api/oauth/usage`（非官方 beta header）或 Claude Code `statusline` hook | `~/.claude/projects/**/*.jsonl`（按消息 ID 去重） | 本机未安装/未登录 |
| **DeepSeek** (`deepseek`) | `TokenTracker` 中启用；本机无 `~/.deepseek` | **待验证（未连接）** | `GET https://api.deepseek.com/user/balance`（**官方公开接口**，仅余额无窗口） | DeepSeek Harness (`dsh`) 本地日志（如有） | 需用户在设置中配置 Key 后启用 |
| **Muse** (`muse`) | `TokenTracker` 中启用；本机无 `~/.muse`、无 `muse` CLI | **待验证（未连接）** | 官方 CLI `muse usage --json` | `~/.local/share/muse` | 本机未安装 |
| **Doubao** (`doubao`) | `TokenTracker` 中启用；本机无 `~/.doubao` | **不支持（默认关闭）** | TokenTracker 读取桌面端 Chromium Cookie SQLite + macOS Keychain `"Doubao Safe Storage"` 解密调用内部 web API | 无 Token 数据 | **高风险/不稳定**：会触发钥匙串弹窗且依赖客户端私有 Cookie 格式，不建议纳入默认链路 |
| **CustomCredits** (`customCredits`) | `TokenTracker` 中启用 | **可用（需用户配置）** | 用户自定义 HTTPS 网关 `GET /v1/usage/by-model?window={today|week|month}` & `/v1/usage/daily-credit?days=31` | 仅限额/积分报告 | 需用户在设置中填写网关地址与 Key（存 Keychain） |

---

## 二、联网目标服务与用途声明（零隐式外联）

未来 Pulse 启用对应平台联网刷新时，每一条外联均须在诊断/隐私设置中透明展示：

| 目标域名与路径 | 所属平台 | 用途 | 接口性质 |
| --- | --- | --- | --- |
| `https://chatgpt.com/backend-api/wham/usage` | Codex | 读取 5h/7d、Spark 池、flex 积分与重置时间 | 内部端点（复用登录态，可选） |
| `https://chatgpt.com/backend-api/wham/rate-limit-reset-credits` | Codex | 只读获取可用重置次数与过期时间 | 内部端点（只读，绝不兑换） |
| `https://status.openai.com/api/v2/summary.json` | Codex | 服务健康状态（可选） | 公开状态页 JSON |
| `https://api.commandcode.ai/alpha/whoami` / `billing/credits` | Command Code | 读取账户与 5h/7d 滚动额度 | CLI alpha 接口 |
| `https://tokenharbor.ai/api/cli/free-tier` | Token Harbor | 读取免费额度余量 | 官方 CLI 文档接口 |
| `https://api.deepseek.com/user/balance` | DeepSeek | 查询按量 API 余额（CNY/USD） | 官方公开 API |
| `https://openrouter.ai/api/v1/models?output_modalities=text` | 定价目录 | 可选：每日最多一次更新公开模型单价（不发送任何用量/密钥） | 公开只读目录 |
| `https://open.er-api.com/v6/latest/USD` | 汇率 | 可选：每日更新币种换算汇率（默认离线内置兜底） | 公开汇率 API |
| `https://daily-cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary` | Antigravity | （**待规划器与用户决策是否允许**）读取分组配额 | 未公开内部端点 |

---

## 三、Codex 只读实测基准与重大数据正确性发现

### 3.1 文件盘点与 Schema 分布
- 活跃会话目录 `~/.codex/sessions/*/*/*/*.jsonl`：**196 个文件**（最早 `2026-10-24`，最新 `2026-12-19`）。
- 归档会话目录 `~/.codex/archived_sessions/`：**1 个 `.jsonl.zst` 文件**（`rollout-2026-11-26...jsonl.zst`，`tur=0, tc=1, models=['gpt-6.2-sol']`）。
- 重叠矩阵（活跃 196 文件）：
  - 同时含 `token_usage_record` 与 `event_msg:token_count`：**141 个**
  - 仅含 `token_usage_record`：**0 个**
  - 仅含 `event_msg:token_count`：**1 个**（`rollout-2026-12-14T22-09-55-01a274e3-7bf6-7b11-bbad-05b90b65d713.jsonl`，实际 `tur=0, tc_with_info=0`）
  - 两者均无：**54 个**
- **关键不变量验证（9,271 条 `token_usage_record`）**：
  - `response_id` 重复数：**0**（稳定唯一请求 ID）
  - `cached_input_tokens > input_tokens` 违规数：**0**（确认 `cached_input_tokens` **已包含在 `input_tokens` 内**，计算新鲜输入时必须 `freshInput = max(0, input - cachedInput)`）
  - `total_tokens == input_tokens + output_tokens`：**9,271 / 9,271（100%）**
  - `total_tokens == input_tokens + output_tokens + reasoning_output_tokens`：**0 / 9,271（0%）**（确认 **`reasoning_output_tokens` 已折入 `output_tokens` 内**，严禁计费时二次相加！）

### 3.2 重大陷阱：交错流导致 `token_count` 累计差值严重虚高
对比全量 `token_usage_record` 汇总与朴素 `token_count.total_token_usage` 累计差值：

| 时间范围 (`+08:00`) | `token_usage_record` 精确总计 | 朴素 `token_count` 差值 | 偏差 |
| --- | --- | --- | --- |
| **今日 (`2026-12-19`)** | `106,883,259` (973 条) | `127,661,320` (972 条) | **+20.78M (+19.4%)** |
| **近 30 天 (`11-20`..`12-19`)** | `1,185,483,323` (8,911 条) | `1,682,385,814` (8,882 条) | **+496.90M (+41.9%)** |

原因实证（`rollout-2026-12-14T13-39-46-01a27310...jsonl` 单文件为例）：
- `tur_sum = 91,132,648`，`last_token_usage` 之和 `= 91,146,048`，而 `total_token_usage` 差值高达 **`308,422,154`**（多出 **+217.29M**）。
- 逐行定位：`L4206: 77,923,772 → 46,285,997`、`L4228: 78,129,828 → 46,697,246`、`L4251: 78,336,188 → 47,117,041`——同一个 JSONL 文件中交错写入了多条不同子流的累计计数！
- **特别注意**：`codex-token-meter`（含最新 `v0.2.31`）目前完全**没有**引用 `token_usage_record`，只按 `token_count` 累计差值统计！
- **Pulse 解析规则（强制）**：
  1. 优先解析 `token_usage_record`，按全局 `response_id` 去重（若未来出现缺失 `response_id` 则退回 `(session_id, ordinal, timestamp, total_tokens)` 复合键）。
  2. 仅对不含 `token_usage_record` 的文件/时段回退到 `event_msg:token_count` 的 `last_token_usage`（优先）或受单调/子流保护的增量；同一文件绝不混加 `TUR` 与 `TC`。
  3. 仅对 `rate_limits` 从 `event_msg:token_count` 中独立提取配额快照（与用量事件分表存储）。

### 3.3 Codex 基线数据（按 `token_usage_record` 口径，本地 `+08:00`）

**今日 (`2026-12-19`) 总计：`106,883,259` Tokens（`input 106,584,884`，`cached 104,172,093`，`uncached 2,412,791`，`output 298,375`，`reasoning 37,651`，`973` 事件）**
- 按模型：
  - `gpt-6.3-astra`: `92,189,828` (833 事件)
  - `codex-auto-review`: `14,693,431` (140 事件)
- 按目录（Top 4）：
  - `.../2026-12-19/apex44-v44-v45`: `66,999,608` (521 事件)
  - `.../2026-12-19/94`: `35,574,287` (320 事件)
  - `.../2026-12-19/ai-token-meter-helium`: `2,182,959` (64 事件)
  - `.../2026-12-19/apex-44-4-7`: `630,848` (26 事件)

**近 30 天 (`2026-11-20` ~ `2026-12-19`) 总计：`1,185,483,323` Tokens（`input 1,182,766,584`，`cached 1,153,635,838`，`output 2,716,739`，`reasoning 253,299`，`8,911` 事件）**
- 按模型：
  - `gpt-6.3-astra`: `1,042,486,159` (7,629 事件)
  - `codex-auto-review`: `72,641,992` (821 事件) — **注：待确认 API 价格规则，若无官方价格应标为「未计价」并计入价格覆盖率，严禁静默按 0 或套用其他模型计价！**
  - `gpt-6.1-terra`: `32,226,760` (240 事件)
  - `gpt-6.2-sol`: `25,643,409` (100 事件)
  - `gpt-6.2-astra`: `12,485,003` (121 事件)
- 目录归并示例：近 30 天有大量 APEX44 版本子目录（`apex44-rc20`, `apex44-v41`, `apex44-release-notes`, `apex44-v44-v45`, `apex-44-macos-v4-3-cd`, `apex44-development`, `apex44-rc17-track`, `apex44-rc14-rc15`, `apex-44-rc29-5-4-0` 等），以及 `sherlock-f1-f1-strategy-simulator-lewis` 的多条目录——验证了 Pulse「多目录手动归到同一项目」是刚需！

**最新本地 `rate_limits` 快照（按池隔离）**
- `codex` 池（`plan_type: plus`，采样 `2026-12-19T18:17:04+08:00`）：
  - 5h 窗口 (`300 min`)：已用 `45%` / **剩余 `55%`**，重置 `2026-12-19T22:58:17+08:00`
  - 7d 窗口 (`10080 min`)：已用 `35%` / **剩余 `65%`**，重置 `2026-12-25T13:28:55+08:00`
  - 积分：`has_credits: false`, `balance: "0"`（按规则有积分数据才显示）
- `premium` 池（`plan_type: plus`，采样 `2026-12-19T17:32:46+08:00`）：无 `primary`/`secondary` 窗口，显示短横线或隐藏空池，**严禁误报为 0% 或 100%**。

---

## 四、Antigravity 数据链路对比与缺口分析

三款参考项目对 Antigravity 采取了截然不同的路径：

| 项目 | 机制 | 合规与稳定性评价 |
| --- | --- | --- |
| **TokenTracker (`main`)** | ① 官方 CLI `agy usage --json`（先探 `--help`）<br>② 官方状态栏 hook `antigravity-statusline-quota.json`（明确注释已移除旧 OAuth 路径） | **高合规、官方支持**，但依赖用户安装 `agy` CLI |
| **AI Token Meter (`v0.2.31`)** | 受限沙盒调用官方 `agy usage --json` + 状态栏快照；本地 Token 读 `~/.gemini/antigravity*/brain/.../transcript.jsonl` | **高合规、官方支持**，同样依赖 `agy` CLI |
| **AI Usage (`v0.6.1`)** | ① 本机 loopback RPC `language_server` `RetrieveUserQuotaSummary`（读进程参数 `--csrf_token`）<br>② 内部 Cloud Code HTTPS `daily-cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary`（携带桌面端公开 OAuth client secret） | **未公开内部机制**，依赖进程/证书/内部接口稳定性；但可在未安装 `agy` CLI 时取得完整 `gemini-5h`/`gemini-weekly`/`3p-5h`/`3p-weekly`/`Gemini 4 Argon` 池数据 |

**本机关键缺口**：
- `/Applications/Antigravity.app/Contents/Resources/bin` 仅含桌面运行件（`agy-desktop-helper`, `agy-desktop-rtc`, `agy-desktop-script`, `cable_ble_scanner`, `language_server`），**未安装 `agy` CLI**。
- 因此 Pulse Phase 1 需明确决策：
  - 默认启用 **官方 CLI (`agy usage --json`) + 状态栏快照导入**（遵循合规优先原则，在未安装时如实显示「未连接 · 需要安装 `agy` CLI」）；
  - 是否额外提供一个**默认关闭、需用户在「设置 → 数据源」中显式同意**的高级适配器选项（如对接 `AI Usage` 同款接口），交由架构评审决定，绝不在未获用户同意前静默探测本机进程或导出凭据。

**Antigravity 建模铁律**：
- 组与桶独立保留：`gemini-5h`、`gemini-weekly`、`3p-5h`、`3p-weekly`、`Gemini 4 Argon`（若返回）。
- 允许用户在设置/面板中**固定一组**显示在菜单栏，**禁止平均多个池**。
- 仅有百分比时显示 `—` 作为 Token，**禁止推算 Token**。
- 无重置时间时显示「未知」；`remaining_fraction` 缺失时丢弃该桶，绝不伪造 `0%` 或 `100%`。
