# UiUi 缺口补齐与全局优化提升方案（Roadmap v1）

> 范围：`UiUi` + `UiUiShell`（MOM Android）当前 vendored 框架。  
> 目标：在不降级液态玻璃材质、不引入 WebView/React/WebGL DOM 快照的前提下，补齐 UiUi 缺失的成品组件层，吸收 `bilalgursen/liquid-glass` 的交互与光学思路，并落渲染调度优化与可量化门禁。  
> 本文是规划与规格文档，本轮不改代码、不触发构建与发布。

---

## 1. 总体判断

- **UiUi 的底座完整**：所有权与线程、Frame 布局、响应链、手势仲裁、Trait/Color、`uiui::Spring`/`SpringState`、`FlexInteraction`、`LiquidLensView`、`VisualEffectView`、`GlassEffect`、`GlassContainerEffect`、`SheetPresentationController`、`NavigationController`、`AnimatedTransitioning` 等已在框架内。
- **缺的是“成品组件层”与“玻璃交互配方层”**：不是没有渲染能力，而是缺少开箱即用的控件、状态机、默认手感参数和性能预算。
- **不替换为 liquid-glass**：它是 React 19 + Tailwind v4 + WebGL2 的 Web 组件库，玻璃依赖 DOM→Canvas2D 快照→纹理上传，且没有原生导航、Sheet detents、IME 输入、ViewController 转场。借鉴其参数、状态机和度量方法即可（参考：https://github.com/bilalgursen/liquid-glass）。
- **分层原则**：
  - **UiUi Core / IPR（vendored overlay）**：通用基础控件、平台桥接、材质与渲染计数器。
  - **MOM `momui` 组件层**（`UiUiShell/app/src/main/cpp/` 下新增独立目录）：组合型成品组件、页面级转场、应用材质预设。
  - 所有 UiUi 核心改动继续整文件同步到 `UiUiShell/uiui-overlay/` 并通过 BH85 一致性校验。

---

## 2. 缺口补齐总表

### 2.1 UiUi 完全没有成品组件（从零实现）

