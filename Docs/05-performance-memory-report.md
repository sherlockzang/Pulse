# 05 · Pulse 深度内存与性能优化报告

> 测试日期：`2026-12-19`
> 测试环境：`macOS 27.4` (`arm64`)，Swift `6.4`（CommandLineTools，SDK `27.0`）
> 测试数据集：本机真实 `~/.codex/sessions`（**619 个文件 / 1.8 GB**，其中 `415` 个 `.jsonl.zst` + `204` 个 `.jsonl`）
> 工具说明：本机未安装完整 `Xcode.app`，`xctrace` / Instruments 图形界面不可用；本次实测全部采用 Apple 原生命令行剖析工具：**`footprint`**、**`vmmap --summary`**、**`sample`**、**`leaks`**、**`/usr/bin/time -l`** 与 **`ps`**。

---

## 一、优化前后核心指标对比

| 场景 / 指标 | 优化前（基线） | 优化后（Release `arm64`） | 工程目标 | 结论 |
| --- | --- | --- | --- | --- |
| **首次冷扫 1.8 GB 日志峰值（CLI `phys_footprint_peak`）** | `3,000 MB`（最早无池）/ `1,900 MB`（`mappedIfSafe`） | **`27.9 MB`**（Max RSS `36.7 MB`） | `≤ 250 MB` | **远超目标（降幅 68×–107×）** |
| **首次冷扫 1.8 GB 日志耗时** | `8.065s` | **`4.764s`** | 不劣化 | **提速 41%** |
| **首次冷扫后 GUI 常驻 (`COLD_SCAN_DONE`)** | `842 MB` | **`36 MB`**（Peak `36 MB` / RSS `86.5 MB`） | `≤ 100 MB` | **降幅 23.4×** |
| **增量重扫（0 文件变更，CLI）** | `0.188s` | **`0.045s`**（Peak **`9.8 MB`** / RSS `17.2 MB`） | `≤ 180 MB` | **提速 4.2×** |
| **暖启动长期后台常驻 (`phys_footprint`)** | `842 MB` | **`19.7 MB`**（Peak `21.1 MB` / RSS `69.5 MB`） | `60–80 MB`（上限 `100 MB`） | **远低于目标** |
| **连续 10 次刷新后 (`REFRESH_10X_DONE`)** | 未单独测 | **`43 MB`**（Peak `43 MB` / RSS `98.2 MB`） | `≤ 180 MB` | **达标（4.2× 余量）** |
| **菜单栏 Popover 展开 (`POPOVER_OPEN`)** | 未单独测 | **脏页 `phys_footprint`: `51 MB`**（含 macOS Liquid Glass 可回收缓存瞬时峰值 `154–156 MB`） | `≤ 130 MB` | **见下方专项拆解** |
| **Popover 关闭后 (`POPOVER_CLOSED`)** | 未单独测 | **`64 MB`**（RSS `131.4 MB`） | 及时回落 | **立即回落** |
| **Dashboard 打开 (`DASHBOARD_OPEN`)** | 未单独测 | **`81 MB`**（RSS `153.4 MB`） | `≤ 200 MB` | **达标（2.5× 余量）** |
| **Dashboard 关闭后 (`DASHBOARD_CLOSED`)** | 未单独测 | **`77 MB`**（RSS `153.0 MB`） | 释放视图/报表 | **达标** |
| **窗口反复开关循环 (`WINDOWS_CYCLED_DONE`)** | 未单独测 | **`83 MB`**（Peak `172 MB`） | 无持续上涨 | **达标** |
| **空闲 CPU（20s 稳态累计 CPU delta）** | 主线程空闲 | **`0.000s / 20s = 0.000%`** | `< 0.5%` | **达标** |
| **`leaks` 内存泄漏检测** | 未测 | **`0 leaks for 0 total leaked bytes`**（123,204 节点） | `0` 泄漏 | **零泄漏** |
| **安装包体积（含 Sparkle 2.11.0）** | `3.6 MB`（无更新框架） | **`6.8 MB`**（主程序 `3.8 MB` + Sparkle `2.8 MB`） | 轻量化 | **仍远小于 Electron/Node** |

---

## 二、口径严格区分：瞬时峰值 / RSS / Physical Footprint / 可回收缓存

| 术语 | 含义 | Pulse 暖启动常驻实测 | Pulse Popover 展开瞬间实测 |
| --- | --- | --- | --- |
| **Physical Memory Footprint (`phys_footprint`)** | 系统判定应用真实内存压力的核心指标（脏匿名页 + 压缩页 + 不可回收内核开销） | **`19.7 MB`** | **`51 MB`** |
| **Reclaimable 图形缓存** | macOS 27 Metal/CoreAnimation 为 Liquid Glass 着色器分配、系统内存紧张时可立即回收的图形缓存 | **`0 KB`** | **`77 MB`**（含 `67 MB Owned unmapped graphics` + `4.7 MB IOAccelerator`） |
| **RSS (Resident Set Size)** | 进程映射在物理 RAM 中的全部页面（包含只读共享系统库与 Clean mmap） | **`69.5 MB`** | **`121–131 MB`** |
| **瞬时峰值 (`phys_footprint_peak`)** | 进程生命周期内触及的历史最高 `phys_footprint` | **`21.1 MB`** | **`154–156 MB`**（首次编译 Liquid Glass 渲染管线瞬间） |

