# 第四十六轮：按第四十五轮全量性能审查整文件修复卡顿掉帧

版本：`MOM-Android 0.4.4（build 8）`（用户未要求滚动版本，versionName / versionCode 保持不变）
边界：本文件记录静态检查、JVM 单测、构建与门禁结果；**真机流畅度未验收**（当前环境无真机 / adb 设备）。

## 对手册审查项的落地

| 编号 | 问题 | 本轮修复 |
| --- | --- | --- |
| P0-1 | 发现/订阅 `applyState` 任意状态变化都 `scheduleRebuild()` 整页销毁重建；`setInsets` 无条件重建 | `DiscoverSubscriptionPages.cpp` 新增 `discoverStructuralSignature` / `subscriptionStructuralSignature`：剥离 `query`、`query` 前缀 `onePlayer*` 与订阅 `sourceQuery`，结构签名不变时只解析状态并原地更新 ONE 播放器浮层、LTX 账号浮层、搜索框文本与清除按钮（`updateSearchFieldOnly` / `updateSourceSearchOnly`）；`DiscoverPageView::setInsets` 与 `SubscriptionPageView::setInsets` 增加等值早退（切 Tab 不再全量重建）；LTX 云播进度在 `DiscoverViewModel.updateLtxCloudProgress` 按 5% 或 900ms 节流 |
| P0-2 | 主线程整包 payload 与整串比较；搜索/缩略图高频触发整包序列化 | `UiUiShellHost.renderFlashInner` 增加 `noStructuralChange` 快路径：除进度三字段、缩略图、搜索输入框外未变化时不再 `toNativePayload()`，只调用 `setFlashProgress` / 新增 `setFlashSearchInput` / `setFlashThumbnail`；新增 `UiUiNative.setFlashSearchInput` → `UiUiShell.cpp` → `FlashPageView::setSearchInput` → `FlashRecognitionOverlay::setSearchInputText` 全链路；`FlashRecognitionOverlay.parseState` 将 `searchInput` 从结构签名剔除并原地更新搜索框标签/清除按钮 |
| P1-4 | 快闪所有 cell 急切创建并 `setup()`；搜索逐字符重建整页浮层 | `FlashPageView.cpp` 改为窗口懒创建：`ensureCell` 只为当前页 ±1 创建 `FlashCellView`，滚出当前页 ±2 的 cell 释放并保留缩略图/视频帧缓存，回滚时重建；`removeAllChildren` 清理输入框弱引用；搜索输入逐字符更新只走 `updateSearchInputOnly` |
| P1-5 | 主线程同步解码缩略图 | 新增 `ThumbnailCodec.downscaleForNative`：`FlashViewModel.prefetchThumbnails` 在 `Dispatchers.IO` 拉取并压缩到最长边 420px JPEG 后再写回状态，native 主线程只解码小图 |
| P1-6 | JAV 搜索每次全扫 22MB JSON，翻页重复扫描 | `JavSearchIndex.kt` 整文件重写：单槽解析缓存（按字符串引用命中）+ 紧凑记录 + 查询词/索引版本/页大小维度最多 8 条完整有序去重结果缓存，翻页直接切片；修复不同索引共享查询缓存污染（新增索引版本令牌） |
| P1-7 | UiUi 场景每帧 O(N) 加锁/清零与分配 | `SceneSnapshot.h/.cpp` 增加驻留图层强引用缓存 `residentLayers_` / `insideFieldCache_` 与零变更帧快速路径：无 pendingChanges、无 outputContentNodes、无 portal replay、无整帧失效时直接复用上一帧节点表/标志；`FrameBuilder.h` / `FrameFilters.cpp` 复用 `rasterExcludedNodes_`，仅在表重建或 unsupported 集合变化时重算 |
| P2-11 | 封面缓存键重复 SHA-256 / 格式化 | `CoverCache.kt` 增加 4096 条 LRU 键缓存与查表式十六进制编码 |

## 未在本轮改变的部分

- **P0-3 列表虚拟化与嵌套玻璃**：现有门禁（BH42/BH52/BH55/BH56/BH58）要求保留 UiUi 原生液态玻璃入口与 `makeGlassCard` 规模，用户也明确否决过把发现/订阅卡片降级为非玻璃卡片；本轮保持液态玻璃不降级，未改为递归虚拟列表。
- **P2-8/P2-9**：BH48 明确要求 `DiagnosticsLogger` 保持 `@Synchronized` 同步落盘、禁止后台写线程；本轮未改日志器实现。`DiscoverViewModel.loadFeed` 同步读快照缓存与 `BrandAssets.ensure` 未改（改动需重排首屏加载顺序，留待有真机帧日志验证后再做）。
- **P2-10 设置页状态全量重建**：未改，避免影响设置页既有门禁与交互。
- 新增行为保持原有 `scheduleRebuild` / `deferOnOwner` 机制，**未加入隐藏页跳过重建**，不破坏 BH48 的“隐藏页不得空页”约束。

## 验证边界

- 静态检查 + JVM 单测 + 构建告警门禁 + 行为门禁：见最终交付报告（构建后回填）。
- **真机未验收**：120Hz/60Hz 实际帧率、掉帧率、滑动跟手度、液态玻璃实际画面、快闪首帧黑块、输入法搜索逐字符体验均需真机与 `render.log` 复测确认。

## 最终验证结果（已回填）

- `./gradlew assembleDebug assembleRelease testDebugUnitTest --offline`：BUILD SUCCESSFUL；Kotlin/Java 告警 0、C/C++/CMake 告警 0、R8 Missing class 0。
- JVM 单测：58 个测试类 / 317 条用例全部通过（0 失败、0 error、6 条既有跳过），含 `PerformanceRound46Test` 2 条。
- `tools/gates/run_gates.py --selftest`：ALL PASS；`--record`：三大门禁族 74 项全部 PASS（含 BH59），已登记 release_ledger（同版刷新）。
- 新产物：Release APK SHA-256 `f503412bab807ae31e5d79dcfcb090e0dade7d8e7f5688c9fe0ca61af3b973ad`；Debug APK SHA-256 `7f78b8f6f312b8287b48f0b0b7db0580ea2def1d8e2e6ccb965c023fbaed60d1`；`UPDATE_BUILD_ID=cdbcbe14591ee88c`。
