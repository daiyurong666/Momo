# MOMPlayer 公共播放器审计（0.3.5 · build 41 同版本）

## 1. 模块边界

- 新增独立 SwiftPM target：`MOMPlayer`，路径 `Sources/MOMPlayer`。
- 依赖只有 `MOMDesign`；不依赖 `MOMOne`、`MOMHuangguo`、`MOMSubscriptions`。
- 现有全屏播放器已改为外壳调用：
  - `MOMOne/OnePlayerView.swift` → `MOMPlayerView`
  - `MOMHuangguo/HuangguoPlayerView.swift` → `MOMPlayerView`
  - `MOMSubscriptions/JablePlayerView.swift` → `MOMPlayerView`
- 模块各自只提供 `load(episode) async throws -> MOMPlayerPlan`，负责解析/网关租约/候选源排序；
  播放器统一负责 AVPlayer、多源回退、失败恢复、手势、横屏、字幕、在线字幕、播放信息与网速。
- `MOMFlash/FlashCell.swift` 仍是信息流内嵌 `AVPlayerLayer`，不是全屏播放器，未强行套用全屏控件。

## 2. 已移植的 5.1 能力

### 字幕

- `MOMCaptionRenderer.swift`
  - SRT / WebVTT / ASS / SSA 解析。
  - 时间轴查询，重叠字幕取开始时间最晚的一条。
  - BOM、UTF-8、UTF-16 LE/BE、UTF-32 LE/BE、GB18030、Latin-1 解码。
  - HTML/JSON/压缩包内容拒绝；ASS 样式、`\N`、`\n`、`\h`、HTML 标签清理。
- `MOMCaptionStore.swift`
  - 本地视频同目录字幕发现。
  - 按视频记忆选中轨；`__none__` 显式关闭；自动中文字幕开关。
  - 按轨记忆 ±60 秒偏移。
  - 在线字幕与导入字幕落盘到 `Documents/MOM/Subtitles/<videoKey>`。
- 播放器字幕按钮：
  - 在线搜索字幕、导入本地字幕、本地/已下载轨道选择、关闭字幕、±0.5/±5 秒偏移、归零。
  - 字幕 17pt、白色、透明底、阴影，距安全区底部 12pt；控制栏出现时上移避免遮挡。

### 在线字幕

- `MOMSubtitleService.swift` 移植 SubtitleCat 与迅雷字幕两个免 Key 源：
  - SubtitleCat：`index.php?search=` → `table.sub-table` → 详情页 `-zh-CN/-zh-TW/-en.srt` 白名单。
  - 迅雷：`api-shoulei-ssl.xunlei.com/oracle/subtitle?name=` → JSON → 番号精确核对 → `subtitle.v.geilijiasu.com` 白名单。
  - 4MB 上限、SRT/VTT/ASS 内容校验、中文优先排序。
- 未移植 ltxlib 隐藏 WKWebView 源：它依赖网页人机校验与 30 秒渲染等待，不适合放进公共播放器内核；
  需要时可作为可选业务源单独接入。

### 播放信息

- `MOMPlaybackStats.swift` 1Hz 刷新，字段包括：
  片名、状态/倍率、位置/总时长、分辨率、帧率、文件码率、缓冲健康、
  协商码率、实际播放码率、观测吞吐、已传输、分片请求、卡顿、丢帧、网速。
- 顶栏 `info.circle` 打开半屏 Sheet，可上拉全屏；Sheet 使用系统分组背景，不用动态背景。

### 网速胶囊

- 播放器顶部居中，液态玻璃 Capsule；iOS 26 用 `glassEffect`，iOS 15–25 用系统 `.ultraThinMaterial`。
- 采样来自 `AVPlayerItemAccessLogEvent.numberOfBytesTransferred` 差分，0.75 秒级、两次空闲归零。
- 显示格式严格为 `0.00kb/s` / `0.00mb/s`，12pt 半粗、等宽数字。

