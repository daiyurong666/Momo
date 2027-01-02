# 黄果短剧 5.1 完整性移植审计

版本：0.3.5（构建 41，本轮不滚动版本号）
对照源码：`Momo-5.1-src/Momo-5.1/src/Huangguo/`
落地模块：`MOM/Sources/MOMHuangguo/`

## 结论

5.1 黄果模块的独立入口、六分类、三榜单、专题、详情、评论、登录、Edge 加密、封面解密、HLS 回环网关、自动选线、发布页线路发现、手动刷新线路、播放器与分集链路已落在 `MOMHuangguo`。`MOMHuangguo` 的 target 依赖只有 `MOMDesign`，源码 import 只有 Foundation/SwiftUI/UIKit/AVKit/AVFoundation/CryptoKit/CommonCrypto/Security/Network/CFNetwork/WebKit/MOMDesign，没有 `MOMOne`、`MOMSubscriptions`、`MOMFlash` 的反向引用；发现页和订阅页对 `HuangguoSection` 的调用属于 App 层组装，不构成模块反向依赖。独立模块结论成立。

但本轮自查同时确认：这不是 100% 的 5.1 逐行等价移植。播放主链路、分类/排行/专题/详情/评论/线路/网关已落地；5.1 的 Cloudflare 人机验证过门（`PeachCloudflareBypass` + `PeachScraperCredentialVault` + 403/503 → 409 重试）尚未移植，详见「未完整项」。静态检查与构建门禁全部通过；真机播放与真实线路测速仍需单独验收，见文末。

## 本轮补齐项

1. 进入详情后 0.5 秒自动探测全部候选线路并按真实延迟选最低，状态文案与 5.1 对齐。
2. 「自动下一集」开关，`PeachHuangguo.autoNext` 持久化，无记录默认开；播放结束按当前开关决定续播或停在结束帧。
3. 选集正序/倒序，详情顶部 `Menu` 只有「选集 正序/倒序」「自动下一集 开/关」，与 5.1 2.71 一致。
4. 详情选集改为 5.1 的四列竖版封面卡：2:3 封面、序号角标、集数、每集简介一行；只展示一行四集，其余交给「全部」。
5. 全部分集改为 5.1 2.71 的一屏三集：每行三张卡片、80×120 封面目标、集数、每集介绍最多三行。
6. 分集点击直接选中并起播，与 5.1 `discoveryStreamTapped:` 行为一致；全部分集 Sheet 先收起再起播。
7. 播放失败按 5.1 口径分类：离线、代理不可用、代理节点失效、边缘网关、DNS、TLS、超时、连接中断、弱网、源站 401/403/429、404/410、5xx、系统媒体服务重置、未知。
8. HLS 回环网关把源站真实 HTTP 状态码透传给 AVFoundation，不再把所有上游失败压成 502；播放器再读 `errorLog` 的 `errorStatusCode` 精确定位。
9. 补回 5.1 的 30 秒三次卡顿弱网判定；达到阈值暂停并给出弱网失败页。
10. 补回 5.1 的二级 WebView 嗅探入口：http(s) 详情页可注入 fetch/XHR/DOM/performance Hook，1.5/4/8 秒探测、18 秒收口；黄果 `peachhg://` 详情按 5.1 口径直接返回「本源详情页不支持网页嗅探」，不再误报登录态。
11. 修复线路恢复递归：`didRecoverLine` 只在用户新发起播放时重置，`recoverLineNow` 成功后的递归重试不重置，避免恢复/重载死循环。
12. 播放器取消加载态遮罩，直接显示真实播放器；保留双击暂停/播放、横滑进度、竖滑退出、横屏亮度/音量手势。

## 本轮自查修复（同版本 0.3.5 / 41 重打包）

1. 网关空响应分支不再一律 502：`fetch` 已拿到的 `http.statusCode` 现在用于 401/403/429、404/410、5xx，播放器失败页能落到「源站拒绝访问 / 视频地址已失效 / 源站服务异常」。
2. 206 响应转发 `Content-Range`：AVPlayer 的 Range 请求、拖动 seek、按字节读取的 fMP4/分片不再丢失范围信息。
3. 回环网关校验 lease token：请求路径第一段必须是本进程签发过的 token，未签发 token 返回 403；避免把监听端口当成本机/局域网开放代理。
4. 网关首次启动从播放器主线程移到后台任务：`lease` 内的端口绑定等待不再阻塞 UI，播放器在等待期间可正常取消。
5. 播放列表识别不再只看 `.m3u8` 扩展名：同时识别 `Content-Type: mpegurl` 与正文 `#EXTM3U`，带签名/查询参数的播放列表也会被改写。
6. 首页封面直接起播读取详情页写下的「自动下一集」偏好，避免首页起播永远自动续集。
7. 评论区切换分集增加 generation 隔离，快速连续选集时旧请求不能覆盖新分集的评论。
8. 播放器在关闭/取消后不再继续挂载新的 `AVPlayerItem`：网关等待、网页嗅探返回后都补了取消检查，避免退出后后台起播。
9. 「全部」分集 Sheet 恢复半屏 + 上拉全屏形态（iOS 16+ 用 `presentationDetents([.medium,.large])`；iOS 15 走系统默认 Sheet）。

行为门禁同步新增 B273–B277，覆盖空响应状态码、`Content-Range`、lease token、正文识别 m3u8、网关启动不阻塞主线程。

## 5.1 对应关系

| 5.1 文件/能力 | 当前实现 |
| --- | --- |
| `PeachHuangguoService.m` 分类、SSR、详情、评论、登录、封面代理 | `HuangguoService.swift` |
| `PeachHuangguoEdgeCrypto.m` `dx150-edge-v1` 会话/信封/签名 | `HuangguoEdgeCrypto.swift` |
| `PeachHuangguoResourceLoader.m` 播放列表/分片/KEY/MAP 改写 | `HuangguoHLSGateway.swift` |
| `PeachHuangguoPlayerViewController.m` 播放器、手势、失败分类、弱网 | `HuangguoPlayerView.swift`、`HuangguoPlaybackFailure.swift` |
| `PeachMediaSniffer.m` 二级网页嗅探 | `HuangguoMediaSniffer.swift` |
| `PeachHuangguoDetailViewController.m` 详情、选集、设置、评论 | `HuangguoDetailView.swift`、`HuangguoStore.swift` |
| `PeachHuangguoEpisodeListController.m` 全部分集三列卡片 | `HGAllEpisodesSheet` |
| 发布页/关键词线路发现、手动刷新、判活、删除 | `HuangguoService.swift`、`HGLineSheet` |

## 静态验证

- `xtool dev build -c release`：构建成功，零 warning、零 error。
- `gates/quality_gate.sh source`：除版本递增 Q11 外全部通过；本轮按用户要求不滚动版本，发布时以 `MOM_ALLOW_SAME_VERSION=1` 放行同版本。
- `gates/quality_gate.sh build`：Q12 零告警、Q13 零错误。
- `gates/behavior_gate.sh`：305 通过 / 0 失败；B249–B277 固化自动选线、自动下一集、正倒序、四列选集、三列全部分集、失败分类、网关状态码、`Content-Range`、lease token、m3u8 正文识别、弱网与嗅探口径。

## 未真机验收项

以下项为静态与构建证据，未在真机上完成可复现验收，不能当作已通过：

