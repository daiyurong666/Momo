# 第六十八轮：小米15 设置页花屏根因与修复（BH83，真机未验收）

## 现象

小米15（骁龙 8 至尊版 / Adreno）安装 0.4.4 同版本新构建后，设置主页面的「外观」玻璃卡片区域仍出现花屏：
分段按钮周围出现黑色圆角方块、横向条带和文字重叠（「图标」行被选中行的内容残影覆盖），其余页面正常。
第六十六轮把 Swapchain 从 SAMPLED 改为离屏 frameTarget 的修复没有触及真正的触发链路，因此设置页问题仍复现。

## 根因定位

1. **触发范围唯一**：搜索 `app/src/main/cpp` 后确认，全部业务页面中只有 `SettingsPageView.cpp` 使用了 UiUi 的 `SegmentedControl`，共 5 处（主题、翻牌来源、动态背景风格、刮削源、下载标签页）。
2. **复杂渲染链路**：`UiUi/Source/Views/SegmentedControl` 不是普通控件，其 `ContentView.cpp` 把整行包在 `LayerOutputContent`（`SegmentContentCapture`）里做离屏捕获，
   `LiquidLensView` 在其上叠加 `LiquidLensContentCutout`（`CompositingMode::DestinationOut` 抠洞）、`SelectionContentPortal` 内容回放，以及带位移贴图的
   `contentWarp` / `materialWarp` 图层；`SegmentView` 的选中态又自带 `LiquidLensRestingMaterial` 嵌套 BackdropLayer。
3. **嵌套 backdrop 触发条件**：设置页把上述分段控件放进 `VisualEffectView` 玻璃卡片（外层 BackdropLayer / backdrop group）的 `contentView`。
   `LayerOutputContent` 捕获 + `DestinationOut` 抠洞 + Portal 回放被嵌套在外层玻璃背板的捕获域内；在骁龙 8 至尊版 Adreno Vulkan 驱动上，
   该组合把选中行的捕获内容错误回放到相邻行（产生金属/文字重叠和黑色条带），并把 `DestinationOut` 区域输出成黑色圆角方块。
   第六十六轮只去掉了外层 Swapchain 的采样用途，但这条位于 frameTarget 内部的嵌套 Portal/Cutout 链路仍然执行，所以仍花屏。
4. **其他页面不复现的原因**：资讯/快闪/订阅页面不使用 `SegmentedControl`，只使用普通 `VisualEffectView` 卡片与 `PillButton`，不触发
   `SegmentContentCapture` / `LiquidLensContentCutout` / `SelectionContentPortal` / `DestinationOut` 这条链路。
5. **旧 shield 的不足**：之前的 `shieldSegmentedControlFromMaterials` 只关闭了子孙节点的材质 trait 订阅，避免依赖环崩溃（errorSurface），
   不会关闭 `SegmentedControl` 自身固有的 LayerOutput 捕获、Portal 回放和 DestinationOut 抠洞，因此对花屏无效。

## 修复方案

- 在 `SettingsPageView.cpp` 新增 `SettingsSegmentedControl`（继承普通 `View`）：
  - 普通 `View` 背景轨（`Color::tertiarySystemFill()`，连续圆角）；
  - 半透明纯色选中胶囊 `View`（深色 0.26 白 / 浅色 0.88 白，随 `traitCollectionDidChange` 更新），不使用 BackdropLayer、LayerOutput、Portal、DestinationOut 或内容位移；
  - 每段一个普通 `Label`（13pt Medium/Regular，自适应 label/secondaryLabel 前景）与透明点击命中视图；
  - 保持原 API 语义：`setSegments`、`setSelectedSegmentIndex`、`selectedSegmentIndex`、`setOnChange` 与 `traitCollectionDidChange`。
- 设置页 5 处创建点全部改为 `std::make_shared<SettingsSegmentedControl>()`：主页面主题与翻牌来源、动态背景风格、刮削源、下载标签。
- 删除 `shieldSegmentedControlFromMaterials` 与 `SegmentedControl` 头文件引用；`app/src/main/cpp` 不再包含任何 `SegmentedControl`、`SegmentContentCapture`、
  `LiquidLensContentCutout`、`SelectionContentPortal`、`DestinationOut` 链路。
- 更新说明只保留本轮这一条修复内容（三份 `UiUiShellUpdate.json` 与 GitHub Release 同步）。

## 验证

- 门禁 BH83：静态校验 5 个 `SettingsSegmentedControl` 创建点、删除项、三份更新清单只含本轮 1 条 notes、文档登记；含正反夹具。
- 同步改判 BH13 / BH42 / BH43 / BH65 / BH68：旧 `shieldSegmentedControlFromMaterials` 契约改为要求无透镜 `SettingsSegmentedControl` 且禁止旧 `SegmentedControl` 残留。
- 全量构建、JVM 单测、三大门禁结果见 `docs/BUILD_REPORT.md` 第六十八轮静态验证结果。

## 边界

- **真机未验收**：小米15（骁龙 8 至尊版）设置页实际显示、分段点击切换、深浅模式切换后的选中胶囊颜色、以及 5 处分段控件所在页面仍需安装本轮 APK 真机复核。
- 未滚动版本：保持 0.4.4 / versionCode 8 同版本重建，更新内容仅显示本轮 1 条。
