# 第七十轮：UiUi 全局统一——弹簧动画状态、原生控件与材质、SpringSheetDrag 手势（BH85）

## 用户要求

1. 对照 UiUi 上游 `https://github.com/ktiays/UiUi` 的「统一弹簧模拟状态并清理动画曲线、原生感控制与材质、流畅运动与手势仲裁」评估并全局统一。
2. 为项目编写强制规则：所有权与线程、Frame 布局、IPR 渲染边界、Color/TraitCollection 传播、WindowScene 事件与手势仲裁、`uiui::Spring` 驱动动画。
3. 所有 UI 代码（vendored UiUi + UiUiShell）必须满足上述规则，并由门禁固化。

## 审计结论（修改前）

- **部分满足**：UiUi 已有 `Spring` / `SpringState` / `FlexInteraction` 与完整手势仲裁（失败依赖、排除、延迟交付），但运行时代码仍有 35 处 `AnimationCurve`（15 个文件）、9 个非弹簧 `View::animate`、直接三次贝塞尔 `ViewAnimation::progress` 与 `evaluateCubicBezier` 路径。
- **应用层不统一**：发现/订阅、设置、识图三个 Sheet 各自手写 `PanTarget` + `attachPan` + `setFrame` 拖拽；`SettingsSegmentedControl` 选中胶囊用 `View::animate`（旧曲线选项）且只有点击没有拖动，底栏与卡片已使用 UiUi 官方 `TabBar` / `VisualEffectView` / `GlassEffect`。

## 全局统一改动

### 1. 统一弹簧模拟状态并清理动画曲线

- `UiUi/include/UiUi/Animation/ViewAnimation/ViewAnimation.h`：删除 `AnimationCurve` 枚举、`curve()` 与 `ViewAnimation::progress()`；`AnimationOptions` 改为 `(repeatCount, autoreverses, overridesInheritedDuration, overridesInheritedTiming, beginsFromCurrentState)`。
- `UiUi/Source/Animation/ViewAnimation/ViewAnimation.cpp`：删除三次贝塞尔 `progress`；`View::animate` 统一映射为临界阻尼 `Spring::fromSettlingDuration(duration, 1.0, 0.001)`，嵌套动画按 `overridesInheritedTiming` 继承父 Spring 与速度；帧推进用 `springProgress`。
- Button（含 `ContentTransition::feedbackProgress`）、ScrollView、SegmentedControl `SegmentView`、PageControl、ProgressView、ScrollEdgeEffectView、VisualEffectView、HomeGrabber `LumaDodgePillView` 的 `TimedValue`/`Transition`/`LinearRamp`/`ProgressAnimation`/`StyleAnimation` 等状态全部持有 `uiui::Spring` / `SpringState` 并按帧求值。
- `ScrollPocketMaskImage` 删除 `evaluateCubicBezier`，静态遮罩轮廓改用 smoothstep `t*t*(3-2*t)`。
- 所有修改过的 UiUi 运行时文件（`include/` + `Source/` 共 29 个）整文件同步到 `UiUiShell/uiui-overlay/`，由 `BH85` 做逐字节一致性校验；全部应用层 `AnimationOptions(AnimationCurve::...)` 调用清除。

### 2. 原生感控制与材质

- 底栏继续使用 UiUi 官方 `uiui::TabBar`（`setItems`/`setSelectedIndex`/`setSelectionChanged` + 官方液态玻璃与 Flex 接触形变），未回退自绘。
- 卡片与弹层继续使用 `uiui::VisualEffectView` + `GlassEffect::effectWithStyle`（Regular/Clear 与 UiUi 官方变体），未引入非 UiUi 玻璃参数。
- 设置页 `SettingsSegmentedControl` 因小米 15 骁龙 8 至尊版 Adreno Vulkan 嵌套 `SegmentedControl` 花屏（`BH81`/`BH83` 根因）保留普通 View 自绘外观，但已升级为 `SpringState` 选中胶囊（response 0.32 / damping 0.82）+ `PanGestureRecognizer` 连续拖动选择，点击与拖动共用一套弹簧状态；该例外在 `docs/UIUI_MANDATORY_RULES.md` 第八节明确登记。

### 3. 流畅运动与手势仲裁

