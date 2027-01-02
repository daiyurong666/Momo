# vendored UiUi 覆盖文件（第四十四～四十六轮 / 第七十轮）

> **第七十轮（2026-12-31）UiUi 全局弹簧统一补齐**：`uiui-overlay` 现已覆盖所有被本轮修改的 vendored UiUi 运行时文件（`include/` 与 `Source/` 共 29 个，含 `Animation/ViewAnimation`、`Views/Button`、`Views/ScrollView`、`Views/SegmentedControl`、`Views/HomeGrabber`、`Views/PageControl`、`Views/ProgressView`、`Views/VisualEffectView` 及 `Interactions/FlexInteraction` 等）。这些文件与 vendored `../UiUi` 逐字节一致，由 `BH85` 门禁校验；`AnimationCurve`、`ViewAnimation::progress` 与 `evaluateCubicBezier` 已从 UiUi 运行时源码移除，统一改为 `uiui::Spring` / `SpringState`。修改 vendored UiUi 任意文件后必须整文件复制到本目录，否则 BH85 失败。


本目录按 sibling `../UiUi` 框架根目录的相对路径保存修改过的完整文件（整文件覆盖即可）：

- `include/UiUi/Interactions/FlexInteraction/FlexInteraction.h`
- `Source/Interactions/FlexInteraction/FlexInteraction.cpp`
- `External/IPR/Source/Core/Rendering/SceneSnapshot.h`
- `External/IPR/Source/Core/Rendering/SceneSnapshot.cpp`（第四十四轮重建原因/层级事件 + 第四十六轮零变更帧快速路径与驻留图层缓存）
- `External/IPR/Source/Core/Rendering/FrameBuilder.h`（第四十六轮栅格排除列表复用缓冲）
- `External/IPR/Source/Core/Rendering/FrameFilters.cpp`（第四十六轮复用 rasterExcludedNodes_）
- `External/IPR/Source/Core/Rendering/FrameBuild.cpp`
- `External/IPR/Source/Core/Rendering/FrameMetrics.h`
- `External/IPR/Source/Core/Rendering/FrameMetrics.cpp`
- `External/IPR/Source/Core/Rendering/FrameBackdrops.cpp`
- `Platform/Android/UiUiAndroidHost.cpp`

把本目录内容覆盖到 UiUi 根目录后，再构建 `MOM-Android`（原 UiUiShell）工程即可复现修复。
