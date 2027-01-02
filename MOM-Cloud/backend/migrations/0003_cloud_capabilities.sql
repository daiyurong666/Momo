-- MOM-Cloud v0.3.0
-- 1) 为 34 个既有刮削源补齐真实探测地址（来自 MOMScrapeSourceCatalog）。
-- 2) 保存 LTX 公开站点 sitemap 全量番号快照，便于按需拉取详情并统计全量目录数。

UPDATE source_health
SET check_url = CASE source_id
  WHEN 'dmm' THEN 'https://api.video.dmm.co.jp/graphql'
  WHEN 'fanza' THEN 'https://www.dmm.co.jp/'
  WHEN '1pondo' THEN 'https://www.1pondo.tv/'
  WHEN 'kmib' THEN 'https://www.k-mib.com/'
  WHEN 'r18dev' THEN 'https://r18.dev/'
  WHEN 'prestige' THEN 'https://www.prestige-av.com/'
  WHEN 'mgstage' THEN 'https://www.mgstage.com/'
  WHEN 'faleno' THEN 'https://faleno.jp/'
  WHEN 'dahlia' THEN 'https://dahlia-av.jp/'
  WHEN 'makers' THEN 'https://www.s1s1s1.com/'
  WHEN 'fc2' THEN 'https://adult.contents.fc2.com/'
  WHEN 'fc2cmadb' THEN 'https://fc2cmadb.com/'
  WHEN 'fc2ppvdb' THEN 'https://fc2ppv-db.com/'
  WHEN 'fc2club' THEN 'https://fc2club.top/'
  WHEN 'javten' THEN 'https://javten.com/'
  WHEN 'javarchive' THEN 'https://javarchive.com/'
  WHEN 'sougouwiki' THEN 'https://seesaawiki.jp/w/sougouwiki/'
  WHEN 'av_neme' THEN 'https://seesaawiki.jp/av_neme/'
  WHEN 'av_name' THEN 'https://seesaawiki.jp/av_name/'
  WHEN 'javranking' THEN 'https://javranking.cc/zh-hans/'
  WHEN 'jable' THEN 'https://jable.tv/'
  WHEN 'whos' THEN 'https://whos.tv/'
  WHEN 'missav' THEN 'https://missav.ws/actresses/ranking'
  WHEN 'avbase' THEN 'https://www.avbase.net/'
  WHEN 'javbus' THEN 'https://www.javbus.com/'
  WHEN 'javdb' THEN 'https://javdb.com/'
  WHEN 'supjav' THEN 'https://supjav.com/'
  WHEN 'javlibrary' THEN 'https://www.javlibrary.com/cn/'
  WHEN 'freejavbt' THEN 'https://freejavbt.com/'
  WHEN 'airav' THEN 'https://airavmk.com/'
  WHEN 'avsox' THEN 'https://avsox.click/'
  WHEN 'stashdb' THEN 'https://stashdb.org/'
  WHEN 'theporndb' THEN 'https://theporndb.net/'
  WHEN 'vixen-network' THEN 'https://www.vixen.com/'
  ELSE check_url
END
WHERE check_url = ''
  AND source_id IN (
    'dmm','fanza','1pondo','kmib','r18dev','prestige','mgstage','faleno','dahlia','makers',
    'fc2','fc2cmadb','fc2ppvdb','fc2club','javten','javarchive','sougouwiki','av_neme','av_name',
    'javranking','jable','whos','missav','avbase','javbus','javdb','supjav','javlibrary',
    'freejavbt','airav','avsox','stashdb','theporndb','vixen-network'
  );

CREATE TABLE IF NOT EXISTS ltx_catalog_state (
  id INTEGER PRIMARY KEY CHECK (id = 1),
  codes_json TEXT NOT NULL,
  total INTEGER NOT NULL DEFAULT 0,
  synced_at INTEGER NOT NULL,
  source_updated_at INTEGER NOT NULL DEFAULT 0
);