| 编号 | liquid-glass 条目 | 缺口 | 归属 | 落地形态 / 关键 API | 复用基础 | 验收要点 |
| --- | --- | --- | --- | --- | --- | --- |
| C01 | Input / Type | 无 `TextField` / `TextInput`，缺光标、选区、IME、清除、校验抖动 | UiUi Core + Android 平台层 | `TextInputView`（`Control` 子类）：`text/value/placeholder/secure/clearButtonMode/keyboardType/returnKeyType/maxLength`、`onChange/onCommit/onBeginEditing/onEndEditing`、`setValidationMessage`、`shake()`；平台接口 `TextInputConnection`（selection/caret/composition/clipboard） | `Label`/`StringLayout` 文本排版、`SpringState`、`VisualEffectView`、Android `InputConnection`/隐藏 `EditText` 桥 | 光标与选区像素对齐；中文输入法组合文本不丢字；清空/校验/安全输入可用；44pt 命中区；深浅色/RTL/横竖屏 |
| C02 | Find / Search | 无搜索框与分层搜索结果 | `momui` 组件层 | `SearchFieldView`：`scopes` 多源搜索、逐层异步结果、`debounce`、取消按钮、`onSelect(item, scope)`、无结果/加载/错误态；结果列表复用 `CollectionView` | `TextInputView`、`CollectionView`、`VisualEffectView`、`SpringState` | 输入防抖可取消；旧请求返回不覆盖新结果；结果区高度随内容弹簧展开；键盘避让正确 |
| C03 | Tick / Checkbox | 无 `Checkbox` 控件 | UiUi Core | `Checkbox`（`Control`）：`checked/mixed/disabled`、`setOnChange`、`label`、`size`；玻璃盖帽 + 勾选路径弹簧描边 | `Control`、`SpringState`、`GlassEffect`、IPR 矢量路径 | 三态逻辑正确；命中区≥44pt；与 Switch 并列时视觉一致；触觉反馈 |
| C04 | Flow / Badge | 无 Badge 控件与文字穿玻璃动效 | UiUi Core / `momui` | `BadgeView`：单词文本、尺寸 sm/md、色调、tint 材质；可选 `flowText` 动效（文字遮罩横向穿过玻璃高光） | `Label`、`VisualEffectView`、IPR 遮罩层、`SpringState` | 超长文本截断/单行约束；不因动效导致全屏重绘；reduce motion 下静态 |
| C05 | Arrive / Toaster | 无 Toast/通知条、页面下压、堆叠展开 | UiUi Core | `ToastCenter` 单例 + `ToastView`：队列、`maxVisible`、自动消失、操作按钮（Undo 等）、`loading/success/error/promise` 更新、滑走关闭、堆叠点击展开为列表、玻璃标题按钮 | `WindowScene` 顶层容器、`VisualEffectView`、`PanGestureRecognizer`、`SpringState` | 不抢输入焦点；连续 toast 合并且不重叠；旋转/分屏重排；操作回调只执行一次 |
| C06 | Stretch / Select | 无带搜索/分组/空态的选择器 | `momui` 组件层 | `SelectButton` + `SelectListPanel`：单选/多选、分组、禁用、搜索过滤、空态、`onValueChange`；列表从触发按钮生长/拉伸；键盘上下选择 | `PopoverPresentationController`、`ScrollView`、`VisualEffectView`、`SpringState` | 选项变化后按钮标题同步；搜索无结果展示空态；长列表可滚动且不撑爆屏幕 |
| C07 | Unfold / Popover | 无锚定浮层；`PresentationStyle::Popover` 在 TransitionTypes 注释中明确未实现 | UiUi Core | `PopoverPresentationController`：`sourceView/sourceRect/permittedArrowDirections/preferredContentSize`、外部点击关闭、焦点管理、玻璃面板与箭头、与触发器同体展开/收起 | `PresentationController`、`TransitioningDelegate`、`VisualEffectView`、`GlassContainerEffect` | 锚点跟随源视图布局变化；安全区与横竖屏边界避让；外部点击/Escape 关闭 |
| C08 | Share / ButtonGroup | 无共享同一块玻璃的动作按钮组/工具栏 | UiUi Core | `ButtonGroupView` + `ButtonGroupItem` + `Separator`：横向/纵向、split 主次按钮、图标按钮 aria/无障碍标签、单 Tab 停靠点、方向键切换；整组共用一层 `VisualEffectView`，item 为普通 `Button` | `Button`、`VisualEffectView`、`GlassContainerEffect`、键盘事件 | 组内禁止玻璃叠玻璃；等宽/自适应布局；禁用项不可点；press 状态整组反馈一致 |
| C09 | Drag / SlideToConfirm | 无拖到末端确认控件与异步状态机 | `momui` 组件层（手势基元可下沉 Core） | `SlideToConfirmView`：轨道 + 可拖 thumb、阈值、`idle/pending/success/error`、松手回弹、成功后可选触发 `sweepPage` 转场、填充进度 | `PanGestureRecognizer`、`SpringState`、`VisualEffectView`、触觉反馈 | 未过阈值不触发；越界橡胶带；异步中禁止重复提交；取消可恢复 idle |
| C10 | Merge / ActionButton | 无异步动作按钮与水滴熔入/分离动画 | `momui` 组件层 + IPR SDF 基元 | `ActionButtonView`：`onAction` 返回异步结果、`pendingLabel/successLabel/errorLabel`、防重复点击；箭头/图标作为独立液滴与本体 smooth-union 融合/分离 | `Button`、`ActivityIndicatorView`、`SDFElementLayer`、`SpringState` | 真实异步完成后才显示成功；失败可重试；水滴不裁剪出边界；reduce motion 下直接切态 |
| C11 | Expand / Accordion | 无手风琴/玻璃胶囊展开卡片 | `momui` 组件层 | `AccordionView` / `AccordionItem`：单选/多选、可折叠、内容 `sizeThatFits` 测量、高度与圆角弹簧展开、上一项/下一项/关闭按钮；`tiles` 变体 | `View` 布局、`ScrollView`、`VisualEffectView`、`SpringState` | 展开高度不截字；快速连点目标态正确；内容可滚动时滚动不跳；multiple/collapsible 组合正确 |
| C12 | Spin / DateReel | 只有通用 `PickerView` 滚轮，无日期/时间语义 | `momui` 组件层 | `DateReelView`：`mode(date/time/datetime)`、`value/defaultValue`、`min/max`、`minuteStep`、`hourCycle`、`locale`、`unavailable`；多列 `PickerView` 组合，滚动停止后吸附并回写 ISO 值 | `PickerView`、`SpringState` | 闰年/跨月/时区正确；min/max 约束滚动范围；步长吸附准确；24/12 小时制 |
| C13 | Counter / roll | 无滚动数字计数器 | UiUi Core / `momui` | `CounterView`：数字变化时旧值滚出新值滚入、支持负数/小数/千分位，可挂到 Slider 标签旁 | `Label` 裁剪 + `SpringState` | 快速连续改值时从当前进度续跑；宽度不抖动；无动画时直接设值 |
| C14 | Carousel（仓库有实现但未导出到 README 动词表） | 无一体化轮播 | `momui` 组件层 | `CarouselView`：横向/纵向、分页吸附、循环、自动播放（交互暂停）、侧页缩放/透明度、进度点填充、播放/前后按钮 | `CollectionView` + `PageControl` + `ScrollView`、`SpringState` | 快速滑动不错位；自动播放与手势互斥；离屏页不重绘玻璃；reduce motion 关闭自动侧页缩放 |
| C15 | 玻璃专属动效层 | 无按压膨胀、拉出回弹、水滴融合、文字玻璃交换、GlassReveal、sweepPage、自适应材质 Provider | UiUi Core（材质/动画）+ `momui`（组合） | `GlassPressEffect`、`GlassPullStretch`、`DropletMorph`、`GlassTextSwap`、`GlassRevealView`、`SweepTransitionAnimator`、`GlassEnvironment`（材质/色调/自适应） | `VisualEffectView`、`GlassEffect`、`GlassContainerEffect`、`LiquidLensView`、`FlexInteraction`、`SpringState`、`AnimatedTransitioning` | 见第 4、5、6 节；所有参数可集中配置，禁止散落魔数 |
| C16 | Zoom 转场（UiUi 未内置） | 无 iOS 式源视图↔目标页 zoom 转场 | `momui` 控制器层 | `ZoomTransitionController`：基于 `AnimatedTransitioning` + `InteractiveTransitioning`，记录源卡片 frame/圆角，push/pop 时 Hero 弹簧放大/缩回，背景渐入渐出，支持边缘拖动返回与中途取消 | `NavigationController` 转场代理、`TransitionContext`/`TransitionCoordinator`、`PanGestureRecognizer` | 转场中途可反向；返回后源列表位置不跳；低端机无额外全屏快照；真机帧率达标 |

