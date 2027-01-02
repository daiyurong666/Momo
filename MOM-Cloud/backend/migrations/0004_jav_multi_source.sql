-- MOM-Cloud v0.4.0
-- 1) 云端 JAV 元数据新增多来源原始记录表，支持同一番号同时保留 JavDB / JavDay / Jable 等来源与各自封面。
-- 2) 把 JavDay 加入刮削源巡检矩阵。

INSERT OR IGNORE INTO source_health (
  source_id, name, status, detail, latency_ms, checked_at, updated_at,
  check_url, enabled, category, kind, weight, probe_result, probe_http_status,
  probe_error, last_probed_at
) VALUES (
  'javday', 'JavDay', 'untested', '云端 JAV 元数据来源（JavDay）', NULL,
  CAST(strftime('%s','now') AS INTEGER) * 1000,
  CAST(strftime('%s','now') AS INTEGER) * 1000,
  'https://www.javday.one/', 1, 'jav', 'scraper', 45, 'untested', NULL, '', NULL
);

CREATE TABLE IF NOT EXISTS jav_work_sources (
  code TEXT NOT NULL,
  source_id TEXT NOT NULL,
  title TEXT NOT NULL DEFAULT '',
  actresses_json TEXT NOT NULL DEFAULT '[]',
  genres_json TEXT NOT NULL DEFAULT '[]',
  studio TEXT NOT NULL DEFAULT '',
  release_date TEXT NOT NULL DEFAULT '',
  cover_url TEXT NOT NULL DEFAULT '',
  stills_json TEXT NOT NULL DEFAULT '[]',
  payload_json TEXT NOT NULL DEFAULT '{}',
  updated_at INTEGER NOT NULL,
  PRIMARY KEY (code, source_id)
);

CREATE INDEX IF NOT EXISTS idx_jav_work_sources_updated
  ON jav_work_sources(updated_at DESC);
