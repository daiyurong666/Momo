# MOM-Android 0.4.4 全量性能审查报告（第四十五轮）

- 审查日期：2026-12-29
- 审查对象：`UiUiShell/app/src/main` 第一方全部代码（Kotlin/Java/C++/JNI，212 个文件、约 72,003 行），以及 vendored `UiUi` 的渲染关键路径（`External/IPR/Source/Core/Rendering`、`Platform/Android`、`Source/Images` 等）
- 版本事实：当前源码版本保持 `0.4.4 / build 8`（本轮未滚动版本）
- 审查性质：**仅性能导向的静态代码审查 + 既有诊断日志复核；本轮未修改代码、未构建、未做真机验收**
- 审查依据技能：`doubao-coding-optimize-performance`（冻结事实、区分静态与观测证据、不虚构未实测收益）

> 结论边界：`logs_r44/logs/render.log` 是第四十四轮修复前的旧构建日志，只能说明旧构建的瓶颈分布，不能当作当前源码/第四十四轮产物的性能结论。当前源码里仍存在多处可直接由代码证实的严重卡顿机制，见下方 P0/P1。

---

## 一、结论总览

| 优先级 | 编号 | 问题 | 直接后果 | 核心证据 |
|---|---|---|---|---|
| P0/严重 | P0-1 | 发现/订阅页任何状态变化或切换 Tab 都整页销毁重建 | 整棵玻璃视图树销毁→重建；触发 LayerChange::Hierarchy 与 SceneSnapshot 全量重算；搜索输入、播放控制、云播进度、切 Tab 都会卡 | `DiscoverSubscriptionPages.cpp:1693,2136-2147,5774-5798,5828-5831,6090,6282,7852-7874,7902-7905` |
| P0/严重 | P0-2 | 发现/订阅/快闪在主线程整包序列化、字符串复制、全串比较、JNI 整包下发与原生整包解析 | 每次状态变化都在主线程做 O(页面数据量) 的字符串工作；每次输入法 composing 字符都会触发；隐藏 Tab 仍在跑 | `MainActivity.kt:205-237`、`UiUiShellHost.kt:353-405`、`ShellHostView.kt:187-235`、`DiscoverViewModel.kt:3865+`、`SubscriptionViewModel.kt:1789+`、`UiUiShell.cpp:644-654` |
| P0/严重 | P0-3 | 发现/订阅列表未虚拟化，一次性创建全部卡片；每张卡片默认独立 Regular 玻璃背板，卡片内角标又是独立玻璃层 | 列表滚动每帧处理全部卡片节点和大量玻璃捕获；旧日志 GPU 中位 54.82ms、bc 中位 9.5、bd 中位 64.73Mpx，玻璃背板是首要慢帧原因 | `DiscoverSubscriptionPages.cpp:133-161,153-161,2490-2525,2693-2734,3595-3603,3841-3849,4579,7141`；旧日志 `render.log` |
| P1/高 | P1-4 | 快闪页只挂 3 个 cell，却急切构造全部 cell；快闪搜索每输入一个字符（含拼音 composing）整块浮层 clear + build | 首次载入/恢复快照时创建上百个含多层玻璃/模糊的 cell；输入法逐字符整页重建浮层，输入明显卡顿 | `FlashPageView.cpp:1756-1788,1914-1975`、`FlashRecognitionOverlay.cpp:511-512,573-630,767-835`、`ShellHostView.kt:244-290` |
| P1/高 | P1-5 | 快闪缩略图/识图封面在 JNI 主线程同步解码 `Image::fromData`，且缩略图到达会触发整包 payload | 每次缩略图到达都在主线程做 JPEG/PNG 解码 + 全量序列化 + 原生整包解析；多张连续到达时掉帧明显 | `FlashViewModel.kt:955-984`、`ShellHostView.kt:213-235`、`FlashPageView.cpp:1980-1994`、`FlashRecognitionOverlay.cpp:664-696`、`UiUi/Source/Images/Image.cpp:31-36` |
| P1/高 | P1-6 | 快闪 JAV 全站搜索每个分页都两次全量扫描整份 JSON 索引并构造全部命中后排序；翻页再次全扫 | 搜索/加载更多时持续占用 CPU 与内存分配，触发 GC 和主线程调度抖动，长列表搜索体验差 | `JavSearchIndex.kt:44-93`、`FlashSearchRepositoryImpl.kt:43-80`、`FlashViewModel.kt:570-590` |
| P1/高 | P1-7 | UiUi 增量渲染路径即使零变更，每帧仍 O(全部图层数) 遍历、对每个节点 weak_ptr.lock()、分配多份全量临时数组；`prepareRasterCache` 每帧新建 excludedNodes 并全扫图层 | 每帧固定基线开销随图层数增长，抵消第四十四轮减少挂载层的收益，滚动时持续占用 CPU | `SceneSnapshot.cpp:880-955`、`FrameFilters.cpp:113-142` |
| P2/中 | P2-8 | `DiagnosticsLogger.log` 在 `@Synchronized` 下同步 appendText，很多调用落在主线程协程上下文 | 点击/切页/设置变更时可能被磁盘 IO 阻塞数毫秒到数十毫秒 | `DiagnosticsLogger.kt:42-49`、`DiscoverViewModel.kt:435`、`SettingsViewModel.kt:137-143,164-168` |
| P2/中 | P2-9 | 发现页进入/刷新路径存在主线程同步磁盘/首启拷贝：`feedCache?.load(cacheKey)` 直接读文件解析 JSON；`BrandAssets.ensure` 在 ViewModel init 检查/复制资源；模块点击同步读 SharedPreferences | 进入发现模块/刷新首屏时可能额外卡一帧 | `DiscoverViewModel.kt:294-311,406-430,3475-3495`、`DiscoverFeedCache.kt:31-56`、`BrandAssets.kt:16-34` |
| P2/中 | P2-10 | 设置页 `applyState` 解析整包后无条件 `rebuild(true)`；快闪 `applyState` 在非进度变化时对全部 cell 执行隐私/Chrome/占位全量同步 | 设置页状态变化或快闪任何非进度状态变化都会重建/遍历整棵玻璃子树 | `SettingsPageView.cpp:1212-1222`、`FlashPageView.cpp:1914-1980` |
| P2/中 | P2-11 | 封面预取并发 12 路、一次可预热 100 张，解码在 IO 线程但每张落盘都回调主线程 JNI 刷新；`CoverCache.key` 每次 SHA-256 + `%02x`.format | 滚动期间后台解码/GC/主线程回调争用，且 payload 序列化中每个封面路径都重复算哈希 | `CoverCache.kt:52-55,74-101,141-160,174-177`、`DiscoverViewModel.kt:984-992` |

