-- MOM-Cloud v0.2 cloud capabilities
-- Adds source probing fields, JAV metadata catalog, and LTX catalog/sync tracking.

ALTER TABLE source_health ADD COLUMN check_url TEXT NOT NULL DEFAULT '';
ALTER TABLE source_health ADD COLUMN enabled INTEGER NOT NULL DEFAULT 1;
ALTER TABLE source_health ADD COLUMN category TEXT NOT NULL DEFAULT '';
ALTER TABLE source_health ADD COLUMN kind TEXT NOT NULL DEFAULT 'scraper';
ALTER TABLE source_health ADD COLUMN weight INTEGER NOT NULL DEFAULT 0;
ALTER TABLE source_health ADD COLUMN probe_result TEXT NOT NULL DEFAULT 'untested';
ALTER TABLE source_health ADD COLUMN probe_http_status INTEGER;
ALTER TABLE source_health ADD COLUMN probe_error TEXT NOT NULL DEFAULT '';
ALTER TABLE source_health ADD COLUMN last_probed_at INTEGER;

UPDATE source_health SET category = 'jav' WHERE category = '';

CREATE TABLE IF NOT EXISTS jav_works (
  code TEXT PRIMARY KEY,
  title TEXT NOT NULL DEFAULT '',
  actresses_json TEXT NOT NULL DEFAULT '[]',
  genres_json TEXT NOT NULL DEFAULT '[]',
  studio TEXT NOT NULL DEFAULT '',
  release_date TEXT NOT NULL DEFAULT '',
  cover_url TEXT NOT NULL DEFAULT '',
  stills_json TEXT NOT NULL DEFAULT '[]',
  source_id TEXT NOT NULL DEFAULT 'manual',
  payload_json TEXT NOT NULL DEFAULT '{}',
  expires_at INTEGER,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_jav_works_updated
  ON jav_works(updated_at DESC);
CREATE INDEX IF NOT EXISTS idx_jav_works_release_date
  ON jav_works(release_date DESC, updated_at DESC);
CREATE INDEX IF NOT EXISTS idx_jav_works_title
  ON jav_works(title);

CREATE TABLE IF NOT EXISTS jav_actresses (
  name TEXT PRIMARY KEY,
  name_ja TEXT NOT NULL DEFAULT '',
  avatar_url TEXT NOT NULL DEFAULT '',
  profile_json TEXT NOT NULL DEFAULT '{}',
  updated_at INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_jav_actresses_updated
  ON jav_actresses(updated_at DESC);

CREATE TABLE IF NOT EXISTS ltx_items (
  item_id TEXT PRIMARY KEY,
  code TEXT NOT NULL DEFAULT '',
  title TEXT NOT NULL DEFAULT '',
  category TEXT NOT NULL DEFAULT '',
  actresses_json TEXT NOT NULL DEFAULT '[]',
  tags_json TEXT NOT NULL DEFAULT '[]',
  cover_url TEXT NOT NULL DEFAULT '',
  detail_url TEXT NOT NULL DEFAULT '',
  magnet TEXT NOT NULL DEFAULT '',
  ed2k TEXT NOT NULL DEFAULT '',
  published_at INTEGER,
  active INTEGER NOT NULL DEFAULT 1,
  payload_json TEXT NOT NULL DEFAULT '{}',
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_ltx_items_active_updated
  ON ltx_items(active, updated_at DESC);
CREATE INDEX IF NOT EXISTS idx_ltx_items_category
  ON ltx_items(category, active);
CREATE INDEX IF NOT EXISTS idx_ltx_items_published
  ON ltx_items(published_at DESC);

CREATE TABLE IF NOT EXISTS ltx_sync_runs (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  started_at INTEGER NOT NULL,
  finished_at INTEGER NOT NULL,
  mode TEXT NOT NULL DEFAULT 'bulk',
  total INTEGER NOT NULL DEFAULT 0,
  upserted INTEGER NOT NULL DEFAULT 0,
  deactivated INTEGER NOT NULL DEFAULT 0,
  message TEXT NOT NULL DEFAULT ''
);

CREATE INDEX IF NOT EXISTS idx_ltx_sync_runs_finished
  ON ltx_sync_runs(finished_at DESC, id DESC);

CREATE INDEX IF NOT EXISTS idx_metadata_cache_code
  ON metadata_cache(code, updated_at DESC);