### 2.2 UiUi 有基础件、但没有等价成品体验

| 编号 | liquid-glass 条目 | UiUi 现状 | 补齐方式 | 验收要点 |
| --- | --- | --- | --- | --- |
| B01 | Press / GlassButton | `Button` + `VisualEffectView`，无内建玻璃按压膨胀与按压光学 | 给 `Button`/`GlassEffect` 增加 `pressEffect` 预设：按下时镜片尺寸/圆角/bevel/折射/色散/模糊按弹簧变化，松手回弹；统一走 `GlassPressEffect` | 按下不改变布局（只改视觉变换与材质参数）；快速连点不抖；无玻璃的手动按钮自动忽略 |
| B02 | Hold / GlassCard | `View` + `VisualEffectView` 可拼，无专用卡片与自适应材质 | `momui::GlassCardView`：`material(regular/clear/frosted)`、`tint`、`radius`、`adaptive`、可交互/静态两态；后台内容变更时适配色调 | 与现有海报卡视觉一致；滚动时不新增每卡捕获；深浅色自动切换；不降级材质 |
| B03 | Open / DropdownMenu、Grow / Menu | `Menu`/`ContextMenuInteraction`/`BarButtonItem` 有功能，菜单缺玻璃从按钮生长/拉出 | `MenuPresentationAnimator`：菜单面板从触发按钮 frame 弹簧生长/收拢，圆角与底色连续过渡；复用 `Menu` 数据模型与 `ContextMenuInteraction` 命中 | 子菜单展开不闪；长菜单滚动正常；按外部区域/Escape 关闭；箭头键导航 |
| B04 | Rise / Dialog | `AlertController` 只有标题+消息+动作；头文件明确“action sheet、text fields、content view controllers 未构建”；`SheetPresentationController` 是底部 Sheet | `GlassDialogController`：居中模态、任意 `contentView`、dim、按钮栈（横向/纵向）、输入框支持（复用 `TextInputView`）、action sheet 模式、玻璃从 1.04 缩回 1.0 | 任意内容布局正确；遮罩阻止穿透点击；返回键/Escape 关闭；按钮最多 3 个时布局符合规则 |
| B05 | Turn / sweepPage | `NavigationController`/`TransitionView`/`AnimatedTransitioning` 有基础设施，无全屏彩色波带转场 | `SweepTransitionAnimator`：自定义 push/present 转场，四色波带从指定方向扫过全屏；无 GPU 着色能力时退化为交叉淡入 | 转场期间可与交互返回；reduce motion 下直接切换；不影响底层页面输入 |
| B06 | Travel / Navigate / Slide / Flip | `SegmentedControl`、`TabBar`、`Slider`、`Switch` 已有 `LiquidLensView`/玻璃视觉元素 | 不重写；只补交互预设与无障碍验收，例如 TabBar 选中镜片弹簧、Slider 拖动预览数值 | 与现网行为一致；新增测试回归覆盖 |

