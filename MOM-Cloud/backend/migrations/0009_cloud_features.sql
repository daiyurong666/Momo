-- MOM-Cloud v0.12.0 云端能力扩展：
-- 1) 远程配置与灰度开关使用既有 app_config，无需新增表。
-- 2) 快闪随机池 / 采集结果 / 去重记录使用 KV（LTX_CACHE 命名空间）。
-- 3) 本迁移为后续云端缓存索引预留扩展字段与审计计数，不改变既有表数据。

CREATE TABLE IF NOT EXISTS cloud_feature_events (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  feature TEXT NOT NULL,
  action TEXT NOT NULL DEFAULT '',
  detail TEXT NOT NULL DEFAULT '',
  created_at INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_cloud_feature_events_feature
  ON cloud_feature_events(feature, created_at DESC);
