# MOM-Cloud

MOM 的独立云端后台，部署在 Cloudflare 上。MOM iOS 原生工程源码保持不动，云端能力通过独立 API 扩展。

- 前端：React 19 + TypeScript + Vite + Tailwind CSS + Zustand
- 后端：Hono + Cloudflare Worker
- 数据库：Cloudflare D1
- 部署形态：一个 Worker 同时托管 Web 管理页和 `/api/*` 接口，Cron 每 15 分钟运行并每 30 分钟自动探测刮削源（直连受阻自动切换 Browser Rendering 过门），同时刷新 LTX 最新目录、每周全量对账（未配置 LTX 过门时按 6 小时公开目录同步）

## 线上地址

- 管理页与 API 同源：https://huzhongsha.ccwu.cc（自定义域名，国内网络可直连）
- 备用默认地址：https://mom-cloud.1802230779.workers.dev（国内部分网络可能需要代理）
- 健康检查：https://huzhongsha.ccwu.cc/api/health
- Worker 名称：`mom-cloud`
- D1 数据库：`mom-cloud`，ID `1b1056e2-9925-4278-8ab0-295d99e20a73`
- 管理后台登录：使用管理员邮箱 + 密码登录（Worker Secrets：`ADMIN_EMAIL`、`ADMIN_PASSWORD_HASH`、`ADMIN_SESSION_SECRET`），登录后会话 7 天有效；旧 `ADMIN_TOKEN`（`.secrets/admin-token.txt`）仅保留脚本与应急兼容
- 接口文档：见 `docs/API.md`

## 2027-01-02 全项目正确性修复

- 概览和 LTX 目录按接口分别接收成功/失败结果：读取失败保留上次成功数据，真实零值和空列表仍正常显示。
- LTX 高分推荐增加登录态与加载序号归属，旧加载、旧同步和旧链接刷新不得覆盖新账号内容。
- 123AV 搜索跳过单个畸形编码链接，继续处理后续有效卡片。
- 新增 5 项真实 React 组件回归与 2 项生产源码解析回归；统一执行 `npm test`，生产构建执行 `npm run build`。
- 构建/测试工具链升级为 Vite 8 / Vitest 5 / jsdom 31；`localtunnel` 仅保留为开发依赖。完整合同、审计边界和剩余开发工具告警见 `REGRESSIONS.md`。
- 本轮源码修复不自动代表 Cloudflare 生产已部署，实际部署状态以当次交付报告为准。

## 最新能力（v0.12.3：LTX 高分推荐补齐）

- `0011_ltx_highlights.sql` 迁移已应用；`ltx_highlights` 已回填 979 条高分推荐，全部 `active` 且带可用下载链接（966 条磁力、915 条 ed2k），`/api/ltx/highlights` 分页总数为 979。
- 后台删除已过期的应急只读/暂停开关，Cron 恢复运行并改为每 15 分钟一次，保留 0/15/30 分巡检与高分推荐同步，降低免费 D1 日读消耗。

## 最新能力（v0.12.2：LTX 封面修复与详情秒开）

- LTX 封面代理 `/api/cover` 升级到 `cover-v2` 缓存键：自动识别 DMM `NOW PRINTING` 占位图并按候选内容 ID 探测真实封面；仍无图时优先回退条目剧照（`fallback`），列表封面链接附带 `v=2` 绕过旧缓存。
- LTX 详情支持 `fast=1` 秒开：有缓存链接立即返回；缺链接时云端立即返回元数据并在后台启动领取任务，响应带 `link_pending=true`，客户端轮询同一详情接口自动拿到磁力 / ed2k。
- 导出补链任务默认开启并改为每分钟 Cron 自动补一批（最多 40 条，优先最新条目），同时回刷条目元数据与剧照；后台任务礼让用户详情请求。

## 最新能力（v0.12.1：LTX 账号池自动轮换）

- **账号池同步**：D1 新增 `ltx_accounts` 表，保存账号邮箱、`ltx_pass`/`ltx_u` 与每日额度状态（不保存密码和 `cf_clearance`）。管理员可用 `POST /api/admin/ltx/accounts/sync` 分批同步（每批最多 200 个），本地脚本：`python3 tools/sync_ltx_accounts.py --input account_pool.json --token-file .secrets/admin-token.txt`。
- **自动轮换**：每次领取/详情/目录过门请求按 `last_used_at` 最久未用优先选账号，710 个账号合计每日 85,200 次领取额度，单账号耗尽自动换下一个，不再因为单个账号 120 次额度弹 `LTX_DAILY_QUOTA_EXCEEDED`。
- **自动标记**：领取额度耗尽记为 `exhausted`（次日重置自动恢复 `active`）、Cookie 过期或 401/403 记为 `expired`、429 限流记为 `rate_limited`（60 秒冷却后恢复），其他账号继续工作；`quota` 返回账号池汇总剩余额度及可用/耗尽/过期账号数。
- **管理接口**：`GET /api/admin/ltx/accounts` 查看脱敏账号列表和汇总（可按 `status` 筛选）；`POST /api/admin/ltx/accounts/reset` 重置额度/状态（可传 `ids`）；`POST /api/admin/ltx/accounts/state` 手动启用、禁用或改状态。
- **上线实测**：710 个账号同步成功，汇总剩余 85,200；真实领取 START-586、STCV-576、MXBD-068、MXBD-092 成功并自动轮换到不同账号；注入失效账号自动标 `expired` 并切到下一个账号完成领取；模拟额度耗尽账号被跳过且不计入可用数。

## 最新能力（v0.12.0：P0/P1 能力上云）

