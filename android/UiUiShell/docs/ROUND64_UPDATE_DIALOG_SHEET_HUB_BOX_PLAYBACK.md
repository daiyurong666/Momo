# 第六十四轮：检查更新弹窗、全站 Sheet 拖动、Hub/BOX 内置播放与 HLS 回环网关

日期：2026-12-31  
版本：0.4.4（build 8，同版本重建，未滚动版本）  
门禁：BH78（新增，正反夹具）

## 零、三张截图对应回归核对

- 图1（发现页 JAV 六个快捷入口图标偏小、文字偏大）：前一轮已修复为图标视觉 22pt、文字 10pt 紧凑字号，本轮 BH76/BH78 静态门禁继续拦截回退。
- 图2（视频时间线头部「分类 / 日历」胶囊图标文字发灰）：前一轮已恢复 `Color::label()` 默认自适应前景，本轮 BH77/BH78 继续拦截占位色/次级色回退。
- 图3（ONE 详情播放与下载图标发灰、心形为黑色）：前一轮已恢复默认自适应前景并去除下载压暗，本轮 BH77/BH78 继续校验。
- 本轮新增：检查更新弹窗与全站 Sheet 拖动、Hub/BOX 内置播放与 HLS 网关、季切换（详见下文）。

## 一、检查更新弹窗（图3 后续交互）

- `SettingsPageView.cpp`：设置页「检查更新」行改为 `openUpdateDialog(true)`，不再进入底部 `SheetKind::Update`。点击后无论结果如何都先显示独立居中 iOS 液态玻璃 Alert（`makeGlassSurface(28.0, false)`），并立即触发 `updateCheck`；检查中/有更新/已是最新/失败都在同一个弹窗里刷新状态与更新内容（ScrollView 限高滚动）。
- 弹窗主按钮随状态变化：立即检查 → 正在检查… / 立即下载更新 / 正在下载 N%（进度条同步） / 立即安装 / 重新检查。下载进度、错误全部留在弹窗内展示。
- 弹窗下方新增「取消」「后台下载」两个按钮：
  - 下载中「取消」→ `updateCancel`：`SettingsViewModel.cancelUpdateDownload()` 递增 generation 取消协程、复位下载状态并删除 `UiUiShell-update.apk.part` 临时分片文件，随后关闭弹窗。
  - 下载中「后台下载」→ `updateBackground` 后关闭弹窗；`updateBackgroundRequested=true` 时下载在后台继续，完成后只提示「点按检查更新即可安装」，不自动调起系统安装；非后台下载仍保持原自动调起安装逻辑。
  - 「后台下载」仅在下载中可点；非下载态文字保留禁用态。
- 系统返回键在弹窗打开时优先走 `closeUpdateDialog(true)`（下载中自动转后台），不会退出设置页。

## 二、全站 Sheet 卡片拖动

| 卡片 | 实现 | 手势行为 |
| --- | --- | --- |
| 设置页通用 Sheet（任务中心/播放/备份/图标/统计/流量/凭证/旧更新） | `SettingsPageView.cpp` `sheetHandle` + `addPan` | 顶部 44pt 热区跟手上拖展开/下拖；下拖超过阈值或快速下扫关闭 |
| 发现/订阅 ONE 弹层（合集/日历/专题/剧集/评论） | `DiscoverSubscriptionPages.cpp` `oneSheet` 顶部 `dragArea` | 同上 |
| 订阅「导入订阅」底部 Sheet | 新增 `attachSheetTopDrag`，带 grabber | 顶部 44pt 热区跟手，下拖 > 90pt 或速度 > 620 关闭（busy 时拦关闭） |
| 订阅「站点验证与 Cookie」底部 Sheet | 同上 | 同上 |
| 发现账号面板（ONE 账号/速度、115/PikPak 账号） | 新增 `attachSheetTopDrag`（居中面板） | 顶部 40pt 热区下拖跟手，松手回弹或超阈值关闭（busy 时拦关闭） |
| 删除确认弹窗 | `deleteOverlay` | 属 iOS Alert 样式确认框，不参与 Sheet 拖动，保留取消/删除按钮 |

`attachSheetTopDrag` 使用 `weak_ptr` 持有 panel/owner，避免 dragArea → lambda → panel 的循环引用；拖动中只改 panel frame，不重建内容；取消/失败回弹到原位置。

## 三、Hub/BOX 内置播放链路与 HLS/分片器

### 1. 订阅页内置播放器（不再交外部播放器打开）
- `SubscriptionViewModel.kt`：`playerOpen/playerTitle/playerSubtitle/playerPaused/playerLoading/playerError` 状态；`FlashPlayerController` 单实例复用；`playerFrameListener`/`playerProgressListener` 直推帧与进度；事件 `playerClose`/`playerTogglePause`/`playerSeek|ms`/`playerRetry`；失败自动切下一条候选线路；离开订阅 Tab/页面销毁时关闭并释放。
- `DiscoverSubscriptionPages.cpp`：订阅页新增全屏 `playerOverlay`（UiUi `makeGlassCard` 液态玻璃控件）：返回/关闭、标题副标题、中央播放/暂停键、加载态、错误文案+重试、底部时间与可点按/拖动进度条；`presentPlayerFrame` 复用 `DiscoverFrameImageSource` + `uiui::Image::fromSource`；`setPlayerProgress` 原地更新进度，不重建页面。
- JNI/宿主全链路：`UiUiNative.presentSubscriptionFrame` / `setSubscriptionPlayerProgress` → `UiUiShell.cpp` → `DiscoverSubscriptionPages.h/.cpp` → `UiUiShellHost.pushSubscriptionFrame/pushSubscriptionProgress` → `MainActivity` 绑定 listener；`ShellRootViewController.cpp` 订阅播放器打开时隐藏底栏；`MainActivity` 将 `ShellTab` 变化同步给 `SubscriptionViewModel.onSelectedTabChanged`。

