# Pulse

Native macOS menu bar app for tracking AI quota windows, token usage, and API-equivalent cost estimates.

**Mac First, Native Always.** Built with Swift 6, SwiftUI, AppKit, Swift Charts, SF Symbols, and native macOS 26/27 Liquid Glass — zero Electron, zero WebView, zero bundled Node.js runtime.

## Highlights

- **Ultra-lightweight**: `6.8 MB` app bundle (including embedded Sparkle 2.11.0 framework). Warm idle footprint **`19.7 MB`** (`phys_footprint`), **`0.000%`** steady-state idle CPU, **`0` leaks**.
- **Constant-RAM streaming log parser**: Fixed 64 KB chunked POSIX scanner with 512-byte prefix filtering for both `.jsonl` and `.jsonl.zst` archives (`1.8 GB` / 619 files cold-scanned in **`4.76s`**, peak **`27.9 MB`**).
- **Accurate token accounting**: Primary `token_usage_record` + `response_id` global deduplication (avoids interleaved `total_token_usage` counter jumps), nested cache/reasoning invariants, and `last_token_usage` fallback.
- **Separated cost & pricing engine**: Late-2026 pricing catalog (`Contracts/pricing-overrides.json`) including `gemini-helium` & `gemini-4-helium`, date-aware effective boundaries, long-context tiers, DeepSeek peak/off-peak, and custom overrides. Strictly separates actual API bills, estimated API equivalents, and fixed subscriptions.
- **Native Sparkle 2 OTA updates**: EdDSA-signed updates via GitHub Releases and HTTPS `appcast.xml`, Stable & Beta channels, automatic daily checks, background downloads, and `Settings → 软件更新`.
- **Safe local deployment & migrations**: WAL-safe SQLite backups, `v1 → v2` schema migration with automatic online backup, and `./scripts/deploy-local.sh` with automatic rollback on launch failure.
- **Privacy-first**: Default offline Codex local rollout parsing, macOS Keychain storage for optional API keys, zero prompts/responses/secrets collected, and full network endpoint transparency inside Diagnostics.

## Architecture

- `Sources/PulseCore/` — Platform-independent domain models, streaming JSONL parser, pricing, SQLite store, aggregation, quota mappers, alert engine, and refresh scheduler.
- `Sources/PulseMacServices/` — macOS integrations: Keychain, `FSEvents`, `NSWorkspace` wake/sleep + `NWPathMonitor`, `SMAppService`, `UNUserNotificationCenter`, streaming `zstd`, and Sparkle 2 `PulseUpdateManager`.
- `Sources/PulseWidgetShared/` — App Group snapshot contract reserved for a future WidgetKit extension.
- `Sources/PulseApp/` — Native SwiftUI + AppKit UI (Menu bar popover, `NavigationSplitView` Dashboard with Swift Charts, Settings window).
- `Contracts/` — Cross-platform SQLite schema (`schema.sql`) and pricing catalog (`pricing-overrides.json`).

## Build, Test & Deploy

```bash
# 1. Fetch official Sparkle 2.11.0 (framework + CLI signing tools)
./scripts/fetch-sparkle.sh

# 2. Run Swift Testing suite (15/15 tests)
./scripts/run-tests.sh

# 3. Build Release Pulse.app (arm64, embedded Sparkle 2)
./scripts/build-app.sh

# 4. Local one-click dev deploy to /Applications/Pulse.app (backup + atomic swap + auto-rollback)
./scripts/deploy-local.sh

# 5. Stage a signed GitHub release (never auto-publishes)
./scripts/release.sh 1.1.0
```

## Documentation

- [01 · Reference Comparison](Docs/01-reference-comparison.md)
- [02 · Data Sources Probe](Docs/02-data-sources-probe.md)
- [03 · Cross-Platform Architecture](Docs/03-cross-platform-architecture.md)
- [04 · Verification Report](Docs/04-verification-report.md)
- [05 · Performance & Memory Report](Docs/05-performance-memory-report.md)
- [06 · Sparkle 2 Updates & Local Deployment](Docs/06-updates-and-deployment.md)

## Requirements

- macOS 26.0+ (Apple Silicon `arm64`)
- Swift 6.2+ / Command Line Tools

## License

MIT License — see [LICENSE](LICENSE) and [NOTICE](NOTICE).