- **快闪云端随机源**：`GET /api/flash/random` 维护云端 1~10 页随机池，过滤短时长与动漫标签，按客户端 ID 记录已展示内容去重；源站拒绝机房出口时快速失败，由 iOS 本机直连兜底。
- **Peach 全站抓取与自动过门**：`GET/HEAD /api/peach/fetch` 支持直连抓取、KV 缓存、Cloudflare 挑战时自动回退 Browser Rendering；云端失败时 iOS 回退本机抓取。
- **Hub / BOX**：`/api/hub/catalog`、`/api/hub/package`、`/api/hub/search` 代理目录、订阅包、搜索与门票下载；`/api/box/source` 下载并缓存 BOX 内容源。
- **ONE / 黄果 / 买瓜**：`/api/relay` 通用 POST 中转；`/api/one/config` 远端配置；`/api/buygua/page` 多候选域名容灾页面。
- **图片处理代理**：`/api/image` 支持公共 Referer、尺寸/格式/质量参数、加密原始数据透传与边缘缓存。
- **远程配置与功能开关**：`/api/remote-config` 读取、`/api/admin/remote-config` 管理员写入，D1 `app_config` 表持久化，iOS 启动与设置页刷新并落 UserDefaults。

## 当前能力（v0.11.15）

### v0.11.15 修正（JAV 元数据单源 JavRanking）

- **自动同步队列只抓 JavRanking**：取消 DMM、JavBus、JavDB 的元数据回退；JavRanking 未收录即记为 `javranking: not found`，最多自动重试 2 次。
- **主元数据唯一**：`jav_works` 主行只允许由 JavRanking 写入；JavPlayPro、123AV、JavDay、Jable 仅作为独立播放源保存到 `jav_work_sources`，不能顶替主元数据。
- **后台配置收紧**：手动抓取来源仅保留 `javranking`（唯一元数据）与 `javplaypro`、`123av`、`javday`、`jable`（独立播放源），移除 DMM、JavBus、JavDB 选项与接口入口。

### v0.11.14 新增能力（JAV 剧照折叠 / 自动同步队列元数据化）

- **JAV 剧照折叠**：Cloud 后台 JAV 元数据卡片的剧照默认显示前 4 张，超过 4 张提供「展开全部 / 收起」按钮，展开后网格展示全部剧照。
- **自动同步队列优化**：队列改为只同步元数据（v0.11.15 起仅同步 JavRanking），播放线路仍在详情页按需解析；避免批量抓取多个播放源触发 Worker 单次子请求上限，历史 `Too many subrequests` 失败项会自动重排为待同步。

### v0.11.13 新增能力（刮削源全自动过门 / 状态统一可用）

- **自动过门**：定时任务、后台单个探测、全部巡检在直连遇到 Cloudflare 挑战、403、429、451、503 或网络错误时，自动调用 Cloudflare Browser Rendering 完成过门，不再依赖人工点击；已过门源保持自动过门可用，避免重复消耗渲染额度。
- **状态统一**：所有启用刮削源在 API 与管理后台统一返回 `status: "usable"`，并附带 `auto_gate: true`、`gate_mode: "auto_browser"`；需要浏览器过门的源保留 `gate_passed: true`，页面同时显示「可用」「自动过门」标记。
- **运行链路自动过门**：JAV 元数据/播放源抓取统一对 451 与挑战页触发 Browser Rendering 回退，JavBus、JavRanking、JavDB、JavDay、Jable、123AV 均采用同一条自动过门链路。

### v0.11.12 新增能力（JavRanking 剧照与评论 / 邮箱密码登录 / 刮削源清理）

- **JavRanking 剧照与源站评论**：详情页抓取 `preview-gallery` 剧照与 `static-reviews-json` 全量评论，写入作品 `stills` / `reviews`；旧缓存缺少 `stills_checked` 或 `reviews_checked` 时自动补抓。
- **管理后台登录**：邮箱 + 密码登录替代顶部管理 Token 输入，登录接口 `POST /api/admin/auth/login` 签发 7 天 HMAC 会话；旧 `ADMIN_TOKEN` 保留兼容。
- **刮削源清理**：移除源站不可用的 5 个源（javlibrary / missav / r18dev / kmib / fc2club），并将 `javplaypro` 从刮削源列表移除（仅保留为 JavRanking 播放源）；剩余 31 个源全部探测可用（22 直连可用 + 9 浏览器过门可用）。
- **JAV 管理卡片**：封面按原图比例自适应展示；磁力/ed2k 默认只显示 2 条，超过 2 条提供展开/收起；新增剧照与 JavRanking 源站评论展示；概览明确标注“JAV 已缓存作品”。

### v0.11.9 新增能力（磁力标签 / LTX 链接自愈 / JAV 详情提速）

- **JavRanking 磁力与标签**：`payload.magnets` 同时保留 magnet 与 ed2k，`payload.magnet_tags` 保留「LTX 去码」「无码」「无码破解」等资源标签；iOS 115 云播默认优先 LTX 标签链接，其次无码 / 无码破解。
- **LTX 详情自动补链**：兼容上游新版单资源字段（`linkId/linkType/linkName/linkPending/hasLink`），旧缓存进入详情时自动补抓并领取；导出账本已有链接直接复用、不扣领取额度；额度耗尽优先返回 `LTX_DAILY_QUOTA_EXCEEDED`。
- **JAV 详情不再等全部线路**：`/api/jav/resolve/:code?source=metadata` 只返回 JavRanking 主元数据，`?source=javplaypro|123av|javday|jable` 各自只等待单个播放源；iOS 云模式先拿元数据再并行请求四源，JavPlayPro 通常 2 秒左右返回即可点播放，123AV / Jable 慢任务在后台继续补齐。

### v0.11.7 新增能力（JAV 四源与云端 HLS）

### v0.11.7 新增能力（JAV 四源与云端 HLS）

- **JAV 四源播放**：`javranking` 为唯一主元数据（标题、演员、分类、片商、发行日、封面、剧照），`javplaypro` / `javday` / `jable` / `123av` 全部作为播放源挂在同一作品下；iOS 云模式四条线路均由云端解析，不再回退本机过门。
- **云端 HLS 分片引擎**：JavPlayPro / JavDay / Jable 返回云端签名播放列表与分片地址，支持单线路 master 跟随、PNG/JPEG 容器解包、假扩展名分片嗅探、JavDay 广告过滤、`Range/206/HEAD`、首段顺序预取与在途分片合并。
- **播放列表与分片边缘缓存**：播放列表缓存 180 秒、分片缓存 7 天，响应头 `x-mom-hls-cache` 标记命中；缓存按 Cloudflare colo 生效。
- **123AV 混合播放**：Cloudflare Worker 出口被 123AV 媒体域名 Cloudflare 挑战拦截（403），云端改为下发原始 HLS 地址与 `headers`（Referer/Origin/User-Agent），由 iOS 本地 HLS 网关带请求头回源并改写假扩展名分片，客户端无需代理。
- **管理抓取返回修正**：`POST /api/admin/jav/fetch` 在已有主行时只抓播放源也会正确返回 `fetched=1` 与完整 `items`；JavRanking 分类补全并加入作品响应；D1 写限额期间使用 KV 快照兜底。

