# MOM-Cloud API（v0.11.15）

Base URL：`https://huzhongsha.ccwu.cc`（备用 `https://mom-cloud.1802230779.workers.dev`）

公开接口不需要 Token。管理后台推荐使用邮箱密码登录：

```http
POST /api/admin/auth/login
Content-Type: application/json

{ "email": "<ADMIN_EMAIL>", "password": "<密码>" }
```

登录成功后返回 `token`（7 天有效的 HMAC 会话令牌），后续 `/api/admin/*` 请求携带：

```http
Authorization: Bearer <token>
```

旧 `ADMIN_TOKEN` 仍保留兼容，仅用于脚本与应急管理；管理后台页面已改为邮箱密码登录。

## 1. 健康检查

```http
GET /api/health
```

返回：

```json
{ "ok": true, "service": "MOM-Cloud", "version": "0.11.15", "time": 1798430253828 }
```

## 2. 公告

- `GET /api/announcements`：已发布公告
- `GET /api/admin/announcements`：全部公告（含草稿）
- `POST /api/admin/announcements`：新建公告
- `PUT /api/admin/announcements/:id`：更新公告
- `DELETE /api/admin/announcements/:id`：删除公告

请求体：

```json
{ "title": "维护通知", "body": "今晚 02:00 升级", "published": true }
```

## 3. 刮削源与探测

### 公开读取

```http
GET /api/sources
```

返回每个源的 `source_id`、`name`、`status`、`detail`、`latency_ms`、`checked_at`、`enabled`、`category`、`kind`、`weight`、`probe_result`、`probe_http_status`、`probe_error`、`last_probed_at`。启用源统一返回 `status: "usable"`、`auto_gate: true`、`gate_mode: "auto_browser"`；需要浏览器过门的源额外返回 `gate_passed: true` 与 `probe_error: "自动过门可用"`。

### 管理配置

- `GET /api/admin/sources`：包含 `check_url` 的完整配置
- `POST /api/admin/sources/probe`：全部巡检；直连受阻自动切换 Browser Rendering 过门，传 `?render=0` 可关闭浏览器回退仅做直连探测
- `POST /api/admin/sources/:sourceId/probe`：单源探测；同样自动过门
- `POST /api/admin/sources/seed-urls`：回填默认探测地址；请求体 `{ "overwrite": true }` 时强制覆盖已有地址
- `PUT /api/admin/sources/:sourceId`：新增或更新
- `DELETE /api/admin/sources/:sourceId`：删除

`PUT` 请求体示例：

```json
{
  "name": "JavDB",
  "status": "usable",
  "detail": "实测可用",
  "latency_ms": 5750,
  "check_url": "https://javdb.com/",
  "enabled": true,
  "category": "jav",
  "kind": "scraper",
  "weight": 100
}
```

### 手动与定时探测

- `POST /api/admin/sources/:sourceId/probe`：探测单个源
- `POST /api/admin/sources/probe`：并发探测全部已启用且配置了 `check_url` 的源（并发 12，单源超时 7 秒）
- Worker Cron：`*/30 * * * *`，每 30 分钟自动探测一次

探测请求使用浏览器 UA；`javbus.com` 自动附带年龄确认 Cookie。HTTP 200–399 或接口根路径返回 400/404/405/406/410/422 视为 `ok`；401/403/429/451/503 或 `cf-mitigated: challenge` 视为 `blocked`；超时、5xx、网络错误视为 `error`。`jable` 直连命中挑战时会额外用 Cloudflare Browser Rendering 过门，过门成功则记为 `ok`（`probe_error` 标注 `browser-rendering 过门`）；`123av` 直连失败/被拦时同样回退 Browser Rendering。

探测只更新 `probe_result`、`probe_http_status`、`probe_error`、`latency_ms`、`last_probed_at`，不会覆盖人工维护的 `status`。

`probe_result` 取值：`untested`、`ok`、`blocked`、`error`、`skipped`。

## 4. 云端配置

- `GET /api/config`：全部配置，返回 `{ key: value }` 对象
- `PUT /api/admin/config/:key`：`{ "value": "8" }`
- `DELETE /api/admin/config/:key`

## 5. 通用元数据缓存

- `GET /api/metadata/:code?source=...`：读取单个番号缓存
- `GET /api/metadata?codes=SSIS-001,ABP-123&source=...`：批量读取（最多 50 个）
- `PUT /api/admin/metadata/:code`：写入单个缓存
- `POST /api/admin/metadata/bulk`：批量写入（最多 100 条）
- `DELETE /api/admin/metadata/:code?source=...`：删除缓存；不带 `source` 时删除该番号全部来源缓存

批量写入示例：

