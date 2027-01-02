CREATE TABLE IF NOT EXISTS cloud_logs (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  ts INTEGER NOT NULL,
  level TEXT NOT NULL DEFAULT 'info',
  category TEXT NOT NULL DEFAULT '',
  path TEXT NOT NULL DEFAULT '',
  method TEXT NOT NULL DEFAULT '',
  status INTEGER,
  duration_ms INTEGER,
  code TEXT NOT NULL DEFAULT '',
  message TEXT NOT NULL DEFAULT '',
  meta_json TEXT NOT NULL DEFAULT ''
);

CREATE INDEX IF NOT EXISTS idx_cloud_logs_ts
  ON cloud_logs(ts DESC);

CREATE INDEX IF NOT EXISTS idx_cloud_logs_category_ts
  ON cloud_logs(category, ts DESC);
