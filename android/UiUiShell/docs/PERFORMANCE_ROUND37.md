# 第三十七轮：120 Hz 液态玻璃卡顿优化（封面异步降采样解码 + 页面重建收敛）

> 结论：本轮不降低任何液态玻璃材质与动效（继续使用 UiUi `GlassEffectStyle::Liquid` 与 120 Hz 目标节拍），
> 卡顿主因是发现/订阅页在**主线程同步整图解码封面**、GPU 纹理原图尺寸上传、整页重建/外观重算过于频繁。
> 环境无 adb 设备、无 `/dev/kvm`：以下为静态检查、JVM 单测与门禁结论，**真机未验收**。

## 根因（app.log / render.log + 代码审计）

1. `app.log` 显示 0.4.4 安装后 21:28 起使用 ONE / 黄果 / 买瓜 / JAV / Hub，21:29:24 与 21:32:24 两次关闭动态背景（`set|dynamicBackground|0`）后仍卡顿：卡顿与动态背景动画无关。
2. `DiscoverSubscriptionPages.cpp` 的 `cachedImage()` 原先在主线程 `uiui::Image::fromFile(path, 1.0)` 同步整图解码；封面落盘回调 `updateCoverImage` 同样在主线程同步解码；缓存满 90/60 张直接 `clear()`，列表每次重建/滚动都重复解码。
3. UiUi Android 图片解码默认输出原图尺寸（1242×2208 约 11 MB RGBA）；Vulkan `ContentRegistry` 对缩小超过 0.5 阈值的图片按源图分辨率建独立 mipmap 纹理，批量封面到达造成主线程卡顿 + 纹理上传/显存 churn。
4. 状态 payload 每个 `state` 更新都会在主线程构建并解析整份数千行 `key=value`；原 `std::map<std::string,std::string>` + `istringstream` 逐行分配大量字符串。
5. 设置页 `settingsViewModel.uiState.collect` 对更新检查进度等每次变化都重算发现/订阅两页整份 payload 并回写 native。
6. 选择 120 Hz 显示模式时原先只优先同分辨率，若同分辨率无 120 Hz 会切到其他分辨率模式，可能触发分辨率/缩放切换卡顿。
7. `render.log` 最新条目停留在 2026-12-27 15:57（旧 0.4.3 日志），0.4.4 没有新增帧日志，无法从日志直接读取帧耗时；需要后续真机用 `debug.uiui.frame_log=1` 抓取 8.33 ms 帧预算实测数据。

## 优化内容

### 1. 封面异步解码 + 长边降采样（UI 线程零同步整图解码）
- UiUi `Image::fromFile / fromData` 新增可选 `maxPixelDimension`（默认 0 保持原行为），贯穿 `detail::decodeImage` 与 Android / Apple / Web / Unsupported 四个平台实现。
- Android NDK 解码路径：API 30+ 通过 `AImageDecoder_setTargetSize` 按长边等比缩放后解码；API < 30 或符号不可用时回退 JVM `AndroidPlatformGraphics.decodeBitmapScaled(byte[], maxDimension)`：先 `inJustDecodeBounds` 取源尺寸 → 2 的幂 `inSampleSize` 折半解码 → `Bitmap.createScaledBitmap` 精确缩放到目标尺寸并 `recycle` 原图。
- 新增 `AsyncImageDecoder`：2 个低优先级（`setpriority(PRIO_PROCESS, 0, 10)`）后台线程 `mom-cover-dec`，主线程只查缓存/登记占位；长边按 64 像素分桶（默认 640，列表大图 768/1280）。
- 主线程 LRU：条数上限 96 + **字节预算 96 MiB**（按解码后 `宽×高×4` 记账，超限淘汰最旧），替代原先 90/60 张整图缓存。
- 完成结果带单调序号并保留最近 512 条环形缓冲：发现页与订阅页各自用 `drain(lastCoverSequence)` 游标消费，不会出现一页 `drain` 吃掉另一页结果导致封面永远占位。
- 发现/订阅页 `cachedImage()` 不再 `stat`/`fromFile`，未命中只登记 `CoverReceiver`（弱引用 ImageView + 占位图标）并安排 **0.04s 单次 Timer** 轮询（非重复 Timer，空闲不唤醒 120 Hz）；解码完成后原地 `setImage` 并隐藏占位。
- 订阅页新增封面落盘直推：`SubscriptionViewModel.coverListener` 经 `notifyCoverReady` 切回 `Dispatchers.Main` → `UiUiShellHost.updateSubscriptionCover` → JNI → `updateCoverImage(path)`，不再等下一次整页 payload 才显示封面。
- 订阅页封面失败后允许在下次重建时重试（`request(path, dim, true)`）；详情/买瓜正文/来源详情大图用 1280 上限，买瓜列表/hero 768/1280 上限。