## 3. 失败恢复与播放行为

- 一个 `MOMPlayerPlan` 可带多路 `MOMPlayerSource`，失败按顺序自动回退，回退时保留当前进度。
- 黄果外壳提供 `recover`：线路恢复成功后重建计划，并保留当前进度；恢复只尝试一次。
- 首次加载失败也会尝试一次 `recover`，而不是直接显示失败页。
- 启动 10 秒未起播、缓冲 10 秒未恢复、30 秒内三次缓冲均会触发回退/失败分类。
- 读取 `AVPlayerItem.errorLog()` 的 HTTP 状态码，403/404/5xx 与网络错误分别归类。
- 双击暂停/播放、单击显隐控件、横滑进度、竖屏下滑退出、横屏左亮度/中退出/右音量、棘轮振动。
- 横屏视频自动跟随；支持手动横竖屏切换。

## 4. 动态背景规范

- 新增 `MOMDesign/DetailBackground.swift`：
  - `DetailBackground`：详情页系统底色，不使用动态背景。
  - `SheetSurfaceBackground`：Sheet 系统分组底色，不使用动态背景。
- 已移除：
  - `HGDetailView` 详情页动态背景。
  - `JableDetailView` 详情页动态背景。
  - 黄果全部 Sheet（排行、专题、登录、账号、线路、全部分集）动态背景。
  - 订阅广场、导入订阅 Sheet 动态背景。
- 保留动态背景：`RootShell` 的 TabPage、发现页、快闪、One 主页、黄果主页、订阅页、Jable 源页。
- One 剧集详情增加 `DetailBackground`；One 视频详情本身使用静态模糊封面，不是动态背景。

## 5. 静态验证与真机验收

已执行：

- `MOM_ALLOW_SAME_VERSION=1 bash gates/quality_gate.sh source`：12/12 通过。
- `xtool dev build -c release`：零 warning / 零 error。
- `bash gates/behavior_gate.sh`：327 通过 / 0 失败，新增 B278–B299。
- 字幕解析器独立测试：SRT/VTT/ASS、GB18030、HTML 拒绝全部通过。
- 在线字幕端到端：SubtitleCat 搜索 8 条、下载 60,056 字符、解析 1,339 条 cue 成功。

未真机验收（必须显式标记）：

- 真实黄果/One/Jable 源上的字幕挂载、在线字幕下载后的播放同步。
- iOS 15/16/17 与 iOS 26 的玻璃胶囊外观、Sheet 手感。
- 横屏自动旋转、后台恢复、AirPlay/画中画。
- 弱网 30 秒三次缓冲阈值在真实网络下的误判率。
- 回环网关 206 Range/seek 与播放器回退组合。

## 6. 版本

本轮按用户要求不滚动版本号，仍为 `0.3.5 (41)`，同版本重打包。
---

## 0.3.7（43）：唯一播放器改为系统 AVPlayerViewController

- 新增 `MOMAVPlayerViewController.swift`：`AVPlayerViewController` 的 SwiftUI 封装，`showsPlaybackControls = true`，启用 AirPlay、画中画、Now Playing 更新与内联自动画中画。
- `MOMPlayerView` 的 `body` 只保留：
  - `MOMAVPlayerViewController(player:)` 原生播放器；
  - 字幕叠加层（自动装载本地/已下载字幕）；
  - 关闭按钮；
  - 失败恢复页与隐私遮罩。
- 自绘的播放/暂停、进度条、音量/亮度手势、双击、横滑 seek、自绘全屏与网速胶囊不再参与渲染；播放控制由 AVKit 负责。
- `MOMPlayerView` 继续保留 `load(episode) -> MOMPlayerPlan`、多源回退、失败分类、自动下一集与进度回调；One、黄果、Jable 三个全屏入口仍统一调用它。
- 快闪 `FlashCell` 仍是信息流内嵌 `AVPlayerLayer`，不是全屏播放器，不能套系统 `AVPlayerViewController` 控制栏；这是当前唯一保留的非 AVPlayerViewController 播放场景。
- 发现页动态背景移入 `NavigationView` 内部的根 `ZStack`，只保留一层 `DynamicBackground`，修复大标题/胶囊上方被系统黑色根视图盖住的问题。

