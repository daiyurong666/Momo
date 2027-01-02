# 第七十四轮：UiUi 规划 Phase 2 / Phase 3 / Phase 4 组件与渲染策略落地

日期：2027-01-01  
版本：0.4.4（build 8，同版本重建，未滚动版本）  
门禁：BH89（新增，正反夹具）；BH88 更新说明校验放宽为结构/历史/内部信息，当前轮文案由 BH89 校验

## 范围与边界

- 承接 `docs/UIUI_GAP_AND_UPGRADE_PLAN.md` 的未完成项，在 `UiUiShell/app/src/main/cpp/momui/` 下新增 Phase 2 P1 组合组件、Phase 3 光学与玻璃动效层、Phase 4 渲染调度策略与预算模型，并把全部 `.cpp` 注册进 `UiUiShell` 的 CMake 目标。
- 不修改 vendored `UiUi/` 核心与 `uiui-overlay/`；全部为 `momui` 组件层新增文件，继续复用官方 `VisualEffectView` / `GlassEffect` / `SpringState` / `IPR SDFLayer`。
- 本轮未新增运行期演示页与 KitGallery 入口，所有新组件当前只完成公共头文件、实现、静态契约测试与构建；**真机未验收**。

## Phase 2：P1 组合组件（`momui/`）

| 组件 | 文件 | 关键能力 |
| --- | --- | --- |
| `SearchFieldView` | `SearchFieldView.{h,cpp}` | 多 scope、防抖可取消（`Timer` + generation 丢弃旧请求）、加载/错误/空态、结果列表、展开弹簧、回调 `onQueryChanged/onScopeChanged/onResultSelected/onCancel` |
| `SelectButton` / `SelectListPanel` | `SelectButton.{h,cpp}` / `SelectListPanel.{h,cpp}` | 单选/多选、分组、禁用、搜索过滤、空态、锚定上/下避让、触发按钮标题同步 |
| `SlideToConfirmView` | `SlideToConfirmView.{h,cpp}` | 轨道 + 拇指、阈值 0.85、松手 `slide` 弹簧回弹、`Idle/Dragging/Pending/Success/Error` 状态机、异步防重复提交与取消恢复 |
| `ActionButtonView` | `ActionButtonView.{h,cpp}` | `onAction(Completion)` 异步状态、pending 防重复点击、`ActivityIndicatorView`、成功/失败重试、可选 `DropletMorph` 图标融合 |
| `AccordionView` | `AccordionView.{h,cpp}` | 标题/副标题、`sizeThatFits` 测量内容高度、单一 `SpringState` 展开、快速连点重定向同一弹簧、可折叠开关 |
| `DateReelView` | `DateReelView.{h,cpp}` | `Date/Time/DateTime`、闰年/跨月天数、min/max、分钟步长、12/24 小时制、ISO 值、滚动吸附回写 |
| `CounterView` | `CounterView.{h,cpp}` | 加减按钮、范围/步长、负数/小数/千分位/自定义格式、旧值滚出新值滚入并从当前进度续跑 |
| `CarouselView` | `CarouselView.{h,cpp}` | 横向/纵向分页、循环自动播放、拖动暂停、侧页缩放/透明度、`PageControl`、前后按钮、离页不重绘玻璃（由页面内容自行保证） |
| `GlassDialogController` | `GlassDialogController.{h,cpp}` | 居中/底部 action sheet 玻璃弹窗、dim 遮罩防穿透、任意 contentView、`TextInputView` 输入、按钮栈、backdrop 关闭 |
| `MenuPresentationAnimator` | `MenuPresentationAnimator.{h,cpp}` | 菜单从锚点 frame 生长/收拢、子项错峰、`AnimatedTransitioning + InteractiveTransitioning`、reduce motion 直接落位 |
| `GlassCardView`（B02） | `GlassCardView.{h,cpp}` | Regular/Clear/Frosted 三种材质、tint、圆角、交互/静态、深浅色 Trait 刷新与自适应开关 |
| `BadgeView`（C04） | `BadgeView.{h,cpp}` | Small/Medium、单色 tone、截断标签、可选 `flowText` 高光扫过（reduce motion 静态） |

## Phase 3：光学与玻璃动效层