```json
{
  "default_ttl_seconds": 86400,
  "items": [
    { "code": "SSIS-001", "source_id": "javdb", "payload": { "title": "标题" } },
    { "code": "ABP-123", "source_id": "javbus", "payload": { "title": "标题" }, "ttl_seconds": 3600 }
  ]
}
```

## 6. JAV 元数据目录

### 公开读取

```http
GET /api/jav/works?q=SSIS&actress=&genre=&limit=20&offset=0
GET /api/jav/works/:code
GET /api/jav/actresses?q=&limit=30&offset=0
GET /api/jav/stats
```

### App 直连接口（v0.7.0 新增）

```http
GET /api/jav/relay?path=/zh-hans/
GET /api/jav/relay?path=/zh-hans/search-index.json
GET /api/jav/resolve/SSNI-941
GET /api/jav/resolve/SSNI-941?source=metadata
GET /api/jav/resolve/SSNI-941?source=javplaypro
GET /api/jav/resolve/SSNI-941?refresh=1
```

- `GET /api/jav/relay?path=...`：只中转 `https://javranking.cc/` 下的相对路径（必须以 `/` 开头，拒绝 `..`、反斜杠和外域）；返回上游的 HTML/JSON 字节，`search-index.json` 返回 `Cache-Control: no-store`，其他路径缓存 60 秒。供 MOM iOS 在 MOM-Cloud 模式下读取 JavRanking 首页、榜单、详情与搜索索引，不再在设备上执行 JavRanking 过门。
- `GET /api/jav/resolve/:code`：App 的 JAV 详情统一入口。先查 D1；没有记录时先只抓 `javranking` 主元数据。支持 `source=metadata`（只返回/补齐 JavRanking 元数据）与 `source=javplaypro|123av|javday|jable`（只抓取并等待该单个播放源），iOS 云模式先拿元数据再并行请求四个单源，因此 JavPlayPro 返回即可点播放，不会被 123AV 浏览器任务阻塞；不带 `source` 时保留旧的全源行为。15 秒内重复 `refresh=1` 会合并去重。
  - 成功返回：`{ "ok": true, "fetched": true/false, "playback_refreshed": true/false, "refresh_error"?: "...", "source_errors": [...], "item": { ...作品与 playback[] ... } }`
  - 无记录返回 HTTP 404：`{ "ok": false, "error": "JAV_NOT_FOUND" }`
  - `item.playback[]` 中 `source_id=javplaypro` 项含 `url/kind/container/quality/headers`；`source_id=123av` 项含 `url/quality/headers/playlist_url/streams[]`。播放地址为外站直链并带时效，过期可再请求 `refresh=1`。
  - JavRanking 详情的 `payload.magnets` 同时返回磁力与 ed2k 链接（来自页面 `#panel-magnets` 磁力资源区），`payload.magnet_tags` 返回每条链接旁的标签（如 `LTX 去码`、`无码`、`无码破解`）；旧缓存缺少 `magnet_tags` 时，下一次 `source=metadata` 会自动刷新一次。

### 管理写入

- `POST /api/admin/jav/works`：写入单个作品
- `POST /api/admin/jav/works/bulk`：批量写入，最多 200 条
- `POST /api/admin/jav/fetch`：在线抓取并入库，单次最多 10 个番号
- `DELETE /api/admin/jav/works/:code`
- `PUT /api/admin/jav/actresses/:name`：写入女优资料
- `DELETE /api/admin/jav/actresses/:name`

### JAV 自动同步队列

```http
GET    /api/admin/jav/queue?limit=50&status=pending
POST   /api/admin/jav/queue
POST   /api/admin/jav/queue/process
POST   /api/admin/jav/queue/retry-failed
DELETE /api/admin/jav/queue/:code
```

- `GET /api/admin/jav/queue`：返回 `stats`（pending/done/failed/total）与 `items`（最近队列项；可选 `status` 过滤）。
- `POST /api/admin/jav/queue`：请求体可传 `codes` 数组（最多 500 个）、`code` 单个番号，或 `{ "from_ltx": true, "limit": 100 }` 从 LTX 缓存导入番号；已存在的番号不会重复入队。
- `POST /api/admin/jav/queue/process`：立即处理一批，`limit` 1–10，默认 5；按 pending 优先处理，失败的番号最多自动重试 2 次。
- `POST /api/admin/jav/queue/retry-failed`：把所有 failed 项重置为 pending。
- `DELETE /api/admin/jav/queue/:code`：删除单个队列项。
- Worker Cron 每 30 分钟调用一次 `processJavQueue`，自动处理最多 5 个待同步番号；每个番号只抓取 JavRanking 元数据（展示信息、分类、封面、剧照、磁力），成功则写入 `jav_works` / `jav_work_sources` 并标记 done；JavRanking 未收录则标记 failed 并记录 `last_error`，最多自动重试 2 次。不抓取任何播放源，也不回退 DMM / JavBus / JavDB。播放线路由详情页按需解析。