### 验证

- `xtool dev build -c release`：构建成功，零 warning、零 error。
- `gates/quality_gate.sh source`：12/12。
- `gates/behavior_gate.sh`：333 通过 / 0 失败；B165 改为断言系统播放器，B284/B285 断言唯一 `AVPlayerViewController` 与系统控制栏，B285b 断言 body 不再渲染自绘控制层。

### 未真机验收

- 系统 `AVPlayerViewController` 在 SwiftUI `fullScreenCover` 内的原生控制栏、全屏按钮、画中画、AirPlay、Now Playing。
- 原生播放器与关闭按钮、字幕叠加层的点击/布局冲突。
- 发现页动态背景在状态栏、大标题、胶囊和 TabView 分页之间的连续透出。

---

## 0.3.7（43）同版本追补：恢复手势、振动、网速、字幕与播放信息

上一轮把播放器界面切到 `AVPlayerViewController` 时，旧自绘控制层整体下线，连带丢失了双击、滑动、振动、网速胶囊、字幕菜单和播放信息入口。本轮在不重新引入自绘控制条的前提下恢复：

- 手势挂在 `AVPlayerViewController.view` 上，不额外盖透明视图：
  - 双击画面播放/暂停；
  - 横滑 seek，按 3 秒刻度触发 `UISelectionFeedbackGenerator`；
  - 竖屏下滑退出；横屏左 1/3 亮度、中 1/3 下滑退出、右 1/3 音量；
  - 亮度/音量每 5% 触发一次 `UIImpactFeedbackGenerator`。
- 顶部居中恢复液态玻璃网速胶囊，格式 `0.00kb/s` / `0.00mb/s`，12pt 半粗等宽数字，来自 `MOMPlaybackStats` 1Hz 采样。
- 画面右侧中部恢复字幕与播放信息两个玻璃圆形入口：
  - 字幕菜单保留在线搜索、本地导入、轨道选择、偏移、关闭；
  - 播放信息打开半屏 Sheet，展示分辨率、帧率、码率、吞吐、缓冲、丢帧与网速。
- 字幕叠加层固定在原生控制条上方 96pt，避免原生控制栏出现时遮住字幕。
- 原生控制栏、原生全屏、AirPlay、画中画仍是唯一播放控制界面；本轮恢复的是信息入口与画面手势，不是旧控制条。

### 验证

- `xtool dev build -c release`：构建成功。
- `gates/behavior_gate.sh`：344 通过 / 0 失败；新增 B300–B304，覆盖双击、网速、字幕菜单、播放信息 Sheet、滑动/振动。

---

## 0.3.7（43）同版本第七轮：缓冲误判、手势 HUD、返回误触、首帧前进门

本轮不滚动版本号，仍是 `0.3.7 (43)`，同版本重打包。

### 1. 慢网缓冲误判

- `timeControlStatus == .waitingToPlayAtSpecifiedRate` 的 KVO 会对同一次等待重复发值；新增 `isWaitingForBuffer`，只在进入等待的第一帧计数，`playing/paused` 时复位。
- 缓冲计数窗口从 30 秒 3 次改为 60 秒 5 次；单次等待由 15 秒 stall watchdog 兜底，起播 watchdog 20 秒。
- 失败文案同步改为「60 秒内多次缓冲」，避免旧 30 秒文案与实际策略不一致。

### 2. 横屏三分区手势提示