---

## 二、旧构建日志观测（只作线索，不代表当前 0.4.4 build 8 产物）

来源：`logs_r44/logs/render.log`（2026-12-29 11:12:00–11:15:59 段，旧构建）。

- 慢帧记录：**180 条 `Perf: SLOW`**。
- 其中判定为“图层全量重建”的帧（`layers` 第二项 > 第一项 80%）：**58 条**
  - `ren` 中位数 **129.85ms**，最小 62.19ms，最大 962.16ms
  - `ana` 中位数 **86.155ms**
  - cause 分布：`SCENE_ANALYSIS` 51 条、`UI_UPDATE_LAYOUT` 3 条、`GLASS_BACKDROP` 2 条等
- 其余增量帧：**122 条**
  - `ren` 中位数 **64.125ms**，最小 20.16ms，最大 279.15ms
  - `ana` 中位数 **12.29ms**，`anaGeo` 中位数 8.865ms
  - cause 分布：`GLASS_BACKDROP` 60 条、`SCENE_ANALYSIS` 34 条、`MAIN_THREAD_GAP` 20 条等
- 全部 180 条 SLOW 中：`gpu` 中位数 **54.82ms**，最大 106.2ms；`bc` 中位数 **9.5**，最大 28；`bd` 中位数 **64.725Mpx**，最大 119.78Mpx。
- 末尾 SUMMARY：`fps=4.3 drawn=16 slow=18 slowPct=81% top=GLASS_BACKDROP(13) bcAvg=4.5 gpuAvg=48.81ms`。

解读：

1. 旧构建慢帧分为两类：**全量重建（SceneSnapshot 重新分析全部图层）** 与 **稳态增量帧里的玻璃背板/场景分析成本**，二者都超过 16.67ms 预算。
2. 当前源码（第四十四轮已修改）减少挂载层数的方向是正确的，但它没有消除 P0-1/P0-2/P0-3 的整页重建、主线程整包处理和列表全量玻璃卡片；因此**必须新构建真机复测**，重点观察 `lrc/lrh`、`layers` 第二项、`anaGeo/anaCmp`、`bc/bd`、`gpu` 是否下降。

---

## 三、问题详情与修复方向

### P0-1 发现/订阅页：任何状态变化 + 每次切 Tab 都整页销毁重建

**代码事实**

- `DiscoverSubscriptionPages.cpp`
  - `Discover applyState`（1693）：`const bool changed = payload != lastPayload; if (!changed) return; ... if (changed) scheduleRebuild();`（2136）。
  - `scheduleRebuild()`（2139-2147）把 `rebuildContent()` 推迟一轮执行；`deferOnOwner`（301-313）在取不到 `EventDispatcher` 时直接同步执行 `action()`。
  - `rebuildContent()`（5774-5798）：`coverReceivers.clear()`、`clearChildren(content)`，随后重新 `rebuildList/rebuildModule/rebuildDetail`，并重建 ONE 面板/Sheet/遮罩。
  - `DiscoverPageView::setInsets`（5828-5831）：无条件 `impl_->rebuildContent()`。
  - Subscription 同样：`applyState` 6090 → `if (changed) scheduleRebuild()` 6282 → `rebuildContent()` 7852-7874；`setInsets` 7902-7905 无条件重建。