> **Popover `154 MB` 瞬时峰值专项说明**：通过 `footprint` 分类明细核实（`Pulse [9514]`），Popover 展开时 Pulse 自身脏堆（`Malloc Small`）仅 **`25 MB`**，SQLite 页缓存脏页为 **`0 B`**（上限 `1,664 KB` 可回收）；`154 MB` 瞬时峰值中的绝大部分是 macOS 27 系统首次绘制 `GlassEffectContainer` + `.glassEffect(.regular, in: .capsule)` 时的 Metal/CoreAnimation 可回收图形缓存（`Reclaimable: 77 MB`）。因此我们保留了原生 Liquid Glass 视觉体验，并在关闭 Popover 时立即销毁 `NSHostingController` 与调用 `malloc_zone_pressure_relief`。

---

## 三、与本机三款原应用的常驻内存对比

| 应用 | 本机实测常驻内存 | 架构特征 |
| --- | --- | --- |
| `AI Usage` (`0.6.1`) | `48–49 MB` | 原生 Swift |
| `AI Token Meter` (`0.2.27`) | `109 MB` | 原生 Swift（全量 JSONL 内存扫描） |
| `TokenTracker` (`1.5.62` 含辅助进程) | `218–239 MB` | 183 MB 通用 Node.js + WKWebView |
| **三款合计** | **`375–397 MB`** | 重复扫描、三套后台驻留 |
| **Pulse（优化后，暖启动常驻）** | **`19.7 MB` `phys_footprint` / `69.5 MB` RSS** | 纯 Swift 6 + 原生 SwiftUI/AppKit + 流式解析 |

---

## 四、`vmmap --summary` 暖启动稳态分布

```text
Physical footprint:         19.7M
Physical footprint (peak):  21.1M
Malloc Small (dirty):       11.8M
Malloc Metadata (dirty):     864K
Malloc Tiny (dirty):         288K
SQLite Page Cache:             0K dirty (2048K virtual cap)
CoreGraphics:                 16K
```

`sample`（2s 空闲采样）显示主线程 **`1,537 / 1,572` 采样点（97.8%）** 停留在 `mach_msg2_trap`，其余线程休眠于内核事件队列，**20 秒累计 CPU 时间增加 `0.000s`**。

---

## 五、核心优化措施清单

1. **恒定内存前缀过滤流式解析器 (`CodexJSONLParser.swift` & `SystemZstdDecompressor`)**：
   - 使用固定 **64 KB** 缓冲区逐块读取（`.jsonl` 采用 POSIX `open`/`fstat`/`lseek`/`read`；`.jsonl.zst` 采用 POSIX 管道 `read` 流式读取 `zstd --decompress --stdout`）。
   - 状态机仅检查每行前 **512 字节**；约 95% 的非关键行（含数 MB `response_item` / base64 图片）直接进入 `.skippingToNewline` 并以 `memchr` 零拷贝跳过。
   - 命中行复⽤单一 `[UInt8]` 缓冲（硬上限 4 MB；超过 64 KB 后自动释放容量），并配合逐行 `autoreleasepool`。
2. **SQLite 内存封顶与流式聚合 (`PulseSQLiteStore.swift`)**：
   - 设置 `PRAGMA cache_size = -1536`（1.5 MB）、`PRAGMA temp_store = FILE`、`PRAGMA mmap_size = 0`。
   - 新增 `streamUsageEvents` 行级游标回调（每 256 行释放一次 `autoreleasepool`），杜绝全量 `[UsageEvent]` 入堆。
   - 批量同步超过 5 个文件后自动执行 `PRAGMA wal_checkpoint(PASSIVE)`、`sqlite3_db_release_memory`、`sqlite3_release_memory` 与 `malloc_zone_pressure_relief`。
3. **零分配定价与轻量菜单栏摘要 (`PricingEngine.swift` & `AnalyticsEngine.swift`)**：
   - 将 `NSRegularExpression` 替换为纯 ASCII `digit.digit` 扫描；缓存静态 `Calendar`；预构建小写模型名/别名 `$O(1)$` 索引。
   - 菜单栏与 Popover 页脚仅持有 `TodayMenuSummary`（6 个标量字段），不再常驻完整 `todayReport`。
   - 返回给 UI 的 `sessions` 列表上限设为前 **150** 项。
4. **Dashboard 按需加载与窗口彻底销毁 (`PulseAppState.swift`、`WindowControllers.swift`、`DashboardView.swift`)**：
   - 仅当 `isDashboardVisible == true` 时构建 `activeReport`；关闭 Dashboard 或 Settings 窗口时将 `contentViewController = nil` 与窗口引用置 `nil` 并清空 `activeReport`。
   - 表格全部改用 `LazyVStack`，搜索框加入 **180ms** 可取消防抖。
   - 文件监听升级为原生递归 `FSEvents`（`kFSEventStreamCreateFlagFileEvents`），跨午夜子目录自动感知且零轮询。
5. **去重配额快照与安全 v1→v2 迁移 (`Contracts/schema.sql`)**：
   - 增加 `idx_quota_unique` 唯一索引 + `INSERT OR IGNORE`，防止 60 秒轮询无限膨胀 `quota_snapshots` 表。