- 真实黄果源播放：主站/镜像线路可达性、Edge 会话握手、播放列表解密、分片连续播放。
- 自动选线在真实网络下的延迟排序与选线结果。
- 401/403/429、404/410、5xx 的真实源站响应是否按分类落到对应失败页。
- 弱网 30 秒三次卡顿阈值的实际触发频率。
- 代理不可用/代理节点失效判定的真实系统代理环境表现。
- 全部分集 Sheet 起播时序（收起 250ms 后呈现播放器）在不同 iOS 版本上的观感。
- 206 `Content-Range` 在真实 AVPlayer seek、fMP4/分片字节范围请求下的表现。
- lease token 校验在自动下一集、旧分片请求与新 lease 并存时不会误伤。
- 首页直接起播是否按详情页「自动下一集」偏好执行。
- 快速连续切换分集时评论区不串集。
- 全部剧集半屏 Sheet 在 iOS 15/16+ 的实际高度与上拉手感。

## 未完整项

- **Cloudflare 过门链路未移植**：5.1 的 `PeachCloudflareBypass`（WKWebView 过门、挑战快照、轮询、凭据收割）与 `PeachScraperCredentialVault`（按 host 复用 `cf_clearance`/UA）没有对应实现；`HGService` 也没有 403/503 → 409 → 重建请求的状态机。影响面是被 Cloudflare 挑战的 SSR 页面与接口，可能在「最近上新/排行/频道」等 HTML 路径直接失败。该结论来自源码对照，未真机复现。
- **5.1 播放器共享能力未纳入**：字幕/在线字幕/字幕偏移、隐私模式蒙层属于共享播放器能力，不是黄果源特有链路。
- **环境级网络弹窗未复刻**：15/60 秒冷却、系统设置跳转、边缘网关关闭动作未做 UI 级复刻；当前以失败页与线路切换替代。
---

## 0.3.5（41）同版本补充：公共播放器与字幕

- 黄果播放器已从自带 AVPlayer/手势/失败页的大文件，改为 `MOMPlayerView` 外壳：
  - 黄果只负责 `HGService.resolvePlayback`、`HGHLSGateway.lease`、线路恢复和 `HGPlaybackFailure` 分类。
  - 自动下一集、续播、横屏、双击、横滑、下滑退出、失败重试/切换线路改由公共播放器统一提供。
- 公共播放器新增本地字幕、在线字幕（SubtitleCat/迅雷）、播放信息面板、顶部网速胶囊。
- 黄果字幕标识使用 `videoID`；在线搜索以番号为准，中文优先。
- 黄果 Sheet 与详情页已按新口径移除动态背景；详情页使用 `DetailBackground`，Sheet 使用 `SheetSurfaceBackground`。
- 新增 `PLAYER_MODULE_AUDIT.md` 记录模块边界、静态验证与真机缺口。
- 本轮不滚动版本号；黄果历史审计中的 Cloudflare 过门未移植、真机验收未完成仍然成立。

---

## 0.3.6（42）：发现页背景、黄果首页/详情/封面/排行修复

### 发现页动态背景

- 原因不是 `DiscoverSection` 没有画 `DynamicBackground`，而是 `TabView(.page)` 的两个分页各自带系统不透明底，外层动态背景被分页容器盖住。
- 修复：订阅分页、模块分页、`TabView` 容器、订阅页根 `ScrollView` 都显式铺 `DynamicBackground().ignoresSafeArea()`；页面内容保持透明，动态背景从导航栏下方一直透到底栏。

### 黄果首页

- 删除横向分类胶囊行，分类收进顶部「分类」按钮的原生 `Menu`，菜单内用勾选标记当前分类。
- 顶部改为四个等宽 SF 图标+文字按钮：分类、排行、专题、线路；不再单独放账号按钮。
- 删除首页专题横条，专题只保留顶部「专题」按钮，避免重复展示。
- 删除首页账号入口、登录 Sheet、账号 Sheet，以及对应的 `HGStore` 登录状态；黄果不再提供账号功能。
- 封面卡片改为 `Color.clear.aspectRatio(2/3)` 固定容器承载图片，图片 `GeometryReader` 按容器宽高 `scaledToFill` 后裁剪；缺失封面只占位，不再撑破网格导致相互遮挡。
- 封面 AES 解密从一次性 `CCCrypt` 改为与 5.1 一致的 `CCCryptorCreateWithMode + CCCryptorUpdate + CCCryptorFinal` 显式会话，避免 no-padding 一次性接口静默失败；日志中 `pic.hfdqcn.cn/...` 封面全部不可用的问题按此修复。

### 黄果详情

- 背景改为封面高斯模糊：`HGBlurredCoverBackground` 读取当前封面，`blur(radius: 44)`、`scaleEffect(1.10)`，再叠系统背景色（浅色 0.64 / 深色 0.52）与薄材质保证文字可读。
- 删除评论区、评论输入、评论图片查看器与分享入口。
- 删除详情页账号入口与登录 Sheet；喜欢/收藏/关注改为本地状态持久化，不再依赖账号，避免出现登录死路。
- 选集、播放、线路、自动下一集逻辑保持不变。

### 黄果排行

- 排行默认打开「推荐榜」，与真机日志中 `/ranks/recommend/ items=20` 的可用路径对齐。
- `HGService.rankItems` 先走 SSR；SSR 空/失败时再走公开 JSON `/api/ranks/{kind}` 兜底，仍为空则抛出可读空态。
- 排行 Sheet 增加空态文案，不再出现空白页。

### 验证

- `xtool dev build -c release`：构建成功，零 warning、零 error。
- `gates/quality_gate.sh source`：12/12 通过（0.3.6 / 42）。
- `gates/behavior_gate.sh`：332 通过 / 0 失败；更新 B208–B216，新增分类按钮、无专题横条、封面容器、排行默认推荐榜/API 兜底、显式 cryptor 解密断言。

### 未真机验收

- 发现页动态背景在 iOS 15/16/17/18/26 的实际透出与滚动观感。
- 真实黄果榜单 hot/potential 的 SSR/API 返回；本轮只确认 recommend 在真机日志可用。
- 封面解密修复后的真实封面批量加载、缓存命中与弱网重试。
- 详情页模糊背景在不同封面、浅色/深色模式下的可读性与 GPU 开销。
- 排行 Sheet、分类 Menu 在 iOS 15/16+ 的交互与布局。

---

## 0.3.7（43）同版本追补：液态玻璃、返回手势与封面持久化

### 材质核查

- 顶栏：黄果首页标题区透明，分类/排行/专题/线路四个入口为 `HGGlassCapsule`；详情页菜单、线路、喜欢、收藏、关注均为 `HGGlassCircle` 或 `HGGlassCapsule`。
- 卡片：专题行、线路面板、线路行、作者行使用 `GlassCard` / `HGGlassCardModifier`；首页海报与选集缩略图属于内容本身，不额外加玻璃，避免封面被材质洗白，符合 HIG「玻璃用于控件与浮层，不用于内容」。
- 标签：标签胶囊改为 `HGGlassCapsule`，随深浅模式使用系统材质。
- Sheet：排行、专题、线路、全部剧集统一 `SheetSurfaceBackground`，不使用动态背景；分段控件、完成按钮保持系统原生。
- 主播放按钮保持冷启动色实心胶囊，属于主操作，不与玻璃控件抢层级。
- 所有 `.buttonStyle(.plain)` 的交互入口改为 `PressableStyle()`（0.96 spring 0.22/0.72）；海报 `NavigationLink`、专题行、线路操作、选集卡片都有按压缩放。
- 全部剧集卡片改为玻璃底 + 选中色叠加，选中状态与按压反馈同时存在。

### 返回手势

- 删除黄果首页顶栏返回按钮、详情页顶栏返回按钮。
- 新增公共 `MOMFullScreenSwipeBack`：在 `UINavigationController` 上安装一次全屏 pan，屏幕任意位置向右滑超过阈值后调用系统 `popViewController(animated:)`；左边缘 22pt 仍交给系统 `interactivePopGestureRecognizer`。
- 同一个导航栈只安装一次，避免首页和详情页各装一个导致一次滑动退两层。
- One 模块页与 One 详情页接入同一实现；One 详情页原来的 SwiftUI 全屏返回手势已移除，避免与 UIKit pan 双触发。

