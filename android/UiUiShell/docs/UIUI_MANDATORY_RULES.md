# UIUi 全局强制规则（第七十轮 · 项目级）

本文件是 `UiUiShell`（MOM Android）对所有 UI 代码的强制规范，与 `AGENTS.md` 同级执行。所有新增/修改的 C++/Kotlin UI 代码、vendored `UiUi` 补丁和 `uiui-overlay/` 文件都必须满足本文件；`tools/gates/run_gates.py` 的 `BH85` 门禁负责静态拦截。

## 一、所有权与线程

- 所有视图、控件、图层、布局对象使用 `std::shared_ptr` / `std::make_shared` 创建与传递，禁止裸 `new` 后手工 `delete`。
- 视图对其子视图和受支持的 IPR 图层持有强引用；子视图对父视图只持有弱引用，禁止 `shared_ptr` 父子互相强持有造成环。
- 所有 UI、布局、图层、图层树、事件、手势、动画操作都必须按序在拥有该视图的 UI 线程上执行；后台线程只做数据与解码，结果通过主线程事件循环投递。
- 构造函数只初始化模型状态，不 `addSubview`、不注册依赖 `shared_from_this()` 的回调；构建子视图放到 `prepare()` / `build()` / `setObjectValue()` 等共享后阶段。
- 手势 target 只允许 `std::weak_ptr` 被 UiUi 保存，因此自定义点击/拖拽必须使用强持有 target 的 `RetainingTapGestureRecognizer` / `RetainingPanGestureRecognizer` 子类（或 `SpringSheetDrag` 内置实现）。

## 二、布局

- UiUi 采用基于帧的直接布局（frame-based layout），禁止引入 Android `ConstraintLayout` / `LinearLayout` / XML 布局或第三方自动布局替代 UiUi 布局。
- 布局入口统一为 `layoutSubviews()` / `sizeThatFits()`；bounds 变化触发 `setNeedsLayout()` 并使布局失效，同时请求 IPR 重绘。
- 尺寸与位置计算只使用明确的 `ipr::Rect` / 设备无关 pt；像素对齐、safe area、content inset 在布局阶段解析，不在 draw 阶段临时修正。
- 异步数据到达后重建视图走 `defer` / `scheduleRebuild`（弱持有 owner + 下一轮事件循环），禁止在手势回调栈内同步移除当前事件链上的视图。

## 三、渲染边界

- UiUi 拥有视图、控件、特征、手势和进程内动画；每一帧的数值直接提交到 IPR 图层，禁止应用层自建 OpenGL/Vulkan/Canvas/SurfaceView 渲染管线替代 UiUi 视图或自绘 Android 原生控件（隐藏 WebView 仅作为过门脚本引擎，不属于 UI 呈现）。
- 所有视觉表面由 UiUi 视图 / `VisualEffectView` / `GlassEffect` / `GlassGroupView` / `LiquidLensView` / `Layer` 组成；禁止直接创建第二套图层树或在 UiUi 之外输出帧。
- 每一帧的动画与布局数值先写入 UiUi 模型 / `SpringState`，再由 UiUi 提交给 IPR；应用层不得直接绕过 UiUi 修改 IPR 渲染状态。

## 四、颜色与特征

- 颜色只使用 `uiui::Color` 固定值或动态语义色；禁止硬编码 Android 资源色、Compose `Color` 或在业务层判断浅色/深色后写死两套颜色。
- 动态颜色必须在 `TraitCollection` 下解析（覆盖浅色/深色、高对比度、显示缩放、布局方向），并通过 `WindowScene → ViewController → View` 自动向下传播。
- 自定义绘制/图标/玻璃材质必须响应 `traitCollectionDidChange()`，并在颜色/特征变化时刷新内容；禁止缓存已解析的绝对颜色值跨 trait 复用。

## 五、事件与手势

- 事件统一由 `uiui::WindowScene` 管理：多窗口命中测试、响应链、触摸、悬停、滚动、变换、键盘事件以及手势识别仲裁（失败依赖 `requireFailureOf`、排除 `shouldRequireFailureOf`/`shouldBeRequiredToFailBy`、延迟触摸交付 `delaysTouchesBegan` 与取消 `cancelsTouchesInView`）。
- 所有交互只允许 `uiui::GestureRecognizer` 家族（Tap / Pan / Pinch / LongPress / ScreenEdgePan / ContinuousSelection 等）或 `uiui::Control` 的 tracking 生命周期；禁止在 `touchesBegan/Moved/Ended` 里手写第二套状态机与速度积分。
- 手势冲突必须显式声明：单双击用 `requireFailureOf`，横向拖动与纵向滚动按需实现 `gestureRecognizerShouldBegin` / `shouldRecognizeSimultaneously` 或失败依赖；不得依赖手势添加顺序隐式决出胜负。
- 需要桌面/鼠标交互适配时调用 `WindowSceneBehaviorSettings::setDesktopInteractionEnabled(true)`，不得在业务层另写鼠标/触控板分发。
- Sheet 拖拽、分段控件拖动、播放器拖动等交互统一保留速度并交给 `SpringState`；拖拽期间跟手，松手/切换 detent/取消都做弹簧收敛，禁止 `setFrame` 直接跳回或瞬间消失。

