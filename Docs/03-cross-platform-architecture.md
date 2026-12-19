# 03 · 跨平台架构与 macOS 26/27 原生体验技术方案

> 核心准则：**Mac First, Native Always.**
> macOS 与未来 Windows 版本共享产品理念、数据模型与核心业务规则，但**各自严格遵循所在操作系统的原生设计语言**——macOS 使用纯正 Apple HIG + macOS 26/27 Liquid Glass，未来 Windows 独立使用 WinUI 3 + C# + Fluent Design，**两者无需追求视觉一致**。

---

## 一、TokenTracker 跨平台架构剖析与反思

经只读审查 `References/TokenTracker`：
- **macOS (`TokenTrackerBar/`)**：Swift 5.9 + `NSStatusItem` + SwiftUI popover + **`WKWebView` 承载主 Dashboard** + `WidgetKit`（4 个桌面小组件）+ **内置 183 MB 通用 Node.js v22 (`EmbeddedServer/node`)**，硬编码本机端口 `:7680`。
- **Windows (`TokenTrackerWin/`)**：.NET 8（`net8.0-windows10.0.19041.0`）混合 **WinForms**（`NotifyIcon` 托盘）+ **WPF**（`WebView2CompositionControl` + DWM Acrylic）+ 同一个 **Node.js v22 进程**。
  - **值得借鉴的 Windows 工程经验**：
    1. 避开 `:7680`（Windows `DoSvc` Delivery Optimization 会双栈占用 `::7680` 导致 `EACCES`），必须动态分配空闲 `127.0.0.1:<P>` 端口。
    2. 使用 **Windows Job Object (`KILL_ON_JOB_CLOSE`)** 托管子进程，防止强杀或崩溃残留孤儿进程。
    3. Inno Setup 按用户安装（`PrivilegesRequired=lowest`）+ `CloseApplications=force`。
  - **Pulse 必须摒弃的代价**：
    1. 每个平台都要打包约 **183 MB** Node 二进制 + `node_modules` + 常驻 HTTP 服务 + Chromium/WebView 进程，空闲内存与安装包体积沉重。
    2. Web Dashboard 导致非原生滚动、主题闪烁与复杂的 JS↔Swift/C# 桥接 hack。
    3. 原生文案、自动更新器、货币汇率表、服务进程管理器仍在 Swift / C# / Rust / React 中**重复维护 3–4 份**。

---

## 二、核心技术选型：Rust 共享核心 vs 模块化纯 Swift (`PulseCore`)

| 评估维度 | 方案 A：立即引入 Rust 共享核心 + C ABI/FFI | 方案 B：模块化纯 Swift (`PulseCore`) + 跨平台数据契约（**推荐**） |
| --- | --- | --- |
| **开源代码复用效率** | **低**：三款参考项目核心 Swift 逻辑（`CodexUsageMapper`、`AntigravityUsageMapper`、`WeeklyLimitResetDetector`、`OpenRouterPricingCatalog` 等）全部需用 Rust 从零重写 | **极高**：直接改编、合并、重构经过验证的 Swift 6 代码，零语言翻译误差 |
| **当前 macOS 开发速度与调试体验** | **慢**：引入 `cargo` 工具链、跨语言 FFI 内存边界、Swift/Rust 双端构建脚本与崩溃符号化成本 | **最快**：纯 SwiftPM / Xcode，零外部依赖，类型安全，`@Observable` 与 Swift Concurrency 无缝衔接 |
| **macOS 原生性能与体积** | 与 Swift 接近，但存在 FFI 序列化开销 | **最优**：Apple Silicon (`arm64`) 原生编译，产物仅数 MB，零额外运行时，主线程零阻塞 |
| **未来 Windows (`WinUI 3 + C#`) 扩展性** | 共享同一份二进制核心库（优势明显，但需在 Windows 实际启动时才能收回前期投入） | 通过**跨平台无关的数据契约**平滑迁移：标准 SQLite Schema + JSON 模型定价表 + JSONL 解析测试向量（黄金用例）+ 明确协议边界；若日后启动 Windows 且业务逻辑稳定，可再按需将无状态纯函数模块（定价/解析/聚合）抽离为 Rust 库，或用 C# 依同一套契约与黄金测试集实现 |
| **对 macOS 原生体验的影响** | 有拖慢迭代、妥协 API 设计之风险 | **零妥协**，100% 遵循「Mac First, Native Always」 |