- 触发高频状态变化的具体入口：
  - 搜索框每个字符：`DiscoverViewModel.onSearchInputChanged`（1191-1194）直接写 `_uiState.query`；
  - ONE 播放器暂停/倍速/静音/拖动：`DiscoverViewModel.kt:2924-3008` 均写 `_uiState`；
  - LTX 云播进度：`updateLtxCloudProgress`（1510-1520）由进度回调（1576-1577）每个百分点调用；
  - 切换 Tab：`ShellRootViewController::attachOnlySelectedPage`（266-305）每次选中发现/订阅都调用 `setInsets(safe)`，命中上述无条件 `rebuildContent()`。
- **隐藏 Tab 也会重建**：第四十四轮把非当前 Tab 的页面从 `contentHost_` 移除（280-285）。但 `MainActivity` 在 Activity `STARTED` 时持续收集所有页面状态（205-237），且 `UiUiShell.cpp:644-654` 无条件调用 `page->applyState(text)`。隐藏页面 `applyState` 仍会 `scheduleRebuild()`；由于页面已脱离视图树，`eventDispatcherForView(owner)` 取不到 dispatcher 时 `deferOnOwner` 直接同步执行 `rebuildContent()`（301-313）。这意味着**在快闪页滑动时，后台发现/订阅状态变化仍可能在主线程同步重建隐藏页的整棵玻璃树**。

**影响**

- `clearChildren(content)` 会造成大量 `removeFromSuperview`/`addSubview`，产生 `LayerChange::Hierarchy`，导致 `SceneSnapshot::prepareLayersIncrementally` 判定重建并全量分析所有节点；旧日志中全量重建帧 `ren` 中位 129.85ms、最大 962.16ms。
- 重建还要重新创建大量 `VisualEffectView` 玻璃对象（见 P0-3），触发新图层、玻璃捕获、布局与绘制。
- 因此搜索输入、ONE 播放器按钮、LTX 云播、点击切换 Tab、隐藏页后台数据更新都会造成整页级卡顿。

**修复方向（整文件重写时执行）**

1. `setInsets` 增加等值早退（参考 `FlashPageView::setInsets` 2245-2252），避免 Tab 切换重复重建。
2. 将 `applyState` 拆成“结构变化”与“局部状态变化”两类：
   - 结构变化（stage/selectedId/categories/items/detail 等）才 `rebuildContent()`；
   - 输入框文字、播放器控件状态、云播进度等只更新对应 label/按钮/进度控件，不销毁整个 `content`；
   - 发现/订阅页建立持久化的列表容器与卡片对象引用，后续只更新数据或可见区间。
3. 未挂载/隐藏页面只记录 `dirty = true`，等页面重新 attach 或下一帧可见时再重建；`scheduleRebuild` 在 owner 不在窗口时不要同步 `rebuildContent`。
4. 把列表改造成窗口化/复用池（至少只挂可视区 ±1 屏的卡片），从根上减少单次重建的节点数和玻璃层数。

---

### P0-2 主线程整包 payload：序列化、拼接、比较、JNI 复制、原生解析

**代码事实**

- `MainActivity.kt:205-237`：`repeatOnLifecycle(STARTED)` 下同时收集 `flashViewModel.uiState`、`discoverViewModel.uiState`、`subscriptionViewModel.uiState`，不判断当前 Tab 是否可见。
- `UiUiShellHost.kt:353-405`：
  - `renderDiscover` / `renderSubscription` 每次状态变化都在主线程调用 provider 生成完整字符串；
  - `payloadWithAppearance`（362-365）非空时再执行 `appearance + "\n" + base` 产生一份完整拷贝；
  - `if (payload != renderedDiscoverPayload)` 对整串逐字符比较，变化后再整串保存并调 JNI。
- `DiscoverViewModel.toNativePayload`（3865 起）和 `SubscriptionViewModel.toNativePayload`（1789 起）每次遍历页面全部 `items/detail/comments/episodes/options/线路/专题` 等字段，使用 `buildString + appendLine` 生成大量行。
- `CoverCache.expectedPath`（52-55）在 payload 构造中对每个封面 URL 调用 `key()`（174-177）：每次 `MessageDigest.getInstance("SHA-256") + digest + joinToString("%02x".format)`；列表/详情/评论头像/剧集封面都重复算。
- JNI `UiUiShell.cpp:644-654`：`GetStringUTFChars` 后立即 `std::string text(chars)` 再复制整串，随后 `DiscoverPageView::applyState` 内 `parseStatePayload` 构建 `unordered_map<string_view,string_view>` 逐行解析，并对数十个字段 `valueOf` 拷贝 `std::string`。
- 快闪同样：`UiUiShellHost.kt:187-211` 除播放进度外任何状态都 `state.toNativePayload()`（`FlashUiState.kt:90-200` 遍历全部 items + 识图候选 + 搜索 Jav/Ltx 行），再比较整串并 JNI 下发。

**影响**