- `hudOverlay(hud)` 之前已定义但 body 没有渲染，导致滑动只有振动没有图标；body 已补 `if let hud { hudOverlay(hud) }`。
- 横滑 seek、左 1/3 亮度、右 1/3 音量、下滑退出继续写入 `hud`，HUD 使用液态玻璃胶囊，显示图标 + 数值/进度。
- 保留 3 秒 seek 刻度振动、5% 亮度/音量刻度振动。

### 3. 返回手势误触详情

- `MOMFullScreenSwipeBack` 的 pan 改为 `cancelsTouchesInView = true`，识别为返回后取消本次触摸，手指抬起不再触发底层 `NavigationLink`。
- 只对明确向右、水平占优（`dx > 0` 且 `|dx| > |dy| * 1.15`）的拖动启动；左边缘 22pt 继续交给系统 interactivePop。
- 松手仍需超过屏幕宽度 24% 或 78pt，纵向滚动和斜滑不抢触摸。

### 4. 黄果按钮原生交互

- `HGGlassCircle`、`HGGlassCapsule`、`HGSelectedCapsule` 的 iOS 26 分支由 `.glassEffect(.regular)` 改为 `.glassEffect(.regular.interactive())`，由系统提供按下形变/高光/触觉。
- 黄果模块已无 `.buttonStyle(.plain)`；全部可点入口使用 `PressableStyle()`，保留 0.96 缩放弹簧。

### 5. One 左上角品牌区

- `OneViews.swift` 新增 `brandHeader` + `oneMark`：34pt 品牌图标、`ONE` 名称、`视频时间线 · 独立模块` 副标题，放在顶部四按钮上方。
- 图标使用 `OneMark` 资源（构建时拷入 app 根目录），缺失时回退为 `ONE` 字标，不出现空图标。

### 6. 点击播放先出画面再进播放器

- 新增 `MOMPlayer/Sources/MOMPlayer/MOMPlaybackPreflight.swift`：静音 `AVPlayer` + `AVPlayerItemVideoOutput` 轮询第一帧，拿到真实 pixel buffer 才返回 true，超时/失败返回 false。
- 新增 `MOMOne/OnePlaybackPreflight.swift`：按 One 的 HLS/MP4 优先级构造候选地址，逐个预检。
- 黄果 `HGDetailStore.play`：先 `HGPlaybackPlanBuilder.make` 拿本地网关租约，再预检首帧；成功后把同一个 `MOMPlayerPlan` 通过 `HGPlaybackRequest.preparedPlan` 传给 `HGPlayerView`，避免播放器再次解析；失败留在详情页提示「线路暂未出画面，请重试或切换线路」。
- One `OneDetailView.openPlayer`：先 `OnePlaybackPreflight.firstPlayableURL`，成功后设置 `playFullscreen = true`；播放按钮显示「准备中…」并禁用重复点击。
- 黄果播放入口按钮同步显示 `ProgressView`，准备期间不可重复触发。

### 7. 播放器布局

- 网速胶囊改为顶部居中，`safeAreaInsets.top + 8`，不再跟随 AVKit 控制栏下沉。
- 字幕与播放信息两个 44pt 玻璃圆钮移到底部右侧，横向排列，`safeAreaInsets.bottom + 24`，与 AVKit 倍速/音轨按钮同一视觉带。
- 网速格式仍为 `0.00kb/s` / `0.00mb/s`，12pt 半粗等宽数字。

### 8. 封面首帧读缓存

- `HGImageLoader` / `OneImageLoader` 新增同步 `cachedImage`：只查内存 NSCache 和 Application Support 持久盘，不发网络请求。
- `HGPosterImage` 在 `init` 中用 `cachedImage` 初始化 `@State image`，首帧直接有图。
- `OneRemoteImage` 两个 init 都用 `cachedImage` 初始化 `image`、`isLoading`、`currentKey`；`load()` 在 key 未变且已有图时直接返回，不再先 `image = nil` 造成闪刷。

### 验证

