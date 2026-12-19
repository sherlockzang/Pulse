# 04 · Pulse 构建、测试、数据核对与验收记录

> 生成时间：`2026-12-19 18:52 +08:00`
> 测试环境：`macOS 27.4` (`arm64`)，Swift `6.4`（CommandLineTools，SDK `27.0`）
> 安全声明：全程未修改、退出或卸载 `AI Usage.app`、`AI Token Meter.app`、`TokenTracker.app`、`TokenTracker.app.pre-helium-1.5.62`、`Antigravity.app`；未复制任何图标、私有数据库、缓存、二进制代码或非 MIT 资产；未读取/打印/保存任何密钥、凭据、对话正文或原始响应。

---

## 一、交付产物与构建校验

| 产物 | 路径 / 校验结果 | 说明 |
| --- | --- | --- |
| **SwiftPM 工程** | `Package.swift`（`swift-tools-version: 6.2`, `.macOS(.v26)`） | **零外部依赖**；严格分层：`PulseCore` / `PulseMacServices` / `PulseWidgetShared` / `PulseApp` / `PulseCoreTests` |
| **Xcode 工程** | `Pulse.xcodeproj/project.pbxproj` | `plutil -lint` → **`OK`**（21 个 Swift 文件 + 3 个资源文件） |
| **可执行应用包** | `build/Pulse.app`（`com.pulse.menubar`, v1.0.0 Build 1） | 原生 `arm64` Mach-O，嵌入官方 `Sparkle.framework` 2.11.0，由内向外 ad-hoc 签名通过，含原创 CoreGraphics `AppIcon.icns`（141 KB） |
| **应用体积** | **`6.8 MB`** `.app`（主程序 `3.8 MB` + Sparkle `2.8 MB`） | 对比 `TokenTracker.app` 内置的 **183 MB** 通用 Node.js 运行时 + WebView，体积仍缩小 **27×** |
| **自动更新与部署** | `scripts/release.sh`, `scripts/deploy-local.sh` | Sparkle 2 + EdDSA 签名 + Stable/Beta 双通道 + 本机一键部署与失败自动回滚；详见 [06-updates-and-deployment.md](06-updates-and-deployment.md) |
| **跨平台契约** | `Contracts/schema.sql`, `Contracts/pricing-overrides.json` | 平台无关 SQLite Schema 与定价表，供未来 Windows (`WinUI 3 + C#`) 直接复用 |
| **WidgetKit 预留** | `Sources/PulseWidgetShared/PulseWidgetSnapshot.swift` | 预留 App Group 快照契约，待安装完整 Xcode 后挂载 `PulseWidgetExtension` Target |

---

## 二、自动化测试结果（Swift Testing：`15 / 15` 通过）

执行命令：`./scripts/run-tests.sh`（耗时 `1.261s`，**0 失败 / 0 错误**）。新增覆盖：恒定内存流式跳过数 MB 无关行与分块 `.zst` 流、`idx_quota_unique` 配额去重与最新优先排序、SQLite `v1→v2` 在线备份与无损迁移、流式 `AnalyticsEngine` / `TodayMenuSummary` 一致性校验。

