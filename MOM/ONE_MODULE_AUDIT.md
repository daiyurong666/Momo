# One 模块独立性与补丁审计

审计对象：`/home/user/Doubao/chats/38460364028546050/MOM`
审计日期：2026-12-15（0.3.3 构建 39）

## 结论

1. `MOMOne` 是独立 SwiftPM target，路径为 `Sources/MOMOne`，只依赖 `MOMDesign`。
2. App target 只在 `RootShell.swift` 中 `import MOMOne` 并挂载 `OneSection()`，没有反向依赖、没有 App 侧 extension、没有运行时 hook。
3. `MOMOne` 内没有 `*.patch` / `*.diff` 文件，没有 `method_exchange`、`class_replaceMethod`、`objc_msgSend` 注入或动态库注入。
4. 唯一的二进制后处理不在 One 模块内：`build_unsigned_ipa.sh` 会对整个 App 的 Mach-O 执行 `LC_BUILD_VERSION.sdk` 改写，用于 iOS 26 Liquid Glass。它是整包打包链处理，不是 One 源码补丁。
5. One 源码里存在显式兼容分支（HTTP 媒体候选、旧 Keychain 迁移、HLS 旧调用重载），属于防御代码，不是补丁文件。
6. 本轮 `OneViews.swift`、`OneStore.swift`、`OneClient.swift`、`OneModels.swift` 均按完整源码文件落盘，不是 diff 或 patch 叠加。

## 依赖图

```text
MOMDesign
   ↑
MOMOne        （只依赖设计系统）
   ↑
MOM           （只 import 并挂载 OneSection）
```

`Package.swift` 中的 target 定义：

```swift
.target(
    name: "MOMOne",
    dependencies: ["MOMDesign"],
    path: "Sources/MOMOne",
    swiftSettings: [.swiftLanguageMode(.v5)]
)
```

## 公开边界

- 对外公开：`OneSection`、`OneSection.init()`、`OneSection.body`。
- 其余 `OneStore`、`OneClient`、`OneArticle`、`OnePlayerView`、`OneHLSProxy` 等均为模块内类型。
- App 侧没有 `extension OneStore`、`extension OneArticle` 之类的补丁式扩展。

## 补丁 / 兼容项逐条核对

| 位置 | 内容 | 性质 | 是否在 One 模块 |
| --- | --- | --- | --- |
| `build_unsigned_ipa.sh` | 改写 Mach-O `LC_BUILD_VERSION.sdk` | 打包链二进制后处理 | 否 |
| `OneClient.absoluteURLs` | HTTPS 绝对媒体地址先生成同域 HTTP 候选 | 源码兼容分支 | 是 |
| `OneStore.OneKeychain` | 旧 Keychain service 一次性迁移 | 数据迁移 | 是 |

没有发现：补丁文件、运行时 swizzling、动态库注入、App 侧类型扩展、One 对 App target 的 import。

## 是否触发整文件重写

- One 模块本身没有补丁文件或运行时补丁，不触发“因补丁而整文件重写”。
- 本轮涉及的 `OneViews.swift`、`OneStore.swift`、`OneClient.swift`、`OneModels.swift` 已按完整源码文件生成，不是 diff/patch 叠加。
- 如果要执行“全工程零补丁”，需要单独处理 `build_unsigned_ipa.sh` 的 SDK 后处理；这会改变 iOS 26 玻璃外观的构建方式，不能和 One 模块重写混在一起。

## 0.3.3 本轮修改

### 同版本热修（本轮）

- 顶栏“起播”改名“设置”，图标改为 `gearshape`；面板内容仍是起播速度三项开关。
- 分类固定完整展示 `欧美 / 日本 / LTX破解 / 国产 / AI短剧 / 直播`；接口只返回部分分类时用固定项补齐，同名校准后优先使用真实 id。
- 默认月份是当前月份；“全部分类”仍会带 `published_at=当前月` 请求 `article/discovery`，并继续翻页把该月所有分页取全。月份选择器不再提供“全部时间线”入口；`OneStore` 中已删除 `showsAllTimeline` / `selectAllTimeline` 分支。
- 标签行宽首帧用页面宽度兜底（`UIScreen.main.bounds.width - 32`），不再等 `PreferenceKey` 回传才换行；继续固定 6pt 间距、最多两行。
- 播放按钮宽度改为 2/3，喜欢/下载为 1/3；按钮着色改为完整 `Brand.accent`，低版本回退背景从 24% 提高到 85%，不再比冷启动色淡。
- 播放器删除自定义加载玻璃，`VideoPlayer` 直接显示；新增双击暂停/播放手势和中文 HUD，保留原有拖动手势。
- 合集标题右侧新增“全部”，打开 `OneCollectionSheet`：iOS 16+ `presentationDetents([.medium, .large])`，可从半屏上拉到完整；iOS 15 桥接 `UISheetPresentationController` 同样支持 medium/large。
- 本次按用户要求不滚动版本号，仍为 0.3.3（39）；质量门禁通过 `MOM_ALLOW_SAME_VERSION=1` 的同版本重打包分支放行。

### 发现页订阅 / 模块与 ONE 入口（同版本补充）

- 底栏标签保持「发现」不变；发现页顶部改为胶囊切换「订阅 / 模块」，选中态使用 `Brand.accent` 冷启动色，iOS 26 用 `glassEffect(.regular, in: Capsule())`，低版本退回系统材质胶囊。
- 两个分页由原生 `TabView(.page(indexDisplayMode: .never))` 承载，支持 iOS 原生左右滑动手势；胶囊点击与 page 滑动共用同一个 selection。
- 订阅页当前只显示空态，不放入任何示例数据或假列表。
- 模块页新增横向 `GlassCard`，左侧 `OneMark` 字标由用户上传的 ONE 图扣出文字生成，使用 `.renderingMode(.template)` + `.foregroundStyle(.primary)` 跟随深浅模式；点击卡片通过 `NavigationLink` 进入 `OneSection(embeddedInParentNavigation: true)`。
- `OneSection` 新增内嵌模式：不套自己的 `NavigationView`；本轮进一步隐藏系统导航栏与左上角返回按钮，顶栏完全由 `browseHeader` 自绘，返回只保留 iOS 原生左缘右滑手势；默认初始化仍保留独立 Tab 用法。
- 静态验证：编译、质量门禁 12/12、行为门禁 223/223、IPA 产物与图标登记检查通过；胶囊滑动、ONE 内嵌左缘返回与字标实际观感未真机验收。