返回示例（立即同步）：

```json
{
  "ok": true,
  "processed": 1,
  "succeeded": 1,
  "failed": 0,
  "items": [
    { "code": "SSIS-001", "ok": true, "source_id": "javranking", "cover_url": "https://example.com/cover.jpg", "error": "" }
  ],
  "stats": { "pending": 0, "done": 1, "failed": 0, "total": 1 }
}
```

### 在线抓取

```http
POST /api/admin/jav/fetch
```

请求体接受单个 `code` 或 `codes` 数组，并可选传 `sources` 数组指定来源，可选值共 5 个：`javranking`、`javplaypro`、`123av`、`javday`、`jable`（`dmm`、`javbus`、`javdb` 已从抓取入口移除）：

```json
{ "codes": ["SSIS-001"], "sources": ["javranking", "javplaypro", "123av"] }
```

- 不传 `sources`（自动模式）：
  - 元数据：只抓 `JavRanking`，它是唯一的展示信息、分类、封面、剧照、磁力来源，不回退其他站；
  - 播放地址：并行抓取 `JavPlayPro`、`123AV`、`JavDay`、`Jable` 四个独立播放源，保存到 `jav_work_sources` 并在作品接口的 `playback` 返回。
- 传 `sources`：按指定来源抓取并保存到 `jav_work_sources`；只有 `javranking` 可以写入主记录 `jav_works`，播放源命中不能顶替主元数据。
- 来源说明：
  - `javranking`：唯一元数据源（展示信息/分类/封面/剧照/磁力），流式扫描 22MB `search-index.json` 命中番号，再抓详情页 JSON-LD 补标题、演员、片商、日期、评分、时长、预告与封面；详情抓取失败仍保留索引元数据；
  - `javplaypro`：调用 `https://javplaypro.cc/api/v1/play/{小写番号}`，保存 `asset.url` 播放地址与 `video` 元数据；404/未收录视为未命中；
  - `123av`：Worker 直连失败时用 Cloudflare Browser Rendering 过门，优先直接渲染 `/cn/v/{小写番号}` 详情页（单次渲染），提取剧集、embed/stream 地址与 HLS 主播放列表地址；Browser Rendering 429 会按 `Retry-After`（最长 25 秒）自动重试一次；若 Worker 被 HLS 域名 WAF 拦截，则回落保存主播放列表 URL（`playlist_http_status=403`、`playlist_fallback`）；
  - `javday`、`jable`：独立播放源，只用于播放线路，不参与主元数据；`jable` 同样走 Browser Rendering 过门。
  - `dmm` / `javbus` / `javdb`：接口请求传入时会返回 `INVALID_SOURCES`，仅保留历史已入库作品的只读兼容。
- 成功结果返回封面 `cover_url`、`primary_source`、`playback`，JAV 作品接口还会返回 `sources` 数组，包含每个来源的 `source_id`、`title`、`cover_url`、`release_date`、`play_url`、`playback`、`updated_at`。
- `playback[]` 每项包含 `source_id`、`provider`、`url`、`play_url`、`quality`、`headers` 等；123AV 还包含 `playlist_url`、`embed_url`、`stream_endpoint`、`streams`。123AV 播放地址为外站签名地址，带时效，过期需重新抓取。

返回示例：

```json
{
  "ok": true,
  "requested": 1,
  "fetched": 1,
  "source_hits": 3,
  "failed": [],
  "source_errors": [],
  "items": [
    {
      "code": "SSIS-001",
      "title": "标题",
      "actresses": ["演员 A"],
      "genres": ["剧情"],
      "studio": "片商",
      "release_date": "2021-02-18",
      "cover_url": "https://example.com/cover.jpg",
      "stills": ["https://example.com/still-1.jpg"],
      "source_id": "javdb",
      "sources": [
        { "source_id": "javdb", "title": "标题", "cover_url": "https://example.com/javdb.jpg", "release_date": "2021-02-18", "updated_at": 1798430000000 },
        { "source_id": "javday", "title": "标题", "cover_url": "https://example.com/javday.jpg", "release_date": "2021-02-18", "updated_at": 1798430000000 },
        { "source_id": "jable", "title": "标题", "cover_url": "https://example.com/jable.jpg", "release_date": "", "updated_at": 1798430000000 }
      ],
      "payload": {},
      "created_at": 1798430000000,
      "updated_at": 1798430000000
    }
  ]
}
```

抓取失败的番号会出现在 `failed` 数组：`{ "code": "...", "error": "..." }`；指定多个来源时单个来源失败不阻断其他来源，失败详情在 `source_errors` 返回。

### 多来源存储

