# MOM 0.3.5 订阅模块移植审计

日期：2026-12-15  
版本：0.3.5（构建 41）  
新增 target：`MOMSubscriptions`  
来源参考：`zxsos/HGhubX`（只读参考，未拷贝 Rust 宿主）

## 1. 本轮实现

### 订阅导入

- 识别 HGhubX `schemaVersion: 1` 单源包：
  - 顶层：`schemaVersion / manifest / code / updateUrls / signature`
  - 源信息：`manifest.id / name / version / description / author / runtime / network / capabilities / media / catalog`
- 校验 `schemaVersion == 1`、`manifest.id`、`manifest.name`、`code`。
- 同 id 再次导入为覆盖更新，原始 JSON 写入 `Application Support/MOMSubscriptions/`，索引写 `index.json`。
- 支持粘贴 URL、系统文件选择、App 内置示例三种入口。
- 内置两份实例源：
  - `com.hghubx.jable.tv` 1.1.2
  - `com.hghubx.huangguo` 1.0.13

### 订阅广场

- 发现 → 订阅顶部两个入口：`订阅广场`、`导入订阅`。
- 广场为 `.medium / .large` 半屏 Sheet，卡片使用 `GlassCard`（iOS 26 系统玻璃，低版本 `UIBlurEffect`）。
- 卡片展示：源名称、介绍、标签、更新时间、导入量、版本、已导入状态；缺失字段显示「未提供」，不补零、不编造。
- 使用系统 `List.swipeActions(edge: .leading)`：右滑出现「导入 / 分享」，分享为下载后的 JSON 文件。
- 已按 2026-12 实测接口重写客户端：
  - `POST /api/authors/login`，`{"key":"hgak_..."}`，返回 `author.id` 并下发 `hgplaza_author` Cookie。
  - `GET /api/catalog`，返回 `items` 目录。
  - `POST /api/download-link`，`{path, account, importHit}`，返回带 `ticket` 的同源下载 URL。
  - `GET /s/<slug>.json?ticket=...`，返回订阅包。
- 目录字段映射：`slug / baseManifestId / name / description / topics / groupName / capabilities / networkMode / version / importCount / contentUpdatedAt`。
- 登录密钥随包写入 `Info.plist` 的 `MOMHubAccessKey`，广场页可覆盖保存或恢复内置值。

### Jable 原生链路

- 分类：最近更新、全新上市、热门影片、中文字幕。
- 首页 / 分类分页、搜索、详情、相关推荐。
- HTML 解析直接复刻源脚本选择器：`.video-img-box`、`.detail .title a`、`.info-box`、`.sub-title`、`.pagination`、`og:image`、`hlsUrl`。
- 封面请求带 `Referer` 与移动 Safari UA，内存 + 磁盘缓存。
- 播放地址提取支持 `hlsUrl = ...`、JSON `"hlsUrl"`、`<source src>`、裸 m3u8 / mp4。
- HLS 回环网关：`NWListener` 动态端口，按租约注入 Referer / UA，改写 `#EXT-X-KEY`、`#EXT-X-MAP`、子播放列表与分片，转发 Range，剔除 CONTENT-STEERING / DATERANGE URI。
- 播放器：`VideoPlayer` 原生控件、回环网关、双击暂停、竖向下滑关闭。

### 黄果短剧

- 订阅中导入 `com.hghubx.huangguo` 后直接进入既有独立模块 `MOMHuangguo`，复用其分类、排行、专题、详情、评论、线路、Edge 解密、HLS 网关与播放器。

## 2. 真实接口验证（构建机经日本节点）

以下为构建机通过代理实际请求的结果，不是模拟数据：

- `POST /api/authors/login`：HTTP 200，返回 `ok: true`、`author.id`，并下发 `hgplaza_author` Cookie。
- `GET /api/catalog`：HTTP 200，154,753 字节，`items` 共 107 个源、`groups` 103 个。
- 目录字段确认：`importCount`、`contentUpdatedAt`、`updatedAt`、`topics`、`capabilities`、`networkMode`、`baseManifestId` 均存在。
- 抽取两份测试源：
  - Jable 1.1.2，`importCount = 1512`，tags 含 `Cosplay / 综合 / 真人 / AV`，`networkMode = browser`。
  - 黄果短剧 1.0.13，`importCount = 2981`，tags 含 `短剧 / AI 生成`，`networkMode = http`。
- `POST /api/download-link` + `GET /s/com.hghubx.jable.tv.json?ticket=...`：HTTP 200，28,339 字节，`schemaVersion = 1`，code 24,313 字符。

## 3. 静态验证证据

- `swift build --package-path Vendor/SwiftSoup`：Build complete。
- 订阅包解码测试（Linux 独立测试包）：
  - Jable 1.1.2，code 24,313 字符，可原生适配。
  - 黄果短剧 1.0.13，code 47,426 字符，可原生适配。
- Jable HTML 夹具测试：
  - 列表 2 条，标题 / 封面 / 时长 / 热度 / 点赞解析正确。
  - 分页最大页 5 解析正确。
  - 详情标题、`og:image`、标签、作者、发行日期、`hlsUrl`、相关推荐解析正确。
- 源码质量门禁：12 / 12 通过。
- 行为门禁：276 / 276 通过（B217–B248）。
- Release 构建：零 warning、零 error。
- IPA：`minos 15.0 / sdk 27.1 / com.hzs.mom / MOM`，内置两份示例源已确认在 `Payload/MOM.app/SeedSources/`。

## 4. 未完成 / 未真机验证（显性标记）

以下项目**没有真机或线上播放成功证据**，不得当成已验收：

1. App 真机能否直接访问 `hub.zxsos.codes` 未验证。构建机在中国大陆网络下被 Cloudflare 403 地区限制；经日本节点可正常登录、拉目录、下载票据。手机若同样处于受限网络，需要系统级代理/VPN。
2. `POST /api/authors/login` 的 Cookie 生命周期、过期时间与重新登录策略只在构建机验证了一次；App 内长期使用未验证。
3. Jable 站点从构建机经代理仍返回 Cloudflare 403「Just a moment...」，未抓到真实线上 HTML；解析器只用本地夹具验证，真实站点结构漂移风险仍在。
4. Jable 的 HLS 播放、封面、Referer、Range、分片转发均未真机验证。
5. `host.browserFetch` 的人机验证 / Cloudflare 交互没有实现；Jable 若在手机上触发验证，会显示「触发人机验证」错误，不会自动过验证。
6. 通用 QuickJS 源运行时没有移植。当前只有两个原生适配器（Jable、黄果）；其他 HGhubX 源可以导入、展示元数据，但进入后显示「未适配」。
7. 订阅包内置示例导入、文件选择、分享 Sheet 均未真机点按验证。

## 5. 真机验收清单

- [ ] 冷启动两次，确认订阅页强调色跟随冷启动色。
- [ ] 订阅广场：半屏 Sheet、卡片字段、右滑导入 / 分享。
- [ ] 广场卡片标签不重叠，深浅色下可读。
- [ ] 粘贴 URL 导入、文件导入。
- [ ] 导入 Jable 示例 → 分类切换 → 封面是否显示 → 详情 → 播放。
- [ ] 导入黄果示例 → 是否进入独立模块 → 分类 / 播放。
- [ ] 删除订阅后列表与磁盘文件同步。