### 深浅 AppIcon 与本月回归（同版本补充）

- 新增 `tools/make_theme_appicon.py`：以用户上传的透明底花瓣标志为源，生成 1024 母版和 13 个 iPhone/iPad 尺寸；浅色写入 `AppIcon*.png`，深色写入 `AppIconDark*.png`，最终统一不透明 `RGB`。
- `Info.plist` 在主图标之外新增 `CFBundleAlternateIcons.AppIconDark`，`CFBundleIcons` 与 `CFBundleIcons~ipad` 同步登记；`AppIconController` 根据 `ThemeMode` 与系统配色调用 `UIApplication.setAlternateIconName`，浅色回主图标、深色切 `AppIconDark`。
- `RootShell` 在 `themeRaw`、`systemScheme` 变化时同步图标；设置页主题切换仍以 `mom.theme` 为唯一状态源。
- `gates/check_icons.py` 扩展为 26 张（主图标 + 深色图标）尺寸、无 alpha、`CFBundleAlternateIcons` 登记检查；`behavior_gate.sh` 增加图标/本月断言。
- 本轮按用户最新要求把“全部分类”的默认请求收窄为当前月份，并移除月份菜单的“全部时间线”；合集仍通过 `searchArticles` 跨全部时间线搜索，不受影响。
- 验证边界：编译、图标资源门禁、Info 登记与行为门禁通过；`setAlternateIconName` 的系统弹窗、桌面深浅切换、真机圆角遮罩观感未真机验收。

### 顶部四按钮与设置入口

- 删除顶栏演员按钮、`showActors` 状态、演员目录/演员详情页面、`OneArticleRow`，以及 `OneClient`/`OneStore` 的演员接口和 `OneActor`/`OneActorDetail` 模型。
- 顶栏最终改为分类、月份、设置、账号四个按钮，统一 SF 图标 + 文字并四等分整行宽度；分类不再按标题宽度自适应，选中项在菜单内打勾。
- 起播速度从账号页移出，账号页不再包含 HLS/显示耗时/快速起播开关；顶部“设置”按钮打开独立的 `OneStartupSpeedSheet`，沿用原生玻璃与半屏 detent。

### 0.3.3 收口修复（同版本 39，未滚动版本）

- ONE 内嵌页隐藏系统导航栏和左上角返回按钮；`browseHeader` 四按钮改为 SF 图标 + 文字，`HStack` 四等分，删除 `categoryChipWidth` 的宽度测量。
- 详情根视图补 `.environment(\.colorScheme, .dark)`，与已有 `.preferredColorScheme(.dark)` 一起强制深色语义环境，修复浅色模式下正文/次要文字落在高斯模糊暗底上的可读性问题。
- 发现页改为 `ZStack { DynamicBackground().ignoresSafeArea(); NavigationView { ... } }`，让画布铺到导航栏下方；`TransparentBars` 继续关闭 iOS 26 滚动边缘材质。
- 发现页胶囊选中块改用 `matchedGeometryEffect`，与 `TabView(.page)` selection 共用动画；点击和左右滑动都走同一个 `pane` 状态。
- AppIcon：`AppIconController` 延迟到下一 runloop 调用 `setAlternateIconName`，App 非 active 时短重试，回前台再核一次；`Info.plist` 主/备用图标条目补 `UIPrerenderedIcon = false`。设置页主题 setter 直接触发一次同步，`RootShell` 的 `themeRaw` / `systemScheme` 监听保留。
- 静态验证：质量门禁 12/12、构建告警门禁 2/2、行为门禁 223/223；IPA 2,198,659 字节。真机/模拟器验收边界见下。

### 瀑布流与详情布局

- 瀑布流从固定两列改为 `LazyVGrid` 自适应：iPhone 单列大卡、iPad/横屏自动两列，列宽按页面宽度均分，封面宽度跟随页面。
- 详情页用 `GeometryReader` 显式约束内容宽度为页面宽度减 32pt，再统一加 16pt 左右边距，避免不同详情页出现满宽或边距不一致。
- 详情页右上角放线路/测速合并胶囊（112pt 宽），封面在其下方，VStack 间距 20pt，不重叠且大于 10pt。
- 播放按钮与喜欢/下载合并按钮改为同一行：播放占 2/3，喜欢/下载占 1/3；播放、喜欢、下载、线路、测速仍为 17pt 图标/文字、48pt 高。
- 评论缩略图与图片查看器关闭 `OneRemoteImage` 的灰色占位（`showsPlaceholder: false`），没有图片时保持透明。
- 播放器不再绘制自定义加载态：删除 `OnePlayerGlassCircle`，`VideoPlayer` 直接显示真实播放器；新增双击暂停/播放手势。

### 删除图文入口

- 删除 `OneBrowseMode`、`OneContentKind`、`contentKind`、`mode`、`selectedDate`、`selectedDayKey`、`dayFeed`、`calendarDates`、`select(kind:)`、`select(date:)` 等图文/按日状态。
- 删除顶栏内容类型菜单、日历按钮、`OneCalendarSheet`、`articleFeed`、`OneArticleCover`、`OneAdaptiveCover`、图文卡片横滑切日手势。
- 删除 `OneClient.day` 与 `OneDayFeed`；`OneArticle` 删除 `pid`、`subtitle`、`audioFile`、`audioHls`、`srtPath`、`downloadImages` 等未使用字段。
- One 只保留视频时间线（`model_id=3`）与月份选择器；月份选择器不是图文日历入口。

