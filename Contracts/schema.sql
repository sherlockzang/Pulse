-- Pulse Unified Cross-Platform Database Schema (v6)
-- Compatible with macOS (libsqlite3) and future Windows (Microsoft.Data.Sqlite / WinUI 3)

PRAGMA foreign_keys = ON;
PRAGMA journal_mode = WAL;
PRAGMA synchronous = NORMAL;

CREATE TABLE IF NOT EXISTS schema_meta (
    key TEXT PRIMARY KEY,
    value TEXT NOT NULL
);

INSERT OR IGNORE INTO schema_meta (key, value) VALUES ('schema_version', '6');

-- 1. Quota snapshots (strictly separated from usage events)
CREATE TABLE IF NOT EXISTS quota_snapshots (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    provider_id TEXT NOT NULL,
    account_hash TEXT NOT NULL,
    pool_id TEXT NOT NULL,
    pool_name TEXT NOT NULL,
    window_id TEXT NOT NULL,
    window_label TEXT NOT NULL,
    window_minutes INTEGER,
    remaining_percent REAL,
    used_percent REAL,
    resets_at_epoch REAL,
    plan_name TEXT,
    credits_remaining REAL,
    credits_usd REAL,
    resets_available_count INTEGER,
    next_reset_expiry_epoch REAL,
    source_kind TEXT NOT NULL,
    captured_at_epoch REAL NOT NULL,
    starts_at_epoch REAL,
    billing_kind TEXT,
    billing_used REAL,
    billing_limit REAL,
    billing_currency TEXT,
    reset_expirations_json TEXT
);

CREATE INDEX IF NOT EXISTS idx_quota_latest
    ON quota_snapshots (provider_id, account_hash, pool_id, window_id, captured_at_epoch DESC);

CREATE UNIQUE INDEX IF NOT EXISTS idx_quota_unique
    ON quota_snapshots (provider_id, account_hash, pool_id, window_id, captured_at_epoch);

-- 2. Provider health & refresh state
CREATE TABLE IF NOT EXISTS provider_health (
    provider_id TEXT PRIMARY KEY,
    status TEXT NOT NULL,
    source_label TEXT NOT NULL,
    last_attempt_epoch REAL,
    last_success_epoch REAL,
    missed_refreshes INTEGER NOT NULL DEFAULT 0,
    retry_after_epoch REAL,
    error_message TEXT,
    diagnostics_json TEXT
);

-- 3. Deduplicated token usage events (no prompts, responses, source code, or raw payloads)
CREATE TABLE IF NOT EXISTS usage_events (
    event_id TEXT PRIMARY KEY,
    provider_id TEXT NOT NULL,
    account_hash TEXT NOT NULL,
    source_kind TEXT NOT NULL,
    session_id TEXT NOT NULL,
    turn_id TEXT,
    project_path TEXT,
    model_id TEXT NOT NULL,
    timestamp_epoch REAL NOT NULL,
    local_day TEXT NOT NULL,
    local_hour INTEGER NOT NULL,
    input_tokens INTEGER NOT NULL,
    cached_input_tokens INTEGER NOT NULL,
    cache_write_tokens INTEGER NOT NULL DEFAULT 0,
    output_tokens INTEGER NOT NULL,
    reasoning_output_tokens INTEGER NOT NULL DEFAULT 0,
    total_tokens INTEGER NOT NULL,
    reasoning_included_in_output INTEGER NOT NULL DEFAULT 1,
    actual_cost_usd REAL,
    is_api_billed INTEGER NOT NULL DEFAULT 0,
    cache_write_1h_tokens INTEGER NOT NULL DEFAULT 0,
    reasoning_effort TEXT,
    service_tier TEXT,
    compaction_count INTEGER NOT NULL DEFAULT 0,
    turn_count INTEGER NOT NULL DEFAULT 0,
    ttft_ms INTEGER,
    generation_ms INTEGER
);

CREATE INDEX IF NOT EXISTS idx_usage_day
    ON usage_events (local_day, provider_id);

CREATE INDEX IF NOT EXISTS idx_usage_session
    ON usage_events (session_id, source_kind);