`0004_jav_multi_source.sql` 新增 `jav_work_sources` 表，主键为 `(code, source_id)`；`GET /api/jav/works`、`GET /api/jav/works/:code` 的每个作品会带 `sources` 摘要，主记录 `cover_url` 与多来源封面都可直接展示。

### 手工写入字段

作品字段：

```json
{
  "code": "SSIS-001",
  "title": "标题",
  "actresses": ["演员 A"],
  "genres": ["剧情"],
  "studio": "片商",
  "release_date": "2026-01-01",
  "cover_url": "https://example.com/cover.jpg",
  "stills": ["https://example.com/still-1.jpg"],
  "source_id": "javdb",
  "payload": {},
  "ttl_seconds": 86400
}
```

女优资料字段：

```json
{
  "name_ja": "演员日文名",
  "avatar_url": "https://example.com/avatar.jpg",
  "profile": { "birthday": "1995-01-01", "height": 160 }
}
```

## 7. LTX 目录

### 公开读取

```http
GET /api/ltx/items?q=&category=&actress=&since=&limit=20&offset=0
GET /api/ltx/items/:itemId
GET /api/ltx/items/:itemId?refresh=1
GET /api/ltx/codes?q=&limit=100&offset=0
GET /api/ltx/stats
```

`since` 是毫秒时间戳，用于增量拉取 `updated_at > since` 的上架条目。`q` 同时匹配 `title`、`code`、`item_id`、`actresses_json`、`tags_json` 与 `payload_json`（v0.7.0 起支持按女优名、标签、标题在整条 payload 内搜索）。

`GET /api/ltx/items/:itemId` 优先读 D1 缓存；缓存未命中时自动抓取 LTX 官网 `/movie/<番号>` 详情并缓存。带 `refresh=1` 强制回源刷新；回源失败但本地有旧缓存时返回旧数据并附带 `stale: true` 与 `fetch_error`。返回：

```json
{ "ok": true, "item": { "item_id": "SSNI-644", "code": "SSNI-644", "title": "标题" }, "fetched": true }
```

`GET /api/ltx/codes` 读取全量番号快照，返回：

```json
{
  "ok": true,
  "total_codes": 11854,
  "matched": 11854,
  "synced_at": 1798432927087,
  "limit": 100,
  "offset": 0,
  "items": [{ "code": "SSNI-644", "cached": true }]
}
```

`GET /api/ltx/stats` 除条目计数外，还返回 `catalog_codes` 与 `catalog_synced_at`。

### 公开站点同步

- `POST /api/admin/ltx/sync`
- `POST /api/admin/ltx/sync-public`（与 `sync` 等价）

请求体（均可选）：

```json
{ "fetch_details": true, "max_details": 3 }
```

同步过程：并行抓取 `https://ltxlib.dpdns.org/sitemap.xml` 与首页 `__LTX_INIT__`，保存全量番号快照到 `ltx_catalog_state`；首页 `firstPage.items` 解析后写入 `ltx_items`；`fetch_details` 开启时对尚未缓存的番号额外抓取最多 `max_details`（上限 20）条详情。sitemap 失败时会保留上一份全量番号快照，不会让统计骤降为零。

返回字段：`sitemap_codes`、`homepage_items`、`details_fetched`、`upserted`、`catalog_total`、`active_items`、`sitemap_ok`、`homepage_ok`、`run`。

Worker Cron 在每次巡检后还会每 6 小时执行一次 LTX 公开同步（在 `scheduled` 中按小时判断）。

### 管理写入

- `POST /api/admin/ltx/items/bulk`：批量写入 / 快照覆盖，最多 200 条
- `DELETE /api/admin/ltx/items/:itemId`
- `GET /api/admin/ltx/runs`：同步记录

请求体：

```json
{
  "replace": false,
  "message": "LTX 增量同步",
  "items": [
    {
      "item_id": "ltx-001",
      "code": "SSIS-001",
      "title": "标题",
      "category": "分类",
      "actresses": ["演员 A"],
      "tags": ["高清"],
      "cover_url": "https://example.com/cover.jpg",
      "detail_url": "https://example.com/item",
      "magnet": "magnet:?xt=urn:btih:...",
      "ed2k": "ed2k://...",
      "published_at": 1798430253000,
      "payload": {}
    }
  ]
}
```

当 `replace: true` 时，本次提交中未出现的旧条目会被标记为 `active = 0`（下架），并记录到 `ltx_sync_runs`。

## 8. 错误格式

```json
{ "ok": false, "error": "ERROR_CODE" }
```

