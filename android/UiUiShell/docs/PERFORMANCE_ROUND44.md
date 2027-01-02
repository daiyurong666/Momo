# MOM-Android 第四十四轮：按诊断日志与代码审查修复严重卡顿掉帧（0.4.4 build 8 同版本重建）

## 用户要求
- 安装 `Peakmain/code_review_skill` 审查整个项目，并结合最新诊断日志 `MOM-诊断日志-20261229-111546.zip`（`logs_r44`）与审查结果修复严重卡顿、掉帧、不流畅。
- UiUi 原生液态玻璃材质**不允许降级**；卡顿原因要能从 `render.log` 直接定位；未说“滚动版本”，保持 `0.4.4 / 8`。

## 日志证据（logs_r44，小米 2211133C / Android 15）
- 稳定帧 `layers=5801/302/5666/261`，总场景节点约 5800；一旦 `layers=5801/5801/...` 则 `anaGeo=36~73ms`、`anaCmp=22~53ms`、`ana=60~125ms`、`ren=100~266ms`。
- `upd` 仅 2~3ms，但 `anaGeo` 达 45~70ms：不是页面 layout 重建，而是层级/挂载变化使 `SceneSnapshot::prepareLayersIncrementally` 的 `reuse=false`，走 `walkLayers` 全量重构约 5800 节点几何。
- 慢帧大量出现 `input=1`：触摸时 `FlexInteraction::showGlow()/removeGlow()` 反复 `addPrivateSubview/removeFromSuperview`，每次接触都触发 `LayerChange::Hierarchy` → 整场景全量重算。
- `bc=19(part=0)/80.04Mpx`、`cm=9/18/75.57Mpx`，且旧 `bd0..2` 只取前 3 次捕获而非最大组，无法直接看出巨组来源。
- 快闪页 48 个 cell 全部挂入 ScrollView（单 cell 含多张玻璃控件），且 `applyState` 每次进度推送都无条件 `owner->setNeedsLayout()`；根控制器把设置/快闪/发现/订阅四页全部常驻 `contentHost_`，隐藏页全部节点仍参与场景分析与重建。

## 本轮改动
1. **FlexInteraction 光晕池化**：`ensureGlowPool()` 在交互附加宿主时一次性建好 `GlowContainer` + `bigGlow` + 当前光晕 + 2 个尾焰备用视图并隐藏；`showGlow()` 只切换可见性与透明度，`updateGlow()` 尾焰结束只隐藏并归还池，`hideGlow()` 收尾不拆层级；仅在 `setGlowConfiguration` 变更、`setGlowEnabled(false)` 或析构时移除。触摸/滚动期间不再产生视图层级变化。
2. **快闪页窗口化**：`FlashPageView::Impl` 新增 `isCellAttached()/mountCell()/syncCellWindow()`，滚动视图只挂当前页及前后相邻共 3 个 cell，切页/换数据时窗口同步；`FlashCellView::layoutCell()` 无尺寸/安全区变化直接返回（新增 `laidOut_`），`setPrivacy()` 不再触发 `relayoutContent()`；`applyState()` 仅在加载态、加载更多、错误占位、条目集合变化或切页时 `setNeedsLayout()`，进度/播放态/隐私更新不再触发布局。
3. **根控制器惰性挂载页面**：新增 `pageViewForIndex()` / `attachOnlySelectedPage()`，只把当前选中 tab 页面挂在 `contentHost_` 下，其余页面保留对象与状态但 `removeFromSuperview()` 移出场景树；切回时重新挂载并恢复 frame/insets；`viewDidLayoutSubviews()` 只布局已挂载页面。
4. **卡顿原因直接落日志**：`SceneSnapshot` 新增 `lastRebuildReason()`（0=增量复用、1=首帧无旧表、2=层级/挂载变化、3=递归 portal、4=显式整表重建、5=无根、6=根变化、7=缩放变化、8=旧表节点失效、9=pending 层不在实例表、10=子层不匹配）与 `lastHierarchyEvents()`；`FrameMetrics` / `FrameBuild` 接入；Android 慢帧 `Perf: SLOW` 行追加 `lrc=%d lrh=%llu`。
5. **背板最大组真正排序**：`FrameBackdrops.cpp` 改为按像素量降序保留本帧最大的 4 组，`bd0..2` 直接显示真正最大的玻璃背板捕获组。
6. **代码审查严重项清零**：修复审查报告列出的 `Cloud115.kt`、`LtxExportEnricher.kt`、`OneSource.kt`、`HubCatalogClient.kt` 共 5 处 `!!` 非空断言，并清理 `Cloud115.kt` 额外发现的 4 处 `!!`（合计 9 处清零）；`OneSource` 会话 `token` / `user_key` 改用 AndroidKeyStore AES-GCM 加密后存储（`OneSecretStore`，JVM 单测无 Keystore 时安全退回明文）；`cr_scan.py all` 复扫 112 文件：严重 0、告警 1（既有枚举命名 `DiscoverModule`，本轮不重命名）。
7. **UiUi 液态玻璃不降级**：未修改任何 `VisualEffectView` / `GlassEffect::effectWithStyle(Liquid)` 材质与 IPR 玻璃渲染配方；仅减少隐藏/屏外视图和不必要层级变化。

## 验证边界
- 静态检查：全量构建 `assembleDebug + assembleRelease + testDebugUnitTest` 成功，57 个测试类 / 315 用例 0 失败 6 skipped，Kotlin/Java/C++/CMake 告警 0，R8 Missing class 0；三大门禁全部 PASS。
- 真机验收：本环境无 adb、无 `/dev/kvm`，**真机未验收**；需安装 0.4.4 build 8 新包，在快闪/发现/订阅页上下滑动并抓新诊断包，确认慢帧 `lrc` 不再频繁为 2、`layers` 总量与 `anaGeo` 显著下降且操作跟手。

## 门禁
- 新增 BH58 `jank_round44_code_review`：检查 FlexInteraction 光晕池化（`ensureGlowPool`/`glowTailSpares_`/`hideGlow`，禁止触摸期间新建/移除光晕视图）、快闪页窗口化（`syncCellWindow`/`isCellAttached`/`laidOut_`）、根控制器只挂当前 tab、场景重建原因码与层级事件计数（`lrc=`/`lrh=` 慢帧日志）、背板样本按像素降序保留最大组、Kotlin 审查严重项清零（无 `!!`、`OneSecretStore` AES-GCM）、液态玻璃不降级；并新增正反自检夹具。
