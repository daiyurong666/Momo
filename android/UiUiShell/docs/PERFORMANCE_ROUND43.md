# MOM-Android 第四十三轮：删除动态背景全部代码（0.4.4 build 8 同版本重建）

## 用户要求
- 删除动态背景全部代码。
- 保持 UiUi 液态玻璃材质**不允许降级**；120Hz 非硬性要求，按设备实际刷新率运行。

## 本轮改动
1. **删除动画器与背景渲染**：删除 `AmbientBackdropAnimator.h`；移除设置页、发现页、订阅页的 blob 背景创建、布局、主题刷新、可见性启停与 30Hz 节流逻辑；移除发现/订阅 `setActive` 接口及根控制器调用；删除 `GradientImageSource` 与快闪页静态渐变背景。
2. **统一系统纯色背景**：设置页、发现页、订阅页改用 `Color::systemBackground()`，快闪页改用 `uiui::Color::systemBackground()`；深浅模式仍随系统/设置主题切换。
3. **删除设置入口与协议字段**：移除设置页「动态背景」开关、「动态背景风格」入口及样式 Sheet、`SheetKind::DynamicStyle`、`IconName::Wand`；移除 `SettingsPersisted` 的 `dynamicBackground` / `dynamicStyle`、`DynamicBackgroundStyleOption` 枚举、reducer 分支、`SettingsUiState.appearancePayload()` 中的动态背景字段与旧持久化 key 解析（旧数据被安全忽略）。
4. **清理刷新率节流**：移除 `RefreshRatePolicy.AMBIENT_BACKDROP_HZ` 与 `ambientBackdropIntervalSeconds()`，刷新率策略只保留设备自适应目标/降档与同分辨率模式选择。
5. **UiUi 液态玻璃不降级**：本轮只删除动态背景，不触碰卡片 `VisualEffectView` / `GlassEffect::effectWithStyle` 玻璃材质、玩家背板组与 IPR 渲染链路。

## 验证边界
- 静态检查：构建、JVM 单测（含新增 `DynamicBackgroundRemovalRound43Test` 3 条与刷新率上限单测）与三大门禁结果见 `dist/MOM-Android-0.4.4-BUILD_REPORT.md`。
- 真机验收：本环境无 adb、无真实设备，**真机未验收**；需安装 0.4.4 build 8 新包确认设置页无动态背景入口、各页为系统纯色背景且滑动流畅。

## 门禁
- 新增 BH57 `dynamic_background_removed_round43`：检查 `AmbientBackdropAnimator.h` 已删除、C++/Kotlin 无动态背景符号与协议残留、设置/发现/订阅/快闪页设置系统纯色背景、刷新率策略无动态背景节流常量、文档已登记；并新增正反自检夹具。

> 第五十八轮更新：已按用户新要求在 iOS 同款实现基础上恢复动态背景（流动渐变 / 虹彩流光 / 北极光），见 `docs/ROUND58_DYNAMIC_BACKGROUND_LTX_SELECT.md`；本轮文档仅作历史存档。
