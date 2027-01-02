# 第五十五轮整改记录：只使用 UiUi 官方玻璃材质

## 用户要求
- 液态玻璃材质只使用 UiUi 的。
- 引入的另一个液态玻璃开源项目（LiquidDroid）参数不要使用，并检查 UiUi 是否有更新。

## 上游检查结论
- UiUi 上游 `https://github.com/ktiays/UiUi.git`：`main` = `02fb4205e49ebdb05eb595f1b6b293a667ec7e55`（仅 main 分支、无新标签）。
- IPR 上游 `https://github.com/ktiays/IPR.git`：`main` = `76ece46c9291313af4d88670a339e20ab226c6bd`（仅 main 分支、无新标签）。
- vendored `UiUi` 与 `UiUi/External/IPR` 的 HEAD 与上述提交一致，**当前无更新可拉取**。

## 移除内容
- IPR 材质：`kGlassFlagLiquid`、`evaluateLiquidEdgeBand`、`hasLiquid`、`liquidGain`、`GlassBackgroundInputs::liquidGlass`，5 个文件还原到 IPR 上游 HEAD。
- UiUi 材质：`GlassEffectStyle::Liquid`、`GlassVariant::Liquid`、`resolveLiquid`、`continuousCorners`、`liquidGlass`、自定义高光/色散/透镜配方，材质文件与官方 TabBar/SegmentedControl API 还原到 UiUi 上游 HEAD。
- 删除 `UiUi/Source/Glass/GlassPerformancePolicy/`（并发层数上限 6、低端/嵌套回退、120Hz 遥测、`MOM_LIQUID_GLASS`）。
- `FlexInteraction` 删除 `liquidGlass` 接触分支，仅保留光晕视图池化优化；`UiUiShell/uiui-overlay` 两份文件与 `UiUi` 对齐。
- App 层：删除 `makeLiquidGlassCard`、`setGlassEffectStyle`、`setGlassLiquidEnabled`、`glassPerfSnapshot`、`liquid_material_enabled`，所有玻璃表面统一 `GlassEffectStyle::Regular`（UiUi 官方 `GlassEffect::effectWithStyle` + `setInteractive`）。

## 验证边界
- 已做：静态源码检查、门禁自检、JVM 单测、重建 APK 与产物校验（宿主机）。
- 未做：真机 GPU 渲染实拍、真机帧耗时与视觉验收——**真机未验收**（当前环境无 adb 设备与 `/dev/kvm`）。
- 门禁：`BH68` 登记本轮单测、文档与官方材质唯一性；`BH42` 已改写为只允许 UiUi 官方玻璃材质。