## 当前能力（v0.10.1）

### 基础能力

- 公告管理：公开读取已发布公告，管理员增删改
- 云端配置：key-value 配置读写
- 刮削源状态：37 个刮削源实测状态保存在 D1，支持分类、类型、权重、启停、探测地址
- 通用元数据缓存：单条/批量读写、批量查询、TTL 与删除
- JAV 元数据目录：作品/女优资料检索、单条与批量写入
- LTX 目录：条目检索、增量查询、批量导入、快照下架、同步记录

### v0.3.0 新增能力

- **34 个刮削源真实探测**
  - 新增迁移 `0003_cloud_capabilities.sql`，为全部 34 个源回填真实 `check_url`
  - 新增 `POST /api/admin/sources/seed-urls`，可一键回填/覆盖默认探测地址
  - 探测使用浏览器 UA，`javbus.com` 自动带年龄确认 Cookie；并发 12、单源超时 7 秒
  - 接口根路径返回 400/404/405 等状态码也判定为 `ok`（主机和 TLS 已正常响应）
  - 探测结果分为 `ok`、`blocked`（401/403/429/451/503 或 Cloudflare challenge）、`error`
  - Worker Cron 每 30 分钟自动巡检一次
- **LTX 公开目录同步与按需详情缓存**
  - `POST /api/admin/ltx/sync` / `sync-public`：并行抓取 LTX 公开站点 `sitemap.xml` 与首页 `__LTX_INIT__`
  - 全量番号快照保存到新表 `ltx_catalog_state`，`GET /api/ltx/codes` 支持分页和关键词过滤
  - 首页 `firstPage.items` 直接入库；`fetch_details` 可额外抓取最多 20 条详情
  - `GET /api/ltx/items/:itemId` 未命中时自动从 `/movie/<番号>` 抓详情并缓存；`?refresh=1` 强制刷新；回源失败保留旧缓存并返回 `stale`
  - 站点 `genres` 映射缺少的 `cX=NN` 内部键不再作为分类或标签入库
  - Cron 按 6 小时间隔自动同步 LTX 公开目录
- **JAV 在线抓取入库**
  - 新增 `POST /api/admin/jav/fetch`，单次最多 10 个番号
  - 优先 DMM 官方 GraphQL（`api.video.dmm.co.jp/graphql`），未命中时回退 JavBus（带年龄 Cookie）
  - 抓取的标题、演员、分类、片商、发行日期、封面、剧照与扩展 payload 直接写入 `jav_works`
  - 单个番号失败不阻断同批其他番号，失败原因在 `failed` 中返回
- **管理页新增操作入口**
  - 刮削源页签：回填探测地址、全部巡检、单源探测
  - JAV 元数据页签：在线抓取 JAV 元数据
  - LTX 目录页签：云端同步 LTX、按番号读取/刷新详情、全量番号统计卡

### v0.4.0 新增能力

- **JAV 在线抓取新增 JavDB、JavDay、Jable 三个来源**
  - `POST /api/admin/jav/fetch` 新增可选 `sources` 数组；不传保持自动回退：DMM → JavBus → JavDB → JavDay → Jable
  - JavDB：搜索页按番号匹配详情，抓取标题、演员、分类、片商、日期、封面与剧照
  - JavDay：搜索页匹配卡片，详情页读取 JSON-LD `VideoObject`，补齐标题、封面、年份与描述
  - Jable：Worker 直连被挑战时调用 Cloudflare Browser Rendering 过门，从搜索卡片抓取标题与封面；连续调用可能触发渲染限流，建议逐个抓取
  - 新增 `jav_work_sources` 表保存同一番号的多来源结果与各自封面；作品接口新增 `sources` 数组，管理页展示主封面和多来源封面缩略图
  - 迁移 `0004_jav_multi_source.sql` 把 JavDay 加入刮削源巡检矩阵（35 个源）
  - Jable 源巡检在直连命中挑战时同样走 Browser Rendering 过门
  - 部署前需设置 Worker Secret：`CF_ACCOUNT_ID`、`CF_EMAIL`、`CF_API_KEY`（仅供云端 Browser Rendering 过门使用）

### v0.10.1 新增能力

- **LTX 实时目录与 D1 写暂停解耦**
  - 新增 Workers KV 实时头部快照 `ltx:live:head:v2`：每次抓取先按源站 `added` 倒序拿到最新条目，与上次未落库的覆盖层合并，并剔除 D1 已存在番号，只把真正新增的番号放入覆盖层
  - `GET /api/ltx/items` 默认分页、搜索、女优/分类/时间筛选均会先返回实时覆盖层的新番号，再拼 D1 稳定目录；`total` 为两边合并后的实际条数（已与源站 `total` 对齐）
  - `GET /api/ltx/stats` 新增 `catalog_live_total`、`catalog_live_fetched_at`、`catalog_live_items`、`catalog_d1_paused`；`catalog_codes` / `catalog_total` 取实时总数与 D1 总数中的较大值
  - `GET /api/ltx/codes` 合并 D1 在库番号与实时覆盖层；`GET /api/ltx/items/:itemId` 未命中 D1 时自动回退实时覆盖层
  - `GET /api/ltx/export/meta` 返回实时 `total_items`、`d1_items`、`catalog_live_total`、`catalog_live_items` 与 `catalog_d1_paused`；TXT/JSON `scope=all` 导出自动合并实时覆盖层新条目（分页偏移与总数一致）
  - D1 写暂停期间（`LTX_D1_PAUSE_UNTIL` 生效中）仍可每 3 分钟刷新 KV 实时头部；D1 恢复写入后，头部刷新只把新增番号批量插入 D1、更新 `codes_json` 并清空覆盖层，避免重复计数
  - 公开说明：源站 `/api/items/query` 只返回资源元数据、不返回真实链接；真实磁力/ed2k 只能走 `/api/resources/claim`，站点对访客会话有服务端每日领取上限（实测 `limit=60`、`tier=0`，超限返回 429 `dailyQuotaExceeded`），云端部署不能改变该上限；MOM iOS 旧导出代码同样只调用 query，因此不能凭“直接部署爬虫”一次导出全站真实链接
  - 清理 v0.10.0 调查期的临时管理探针 `/api/admin/ltx/__probe_js`，恢复非 JSON 响应只截断 200 字符；源码版本号统一为 `0.10.1`