### 封面持久化

- 黄果 `HGImageLoader`：解密后的封面从 `Caches/MOMHuangguo/Covers` 迁到 `Application Support/MOMHuangguo/Covers`，首次启动自动迁移旧缓存。
- One `OneImageLoader`：新增 `Application Support/MOMOne/Covers`，按 URL SHA-256 落盘；读取时先查内存和持久盘，命中不再发网络请求。
- 两个加载器都保留内存 NSCache 与 inflight 合并，列表快速滚动不会重复下载同一张封面。

### 验证与缺口

- `xtool dev build -c release`：构建成功。
- `gates/quality_gate.sh source`：12/12；`gates/behavior_gate.sh`：344 通过 / 0 失败。
- 未真机验收：全屏 pan 与 ScrollView / NavigationLink 的竞争；iOS 15–25 上 `.ultraThinMaterial` 与 iOS 26 `glassEffect` 的观感差异；大量标签玻璃在弱机上的 GPU 开销；封面持久目录在升级安装后的迁移命中率。

---

## 0.3.7（43）同版本第七轮：黄果播放前进门、按钮反馈、返回误触、封面首帧

- 播放：`HGDetailStore.play` 改为异步准备。先解析黄果播放地址并创建 HLS 网关租约，再用 `MOMPlaybackPreflight.firstFrame` 等真实首帧；成功后通过 `HGPlaybackRequest.preparedPlan` 把计划交给 `HGPlayerView`，失败留在详情页提示，不进入黑屏播放器。
- 播放按钮：准备期间显示 `ProgressView` 和「准备中…」，并禁用重复点击。
- 按钮反馈：`HGGlassCircle` / `HGGlassCapsule` / `HGSelectedCapsule` 的 iOS 26 分支改用 `.glassEffect(.regular.interactive())`；模块内不再有 `.buttonStyle(.plain)`，全部入口使用 `PressableStyle()`。
- 返回：公共 `MOMFullScreenSwipeBack` 改为 `cancelsTouchesInView = true`，只识别明确向右的横向拖动，松手超过 24% 屏宽/78pt 才 pop；避免滑动结束时又触发海报 `NavigationLink`。
- 封面：`HGImageLoader.cachedImage` 同步读内存/Application Support；`HGPosterImage.init` 直接用缓存初始化 `@State image`，二次进入不再先显示占位再异步加载。
- 缓冲文案：黄果失败分类中的「30 秒内多次缓冲」同步改为「60 秒内多次缓冲」，与公共播放器 60 秒 5 次阈值一致。
- 验证：`xtool dev build -c release` 成功；质量门禁 12/12；行为门禁 358/0，新增 B312（首帧前进门）、B316（原生交互玻璃）、B318（封面首帧缓存）、B322（缓冲文案）。
- 未真机：首帧预检在黄果 HLS 网关真实链路上的耗时；预检失败提示的可见性；iOS 26 玻璃按压观感；全屏返回与列表滚动共存。

---

## 0.3.7（43）同版本第九轮：顶部按钮恢复原生色

- `HuangguoSectionView.actionLabel` 的 `foregroundStyle` 从 `Brand.accent` 改为 `Color.primary`；分类、排行、专题、线路四个顶部入口不再跟随冷启动随机强调色。
- `HuangguoDetailView.header` 的线路/测速图标同样改为 `Color.primary`；设置按钮原本已是原生色，保持不变。
- 顶部按钮仍使用 `HGGlassCapsule/HGGlassCircle` 与 `PressableStyle`，保留原生玻璃和按压反馈。
- 验证：构建零告警零错误；行为门禁 B340、B341 通过；版本保持 0.3.7（43）。

---

## 0.3.7（43）同版本第十轮：液态玻璃核查、按钮反馈与封面 HTTP 降级

- 玻璃：`HGGlassCircle` / `HGGlassCapsule` 在 iOS 26 走 `.glassEffect(.regular.interactive())`，低版本走 `.ultraThinMaterial`；`GlassCard` 走系统 `.glassEffect(.regular)`，卡片本身不额外加交互玻璃，避免嵌套材质发灰。
- 按压：`HGPressStyle` 统一为缩放 0.93 + 透明度 0.76 + 轻触感；顶部线路、分类/排行/专题、重试、展开/收起、全部、自定义、线路行与删除按钮均已有反馈。线路行改为“外层 Button + 右上角独立删除 Button”，不再用裸 `onTapGesture`。
- 返回：黄果首页与详情页都挂 `HGNativeSwipeBackEnabler` + `MOMFullScreenSwipeBack`；公共手势改为 24pt 起始阈值的 pan，`cancelsTouchesInView = true`，滑动手势不会在抬手时触发海报 `NavigationLink`。左边缘 22pt 仍让给系统返回。
- 封面：`coverURL` 对 `pic.hfdqcn.cn` 等确认支持 HTTP 的封面域降级到 HTTP；`coverMirrorHost` 增加 `pic.hfdqcn.cn → pic.ksfwni.cn`。`HGImageLoader` 的持久化键改为“URL path”，不再被签名参数或镜像域名变化打穿。
- 顶部按钮：分类/排行/专题/线路全部 `Color.primary`，不随冷启动随机强调色变化。
- 验证：构建成功；行为门禁 406/0；新增 B366 统一按压、B367 线路移入顶部、B368 操作栏去文字。
- 未真机：iOS 26 `glassEffect` 在真实壁纸上的对比度；线路行外层 Button 与右上角删除 Button 的命中区竞争；HTTP 封面在部分运营商网络下是否被劫持。

---

## 0.3.7（43）同版本第十一轮：直连优先与网关会话隔离

- 日志中同一 m3u8 在约 2 秒内创建了两个网关会话（`a638e591`、`60aa4b37`），旧实现 `proxyURL(for:)` 使用全局 `LeaseTokenStore.current` 重写播放列表，后创建的会话会覆盖前一个会话的 token，播放列表/分片可能带着不属于该会话的 token 回源。
- 旧实现只给播放器本地 `127.0.0.1` 网关一条源；一旦 iOS 27 的 AVFoundation 对回环 HLS 的请求失败，整条内容没有第二条可播线路。
- 修复：
  - `HGHLSGateway` 的 `fetch / rewritePlaylist / rewriteURIAttributes / proxyURL` 全程显式传递当前请求的 `token`，删除全局 `LeaseTokenStore`，不同 lease 不再串线。
  - `HGPlaybackPlanBuilder` 返回两条源：第一条是带 `HGService.mediaHeaders` 的远端签名 m3u8 直连，第二条才是本地网关 lease；直连失败时播放器按既有 `sources` 顺序自动换到网关。
- 实网核验：同一签名 m3u8、AES key、首个 TS 分片经 curl 分别返回 200 / 200 / 200；仅能证明源站可达，不等同于 iOS 真机 AVPlayer 已出画面。
- 未真机：iOS 27 上直连 HLS 的 AES key 请求、跨域签名过期、网关回环请求与 30 秒 watchdog 的真实表现。

## 2026-12-15 23:30 “仍然无法播放”的新根因与修复（0.3.7 / 43）

### 根因 1：详情页只预检第一条源

`HGDetailStore.play(episode:)` 旧实现：

```swift
guard let first = plan.sources.first,
      await MOMPlaybackPreflight.firstFrame(url: first.url, timeout: 6) else {
    toast = "线路暂未出画面，请重试或切换线路"
    return
}
```