| # | 测试用例 | 覆盖需求与边界条件 | 结果 |
| --- | --- | --- | --- |
| 1 | `codexTURDedupAndNestedTokensAndRateLimits` | `token_usage_record` 主口径、`response_id` 去重、`cached_input_tokens` 嵌套（`fresh = in - cached`）、`reasoning` 不双算、匿名 SHA-256 账户哈希、过滤空 `premium` 池 | **通过** |
| 2 | `codexInterleavedTokenCountFallback` | 缺失 TUR 的旧文件回退 `last_token_usage`，彻底免疫同文件交错子流导致的 `total_token_usage` 跳变虚高 | **通过** |
| 3 | `codexIncrementalPartialLineAndTruncationAndLogicalDedup` | 末行未写完不推进游标、原地追加增量解析、文件截断重读、原子替换（inode 变更）轮换重读、`.jsonl` 与 `.jsonl.zst` 同路径去重 | **通过** |
| 4 | `pricingMatrix` | **`gemini-helium` 与 `gemini-4-helium`**（含 `minimal/xhigh` 后缀）、`gemini-4-carbon` 生效日切换（`11-30` `$2/$10` → `12-01` `$4/$20`）、`gpt-6.3-astra` `>272K` 长上下文倍率（`2× / 1.5×`）、DeepSeek 峰谷与北京周末半价、`codex-auto-review` 默认未计价、自定义价格覆盖 | **通过** |
| 5 | `aggregationAndGrouping` | 跨午夜本地自然日切分（`23:59:50+08:00` vs `00:00:10+08:00`）、多目录手动归并（如 `APEX44`）、显式 `未归类用量`、**实付 API 账单 / 估算 API 等值 / 固定订阅月费严格分离**、图表桶下钻 | **通过** |
| 6 | `antigravityAndAlerts` | Antigravity 多池不平均、缺失/epoch-0 重置时间显示未知、无效桶丢弃、默认关闭提醒、**断网与过期禁发提醒/恢复通知**、`<5%` 去重、新鲜读确认后触发恢复通知 | **通过** |
| 7 | `refreshCoordinatorPolicy` | **连续错过 2 次刷新标为过期**、遵守 HTTP `Retry-After` 退避、401 授权撤回标为 `permissionDenied` | **通过** |
| 8 | `antigravityTranscriptAndClaudeDedup` | Antigravity 本地日志 `inclusiveInput = input + cache_read` 口径；Claude Code 按消息 ID 保留最大/最终快照 | **通过** |
| 9 | `apiKeyAdapterHTTPStatuses` | Mock HTTP 验证 DeepSeek 200 余额、Token Harbor 200 百分比、Command Code 401 撤回与 429 `Retry-After` 解析 | **通过** |
| 10 | `storeExportAndClearData` | JSON/CSV 导出格式正确；「清除 Pulse 自身数据」彻底清空 Pulse SQLite 表与游标 | **通过** |
| 11 | `liveCodexReadOnlyIngestionAndIdempotency` | 只读扫描真实 `~/.codex/sessions`，二次扫描 `filesParsed == 0`、事件数与 Token 总量完全一致 | **通过** |

---

## 三、真实数据 `--verify-probe` 双次幂等核对与差值解释

执行 `./build/Pulse.app/Contents/MacOS/Pulse --verify-probe --db=/tmp/pulse-verify.sqlite`（共扫描 **614 个文件 / 1.8 GB** 真实 Codex 会话）：

| 指标 | 第 1 次冷启动扫描 | 第 2 次重启/重放扫描 | 差值 |
| --- | --- | --- | --- |
| 扫描耗时 | `8.065s`（CPU `2.73s`） | **`0.188s`**（CPU `0.13s`） | 增量跳过全部未变更文件 |
| `filesParsed` / `eventsIngested` | `614` / `19,910`（含跨文件重复 `response_id`） | **`0` / `0`** | 无重复解析 |
| SQLite 去重事件数 (`dbTotalEvents`) | **`10,126`** | **`10,126`** | **0（完全一致）** |
| **今日 Token (`2026-12-19 +08:00`)** | **`120,425,846`** (`120.43M`) | **`120,425,846`** | **0（完全一致）** |
| 今日估算 API 等值 (USD) | **`$67.03`**（价格覆盖率 **`87.77%`**） | **`$67.03`** | **0** |
| **近 30 天 Token (`11-20`~`12-19`)** | **`1,153,901,229`** (`1.15B`) | **`1,153,901,229`** | **0（完全一致）** |
| 近 30 天估算 API 等值 (USD) | **`$652.86`**（价格覆盖率 **`93.16%`**） | **`$652.86`** | **0** |
| 未计价模型 | `codex-auto-review`（30d `78.92M` / 今日 `14.73M`） | 同左 | 诚实标为「未计价」 |