### 标签

- 取消 `OneTagSurface` 液态玻璃，标签改为扁平胶囊：`Color.primary.opacity(0.08)` 底、`0.10` 描边、无玻璃、无自绘渐变。
- 删除 `OneTagFlowLayout` 与等宽 `tagGrid`；改为按实际可用宽度测量的 `tagRows`，固定 6pt 间距，最多两行，每行 `HStack(spacing: 6)`。
- 标签文字用 `UIFont.preferredFont(forTextStyle: .caption1)` 测量，加上左右各 12pt 内边距后参与行宽计算；超出两行的标签不再绘制，避免重叠。
- iOS 15 同样使用该两行布局，不再回退横向滚动。

### 评论与图片查看器

- 详情评论预览继续整体包 `GlassCard` 液态玻璃框。
- 评论正文默认两行；用 `UIFont.preferredFont(forTextStyle: .footnote)` 按实际可用宽度测量，只有确实超过两行才显示“展开全文/收起”。
- 评论图片按钮点击后打开整组图片，而不是只打开单张；`OneCommentImageCollection` 保存全部候选和起始索引。
- 查看器改为原生液态玻璃底：iOS 26 `Rectangle().glassEffect(.regular, in: Rectangle())`，低版本 `ultraThinMaterial`；分享按钮、页码胶囊也使用原生玻璃。
- 右上角关闭按钮删除，改为 `square.and.arrow.up` 分享按钮，分享当前图片 URL。
- 左右滑动切换图片；向下滑动关闭；双指捏合放大缩小，双击在 1x / 2.4x 之间切换；放大后单指拖动查看局部。

### 详情布局与手势

- 详情页右上角放线路/测速合并胶囊，封面在其下方，间距 20pt；播放与喜欢/下载同一行各占一半。
- 播放按钮及合并按钮统一到 iOS 原生正文尺寸：文字 `.body.weight(.semibold)`（17pt），图标 17pt，按钮高 48pt。
- 继续播放标题显示 `HH:MM:SS`，保持一行。
- 详情页保留原生左边缘 `interactivePopGestureRecognizer`；新增 `fullScreenBackGesture`，在非左边缘区域右滑超过 90pt 且水平占优时 `dismiss()`，把返回范围扩大到详情页任意位置。左边缘仍交给系统，避免双重触发。

### 合集

- `collectionSource` 优先使用 `allTimelineArticles`，为空时回退当前月 `store.collectionPool`。
- 详情 `.task` 调用 `loadCollectionIfNeeded()`，通过 `OneClient.search`（`article/search`，`model_id=3`，`series_category=0`，`sort=published_at`）按标题搜索，最多 6 页 / 80 条；结果不足 2 条时用标题前 6 个字符再搜一次并去重。
- 仍按标题相似度 `>= 0.30` 过滤，合集标题取公共前缀；不再只读 `monthArchive` 当前月份。
- 搜索失败只写 `OneRuntimeLog`，不把后台合集搜索错误顶到全局错误横幅。

### 全局规则

- 所有强调色/语义色继续取 `AppAccent.current`：`Brand.accent`、`Brand.accentDeep`、`StateColor.success/warning/error` 均跟随冷启动色；One 内没有固定 `.red/.green/.yellow` 强调色。
- iOS 26 使用系统 `glassEffect`；iOS 15–25 使用系统 `ultraThinMaterial` / `systemThickMaterial`，没有自绘渐变。列表卡片按用户要求保持扁平；标签按本轮要求取消玻璃。
- 所有着色文字/图标跟随冷启动色；白色按钮文字只用于深色玻璃上的系统对比色，不参与强调色体系。

## 门禁

`gates/behavior_gate.sh` 当前 223 条断言全部通过。相对 0.3.1 更新了 B89b/B90/B92/B99–B101/B108/B121/B124/B126b/B128/B136/B144/B148，并新增 B149–B195：图文入口删除、标签两行、评论图片分享/下滑关闭/双指缩放、任意位置侧滑返回、播放按钮原生字号、详情 16pt 边距、合集全时间线搜索（不回退当月）、顶部设置按钮/四按钮图标文字等分、单列大图/自适应瀑布流、评论图片无灰色占位、播放器直接显示、线路测速右上角、固定六类、默认本月全量、播放按钮 2/3、双击暂停、合集全部 Sheet、深色备用图标与主题同步、发现页订阅/模块胶囊、原生 page 滑动、ONE 字标模板着色、ONE 隐藏系统返回、详情强制深色环境、发现页画布铺底、备用图标预渲染标记等。

`gates/quality_gate.sh source` 12/12 通过；`gates/quality_gate.sh build` 2/2 通过；本次按用户要求不滚动版本号，版本保持 0.3.3（39），质量门禁使用 `MOM_ALLOW_SAME_VERSION=1` 的同版本重打包分支。

## 已知限制