### v0.10.0 新增能力

- **LTX 全站导出接口（含 TXT 与 JSON 分页）**
  - 新增 `GET /api/ltx/export/meta`：一次返回全站统计（目录总数、已领取链接条目数、缺链条目数、唯一链接数、女优分类数、配额、补链任务状态、D1 写暂停状态与暂停期总账条目数）
  - 新增 `GET /api/ltx/export?format=txt`：按「女优名 → 番号 → 磁力 / ed2k」导出 TXT，支持 `scope=ready`（默认，仅已领取链接条目）与 `scope=all`（全站目录，未领取条目显示“暂无链接，待云端领取”），支持 `q` / `actress` / `category` / `since` 过滤
  - 新增 `GET /api/ltx/export?format=json&scope=all|ready&limit=1..500&offset=0`：分页 JSON 导出，返回 `total`、`items[]`（含 `links`、`links_ready`、`magnet`、`ed2k`、`resource_count`）与 `stats`
  - 导出响应头 `x-ltx-export-total` / `x-ltx-export-linked` / `x-ltx-export-unique-links` / `x-ltx-export-actress-groups`；TXT 默认 `Content-Disposition: attachment`，传 `inline=1` 可改为页面内查看
- **云端批量补链（服务端领取磁力 / ed2k）**
  - 新增 `POST /api/admin/ltx/export/fill`：请求体 `{ "limit": 1-40, "codes": ["SSIS-001"] }`（`limit` 默认 10、最大 40；不传 `codes` 时自动选批，优先处理已探测到资源元数据的缺链条目）
  - 一次 Browser Rendering 会话内批量查询指定番号并合并调用一次 `POST /api/resources/claim`；返回 `processed` / `claimed` / `no_resources` / `failed` / `results[]` / `quota` / `fill`
  - 领取到的链接写回 D1；D1 写额度暂停期间自动改写入 Workers KV 总账 `ltx:export:ledger:v1` 与单条覆盖 `ltx:link:{番号}`，并在 `/api/ltx/export` 中合并导出；无资源的番号记录 7 天跳过表 `ltx:export:skip:v1`，避免反复空跑
  - 新增 `POST /api/admin/ltx/export/autofill`：请求体 `{ "enabled": true|false, "batch": 1-40 }`，持久化自动补链开关；默认关闭，开启后 Cron 每 10 分钟最多跑一批（消耗 Browser Rendering 额度与站点每 60 条的领链配额）
- **D1 写额度耗尽期间仍可使用**
  - 补链与导出合并 KV 总账；不同边缘节点间 KV 最长约 60 秒传播延迟，补链后立即在另一节点读取可能短暂看到旧统计

### v0.9.0 新增能力

- **D1 写额度耗尽期间 LTX 磁力 / ed2k 仍可用**
  - 根因：`LTX_D1_PAUSE_UNTIL` 触发后，详情接口把未缓存条目直接拒绝为 `D1_DAILY_WRITE_LIMIT`，已有条目也拒绝继续领取链接；`claimLtxLinksForRow` 开头直接返回写暂停错误。
  - 详情与领链接口不再被 D1 写暂停一刀切：浏览器领取成功后先在内存中合并 `magnet`、`ed2k`、`claimed_links_json` 并直接返回；D1 可写时继续落库，不可写时自动跳过落库且不伪装成失败。
  - 新增 Workers KV 绑定 `LTX_CACHE`（14 天过期）持久化领取结果，并保留 Cache API 兜底；不同边缘节点首次读取后都能直接拿到链接，不会因换节点再次消耗 20 秒一次的浏览器会话与站点领链配额。
  - 原先已缓存条目继续只读返回；`?refresh=1` 在写暂停期间也能完成刷新并返回真实链接；只有站点配额、过门 Cookie、浏览器限流等真实上游问题才返回对应错误码，不再把 `D1_DAILY_WRITE_LIMIT` 当作领链失败提示。
  - 自动写任务（首页刷新、全量对账、Cron）仍遵守 `LTX_D1_PAUSE_UNTIL`，等 D1 日额度恢复后再落库，避免继续撞额度。

### v0.8.0 新增能力

- **LTX 云端过门与实时目录**
  - Worker 增加 `[browser] binding = "BROWSER"` 与 `@cloudflare/puppeteer`；通过 Cloudflare Browser Rendering 携带 `LTX_COOKIE` 中的 `ltx_pass` 过门，并在浏览器内完成 LTX 官方加密协议（P-256 ECDH → HKDF-SHA256 → AES-256-GCM，处理 428 会话失效与 gzip/identity 响应）
  - 新增 `POST /api/admin/ltx/refresh-head`：拉取最新 100 条与站点实时 `total`，写回 D1 并合并目录番号；`GET /api/ltx/items` 与 `/api/ltx/stats` 会自动触发（8 分钟节流），Cron 每 10 分钟执行一次
  - 新增 `POST /api/admin/ltx/sync-gated` / `POST /api/admin/ltx/refresh`：使用浏览器分页（每页 100 条、单次最多 20 页）全量同步并做下架对账；`sync_offset`、`sync_total`、`sync_marker` 持久化游标，中断后自动续跑，完成后写入 `ltx_sync_runs`；Cron 每周执行一轮全量对账（全量任务仅写入内容变化的条目，避免消耗 D1 免费每日行写入额度）
  - 修复分页误判：LTX API 每页实际上限 100 条，不再因短页提前标记完成导致旧条目被下架
  - 写入优化：`ltxItemUpsertStatement` 增加 `ON CONFLICT ... WHERE` 内容变化判断，内容未变的条目不再写库；全量对账用 `app_config.ltx.sync.seen` 记录本轮已见番号，只下架真正消失的条目
  - D1 免费额度保护：`LTX_D1_PAUSE_UNTIL` 环境变量可临时暂停 LTX 自动写任务（本次 2026-12-28 UTC 行写入额度耗尽，设为 `2026-12-29T00:00:00Z` 自动恢复）；额度不足时接口返回 `D1_DAILY_WRITE_LIMIT`