计划里第一条是“黄果直连”，第二条是本地 HLS 网关。只要直连 6 秒内没有解出首帧，方法就直接回详情页，**网关兜底完全不会被执行**。用户看到的是“点了没反应/无法播放”，不是网关不可用。

修复：对所有 source 并发预检，带各自的 `headers`，超时从 6 秒放宽到 12 秒（HLS 首个分片需要更多时间）；胜出的 source 排到 `preparedPlan` 第一位，再把整个计划交给播放器。日志新增：

- `[Huangguo] 播放预检 source=... ok=true/false url=...`

### 根因 2：网关启动失败会连带否掉直连

`HGPlaybackPlanBuilder.make` 旧实现 `guard let lease else { throw HGError.network("本地播放网关未就绪，请重试") }`。端口占用、回环监听失败、iOS 27 拒绝本地 HTTP 时，即使远端签名 m3u8 完全可用，整个计划也会直接抛错。

修复：网关改为可选源。`lease` 为空时只返回“黄果直连”，并写日志 `本地 HLS 网关未启动，本次只使用直连线路`；不再让网关故障阻断直连。

### 直连链路实测

用日志中的真实签名地址直接请求：

- m3u8：HTTP 200，17,331 字节，`#EXT-X-KEY:METHOD=AES-128`
- AES key：HTTP 200，16 字节
- 首个 `.ts` 分片：HTTP 200，829,472 字节

说明远端 HLS/CDN 本身可访问；此前失败点在客户端“只测第一条 + 网关强依赖”，不是上游资源失效。

### 仍需真机确认

本轮是静态门禁 + 构建验证；AVPlayer 在 iOS 27 真机上的首帧行为仍需安装新包后看日志中的 `播放预检` 结果。若直连与网关都返回 `ok=false`，日志会给出两条 source 的具体 URL，可继续定位是 AES key 请求头还是本地回环问题。

## 2026-12-15 23:45 取消详情页预检 + 移除本地网络网关（0.3.7 / 43）

### 真机日志结论

最新日志（23:37:40 启动，已是 23:33 包）显示：

- `[Huangguo] HLS 网关已启动 127.0.0.1:61381`
- `播放预检 source=黄果直连 ok=false`
- `播放预检 source=黄果线路 ok=false`

远端 m3u8 用 curl/ffprobe 实测是 200、可识别为 HLS、时长 660 秒；两条预检都返回 false，说明 `AVPlayerItemVideoOutput` 首帧检测在真机 HLS 上不可靠，不是源不可用。预检把可播内容挡在详情页，是“点播放没反应”的直接原因。

### 修改

- `HGDetailStore.play` 删除全部 `MOMPlaybackPreflight`，构建出 plan 后直接 `playback = ...` 进播放器，由播放器真实起播和失败换源。
- `HGPlaybackPlanBuilder.make` 不再创建 `HGHLSGateway` 租约，只返回远端签名 m3u8 的“黄果直连”源。
- 因此黄果播放不再绑定 `127.0.0.1` 本地监听。

### 本地网络权限

首启权限弹窗来自 `NetworkPermissionPrimer` 的 `NWBrowser`，不是系统无故弹出；已删除该文件和 `RootShell` 调用，并从 `Info.plist` 移除 `NSBonjourServices` / `NSLocalNetworkUsageDescription`。黄果网关也不再启动，正常播放路径不会触碰本地网络。

## 2026-12-16 00:08 黄果封面与起播速度优化（0.3.7 / 43）

### 日志现象

黄果封面单张是 3.5MB 左右的 AES 加密 PNG；旧实现每次加载 14 张预热，且没有并发去重，弱网下会把带宽打满，封面和详情都慢。

### 修改

- `HGImageLoader` 增加 inflight 合并：同一封面被列表、预热、详情同时请求时只下载一次。
- 预热上限 14→4，预热并发改为最多 2 路；专题 8→3，排行 10→4。
- 解密后统一用 ImageIO 降到 900px 并编码 JPEG（质量 0.82）再进内存/磁盘缓存；原 3.5MB PNG 解码内存约 6MB，列表十几张会明显卡顿。
- 图片下载与降采样放到 `Task.detached(priority: .utility)`，不阻塞主线程。
- 播放器预缓冲 4s→1.5s，起播不再等待大缓冲。


## 2026-12-16 00:45 黄果播放链路按 5.1 回环网关重新接通（0.3.7 / 43）

### 根因

- 上一轮为了消除本地网络权限弹窗，把 `HGHLSGateway` 从黄果播放路径移除，`HGPlaybackPlanBuilder` 只返回一条远端签名 m3u8。真机日志因此只有 `播放点击（无预检）... sources=1`，后面没有播放器成功日志。
- 远端 m3u8 本身能 200 返回，但 AVPlayer 直接请求 m3u8 时不会带黄果防盗链所需的 Referer/UA/Cookie，也不会改写播放列表里的 key/分片地址；失败时播放器只能拿到一条直连源，没有换源空间。
- `HGHLSGateway` 的 TLS 回退分支写在 `guard let http = response` 之后。TLS 握手失败（-1200）通常没有 `HTTPURLResponse`，代码直接返回 502，5.1 的 `tp1–tp8.adjykj.com` HTTP 明文回源永远执行不到。

### 修改

- `HGPlaybackPlanBuilder.make` 恢复 5.1 式链路：先 `HGHLSGateway.shared.lease` 取得 `127.0.0.1` 的回环播放地址，作为第一源；远端直连作为第二源兜底。租约在 `Task.detached` 中启动，不阻塞主线程。
- `HGHLSGateway` 只绑定 `127.0.0.1`：同时设置 `requiredInterfaceType = .loopback` 和 `requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)`，避免被 iOS 当成“查找本地网络中的设备”而弹权限框。
- 播放列表相对路径以 HTTP 最终响应 URL 为基准；`#EXT-X-KEY`、`#EXT-X-MAP`、分片 URI 统一改写成网关地址；网关回源带 `HGService.mediaHeaders` 的 Referer/UA/Cookie。
- 修复 TLS 错误判断顺序：先判 `error`，命中 `-1200/-1201/...` 时对 `tp1–tp8.adjykj.com` 切同 host 的 HTTP 明文回源，再判 HTTP 状态码。
- 播放计划日志新增 `黄果播放计划：网关 lease=...` / `网关未就绪，仅远端直连`，下一份日志可以直接判断网关是否启动。

### 验证状态

- 静态构建通过，行为门禁 432 通过 / 0 失败。
- **未真机验收**：网关回环监听、iOS 27 的 AVPlayer 对本地 HTTP 的接受度、adjykj HTTP 回源是否真正命中，都要安装新包后看日志。
- 已知仍为简化版：没有完整搬 5.1 的 POSIX socket EAGAIN 重试、CFReadStream 明文请求和全部重定向策略；如果真机仍失败，下一轮按 `PeachPlaybackLoopbackGateway.m` 补齐这三项。

## 2026-12-16 01:15 黄果仍无法播放：对照 5.1 补 TLS 1.2 上限与回源重试（0.3.7 / 43）

### 日志结论（上一轮修复无效的原因）

00:57 诊断日志显示回环网关已启动并租约成功（`HLS 网关已启动 127.0.0.1:56066`、`黄果播放计划：网关 lease=... sources=2`），但 AVPlayer 载入网关地址 0–1 秒即 `code=-1008 http=-16848`；直连 `https://yd-lphu-hls.tjyyjk.cn/...m3u8` 同样是 `code=-1200`。这不是网关未启动，而是网关回源到 `tjyyjk.cn` 与直连一样在 TLS 握手阶段失败，网关把上游失败包装成 502 后 AVPlayer 报 -1008。