**近 30 天按模型明细（TUR 去重口径）**：
- `gpt-6.3-astra`: `1,055,348,563`（`$650.08`，含 >272K 长上下文分层倍率）
- `codex-auto-review`: `78,917,034`（**未计价**，可在「设置 → 模型价格」手动补充）
- `gpt-6.1-terra`: `11,390,696`（`$0.96`）
- `gpt-6.2-sol`: `7,946,219`（`$1.65`）
- `gpt-6.2-astra`: `298,717`（`$0.17`）

**与旧工具/阶段 0 基线的差值逐项解释**：
1. **跨文件 `response_id` 重复消除（关键发现）**：冷扫描发现 `19,910` 条 `token_usage_record` 行，经 SQLite 主键 `codex:resp:<id>` 去重后准确收敛为 **`10,126` 条唯一请求事件**（消除了子代理/分叉会话拷贝带来的重复记录！）。
2. **相对朴素 `token_count` 累计差值的差异**：阶段 0 已实证 `codex-token-meter`（含 `v0.2.31`）依赖 `token_count.total_token_usage` 累计差值，在交错子流文件中会产生 **+41.9%（+496.9M）** 虚假增量；Pulse 采用 `token_usage_record` + `response_id` 全局去重，数据显著更准确。
3. **今日数字较阶段 0 初期增长（`106.88M` → `120.43M`）**：采样期间用户仍在使用 Codex，属于正常实时新增用量。
4. **多账户配额快照分离**：探测到历史上存在多个匿名 `account_hash` 的 `codex` 池记录；已修复 `fetchLatestQuotaSnapshots` 与 `primaryWindow` 按 `capturedAt DESC` 排序，菜单栏默认展示**最新采样账户**（如 `2026-12-19` 当天会话窗口），不会误显 `2026-11-12` 旧记录。
5. **价格口径说明**：`codex-auto-review` 暂未配置官方公开 API 单价，因此诚实显示未计价并展示真实覆盖率（30d `93.16%` / 今日 `87.77%`）；`gemini-helium` 与 `gemini-4-helium` 均已纳入内置定价表（`$1.50/$7.50/$0.075`）。

---

## 四、按平台功能验证矩阵

| 平台 | 状态 | 当前数据来源 | 说明与后续步骤 |
| --- | --- | --- | --- |
| **Codex** (`codex`) | **可用** | 本地 `~/.codex/sessions`（TUR 去重 + `.jsonl.zst` 流式）+ `rate_limits`；可选联网 `wham/usage` | 真实 614 文件全量解析与重启不翻倍已通过；联网实时重置次数默认关闭，可在设置授权开启 |
| **Antigravity** (`antigravity`) | **部分可用 / 待验证** | 官方 `agy usage --json` + `--antigravity-statusline` + 手动导入 JSON | 逻辑与单元测试全部通过；**本机未安装官方 `agy` CLI**（且 Pulse 不探测未公开本机端口），安装 `agy` 后即可实时刷新 |
| **Command Code** (`commandCode`) | **待验证** | `api.commandcode.ai/alpha/billing/credits`（Keychain API Key） | 解析与 HTTP 200/401/429 单测通过；本机未安装/未配置 Key |
| **Token Harbor** (`tokenHarbor`) | **待验证** | `tokenharbor.ai/api/cli/free-tier`（Keychain API Key） | 解析与 HTTP 单测通过；本机未配置 Key |
| **DeepSeek** (`deepseek`) | **待验证** | `api.deepseek.com/user/balance`（官方公开接口，Keychain Key） | 解析与 HTTP 单测通过；本机未配置 Key |
| **自定义积分网关** (`customCredits`) | **可用（需配置）** | 用户自定义 HTTPS 网关 | 设置界面与模型预留就绪，需用户填入地址与 Key |
| **Claude Code** (`claude`) | **待验证** | `~/.claude/projects/**/*.jsonl` 消息 ID 去重解析 | 解析器单测通过；本机无 `~/.claude` |
| **Muse** (`muse`) | **待验证** | 官方 `muse usage --json` | 适配器就绪；本机无 `muse` CLI |
| **Gemini CLI** (`gemini`) | **待验证** | `~/.gemini/tmp/...` 本地日志 | 本机无 `oauth_creds.json`（Pulse 不抓取第三方客户端密钥） |
| **豆包** (`doubao`) | **不支持** | — | 原工具依赖桌面端 Chromium Cookie SQLite 与 macOS Keychain 解密，存在隐私与稳定性风险，诊断页明确标注「暂不支持」 |