- **LTX 磁力 / ed2k 链接按需领取**
  - `GET /api/ltx/items/:itemId` 在配置了过门时单次 Browser Rendering 完成 `/api/items/query` 详情查询与 `/api/resources/claim` 链接领取，将真实 `magnet` / `ed2k` 与 `claimed_links_json` 写回 D1，并由 `serializeLtxItem` 合并到 `payload.resources`
  - 每日领取配额（实测上限 60 条）持久化到 `app_config`（key `ltx.claim.quota`）；API 返回 `link_quota`，失败时返回 `link_claim_error`（如 `LTX_DAILY_QUOTA_EXCEEDED`、`LTX_GATE_EXPIRED`、`LTX_NO_RESOURCES`、`LTX_BROWSER_RATE_LIMITED`）
  - 新增 `POST /api/admin/ltx/links/claim`：按番号列表或限量批量领取链接，遇到当日配额耗尽自动停止
  - 迁移 `0007_ltx_live_links.sql`：为 `ltx_items` 增加 `resource_meta_json`、`link_checked_at`、`link_error`、`last_seen_at`、`claimed_links_json` 与活跃索引；为 `ltx_catalog_state` 增加快照与同步游标字段
- **封面边缘缓存提速**
  - 新增 `GET /api/cover?url=...`：仅允许白名单外站域名，经 Cloudflare Cache API 与边缘缓存（`Cache-Control: public, max-age=604800, immutable`，7 天）返回封面/剧照；响应头 `x-mom-cover-cache: edge-proxy`，二次请求走 `cf-cache-status: HIT`
  - LTX 与 JAV 的所有 `cover_url`、剧照字段统一改写为同源 `/api/cover` 地址；后台 LTX 列表展示代理封面缩略图
- **管理后台**
  - LTX 目录页签新增「刷新最新目录」「全量对账」「公开目录兜底」按钮，显示当前上架、链接已就绪数量、每日领取配额与全量番号同步时间

### v0.7.0 新增能力

- **MOM iOS 直连云端接口**
  - 新增 `GET /api/jav/relay?path=...`：只中转 `https://javranking.cc/zh-hans/...` 下的相对路径，App 的 JavRanking 首页、榜单、搜索索引与详情 HTML 全部走云端，不再在设备上执行 JavRanking 过门
  - 新增 `GET /api/jav/resolve/:code`：App 单次请求即可拿到 D1 中的 JAV 详情与 `playback[]`；未命中自动按 `JavRanking → JavPlayPro → 123AV` 抓取，已有记录缺播放地址或 `refresh=1` 时只刷新播放源（JavPlayPro → 123AV），15 秒内重复刷新自动去重；JavRanking 详情新增可提取的 `payload.magnets`
  - LTX 目录搜索 `q` 扩展为同时检索 `actresses_json`、`tags_json` 与 `payload_json`，支持按女优、标签与标题全文搜索
  - 已把 MOM iOS 内置 `LTXCatalog.json` 的 9,905 条目录导入云端 D1，云端 LTX 目录达到 9,950 条有效条目，可支撑 App 云模式分页、搜索与封面/元数据展示
  - MOM iOS 新增 `MOMCloud` 模块与设置页「MOM-Cloud」开关：默认关闭；开启后 JAV 走云端中转/解析（JavPlayPro、123AV 播放地址），LTX 走云端目录/搜索/详情；关闭后完全恢复本机代码、本机过门与原有缓存；设置页开关切换时清空对应内存缓存并按新模式重新加载
  - 说明：云端 LTX 详情回源 `ltxlib.dpdns.org/movie/{番号}` 仍返回 403，因此云模式 LTX 以目录、搜索、封面与元数据为主，磁力/ed2k 需关闭开关使用本机过门或等待云端过门方案；JavDay/Jable 云模式未接入播放解析，会提示关闭开关使用本机代码

### v0.6.0 新增能力

- **JAV 元数据新增 JavRanking、JavPlayPro、123AV**
  - 迁移 `0006_javranking_playback_sources.sql` 把 `javplaypro`、`123av` 注册进刮削源巡检矩阵（共 37 个源），并把 `javranking` 标为 JAV 元数据主来源
  - `JavRanking` 作为主元数据源：云端流式扫描 `search-index.json`（22MB，不整包驻留内存），命中番号后抓详情页 JSON-LD，补标题、演员、片商、发行日期、评分、时长、预告与封面；默认优先于 DMM/JavBus/JavDB/JavDay/Jable
  - `JavPlayPro` 作为第一播放地址来源：调用 `https://javplaypro.cc/api/v1/play/{番号}`，保存 `asset.url` 播放地址、`video` 元数据与请求头
  - `123AV` 作为第二播放地址来源：Worker 直连失败时走 Cloudflare Browser Rendering 过门，优先按番号直连详情页（一次渲染完成），读 `player(JSON.parse(...))` 取剧集与 embed 地址，再解析 stream endpoint 与 HLS 主播放列表地址；遇到 Browser Rendering 429 会按 `Retry-After` 自动等待重试一次
  - 自动抓取顺序：元数据 `JavRanking → DMM → JavBus → JavDB → JavDay → Jable`（命中主源即停）；播放地址 `JavPlayPro → 123AV`（JavPlayPro 未收录才尝试 123AV）；`jav_works.source_id` 始终优先取 JavRanking，其余来源与播放信息写入 `jav_work_sources`
  - 作品接口新增 `primary_source` 与 `playback` 数组；`sources[]` 每项新增 `play_url` 与 `playback`；明确支持 `sources` 参数为 `javranking`、`javplaypro`、`123av`（共 8 个可选来源）
  - 管理页 JAV 页签来源下拉新增 3 项，并把「新增三源全部抓取」改为 `JavRanking + JavPlayPro + 123AV`；作品卡片显示播放来源与清晰度
  - 说明：123AV 的 HLS 地址由外站签名下发，带时效；Worker 出口被 HLS 域名 WAF 拦截时，云端回落保存主播放列表 URL（`play_url` / `playlist_url`），客户端需带 `playback.headers` 中的 Referer/Origin 使用；播放列表过期后重新抓取即可刷新