- 单次状态变化的主线程成本随页面数据量线性增长（百条 items、评论、选项、封面路径、搜索行）。
- 搜索每输入一个字符、ONE 播放器每按一次按钮、LTX 云播每个百分比进度、快闪缩略图每到达一张，都会重复走这条链路。
- 隐藏 Tab 的状态变化也会在主线程做全量序列化并下发，直接和当前可见 Tab 的滚动/动画抢主线程。

**修复方向**

1. **按可见 Tab 门控**：只对当前可见 Tab 执行 `renderDiscover/renderSubscription/renderFlash/renderSettings`；隐藏页只置 dirty 标记，切回时再发一次完整状态。
2. **状态切片 + 字段级 dirty**：将原生协议拆成“结构快照 + 高频小消息”。高频字段（progress/query/loading/toast/paused/speed/mute 等）走专用 JNI 小接口（参考已有的 `setFlashProgress`、`setSettingsProgress`），不重新生成整包。
3. **缓存封面路径**：`CoverCache` 增加 `ConcurrentHashMap<String, String>` URL→路径缓存；或在数据层生成 item 时只计算一次 `coverPath`，payload 直接取字段。
4. **原生解析复用**：主线程只接收结构化 offsets 或小字段更新；若暂保留行协议，避免 `GetStringUTFChars` 后再构造 `std::string` 二次拷贝，并取消 `valueOf` 对未修改字段的重复字符串拷贝。
5. **合并高频更新**：进度/云播/播放事件做 16ms 或 50ms 合并，只发最后一帧状态。

---

### P0-3 发现/订阅列表未虚拟化 + 每卡独立玻璃背板 + 嵌套玻璃角标

**代码事实**

- 发现/订阅页面用普通 `ScrollView + content View`，`rebuildList/rebuildModule/rebuildOneZone/rebuildHuangguo/rebuildJav...` 里直接 `for (i = 0; i < items.size(); ++i)` 创建全部卡片并 `content->addSubview(card)`：
  - `rebuildOneZone` 3595-3603；
  - 黄果列表 3841-3849；
  - 其它列表 3696、4579；
  - 订阅来源列表 7141；
  - 卡片数量随分页合并持续增长，页面不会回收离屏卡片。
- `makeGlassCard`（133-150）默认不指定 `backdropGroupPrefix`，`makePageGlassCard`（153-161）明确注释“每张可见卡独立、贴合自身视口区域的 UiUi 原生液态玻璃捕获”；因此每张卡片是一个独立 `VisualEffectView` / 玻璃背板成员。
- `buildItemCard`（2490-2525）在卡片内部再创建 `pill = makePageGlassCard(11.0, false)` 作为角标；`buildOneVideoCard`（2693-2734）同样有嵌套玻璃 pill。也就是说一张卡上最多有两个独立玻璃层（卡片本体 + 角标），并且是全项目 106 处 `makeGlassCard/makePageGlassCard` 调用点之一。
- 旧日志证据：SLOW 中 `cause=GLASS_BACKDROP` 在增量帧 122 条里占 60 条；`gpu` 中位 54.82ms、`bc` 中位 9.5、`bd` 中位 64.725Mpx；末尾 SUMMARY 也是 `top=GLASS_BACKDROP(13)`、`gpuAvg=48.81ms`。

**影响**

- 即使不触发整页重建，滚动时每一帧都要遍历全部卡片节点，并处理多张可见卡各自的玻璃捕获与合成。
- 列表越长（翻页/加载更多/快照恢复），场景节点数、弱引用锁定、SceneSnapshot 每帧基线成本、玻璃捕获面积都线性增加；这是“上下滑动一直不流畅”的直接来源之一。
- 嵌套玻璃角标在卡片内部又捕获一次背板，增加玻璃成员数量和采样次数，违反此前确定的“限制同屏玻璃层数量、禁用多层嵌套透明玻璃”原则。

**修复方向（保持 UiUi 液态玻璃不降级）**

1. **列表窗口化/复用**：把 `ScrollView + 全量卡片` 改成按可视区窗口挂载卡片的列表容器（可参考第四十四轮快闪的 `syncCellWindow` 思路），只挂当前屏 + 上下相邻 1~2 张，离开窗口的卡片回收到池中复用；保留原布局尺寸、圆角、字重、颜色和 UiUi 材质参数。
2. **玻璃分组按视口分桶**：不要做整页并集（第四十二轮已证明会撑出巨型纹理），也不要把每张卡单独捕获；按“可视区域分桶”为同屏相邻、同风格卡片建立有限大小的 backdrop group（组范围限制在约一个视口高度），既保持 Regular/Liquid 材质参数不变，又减少 `bc` 和 `bd`。需要用新日志对比 `bc/bd/gpu` 验证。
3. **去掉嵌套独立玻璃 pill**：角标保留在原位置和视觉样式（颜色/圆角/透明度参数保持），改为卡片内容层内的非独立背板视图，或让 pill 与卡片共用同一个受控玻璃组，避免在玻璃上再套一层独立玻璃捕获；最终验收以截图对比确认观感等价。
4. 修复 P0-1 后，列表重建只在结构变化时发生，避免每次状态变化重新创建全部 `VisualEffectView`。