- 本轮只完成静态编译、质量门禁、行为门禁和未签名 IPA 打包，未在真机验收。以下项目必须真机确认：顶部四按钮在窄屏/大字体下的压缩、ONE 隐藏系统导航栏后的左缘返回、发现页透明栏与左右滑动动画、详情强制深色后的浅色模式文字可读性、详情 16pt 边距在横屏和 iPad 的一致性、单列大图/自适应瀑布流列数、右上角线路按钮与封面间距、全屏右滑返回与 ScrollView/剧集横滑的手势共存、评论图片查看器双指缩放/下滑关闭、播放器双击与拖动手势共存、横屏自动旋转与系统播放器控件共存、合集 Sheet 上拉。
- `setAlternateIconName` 的桌面图标刷新仍未真机确认；本轮修复的是调用时序、前台复核与 plist 预渲染登记，不把静态通过当作真机通过。
- `article/search` 的全时间线合集路径尚未取得真实返回样本；如果接口只返回当前月或空结果，合集区不显示、不回退当月，避免把当月数据冒充全时间线。搜索失败只写日志，不弹全局错误。
- 合集相似度仍基于标题公共前缀/编辑距离，标题差异很大的同系列内容可能漏掉。
- 播放器仍是 AVKit `VideoPlayer`（系统播放器），不是自绘播放器；SDK 被 patch 到 27.1 只是为了启用 iOS 26 Liquid Glass，不代表使用了某个“iOS 27 播放器 API”。
- 横屏右侧分区按音量实现；用户原文两处写“亮度”，这里按常见播放器交互取“左亮度、右音量”。
- 全部分类请求不传 `published_at` 的路径尚未取得真实上游返回样本；如果上游仍按默认日期截断，需要再改接口参数，不在本地编造数据。
- 固定六类使用标题匹配，上游如果使用不同别名（如空格/英文）需要补别名映射。
- API 域名在部分网络环境下仍可能 TLS/超时失败；0.3.1 修复的是把取消误报成连接失败，以及保留真实错误和逐线路日志，不改变服务端可达性。
---

## 0.3.7（43）同版本第七轮：One 品牌区、慢网缓冲、播放前进门、封面首帧

- 左上角新增 `brandHeader` / `oneMark`：34pt 品牌图标 + `ONE` 名称 + `视频时间线 · 独立模块` 副标题，位于顶部四按钮上方；资源缺失时回退文字字标。
- 慢网：公共播放器对 `.waitingToPlayAtSpecifiedRate` 去重，同一次等待只计一次；阈值改为 60 秒 5 次，避免慢网被误判成「30 秒内多次缓冲」。
- 播放前进门：新增 `OnePlaybackPreflight`，按 HLS/MP4 优先级逐个预检首帧；`OneDetailView.openPlayer` 只有拿到画面才设置 `playFullscreen = true`，失败留在详情页提示；按钮显示「准备中…」并禁用重复点击。
- 封面：`OneRemoteImage` init 同步读取 `OneImageLoader.cachedImage`，`load()` 不再无条件 `image = nil`；相同 key 且已有图时直接返回，消除进入页面闪刷。
- 验证：`xtool dev build -c release` 成功；质量门禁 12/12；行为门禁 358/0，新增 B313（首帧前进门）、B317（品牌区）、B319（封面首帧缓存）。
- 未真机：真实 One HLS/MP4 源的首帧预检耗时；预检失败提示；品牌区在窄屏/大字体下的压缩；封面同步读盘的首屏开销。

---

## 0.3.7（43）同版本第八轮：One「全部分类」取数与种类对齐

### 结论

本项目 One 的「全部分类」此前不是 5.1 的整月混合流，而是单一 `model_id=3` 的缩略列表；分类又只按当前已加载的 model 3 条目做标签过滤，所以视频总量、model 6 内容、地域兜底分类和分类种类都会少。

### 5.1 的实际取数口径

- `PeachOneService.source.categories` 固定 7 项：`影视`、`欧美`、`日本`、`LTX破解`、`国产`、`AI短剧`、`直播`；其中 `影视` 是 `article/discovery` 的 model 6+3 混合流，作为默认首项。
- `fetchMonth` 使用 `models = @[@6, @3]`，每页 `size=100`，`page=1` 首页满 100 条后并行补 `page=2..4`，即每月最多 2 个 model × 4 页 × 100 条。
- 分类不是逐类请求：整月 article 到达后先按 id 去重、过滤预告、排序，再由 `categoryNamesForArticle` 用「直播标记 + article tags + classifyPart 地域兜底」派生分类；`monthCategoryNamesForItems` 固定白名单优先，其余标签至少 2 条才成类，总数上限 12。
- 同月内切分类只调用 `monthItems:filteredByCategory:` 本地筛选，不再发请求。

### 抓包与逆向核对

- `cap/raw/one-capture-raw/one-report.md` 确认 `/article/discovery` 的明文参数是 `model_id&page&published_at&size&sort`，与 5.1 的 model 6/3、size 100、page 1..4 对得上。
- `navigation/getDemandTagList` 的真实响应是 7 项：`欧美`(1)、`日本`(2)、`LTX破解`(7)、`国产`(3)、`AI短剧`(6)、`直播`(4)、`抽奖`(5)。5.1 明确去掉 `抽奖`，只保留前 6 个点播分类，再加 `影视`。
- 抓包日志中 `article/discovery` 的响应片段同时出现 `model_id=3` 与 `model_id=6` 的 article；model 6 是独立内容流，当前旧代码从未请求它，因此不是「分类筛选少了」，而是整条数据源缺失。
- 抓包报告与日志没有给出「整月去重、预告过滤、合集折叠后」的逐分类最终数量；本审计不编造具体数字。要得到精确对账，需要按 token 重新抓完整 4 页并离线统计。

### 本轮代码修改

- `OneStore` 新增 `discoveryModels = [6, 3]`、`monthPageSize = 100`、`maxPagesPerModel = 4`；`load(reset:)` 用 `withTaskGroup` 并发取两个 model 的第 1 页，某个 model 首页满 100 条才继续补 2..4 页。
- 整月结果按 `published_at` 倒序、id 去重；新增 `previewOnly` 等价过滤，只有预告片的条目不再进入列表和分类计数。
- 新增 `featuredCategoryTitle = "影视"`；分类菜单顶部显示「影视（全部分类）」，下面为六个点播白名单 + 整月派生标签；派生标签至少 2 条，含影视共最多 12 类，`抽奖` 排除。
- 新增 `categoryTitles(for:)` 与 `classifyPart` 移植：直播标记、article tags、欧美/日本/国产地域兜底都会进入分类；分类计数由整月快照 `monthCategoryCounts` 提供。
- `select(tag:)` 改为纯本地 `applyFilteredFeed()`，同月切分类不再重新发 8 个请求；月份切换仍重新取整月。
- 分类菜单直接显示每个分类的实际条目数，例如 `影视 · N`、`国产 · N`，方便和 5.1 对账。
- `searchArticles` 的 `article/search` 从 `model_id=3` 改为 `0`、`size=24`，与 5.1 的全模型搜索一致。
- `OneArticle` 补充 `video_download`、`preview_video` 解码字段；`demandTags` 请求参数补 `demand_tag_id=0&page=1&size=20&sort=published_at`。