### v0.5.0 新增能力

- **JAV 自动同步队列 + Cron 自动抓取**
  - 新增迁移 `0005_jav_sync_queue.sql` 与 `jav_sync_queue` 表，保存待同步番号、状态（pending/done/failed）、尝试次数、最后错误、命中的来源与封面
  - 新增管理接口：`GET /api/admin/jav/queue`（查看状态统计与最近队列项）、`POST /api/admin/jav/queue`（手动加入番号，或用 `from_ltx: true` 从 LTX 缓存批量导入，单次最多 500 个）、`POST /api/admin/jav/queue/process`（立即处理一批，默认 5 个）、`POST /api/admin/jav/queue/retry-failed`（失败项重新排队）、`DELETE /api/admin/jav/queue/:code`
  - Worker Cron 每 30 分钟自动处理最多 5 个待同步番号；每个番号依次尝试 DMM → JavBus → JavDB → JavDay → Jable，成功后写入多来源记录与主作品，失败标记 failed 并在下次 Cron 自动再试一次（最多 2 次）
  - 管理页 JAV 页签新增「自动同步队列」卡片：状态统计、批量加入、从 LTX 缓存导入、立即同步、重试失败项、最近队列项；原「立即抓取」改为「立即抓取（指定番号）」，保留手动即时抓取
  - JAV 源本身是按番号检索，没有 LTX 公开全量目录，因此自动拉取采用「队列 + 定时抓取」，不是无输入番号的站点全量发现

## 不负责什么

以下能力继续留在 MOM iOS 本地：115 扫描、断点续扫、115 云播、GoSpeed 下载、MOMGate 端上过门、本地刮削与入库。云端不保存 115 Cookie 或用户文件；v0.6.0 起 JAV 元数据会保存 JavPlayPro/123AV 返回的播放地址（外站签名地址有时效，过期需重新抓取）；当前没有用户账号体系。受 Cloudflare 人机验证限制的源优先尝试 Browser Rendering 过门，仍失败时在 Worker 侧如实标记状态，不伪造可用状态。

## 本地开发

要求 Node.js >= 18、npm >= 9。

```bash
npm install
npm run build
cd backend
npx wrangler d1 migrations apply mom-cloud --local
npx wrangler dev --var ADMIN_TOKEN:local-dev-token
```

打开 `http://127.0.0.1:8787`，在页面顶部填入 `local-dev-token` 即可编辑。

本地前端热更新：另开终端执行 `npm run dev:frontend`，访问 `http://localhost:3000`，`/api` 已代理到 `8787`。

## 线上部署与更新

Worker 的 D1 绑定、Cron 和静态资源目录已在 `backend/wrangler.toml` 配好。后续重新部署：

```bash
npm run build
cd backend
npx wrangler d1 migrations apply mom-cloud --remote
npx wrangler deploy
```

执行前在环境中配置 Cloudflare 登录凭据；不要把 API Key/Token 写进仓库。

## 数据表

- `announcements`：公告
- `source_health`：刮削源状态与探测配置/结果
- `app_config`：云端配置
- `metadata_cache`：通用番号元数据缓存
- `jav_works`：JAV 作品元数据目录（每个番号一条主记录）
- `jav_work_sources`：JAV 作品多来源原始记录与各自封面（v0.4.0 新增）
- `jav_actresses`：JAV 女优资料缓存
- `ltx_items`：LTX 目录条目
- `ltx_sync_runs`：LTX 同步批次记录
- `ltx_catalog_state`：LTX 全量番号快照与同步时间（v0.3.0 新增）
- `jav_sync_queue`：JAV 自动同步队列（v0.5.0 新增）

## 验证记录（2026-12-28，v0.10.1）

- 构建与类型检查：`npm run typecheck --workspace=backend` 通过（`tsc --noEmit`）
- 线上部署：Worker v0.10.1 已部署（最终 Version ID `5818aa1a-bda8-4ccd-8f2e-4aedb0c0f6d5`），`/api/health` 返回 `0.10.1`
- 实时目录实测：手动触发 `POST /api/admin/ltx/refresh-head` 后返回 `remote_total=12198`、`fetched_items=0`、`live_items=223`、`d1_write_paused=true`；`/api/ltx/stats` 返回 `items=11975`、`catalog_live_total=12198`、`catalog_live_items=223`、`catalog_d1_paused=true`；`/api/ltx/items?limit=3&offset=0` 返回 `total=12198` 且首条为新增 `CAWD-502`；`/api/ltx/items?q=CAWD-502` 命中 1 条；分页边界 `offset=222` 返回 `DLDSS-277` + D1 首条 `SNOS-065`，`offset=223` 返回 D1 正常连续行，末页 `offset=12195` 返回 3 条；`/api/ltx/codes` 返回 `total_codes=12198`
- 导出实测：`/api/ltx/export/meta` 返回 `version=0.10.1`、`total_items=12198`、`d1_items=11975`、`catalog_live_items=223`、`linked_items=23`、`missing_link_items=12175`；`format=txt&scope=all` 响应头 `x-ltx-export-total: 12198`，正文 34,767 行并包含新增 `CAWD-502`、`RBD-659`；JSON `scope=all&limit=2&offset=12196` 返回最后 2 条 `PRED-305`、`START-660` 且 `has_more=false`
- 临时探针清理：`/api/admin/ltx/__probe_js` 已从源码移除；当前 Worker 不再暴露调查期探针
- 验证边界：D1 写暂停至 `2026-12-29T00:00:00Z`，本轮线上验证均为暂停态（覆盖层保存于 KV）；D1 恢复后“新增番号批量落库 + 清空覆盖层 + 更新 codes_json”的路径尚未在线上实跑；D1 同步全量对账完成后清空覆盖层的路径尚未到 7 天周期；源站新增速度较快（实测约数分钟增加 20 条），3 分钟节流下极短窗口可能短暂滞后，下一轮刷新追平；源站 60 条/日领取额度未绕过、未注册高配额账号验证
- 本轮未改动 MOM iOS 源码