### 2.3 已覆盖基线（不重复建设）

`Travel → SegmentedControl + LiquidLensView`；`Navigate → TabBar + LiquidLensView`；`Slide → Slider`；`Flip → Switch`；`Sheet → SheetPresentationController`；`Spring → uiui::Spring/SpringState`；`Navigation → NavigationController`。

---

## 3. P0 重点组件规格（先做这四个）

### 3.1 TextInputView（最高优先）
- **结构**：`VisualEffectView`（可选玻璃容器）+ `Label/文本层` + `CaretView` + `SelectionHighlightLayer` + 平台 `TextInputConnection`。
- **编辑能力**：UTF-16/UTF-8 边界安全；光标移动、双击选词、长按粘贴/全选由平台桥接；Android 用隐藏 `EditText`/`InputConnection` 实现 IME，组合文本期间以 composing region 渲染下划线；`secureTextEntry` 只显示圆点并禁用复制。
- **交互**：点击命中聚焦；清空按钮 44×44 命中区；校验失败用 `shake`（`SpringState` 衰减振荡，≤0.35s）并显示错误文案；`TextInputView` 只负责输入，校验规则由 `FormValidator` 注入。
- **验收**：中文/英文/数字/emoji 输入；键盘弹出时输入框滚动到可见区；旋转与字体缩放不丢文本；无监听泄漏。

