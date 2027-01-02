-- MOM-Cloud v0.6.0
-- JAV 元数据新增三个来源：JavRanking 作为主元数据来源，JavPlayPro 与 123AV 作为播放地址来源。

INSERT OR IGNORE INTO source_health (
  source_id, name, status, detail, latency_ms, checked_at, updated_at,
  check_url, enabled, category, kind, weight, probe_result, probe_http_status,
  probe_error, last_probed_at
) VALUES (
  'javplaypro', 'JavPlayPro', 'untested', 'JAV 播放地址来源（JavPlayPro API，补充正片播放地址）', NULL,
  CAST(strftime('%s','now') AS INTEGER) * 1000,
  CAST(strftime('%s','now') AS INTEGER) * 1000,
  'https://javplaypro.cc/', 1, 'jav', 'scraper', 55, 'untested', NULL, '', NULL
);

INSERT OR IGNORE INTO source_health (
  source_id, name, status, detail, latency_ms, checked_at, updated_at,
  check_url, enabled, category, kind, weight, probe_result, probe_http_status,
  probe_error, last_probed_at
) VALUES (
  '123av', '123AV', 'untested', 'JAV 播放地址来源（123AV，Browser Rendering 过门 + HLS 播放地址）', NULL,
  CAST(strftime('%s','now') AS INTEGER) * 1000,
  CAST(strftime('%s','now') AS INTEGER) * 1000,
  'https://123av.com/cn/', 1, 'jav', 'scraper', 50, 'untested', NULL, '', NULL
);

UPDATE source_health
SET name = 'JavRanking',
    detail = 'JAV 元数据主来源（列表/搜索/详情/封面，优先于其他元数据源）',
    weight = 80
WHERE source_id = 'javranking';