## 验证记录（2026-12-28，v0.10.0）

- 构建与类型检查：`npm run build` 通过（前端 `tsc --noEmit && vite build`、后端 `tsc --noEmit`）
- 线上部署：Worker v0.10.0 已部署（最终 Version ID `a9cb3001-742a-40fd-adec-91b39a9fb7de`），`/api/health` 返回 `0.10.0`；自定义域名 `https://huzhongsha.ccwu.cc` 直连正常
- 导出接口实测：`/api/ltx/export/meta` 返回 `total_items=11975`；`format=txt` 导出 23 个已领取链接条目（46 个唯一链接、26 个女优分类）；`format=txt&scope=all` 返回 803,587 字节全站目录（14,659 行“待云端领取”）；`format=json&scope=all` 分页最后一页 `offset=11970` 返回 5 条且 `has_more=false`；`q=CAWD-835` 精确命中 1 条含 2 个链接；`inline=1` 返回 `Content-Disposition: inline`；`limit=999` 返回 HTTP 400 `INVALID_LIMIT`；未带 Token 管理接口返回 HTTP 401 `UNAUTHORIZED`
- 补链实测：`POST /api/admin/ltx/export/fill` 自动选批 20 条全部 `claimed`（每条 2 个链接，耗时 8.8 秒，站点配额 `used=20/60`）；无资源批次 20 条全部 `no_resources` 并写入 7 天跳过表；显式 `PRED-305` 复测返回 `claimed`；`autofill` 开关开/关持久化验证通过
- 验证边界：本轮仅改 MOM-Cloud 后端与文档，MOM iOS 源码未改动；D1 写暂停至 `2026-12-29T00:00:00Z`，链接暂存 KV 总账，当前线上验证均为暂停态 `persisted=false`，D1 恢复后的落库路径待届时复验；KV 总账跨节点最长约 60 秒传播延迟；站点每日领链配额 60 条，11,975 条全站目录无法单日全部补齐

## 历史验证记录（2026-12-28，v0.7.0）

- 后端类型检查：`npm --prefix backend run typecheck` 通过
- 线上部署：Worker v0.7.0 已部署，`/api/health` 返回 `0.7.0`，最新 Version ID `c9f0c390-a0f9-44fe-b3ef-7232fdf28d5c`；自定义域名 `https://huzhongsha.ccwu.cc` 直连正常
- `/api/jav/relay` 实测：`path=/zh-hans/` 返回 884,108 字节、2,962 个 `video-card`；`path=/zh-hans/search-index.json` 返回 22,229,853 字节；非法外域路径返回 `{"ok":false,"error":"INVALID_PATH"}`
- `/api/jav/resolve` 实测：已有记录 `SSNI-941` 成功返回 `javranking` 元数据与 `123av` HLS 播放地址及 `Referer/Origin`；全新 `SOE-757` 约 15.7 秒成功命中 `123av` 播放，但旧番号在 JavRanking 索引未收录，故主来源为 `123av`、`magnets` 为空
- 云端 LTX 实测：`/api/ltx/stats` 显示 `active_items=9950`；首条返回 `SSIS-437`；搜索「沖田杏梨」返回 52 条；`GET /api/ltx/items/:itemId?refresh=1` 对上游 `ltxlib.dpdns.org/movie/{code}` 返回 `LTX_HTTP_403`，旧缓存保留并返回 `stale` 与 `fetch_error`
- iOS 侧接入验证：见 MOM 同版本实测报告（真机未验收项会显性标注）

## 历史验证记录（2026-12-28，v0.6.0）

- 构建与类型检查：`npm run build` 通过（前端 `tsc --noEmit && vite build`、后端 `tsc --noEmit`）
- 数据库迁移：本地与远程 D1 均已应用 `0006_javranking_playback_sources.sql`；`source_health` 共 37 个源，新增 `javplaypro`、`123av`，`javranking` 权重 80、说明更新为主元数据源
- 线上部署：Worker v0.6.0 已部署，`/api/health` 返回 `0.6.0`，最新 Version ID `0c7f7607-6f93-4eef-a5f5-25ce31136880`；自定义域名 `https://huzhongsha.ccwu.cc` 直连正常
- 线上源巡检：全部 37 个源完成探测，`ok` 24、`blocked` 12、`error` 1；新增 `javranking` ok（200）、`javplaypro` ok（200）、`123av` ok（404 视为主机可达）；123AV 实际抓取走 Browser Rendering 详情页渲染
- 线上 JAV 自动模式实测：`IPX-811` 抓取成功（约 4.2 秒），主记录 `primary_source=javranking`，`sources` 同时含 `javranking` 与 `javplaypro`，`playback` 返回 JavPlayPro 播放地址；`SSIS-001` 自动模式成功（约 19.8 秒），主记录 `primary_source=javranking`，JavPlayPro 未收录后由 123AV 补抓，`sources` 含 `123av`（含播放地址）及既有 javranking/dmm/jable/javday/javdb，`playback` 返回 123AV HLS 主播放列表地址与 Referer/Origin 请求头
- 线上 123AV 单源实测：`SSIS-001` 抓取成功（约 13.7 秒，含一次 Browser Rendering 429 按 Retry-After 自动重试），返回标题、封面、1 个剧集、`embed_url`、`stream_endpoint`、`playlist_url`、`streams` 与 `playback`；Worker 直取 HLS 播放列表被目标站 WAF 403 拦截，按降级策略保存主播放列表地址（`playlist_fallback` 标记，`playlist_http_status=403`）
- 线上自动队列实测：队列原有 54 个 pending；加入并清理测试番号 `IPX-811` 后，实测处理到最老的待同步项 `SSNI-941`，处理成功（约 16.2 秒、`source_id=javranking`），其作品自动带有 123AV 播放地址；处理完成后队列统计 pending 53 / done 10 / failed 2 / total 65
- 线上作品接口：`GET /api/jav/works?q=SSIS-001` 返回 `primary_source=javranking`，`sources[]` 的 `123av` 项带 `play_url`，顶层 `playback[]` 带 URL、quality、headers；`q=IPX-811` 返回 `primary_source=javranking`、`playback` 为 JavPlayPro
- 线上管理页：Chromium 直连访问 `https://huzhongsha.ccwu.cc`，应用 Token 后进入 JAV 元数据页，验证下拉框含 JavRanking/JavPlayPro/123AV 等 10 个选项、作品卡片显示「播放地址」、自动同步队列卡片正常，无页面脚本错误
- 验证边界：123AV 依赖 Cloudflare Browser Rendering（免费套餐每日 10 分钟、短时 429 会按 Retry-After 重试）；本次未等到 30 分钟 Cron 整点实跑，但 Cron 调用的 `processJavQueue` 已通过线上接口实跑；MOM iOS 源码保持未改动，后台数据不会自动出现在 App