- `xtool dev build -c release`：构建成功，零 error；构建日志由质量门禁复核。
- `gates/quality_gate.sh source`：12/12（`MOM_ALLOW_SAME_VERSION=1` 同版本重打包分支）。
- `gates/behavior_gate.sh`：358 通过 / 0 失败；新增 B270b、B311a/b、B312–B322。

### 未真机验收

- One 慢网真实 30 秒窗口内的缓冲次数与失败页文案。
- 横屏三分区手势 HUD 的实际位置、遮挡和动画。
- 全屏返回 pan 与黄果/One 列表滚动、海报点击的竞争。
- 黄果 iOS 26 玻璃 `.interactive()` 的按压高光与触觉强度。
- 首帧预检在真实 HLS 网关、弱网、TLS -1200 源站下的耗时与成功率；预检失败时详情页提示是否足够明显。
- 封面同步读盘在大量卡片首屏的耗时；缓存命中时是否仍有轻微布局跳动。

---

## 0.3.7（43）同版本第九轮：5.1 WMPlayer 移植为唯一独立播放器

### 架构替换

- 删除 `Sources/MOMPlayer/MOMAVPlayerViewController.swift`，项目内不再存在 `AVPlayerViewController` 封装。所有全屏播放入口（One / 黄果短剧 / Jable）统一走 `MOMPlayer` target。
- 播放器主类型改为 `WMPlayerView`，保留 `public typealias MOMPlayerView = WMPlayerView`，业务模块的调用签名、播放计划、失败分类、进度回调不变。
- 新增 `Sources/MOMPlayer/WMPlayerSurface.swift`：`AVPlayerLayer` 画面容器、`WMPlayerPictureInPicture`（AVPlayerLayer 画中画）、`WMAirPlayButton`（原生 `AVRoutePickerView`）、`WMPlayerScrubber`（自绘进度条）、`WMPlayerPressStyle`（按压反馈）。
- `MOMPlayerView.swift` 的 body 改为「AVPlayerLayer + SwiftUI 手势层 + 自绘控制层」，不再渲染系统控制栏。

### 5.1 WMPlayer 能力对应

- 控制层：关闭、标题/集数、顶部居中网速、底栏时间/进度、±10 秒、静音、倍速、字幕、播放信息、全屏、画中画、AirPlay。
- 手势层：横滑 seek、横屏左 1/3 亮度、中间 1/3 下滑退出、右 1/3 音量、双击播放/暂停、单击显隐控制层、双指捏合 1x–3x、缩放还原按钮。
- 手势 HUD：继续使用液态玻璃胶囊，显示 `gobackward/goforward`、`sun.max.fill`、`speaker.wave.2.fill`、`chevron.down` 图标与实时数值；seek 每 3 秒刻度、亮度/音量每 5% 刻度触发振动。
- 进度条：已播/已缓冲/剩余三段轨道，拖动显示时间气泡，松手才 seek；`WMPlayerScrubber` 不依赖业务模块。
- 播放状态：多源回退、线路恢复、失败文案、20 秒起播 watchdog、15 秒 stall watchdog、60 秒 5 次反复缓冲保护、自动下一集、进度回调、字幕偏移与字幕记忆均保留。
- 布局：网速顶部居中；字幕/播放信息与倍速、全屏同一底部横向带；字幕抬高到控制层上方；横屏使用 leading/trailing safe area 避开刘海；320pt 窄屏使用 compact 控件尺寸。

### 验证

- `xtool dev build -c release`：构建成功，`warning: 0` / `error: 0`。
- `gates/quality_gate.sh source`：12/12（同版本重打包分支）。
- `gates/behavior_gate.sh`：379 通过 / 0 失败；新增 B330–B341，覆盖 AVPlayerLayer、PiP、AirPlay、捏合、进度条、静音、One 月份主控、黄果顶部原色。
- 版本保持 `0.3.7 (43)`，不滚动版本号。

### 未真机验收

