-- MOM-Cloud v0.5.0
-- JAV 自动同步队列：把番号加入队列后，由 Cron 每 30 分钟自动抓取一批并入库。

CREATE TABLE IF NOT EXISTS jav_sync_queue (
  code TEXT PRIMARY KEY,
  status TEXT NOT NULL DEFAULT 'pending',
  attempts INTEGER NOT NULL DEFAULT 0,
  last_error TEXT NOT NULL DEFAULT '',
  source_id TEXT NOT NULL DEFAULT '',
  cover_url TEXT NOT NULL DEFAULT '',
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL,
  synced_at INTEGER
);

CREATE INDEX IF NOT EXISTS idx_jav_sync_queue_status
  ON jav_sync_queue(status, attempts, created_at);
