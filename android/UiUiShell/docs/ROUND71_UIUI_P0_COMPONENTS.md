# 第七十一轮：UiUi 核心 P0 组件与性能观测基础（BH86）

本轮执行《UiUi 缺口补齐与全局优化提升方案》的首个可交付切片：Phase 0 观测基础 + Phase 1 的 P0 基础控件。代码位于 vendored `UiUi`（随 `uiui-overlay/` 逐字节同步）与应用层 `momui` 头文件，版本保持 `0.4.4 / versionCode 8`（未滚动版本）。

## 1. 新增 UiUi 核心组件

| 组件 | 文件 | 能力与约束 |
| --- | --- | --- |
| `Checkbox` | `UiUi/include/UiUi/Views/Checkbox/Checkbox.h`、`UiUi/Source/Views/Checkbox/Checkbox.cpp` | `Control` 子类；`checked / mixed` 三态；`ipr::ShapeLayer` 绘制勾与横线；`SpringState`（`Spring::fromResponse(0.28, 0.78)`）驱动勾选进度；`ValueChanged`；24pt 外框、可配标题/着色/动态色；不创建嵌套 backdrop，可放进玻璃卡片。 |
| `ButtonGroupView` | `UiUi/include/UiUi/Views/ButtonGroup/ButtonGroupView.h`、`UiUi/Source/Views/ButtonGroup/ButtonGroupView.cpp` | 横向/纵向独立动作按钮组；整组只创建一个 `VisualEffectView`（`GlassEffectStyle::Regular/Clear`），内部为普通 `Button`，避免嵌套玻璃；可选选中模式 `setSelectable`/`setSelectedIndex`；最小条目高度 44pt；分隔线、RTL、`onItemActivated` / `onSelectionChanged` 回调。 |
| `TextInputView` | `UiUi/include/UiUi/Views/TextInput/TextInputView.h`、`UiUi/Source/Views/TextInput/TextInputView.cpp` | 单行玻璃输入控件；UTF-8 边界安全光标与选区；`insertText` / `deleteBackward` / `setMarkedText` / `unmarkText` / `commitMarkedText`；安全输入掩码；清除按钮；校验文案与 `shake()` 摇晃；`SpringState` 聚焦与摇晃动画；回调 `onBeginEditing/onTextChanged/onSubmit/onEndEditing/onClear`。 |
| `ToastCenter` | `UiUi/include/UiUi/Views/Toast/ToastCenter.h`、`UiUi/Source/Views/Toast/ToastCenter.cpp` | 窗口级玻璃轻提示宿主；`ToastOptions{identifier,title,message,actionTitle,action,duration,dismissOnTap}`；`attach(window)` / `show(window|controller, options)` / `dismiss` / `dismissAll` / `visibleCount`；最多同时 3 条（超出淘汰最旧），弹簧进出、定时消失、点击与操作按钮回调，空白区域命中测试穿透到下层；每条只用一块 `VisualEffectView`。 |
| `PopoverPresentationController` | `UiUi/include/UiUi/Controllers/Presentation/PopoverPresentationController.h`、`UiUi/Source/Controllers/Presentation/PopoverPresentationController.cpp` | `PresentationStyle::Popover` 接入 `ViewController::popoverPresentationController()`；支持 `sourceView` / `sourceRect` / `permittedArrowDirections` / `preferredContentSize` / `cornerRadius` / `arrowSize` / `dismissOnOutsideTap` / `glassStyle`；四向可选布局、`ipr::ShapeLayer` 箭头、玻璃面板、外部点击遮罩与弹簧转场（`Spring::fromResponse(0.3, 0.86)`）。 |

公共头与运行时接线同步修改：`Controllers/Transition/TransitionTypes.h`（新增 `PresentationStyle::Popover`）、`Controllers/ViewController.h/.cpp`、`UiUi/CMakeLists.txt`。生成的覆盖层副本位于 `uiui-overlay/`，由 BH86 逐字节校验。

## 2. Phase 0 观测与动效参数

- `UiUiShell/app/src/main/cpp/momui/MotionTokens.h`：集中 `press 16/0.6`、`hoverX 17/0.42`、`hoverY 12/0.34`、`slide 14/0.75`、`drag 40/0.999`、橡胶带系数 `0.55`、Sheet `0.344/1.0` 与快甩 `0.8`，提供 `press()/hoverX()/hoverY()/slide()/drag()/sheet()/sheetFlick()` 工厂，避免页面继续散落裸 response/damping 数字。
- `UiUiShell/app/src/main/cpp/momui/GlassPerfMonitor.h`：header-only 滚动窗口（240 帧）；`GlassPerfSample/GlassPerfBudget/GlassPerfSummary`；`GlassPerfMonitor::shared().ingest/reset/snapshot/exceedsBudget/fromFrameMetrics/formatSummary`；从 `ipr::FrameMetrics` 读取 `backdropCaptures/backdropCapturePixels/offscreenGroups/filterApplications/draws/renderEncoders/pool/frameTimeMS/encodeMS/gpuMS` 等字段。

## 3. 如实披露的未接入项（本轮范围边界）

1. **TextInputView 未接 Android IME/JNI 桥**：当前只提供控件 API 与回调，系统输入法文本提交、删除、组字标记仍需宿主连接现有输入桥后调用 `insertText/deleteBackward/setMarkedText/unmarkText/commitMarkedText`；本轮未在搜索框或设置页替换现有输入实现。
2. **GlassPerfMonitor 未接入实际数据流**：尚未在 `UiUiAndroidHost` 中从 `ipr::FrameMetrics` 持续喂入；`glassLayerCount/nestedGlassCount/offscreenGlassSkipped` 明确为未采集时保持 0，不编造统计。
3. **ToastCenter 与 Popover 尚无页面使用点**：本轮只完成框架组件与静态契约，未改造设置/订阅/发现页面的现有提示与弹层；后续按 Phase 1 陆续接入。
4. **没有新增运行期演示页**：所有验证均为编译、静态契约单测与门禁，**真机未验收**。尚未在小米 15 或其他真机验证输入法联动、Toast 触控穿透、气泡锚点与转场手感。

## 4. 验证与门禁

- 新增 JVM 静态契约单测：`app/src/test/java/com/hzs/mo/ui/UiUiArchitectureRound71Test.kt`（5 条），覆盖组件存在与 CMake 注册、组件弹簧/单层玻璃契约、输入与提示堆叠契约、Popover 运行时接线与覆盖层一致性、动效参数与性能观测未接入披露。
- 新增行为门禁 `BH86`（`tools/gates/run_gates.py`）：扫描本轮 14 个覆盖层文件、3 份更新清单、文档与测试，校验三份清单只含本轮 3 条通俗内容、不暴露内部类名/门禁/用例/根因/日志/真机字样；`--selftest` 含正反夹具。
- 更新清单只描述本轮三项：玻璃输入框/勾选框/组合按钮、轻提示与气泡浮层、统一动效参数与性能观测基准。
- 真机验收：**未进行（真机未验收）**；需在真机逐项复核后再标记完成。