常见错误：`UNAUTHORIZED`、`INVALID_JSON`、`INVALID_CODE`、`INVALID_ITEMS`、`INVALID_TTL_SECONDS`、`METADATA_NOT_FOUND`、`JAV_WORK_NOT_FOUND`、`LTX_ITEM_NOT_FOUND`、`SOURCE_NOT_FOUND`、`MISSING_CODES`、`TOO_MANY_CODES`、`LTX_SYNC_FAILED`、`LTX_SOURCE_UNREACHABLE`、`LTX_PAGE_WITHOUT_INIT`、`INVALID_PATH`。

## 12. v0.8.0 新增：封面代理与 LTX 实时目录/链接

### 12.1 封面缓存代理

```
GET /api/cover?url=<URL 编码后的外站封面地址>
```

- 仅允许白名单域名（`jdbstatic.com`、`static.javranking.cc`、`static.javplaypro.cc`、`icdn.123av.me`、`pics.dmm.co.jp`、`ltxlib.dpdns.org` 等本文档 `v0.7.0` 已列 JAV/LTX 来源域名），非白名单返回 403 `COVER_HOST_NOT_ALLOWED`
- 经 Cloudflare 边缘缓存 7 天，响应头包含 `Cache-Control: public, max-age=604800, immutable`、`x-mom-cover-cache: edge-proxy`、`Access-Control-Allow-Origin: *`
- LTX 列表/详情与 JAV 作品/来源序列化时，`cover_url`、`payload.cover`、`payload.shot` 等字段均为 `https://huzhongsha.ccwu.cc/api/cover?url=...`

### 12.2 公开 LTX 接口（App 使用）

- `GET /api/ltx/items?q=&category=&actress=&since=&limit=&offset=`：返回 `total`（D1 当前上架数）、`catalog_total`（目录状态中的有效番号数）、`sync_in_progress`；封面已被替换为代理 URL；请求自动触发 8 分钟节流的最新目录刷新（后台任务）
- `GET /api/ltx/items/:itemId`：读 D1 缓存；带 `?refresh=1` 用 Browser Rendering 重新过门查询并领取链接。缓存行缺少 `magnet` / `ed2k` 且资源元数据为空时，会自动补抓一次详情并调用 `POST /api/resources/claim`（兼容新版 `linkId/linkType/linkName` 单资源字段），结果写回 D1；导出账本 `ltx:export:ledger:v1` 已有链接会直接复用，不重复消耗领取额度。每日额度耗尽时优先返回 `LTX_DAILY_QUOTA_EXCEEDED`。返回 `item`、`fetched`、可选 `stale` / `fetch_error` / `link_claim_error` / `link_quota`
- `GET /api/ltx/stats`：新增 `links_ready_items`、`catalog_snapshot`、`sync_in_progress`、`sync_offset`、`sync_total`、`gate_configured`、`link_quota`、`last_run`
- `GET /api/ltx/codes`：返回当前有效目录番号（与上架条目对齐）

### 12.3 管理接口（需要 Bearer Token）

- `POST /api/admin/ltx/refresh-head`：Browser Rendering 拉取最新 100 条与实时 `total`，更新 `ltx_catalog_state`（`total`、`snapshot`、`synced_at`、`codes_json`）；返回 `{ total, remote_total, fetched_items, upserted, snapshot }`
- `POST /api/admin/ltx/sync-gated`：请求体 `{ "max_pages": 1-40, "restart": false }`；每页 100 条，最多 20 页/次（默认 20）；返回 `{ complete, total, offset, pages, upserted, deactivated, active_items, snapshot, message }`；完成后按 `last_seen_at` 下架未见条目并写 `ltx_sync_runs(mode="gated_sync")`
- `POST /api/admin/ltx/refresh`：等价于 `sync-gated`
- `POST /api/admin/ltx/links/claim`：请求体 `{ "codes": ["SSIS-001"], "limit": 5 }`，单次最长 50 条；逐条走 Browser Rendering 领取磁力/ed2k，遇到 `LTX_DAILY_QUOTA_EXCEEDED` 停止，返回每条 `changed/error/magnet/ed2k` 与当前 `quota`
- 所有 Browser Rendering 调用共享 20 秒启动节流（`LTX_BROWSER_RATE_LIMITED`）；Cloudflare Free 计划 Browser Rendering 每日 10 分钟额度，超限返回 `LTX_BROWSER_DAILY_LIMIT`
- 依赖 Worker Secret：`LTX_COOKIE`（至少包含 `ltx_pass`，过期后更新）；`wrangler.toml` 需保留 `[browser] binding = "BROWSER"`

### 12.4 定时任务

- Cron `*/10 * * * *`：每 10 分钟刷新 LTX 最新目录（首页 100 条 + 实时总数），每周触发一次全量对账（自动分块续跑，内容无变化条目不写库）；配置了 LTX 过门但未绑定 Browser 时回退旧公开目录同步
- 30 分钟巡检刮削源与 JAV 同步队列逻辑保持不变

