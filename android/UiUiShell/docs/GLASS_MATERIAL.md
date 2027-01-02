# 玻璃材质记录（第五十五轮定稿：只使用 UiUi 官方材质）

## 决策
保持 **UiUi 为唯一 UI 框架与玻璃渲染入口**，不引入 LiquidDroid 运行时、Compose 或 Rune；只使用 UiUi 官方 `GlassEffect`（`GlassEffectStyle::Regular` / `Clear`）与官方 IPR Vulkan 管线参数。第二十八轮至第五十四轮从 LiquidDroid 借鉴并合入的自定义液态玻璃参数与扩展已在第五十五轮全部移除，页面只通过 UiUi 官方材质 API 创建玻璃。

## 本轮移除的 LiquidDroid 衍生参数与扩展
- IPR：删除 `kGlassFlagLiquid`、`evaluateLiquidEdgeBand`、`hasLiquid`、`liquidGain` 及 `GlassBackgroundInputs::liquidGlass`，`GlassBackgroundRender.cpp/.h`、`GlassBackgroundFilter.cpp`、`GlassBackgroundInputs.h`、`Glass.frag` 全部还原为 IPR 上游 HEAD。
- UiUi：删除 `GlassEffectStyle::Liquid = 2`、`GlassVariant::Liquid`、`resolveLiquid`、`continuousCorners`、`liquidGlass`、自定义透镜/色散/高光配方；`GlassMaterialProvider.*`、`GlassLayers.cpp`、`GlassGroupView.cpp`、`VisualEffectView.cpp`、`TabBar.*`、`SegmentedControl.*`、`GlassEffect.h`、`CMakeLists.txt` 全部还原为 UiUi 上游 HEAD。
- 删除 `UiUi/Source/Glass/GlassPerformancePolicy/` 目录（并发层数上限 6、低端回退、嵌套回退、120Hz 遥测与 `MOM_LIQUID_GLASS` 开关）。
- `FlexInteraction` 仅保留接触光晕视图池化性能优化，删除 `FlexGlowConfiguration::liquidGlass` 与冷色接触光/高饱和分支；`UiUiShell/uiui-overlay` 与 `UiUi` 保持一致。
- App 层：`DiscoverSubscriptionPages.cpp` 删除 `makeLiquidGlassCard`，所有卡片统一走 `makeGlassCard`（默认 `GlassEffectStyle::Regular`）；`FlashPageView.cpp`、`StoragePermissionPromptView.cpp/.h` 的玻璃表面改回 `Regular`；`ShellRootViewController.cpp`、`SettingsPageView.cpp` 删除 `setGlassEffectStyle(Liquid)` 调用；`UiUiShell.cpp`、`UiUiNative.java`、`UiUiShellHost.kt` 删除 `setGlassLiquidEnabled`/`glassPerfSnapshot`/`liquid_material_enabled`。

## 上游检查
- 2026-12-30 对 vendored 仓库执行 `git ls-remote`：UiUi 上游 `main` 为 `02fb4205e49ebdb05eb595f1b6b293a667ec7e55`，IPR 上游 `main` 为 `76ece46c9291313af4d88670a339e20ab226c6bd`（均仅 main 分支、无新标签）。
- vendored UiUi 与 IPR 的 HEAD 与上述上游提交一致，**当前没有更新可拉取**；材质相关文件已与该 HEAD 逐字节对齐，仅保留与材质无关的 Android 宿主、图片解码、帧调度修复与性能优化本地改动。

## 现行材质 API
- `enum class GlassEffectStyle : int { Regular = 0, Clear = 1 };`
- `enum class GlassVariant { Regular, Clear, Control, Slider };`
- `GlassEffect::effectWithStyle(style)` + `setInteractive(bool)`；页面玻璃卡、ONE 播放器控件、快闪、权限弹窗均使用 `GlassEffectStyle::Regular`。

## 门禁与验证边界
- `BH42`（第五十五轮改写）禁止上述 LiquidDroid 衍生符号、要求官方枚举/配方/接口与文档声明，并带正反夹具；`BH68` 登记本轮整改单测与文档。
- 已做：静态源码检查、门禁自检、JVM 单测（宿主机）。
- 未做：真机 GPU 渲染实拍与真机帧耗时验收（当前环境无 adb 设备与 `/dev/kvm`），相关项为**真机未验收**。