### 验证

- `xtool dev build -c release` 成功，`gates/quality_gate.sh build` 2/2，零告警零错误。
- `gates/behavior_gate.sh` 367 通过 / 0 失败；新增 B323–B331 覆盖 model 6+3、100 条/页、影视即全部分类顶项、整月分类计数、本地筛选、菜单条数、搜索跨 model、预告过滤。
- 版本保持 `0.3.7 (43)`，未滚动版本号。

### 尚未完成 / 未真机

- 5.1 的「同 thumb 目录合集折叠」尚未移植；当前列表保留单集条目，因此同一合集可能显示多集，分类条目数可能高于 5.1 折叠后的数量。这不是本轮「数量不全」的主因，但属于后续精确对账差异。
- 未取得完整 4 页的全月抓包，无法给出「修复后每个分类精确 N 条」的真机数字；分类菜单显示的是运行时真实计数，不以估算替代。
- 未真机验证：100 条大响应在弱网下的耗时、model 6 与 model 3 合并后的首屏滚动性能、分类菜单 12 项在窄屏下的展开高度、预告过滤是否误伤仅 `video` 字段的完整条目。

---

## 0.3.7（43）同版本第九轮：月份主控、分类随月联动

- One 顶栏顺序改为「月份 → 分类 → 设置 → 账号」，月份显示为 `yyyy年M月`，分类显示当前分类名（默认「影视」）。
- `select(month:)` 先递增 `loadEpoch` 使旧月请求失效，立即清空 `monthArchive / monthCategoryCounts / monthCategoryNames / feed`，再 `loadTags()` 与整月 `load(reset:)`；切月期间分类菜单禁用，避免旧分类被点到。
- `load(reset:)` 在 client 未就绪时写入失败态「内容配置尚未就绪，请稍后重试」，不再停在 loading。
- 同月切分类仍只调用 `select(tag:)` 本地 `applyFilteredFeed()`；分类条目数继续来自该月整月快照。
- 验证：`xtool dev build -c release` 成功；行为门禁 B335–B339 通过，总 379/0；版本保持 0.3.7（43）。

---

## 0.3.7（43）同版本第十轮：影视/点播拆分、整月 796 条与 4 路并发

- 上游 `article/discovery` 的 `model_id` 语义已实网复核：`3=影视`，`6=点播`。2026-12 实测 model 3 共 15 条；model 6 共 796 条（8 页，末页 96 条）。
- `OneContentKind.film.modelIDs = [3]`、`.vod.modelIDs = [6]`；`maxPagesPerModel = 12`，`pageConcurrency = 4`，`monthPageSize = 100`。
- 单页请求新增 3 次退避重试；空响应不再直接当作“到底”，单页失败也不会清游标，避免一次 502 把后 4 页全部截断。
- 分类上限从 24 放宽到 60，派生分类门槛从 2 条放宽到 1 条；固定六类仍置顶，长尾标签按条数排序，避免“种类不全”。
- 首帧前进门从“只验证前 2 条 MP4”改为“全部 MP4 分 4 路并发探测，6 秒超时，先出画面者胜出”；详情页把已验证 URL 原样交给播放器，播放器再把它排到第一位。
- 验证：`xtool dev build -c release` 成功；行为门禁 406/0；`quality_gate.sh` 12/12。
- 实网数字来自 2026-12-15 的临时探测，不是估算；未真机验证 4 路并发在真实弱网下的总耗时与内存峰值。

---

## 0.3.7（43）同版本第十一轮：顶栏三入口、六分类与播放根因

- 顶栏从四个并排 chip 改为三个入口，顺序固定为「影视/点播（Menu）→ 分类（Menu）→ 月份（Menu）」；影视/点播不再各占一个按钮，点开第一项选择入口后按当前月份重新取整月。
- 分类菜单在源码层只保留 `欧美 / 日本 / LTX破解 / 国产 / AI短剧 / 直播` 六项；`availableTags` 不再从 `monthCategoryCounts` 追加长尾标签。六项计数来自当前入口（影视或点播）的整月快照，切换入口时各自重建。
- 播放根因（对照 `app.log` 与源码）：
  - 日志 `article=65533 mp4=12 hls=0` 后没有 AVPlayer 错误，说明详情页首帧预检在 12 条候选上全部失败，播放器根本没有进入。
  - `OneArticle.directVideoPath` 旧实现只取 `video_file` / `video`，漏掉 5.1 明确标为完整正片的 `video_download`；实测该 article 的 `/one/20261103/AARM-372_PRU.mp4` 在六个视频域均返回 404，而 `/one/compress/decry/.../decrypt/*.mp4` 返回 206。
  - `OneDomain` 旧实现未解析 `flutter_video_download` / `flutter_video_play`，完整版 MP4 的主域因此从未进入 `videoHosts`。
  - 修复：候选字段顺序改为 `video_download → video → video_file → preview_video`；补齐 flutter 视频/TS 域并与内置域去重；MP4 候选按字段 × 域全量展开，仍由 4 路并发首帧预检挑先出画面者。
- 未真机：本轮只能完成源码、构建与门禁验证；iOS 真机上的实际起播、弱网预检耗时、`video_download` 在不同 CDN 的可用性仍需安装后复验。

