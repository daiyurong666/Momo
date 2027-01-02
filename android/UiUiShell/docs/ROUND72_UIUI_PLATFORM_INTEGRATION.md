# 第七十二轮（BH87）：UiUi 平台接入与页面落地（静态检查通过，真机未验收）

## 本轮目标

承接第七十一轮（BH86）如实披露的三项未接入项，把已落地的 UiUi P0 组件真正接入 Android 平台与业务页面：

1. `TextInputView` 接入 Android IME / JNI 桥，并在订阅导入弹层实际使用；
2. `ToastCenter` 与 `PopoverPresentationController` 接入设置页（替换手写轻提示与手写菜单浮层）；
3. `GlassPerfMonitor` 接入 `UiUiAndroidHost` 的真实 `FrameMetrics` 数据流与窗口树玻璃计数。

版本保持 `0.4.4 / versionCode 8`（默认不滚动版本，同版本重建）。

## 已落地内容

### 1. TextInputView ↔ Android IME / JNI 桥

- UiUi 核心新增 `UiUi/Platform/Android/include/UiUiAndroidTextInputBridge.h` 与 `UiUi/Platform/Android/UiUiAndroidTextInputBridge.cpp`：单例 `AndroidTextInputBridge`，事件枚举 `AndroidTextInputEvent`（1 CommitText、2 SetComposingText、3 FinishComposingText、4 DeleteBackward、5 DeleteForward、6 Submit、7 EndEditing、8 SetSelection），支持 `attach/detach/handleEvent`、`utf16ToUtf8Index` / `utf8ToUtf16Index` 光标换算，以及 `onShowKeyboard/onHideKeyboard/onSyncText` 平台回调；平台派发期间抑制文本回推，避免每输入一个字符就重启输入法。
- `TextInputView` 新增 `TextInputViewPlatformDelegate`（begin/end/change）、`setPlatformDelegate`、`setPlatformSyncSuppressed`、`deleteForward()`、`didMoveFromWindow()`（离窗自动结束编辑）与 `notifyPlatformTextDidChange()`；`setText`、清除按钮、IME 提交均会同步平台输入缓冲。
- `UiUiShell.cpp` / `UiUiNative.java` / `ShellHostView.kt` / `UiUiShellHost.kt` 完成 JNI 接线：新增 `nativeTextInputEvent(handle, kind, text, arg0, arg1)` 与 `onBeginTextInputFromNative` / `onEndTextInputFromNative` / `onSyncTextInputFromNative` 回调；`ShellHostView.onCreateInputConnection` 在原生输入激活时返回 `UiUiTextInputConnection`，按事件编码回传提交、组字、删除、提交、选区等操作；系统返回键与 IME 动作走 `performEditorAction`。
- `UiUi/cmake/Android.cmake` 已把 `Platform/Android/UiUiAndroidTextInputBridge.cpp` 编入 `UiUiAndroid` 静态库；`ShellHostView` 新增的 `onBeginTextInputFromNative` / `onEndTextInputFromNative` / `onSyncTextInputFromNative` 已在 `app/proguard-rules.pro` 中 keep，防止 Release 混淆裁剪导致 `GetMethodID` 失败。
- 业务落地：`DiscoverSubscriptionPages.cpp` 的订阅导入弹层由 `View + Label` 改为 `uiui::TextInputView`（placeholder「输入订阅地址」、清除按钮、Go 返回键、`attach` 输入法桥）；`subscriptionStructuralSignature` 排除 `importUrl`，逐字符输入只调用 `updateImportOverlayOnly()` 原地同步输入文字与导入按钮外观，不重建整页视图树；`MainActivity.kt` 新增 `importInput|` / `importSubmit|` 事件分支，移除旧的 `importField` 系统搜索框路径。

### 2. 设置页接入 ToastCenter 与 PopoverPresentationController

- `SettingsPageView.cpp` 删除自定义 `toastView/toastLabel/toastTimer` 与 `menuOverlay/menuDim/menuPanel` 手写浮层。
- 轻提示改为 `uiui::ToastCenter::shared().show(window, ToastOptions)`，`identifier="settings"`、`duration=2.4s`，由 ToastCenter 统一负责玻璃外观、最多 3 条堆叠、空白区点击穿透与弹簧进出。
- 设置页快捷菜单改为 `uiui::ViewController` + `PresentationStyle::Popover` + `PopoverPresentationController`：以 1×1 不可交互锚点视图定位到菜单按钮右侧，`setSourceView` / `setSourceRect` / `setPermittedArrowDirections(Any)` / `setPreferredContentSize` / `setCornerRadius(16)` / `setDismissOnOutsideTap(true)` / `setGlassStyle(GlassEffectStyle::Regular)`，菜单项绘制、勾选与 `defer` 动作分发保持原逻辑；页面尺寸变化或关闭弹层时 `closeMenu()` 清理 popover 与锚点。

