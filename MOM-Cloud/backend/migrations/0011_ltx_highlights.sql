-- MOM-Cloud v0.12.3 LTX 高分推荐：缓存 javcosmos LTX 专区评分榜作品、剧照与磁力 / ed2k。
CREATE TABLE IF NOT EXISTS ltx_highlights (
  work_id TEXT PRIMARY KEY,
  code TEXT NOT NULL DEFAULT '',
  title TEXT NOT NULL DEFAULT '',
  title_ja TEXT NOT NULL DEFAULT '',
  score REAL NOT NULL DEFAULT 0,
  release_date TEXT NOT NULL DEFAULT '',
  duration_minutes INTEGER NOT NULL DEFAULT 0,
  maker TEXT NOT NULL DEFAULT '',
  series TEXT NOT NULL DEFAULT '',
  actresses_json TEXT NOT NULL DEFAULT '[]',
  genres_json TEXT NOT NULL DEFAULT '[]',
  cover_url TEXT NOT NULL DEFAULT '',
  stills_json TEXT NOT NULL DEFAULT '[]',
  detail_url TEXT NOT NULL DEFAULT '',
  owner TEXT NOT NULL DEFAULT '',
  tags_json TEXT NOT NULL DEFAULT '[]',
  resources_json TEXT NOT NULL DEFAULT '[]',
  magnet TEXT NOT NULL DEFAULT '',
  ed2k TEXT NOT NULL DEFAULT '',
  has_links INTEGER NOT NULL DEFAULT 0,
  has_subtitles INTEGER NOT NULL DEFAULT 0,
  links_checked_at INTEGER NOT NULL DEFAULT 0,
  link_error TEXT NOT NULL DEFAULT '',
  active INTEGER NOT NULL DEFAULT 1,
  fetched_at INTEGER NOT NULL DEFAULT 0,
  updated_at INTEGER NOT NULL DEFAULT 0
);

CREATE INDEX IF NOT EXISTS idx_ltx_highlights_rank
  ON ltx_highlights(active, score DESC, release_date DESC);
CREATE INDEX IF NOT EXISTS idx_ltx_highlights_links
  ON ltx_highlights(active, has_links, links_checked_at);