### 3.2 PopoverPresentationController
- 从 `PresentationController` 派生，补齐 `PresentationStyle::Popover`。
- 锚点属性：`sourceView` 弱引用、`sourceRect`、`permittedArrowDirections`；布局时读取锚点相对容器坐标，自动选择上/下/左/右并夹取到安全区。
- 外观：`VisualEffectView(GlassEffect::Regular/Clear)` + 箭头形状层；由 `GlassEnvironment` 统一材质。
- 关闭：外部点击（`UIControl`/窗口级手势）、Escape、返回键、源视图执行 `dismiss`。
- 作为 Select/Popover/日期等浮层的共同基础。

### 3.3 ToastCenter
- 挂在 `WindowScene` 覆盖层，不随页面控制器销毁。
- 数据：`ToastItem { id, title, message, icon, action, duration, state }`；`enqueue/update/promise/dismiss`。
- 布局：底部安全区上方或顶部状态栏下；最多 3 条堆叠；点击堆叠展开列表；左右滑走可关闭；`gather` 页面下压效果可选。
- 玻璃：只用一个 `VisualEffectView` 容器共享材质，避免每条 toast 各自建背板组。

### 3.4 ButtonGroupView
- 单块外玻璃 `VisualEffectView`，内部 `ButtonGroupItem` 使用 `Button(Custom)`，不可再嵌套 `VisualEffectView`。
- 支持 `orientation`、`size(40/48)`、`split`（主按钮+菜单钮）、separator、disabled、selected state。
- 键盘/焦点：整组一个 tab stop，左右方向键在项间切换，Enter 触发。

---

## 4. 可借鉴的交互升级（从 liquid-glass 吸收，用 UiUi 原生实现）

### 4.1 统一动效令牌 `MotionTokens`
新增 `momui/MotionTokens.h`，集中维护 `uiui::Spring` 预设，禁止散落魔数：

| 用途 | omega | zeta | 说明 |
| --- | --- | --- | --- |
| press | 16 | 0.6 | 按钮按压缩放与回弹 |
| hoverX | 17 | 0.42 | 横向悬停膨胀 |
| hoverY | 12 | 0.34 | 纵向悬停膨胀（与 X 异相产生液感） |
| slide | 14 | 0.75 | Segmented/TabBar 选中镜片移动 |
| drag | 40 | 0.999 | 拖动跟手（接近临界阻尼） |
| sheet | `2π√(3/1000) ≈ 0.344s` response | 1.0（flick 0.8） | 与 UiUi 原生 `SheetPresentationController` 一致 |
| dismiss | 按 `Spring::fromResponse` 生成 | 0.85–1.0 | 弹层退出略快于进入 |

同时统一：
- 所有交互只写 `SpringState` 目标值，不写 `AnimationCurve`、三次贝塞尔或定时器补间。
- 弹簧与 IPR 图层在同一显示帧提交：`UpdateLink` / 控件 `advanceAnimations` 先更新，渲染线程后编码，避免玻璃落后一帧。
- 惯性/拖动统一用 `PanGestureRecognizer` + `FlexInteraction`，手势结束把速度传给 `SpringState` 初速度，不重新起跳。

### 4.2 控件级手感配方
- **Press swell**：按下时镜片体积膨胀、阴影加深、边缘高光偏移；松手按 `press` 弹簧回弹；用 `GlassPressEffect` 统一，Button/ButtonGroup/ActionButton/Tab 项自动继承。
- **Pull stretch**：按住并拖离时按橡胶带系数 `0.55` 位移，沿拖动轴拉伸、垂直轴收薄，松手按 `drag` 弹簧回到原形；不改变布局 frame，仅改呈现变换。
- **Slide to confirm**：拖动进度 0→1 驱动填充与拇指位置；过阈触发 `pending`，成功/失败/复位都从当前速度续接弹簧，不重置进度。
- **Async ActionButton**：`idle → pending → success/failure` 状态机；pending 时按钮内显示 `ActivityIndicatorView`，完成后 status 胶囊/图标弹性替换；防重复提交。
- **Accordion**：高度变化由 `sizeThatFits` 目标值驱动同一个 `SpringState`，不走 `layoutSubviews` 硬切；`multiple/collapsible` 是纯状态，不产生多套动画。
- **Reduced motion**：检测到系统减弱动效时，弹簧直接落到目标值，只保留透明度过渡。