### 对照 5.1 的差异与修改

- 5.1 `PeachPlaybackLoopbackGateway.m` 创建 `NSURLSessionConfiguration` 时对黄果上游强制 `TLSMaximumSupportedProtocolVersion = tls_protocol_version_TLSv12`（注释写明是黄果旧 CDN 兼容措施，JavDay 才放开 TLS 1.3）。MOM `HGHLSGateway` 之前用默认配置，iOS 27 会尝试 TLS 1.3，正好导致 -1200。本轮补上 `configuration.tlsMaximumSupportedProtocolVersion = .TLSv12`。
- 网关回源增加失败日志 `HLS 网关回源失败 host=... scheme=... code=...`，下一份真机日志可直接看到上游错误码。
- TLS/连接类错误先同 host 重试一次；仍失败则把同 host 的 HTTPS 降级为 HTTP 明文回源（不限于 `adjykj.com`，同样覆盖 `tjyyjk.cn`；`Info.plist` 已有 `NSAllowsArbitraryLoads`），重定向/相对路径仍以最终响应 URL 为基准。

### 验证状态

- 静态构建通过，行为门禁 432 通过 / 0 失败。
- **未真机验收**：`tlsMaximumSupportedProtocolVersion = .TLSv12` 是否让 `yd-lphu-hls.tjyyjk.cn` 握手成功、明文兜底是否被 CDN 接受，需要安装新包后看 `[Huangguo]` / `[Player]` 日志。

## 2026-12-16 08:03 黄果仍无法播放：补齐 5.1 直连资源加载器（0.3.7 / 43）

### 日志与 5.1 差异定位

- 最新 app.log（07:54:16）显示：
  - 网关成功创建 lease，远端 `yd-lphu-hls.tjyyjk.cn/...m3u8`；
  - 回环网关回源 `tp2.hfdqcn.cn` / `tp1.hfdqcn.cn` 全部报 `NSURLError -1200`（TLS 握手失败），同 host 重试后切 HTTP 明文仍失败，10 秒后被播放器起播看门狗判 408；
  - 第二路“黄果直连”AVPlayer 直接请求同一 m3u8 也报 -1200。
- 5.1 `PeachHuangguoPlayerViewController.m` 2.70 注释已写明：回环网关的 URLSession 在真机访问 `tp*` 分片域会 TLS 全家族 -1200（播放列表域正常），必须切回 `PeachHuangguoResourceLoader`：播放列表经 URLSession 改写为 `peachhg://` 代理地址，分片/密钥通过 302 带 Referer/Cookie/UA 交还 AVFoundation 原生 HLS 栈，原生栈取分片从不触发该故障。
- MOM 此前只有“网关 + 裸 AVPlayer 直连”，没有 5.1 的 `PeachHuangguoResourceLoader` 直连回退，所以两路都失败。
- 实网复核：同一 m3u8 的 `tp1.hfdqcn.cn` 密钥与分片在云主机 HTTPS/HTTP 均 200（分片 2,604,000 字节），说明不是源站或签名失效，而是真机 URLSession 到该分片域的 TLS 链路问题。

### 修改

- 新增 `Sources/MOMHuangguo/HuangguoHLSResourceLoader.swift`：移植 5.1 `PeachHuangguoResourceLoader` 链路。
  - `momhg://` 自定义 scheme 保留原 host/path/签名 query，仅附加 `momhg_scheme` / `momhg_playlist` 标记。
  - 播放列表由本机 URLSession（TLS 1.2 上限）带 `HGService.mediaHeaders` 回源并改写 `#EXT-X-KEY`、`#EXT-X-MAP`、子播放列表、所有分片 URI 为 `momhg://`。
  - 分片/密钥通过 `loadingRequest.redirect` + HTTP 302 交还 AVFoundation 原生栈。
  - 支持重定向、偏移读取、取消清理、4MB 播放列表上限与 HGLog 诊断。
- `Sources/MOMHuangguo/HuangguoPlayerView.swift`
  - 播放计划改为：`黄果直连资源加载器` → `黄果 HLS 网关` → `黄果直连`，避免先撞网关 10 秒超时才回退。
- `gates/behavior_gate.sh`
  - 新增 B388–B392：加载器类、播放列表改写、302 交还、优先顺序、TLS 1.2。

### 验证状态

- 源码质量门禁 12 通过 / 0 失败；行为门禁 448 通过 / 0 失败；构建 0 warning，未签名 IPA 5,310,500 字节，MD5 `c1429fa4233c90be6829b51b0b416f6f`。
- **未真机验收**：新包安装后需确认日志出现「黄果资源加载器播放列表已改写」且不再出现 `tp*.hfdqcn.cn -1200`，视频正常起播；若原生栈仍报错，再补 5.1 网关侧 CFNetwork HTTP 明文兜底。

## 2026-12-16 08:20 对照黄果完整移植版本（HGhubX 插件 1.0.13）补齐播放链路（0.3.7 / 43）

### 对照结论：为什么“完整移植版本”能播，MOM 仍失败

1. **播放地址解析少一层兜底**：插件 `playback()` 先 `POST /api/videos/{id}/episodes/{ep}/playback`，取不到地址且不是显式锁定时，再走旧版 `GET /api/videos/{id}/play?ep={ep}&page_texts=0`；字段除 `video_url` / `streams.main` / `video_url_hevc` 外还检查 `streams.hevc`。MOM 只发主 POST，也只认前三个字段。
2. **加密网关重试次数不足**：插件 `rawEdgeCall` 最多 3 次尝试，遇 400/401/403、409 replay、seq 冲突、响应信封 `error` 或解密不匹配时自动 refresh / ephemeral 会话重试；MOM 只在 `session_expired` 时重试 1 次，并发解析播放地址时容易直接失败。
3. **真正的播放差距在媒体传输层**：HGhubX 宿主不会把播放列表/分片 URL 直接交给 iOS 系统 TLS 栈，而是统一经本地回环代理由 Rust HTTP 栈回源，所以 `tp*.hfdqcn.cn` 在它那里能正常取到；MOM 网关的 URLSession 对 `tp*` 必报 -1200，之前尝试的“同 host 改 HTTP”仍走 URLSession，签名安装后 ATS 例外不生效又被拦，日志里看不到任何明文成功记录。
4. **5.1 的对应兜底没有完整搬过来**：`PeachPlaybackLoopbackGateway.m` 2.72 R5 明确写了 `tp1–tp8` 节点域 TLS 被 SNI 重置时走 **CFNetwork 底层 HTTP 明文**（`PeachLoopbackPlainHTTPGET`，绕开 ATS），MOM 此前只做了 URLSession 明文降级，等于没降级成功。

### 修改

- `HuangguoService.swift`
  - `resolvePlayback` 增加插件同款旧 GET `/play?ep=&page_texts=0` 兜底、`streams.hevc` 与 `qualities` 候选、显式锁定响应判定（锁定直接报出原因，不误走旧接口）。
  - `encryptedCall` 对齐插件 3 次尝试：400/401/403、409 replay、seq 冲突、信封 `error`、解密失败时按“会话失效 refresh / 其余 ephemeral”重试；传输 404/405 回退 legacy。
  - `encryptSession` 在锁内读取最新缓存 session 再递增 seq，避免并发请求拿到同一序号。
- 新增 `HuangguoPlainHTTP.swift`
  - 用 Network.framework `NWConnection` 原始 TCP 手写 HTTP/1.1（不经 URLSession / ATS），只保留原 host/path/签名 query、只降 scheme 为 http。
  - 手动跟随 301/302/303/307/308（≤6 跳、防成环）；`tp1–tp8` 节点域即使被 302 到 https 也强制回 http。
  - 支持 `Range` / 206 透传、`Content-Type` / `Content-Range`、Content-Length 与 chunked 解析、64MB 上限、连接 15s/读取 30s 超时。
