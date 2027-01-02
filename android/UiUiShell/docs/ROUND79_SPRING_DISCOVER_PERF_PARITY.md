# 第七十九轮：页面弹簧动效、发现页打开无反应与液态玻璃流畅度修复

时间：2027-01-02（Asia/Shanghai）

## 用户回传问题

- 页面进入/退出弹簧动效和动画没有生效；
- 发现页模块打开后不加载、没有任何反应；
- 项目只有液态玻璃外观，交互与 iOS 原生不一致（按钮点击原位展开、zoom 返回等）；
- 模拟器/低端机液态玻璃卡顿明显，需要提升流畅度与帧率。

## 根因定位（基于 app.log / render.log）

1. `render.log` 出现 44 次 `UiUiAndroid: Frame tick failed: bad_weak_ptr`，本轮 01:19–01:20 的 5 次模块打开（one/huangguo/ltxSelect/buygua）后 0.4–0.9 秒内各成对出现。
2. `SearchBarView::SearchBarView()` 在派生类构造体内调用 `setBackgroundColor(uiui::Color())`；UiUi `View::setBackgroundColor` 内使用 `shared_from_this()`。`std::make_shared<SearchBarView>()` 尚未完成 weak_this 绑定，因此抛 `std::bad_weak_ptr`，打断 `rebuildModule()` 的加载态/内容重建，导致发现页打开后无反应、内容不刷新。
3. `PageTransition` 只驱动 alpha；`ViewAnimation` 的 lifetime 守卫使用 `shared_from_this()`，任何未共享托管的派生视图进入动画链路都会抛 `bad_weak_ptr`，把整帧更新打断，页面弹簧过渡不可见。
4. 性能日志显示发现页单帧 `bc=21/61Mpx`、`layers=1533`、`GLASS budget=FAIL`、`render encoders exceeded`。每张玻璃卡独立捕获（20+ 次/帧），叠加动态背景每帧改写多个渐变层导致整屏 damage，玻璃背板每帧全部重捕获。
5. 发现页点击控件缺少原地下压反馈；模块切换只有透明度渐变，没有弹簧缩放观感。

## 本轮修复

### 1. 消除 bad_weak_ptr（发现页重建与动画根因）

- `momui/SearchBarView.cpp`：移除构造体内 `setBackgroundColor(uiui::Color())`（View 默认背景透明，无需构造期 self setter）。
- `momui/ComponentShowcaseView.cpp`：同步移除构造期 `setBackgroundColor(uiui::Color::systemBackground())`。
- `UiUi/Source/Views/View/View.cpp`、`UiUi/Source/Animation/ViewAnimation/ViewAnimation.cpp`、`UiUi/Source/Interactions/Interaction.cpp` 及 `uiui-overlay` 镜像：把 `const auto lifetime = shared_from_this();` 改为 `weak_from_this().lock()`；`ViewAnimationState::record()` 对未托管视图（`weak_from_this().expired()`）直接走即时赋值，不建立动画轨道，彻底避免 libc++ 构造期/非共享托管场景抛 `bad_weak_ptr`。

### 2. 页面进入/退出弹簧动效与按压反馈

- `momui/PageTransition.h`：进入用 `animateSpring(0.42, 0.12)` 同时驱动透明度 0→1 与缩放 0.975→1（`pageScaleTransform`）；退出用 `0.28, 0.0` 驱动透明度 1→0 与缩放 1→0.985，完成后复位 transform/alpha 再执行 completion。新增 `resetPageTransition()`，在发现页/设置页/根控制器每次 `setFrame` 前复位，避免 identity-transform 断言。
- `DiscoverSubscriptionPages.cpp`：`RetainingTapGestureRecognizer` 增加 `press(bool)`、`touchesBegan/touchesEnded/touchesCancelled`，按下原位收缩 0.965、松手/取消弹簧回弹 1.0，对齐 iOS 按钮按压缩放反馈；卡片位置与命中区域不变。

### 3. 液态玻璃性能优化（不降级材质）

- `makePageGlassCard` 让发现页页面内容层同风格玻璃卡共享一个视口裁剪的捕获组 `mom.discover.shared`：IPR 把组可见区裁剪在帧范围内（≤1 屏），把 20+ 次独立背板拷贝/滤镜链收敛为少量组捕获；弹层/Sheet 仍走独立 `makeGlassCard`，不影响层叠采样正确性。
- `MOMDynamicBackground`：头部约定 30fps，但 `UpdateLink` 每帧回调都会改渐变层导致全屏 damage；新增 `lastApplyTimestamp_` 与 `kFrameInterval = 1.0 / 30.0` 时间门控，背景视觉不变，玻璃背板重捕获频率减半（高刷屏降至 1/4 以下）。

## 验证边界

- 静态检查：BH95 门禁 + 单测覆盖构造期 self setter、weak lifetime 守卫、镜像一致、弹簧/缩放/复位、按压反馈、背板分组与 30fps 门控、文档登记。
- 构建验收：全量 `assembleDebug/assembleRelease/testDebugUnitTest`（见 BUILD_REPORT）。
- **真机未验收 / 无真机**：本轮环境无 Android 真机与模拟器（adb devices 为空），触感、弹簧观感、低端机帧率与发现页加载完成态需在真机复测；静态门禁与 JVM 单测不等同真机验收。
- 待真机确认项：发现页模块打开后加载态与结果渲染（`bad_weak_ptr` 消除后应恢复重建）、动态背景 30fps 观感、背板共享组后的玻璃层叠效果与帧率、按压弹簧手感。