---

## 五、本机运行资源实测（优化后最新结果）

详细优化前后对比、`footprint` 分类拆解、`vmmap --summary` 与 `leaks` 检测结果见专题报告：[05-performance-memory-report.md](05-performance-memory-report.md)。

- **1.8 GB 冷扫（619 文件 / 415 `.jsonl.zst` + 204 `.jsonl`）**：CLI 耗时 **`4.764s`**（提速 41%），峰值物理内存 **`27.9 MB`**（由早期 3.0 GB 降低 **107×**）；增量 0 变更重扫 **`0.045s`**，峰值 **`9.8 MB`**。
- **暖启动后台常驻**：`phys_footprint` **`19.7 MB`**（Peak `21.1 MB` / RSS `69.5 MB`），**20 秒稳态空闲 CPU `0.000%`**，远低于三款原应用合计 **`375–397 MB`**。
- **GUI 窗口交互与泄漏**：`REFRESH_10X` **`43 MB`**、`POPOVER_OPEN` 脏页 **`51 MB`**（首次触发 macOS 27 Liquid Glass 可回收图形缓存瞬时峰值 `154–156 MB`）、`DASHBOARD_OPEN` **`81 MB`**、`leaks`: **`0 leaks (0 bytes)`**。

---

## 六、待用户实机交互验收清单（`待验证`）

以下场景涉及桌面图形会话、个人账户退出旧应用或外部 CLI 安装，诚实标注为 **`待验证`**：

1. **视觉与交互审查（macOS 26/27 Liquid Glass）**：在真实桌面启动 `build/Pulse.app`，检查菜单栏 `C XX%  A —` 等宽对齐、浅/深色模式、弹出面板底部 Liquid Glass 胶囊、降低透明度/减少动态效果响应、点击外部与 Esc 关闭、多显示器与全屏空间表现、VoiceOver 朗读。
2. **退出三款旧应用后的独立运行验收**：用户自行退出 `AI Usage`、`AI Token Meter`、`TokenTracker` 后，验证 Pulse 冷启动、产生一笔新 Codex 用量、自动/手动刷新及 **一次真实 5h 额度重置**（包括倒计时归零后重新读取确认再发通知）。
3. **Antigravity 实时额度**：在用户安装官方 `agy` CLI 并登录后，验证 `agy usage --json` 实时拉取独立模型组（`gemini-5h`、`gemini-weekly`、`3p-5h`、`3p-weekly`、`Gemini 4 Argon`）与固定菜单栏组切换。
4. **其他可选平台**：如需使用 Command Code、Token Harbor、DeepSeek 或自定义网关，在「设置 → 数据源」中填入 Keychain API Key 后实测联调。
5. **桌面小组件（后续可选）**：当前已预留 `PulseWidgetShared`；安装完整 `Xcode.app` 后可直接挂载 `WidgetKit` Extension Target。

> **停用旧工具建议**：在完成上述第 1–3 项实机验收（尤其 Antigravity 实时额度与一次真实额度重置确认）之前，请继续保留原有三款应用及其历史数据。
