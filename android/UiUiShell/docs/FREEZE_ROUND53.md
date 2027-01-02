# 第五十三轮：授权文件权限返回后卡死黑屏修复

## 故障基线（用户反馈）

- 用户最新反馈：「授权文件权限后同样卡死黑屏」——首启展示 UiUi Liquid 玻璃「开启文件夹权限」弹窗，点「开启权限」进入系统所有文件访问权限页并授权，返回应用后卡死黑屏；本轮未上传新的 `app.log` / `render.log`。
- 现有可用日志仅到 2026-12-29 19:53（第二十九/五十二轮测试段），无授权返回段渲染/日志记录；以下结论来自启动/权限/渲染生命周期代码路径审查，属于静态定位，真机未验收。

## 根因（代码路径）

1. **授权返回后主线程同步做存储探测/目录创建/诊断迁移**：`MainActivity.onResume()`（及 `onRequestPermissionsResult`）同步调用 `MomStorage.refresh(this)`。`MomStorage` 使用 `@Synchronized` 类锁，`refresh` 内 `computeRoot → publicStorageDirIfPermitted → probeWritable` 会在刚授权的公共存储 `/storage/emulated/0/mom` 上真实写/读/删 `.mom-write-probe`，随后 `ensureAppDirs` 创建 4 个子目录，并 `copyDiagnosticsIfMissing` 递归复制回退目录的 `Logs/Crashes/Exports`。公共存储 FUSE 写探针与诊断文件复制（尤其旧 `Exports` 诊断 ZIP/大量日志）都在主线程执行，系统设置页返回时窗口尚未出帧，直接表现为卡死黑屏；同时后台 `AsyncLogQueue` 写日志也会访问 `MomStorage.momRoot`，被同一 `@Synchronized` 类锁阻塞。
2. **返回前台/系统设置页时 Surface 与帧循环缺少恢复保证**：
   - `UiUiHostView.surfaceCreated` 在 `nativeHandle == 0` 时直接 return；若 Surface 早于 `shellHost.start()` 创建（或返回时补挂路径缺失），`setNativeHandle` 只调用 `scheduleFrame()`，不会补挂已创建且有效的 Surface，native 永远 `hasWindow=false`，画面保持黑屏。
   - `surfaceCreated` 使用 `holder.getSurfaceFrame()` 的宽高，未在宽高为 0 时回退 `getWidth()/getHeight()`；挂接 0×0 Surface 后若无后续 `surfaceChanged`，几何/交换链无法建立。
   - 离开前台/启动系统设置页时帧回调被移除或暂停，返回后没有 `onResume/onWindowFocusChanged/onWindowVisibilityChanged` 触发重新安排帧；native `frameScheduled` 在 attach/detach 时未复位，可能保持 `true` 使 `wake()` 不再回调 Java `scheduleFrame()`，导致返回后停帧黑屏。
   - `resizeSurface` 只 `wake()` 不 `setNeedsRedraw()`，返回前台强制恢复时没有重绘需求，native 可能直接结束帧循环。
3. **权限弹窗确认/取消绕过 `hide()` 状态机**：`StoragePermissionPromptView` 的遮罩/取消/确认点击及返回键直接 `shown=false; ++generation; owner->setHidden(true)`，不复位 `owner/card/buttons` 的 alpha。若用户在弹窗展示 Spring 动画途中点击确认，owner alpha 可能停在 0；返回后若系统判定仍未授权而再次 `show()`，或进入后续显隐路径，容易留下透明/隐藏异常态。

## 修复（整文件重写/逐项落盘）

- `app/src/main/java/com/hzs/mo/data/MomStorage.kt`：整文件重写。新增 `refreshAsync(context, onComplete)` 与单线程后台 `refreshExecutor`；`momRoot` 直接返回 `@Volatile` 缓存根目录，不在主线程做 stat/权限检查/写探针；同步 `refresh` 仅保留为后台/测试入口；`migrateDiagnosticsIfNeeded` 在后台线程完成公共存储探测、子目录创建与诊断文件复制；移除 `@Synchronized` 类锁避免日志写入线程与主线程互相阻塞。
- `app/src/main/java/com/hzs/mo/MainActivity.kt`：`onResume` 优先恢复渲染 `shellHost.onAppResumed()`，`onRequestPermissionsResult` 与 `onResume` 均改用 `MomStorage.refreshAsync(this)`（带完成日志）；`onWindowFocusChanged(true)` 也调用 `shellHost.onAppResumed()`；主线程不再调用同步 `MomStorage.refresh`。
- `app/src/main/java/com/hzs/mo/ui/host/UiUiShellHost.kt`：新增 `onAppResumed()` 调用 `view.resumeRendering()`。
- `UiUi/Platform/Android/java/me/ktiays/uiui/UiUiHostView.java`：整文件重写。新增 `surfaceAttached` 与 `attachSurfaceIfReady`（校验 Surface 有效且宽高 >0，宽高为 0 回退 `getWidth/getHeight`）；`setNativeHandle` / `onAttachedToWindow` / `onWindowVisibilityChanged(VISIBLE)` / `surfaceCreated` / `surfaceChanged` 均走补挂与调度；`resumeRendering()` 清理旧帧回调、补挂或 `onResizeSurface` 强制重绘并重新 `scheduleFrame`；`surfaceDestroyed` 复位挂接状态并 detach。
- `UiUiShell/uiui-overlay/Platform/Android/UiUiAndroidHost.cpp` 与 `UiUi/Platform/Android/UiUiAndroidHost.cpp`（两处同步）：`attachSurface` 与 `detachSurface` 重置 `frameScheduled=false`；`resizeSurface` 增加 `renderer->setNeedsRedraw()` 并重置 `frameScheduled=false` 后 `wake()`。
- `app/src/main/cpp/StoragePermissionPromptView.cpp`：遮罩/取消/确认/返回键统一走 `hide(false)`，复位展示动画 `generation` 与各层 alpha 后再 emit。
- 新增 `app/src/test/java/com/hzs/mo/domain/model/PerformanceRound53Test.kt`（4 条静态契约）；`tools/gates/run_gates.py` 新增 BH66 门禁与 good_r53/bad_r53 自检夹具；`docs/GATES.md` 登记 BH66；`REQUIRED_TEST_CLASSES` 登记 `PerformanceRound53Test` 4 条。
- 版本保持 0.4.4 / versionCode 8（用户未要求「滚动版本」）；仅 arm64-v8a；液态玻璃 `Liquid` 不降级；动态背景保持删除。

## 验证

- 静态：`PerformanceRound53Test` 4 条、BH66 正反夹具、全量单测、`assembleDebug assembleRelease`、三大门禁族（含构建告警零告警、APK 静态形态）——结果见 `docs/BUILD_REPORT.md` 与 `../gate_round53_full.log`。
- **真机未验收**：本环境无 adb、无 `/dev/kvm`，无法验证系统「所有文件访问权限」页面授权返回后是否仍黑屏、主线程是否不再因存储探测/迁移停顿、Surface 补挂与回前台重绘是否恢复画面、权限弹窗动画途中点击/返回后重显是否正常、`app.log` 是否出现「回到前台：异步刷新存储目录 / 存储目录刷新完成」。