---

### P1-4 快闪 cell 急切构造 + 搜索浮层逐字符整块重建

**代码事实**

- `FlashPageView::rebuildCells()`（1756-1788）：遍历 `builtItems` 全部条目执行 `new FlashCellView(...)` 并 `cell->setup()`，然后才 `syncCellWindow(activeIndex)` 只挂 3 个。`setup()`（519 起）为每个 cell 创建 `privacyBlur VisualEffectView`、`privacyLock`、`centerPlay`、`progressPanel`、`playPause` 等多个玻璃/模糊视图。
- `FlashRecognitionOverlay.cpp`：
  - `parseState`（511-512 附近）把 `searchInput` 纳入 `relevant` 字段哈希，输入每个字符都会改变 `signature_`；
  - 签名变化后 `scheduleRebuild()` → `rebuildNow()`（782-813）→ `buildSearch`，`removeAllChildren()`（817 起）清空并重建整个搜索浮层。
  - `SearchInputConnection`（`ShellHostView.kt:244-290`）在 `commitText` 和 `setComposingText` 都调用 `notifyChanged()`，拼音 composing 每个按键也会触发 `onSearchInputChanged`（`FlashViewModel.kt:505-508`）。
- 同时快闪状态变化（非播放进度）会构造整包 payload（见 P0-2），`FlashPageView::applyState`（1914-1975）解析整包后再遍历全部 cells 执行 `setPrivacy` 等。

**影响**

- 首次加载/快照恢复时即使只看 1 条视频，也会创建全部（快照最多 200 条）带多层玻璃/模糊的 cell：主线程分配大量视图与图层，容易造成首帧长卡顿和内存/GC 压力。
- 搜索页输入时每输入一个字符就清空重建整个浮层（包含搜索栏、结果列表、详情、图片槽位），输入框本身就会卡顿。

**修复方向**

1. 快闪改为**按窗口懒创建 + 复用池**：只创建当前 ±1 cell；不再为离屏条目保留完整 `FlashCellView`/玻璃视图，条目数据与视图分离。
2. 搜索输入拆成两步：`searchInput` 变化只更新原生搜索框文本和光标，不进入 `signature_` 触发布局重建；只有当 `searchKeyword` 提交、结果列表变化、loading/error 变化或详情开关变化时才重建搜索页内容。
3. `QuickSearchInputConnection` 对 `setComposingText` 只更新 composing 显示，不逐字符向 ViewModel 发包；`finishComposingText/commitText` 再合并更新，提交由搜索键触发。

---

### P1-5 快闪缩略图/识图封面在主线程 JNI 解码，并反复触发整包 payload

**代码事实**

- `FlashViewModel.prefetchThumbnails`（955-984）：`repository.fetchThumbnail` 在 `Dispatchers.IO` 取字节，切回主线程后 `_uiState.update` 将 `thumbnails` 写入状态。
- `UiUiShellHost.kt:187-235`：`isProgressOnlyChange` 只豁免 `positionMs/durationMs/isPaused` 三字段；`thumbnails` 变化必然走 `state.toNativePayload()` 全量序列化 + JNI `setFlashState`。
- `ShellHostView.kt:213-220`：主线程收集后遍历 `state.thumbnails`，每张新图调用 `UiUiNative.setFlashThumbnail`。
- `FlashPageView.cpp:1980-1994`：JNI 在 UI 线程调用 `uiui::Image::fromData(std::span(...), 1.0)`，未传 `maxPixelDimension`；`UiUi/Source/Images/Image.cpp:31-36` 的 `fromData` 直接调用 `decodeImage(...)` 做同步解码（JPEG/PNG/WebP 等 CPU 解码）。
- `FlashRecognitionOverlay.cpp:664-696` 的 `setImage` 同样在主线程调用 `uiui::Image::fromData` 解码识图/搜索封面。

**影响**

- 每次滑到新条目会预取 ±1 条目缩略图：连续 3-4 张缩略图到达时，主线程依次执行“整包 payload 序列化→JNI 字符串复制→原生整包解析→JPEG 解码→cell 更新”，极易超过 16.67ms 预算。
- 若缩略图本身分辨率较大（未限制 `maxPixelDimension`），解码后的 RGBA 内存占用也会放大，增加 GC/内存压力。

**修复方向**

1. 缩略图/封面解码移出主线程：在 IO 线程用 Android `BitmapFactory` + `inSampleSize` 降采样到显示所需尺寸（例如最长边 ≤ 420/640px），再通过 JNI 直接传已解码 RGBA 或压缩后的小图；原生 `setThumbnail` 只做上传纹理/替换 Image，不做 JPEG 解码。
2. `thumbnails` 变化走独立的 `setFlashThumbnail` 小接口，不触发 `toNativePayload()`；把 `thumbnails` 从会参与整包比较的状态字段中移出（或用单独的 `Flow`/通道直推）。
3. `FlashRecognitionOverlay` 的图片解码同样移出主线程并限制最大像素尺寸。