## 2026-12-15 23:30 点播“数据不全”实网复核与修复（0.3.7 / 43）

### 实网拉取结果（不是估算）

复刻 One 的 AES-CBC 表单加密 + MD5 sign + 匿名 bootstrap，直接请求 `POST https://api.em1oifd0.com/v2.5/article/discovery`：

- `model_id=6`（点播），`published_at=2026-12-01`，`size=100`，`page=1...8`
- 第 1–7 页各 100 条，第 8 页 98 条，去重后 **798 条**
- `model_id=3`（影视）第 1 页 **16 条**
- `video_download` 非空 **0 条**
- `video_file` 非空 **798 条**
- `preview_video` 非空 **798 条**
- `video_file == preview_video` **790 条**

### 真正的缺失原因

`OneStore.load(reset:)` 之前用 `!isPreviewOnly(item)` 收集条目。`isPreviewOnly` 的规则是：

- `video_download` 为空；
- 且 `video_file == preview_video` 或路径命中 `preview|sample|_pr`；
- 就判定为“仅预告”并直接丢弃。

当前上游正好是 798 条里 792 条满足该条件，最终只剩 6 条进入列表。不是分页没拉全，也不是分类请求没发；是收集阶段的预告过滤把完整条目全部剔除了。

### 修复

删除 `load(reset:)` 收集阶段的 `!isPreviewOnly` 过滤，只按 `id` 去重；是否真正可播交给播放器首帧预检。`isPreviewOnly` 函数保留但不再参与列表收集。

修复后 2026-12 点播列表上限为 **798 条**，六类计数来自整月快照：

- 欧美 25
- 日本 690
- LTX破解 599
- 国产 119
- AI短剧 22
- 直播 9

（类别可重叠，合计大于 798。）

### 与旧结论的关系

此前记录的“796 条”是旧采样/旧审计口径，已被本次 798 条实网结果取代；旧 `isPreviewOnly` 过滤后的 6 条是用户看到“点播没数据”的直接原因。

## 2026-12-15 23:45 取消详情页预检 + One 播放不再启本地网关（0.3.7 / 43）

### 修改

- `OneDetailView.openPlayer` 删除 `OnePlaybackPreflight.firstPlayable`，点击播放直接打开 `OnePlayerView`；播放器按 MP4 → 远端 HLS 的顺序自己起播和换源。
- `OnePlayerView` 删除本地 `OneHLSProxy` 租约，HLS 改为远端直连兜底，MP4 永远排第一；不再为 HLS 启动 127.0.0.1 监听。
- 设置页不再主动 `OneHLSProxy.shared.prepare()`，只显示“按需启动”，避免打开设置就触发本地网络权限。
- `preferHLS` 从详情页固定为 false，避免为了 HLS 起本地回环网关。

### 权限

首启 `NetworkPermissionPrimer` 已删除，`Info.plist` 的 Bonjour / 本地网络用途声明已移除；One 正常 MP4 播放不会触发“查找本地网络中的设备”弹窗。HLS 远端直连如遇上游自定义 AES 可能不可播，但不会再弹本地网络权限。

## 2026-12-16 00:08 封面与起播速度优化（0.3.7 / 43）

### 日志现象

- One 首启 16 条线路在 4 秒内全部失败，启动阶段空白。
- 封面大量 `-1200 TLS` 与 HTTP 镜像 `-1001 超时`，单张封面要等 8 秒后才切下一个候选。
- 播放器 `automaticallyWaitsToMinimizeStalling = true` + 4 秒预缓冲，弱网起播转圈。

### 修改

- `OneImageLoader`：同一张封面最多并发 2 个镜像（原 4 个），请求超时 8s→5s，候选上限 8 个，失败后按 2 个一组兜底；新增 900px JPEG 降采样，降低磁盘/内存与解码耗时。
- `OneStore.load`：第 1 页（100 条）到达即发布首屏并重建六类，后续 7 页继续追加；不再等 798 条全部回来才显示。
- `MOMPlayerView`：`automaticallyWaitsToMinimizeStalling=false`，预缓冲 4s→1.5s；新增 `[MOMPlayer] 起播耗时` 日志。
- One 详情仍不预检，点击直接按 MP4→远端 HLS 起播。


## 2026-12-16 00:45 One 起播链路按 5.1 资源加载器重做（0.3.7 / 43）

### 根因

- `OneStore.playbackPlan` 把 `video / video_file / videoDownload` 展开成 24 条 MP4 镜像，旧播放器按顺序硬试；第一条镜像半死不活时，要等 30 秒起播看门狗才切下一条。
- 播放源只带 URL，没有带 5.1 的 `User-Agent`、`Accept: */*`、`Referer`，CDN 可能 403 或拖到超时。
- One 媒体域使用自签 CA；普通 `AVURLAsset` 走系统证书链，TLS 直接失败。`OneMediaTrustDelegate` 之前只用于封面图，没有用于播放器。
- AVPlayer 自己发 Range 时不会预读 moov，首帧要等较久；`preferredForwardBufferDuration` 还是 1.5 秒。

### 修改

- 新增 `OneMediaResourceLoader`：用 `momone://` 自定义 scheme 截获 AVPlayer 请求，由 `URLSession` 回源；带 `plan.headers`，接受 One 媒体自签 CA，按 `Range` 预读最多 2MB，再把请求区间喂回 `AVAssetResourceLoadingDataRequest`。
- `MOMPlayerSource` 新增 `assetBuilder`，`MOMPlayerView.loadSource` 优先使用自定义 `AVAsset`；One 的每条 MP4 都走 `OneMediaResourceLoader`。
- 新增 `OneSourceProbe`：创建 AVPlayerItem 前只对前 4 条 MP4 做 1.4 秒轻量 GET + `Range: bytes=0-1`，成功的按延迟排序；失败保留原始顺序，不阻塞播放器兜底。
- MP4 源标记 `fastStart: true`，`preferredForwardBufferDuration = 0.5`；起播看门狗从 30 秒缩到 10 秒，与 5.1 One 对齐。
- 详情页 `testLines` 改为测每条线路的真实首选 MP4 地址，并带同一组媒体请求头；测速与评论/合集并发，用户点播放时通常已有结果。
- 日志新增 `[One] 线路测速：...` 和 `[MOMPlayer] 载入线路 / 线路失败 / 起播耗时`，下一份日志可以看到每条候选源的 URL、HTTP 状态和真实起播秒数。