## 六、动画

- 进程内动画统一由 `uiui::Spring`（`include/UiUi/Animation/Spring.h`）与 `uiui::SpringState` 驱动；视图/控制器切换、控件状态变化、Sheet detent、列表选中、进度条、亮度自适应全部使用 `Spring` / `SpringState` / `View::animateSpring`。
- 禁止新增 `AnimationCurve`、三次贝塞尔缓动、`ViewAnimation::progress`、手写 `easeIn/easeOut`、`Timer` 逐帧插值或任何非弹簧动画曲线。`View::animate` 已统一映射为临界阻尼 `Spring`，新代码应优先显式 `View::animateSpring`。
- 交互式动画必须使用 `SpringState` 保留当前位置与速度（`snap` / `setVelocity` / `setTarget` / `retarget`），中途反向不跳回起点。
- 动画尺寸、透明度、变换、颜色等属性赋值必须在 `View::animateSpring` / `animate` 闭包内执行，或由 `advanceAnimations(double timestamp)` 在帧时钟上写入 `SpringState` 数值；禁止用固定 `sleep` / 定时器步进近似。
- 弹簧参数量化要求：`Spring::fromSettlingDuration(duration, dampingRatio, epsilon)` 用于有明确总时长的过渡；`Spring::fromResponse(response, dampingRatio)` 用于跟手/选中/弹层；`Spring::smooth / snappy / bouncy` 可作默认语义预设。禁止在业务层重写弹簧积分公式。

```cpp
// 唯一合法的手势/拖拽弹簧写法示例
uiui::Spring spring = uiui::Spring::fromSettlingDuration(0.5, 0.8);
double position = 0;
double velocity = 0;
spring.update(position, velocity, 100, 1.0 / 60.0);
```

## 七、全局统一落地清单（第七十轮）

1. **vendored UiUi**：删除 `AnimationCurve` 与 `ViewAnimation::progress`；所有视图动画走 `Spring` / `SpringState`；Button、ScrollView、SegmentedControl、PageControl、ProgressView、HomeGrabber、VisualEffectView、ScrollEdgeEffectView 等手动缓动路径全部迁移；所有改过的 UiUi 文件同步登记到 `uiui-overlay/`。
2. **UiUiShell**：`FlashPageView`、`ShellRootViewController`、`StoragePermissionPromptView` 的旧 `AnimationOptions(AnimationCurve::...)` 选项清除；`SpringSheetDrag` 统一发现页 / 设置页 / 识图 Sheet 的拖拽、detent 与关闭；`SettingsSegmentedControl` 直接继承 `uiui::SegmentedControl`，使用 UiUi 原生 `LiquidLensView` 液态透镜、内容捕获/Portal 回放与原生 SpringState 拖动/点击动画。
3. **门禁**：`BH85` 检查本文件与 `AGENTS.md` 存在完整六条规则；检查 `UiUiShell` 与 `UiUi/Source|include` 无 `AnimationCurve` / `ViewAnimation::progress` / 自定义贝塞尔缓动；检查 `SpringSheetDrag` 被 3 处 Sheet 使用、`SettingsSegmentedControl` 继承原生 `uiui::SegmentedControl` 并使用其 `ValueChanged` 事件、`uiui::TabBar` 与 `GlassEffect` 保留。

## 八、已知例外

- **设置页分段控件（已于第七十七轮修订移除例外）**：按用户 2027-01-01 明确指示，不再为小米 15 / 骁龙 8 至尊版 Adreno Vulkan 的花屏问题保留普通 `View` 规避；`SettingsSegmentedControl` 已迁移回 UiUi 原生 `uiui::SegmentedControl`（`LiquidLensView` 液态透镜 + 内容捕获/Portal 回放 + 原生 SpringState 手势动画），本例外删除。
- **隐藏 WebView**：`GateWebSession` 仅作为 JS 挑战脚本引擎，不参与任何 UI 呈现，不属于渲染边界绕过。
- **应用外异步计时器**：`Timer::create` 只允许用于延迟重建、下载轮询、自动刷新、Toast 消失等非动画调度，不得用于逐帧插值动画。
