# 第五十四轮：ADAPT 自适应降频后空闲帧调度死锁（真的卡死根因，属 UiUi 框架）+ Vulkan 动画内容不绘制

## 故障基线（用户反馈与真机日志 2026-12-29 22:35–22:36）

- 用户最新反馈：「还是卡死 就一个卡死问题解决不了吗 是不是uiui框架的问题？」，并上传新的 `app.log` / `render.log`。
- `app.log`：22:35:48 启动；22:36:02 `set|theme|light`；22:36:18 新进程启动（前一次约 13 秒无响应后被重启）；22:36:19 存储刷新完成；22:36:24 `发现模块打开：one（视频时间线）` 后无任何日志。
- `render.log`：
  - 22:35:53.920 `ADAPT from=120 to=90`；主题切换后帧率降至 `fps=13.4~34.9`，22:36:05.092 最后一条 SUMMARY 后**完全停帧**（22:36:18 才出现新进程 `seq=1`）。
  - 22:36:02.862–02.923 主题分段动画触发 8 条 `Vulkan: content has no Vulkan implementation; content not drawn`。
  - 22:36:23.569 `ADAPT from=120 to=90`，同时 `fps=116.2`；22:36:24 打开 ONE 后再无任何帧/SUMMARY/APP 日志。
- 历史同模式：19:53:13.713 `ADAPT 120→90`、19:53:34.322 再 `ADAPT 120→90`，19:53:43.946 后停帧，直到 20:34 新构建启动；18:47–18:48 同样多次 `ADAPT 120→90/90→60`。

## 根因（证据闭合）

1. **UiUi 框架 AndroidHost 自适应跳帧分支把 `frameScheduled` 留成 `true` 却返回 `false`**：
   `UiUi/Platform/Android/UiUiAndroidHost.cpp` 的 `AndroidHost::tick()` 在 `effectiveRefreshHz < preferredRefreshHz`（日志 `ADAPT 120→90/60` 后）会跳过落在 `adaptiveNextRenderTime` 之前的 vsync：
   ```cpp
   const bool more = state.renderer->needsRedraw() || state.renderer->hasPendingWork() ||
       state.windowScene->hasPendingUpdates();
   state.continuousFrame = more;
   state.frameScheduled = true;   // ← 缺陷：无论 more 真假都置 true
   return more;                   // more=false 时 Java doFrame 不再 postFrameCallback
   ```
   `UiUiHostView.doFrame()` 仅在 native 返回 `keepRunning=true` 时续挂 Choreographer 回调；返回 `false` 后 Java 停止回调，而 native `frameScheduled` 仍为 `true`。此后所有 `wake()`（触摸事件、`setNeedsRedraw()`、状态更新的 `addTimer`）都被 `if (!frameScheduled && wakeCallback)` 拦掉，**帧循环永久停摆**：触摸仍能在主线程入队、ViewModel 日志偶有输出，但画面不重绘、延迟重建 Timer 永远不触发 → 真机表现为「卡死」。
2. **触发条件与用户反馈逐条吻合**：`ADAPT` 降档后只要界面一空闲，下一个早到 vsync 必进该分支且 `more=false` → 死锁；22:36:05（主题切换交互结束）和 22:36:24（点击 ONE 后等待重建）两次停帧都紧跟在 `ADAPT 120→90` 之后，且 `frameScheduled` 卡死使 `resume` 之外的任何 `wake()` 都无法恢复。之前第五十二/五十三轮只修了主线程重入、存储探测与 Surface 补挂，未改这条 UiUi 帧调度状态机，因此「还是卡死」。
3. **UiUi/IPR 第二个框架缺陷**：`InterpolatedImageContent`（属性动画期间 `ImageContent` 的私有子类）被 Vulkan `ContentRegistry` 的 `matchesExactContent<ipr::ImageContent>` 精确匹配排除，落入 `UnsupportedContent` 打印 `content has no Vulkan implementation; content not drawn`，主题分段切换时标签内容不绘制。

## 修复

- `UiUi/Platform/Android/UiUiAndroidHost.cpp` 与 `UiUiShell/uiui-overlay/Platform/Android/UiUiAndroidHost.cpp`（保持逐字节一致）：自适应跳帧分支仅在 `more == true` 时置 `state.frameScheduled = true` 并继续返回 true；`more == false` 时复位 `state.frameScheduled = false` 并 `state.frameClock.markPaused()`，保证下一次 `wake()` 能正常通过 `wakeCallback()` 重新调度 Choreographer。不关闭自适应降档、不改动液态玻璃材质与 120Hz 目标。
- `UiUi/External/IPR/Source/Platform/Vulkan/Contents/ContentRegistry.cpp`：保留内置精确匹配与注册工厂优先级；在注册工厂遍历之后、`UnsupportedContent` 之前，对剩余 `dynamic_cast<ipr::ImageContent*>` 子类（含 `InterpolatedImageContent`）回退内置 `ImageContent` 栅格器，调用 `InterpolatedImageSource::rasterize` 正常混合绘制。
- 新增 `app/src/test/java/com/hzs/mo/domain/model/PerformanceRound54Test.kt`（3 条静态契约）。
- `tools/gates/run_gates.py`：新增 BH67 门禁与 good_r54/bad_r54 夹具自检，`REQUIRED_TEST_CLASSES` 登记 `PerformanceRound54Test: 3`；`docs/GATES.md` 登记 BH67。
- 版本保持 0.4.4 / versionCode 8（用户未说「滚动版本」）；仅 arm64-v8a；液态玻璃 `Liquid` 不降级；动态背景保持删除。

## 验证

- 静态：`PerformanceRound54Test` 3 条、BH67 正反夹具、全量单测、`assembleDebug assembleRelease`、三大门禁族（含构建告警零告警、APK 静态形态）——结果见 `docs/BUILD_REPORT.md` 与 `../gate_round54_full.log`。
- **真机未验收**：本环境无 adb、无 `/dev/kvm`，无法在真机验证「ADAPT 120→90/60 后空闲停帧卡死」是否消失、点击空白/主题切换/打开 ONE 后帧循环能否持续唤醒、停帧后触摸是否恢复重绘、主题分段动画标签是否不再出现 `content has no Vulkan implementation` 且文字正常混合显示、以及液态玻璃与 120Hz 流畅度表现。
