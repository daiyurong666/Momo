-- v0.8.0: LTX 实时目录、按需/配额受控链接领取与封面边缘缓存
ALTER TABLE ltx_items ADD COLUMN resource_meta_json TEXT NOT NULL DEFAULT '[]';
ALTER TABLE ltx_items ADD COLUMN link_checked_at INTEGER NOT NULL DEFAULT 0;
ALTER TABLE ltx_items ADD COLUMN link_error TEXT NOT NULL DEFAULT '';
ALTER TABLE ltx_items ADD COLUMN last_seen_at INTEGER NOT NULL DEFAULT 0;
ALTER TABLE ltx_items ADD COLUMN claimed_links_json TEXT NOT NULL DEFAULT '[]';

ALTER TABLE ltx_catalog_state ADD COLUMN snapshot TEXT NOT NULL DEFAULT '';
ALTER TABLE ltx_catalog_state ADD COLUMN updated_at INTEGER NOT NULL DEFAULT 0;
ALTER TABLE ltx_catalog_state ADD COLUMN sync_offset INTEGER NOT NULL DEFAULT 0;
ALTER TABLE ltx_catalog_state ADD COLUMN sync_total INTEGER NOT NULL DEFAULT 0;
ALTER TABLE ltx_catalog_state ADD COLUMN sync_snapshot TEXT NOT NULL DEFAULT '';
ALTER TABLE ltx_catalog_state ADD COLUMN sync_marker INTEGER NOT NULL DEFAULT 0;
ALTER TABLE ltx_catalog_state ADD COLUMN sync_started_at INTEGER NOT NULL DEFAULT 0;

CREATE INDEX IF NOT EXISTS idx_ltx_items_active_order
  ON ltx_items(active, updated_at DESC, published_at DESC, item_id);
CREATE INDEX IF NOT EXISTS idx_ltx_items_active_seen
  ON ltx_items(active, last_seen_at);