---

### P1-6 快闪 JAV 搜索索引每页两次全量扫描 + 翻页重扫

**代码事实**

- `JavSearchIndex.search`（44-93）：
  - 第一次 `readTopLevel(indexJson)` 只读 `cols` 和 `entities`；
  - 第二次 `readTopLevel(indexJson)` 读 `videos` 并构造全部 `Hit`；
  - 全量 `hits.sortWith(...)` 后去重、分页。
- `FlashSearchRepositoryImpl.searchJav`（43-46）把整份索引字符串 `memoryIndex` 常驻内存，12 小时内不失效；每次搜索/翻页都重新解析整份 JSON。
- `FlashViewModel.onSearchLoadMore`（570-590）翻下一页时再次调用 `searchRepository.searchJav(keyword, nextPage)`，也就是再次全量扫描索引并排序，最后只取 `unique.subList(start, end)`。

**影响**

- 即使运行在 `Dispatchers.Default`，大索引的反复全量解析、构造所有命中对象、排序与临时字符串分配会占用 CPU 和内存带宽、触发 GC，间接导致主线程掉帧和搜索翻页等待。
- 每输入/提交一次搜索、每次加载更多都重复做同样工作，用户搜索长列表时系统整体流畅度下降。

**修复方向**

1. 索引解析一次后缓存为紧凑结构（`cols`、`entities`、`videos` 轻量字段），或建立按番号/标题/别名分词的倒排索引；`search` 只做查询与命中排序，不重新解析 JSON。
2. 分页只对缓存命中列表切片；`onSearchLoadMore` 复用同一查询的命中结果，不重新扫描。
3. 若索引体积过大，启动/空闲时再后台构建缓存，避免首次搜索在主线程外的 CPU 峰值与前台渲染竞争（可设置低优先级调度）。

---

### P1-7 UiUi 引擎每帧 O(全部图层) 预处理与临时数组分配

**代码事实**

- `SceneSnapshot::prepareLayersIncrementally`（880-955）即使 `pendingChanges_` 为空、本帧无变化：
  - `for (NodeID node = 0; node < count && reuse; ++node) layers_[node] = retainedLayers_[node].lock();`（902-909）对全部节点逐个 weak_ptr.lock()，触发原子引用计数增减；
  - `changes.assign(count, 0)`、`outputOnlyChanges_.assign(count, false)`（912、924）；
  - `std::vector<bool> insideField(count, false)`（938）及两次全表 O(count) 循环（939-949）；
  - 950-955 再全表检查 `childrenMatch`。
- `FrameFilters.cpp:113-142` 的 `prepareFrameGeometry` 后调用 `prepareRasterCache`：每帧 `std::vector<NodeID> excludedNodes` 新建，并 `for (node = 0; node < scene_.layers().size(); ++node)` 遍历全部图层判断 `isUnsupported/hasStandaloneSurface`。
- 这些成本只与总图层数相关；即使无任何脏节点、画面静止或仅一个局部进度变化，也会执行。

**影响**

- 图层越多（列表卡片多、详情页资源列表长、300+ 甚至上千节点），每帧固定 CPU 成本越高，并与 P0-3 未虚拟化列表叠加。
- 第四十四轮减少挂载层数有效，但只要场景仍有数百以上节点，每帧 full lock + 数组清零 + 全表扫描会消耗时间预算，尤其在低端机/120Hz 刷新节拍下更明显。

**修复方向**

1. 增加“本帧无任何层级/内容变化”的快速路径：无 pendingChanges、无 outputContentNodes 变化、无 replay placement 变化时直接复用上一帧 `layers_` 与节点表，不重新 lock 每个 weak_ptr、不清零多份全量数组。
2. 复用 `changes / outputOnlyChanges_ / insideField / excludedNodes` 成员缓冲，改为只在必要时按 dirty range 更新；`insideField` 仅在层级变化或 `drawsField` 标记变化时重算，并缓存 `insideField` 结果。
3. `prepareRasterCache` 的 `excludedNodes` 复用成员变量，且维护 unsupported/standalone 图层计数，零变化时跳过全扫。
4. 为引擎增加性能回归守卫：记录每帧 `count`、`changes.count`、增量 fast-path 命中次数，避免后续再退化。

---

### P2-8 DiagnosticsLogger 同步写盘

**代码事实**

- `DiagnosticsLogger.kt:42-49`：`@Synchronized fun log(message)` 内直接 `File(logsDir, "app.log").appendText(line, Charsets.UTF_8)`，每次调用打开/追加/关闭文件，无后台队列。
- 主线程上下文的调用示例：`DiscoverViewModel.kt:435`（`viewModelScope.launch { logger.log(...) }` 默认 Main）；`SettingsViewModel.kt:137-143`（`viewModelScope.launch` 中 UI 更新后 `diagnostics.log(...)`）。
- 同一进程还有 `RenderLogWriter` 后台日志写入；两套日志并发写不同文件，但共享主线程调度/存储 IO 抖动。