### 4.3 触觉与可访问性
- 按压确认、SlideToConfirm 过阈、Checkbox 勾选、Switch 切换接 `FeedbackGenerator`（`ImpactFeedbackGenerator`/`SelectionFeedbackGenerator`），可全局关闭。
- 所有新控件：44×44 最小命中区、焦点环、键盘支撑、RTL 镜像方向、深色/浅色 Trait 解析、动态字体。

---

## 5. 可借鉴的光学微调（映射到 UiUi/IPR 原生玻璃）

### 5.1 `GlassOptics` 预设字段
在 `GlassEffect` / `VisualEffectView` 或 `GlassMaterial` 增加可选的 `GlassOptics` 结构体，初始值参考 liquid-glass 的 120 设计单位镜头，落地按 `lensHeight / 120` 缩放并在真机校准：

| 参数 | 静止值 | 按压态 | 作用 |
| --- | --- | --- | --- |
| `refraction` | 6 | 37 | 边缘折射强度 |
| `bevelWidth` | 高度×0.42 | 62 设计单位 | 折射倒角宽度 |
| `cornerRadius` | 取决于控件 | 126 设计单位 | 镜片圆角 |
| `dispersion` | 0 | 0.12 | 色散分离 |
| `blurCenter` / `blurEdge` | 0.35 / 2.2 | `frostBlur=4` | 中心/边缘模糊梯度 |
| `rimIntensity` | 0.04 | 0.55 | 边缘高光 |
| `topReflection` | 0 | 0.3 | 顶部反射 |
| `innerShading` | 0 | 0.1 | 内阴影带 |
| `causticStrength` | 0 | 0.08 | 焦散 |
| `shadow` | — | opacity 0.12 / softness 34 / offset 22 | 悬浮投影 |

实现要求：
- 参数只写入 IPR 玻璃滤镜 uniform（`Glass.frag` 已具备折射、模糊梯度、5 次采样色散、Rim、环影、投影、tone clamp），不再造第二套着色器。
- 折射/色散偏移以像素为单位按 DPR 与 lens 尺寸换算；禁止直接照抄 CSS px。
- 玻璃预设集中为 `GlassPreset { regular, clear, pressed, pressedClear, frosted, hybrid }`，由 `GlassEnvironment` 向下传递。

### 5.2 自适应材质 Provider
- `GlassEnvironment`（UiUi Core）负责：材质预设、tint 覆盖、系统玻璃设置跟随、基于背板低频采样（≤5 Hz、仅在静止后更新）的 luminance/saturation 自适应、Trait 切换刷新。
- 对应 `GlassSurfaceProvider` 的职责，但不做每帧 DOM 快照：背板来自 IPR 已有 backdrop capture 的降采样小纹理，缓存复用。
- 动画期间暂停自适应重算，只沿用上一帧缓存，避免动画中反复触发背板读取。

### 5.3 静态视觉回归
- 建立 golden 截图：浅/深色 × 1x/2x/3x × Regular/Clear/按压态/Sheet/Dialog。
- 冻结时钟录帧，逐帧像素 diff；阈值按抗锯齿噪声基线设定，不允许视觉回退。
- 新光学预设必须同时通过截图对比与帧耗时门禁。

---

## 6. 渲染调度上的直接优化点

### 6.1 先加计数器（P0，性能基线）
在 IPR 帧调度与 UiUi 玻璃层增加可开关的统计（默认常开的性能日志聚合，debug HUD 可选）：

