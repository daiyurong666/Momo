-- MOM-Cloud v0.12.1 LTX 账号池：持久化账号凭据、每日额度与轮换标记。
CREATE TABLE IF NOT EXISTS ltx_accounts (
  id TEXT PRIMARY KEY,
  seq INTEGER NOT NULL DEFAULT 0,
  email TEXT NOT NULL DEFAULT '',
  user_id TEXT NOT NULL DEFAULT '',
  cookie_header TEXT NOT NULL,
  status TEXT NOT NULL DEFAULT 'active',
  quota_tier INTEGER,
  quota_used INTEGER,
  quota_limit INTEGER,
  quota_remaining INTEGER,
  quota_day TEXT NOT NULL DEFAULT '',
  quota_reset_at INTEGER NOT NULL DEFAULT 0,
  cooldown_until INTEGER NOT NULL DEFAULT 0,
  fail_count INTEGER NOT NULL DEFAULT 0,
  total_claims INTEGER NOT NULL DEFAULT 0,
  last_error TEXT NOT NULL DEFAULT '',
  last_used_at INTEGER NOT NULL DEFAULT 0,
  last_checked_at INTEGER NOT NULL DEFAULT 0,
  enabled INTEGER NOT NULL DEFAULT 1,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_ltx_accounts_pick
  ON ltx_accounts(enabled, status, quota_reset_at, cooldown_until, last_used_at);
CREATE INDEX IF NOT EXISTS idx_ltx_accounts_used
  ON ltx_accounts(last_used_at);