### 3. GlassPerfMonitor 接入真实 FrameMetrics 与窗口树计数

- `UiUiAndroidHost.h/.cpp` 新增 `setFrameMetricsObserver(std::function<void(const ipr::FrameMetrics &)>)`，在每个已渲染帧结束、`FrameMetrics` 填充完成后回调。
- 新增 `UiUiShell/app/src/main/cpp/momui/GlassPerfSampler.h`：只遍历可见子树（跳过 hidden 与 `alpha<=0.01`），通过 `VisualEffectView::effect()` 的 `dynamic_cast<GlassEffect*>` / `GlassContainerEffect*` 统计 `glassLayerCount`、`nestedGlassCount`、`offscreenGlassSkipped`（玻璃层 bounds 与窗口无交集时计入 skipped）。
- `UiUiShell.cpp` 的 `observeFrameMetrics` 每帧将 `FrameMetrics` 送入 `GlassPerfMonitor::fromFrameMetrics`，叠加 `applyTreeCounts` 后 `ingest`；窗口树计数在场景层级事件或每 0.5s 采样一次并复用；每 2s 通过 IPR 诊断 sink 输出一条 `Perf: GLASS ...` 摘要到 `render.log`。未采集字段保持 0，不编造。

## 自查修正

- `TextInputView::setMarkedText("")` 此前提前返回导致取消组字后旧拼音残影不重绘，现统一重绘 label。
- `TextInputView::deleteBackward()` 清除组字时此前把光标移到文本末尾，现保持原光标位置。
- `AndroidTextInputBridge::utf8ToUtf16Index` 对落在多字节字符中间的字节偏移改为按完整字符串判定字符宽度并钳制到前一个 UTF-16 边界。
- `UiUiTextInputConnection.deleteSurroundingText` 按实际删除的文本计算删除次数与 Unicode 码点数，避免输入法传入超大 before/after 计数时误删相邻字符。
- 订阅导入弹层重建前先 `AndroidTextInputBridge::shared()->detach()`，避免旧 `TextInputView` 析构后仍收到 IME 事件。

## 静态检查结论

- `./gradlew :app:assembleDebug` 已通过；调试阶段修正上述问题后需重新执行完整构建、单测与三大门禁（结果见 `docs/BUILD_REPORT.md` 第七十二轮静态验证结果）。
- 新增 `UiUiArchitectureRound72Test` 静态契约单测并登记入 `REQUIRED_TEST_CLASSES`；`run_gates.py` 新增 `BH87` 及正反夹具；`uiui-overlay/` 已同步本轮修改/新增的 7 个 UiUi 文件并逐字节校验一致。
- 本文件、`docs/GATES.md`、`docs/BUILD_REPORT.md`、`AGENTS.md` 与三份 `UiUiShellUpdate.json` 同步登记本轮内容；更新说明仅保留本轮 3 条通俗内容。

## 尚未完成与真机未验收

- **真机未验收**：系统输入法（小米输入法/Gboard 等）候选词、组字光标、删除与提交行为；设置页 Popover 箭头方向/锚点/转场手感与 Toast 触控穿透、堆叠位置；`GlassPerfMonitor` 在真实 `FrameMetrics` 上的采样值与 `Perf: GLASS` 输出均需安装 APK 后在真机复核。
- `Checkbox`、`ButtonGroupView` 仍只有组件与静态契约测试，尚无业务页面使用点，也未新增运行期演示页。
- 本轮未改动 iOS 工程；未进行真机性能基准测试，不提供任何编造的帧率/耗时统计。

## 门禁与测试登记

- 门禁：BH87 `round72_uiui_platform_integration_contract`（含正反夹具）；BH08 设置页组件检查同步改判为 ToastCenter/Popover 新实现；BH86 的更新清单校验改为结构校验并交由 BH87 检查本轮文案。
- 单测：`UiUiArchitectureRound72Test`（5 条静态契约）。