### 2. 重建收敛（避免反复重建整页）
- 发现详情 / 来源详情：仅当本次完成的封面属于当前页待布局路径（`pendingCoverLayoutPaths`）才合并一次 `deferOnOwner` 重建，且 ONE 播放器打开期间跳过；其他页面后台封面完成不再触发无关重建。
- 订阅瀑布流 / 详情 / 来源页：多批完成合并为 **0.12s 单次 Timer** 后重建一次，按真实封面比例重排（重建时全部命中 LRU）。
- 设置状态收集器缓存 `renderedPagesAppearance`，只有 `theme / dynamicBackground / dynamicStyle` 外观变化才重推发现、订阅整页 payload；更新检查/下载进度等高频状态不再触发两页重渲染。

### 3. payload 解析去分配
- `parseStatePayload` 改为 `std::unordered_map<std::string_view, std::string_view>`，直接引用 payload 内存零拷贝扫描，保持后出现 key 覆盖语义（`insert_or_assign`）。
- `flagOf` 直接比较 `string_view`，`intOf` 使用 `std::from_chars`（无异常/无临时字符串），`valueOf` 仅在返回值时构造一次 `std::string`。

### 4. 120 Hz 显示模式选择
- 新增 `DisplayModeCandidate` 与 `RefreshRatePolicy.selectModeForTarget(modes, target, currentWidth, currentHeight)`：只在**当前分辨率一致**的显示模式中选择目标刷新率；找不到时回退 `preferredDisplayModeId = 0` + `preferredRefreshRate = target`，不再强制切换面板分辨率。窗口属性未变化时不再重复写入。
- 保留 120 Hz 目标（`RefreshRatePolicy.PREFERRED_HZ = 120f`、`GlassPerformancePolicy` 8.33 ms 遥测不降 Liquid、动态背景 60 Hz 上限）。
- 新增单测 `display mode picker only picks matching resolution`（`RefreshRatePolicyTest` 由 6 条增至 7 条）。

### 5. 门禁与测试
- 新增 BH51 `performance_jank_round37` 门禁与正反夹具：覆盖异步解码器线程/优先级/字节预算/共享序列、页面无同步 `fromFile`（只保留小图标 1 处）、0.04s 单次轮询、0.12s 合并重建、待布局路径限定、订阅封面主线程直推全链路、NDK/JNI 降采样、payload 解析、外观收敛、同分辨率刷新率选择与文档登记。
- 全量单测：54 个测试类 / 303 条用例通过（`RefreshRatePolicyTest` 7 条）。
- 三大门禁：66 项全部 PASS（源码质量 11 + 构建告警 4 + 行为 51）。

## 真机未验收项

- 无 adb 设备与 `/dev/kvm`，以下未在真机验证：后台解码线程在 120 Hz 机型上的实际帧耗时与 jank 率、`AImageDecoder_setTargetSize` / `decodeBitmapScaled` 在 Android 9/11/14/15 真机的解码结果与色彩、`mom-cover-dec` 后台线程与 JNI `AttachCurrentThread` 稳定性、液态玻璃卡片滚动/返回手势的实际跟手、订阅封面直推 JNI 在真机上的时序、`render.log` 帧日志实测数据。
- 建议真机验收时设置 `debug.uiui.frame_log=1` 抓取 frame tick 的 `tick/upd/lay/ren/acquire/present` 耗时对比。