- `HuangguoHLSGateway.swift`
  - 网关切 HTTP 明文时改走 `HGPlainHTTP`（不再用会被 ATS 拦的 URLSession）；首次 TLS 失败后把 host 记入 `plainHosts`，后续该 host 的分片/播放列表直接走明文，避免每片重复撞 -1200。
  - 明文成功/拒绝、上游状态、字节数写 `HGLog`，真机日志可直接确认。
- `HuangguoHLSResourceLoader.swift`
  - 播放列表 URLSession TLS 失败（-1200/-1007/-1022 等）时增加 `HGPlainHTTP` 明文兜底，再进入原有 `momhg://` 改写与 302 分片交还流程。
- `HuangguoPlayerView.swift`
  - 恢复 5.1 主次顺序：`黄果 HLS 网关`（URLSession TLS 1.2 + 明文兜底）→ `黄果直连资源加载器` → `黄果直连`。
- `gates/behavior_gate.sh`：新增 B393–B404（旧 GET 兜底、hevc、显式锁定、3 次重试、ephemeral、最新序号、TCP 明文通道、tp1–tp8 识别、网关/加载器明文兜底、网关主链路优先）。

### 验证状态

- 源码质量门禁 12 通过 / 0 失败；行为门禁 460 通过 / 0 失败；构建 0 warning / 0 error；未签名 IPA 已重打包。
- **未真机验收**：需安装新包后确认日志出现「HLS 网关 HTTP 明文回源成功 host=tp1.hfdqcn.cn status=206/200」或「黄果资源加载器播放列表 HTTP 明文回源成功」，且视频正常起播。

## 2026-12-16 08:35 黄果仍无法播放根因定位：系统 DNS 被劫持，改用 DoH + 固定 IP（0.3.7 / 43）

### 最新真机日志证据（08:24:41–08:25:37）

- 播放地址解析本身正常：详情 id=19541 / id=117 都解析成功，sources=3，网关都拿到 playable m3u8（28262 / 33038 字节，`#EXTM3U` 合法）。
- 网关回源播放列表成功，但分片/密钥回源异常：
  - `yd-lphu-hls.tjyyjk.cn` HTTPS 两次 `-1202`（证书不受信），切 HTTP 明文后拿到真实播放列表 28262 字节；
  - `tp2.hfdqcn.cn` / `tp1.hfdqcn.cn` HTTPS 全部 `-1200`，HTTP 明文却返回固定 `status=200 bytes=11545`；两条完全不同的视频、tp1 与 tp2 两个 host 都精确返回 11545 字节——不是源站 key（实测 16 字节）也不是分片（实测约 3MB），而是网络链路返回的固定拦截页（未携带源站 Content-Type）。
  - 网关把 11545 字节拦截页当成二进制资源返回给 AVPlayer，随后 10 秒无有效分片被 MOM.Player 判 408。
- 资源加载器路径同样：`yd-lphu-hls` 播放列表明文回源并改写成功（28262→33374），但分片/密钥仍 302 回原 https 域交还 AVFoundation，立刻 `CoreMediaErrorDomain -19156`；直连报 `-1202`。
- 云主机核验源站正常：新拉 m3u8 28262 字节，`crypt.key` 200 / 16 字节二进制，`.ts` 200 / 2,997,664 字节，Range 206 正常。
- 与可正常播放的 HGhubX（插件 1.0.13 + Rust 宿主）对照：HGhubX `src-tauri/src/media_dns.rs` + `net_pool.rs::PinnedDnsResolver` 在连接失败时用 `https://dns.alidns.com/resolve`（DoH）解析真实 IP 并固定直连，`mcp` 网络里系统 DNS 返回的 `tp*.hfdqcn.cn` / `yd-lphu-hls` 被换成了不可信节点（HTTPS 证书/握手失败、HTTP 返回固定拦截页）。MOM 之前所有通道（URLSession、NWConnection(host:)）都被系统 DNS 解析带偏，所以上一轮“TCP 明文 HTTP”只绕开了 ATS，没有绕开 DN 劫持。

### 本轮修改

- `HuangguoPlainHTTP.swift`（整文件重写）
  - 新增 `HGDoH`：先查 `https://dns.alidns.com/resolve`（JSON，type=A），失败回退 `https://doh.pub/dns-query`；过滤私网/保留 IPv4，按 TTL 缓存 60–300 秒；失败才回退系统 DNS。
  - `NWConnection` 直接用 DoH 返回的真实 IP 建连，HTTP `Host` 头仍写原域名；每个候选 IP 失败或返回拦截页自动换下一个（最多 3 个 + 系统 DNS 兜底）。
  - 新增响应语义校验：播放列表必须 `#EXTM3U`，二进制资源拒绝 `text/html` / `<!doctype html>` / `<html>`；不合法时把 `status/bytes/type/preview` 写入错误日志，绝不把 11545 字节拦截页当分片喂 AVPlayer。
  - 连接超时收紧到 4s、单次读取 20s，避免某个坏 IP 拖过播放器 10s 看门狗。
- `HuangguoHLSGateway.swift`
  - 对 https 播放列表/分片改为 **DoH + 固定 IP 的 HTTP 明文优先**（`fetchPlain`），失败才走 URLSession HTTPS 兜底；日志输出 `ip/type/bytes`，可直接确认是否命中真实 CDN。
  - 新增共享 token `shared` 与 `proxyURLForResource(_:)`，让资源加载器也能把子资源交回本机网关。
- `HuangguoHLSResourceLoader.swift`
  - 播放列表改写时，所有 key / 分片 / 子播放列表直接改写为本机网关地址 `http://127.0.0.1:<port>/shared/<base64url>`；AVFoundation 不再直连黄果域，也不再依赖原生 TLS 栈，彻底消除 -19156。
  - 播放列表明文兜底增加 `expect: .playlist` 校验，日志带 DoH `ip`。
  - 极端兜底 302 不再指向原 https 域，改指本机网关或明文地址。
- `gates/behavior_gate.sh`：新增 B405–B414（DoH 阿里/腾讯、公网 IPv4 过滤、固定 IP 建连、拦截页校验、#EXTM3U 校验、网关 DoH 优先、子资源共享代理、加载器子资源回本机网关）。

### 验证状态

- 源码质量门禁 12 通过 / 0 失败；行为门禁 470 通过 / 0 失败；构建 0 warning / 0 error；未签名 IPA 5,353,834 字节，MD5 `526f493b836b24181a62b682d736cde3`。
- 静态核验（云主机模拟同样的 DoH 请求）：`dns.alidns.com` 对 `tp2.hfdqcn.cn` 返回真实节点，直连 DoH IP + `Host: tp2.hfdqcn.cn` 取得 16 字节 key、206 分片正常。
- **未真机验收（必须显性标记）**：DoH 结果在用户当前蜂窝/Wi-Fi 网络下能否拿到可直连的真实 CDN IP、AVPlayer 能否在 10 秒内拿到首个分片起播，需要安装新包后看日志 `DoH 解析成功 host=...`、`HLS 网关 HTTP 明文回源成功 host=... ip=...` 与 `[Player]` 首帧；若 DoH 请求本身被拦，日志会出现「DoH 解析失败」可继续换 DoH 端点/本地映射。

## 2026-12-16 08:53 黄果仍失败根因（第二轮）：DoH 只试前 3 个 IP + 并发请求各自解析，密钥成功但分片卡死（0.3.7 / 43）

### 最新真机日志证据（08:42:30–08:44:33）