### 12.5 写入额度与恢复

- 免费 D1 每日行写入额度耗尽时，所有写接口返回 HTTP 503 `{ "ok": false, "error": "D1_DAILY_WRITE_LIMIT" }`；读接口与封面边缘缓存继续正常
- `wrangler.toml` 的 `[vars] LTX_D1_PAUSE_UNTIL` 可设置一个 ISO 时间，在该时间之前跳过 LTX 自动刷新、全量对账和领取浏览器任务，避免额度恢复前反复启动浏览器；过期后自动恢复，无需手动删除
- 全量对账完成后 `app_config.ltx.sync.seen` 自动删除；`ltx_sync_runs` 记录本轮 `upserted`（去重后已见番号数）与 `deactivated`

## 13. v0.10.0 新增：LTX 全站导出与批量补链

### 13.1 导出统计

```
GET /api/ltx/export/meta
```

返回示例字段：`version`、`total_items`（全站目录数）、`linked_items`（含可用链接条目数）、`missing_link_items`、`both_links_items`、`magnet_ready_items`、`ed2k_ready_items`、`unique_links`、`actress_groups`、`paused_ledger_items`（KV 总账中待落 D1 的条目数）、`skipped_no_resources_items`、`d1_write_paused`、`link_quota`、`fill`（补链任务状态）、`endpoints`、`notes`。

### 13.2 导出接口

```
GET /api/ltx/export?format=txt&scope=ready
GET /api/ltx/export?format=txt&scope=all
GET /api/ltx/export?format=json&scope=all&limit=100&offset=0
```

- `format`：`txt`（默认）或 `json`
- `scope`：`ready`（默认，仅含链接条目）或 `all`（全站目录；TXT 中未领取条目显示“（暂无链接，待云端领取）”）
- 过滤参数：`q`、`actress`、`category`、`since`（与 `/api/ltx/items` 一致）
- `format=json` 分页：`limit` 1–500（默认 100），`offset` ≥ 0；返回 `total`（过滤后总数）、`items[]`（含 `itemId`/`code`/`title`/`actress`/`release_date`/`magnet`/`ed2k`/`links[]`/`links_ready`/`resource_count`/`cover_url`）、`stats`
- TXT 默认作为附件下载（`Content-Disposition: attachment`），加 `download=0` 或 `inline=1` 改为页面内文本
- 响应头：`x-ltx-export-total`、`x-ltx-export-linked`、`x-ltx-export-unique-links`、`x-ltx-export-actress-groups`

### 13.3 管理接口（需要 Bearer Token）

- `POST /api/admin/ltx/export/fill`：请求体 `{ "limit": 1-40, "codes": ["SSIS-001"] }`；`limit` 默认 10、最大 40。不传 `codes` 时自动优先选择 `resource_meta_json` 非空且尚无链接的条目，再按发布时间倒序选批；单次浏览器会话合并 query 与一次 claim，claim 返回 400/413/422 且资源数超过 20 时自动按 20 个资源分块重试。返回 `{ ok, processed, claimed, no_resources, failed, batch_error, quota, results[], fill, d1_write_paused }`
- `POST /api/admin/ltx/export/autofill`：请求体 `{ "enabled": true|false, "batch": 1-40 }`；持久化到 KV `ltx:export:fill:v1`；默认 `enabled=false`；开启后 Cron 每 10 分钟最多跑一批（D1 写暂停期间跳过）；每批消耗 Browser Rendering 额度及站点每日 60 条领链配额
- 补链限流与边界：Browser Rendering 调用共享 20 秒启动节流，触发时返回 `LTX_BROWSER_RATE_LIMITED`；站点配额不足返回 `LTX_DAILY_QUOTA_EXCEEDED` 并保留已有链接；已有可播放链接的条目在 claim 返回空时保持 `claimed`
- 存储：`ltx:export:ledger:v1`（已领取链接总账）、`ltx:export:skip:v1`（无资源跳过表，7 天）、`ltx:export:fill:v1`（补链状态与 autofill 配置）；KV 跨节点最终一致，写入后最长约 60 秒在其他节点可见


## 14. v0.10.1 新增：LTX 实时目录覆盖层与导出统计修正

### 14.1 实时目录字段