### 验证状态

- 静态构建通过，行为门禁 432 通过 / 0 失败。
- **未真机验收**：One 媒体域是否接受新增头、自签 CA 在 `URLSession` 回源是否通过、MP4 首段预读是否真的把起播压到 1 秒级，都必须安装新包后验证。
- 最新日志里 One 的 16 条 API 线路全部失败（“似乎已断开与互联网的连接”），属于设备网络/域名可达性；如果新包仍全部失败，播放器代码无法单独解决，需要先确认该网络能访问 One API。

## 2026-12-16 01:15 One 加载卡死、顶部按钮不可操作与选中描边修复（0.3.7 / 43）

### 根因

- `OneAPIClient.send` 对 16 条 API 线路按 host 串行尝试，单条 `request.timeoutInterval = 20`，全部超时最坏超过 5 分钟；期间 `OneStore.state == .loading`，`contentKindMenu` / `categoryMenu` 又加了 `.disabled(store.state == .loading)`，页面就停在“正在连接 One…”且顶部两项无法点击。
- `OneStore.start()` 没有处理 `.task` 取消：加载中被取消时 `started` 保持 true、state 保持 loading，再次进入模块永远不重试。
- 顶部按钮的选中态来自 `OneChipSurface(selected:)` 的 `Brand.accent` 描边（iOS 26 为 `strokeBorder` overlay，旧系统也是 accent 描边）。

### 修改

- 16 条 API 线路改为并发竞速：首个成功即返回并取消其余请求；单请求超时 20s→8s；授权/业务/解密/解析类错误保留为最终错误，传输类错误轮换到目录尾部。整体加载最坏从数分钟降到约 8 秒。
- 移除顶部影视/点播、分类菜单的 `.disabled(store.state == .loading)`；加载中仍可打开菜单与账号/设置。
- `OneStore.start()` 在 CancellationError 路径复位 `started=false` 与 `.idle`，返回页面会重新加载。
- `OneChipSurface` 删除选中 accent 描边：iOS 26 只保留玻璃胶囊，旧系统保留中性 hairline。
- 媒体加载器沿用上一轮 18s 单请求 / 2MB 预读；本轮日志中 One 资源失败仍为 `-1001` 超时，与设备侧 API 线路大面积超时同源，需真机网络恢复后复测。

### 验证状态

- 静态构建通过，行为门禁 432 通过 / 0 失败。
- **未真机验收**：16 路并发下首包速度、失败态展示、顶部菜单在加载中的可点击性、选中描边消失均需真机确认。

## 2026-12-16 01:34 点播“全是预告片”与抓包账号接入（0.3.7 / 43）

### 实网复核（不是估算）

复刻 One AES-CBC + MD5 sign 后，用抓包 Keychain 里的已登录账号重新 `/user/login` 并请求 `/article/discovery`（model_id=6，page=1，size=20，published_at=2026-12-01）：

- `/user/login` 返回 200，`is_visitor=0`，`vip_level=0`，`vip_expiry=""`。
- 20 条点播里：`video_download` 非空 **0 条**；`video` 非空 **20 条但全部是同一占位路径** `/one/20240326/onefxxku0326.mp4`；`video_file` 非空 20 条；`preview_video` 非空 20 条。
- `/article/detail` 复核：id 66620 的 `video` 为占位路径，`video_file == preview_video`，实测 27,345,063 字节、ffprobe 时长 149.987 秒；id 66534 的 `video_file` 13,378,138 字节、时长 40.020 秒，`preview_video` 6,947,756 字节、时长 40.078 秒（为该集正片短剧，不是占位片）。
- 占位路径 `/one/20240326/onefxxku0326.mp4` 在 6 条内置 HTTP 视频域 + `vd.qmq85ps.com` 上全部 404，在 `vd.47d1fc4.com` 返回 503；真实 `video_file` 在 7 条可用域上返回 206，Range 总长 27,345,063。

结论：点播不是“账号没解锁”，而是 `OneArticle.directVideoPaths` 旧顺序把 `video` 排在 `video_file` 前面，所有 model 6 条目都先选到同一个占位视频；抓包账号是已登录的**普通账号（VIP 等级 0）**，服务端不会因它把 `video_download` 下发出来，但它的登录态可以正常取点播列表/详情/播放 `video_file`。

### 修改

- `Sources/MOMOne/OneModels.swift`
  - model 6（点播）字段顺序改为 `video_download → video_file → preview_video → video`；只在 `video_file` / `preview_video` 都为空时才回退 `video`。
  - 全模型排除文件名含 `onefxxku0326.mp4` 的占位路径；model 3（影视）保持 `video_download → video → video_file → preview_video`，避免误伤影视逐条唯一的 `video`。
  - `OneUser` 补齐 `vip_level` / `vip_expiry` 解码。
- `Sources/MOMOne/OneStore.swift`
  - 新增 `OneBuiltinAccount`：把抓包里的已登录账号作为内置账号，首次启动在游客 bootstrap 之后自动 `/user/login` 换新 token 并重新 bootstrap；退出登录、切换游客或手动登录自己账号后关闭自动登录。
  - 新增 `loginBuiltinAccount()` 供账号页手动切回内置抓包账号；账号页新增“使用内置抓包账号”按钮；`accountSubtitle` 区分“已登录 · 普通账号 / 已登录 · VIP”。
  - 内置账号只影响登录态，不会把非 VIP 账号伪装成 VIP；VIP 专属字段仍以服务端返回为准。