### 2. BOX 播放
- `BoxWebRuntime.play()` 返回的每条线路（url / manifest / baseUrl / headers）全部注册到 `BoxLoopbackGateway`，按返回顺序成为候选；播放失败自动切下一条。
- `BoxMediaSupport.kt` 的 `BoxLoopbackGateway` 重写：
  - 路由按路径段精确匹配（`/box/{token}/index.m3u8|stream|playlist|seg|res`），修复带查询 `u=` 包含 `/stream`、`/index.m3u8` 时误路由；
  - 主/子播放列表递归改写，`#EXT-X-MEDIA`/`#EXT-X-KEY`/`#EXT-X-MAP` 等 `URI=` 属性重写；无 `.m3u8` 扩展名或 `application/octet-stream` 的变体列表按 `#EXTM3U` 内容嗅探继续改写；
  - 对齐 iOS `HubHLSGateway`：剔除 `#EXT-X-CONTENT-STEERING`，移除 `#EXT-X-DATERANGE` 的 `URI` 属性，`METHOD=NONE` 原样保留；
  - 手动跟随 3xx 并保留最终 URL 作为相对路径基准；相对地址未转义空格先转 `%20` 再 `URI.resolve`；
  - 分片/资源透传 `Range`/`206`/`Content-Range`/`Accept-Ranges` 与 HEAD；上游错误原状态返回；请求头（Referer/Cookie/UA 等）注入并过滤 Host/Connection/Range 等逐跳头；播放列表 15 秒缓存、会话上限 96 条。

### 3. Hub 播放解析
- `HubValueParser.playback(raw, fallbackTitle, episode, baseUrl)` 对齐 iOS `HubValueParser.playback`：支持字符串直链、`#EXTM3U` 内联文本、`streams` 多码率、`lines` 线路数组、`playlist/playlistHevc` 内联列表、`playlistBaseUrl/playlist_base_url`、headers/title/episode/poster；严格规则不命中时回退旧版嵌套 `sources[].url` 抽取，保持已有源兼容。
- `SubscriptionViewModel.playEpisode` 对齐 iOS `HubDetailViewModel.play`：内联 m3u8 与所有 streams 注册到回环网关作为候选；HLS/内联态缺 Referer 时补站点 Referer；缺 UA 补移动 Safari UA；统一进入内置播放器。

### 4. Hub 详情季切换
- `SubscriptionModels.HubDetail` 增 `seasons`；`HubValueParser.detail` 解析 `seasons/season_list/series/entries` 并去重；`SubscriptionViewModel` 输出 `sourceDetail.seasonCount` / `season.i.title|selected` 并处理 `sourceSeason|i` 事件切季；C++ 详情页在选集上方以液态玻璃胶囊显示季切换（多季时显示，选中高亮，自动换行）。

### 5. 已核查并保留的 Hub/BOX 等价能力（前序轮次实现）
- 导入/解析/解密：`SubscriptionParser`、`HubCrypto`/`BoxCrypto`、`SubscriptionPackageDecoder`、`BoxWebRuntime` JS 运行时；
- 分类/筛选/封面：Hub 频道与 BOX 上游 select 筛选、`CoverCache` 异步降采样与 BOX 图片 AES 解密缓存；
- 详情与排版：`sourceDetail*` 协议驱动的封面/标题/元信息/标签/简介/图片/内嵌视频/选集网格/相关推荐/站点验证与 Cookie 面板；本轮补多季切换与播放器控制层。

## 四、测试（本项目代码 / 宿主机）

- 新增 `BoxLoopbackGatewayTest` 2 条：主→无扩展名 octet-stream 子列表递归改写、KEY/MAP/MEDIA URI、Content-Steering/DATERANGE 清理、Referer/Cookie 注入、Range→206 透传、`/res?u=...stream...` 路由不串线、内联 manifest 与空格/`&` 编码。
- 新增 `HubPlaybackParityTest` 4 条：内联播放列表 + playlistBaseUrl、streams 多码率 + lines 回退、字符串直链/内联、legacy sources 嵌套回退。
- `run_gates.py --selftest` 增加 BH78 正反夹具；全量单测与三大门禁在发布前执行。

## 五、真机未验收与剩余边界（显性标记）

1. **真机未验收**：以上均为宿主机单测 / 静态门禁 / 编译验证，未在真机实际点按液态玻璃检查更新弹窗、拖动手势、订阅内置播放器 HLS 画面与声音。
2. 订阅内置播放器当前提供关闭/标题/播放暂停/进度点按拖动/加载/错误重试/失败自动切线路；iOS WMPlayer 的倍速、画中画、字幕轨道、画质菜单、双击快进与竖向下滑关闭尚未逐项复刻，需下一轮结合真机反馈继续对齐。
3. Hub 站点验证拦截（Cloudflare/人机验证）在真机上由源站 Cookie 面板手动验证兜底，本轮未做真机源站实测。
4. Hub 关联续作（HubSeriesLinkStore 手动关联）未移植，季切换目前使用源返回 `seasons` + 当前条目。