- `GET /api/ltx/items`：默认分页/筛选/搜索均合并 KV 实时覆盖层中的新增番号；返回 `total`（合并后条数）、`catalog_total`、`catalog_live_total`、`catalog_live_fetched_at`、`catalog_overlay_items`
- `GET /api/ltx/stats`：`catalog_codes` / `catalog_total` 取实时源站 `total` 与 D1 总数较大值；新增 `catalog_d1_total`、`catalog_live_total`、`catalog_live_fetched_at`、`catalog_live_items`、`catalog_live_snapshot`、`catalog_d1_paused`
- `GET /api/ltx/codes`：`total_codes` 合并 D1 在库番号与实时覆盖层，新增 `catalog_live_total`、`catalog_live_fetched_at`
- `GET /api/ltx/items/:itemId`：D1 未命中时回退 KV 实时覆盖层条目
- `GET /api/ltx/export/meta`：`total_items` 采用实时目录总数，新增 `d1_items`、`catalog_live_total`、`catalog_live_fetched_at`、`catalog_live_items`、`catalog_d1_paused`
- `GET /api/ltx/export?format=txt|json&scope=all`：导出合并实时覆盖层新增番号，分页 `total`、`next_offset` 与合并后列表一致
- `POST /api/admin/ltx/refresh-head`：在 D1 写暂停期间也会刷新 KV 实时头部并返回 `remote_total`、`fetched_items`、`live_items`、`d1_write_paused`；D1 可写时只插入新增番号、合并 `codes_json` 并清空覆盖层
- 调度：KV 实时头部默认 3 分钟节流（`LTX_LIVE_HEAD_REFRESH_MS`），由 `/api/ltx/items`、`/api/ltx/stats`、`/api/ltx/export/meta` 的后台刷新与 Cron 每 10 分钟共同触发；D1 写暂停不再阻断实时头部刷新
- 说明：`/api/resources/claim` 的每日 60 部上限由源站服务端控制（访客 `tier=0`），云端仅按源站返回额度补链；`/api/items/query` 不返回真实链接，无法通过一次 query 导出全站链接


## 15. v0.11.x 新增：JAV 四源播放与云端 HLS 引擎

### 15.1 JAV 主元数据与播放源

- `GET /api/jav/resolve/:code` / `GET /api/jav/works/:code` 返回的 `item.playback[]` 中，`source_id=sources` 统一提供 `javplaypro`、`javday`、`jable`、`123av` 四个播放源；作品标题、演员、分类、片商、发行日、封面、剧照始终以 `javranking` 为 `source_id` / `primary_source`，其余来源只提供播放数据。
- JavPlayPro / JavDay / Jable 的播放地址（含多清晰度 `streams[]`）由云端改写为 `/api/jav/hls/<token>/<sig>/index.m3u8` 云播地址，`cloud_hls=true`，客户端无需代理即可播放。
- 123AV 的媒体域名会拦截 Cloudflare Worker 出口（HTTP 403 挑战），因此 `123av` 的 `playback[]` 返回原始 HLS 地址、`cloud_hls=false`、`cloud_direct=true` 以及请求头 `headers`（Referer / Origin / User-Agent）；iOS 端由本地 `JavPlaybackGateway` 带请求头回源并改写假扩展名分片（TS），无需外部代理。
- `POST /api/admin/jav/fetch`：只抓取播放源且该番号已有 JavRanking 主行时，仍会返回 `fetched=1` 与合并后的完整 `items`（修复此前 `fetched=0` / `items` 为空）。

### 15.2 云端 HLS 接口与缓存

- `GET/HEAD /api/jav/hls/:token/:sig/index.m3u8`：拉取上游播放列表，解包 PNG/JPEG 容器、跟随单线路 master playlist、改写所有分片/密钥/嵌套播放列表为云端短链；支持 JavDay 广告段过滤。
- `GET/HEAD /api/jav/hls/s/:sid/f/:encoded`、`GET/HEAD /api/jav/hls/s/:sid/x/:encoded`：短链分片代理，支持 `Range` / `206` / `HEAD`，返回嗅探后的 `video/mp2t` 或 `video/mp4` 内容类型。
- 播放列表边缘缓存：`MOM_CLOUD_EDGE_CACHE_BASE/pl/<hash>`，TTL 180 秒，响应头 `x-mom-hls-cache: HIT|MISS`（边缘缓存按 Cloudflare colo 生效，跨 colo 仍会 MISS 并回源）。
- 分片边缘缓存：`MOM_CLOUD_EDGE_CACHE_BASE/seg/<hash>`，TTL 7 天；首分片预取按顺序执行（先首段，完成后后台取第二段），避免并行大分片抢带宽；客户端与预取共享在途请求表 `hlsInflightSegments`，同一分片只回源一次。
- 分片响应头同样带 `x-mom-hls-cache: HIT|MISS`，便于客户端与巡检确认秒播是否命中缓存。

### 15.3 约束与已知限制

- Cloudflare Worker 出口访问 `freeboldspirit.site` 等 123AV 媒体域名始终被 Cloudflare 人机挑战拦截（HTTP 403 HTML），与请求头/UA/Referer 无关，云端无法代理 123AV 播放列表与分片。
- D1 免费日写入限额触发期间，JAV 云快照与 HLS 会话通过 KV 兜底；D1 恢复后可正常写回。


