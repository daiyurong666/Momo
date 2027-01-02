# 第八十轮：安装第七十九轮后整机卡死（`frame can only be set with an identity transform`）

## 现象与日志证据

- 用户安装第七十九轮构建（`build_id=c6a47ebfaa731444`）后反馈「软件卡死」。
- `render.log` 首次出现 `UiUiAndroid: Frame tick failed: frame can only be set with an identity transform` 后，每 8ms 一帧持续失败；随后触摸也报 `Touch dispatch failed: frame can only be set with an identity transform`；发现页模块加载本身已恢复（`app.log` 中 LTX 同步 16869 条、LTX/buygua/one 列表成功），但一次页面切换/点击后帧循环和触摸分发被异常卡死。
- 首次卡死时间线：07:37:57 打开 ONE 模块并成功返回 30 条，07:37:59.831 起连续 tick 失败，07:38:46 起触摸分发同样失败，一直持续到日志末尾。

## 根因

1. `View::setFrame` 顶部要求 `transform() == identity`，否则抛 `std::invalid_argument("frame can only be set with an identity transform")`。
2. 第七十九轮新增了两处非 identity 变换：`PageTransition` 页面进出缩放（0.975 / 0.985）与发现页 `RetainingTapGestureRecognizer::press(bool)` 按压原位收缩（0.965）。
3. `RetainingTapGestureRecognizer::touchesEnded` 原先先调用 `TapGestureRecognizer::touchesEnded` 派发点按回调，回调经 JNI **同步**触发状态更新与页面重建/布局，此时按压视图仍处于 0.965 缩放，布局对该视图（或同一时刻处于页面弹簧缩放中的内容层）调用 `setFrame` 直接抛异常；异常被 `UiUiAndroidHost` 的 tick/touch 外层 catch 吞掉，但 `needsLayout` 等布局标记没有恢复，下一帧又沿同一路径抛异常，形成每 8ms 一次的无限失败循环，界面无帧、无触摸响应，即「软件卡死」。
4. 其余 `setFrame` 调用点（发现页卡片重建、设置页布局、根控制器 `pageContents_` 布局、滚动容器等）在页面/按压弹簧尚未结束时同样可能命中该断言，只靠逐点 `resetPageTransition` 无法覆盖。

## 修复

- `UiUi/Source/Views/View/View.cpp`：`View::setFrame` 遇到非 identity `transform()` 时不再抛异常，改为清除 `interactionBaseTransform_`、`interactionTransforms_`，并把 `outermostLayer()` 的 transform 复位为 `ipr::Transform3D::identity`，然后继续写入 frame；任何按压/页面过渡动画期间发生布局都不会再冻结帧循环。
- `DiscoverSubscriptionPages.cpp`：`RetainingTapGestureRecognizer::touchesEnded` 与 `touchesCancelled` 先调用 `press(false)` 松手回弹，再派发 `TapGestureRecognizer` 点按/取消回调，避免回调内同步重建布局时视图仍处于按下态缩放。
- 保留第七十九轮的 `PageTransition` 弹簧缩放与按压弹簧（`resetPageTransition` 仍在各 `setFrame` 前调用），视觉反馈不回退。
- 新增 `UiUiArchitectureRound80Test` 5 条静态契约单测与 **BH96** 门禁 + 正反夹具；本文件、`GATES.md`、`AGENTS.md`、`BUILD_REPORT.md` 登记。
- 版本保持 `versionName 0.4.4` / `versionCode 8`（用户未要求滚动版本），按新源码指纹重建。

## 验收边界

- 静态/JVM 单测/门禁通过；**真机未验收**：当前环境无真机、无模拟器、无 `/dev/kvm`，安装新构建后的页面切换、发现页点击、持续滑动与触摸响应需真机复测。