- 每帧/每屏：`backdropCaptureCount`、`backdropCaptureMpx`、`blurPassCount`、`blurTexelCount`、`glassDrawCount`、`glassLayerCount`、`nestedGlassCount`、`offscreenGlassSkipped`、`texturePoolAllocMB`、`groupUnionMpx`。
- 帧时间：`frameP50/P95/P99`、`lateFrameCount`（超过 1.5 个刷新间隔，120Hz 下 >12.5ms）、`scrollJankFrames`。
- 静止检测：无弹簧活动、无脏区时，连续 60 帧内不得有玻璃重绘或 `requestAnimationFrame` 回调。

### 6.2 调度优化清单（不降级玻璃）
1. **可见区域裁剪**：玻璃背板捕获矩形 = `glassFrame ∩ viewport ∩ 父裁剪`，向外扩 blur reach；完全离屏或 alpha=0 直接跳过。
2. **背板组预算**：同一 `backdropGroup` 并集面积超过阈值（建议：屏幕像素面积 2 倍或 8Mpx，按设备校准）就拆组或退回逐卡紧贴捕获；把此前 `43–60Mpx` 整页组事故做成负例夹具。
3. **去嵌套玻璃**：海报卡的排名角标等子元素不得再建独立 `VisualEffectView`；用 `GlassContainerEffect` 共享父卡捕获，或由父卡同材质层绘制。
4. **脏区局部重绘**：滚动静态内容时只重绘受损区；动态背景变化才触发的全屏玻璃失效需单独标记，避免背景动画每帧让 20–30 张卡全部重捕获。
5. **动态背景与玻璃解耦**：确认根因若为滚动时动态背景每帧变化，提供“滚动期间暂停动态背景动画、停止后恢复”策略（玻璃材质不降级），并保留开关与实测数据。
6. **模糊与纹理复用**：同风格同尺寸玻璃共享 mip 链/模糊中间纹理；静态卡片背板在内容未变时保留缓存，不重复分配。
7. **单渲染线程提交**：玻璃参数与弹簧同帧提交；所有玻璃 draw 合并到 base scene 后的统一 pass 区间，避免每个玻璃单独开 framebuffer。
8. **性能目标（小米 15，Vulkan，120Hz 滚动场景）**：P95 帧耗时 ≤ 8.3ms、长帧占比 < 1%、静止零重绘；作为目标值，以真机取证为准。

### 6.3 度量与门禁方法（借鉴 liquid-glass perf 工具思路）
- **扩展性基准**：同屏 1 / 10 / 30 张玻璃卡，记录捕获次数、像素量、draw call、内存与帧时间。
- **像素回归**：冻结时钟按帧录制，与参考帧逐像素对比；禁止靠降采样/降模糊蒙混。
- **A/B 测量**：交替运行新旧构建 ≥12 轮，取中位数与 MAD；差异需同时超过 3×MAD 与 5% 中位数才认。
- **预算门禁**：为每个页面/场景设置 `glass_budget`（capture Mpx、blur texel、glass draw、late frames、memory），超过预算即失败；新增门禁按现有编号顺延（暂记 BH86+），并配套正反夹具。
- **真机与静态分离**：静态契约/单测/构建门禁与小米 15 真机验收分列；未真机项显性标注。

---

## 7. 分层落地路线图

### Phase 0：基线与观测（先量后改）
- 交付：IPR 玻璃计数器 + 性能日志汇总 + 冻结时钟截图工具 + 1/10/30 玻璃基准脚本。
- 验收：拿到当前 MOM 发现页/设置页/播放器滚动基线（含捕获 Mpx、late frames、P95）；记录为后续预算基准。

### Phase 1：P0 基础控件与浮层（UiUi Core）
- 交付：`TextInputView` + Android IME 桥、`Checkbox`、`ButtonGroupView`、`ToastCenter`、`PopoverPresentationController`（含 `PresentationStyle::Popover`）。
- 验收：KitGallery 示例 + TouchDigitizer 手势测试 + 浅/深色截图 + 输入法真机手测项标记。