**结论**：现阶段**坚定采用方案 B（模块化纯 Swift `PulseCore` + 跨平台 SQLite/JSON 契约）**。不为尚未启动的 Windows 版本提前支付 Rust 重写与 FFI 成本，同时通过严格分层与标准数据格式确保未来 Windows (`WinUI 3 + C#`) 移植零返工。

---

## 三、本机 macOS 27.0 SDK 与工具链实测

经命令验证：
- 系统版本：`macOS 27.4` (`arm64`, Apple Silicon 原生)
- 工具链：`Swift 6.4`（CommandLineTools），**注意本机未安装完整 `Xcode.app`**（无 `xcodebuild` / `xcodegen`）
- SDK：`/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk`（`27.0`），已确认存在：
  - `SwiftUI.framework`、`AppKit.framework`、`Charts.framework`、`Combine.framework`、`Security.framework`、`ServiceManagement.framework`、`UniformTypeIdentifiers.framework`、`UserNotifications.framework`、**`WidgetKit.framework`**
- **已验证 macOS 26/27 Liquid Glass 原生 API**：
  - AppKit：`NSGlassEffectView`、`NSGlassEffectContainerView` (`macos(26.0)`)，`effectIsInteractive` (`macos(27.0)`)
  - SwiftUICore：`Glass`、`GlassEffectContainer`、`glassEffect(_:in:)`、`glassEffectID(_:in:)`、`glassEffectTransition(_:)`
  - SwiftUI Button Styles：`.glass`、`.glassProminent`
- **已验证性能分析 CLI 工具**：`/usr/bin/xctrace`、`/usr/bin/sample`、`/usr/bin/footprint`、`/usr/bin/leaks`、`/usr/bin/top`（可用于验证空闲 CPU 与内存泄漏，不依赖 Xcode GUI）。
- **构建与 WidgetKit 说明**：
  - Pulse 主应用（`NSStatusItem` + SwiftUI + Swift Charts + Liquid Glass + Settings）可直接通过 **SwiftPM + `swiftc` 打包脚本生成 `.app` Bundle**（与 `codex-token-meter` 一致），无需等待安装完整 Xcode 即可编译、运行、测试与签名。
  - 预留 **`PulseWidgetShared`** 共享模块（App Group 快照契约 + `WidgetSnapshot` 模型）；待用户需要桌面小组件并安装 Xcode 后，直接挂载 `PulseWidgetExtension` Target 即可零改动复用。

---

## 四、统一模块边界设计