- 5.1 WMPlayer 与 SwiftUI 自绘层的真实触控竞争：单击/双击、捏合、进度条拖动、横屏控制按钮同时存在时的识别优先级。
- AVPlayerLayer 画中画在后台/锁屏/来电中断后的恢复；AirPlay 路由面板在真实设备上的弹出位置。
- 横屏左右安全区、320pt 竖屏底栏、字幕与控制层的实际遮挡。
- 自定义亮度/音量手势与系统音量 HUD 的观感差异（本轮音量手势调 `player.volume`，未接管系统音量）。

### 2026-12-16 · 还原 5.1 WMPlayer 原始控件层对外观

- 移除系统播放器式居中大播放按钮、标题独立副标题行、顶部网速胶囊与缓冲文字玻璃面板；播放器源码与 IPA 可执行文件均无 `AVPlayerViewController` 引用。
- 顶栏还原 5.1 布局：左侧关闭（34pt / 图标 14pt）+ 16pt semibold 单行标题（集数并入标题），右侧 播放信息 › 画中画 › AirPlay；顶栏渐变高 64pt + safe.top。
- 底栏还原 5.1 布局：进度条高 30pt / top 10pt；左起播放/暂停 34pt、当前时间 12pt、`/ 总时长`、实时网速（未传输显示 `—`），右侧静音、字幕、全屏，间距 8pt；底栏控制区总高 96pt + safe.bottom。
- 缓冲仅保留居中白色小菊花（1.2x）；捏合缩放后显示 72×34pt `arrow.counterclockwise + 恢复` 胶囊；保留多源回退、线路恢复、字幕、网速统计、画中画、AirPlay、手势 HUD。
- One 品牌区副标题：`致敬‘韩寒’`；黄果品牌区副标题：`短剧 · 排行 · 专题`。
- 门禁：质量 12/0，行为 501/0（新增 B436–B445）；`xtool dev build -c release` 成功，无 warning/error。
- 产物：`MOM-unsigned.ipa` 5,381,963 字节 MD5 `e986cee4ce746ad7050d206f940bd3ba`；`MOM 0.3.7 源码.zip` 2,670,234 字节 MD5 `2ee2a2f89d1b47ecfa9f9bd3c0cdab91`。
- 未真机验收：5.1 控件层在真机横竖屏的安全区/动态字体/玻璃材质观感，以及修改后播放页的触控与播放全链路仍需真机确认。

### 2026-12-16 · 详情返回恢复封面列表滚动位置

- 根因：One 首页 `feedScroll` 在 `.onAppear` 调用 `resetFeedScroll(proxy)`，从详情返回时 onAppear 再次触发，把瀑布流强行滚回顶部；黄果列表页返回时 ScrollView 被重建/偏移归零，没有恢复机制。
- 新增 `Sources/MOMDesign/ScrollOffsetBridge.swift`：`MOMScrollOffsetMemory` 进程内按列表 key 保存偏移；`MOMScrollOffsetBridge` 通过 UIScrollView KVO 记录 `contentOffset + adjustedContentInset.top`，页面重新出现时按保存值恢复（40ms 重试最多 30 次直到布局完成，恢复期禁止回写，没找到 ScrollView 时不会用 0 覆盖记忆值）。
- One：移除 `.onAppear` 回顶，保留 `onChange` 月份/分类/影视点播切换回顶并清空新筛选 key 的记忆；`OneStore.feedScrollKey = one|月份|影视或点播|分类id`；`select/refresh` 时提前清空目标 key，避免首次渲染命中旧偏移。
- 黄果：新增 `ScrollViewReader` 顶部锚点，`HGStore.feedScrollKey = huangguo|分类id`；分类切换/下拉刷新回顶并清空记忆；详情返回由滚动桥恢复原像素偏移。
- 门禁：质量 12/0，行为 509/0（新增 B446–B453）；`xtool dev build -c release` 成功，warning/error 0。
- 产物：`MOM-unsigned.ipa` 5,397,729 字节 MD5 `0336da42a29bc6b5d8e8ab7de80da5c2`。
- 未真机验收：iOS 真机上 One 瀑布流与黄果海报网格点击封面进入详情、系统返回按钮/边缘右滑/任意位置左滑返回后的滚动位置与恢复时序，需实机确认。