- 新增 header-only `app/src/main/cpp/SpringSheetDrag.h`：只用 UiUi `PanGestureRecognizer`（强持有 target 的 `RetainingPanGestureRecognizer` 子类）与 `SpringState y_/height_/offset_`，内部 `Ticker : View` 在 `advanceAnimations(timestamp)` 中推进；支持跟手、上拖阻尼、松手回弹、自定义 detent `settleToFrame(target, closeAfter, velocity, onSettled)`、`dismissAnimated(velocity)`、`cancelAnimation()`、`settleToRest()`、`updateDragAreaWidth()`；owner/panel 均为 `weak_ptr`，ticker 通过 `weak_ptr<SpringSheetDrag>` 回指，面板销毁自动停表。
- 三个 Sheet 全部接入 `momui::SpringSheetDrag::attach`：发现/订阅页（顶部热区 44 + 单条 Sheet 顶部 44 且带 grabber）、设置页（medium↔large detent 弹簧切换 + 下滑关闭）、识图 Sheet（上/下拖切换 detent + 下滑 `dismissAnimated` 后发 `recognizeClose`）。原 `PanTarget` / `RetainingPanGestureRecognizer` / `attachPan` 手写拖拽全部删除。
- 手势仲裁继续由 UiUi `WindowScene` 负责（失败依赖、排除、延迟触摸交付、取消），应用层不再手写触摸状态机；设置分段控件拖动用 `SegmentPanRecognizer` 接入 UiUi 识别器链。

## 强制规则落盘

- 新增 `docs/UIUI_MANDATORY_RULES.md`：八节——所有权与线程（`std::make_shared`、强/弱引用、UI 线程、构造期禁令）、基于帧的直接布局（`layoutSubviews`/`sizeThatFits`）、UiUi/IPR 渲染边界、Color/TraitCollection 传播、WindowScene 事件与手势仲裁（`requireFailureOf`/`gestureRecognizerShouldBegin`/`setDesktopInteractionEnabled`）、`uiui::Spring`/`SpringState` 每帧驱动、第七十轮落地清单、已知例外。
- `AGENTS.md` 更新：硬约束新增「UI 强制规则（第七十轮）」与「UiUi 补丁可追溯（整文件同步 uiui-overlay + BH85 校验）」；移除旧 `AnimationOptions(Default,...)` 写法；补 `SpringSheetDrag` 统一说明。

## 门禁与测试

- 新增 `UiUiArchitectureRound70Test` 4 条静态契约单测（`com.hzs.mo.ui.UiUiArchitectureRound70Test`）：强制规则文档/AGENTS、UiUi 与业务源码零旧曲线、三个 Sheet 走 `SpringSheetDrag`、原生控件与设置分段弹簧保留。
- 新增 `BH85` 门禁：检查规则文档六条+落地清单、AGENTS 更新、三个 Sheet 接入 `SpringSheetDrag` 且无 `attachPan`、设置分段 `SpringState`/`SegmentPanRecognizer`、UiUi 运行时 `Spring.h` 与 `ViewAnimation` 无 `AnimationCurve`/`ViewAnimation::progress`/`evaluateCubicBezier`、全量 UiUi `include`/`Source` 扫描、uiui-overlay 逐字节一致、更新清单本轮 1./2./3. 单行一致；附正反夹具。
- 同步改判 `BH78` 的 Sheet 拖动断言（从旧 `addPan(sheetHandle`/`panelWeak` 改为 `SpringSheetDrag` 契约）。
- **真机未验收**：Sheet 拖拽跟手感与弹簧时长、设置分段控件拖动选中体感、发现/订阅/识图弹层在小米 15 上的实际帧率与深浅色观感均需真机复核。

## 静态验证结果

- 版本 0.4.4 / versionCode 8（同版本重建，未滚动版本）；本轮不滚动版本，构建标识 `UPDATE_BUILD_ID=5d75053e34eb2a5c`。
- 全量构建：`./gradlew :app:assembleDebug :app:assembleRelease :app:testDebugUnitTest --max-workers=1 --console=plain --no-daemon` → **BUILD SUCCESSFUL**（6m 27s，107 tasks）；构建日志 `warning:` 0、`Missing class` 0；APK 仅 `arm64-v8a`。
- JVM 单测：77 个测试类 / 390 条用例（0 failures、0 errors、7 skipped），含 `UiUiArchitectureRound70Test` 4 条全部通过。
- 门禁：`run_gates.py --selftest` ALL PASS；正式三大门禁 100 项 ALL PASS（`../gates_round70_record.log`）。
- Release APK：`dist/MOM-Android-0.4.4-release.apk`，22,131,547 字节，SHA-256 `f5eadebef44c81a5cd19b3b98620072f7f7b46de689f8e6af2caa06e11164b1d`；Debug APK：`dist/MOM-Android-0.4.4-debug.apk`，43,147,812 字节，SHA-256 `6ae431ccc3b6e5fd347282ab3e8bcf29b67e4c75f0a309f458513f5c0d282e27`。
- **真机未验收**：Sheet 跟手/回弹体感、设置分段拖动选中、小米 15 实际渲染与深浅色表现需真机复核。