## 历史验证记录（2026-12-28，v0.5.0）

- 构建与类型检查：`npm run build` 通过（前端 `tsc --noEmit && vite build`、后端 `tsc --noEmit` 均通过）
- 数据库迁移：远程与本地 D1 均已应用 `0005_jav_sync_queue.sql`，新增 `jav_sync_queue` 表
- 线上部署：Worker v0.5.0 已部署，`/api/health` 返回 `0.5.0`；最新 Version ID `5cce3458-a50f-49fc-9c38-a264a760f244`；Cron 保持 `*/30 * * * *`
- 线上队列实测：`POST /api/admin/jav/queue` 加入 `SSIS-001` 成功（待同步 1）；`POST /api/admin/jav/queue/process` 处理 1 个成功，耗时约 1.3 秒，命中 DMM 并写入封面；队列状态变为 done，`GET /api/jav/works?q=SSIS-001` 的 `sources` 含 dmm、jable、javday、javdb 四个来源
- 线上 LTX 导入实测：`POST /api/admin/jav/queue` 传 `from_ltx: true, limit: 3` 成功导入 3 个番号（SSIS-698、SSNI-644、START-660），随后逐一 `DELETE` 清理，队列最终保留 1 条已完成记录
- 线上管理页：Chromium 验证 v0.5.0 页面加载、Token 应用、JAV 页签显示「自动同步队列」卡片、Cron 提示、统计卡（0 待同步 / 1 已完成 / 0 失败 / 1 总数）、最近队列项「SSIS-001 已完成 · dmm」与「立即抓取（指定番号）」手动面板，页面无脚本报错
- 自定义域名：`https://huzhongsha.ccwu.cc` 已绑定到 Worker `mom-cloud` 并通过 Cloudflare 自定义域生效；直连（不走代理）`/api/health` 返回 200/0.5.0，管理页加载正常；原默认 `workers.dev` 地址同时保留为备用
- 未改动 MOM iOS 源码；MOM iOS 尚未接入云端只读接口，后台有数据不会自动同步显示到 App

## 历史验证记录（2026-12-28，v0.4.0）

- 构建与类型检查：`npm run build` 通过（前端 `tsc --noEmit && vite build`、后端 `tsc --noEmit` 均通过）
- 数据库迁移：远程 D1 已应用 `0004_jav_multi_source.sql`，新增 `jav_work_sources` 并注册 JavDay 源；随后本地 D1 也应用同一迁移
- 线上部署：Worker v0.4.0 已部署，`/api/health` 返回 `0.4.0`；最新 Version ID `718613e5-adc6-4ccc-ab5c-9b7d1784e31e`；已写入 Worker Secret `CF_ACCOUNT_ID`、`CF_EMAIL`、`CF_API_KEY` 供 Browser Rendering 过门使用
- 线上刮削源：35 个源全部参与探测（耗时约 5.1 秒），结果 `ok` 24、`blocked` 9、`error` 2；JavDay `ok`（HTTP 200），Jable 经 Browser Rendering 过门 `ok`（`browser-rendering 过门`，耗时约 3.9 秒）；`blocked` 9 个为 airav、fc2ppvdb、javlibrary、missav、mgstage、r18dev、prestige、supjav、whos；`error` 2 个为 kmib、fc2club（HTTP 526）
- 线上 JAV 单源实测：JavDB 抓 `SSIS-001` 成功（标题、3 位演员、6 个分类、日期、封面、10 张剧照，封面 `c0.jdbstatic.com` 800×438 可解码）；JavDay 抓 `SSIS-001` 成功（标题、封面 `ki.dadi260522.top` 718×404 可解码）；Jable 经 Browser Rendering 抓 `SSIS-001` 成功（标题、封面 `assets-cdn.jable.tv` 320×180 可解码）
- 线上 JAV 多源实测：`sources=["javdb","javday","jable"]` 一次抓取 `SSIS-001`，`source_hits=3`，`GET /api/jav/works` 返回的 `sources` 同时包含 jable、javday、javdb 三个来源及各自封面；云端作品总数仍为 3 条（HEYZO-1234、PPPD-695、SSIS-001）
- 线上管理页：Chromium 验证 v0.4.0 页面加载、Token 应用、JAV 页签主封面与多来源封面缩略图加载、来源下拉选项、刮削源页签显示 JavDay 与 Jable 过门状态，页面无脚本报错
- 未改动 MOM iOS 源码；MOM iOS 尚未接入云端只读接口，后台有数据不会自动同步显示到 App

## 下一步

- 在 MOM iOS 工程增加云端只读拉取模块（当前未改动 MOM 源码）
- 按需扩大 LTX 详情缓存批次，或增加定时补齐策略
- 为 JAV 队列增加演员资料补全与封面持久缓存
- 按需把 JAV 自动同步结果以只读接口接入 MOM iOS（当前不改 MOM 源码）