---

## 2026-12-16 · One 合并影视点播 / 专区 / WMPlayer 控件与进度

### 本轮改动（0.3.7 build 43 同版本重打包）

- **One 合并影视 + 点播**：`OneStore.load(reset:)` 同时拉取 model 3（影视）与 model 6（点播）的整月数据，首屏合并发布首批，4 路并发翻页到每 model 12 页、按 `publishedAt` 降序去重合并；删除 `contentKind` 状态与 `contentKindMenu` 入口，标题改为「全部内容」。
- **分类随月、零计数隐藏**：`availableTags` 基于当前月份合并快照的 `monthCategoryCounts` 过滤，仅保留计数 > 0 的具体分类；`store.contentCount == 0` 时整个分类入口隐藏，分类菜单中「全部分类」仅在计数 > 0 时展示；切月清空旧月快照并重新载入 tags + 双 model 数据。
- **顶部布局**：设置/账号胶囊移动到筛选行右侧（`accountCapsule`）；品牌行居中新增带 `rectangle.stack.fill` 图标 +「专区」文字的 `NavigationLink`，使用 `Brand.accent`（冷启动随机色）玻璃胶囊与对比色文字。
- **专区页**：新增 `OneZonesView` / `OneZoneStore`；顶部可切换 LTX专区 / FC2专区；通过 `OneClient.search(keyword:modelId:0,page:size:)` 跨全部时间线翻页（page 1…80，每页 24），大小写两种写法并发请求并本地按 title/description/author/tags 忽略大小写过滤，合并去重后按 `publishedAt` 降序；独立缓存；2 列 VStack 瀑布流，`OneZoneCard` 按真实封面宽/高自适应比例（clamp 0.55…1.9，fallback 16:9）并复用 14pt 圆角；进入专区隐藏系统导航栏与底栏，支持原生边缘返回 + 全屏左滑返回；加载/空态/失败重试均有独立状态，不编造数量。
- **WMPlayer 进度条**：`WMPlayerScrubber` 已播轨与圆点改用 `Brand.accent`（冷启动随机色）；加 0.1s 线性动画；`addPeriodicTimeObserver` 从 0.25s 提升到 0.1s，进度条随 `currentTime` 平滑实时移动。
- **WMPlayer 控件贴边**：播放器根视图 `.ignoresSafeArea()` 铺满全屏，`controlMargin` 改为 `max(leading, trailing) + 8`，底栏下边距 `safe.bottom + 8`，顶栏上边距 `safe.top + 6`，横竖屏控件与按钮贴近边界。
- **横屏下拉退出提示恢复**：`handlePanChanged` 的 `.dismiss` 分支恢复 `PlayerHUD` 实时百分比「下拉退出 NN%」，超过 120pt 阈值显示「松手退出播放」并触发一次触觉反馈。

### 静态验证

- `MOM_ALLOW_SAME_VERSION=1 ./gates/quality_gate.sh source`：12 通过 / 0 失败
- `./gates/behavior_gate.sh`：534 通过 / 0 失败（B331/B347/B348 更新为新行为；新增 B454–B478）
- `MOM_ALLOW_SAME_VERSION=1 ./build_unsigned_ipa.sh`：编译成功、无 warning/error，产出 0.3.7 (43) IPA

### 验证边界（必须显性标记）

- 以上均为云主机静态门禁、编译与打包验证；**未在 iOS 真机验收**。
- One 专区 `article/search` 的真机网络返回、大小写匹配结果与全量分页条数、专区页实际滚动布局、WMPlayer 进度条颜色/实时移动/贴边/下滑退出 HUD 的真机视觉与手感均待真机确认。