- 相比上一版，DoH 链路已打通一半：`yd-lphu-hls.tjyyjk.cn` 经 DoH IP `117.185.125.188` 稳定拿到 `28262` 字节真实 m3u8；`tp2.hfdqcn.cn` 在 08:44:27 经 DoH 拿到 `139.177.246.200` 后成功取到 `16` 字节 `crypt.key`（`binary/octet-stream`）。
- 但日志中 DoH 成功只记录/尝试 3 个 IP：`120.255.58.89/.90/.92/.94`、`223.108.8.169/.175` 全部连接失败，随后回退系统 DNS `183.192.65.101`，返回固定 `status=200 bytes=11545 type=text/html` 拦截页。实际 DoH 应答（云主机实测 alidns/doh.pub）每个域名返回 9+ 条 A 记录；上一版 `candidateIPs` 写了 `ips.prefix(3)`，把后面的可用节点（如 `139.177.246.x`）全部截掉，只有轮转到前 3 位时才偶然成功。
- 08:44:23 会话 `e89eed26` 同时发起 **2 个** `tp2.hfdqcn.cn playlist=false` 请求（key + 分片/init）；只有 1 个拿到 `139.177.246.200` 并在 08:44:28 返回 16 字节 key，另一个因各自并发 DoH 拿到坏 IP 列表（或解析超时回退系统 DNS 拦截页）一直卡到 08:44:32 触发 `MOM.Player code=408`，期间没有任何分片成功日志。08:44:31 新会话 `17db482b` 同样成对发起 2 个请求，日志在 08:44:33 截断。
- 结论：上一轮修复不是完全无效，而是被 **`prefix(3)` 截断 + 并发请求非 single-flight 各自解析到不同 IP 池** 抵消；DoH 应答本身有可用 IP，但当前实现没有把全部候选试完，也没有把验证成功的 IP 固定给后续 key/分片复用。

### 本轮修改（整文件重写 `HuangguoPlainHTTP.swift`）

- `HGDoH`：
  - **双 DoH 并行**（`doh.pub` + `dns.alidns.com`），合并去重最多 10 个候选 IP，不再 `prefix(3)`；
  - **single-flight**：同一 host 的并发解析进入每 host 串行队列，共享同一份 IP 池，key 与分片不再各拿各的 IP 顺序；
  - **可用 IP 固定**：任一 IP 返回通过语义校验的响应后调用 `markWorking(host:ip:)`，把它提到缓存首位并写 `workingIPs`，后续请求优先直连；
  - `refreshSync`：本轮候选全部失败时强制重新 DoH 一次（防 DNS 轮转池变化）。
- `HGPlainHTTP`：
  - 新增 **并行 TCP 预探测** `reachableIPs`（1.2s 超时），一次性过滤拒连/黑洞 IP，避免逐个等 3s 连接超时拖过播放器 10 秒起播门；
  - 每个候选 IP 失败都记录 `黄果明文候选失败 host=... ip=... detail=...`，TCP 预探测记录可达/丢弃数量；
  - 成功回源后 `markWorking` 固定 IP；若全部 DoH IP 失败自动刷新一次再试；仍失败才 HTTPS 兜底。
- `gates/behavior_gate.sh`：新增 B415–B422（双源并行、single-flight、全量候选、可用 IP 回填、候选失败日志、TCP 预探测、失败自动刷新、可用 IP 优先）。

### 验证状态

- 源码质量门禁 12 通过 / 0 失败；行为门禁 478 通过 / 0 失败；release 构建 0 error；未签名 IPA 5,363,365 字节，MD5 `01a908b1d7cae223f8f6a1d4882f13c9`（以实际 `ls` 为准）。
- 静态验证：云主机用 `dns.alidns.com` / `doh.pub` 查询 `tp1/tp2.hfdqcn.cn` 均返回 9+ 条 A 记录，证明 DoH 端不是只给前 3 个 IP；旧代码截断后只能靠轮转碰运气。
- **未真机验收（必须显性标记）**：新包能否在用户当前网络下于 10 秒内完成 key + 首个分片起播，需安装 0.3.7 (43) 新包后看日志：`黄果明文 TCP 预探测 host=tp... 可达=... 丢弃=...`、`DoH 固定可用 IP host=...`、`HLS 网关 HTTP 明文回源成功 host=tp... bytes=<大数> isPlaylist=false` 与 `[Player]` 首帧/播放状态。

## 2026-12-16 09:12 黄果仍失败根因（第三轮）：分片整段缓冲 + DoH/预探测耗时耗尽 10 秒起播门（0.3.7 / 43）

### 最新真机日志证据（08:57:58–08:58:48，63 行）

- DoH 改造已经生效：
  - `yd-lphu-hls.tjyyjk.cn` 拿到 `117.185.125.188`，m3u8 正常（13569 / 4461 字节）；
  - `tp2.hfdqcn.cn` 合并 10 个候选，`doh.pub=[139.177.246.200,196,197,198]`、`alidns=[120.255.58.92,90,89,88]`，成功用 `139.177.246.200` 取到 16 字节 `crypt.key`；
  - `tp1.hfdqcn.cn` 同样合并 10 个候选，成功用 `139.177.246.197` 取到 16 字节 key。
- 但每条播放链路都是同一模式：**key 成功后再无任何分片成功日志，10–11 秒后 `MOM.Player code=408`**（08:58:12 载入网关线路 → 08:58:23 408；08:58:44 载入新视频 → 08:58:48 日志截断时也只到 key）。上一版日志同样是 key 成功、0 分片。
- 时间账：
  - 08:58:12 网关开始解析 yd，08:58:15 才成功（等待慢的 HTTPS DoH 端点约 3 秒）；
  - 08:58:16 tp2 key/分片请求同时到，08:58:19 才解析成功（又 3 秒）；
  - 上一版还插入了 1.2 秒 TCP 预探测（日志确认 120.255.58.x 实际 TCP 可达，只有 HTTP 返回错误页，预探测无效纯耗时）；
  - 10 秒起播 watchdog 到 08:58:23 只剩 2–3 秒，而网关 `fetchPlain` 用 `HGPlainHTTP.get` **把整段 2.9MB `.ts` 下载完才一次性返回给 AVPlayer**，AVPlayer 在 408 前连第一个分片字节都没收到；切换资源加载器线路后同样整段缓冲，继续失败。
- 结论：前两轮修的是“拿到正确 IP 和 key”，但播放链路仍卡在 **网关整段缓冲** 和 **起播关键路径耗时 > 10 秒**；不是账号/签名/解密问题。

### 本轮修改

- `HuangguoPlainHTTP.swift`
  - 新增 `HGPlainHTTP.stream(...)` / `streamHop(...)`：分片（以及 key）上游响应头 + 首块数据到达即校验（非 HTML/非拦截页）并回调 `onHead/onBody`，之后按块流式转发，不再整段缓冲；支持 `Content-Length`、`Transfer-Encoding: chunked`（原样透传 chunk framing）与连接关闭结束；Range/206 透传。
  - `HGDoH` 新增 **HTTP IP 直连 DoH** `http://223.5.5.5/resolve`（省掉系统 DNS + TLS 握手），与 `doh.pub`、`dns.alidns.com` 三路并行；首个有结果即 0.3 秒宽限返回（避免被慢端点拖 3 秒），晚到端点结果合并进缓存，`refreshSync` 用 `waitAll: true` 等全部结果；合并顺序 `doh.pub` 优先（真机可用 139.177.246.x 来自此源）。
  - `HGPlainHTTP.perform` 去掉无效 TCP 预探测，直接按候选顺序尝试；连接超时从 3 秒降到 2 秒；刷新用 `waitAll` 全量 DoH。