### Phase 2：P1 组合组件（`momui` 组件层）
- 交付：`SearchFieldView`、`SelectButton/SelectListPanel`、`SlideToConfirmView`、`ActionButtonView`、`AccordionView`、`DateReelView`、`CounterView`、`CarouselView`、`GlassDialogController`、`MenuPresentationAnimator`。
- 验收：每个组件独立 demo + 单元测试 + 边界态（空/禁用/长文本/快速操作）。

### Phase 3：光学与玻璃动效层
- 交付：`GlassOptics` 预设、`GlassEnvironment` 自适应材质、`GlassPressEffect`、`GlassPullStretch`、`DropletMorph`、`GlassTextSwap`、`GlassRevealView`、`SweepTransitionAnimator`、`ZoomTransitionController`。
- 验收：冻结帧像素 diff；按压/拖拽/转场中无布局抖动；同一场景不增加背板捕获次数。

### Phase 4：渲染调度优化与门禁固化
- 交付：可见区裁剪、背板组预算拆分、去嵌套玻璃、动态背景滚动策略、纹理复用；门禁 BH86+ 与预算文件。
- 验收：小米 15 真机滚动场景 P95/lateFrame 对比基线改善；100+ 现有门禁全部保持 PASS。

---

## 8. 每个新组件的强制交付物与门禁

每个组件都必须同时提交：
1. 公共头文件 + 实现（归属 UiUi Core 或 `momui` 目录，不混在页面 cpp 中）。
2. KitGallery 演示页与截图入口。
3. 单测：布局 `sizeThatFits`、状态机、手势序列（`TouchDigitizer`）、Trait 深/浅色、RTL、reduce motion。
4. 静态契约测试：所有权（`std::make_shared`、弱父引用）、UI 线程、无 `AnimationCurve`、仅 `uiui::Spring/SpringState`、玻璃只用官方 `VisualEffectView/GlassEffect`。
5. 门禁检查项 + 正反夹具 + `docs/GATES.md` 登记；UiUi 核心改动同步到 `uiui-overlay/` 并通过 BH85。
6. 性能预算条目：捕获次数/Mpx、blur pass、draw call、内存上限。

通用约束：
- 不引入 WebView/React/WebGL；不照搬 liquid-glass `dom-snapshot.ts` / `engine.ts`。
- 不降级液态玻璃材质换取流畅度；不重建整页共享 backdrop union。
- 不新增第三方依赖；所有图形用 UiUi/IPR 既有管线。
- 真机项（尤其是 Android IME、小米 15 120Hz 帧率、触觉手感）必须单独标记“未真机验收”，不得以静态检查代替。

---

## 9. 风险与暂不做

| 项 | 决策 |
| --- | --- |
| 直接用 liquid-glass 替换 UiUi | 不做：Web 技术栈、DOM 快照成本、无原生导航/IME/Sheet |
| 为玻璃迁移到 WebGL/WebView | 不做：双渲染栈与桥接开销，Android 性能回退 |
| 一次性补齐全部组件 | 不做：按 Phase 0→4 推进，每阶段先过门禁与预算 |
| 文字输入完整富文本编辑 | Phase 1 只做纯文本/安全输入/IME 组合；富文本、选区手柄、拼写检查后置 |
| 页面级 Zoom 转场 | 放进 `momui` 控制器层实现，不污染 UiUi Core 通用呈现；先做单页详情 zoom 验证 |
| 玻璃预算硬编码阈值 | 先以 Phase 0 实测为基线设定，后续随设备档位配置，不做拍脑袋常量 |

---

## 10. 关联文档

- `UiUiShell/docs/UIUI_MANDATORY_RULES.md`
- `UiUiShell/docs/ROUND70_UIUI_GLOBAL_UNIFICATION.md`
- `UiUiShell/docs/GATES.md`
- `UiUi/README.md`、`UiUi/External/IPR/Documentation/Architecture.md`