CREATE INDEX IF NOT EXISTS idx_usage_ts
    ON usage_events (timestamp_epoch DESC);

-- 4. Incremental file cursors (handles truncation, rotation, partial trailing line, reset)
CREATE TABLE IF NOT EXISTS file_cursors (
    file_path TEXT PRIMARY KEY,
    provider_id TEXT NOT NULL,
    dev INTEGER NOT NULL,
    ino INTEGER NOT NULL,
    byte_offset INTEGER NOT NULL,
    file_size INTEGER NOT NULL,
    mtime_ns INTEGER NOT NULL,
    has_tur INTEGER NOT NULL DEFAULT 0,
    last_total_in INTEGER NOT NULL DEFAULT 0,
    last_total_cached INTEGER NOT NULL DEFAULT 0,
    last_total_out INTEGER NOT NULL DEFAULT 0,
    last_total_reasoning INTEGER NOT NULL DEFAULT 0,
    last_total_all INTEGER NOT NULL DEFAULT 0,
    last_model TEXT,
    last_cwd TEXT,
    last_account_hash TEXT,
    resume_state TEXT, -- v5, optional: parser context for appended logs
    updated_at_epoch REAL NOT NULL
);

-- 5. User-defined custom model pricing rules (highest precedence over built-in catalog)
CREATE TABLE IF NOT EXISTS custom_pricing_rules (
    id TEXT PRIMARY KEY,
    provider_id TEXT,
    model_pattern TEXT NOT NULL,
    input_per_mtok REAL NOT NULL,
    output_per_mtok REAL NOT NULL,
    cache_read_per_mtok REAL NOT NULL,
    cache_write_per_mtok REAL NOT NULL DEFAULT 0,
    effective_date TEXT NOT NULL,
    source_note TEXT NOT NULL,
    updated_at_epoch REAL NOT NULL
);

-- 6. Project groups (merge multiple directories such as APEX44 versions into one logical project)
CREATE TABLE IF NOT EXISTS project_groups (
    id TEXT PRIMARY KEY,
    display_name TEXT NOT NULL,
    created_at_epoch REAL NOT NULL
);

CREATE TABLE IF NOT EXISTS project_group_paths (
    group_id TEXT NOT NULL,
    directory_path TEXT PRIMARY KEY,
    FOREIGN KEY (group_id) REFERENCES project_groups (id) ON DELETE CASCADE
);

-- 7. Fixed subscription cost tracking (strictly separated from API bills and API-equivalent estimates)
CREATE TABLE IF NOT EXISTS subscriptions (
    provider_id TEXT PRIMARY KEY,
    plan_name TEXT NOT NULL,
    monthly_amount REAL NOT NULL,
    currency TEXT NOT NULL DEFAULT 'USD',
    billing_day INTEGER NOT NULL DEFAULT 1,
    enabled INTEGER NOT NULL DEFAULT 0
);

-- 8. Alert deduplication & quota reset baselines
-- threshold_kind 'cycle' is not an alert. It marks when the current reset cycle of a window began (one row per window).
CREATE TABLE IF NOT EXISTS alert_dedup (
    dedup_key TEXT PRIMARY KEY,
    provider_id TEXT NOT NULL,
    account_hash TEXT NOT NULL,
    pool_id TEXT NOT NULL,
    window_id TEXT NOT NULL,
    threshold_kind TEXT NOT NULL,
    window_reset_epoch REAL,
    triggered_at_epoch REAL NOT NULL
);

CREATE TABLE IF NOT EXISTS reset_baselines (
    baseline_key TEXT PRIMARY KEY,
    provider_id TEXT NOT NULL,
    account_hash TEXT NOT NULL,
    pool_id TEXT NOT NULL,
    window_id TEXT NOT NULL,
    last_used_percent REAL,
    last_reset_epoch REAL,
    last_alert_epoch REAL
);

-- 9. Cross-fork DeepSeek Harness (dsh) message deduplication ledger
CREATE TABLE IF NOT EXISTS dsh_message_owners (
    message_key TEXT PRIMARY KEY,
    owner_session_id TEXT NOT NULL
);