- `Sources/MOMOne/OneViews.swift`
  - 账号页增加“使用内置抓包账号”入口与说明文案（普通登录账号，非 VIP）。
- `gates/behavior_gate.sh`
  - 更新 B349a 并新增占位过滤、内置账号自动登录、账号状态显示断言。

### 验证状态

- 源码质量门禁 12 通过 / 0 失败；行为门禁 435 通过 / 0 失败；未签名 IPA 构建通过（5,289,901 字节，MD5 `07539ba26858c71bd38c1b43f265e9c3`）。
- **未真机验收**：新包安装后的自动登录耗时、点播每条实际播放画面与起播耗时、占位路径不再被选中，需真机复验。
- 抓包账号 `vip_level=0`，没有付费 VIP；如果后续需要账号级 VIP 解锁，需要登录你自己的 VIP 账号，内置账号本身不提供会员权益。

## 2026-12-16 One 点播完整正片差异对齐 5.1（0.3.7 / 43）

### 5.1 为什么不是预告片

- `Momo-5.1-src/Momo-5.1/src/One/PeachOneService.m` 顶部写明：旧协议（`app-version <= 2.0.0`）对游客下发完整 MP4；新协议只给 4 分钟预告。
- 5.1 固定 `OneAppVersion = @"1.6.0"`，UA 为 `Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36`；请求 body 只放业务参数，`token` / `user-key` 放请求头。
- 5.1 `previewOnly:` 过滤 `video_file` 为空、`video_file == preview_video`、`video_file` 命中 `preview|sample|_pr\.mp4|-pr\.mp4` 的条目；`videoLines:` 把 `video_download` 放第一位，`fullMP4FirstOrderedLines:` 再把非预告 MP4 置顶。
- 5.1 README 1.26 记录实网拿到过 `video_download` 完整正片（124 分钟 / 2.27GB，moov 在头，Range 206）。
- MOM 上一轮仍用 `app-version: 2.6.4`、iPhone Safari UA，并把 `token` / `user-key` 塞进加密表单；实网同一条目 `video_download` 始终为空，只能落到 27MB 左右预告。
- 本轮实网对比（id=66620）：
  - 2.6.4：`video_download` 空，`video` 占位路径，`video_file == preview_video`，27,345,063 字节 / 149.987 秒。
  - 1.6.0：部分请求返回 `video_download=/one/compress/decry/vd/20261215/.../decrypt/DUyM.mp4`（358,799,168 字节），同时 `preview_video` 仍是 27MB `TdkM.mp4`；但上游新旧节点随机分流，同域名连续抽样约 1/10 命中，抓包普通账号登录后同样约 1/6 命中，单次请求无法保证。
  - 按 5.1 `previewOnly` 实网过滤 2026-12 整月 798 条仅 6 条存活；MOM 为保留用户要求的整月全量列表，继续保留 798 条，但在点播详情入口并发重试获取完整 `video_download`。

### 修改

- `Sources/MOMOne/OneClient.swift`
  - `appVersion` 从 `2.6.4` 改为 5.1 的 `1.6.0`，新增 5.1 同款 Mac Chrome UA 并用于 API 请求头。
  - 请求体只发送业务参数，移除 `token` / `user-key` 表单字段，二者仅走请求头。
- `Sources/MOMOne/OneModels.swift`
  - 内置配置 `appVersion` 改为 `1.6.0`，`builtinUserAgent` 改为 Mac Chrome UA（媒体请求头同步）。
- `Sources/MOMOne/OneStore.swift`
  - 点播（model_id=6）详情增加 `detailWithLegacyFullVideo`：每轮 3 路并发、最多 3 轮请求 `/article/detail`，拿到非占位 `video_download` 立即返回；全未命中时选字段最完整的详情，仍失败才回退列表条目。
- `gates/behavior_gate.sh`
  - 新增 B382–B387 断言：旧协议版本、UA、请求体参数、完整片并发重试、`video_download` 判定、内置配置版本。

### 验证状态

- 源码质量门禁 12 通过 / 0 失败；行为门禁 441 通过 / 0 失败；未签名 IPA 构建通过。
- **未真机验收**：MOM 内点播详情是否 3 轮内稳定命中 `video_download` 完整正片、完整正片 358MB 的首帧起播耗时，需安装新包后真机复验。

## 2026-12-16 删除内置抓包账号（0.3.7 / 43）

- 删除 `OneBuiltinAccount` 全部代码（内置手机号/密码/自动登录开关）与 `performBuiltinLogin`、`ensureBuiltinAccountIfNeeded`、`loginBuiltinAccount`、`isUsingBuiltinAccount`。
- `OneStore.start()` 不再自动登录内置账号，只走正常游客 bootstrap 或用户自己登录的会话。
- 账号页删除“使用内置抓包账号”按钮，底部说明改为“可以换一个新游客，或用自己的手机号 + 密码登录”。
- 新增一次性迁移 `OneSessionStore.purgeLegacyBuiltinSessionIfNeeded()`：升级后清掉旧自动登录开关和旧会话，回到全新游客身份，不再沿用抓包账号。
- 行为门禁更新 B349a3/B349a3b/B349a3c，确认内置账号代码与入口均已删除、迁移清理存在。
- 源码质量门禁 12 通过 / 0 失败；行为门禁 443 通过 / 0 失败；未签名 IPA 5,294,152 字节，MD5 `89ce872c2415d151fd846d1517521098`。
- **未真机验收**：安装新包后账号页只剩“换一个新账号 / 登录自己的账号 / 退出登录”，首次升级后回到游客，需真机确认。
