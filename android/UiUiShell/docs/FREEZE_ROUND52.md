# 第五十二轮：native 事件延后派发 + 主题原地更新 + 触摸历史采样合并（卡死修复）

## 日志定位（用户 2026-12-29 19:53 真机日志）

- `app.log`：`19:53:03` 启动；`19:53:14 set|theme|light`、`19:53:18 set|theme|dark`；`19:53:25` 再次出现「应用启动：ShellApplication.onCreate」（前一次约 7 秒无响应后被系统重启）；`19:53:29 set|theme|light`（启动恢复）。全程无崩溃/ANR 栈。
- `render.log`：
  - `19:53:10` 发现页稳定 `layers=908`，`SLOW cause=GLASS_BACKDROP tick=36.49 ren=35.94 layers=908`，`19:53:13.713 ADAPT 120→90`。
  - `19:53:14.330 setShell tab=4 ms=13.99`、`14.350 setDiscoverState ms=12.33`；`19:53:18.112 setShell tab=4 ms=21.11`（外观变化）、`18.121 setSettings ms=8.39`、`18.134 setDiscoverState ms=12.93`；此后约 7 秒无任何渲染日志，直到 `19:53:25` 进程重启。
  - 重启后 `19:53:27.368 setDiscoverState ms=11.92`，`27.439 SLOW tick=68.00 ren=52.25 layers=908`；`19:53:34.322→41.939` `SUMMARY win=7.62s frames=56 drawn=39 fps=5.1 tickHz=7.4 displayHz=120 input=55 tickAvg=4.75 tickMax=11.61 top=UNKNOWN(0)`；`43.946 SUMMARY win=2.01s frames=181 fps=43.9 tickHz=90.2 input=81`。
  - 历史 17:21 旧日志同样模式：`setSettings ms=10.03` 后 `SUMMARY win=7.99s frames=67 drawn=5 fps=0.6 tickHz=8.4 input=25 top=MAIN_THREAD_GAP(1)`、`layers≈1005`。
  - 关键点：7.62 秒窗口内帧循环只跑 56 次、`tickAvg=4.75ms`、慢帧 0，而 55/56 帧都有 input 活跃——主线程时间几乎全花在渲染 tick 之外的触摸事件派发回调，不是渲染分析本身。

## 根因

1. **native→Kotlin 事件同步重入**：`ShellHostView.kt` 的 6 个 `on*FromNative` 直接调用 listener，native 触摸 `EventDispatcher` 回调中同步触发 Kotlin `StateFlow` 收集器 → 同一调用栈内跨 JNI 重入 `setSettingsState`/`setDiscoverState` → `SettingsPageView::rebuild(true)` / 页面整页重建，销毁正在派发事件的视图树，存在重入 UAF 与长时间主线程阻塞。
2. **主题切换触发多页整页重建**：`SettingsPageView.cpp` 对 `theme`/`flipSource` 变化直接 `rebuild(true)`；`DiscoverSubscriptionPages.cpp` 的 `discoverStructuralSignature` / `subscriptionStructuralSignature` 都把 `theme` 算作结构字段，主题切换会让隐藏的发现页（908 层）与订阅页整页重建；`MainActivity` 外观变化时还会重发发现/订阅 payload。
3. **Android 触摸 ACTION_MOVE 逐个回放历史采样**：`UiUiHostView.onTouchEvent` 对 `event.getHistorySize()` 的每条历史采样逐指针跨 JNI 调 `delegate.onPointerEvent`，每次都会执行完整 `EventDispatcher::enqueue`（layout + 手势 + 事件派发）。主线程一旦慢帧，Android 批处理塞入更多历史采样（最多十余条），单次 MotionEvent 耗时成倍增长，形成「越卡采样越多→更卡」的正反馈，表现为 7–8 秒窗口仅 7.4Hz、tick 仅 4.75ms 但 input=55。
4. **缺 input 耗时诊断**：`render.log` 只能看到 `input` 计数与 `tickAvg`，无法直接看出触摸派发耗时，导致该链路长期未被定位。

## 修复

- `ShellHostView.kt`：新增主线程 `mainHandler` 与 `postEvent`，6 个 native→Kotlin 事件回调全部 `mainHandler.post` 延后到下一轮主循环再进入 ViewModel/StateFlow，禁止在触摸派发栈内同步重入 JNI 整页重建。
- `SettingsPageView.cpp`：`theme`、`flipSource` 并入 `mainInlineKeys()`；新增 `mainThemeSegments`/`mainFlipSegments` 弱引用与 `setSegment` 原地更新器，`updateMainInline()` 直接同步分段选中项；删除 `theme`/`flipSource` 的 `rebuild(true)` 分支。
- `DiscoverSubscriptionPages.cpp`：`discoverStructuralSignature` 与 `subscriptionStructuralSignature` 跳过 `theme` 行；发现页新增 `themeMarkViews` 弱引用列表和 `restyleThemeMarks()`，主题变化只在非结构分支原地替换 JAV/买瓜深/浅标记图，`makeModuleMark` 深色判断改取 `owner->traitCollection()`；订阅页计数色改为 `Color::dynamic` 按 trait 解析；结构签名不变时不再整页重建。
- `UiUiHostView.java`：`ACTION_MOVE` 只派发当前最新坐标（每帧至多一次跨 JNI 派发），取消对历史采样的逐条回放，切断慢帧批处理正反馈。
- `UiUiAndroidHost.cpp`（overlay 与 UiUi 两处同步）：`pointerEvent` 记录派发耗时，`>=24ms` 且 0.5s 节流写入 `Perf: INPUT_SLOW ms=… phase=… pointers=… contacts=…`，供后续真机日志直接定位触摸派发慢点。
- 液态玻璃 `GlassEffectStyle::Liquid` 未降级；动态背景保持删除；未改 HUB/BOX/MOM-Cloud 业务逻辑。

## 验证

- 静态：`PerformanceRound52Test` 4 条、BH65 正反夹具、全量单测、`assembleDebug assembleRelease`、三大门禁族（含构建告警零告警、APK 静态形态）——结果见 `docs/BUILD_REPORT.md` 与 `../gate_round52_full.log`。
- **真机未验收**：本环境无 adb、无 `/dev/kvm`，无法验证真机 7 秒停摆是否消失、触摸事件延后一帧后的点按跟手性、设置主题/翻牌分段原地切换视觉、发现模块标记深浅切换、列表滚动帧率与 `INPUT_SLOW` 是否归零。