## 16. v0.12.0 新增：P0 / P1 能力上云

- `GET /api/flash/random?client=<id>&limit=20`：快闪云端随机池，返回 `items`、`total`、`remaining`、`exhausted`、`reset`；按客户端 ID 在 KV 记录已展示内容去重，1~10 页池化后随机洗牌。
- `GET|HEAD /api/peach/fetch?url=<encoded>&fresh=1`：Peach 云端抓取；直连遇 Cloudflare 挑战或 520~530 时回退 Browser Rendering，结果 KV 缓存 300 秒；失败返回 `PEACH_BROWSER_BUSY` / `PEACH_BROWSER_FAILED`。
- `GET /api/hub/catalog`、`GET /api/hub/package?path=...`、`GET /api/hub/search?q=...`：请求头 `X-MOM-Hub-Key` 或 `?key=` 传入 Hub 访问密钥；云端登录 Hub 源广场、代理目录/订阅包/搜索并申请下载 ticket。
- `GET /api/box/source?url=<encoded>`：代理下载并缓存 BOX 内容源 JSON，校验 JSON 有效性。
- `POST /api/relay`：请求头 `X-MOM-Relay-Key: mom-cloud-relay-v1`，JSON `{ "url": "...", "method": "GET|POST", "headers": {...}, "body": "..."} `，仅允许 http/https，返回 `{ status, headers, body, base64 }`，GET 结果缓存 300 秒。
- `GET /api/buygua/page?path=/`：买瓜多候选域名容灾抓取，返回 `{ ok, html, home, final_url, cached }`。
- `GET /api/one/config`：代理 ONE 远端配置原始 JSON；上游源失效时 iOS 回退本地缓存与内置默认配置。
- `GET /api/image?url=<encoded>&w=900&fmt=webp&q=80&raw=0&referer=<encoded>`：图片云端代理，输出 image/webp（或按 `fmt` 输出 jpeg/png），`raw=1` 透传非 HTML/JSON 的原始二进制（加密图片）；支持多组公共 Referer 重试与 Cache API 7 天缓存。
- `GET /api/remote-config`：读取远程配置 `{ version, cloud_features, modules, limits, ui }`；`PUT /api/admin/remote-config`（管理员 Bearer Token）写入同结构配置，D1 `app_config` 表 key `remote.config.v1` 持久化。

## v0.12.2 LTX 封面与详情秒开

- `GET /api/ltx/items/:itemId?fast=1`：不阻塞等待浏览器领取，立即返回缓存条目；缺链接时附带 `link_pending: true` 并在后台领取，随后轮询该接口即可看到 `links_ready: true`。带 `refresh=1` 时仍为同步刷新。
- `GET /api/cover?url=...&v=2[&fallback=...]`：`v=2` 使用新边缘缓存键；DMM `NOW PRINTING` 占位图会按 `1` / `118` 内容 ID 前缀重试候选封面，全部失败时可回退到 `fallback` 提供的剧照地址。
- 定时补链 `crons = ["* * * * *"]`，`POST /api/admin/ltx/export/autofill` 默认开启、每批 40 条；`POST /api/admin/ltx/export/fill` 可手动触发一批。

## v0.12.1 LTX 账号池

- `POST /api/admin/ltx/accounts/sync`：管理员批量同步账号（body `{accounts:[{id?,seq,email,user_id?,cookieHeader,quota?}]}`，每批最多 200 个；只保存 `ltx_pass`/`ltx_u`，自动剔除 `cf_clearance`/`ltx_crypto`，不保存密码）。返回 `synced`、`skipped`、`summary`。
- `GET /api/admin/ltx/accounts?limit=50&offset=0&status=active`：返回脱敏账号列表（不含 Cookie）与账号池汇总（`accounts_total`、`accounts_usable`、`accounts_exhausted`、`accounts_expired`、`remaining`、`limit`）。
- `POST /api/admin/ltx/accounts/reset`：重置账号额度/状态，body 可选 `{ids:[...]}`；不传则重置全部账号。
- `POST /api/admin/ltx/accounts/state`：手动调整账号，body `{id, status?, enabled?, reset_quota?, clear_cooldown?}`。
- 自动标记状态：`active` 可用、`exhausted` 每日额度耗尽（`quota_reset_at` 到期自动恢复）、`rate_limited` 429 限流（默认 60 秒冷却）、`expired` Cookie/会话失效（401/403）、`invalid`/`disabled` 手动停用。
- 所有 LTX 领取/详情/目录过门请求自动选 `last_used_at` 最久未用的可用账号；遇到额度耗尽、限流或会话失效会自动标记录并换下一个账号重试，额度返回值改为账号池汇总。