- `HuangguoHLSGateway.swift`
  - 所有非播放列表 GET 请求（key/分片）改走 `streamResource`：`HGPlainHTTP.stream` 一分片头就回写 AVPlayer，发送 `206/Content-Range`、`Content-Length` 或 `Transfer-Encoding: chunked`；流式失败且未发送响应头时自动转原缓冲回源/TLS 兜底。
  - 解析播放列表后立即对 true 媒体域（tp1/tp2…）做 DoH 预热 `HGDoH.resolve`（waitAll），让 key/分片请求直接命中合并后的 IP 池，不再各自现场等 DoH。
  - 增加客户端请求日志 `HLS 网关客户端请求 method/host/file/playlist/range`、404/403 拒绝日志、流式回源 `尝试/完成/失败` 日志（带字节数、状态码、range）。
- `gates/behavior_gate.sh`：新增 B423–B429（流式回源、首块校验、播放列表预热、HTTP DoH、waitAll 刷新、客户端请求日志、流式完成日志），B417 更新为 12 候选。

### 验证状态

- 源码质量门禁 12 通过 / 0 失败；行为门禁 485 通过 / 0 失败；release 构建 0 warning / 0 error；未签名 IPA 5,382,692 字节，MD5 `0f3cc55d0a727c7d8f43095be34d04b2`。
- **未真机验收（必须显性标记）**：新包是否能在 10 秒内起播，需安装后看日志出现 `HLS 网关客户端请求 ... file=...ts`、`HLS 网关流式回源尝试 host=tp...`、`HLS 网关流式回源完成 host=tp... bytes=<分片字节数>` 且 `[Player]` 进入播放/首帧；若仍失败，新日志会直接给出是候选失败、流式读取超时、客户端未发分片还是 AVPlayer 拒绝响应。


## 2026-12-16 09:30 第四轮：首次播放成功、后续全部 -1004（网关回环监听被系统回收）

### 真机日志证据（09:19:31–09:23:09）

- 09:19:41–09:19:44 视频 19541 **首次播放成功**：`HLS 网关客户端请求 ... 0.ts / crypt.key` → `HLS 网关流式回源完成 host=tp2.hfdqcn.cn status=200 bytes=16`、`bytes=2997664 error=none`。说明上一轮流式分片回源与 DoH 预解析已生效，播放 2.5 分钟无 408。
- 09:22:22 起视频 19516、19362、19351 全部在 AVPlayer 载入本机网关 URL 后 **立刻** `NSURLErrorDomain code=-1004`（连接被拒 `127.0.0.1:56086`），网关日志无任何 `HLS 网关客户端请求`；说明不是回源慢，而是 **56086 回环监听已不存在**。
- 回退线路 `momhg://` 播放列表明文回源成功并改写 6441→9344 字节，但立刻 `MOM.Huangguo.ResourceLoader code=1`：改写后的子资源全部指向已失效的 `127.0.0.1:56086`，网关不通则 loader 必败；直连 `https` 继续 `-1202`。
- 代码无任何 `HGHLSGateway.shared.stop()` 调用；`listener` 对象与 `port=56086` 仍在，但端口不再监听。最可能原因是 **视频播放期间 App 切后台/锁屏，iOS 回收了 NWListener 的 loopback 监听套接字**，而 `prepare()` 只判断 `listener != nil && port > 0` 就返回旧端口，从不探测、不重建。

### 本轮修改

- `HuangguoHLSGateway.swift`
  - 新增 `listenerHealthy` 状态与 `stateUpdateHandler` 的 `.failed/.waiting/.cancelled` → `markListenerUnhealthy`：监听失效时清空 `listener/port` 并打日志 `HLS 网关监听已失效，将在下次播放前重建`。
  - 新增 `ensureHealthy()`：每次 `lease(for:)` / `proxyURLForResource(_:)` 先 `prepare()`，再用 `probeLoopback(port:)` 对 `127.0.0.1:port` 做 0.6 秒超时的 TCP 探测；探测失败立刻 `restartListener()` 重建监听并记录 `HLS 网关回环探测失败，重建监听 127.0.0.1:<port>`，新会话/资源加载器自动使用新端口。
  - `prepare()` 只有在 `listener != nil && port > 0 && listenerHealthy` 时才复用；不健康旧监听会 `cancel()` 后重新 `startListener()`；`stop()`、启动失败分支同步复位 `listenerHealthy=false`。
- `gates/behavior_gate.sh`：新增 B430–B432，行为门禁 488 通过 / 0 失败。

### 验证状态

- 静态：源码质量门禁 12 通过 / 0 失败；行为门禁 488 通过 / 0 失败；release 构建 0 warning / 0 error；未签名 IPA 5,384,823 字节，MD5 `7bb00a47129fb242cd56f55a04626885`；源码 ZIP 2,649,248 字节，MD5 `e2282a48418deee430010188811592fa`。
- **未真机验收（必须显性标记）**：需安装新包后观察首次播放结束后锁屏/切后台再点第二个视频，日志应出现 `HLS 网关监听已失效，将在下次播放前重建` 或 `HLS 网关回环探测失败，重建监听`，随后出现 `HLS 网关已启动 127.0.0.1:<新端口>` 与 `HLS 网关客户端请求`、`HLS 网关流式回源完成`。

## 2026-12-16 09:48 第五轮：随机 10 条真实链路验证 + 起播预取与真实起播计时

### 真实链路验证（云主机，非真机）

- 从 `/newest/` 列表 64 条随机抽样 10 条，按 App 相同路径验证：dx150 加密详情/playback → DoH + 固定 IP HTTP 明文 → 播放列表 → 16B key → 首分片 + 第二分片 AES-128-CBC 解密 → MPEG-TS 0x47 连续同步。
- 第二轮抽样 `19351,18999,18816,18733,18966,18499,18995,19373,18564,19161`：**10/10 通过**，两个分片全部解密为合法 TS；首片 TTFB 194–595ms，播放列表 476–1625ms，`playlist+TTFB` 809–1936ms（中位约 1.0s）。首轮随机 10 条同样 10/10。
- 完整报告：`黄果10条随机视频验证报告-20261216.md`。**未真机验收**：云主机无法运行 iOS AVPlayer，需安装后以真机日志 `起播耗时` 为准。

### 本轮代码改动（为秒播与可观测性）

- `HuangguoHLSGateway.swift`
  - `lease(for:)` 创建会话后立即 `prefetchPlaylist(remote:token:)`，与播放器页面转场并行预取并改写播放列表，同时提前触发媒体域 DoH 预热。
  - 新增 `loadPlaylist` 播放列表缓存（TTL 25 秒、最多 12 条，按 lease token 键；shared token 带远程 URL）与在途请求合并 `playlistWaiters`，AVPlayer 请求到达时命中预取或加入同一在途回源，不再重复拉取。
  - 日志新增 `HLS 网关预取播放列表`、`HLS 网关播放列表预取完成`、`HLS 网关命中播放列表预取`。
- `MOMPlayerView.swift`：`measureStartupIfNeeded()` 不再在 `readyToPlay`（仅播放列表就绪）时记录，只在 `timeControlStatus == .playing` 真正起播时记录一次，修正此前日志 `起播耗时 0.04s` 的假数值。
- `gates/behavior_gate.sh`：新增 B433–B435，行为门禁 491 通过 / 0 失败。

### 构建与交付

- 源码质量门禁 12 通过 / 0 失败；行为门禁 491 通过 / 0 失败；release 构建 0 warning / 0 error。
- 未签名 IPA 5,392,577 字节，MD5 `07a16c6ed99530184dc2125d5842b38f`；源码 ZIP 见交付记录。