- `GlassOptics.{h,cpp}`：静止/按压预设写入 `refraction 6→37`、`bevelWidthRatio 0.42→0.62`、`cornerRadius 26→126`、`dispersion 0.12`、`blurCenter/blurEdge 0.35/2.2`、`rimIntensity 0.04→0.55`、`topReflection 0.3`、`innerShading 0.1`、`causticStrength 0.08`、`shadowOpacity 0.12 / softness 34 / offset 22`；按 DPR 换算并提供 `regular/clear/pressed/pressedClear/frosted` 预设。
- `GlassEnvironment.{h,cpp}`：共享材质环境，`kMinimumRecomputeInterval = 0.2`（5 Hz）；滚动/动画期间暂停自适应重算并沿用缓存，提供观察者与 generation。
- `GlassPressEffect.{h,cpp}`：按压缩放 `0.965`、`motion::press()` 弹簧回弹，仅修改变换不改布局。
- `GlassPullStretch.{h,cpp}`：橡胶带系数 `0.55`，横/纵拉伸与收薄，释放用 `motion::drag()`。
- `DropletMorph.{h,cpp}`：基于 IPR `SDFLayer` + 两个 `SDFElementLayer` 的 smooth-union，水滴融合/分离不裁剪出边界。
- `GlassTextSwap.{h,cpp}`：双 Label 进出场交叉淡入 + 位移，`motion::hoverY()`；reduce motion 直接切换。
- `GlassRevealView.{h,cpp}`：顶部遮罩展开 + 内容透明度，单一 `SpringState`，无额外玻璃背板。
- `SweepTransitionAnimator.{h,cpp}`：四色波带全屏扫过，支持交互转场方法，reduce motion 退化为交叉淡入。
- `ZoomTransitionController.{h,cpp}`：记录源卡片 frame/圆角，present/push 与 dismiss/pop 插值 Hero frame、圆角与 dim，支持交互进度与取消。

## Phase 4：渲染调度策略与预算模型

- `GlassRenderPolicy.{h,cpp}`：
  - 可见区裁剪：`resolveVisibleGlassRect` 计算 `glassFrame ∩ viewport ∩ parentClip` 并向外扩 `blurReach`，隐藏/透明/离屏直接跳过。
  - 背板组预算：`BackdropGroupBudget` 默认上限 `8.0 Mpx` 与屏幕面积 `2.0×`，使用扫描线精确计算并集面积，超限返回 `shouldSplit`。
  - 去嵌套玻璃：`NestedGlassAudit::countViolations` 复用 `GlassPerfSampler::isGlassEffectView` 遍历视图树计数嵌套玻璃。
  - 脏区合并：`DirtyRegionTracker` 支持相交矩形合并与区域上限压缩。
  - 纹理复用：`BlurTextureCache` 以 `style/width/height/scale` 为键做 LRU 命中/淘汰统计。
  - 滚动解耦：`GlassRenderScheduler` 的 `beginScroll/endScroll` 联动 `GlassEnvironment::setScrollActive`，`shouldAnimateAmbientBackground()` 在滚动期间返回 false。
  - 单渲染线程提交：`beginFrame/appendGlassSubmission/endFrame` 拒绝重入并保持提交顺序。
  - 页面预算：`GlassPageBudget` + `evaluate/evaluateSample` 校验捕获 Mpx、捕获次数、draw call、encoder、显存峰值、玻璃层数与长帧占比；默认目标 `maxLateFrameRatio = 0.01`、`maxGlassLayers = 30`。

## 自查与静态验证（本轮结果）

- CMake 已将 23 个 `momui/*.cpp` 加入 `UiUiShell`；Debug/Release native 编译通过（`buildCMakeDebug` / `buildCMakeRelWithDebInfo`）。
- 新增 `UiUiArchitectureRound74Test` 6 条静态契约测试并登记 `REQUIRED_TEST_CLASSES`；JVM 单测 80 个测试类 / 406 条用例（0 failures、0 errors、7 skipped）。
- `run_gates.py --selftest` ALL PASS（含 BH89 正反夹具）；BH88 更新说明不再强绑定笑脸文案；BH85/86/87/88 同步放宽历史文案校验。
- 版本保持 0.4.4 / build 8，构建标识 `UPDATE_BUILD_ID=61e21f29211670c9`；Release APK 22,344,539 B SHA-256 `c55048dec1a8f862711b4797a275256569ea3c7f04a6a3014d0b306dccf0178f`；Debug APK 43,564,901 B SHA-256 `330d37232bbcf8d54e0c21124aab2a9be5abe4ab9094ad8ee99d29980dc36487`。
- 三份更新清单仅本轮 3 条通俗说明，无内部类名/门禁/用例/根因/日志/真机字样。
- **真机未验收**：所有新组件的真机视觉、触控手感、键盘避让、转场帧率、120Hz P95 ≤ 8.3ms 与长帧 < 1% 目标均需在小米 15 等真机复核；当前仅有静态契约、JVM 单测、native 编译与门禁证据。