**影响**

- 点击模块、修改设置、切换页面时，日志写盘可能阻塞主线程数毫秒；如果存储繁忙（如同时下载封面/写诊断包），卡顿会被放大。虽然单次不一定超预算，但会叠加到 P0-2/P0-3 的主线程长任务上。

**修复方向**

- 给 `DiagnosticsLogger` 增加单线程后台队列（`HandlerThread` 或 `Executors.newSingleThreadExecutor` + 有界队列），主线程只入队；队列满时丢弃低级别日志。保留崩溃处理器中的同步最小写盘（异常路径允许极端处理）。

---

### P2-9 发现页主线程同步磁盘/首次资源拷贝

**代码事实**

- `DiscoverViewModel.kt:3475-3495`：`loadFeed` 本身在主线程调用，进入后同步执行 `runCatching { feedCache?.load(cacheKey) }.getOrNull()`；`DiscoverFeedCache.load`（31-56）直接 `file.readText` + `JSONObject` 解析最多 512KB 的列表快照，生成 `DiscoverItem` 列表。
- `DiscoverViewModel.kt:294-311`：ViewModel `init` 中 `runCatching { BrandAssets.ensure(context) }`；`BrandAssets.ensure`（16-34）会 `mkdirs` 并检查 6 个 PNG 文件，首次缺失时用 assets 流复制到 filesDir。
- `DiscoverViewModel.kt:406-430`：`onModuleClicked` 在点击回调主线程中同步调用 `repository.categories(module)`、`huangguoLines()/activeLine()/summary()/probes()` 等（虽多数是 SharedPreferences 缓存读取，但仍含字符串处理与文件/偏好访问）。

**影响**

- 冷启动/首次打开发现模块会因快照读取+解析占用主线程；第一次启动还会复制品牌 PNG；在慢存储/大量条目的快照下会形成首屏掉帧。虽然比 P0 影响小，但属于可避免的进入卡顿。

**修复方向**

- `feedCache?.load(cacheKey)` 移到 `withContext(Dispatchers.IO)`，并保留最近一次内存快照供主线程直接使用；解析后的 `DiscoverFeed` 按 key 做内存 LRU。
- `BrandAssets.ensure` 移到 IO 初始化；品牌图路径可缓存到 ViewModel/单例，避免每次 init 重复检查。
- `onModuleClicked` 中的偏好读取/线路探测元数据同样 `withContext(IO)`，主线程只接收结果。

---

### P2-10 设置页与快闪 applyState 的无条件重建/全量同步

**代码事实**

- `SettingsPageView.cpp:1212-1222`：`applyState` 对任何非进度 payload 都 `parsePayload(payload)` 后直接 `rebuild(true)`；只有 `setUpdateProgress`（1225-1236）走局部更新。SettingsState 包括任务状态、日志计数、更新状态文本、路径等频繁变化字段，都会重建整个设置页玻璃树。
- `FlashPageView.cpp:1914-1980`：每次非进度变化除了 `parseStatePayload` 全量解析（`FlashStateData` 逐行提取）外，还会 `for (auto &cell : cells) cell->setPrivacy(state.privacy);`、`updateChrome()`、`updatePlaceholderMode()`、`updateRecognized()`，即使状态只改了 toast、收藏数或识图结果。

**修复方向**

- 设置页按区块拆分重建（只重建变化的 section/sheet），仅当主题/导航结构变化时整页重建；`SettingsPageView` 未挂载时同样置 dirty。
- 快闪 `applyState` 只在 `items` 变化时重建 cells；隐私/Chrome/占位/识图只对比相关字段变化后才更新对应节点，不遍历全部 cells。

---

### P2-11 封面预取并发与重复哈希

**代码事实**

- `DiscoverViewModel.prefetchCovers`（约 3612 起）默认 `concurrency = 12`、`limit = 36`；`preloadOneZones`（984-992）对 LTX/FC2 两个专区各取 100 张预热（`limit=100`）。
- `CoverCache.prefetch`（74-101）在 IO 线程并发下载、解码 `downscale`（141-160，先 `inJustDecodeBounds` 再按 sample 解码 + 缩放 + JPEG 82 压缩）并落盘；每张成功都回调 `onFile`。
- `DiscoverViewModel.notifyCoverReady` 每个文件都 `viewModelScope.launch(Dispatchers.Main)` 调 JNI `updateDiscoverCover`。
- `CoverCache.key`（174-177）每次 `expectedPath` 都重新 SHA-256 + `%02x`.format；payload 序列化中每个封面/头像/剧集图片都会重复调用（与 P0-2 叠加）。

**影响**

- 大量封面在后台同时下载/解码/压缩，CPU 与内存分配峰值出现在用户滚动期间，可能造成帧调度抖动；主线程逐张 JNI 回调也叠加了主线程任务。属于资源争用风险，需结合新日志确认实际占比。

**修复方向**