```text
Pulse/
├── References/                 # 只读克隆的三款 MIT 参考仓库（不参与构建）
├── Docs/                       # 阶段 0 研究文档（01/02/03）
├── Contracts/                  # 跨平台共享契约（未来 Windows WinUI 3 + C# 直接复用）
│   ├── schema.sql              # 统一 SQLite 数据库结构（配额快照与用量事件分离）
│   ├── pricing-overrides.json  # 统一模型定价表（含生效日、来源、峰谷、长上下文、Helium）
│   └── fixtures/               # 跨平台黄金测试向量（Codex/Gemini 日志解析与计价断言）
├── Sources/
│   ├── PulseCore/              # 【平台无关层】纯 Foundation + libsqlite3，零 AppKit/SwiftUI
│   │   ├── Domain/             # ProviderID、QuotaSnapshot、UsageEvent、ProjectAlias、CostEstimate
│   │   ├── Parsing/            # CodexJSONLParser (TUR优先+防交错回退+.zst)、GeminiTranscriptParser、增量游标
│   │   ├── Pricing/            # PricingCatalog、CustomPriceRule、PeakOffPeak/LongContext 计算器
│   │   ├── Aggregation/        # 自然日/小时聚合、项目路径归并、未归类识别、滚动窗口分离
│   │   ├── Quota/              # CodexQuotaMapper、AntigravityQuotaMapper、CommandCode/TokenHarbor 映射
│   │   ├── Storage/            # PulseSQLiteStore（快照/事件/游标/价格/项目/通知去重分表）
│   │   ├── Alerts/             # QuotaAlertEngine（<20%/<5%/恢复、防抖与过期/断网禁发守卫）
│   │   ├── Scheduling/         # RefreshCoordinator 策略（退避、Retry-After、过期阈值判定）
│   │   └── ExportImport/       # 数据导出/清除 Pulse 自身数据（不触碰原应用）
│   ├── PulseMacServices/       # 【macOS 系统服务层】AppKit / Security / ServiceManagement / UserNotifications
│   │   ├── KeychainStore.swift # 必要凭据安全存储（永不落盘明文）
│   │   ├── FileWatcher.swift   # FSEvents / DispatchSource 低功耗监听
│   │   ├── SystemEvents.swift  # 睡眠/唤醒、网络可达性监听（NWPathMonitor）
│   │   ├── LaunchAtLogin.swift # SMAppService.mainApp
│   │   ├── Notifier.swift      # UNUserNotificationCenter 封装
│   │   └── ZstdRunner.swift    # 只读流式调用本机 zstd 解压 .jsonl.zst
│   ├── PulseWidgetShared/      # 【WidgetKit 预留层】App Group 快照契约，供后续桌面小组件复用
│   └── PulseApp/               # 【macOS 原生 UI 层】SwiftUI + AppKit + Swift Charts + SF Symbols + Liquid Glass
│       ├── MenuBar/            # 单 NSStatusItem、模板图标/等宽数字渲染、PanelToggleGate、NSPopover
│       ├── Popover/            # ~360pt 宽原生弹出面板（状态头、平台剩余卡片、今日 Token/USD 底栏）
│       ├── Dashboard/          # 独立详情窗口（默认近 30 天、Swift Charts 联动模型/项目/会话、目录归并）
│       ├── Settings/           # 原生 Settings 窗口（平台显隐排序、显示模式、价格、项目分组、提醒、诊断、关于与开源致谢）
│       └── App/                # LSUIElement 生命周期、标准快捷键 (⌘, ⌘W ⌘Q ⌘R)、辅助功能/VoiceOver
├── Tests/
│   └── PulseCoreTests/         # 单元测试（去重、交错流、嵌套缓存/推理、跨午夜、重置恢复、缺失价格、重放不翻倍）
└── scripts/
    └── build-app.sh            # 原生 arm64 构建与 .app 打包脚本（零 Node / 零 WebView）
```

### 原生体验关键设计点（Apple 第一方品质）
1. **克制使用 Liquid Glass**：仅在菜单栏弹出面板背景、底部控制胶囊、悬浮工具栏和分段控件使用系统原生 `GlassEffectContainer` / `.glassEffect()` / `.glassProminent`，内容区留白与原生排版为主，不嵌套多层玻璃卡片；尊重系统「降低透明度」与「减少动态效果」。
2. **单 `NSStatusItem` 细节**：等宽数字 (`monospacedDigitSystemFont`)，默认 `C 55%  A 42%`；支持单平台、模板图标、追加今日 Token 与 USD 估值；打开弹窗前 `NSApp.activate()` 保证 Liquid Glass 呈现活跃材质；正确处理点击外部关闭、Esc 关闭、全屏空间与多显示器。
3. **无颜色单一依赖**：所有状态（正常、过期、未连接、权限不足、暂不支持、低于 20%/5%）同时通过 **SF Symbol 图标 + 明确中文文案/符号** 表达，缺数据统一用 `—`，真实耗尽才显示 `0%`。
4. **空闲接近零 CPU**：零高频轮询（无 0.1s 动画 Timer）；仅在日志变化时由 FSEvents/DispatchSource 增量解析；额度默认每 60 秒异步刷新，失败指数退避；数据处理全部在后台 Actor/队列完成，不阻塞主线程。
5. **未来 Windows (`WinUI 3 + C#`) 边界**：只要遵守 `Contracts/schema.sql`、`Contracts/pricing-overrides.json` 和 `Contracts/fixtures/`，Windows 端只需独立构建 Fluent Design 原生 UI + Win32 托盘/通知/DPAPI/Job Object 服务层，无需与 macOS 强行统一视觉。