- 缓存 URL→key/path；预取并发按设备性能自适应（例如 4-6 路）并限制同时解码数量；前两张封面优先、其余排队；`notifyCoverReady` 做帧级合并/节流，避免每张图都 launch 一次主线程任务。

---

## 四、建议修复顺序（下一轮改代码时按此执行）

1. **先止住整页重建（P0-1）**：`setInsets` 等值早退；`applyState` 结构/字段分层；隐藏页 dirty 延迟；搜索输入、ONE 播放控制、LTX 云播进度改局部更新；列表窗口化。
2. **再削主线程整包（P0-2）**：按可见 Tab 收集；高频状态走小接口；封面路径缓存；取消 `GetStringUTFChars` 后的重复 `std::string` 拷贝与字段全量拷贝。
3. **处理列表玻璃卡片成本（P0-3）**：窗口化挂载 + 视口内受控玻璃分组（保持 UiUi Regular/Liquid 材质参数不降级）+ 消除嵌套玻璃角标独立捕获；用新日志验证 `bc/bd/gpu`。
4. **快闪专项（P1-4/P1-5）**：懒创建/复用 cell；搜索输入不重建浮层；缩略图 IO 线程降采样解码 + 独立小接口推送。
5. **引擎每帧基线（P1-7）**：零变更快路径 + 复用缓冲 + `insideField` 缓存 + `excludedNodes` 复用。
6. **搜索索引（P1-6）**：解析一次缓存紧凑索引，分页复用命中结果。
7. **杂项（P2-8/9/10/11）**：日志后台队列、主线程缓存读取下沉 IO、设置/快闪局部更新、封面预取并发自适应。

---

## 五、验收与证据要求

### 1. 当前已验证 / 未验证

- **已完成**：全量规则扫描 + 关键渲染路径人工静态复核；旧构建 `logs_r44` 的量化复核；问题定位到文件与行号。
- **未完成**：本轮未改代码、未构建、无新 APK；当前环境无 `adb`、无 `/dev/kvm`，**第四十四轮构建与下一轮修复的真机性能均未验收**。
- 不得将本报告中的静态问题当作“已在真机复现的当前构建结果”；也不得将旧 `logs_r44` 的数字当作当前构建的实测数据。

### 2. 下一轮修复后的真机日志验收计划

在同一台设备、同一页面、同一手势/同一数据量下对比优化前后：

1. 采集 `render.log`，按 `Perf: SLOW` 统计：
   - `layers` 第二项 / 第一项：普通滚动期间应接近增量值（避免 `5801/5801` 形态的全量重建）；
   - `ren`、`ana`、`anaGeo`、`anaCmp` 的 P50/P95/max；
   - `cause` 分布（`SCENE_ANALYSIS`、`GLASS_BACKDROP`、`MAIN_THREAD_GAP`、`UI_UPDATE_LAYOUT`）；
   - `bc`、`bd`、`gpu`、`fps`、`slowPct`。
2. 必测场景：
   - 发现/订阅页上下滑动 10 秒（不点击）；
   - 发现/订阅搜索框逐字输入（中文拼音 composing + 提交 + 清空）；
   - ONE 播放器暂停/继续/倍速/静音/拖动；
   - LTX 云播进度运行期间滑动；
   - 快闪上下滑动切换条目、快闪搜索输入、识图打开；
   - 底部 Tab 连续切换（发现/订阅/快闪/设置）；
   - 设置页任务/更新进度变化时保持设置页或切到其它 Tab。
3. 每项至少保留一段新构建的诊断包，并与本报告编号对照关闭情况；任何“优化后改善”的结论必须来自同条件 A/B 原始日志或明确标注为待验证假设。

---

## 六、审查覆盖边界

- 已覆盖第一方 `UiUiShell/app/src/main` 全部源码目录的规则扫描（同步 IO、主线程协程、整页 rebuild、整包 payload、未虚拟化列表、玻璃视图创建、JNI 解码、全量索引扫描等模式），并对渲染宿主、状态层、缓存层、发现/订阅/快闪/设置页面、JNI 桥接、渲染引擎关键路径逐段复核。
- vendored `UiUi`（约 341,787 行，含第三方与示例）未逐行人工审查；本轮重点审查 `External/IPR/Source/Core/Rendering/SceneSnapshot.cpp`、`FrameFilters.cpp`、`FrameBackdrops.cpp`、`Platform/Android/UiUiAndroidHost.cpp`、`Source/Images/Image.cpp` 等渲染关键路径，其余第三方/示例代码不在性能结论范围内。
- 数据与网络解析层（`OneSource/LtxSource/HuangguoSource/JavRankingSource/BoxWebRuntime` 等）已做同步 IO 与线程调度模式扫描，未逐个接口做实时网络性能压测；需真机/实网测量时另行验证。
- 液态玻璃约束：本报告所有建议均以“保持 UiUi 原生液态玻璃材质不降级”为前提；禁止以关闭/替换玻璃来换取流畅度。修复后需保留截图对比与 `uiui-overlay` 完整文件同步。
