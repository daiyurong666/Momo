# 第六十一轮：Phone / Pad / 折叠屏尺寸分档与自适应布局

## 目标

把发现/订阅/设置/快闪/权限弹窗从「铺满屏幕 + 固定 pt 尺寸」改为统一分档：
- 内容区按窗口宽度限宽并居中（Pad 不再单列横向拉满）；
- 仅缩放标题区、封面圆角、间距、按钮等视觉尺寸；
- 所有按钮保持最小 44pt 触控目标，并与同行元素伸缩；
- 字号通过 `Configuration.fontScale` 真正跟随系统字体缩放；
- 显式适配 Phone / Pad / 折叠屏三类机型与宽度档位。

## Phone / Pad / 折叠屏尺寸分档表

| 机型族 | 判定 | 宽度档 | 窗口宽度 | 内容最大宽 | 左右边距 | 视觉缩放 | 最小触控 |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Phone | 非折叠屏、最短边 < 600pt | Compact | < 600pt | 屏宽 | 16pt | 1.00 | 44pt |
| Phone | 同上（横屏） | Regular | ≥ 600pt | 680pt 居中 | 20pt | 1.00 | 44pt |
| Foldable 外屏 | 折叠屏硬件、最短边 < 600pt | Compact | < 600pt | 屏宽 | 16pt | 1.00 | 44pt |
| Foldable 内屏 | 折叠屏硬件 | Regular | 600–899pt | 760pt 居中 | 20pt | 1.06 | 44pt |
| Foldable 内屏 | 折叠屏硬件 | Expanded | ≥ 900pt | 900pt 居中 | 24pt | 1.10 | 44pt |
| Pad | 非折叠屏、最短边 ≥ 600pt | Regular | 600–899pt | 760pt 居中 | 24pt | 1.08 | 44pt |
| Pad | 同上 | Expanded | ≥ 900pt | 960pt 居中 | 28pt | 1.16 | 44pt |

实现位置：`app/src/main/cpp/MOMLayoutMetrics.h`（`DeviceFamily` / `WidthTier` / `LayoutMetrics` / `metricsForCurrent` / `controlHeight` / `visual` / `cornerRadius` / `contentOffsetX`）。

## 落地点

- 发现 / 订阅（`DiscoverSubscriptionPages.cpp`）：`rebuildContent()` 与 `layout()` 取窗口宽高计算分档并 `setActive`；`layoutW = metrics.contentWidth`，`contentX = metrics.contentOffsetX()`，`content->setFrame({contentX, 0, layoutW, height})`，滚动容器仍全屏宽。181 处页边距改走 `mom::layout::margin()`；封面圆角在 `makeCoverView` 按视觉档缩放；头部返回/刷新按钮 `controlHeight(36)` 保底 44pt 并居中图标；详情主播放行 `controlHeight(56)` / `controlHeight(50)` 保底 44pt，文案与图标随按钮高度伸缩。
- 设置（`SettingsPageView.cpp`）：`rebuild()` 以分档内容宽度调用 `buildPage`，`pageContent` 居中偏移；`scroll` 全屏宽；`PillButton::setFrame` 保底 44pt 并随档位放大；导航返回按钮 44pt 保底；16 处 `kMargin` 改分档边距。
- 快闪（`FlashPageView.cpp`）：`layout()` 设置分档；动作钮 `controlHeight(44)`、中心播放钮 `controlHeight(72)`、胶囊 `controlHeight(40)`、进度面板 `controlHeight(54)`；胶囊与文字统一走 `scaledPointSize`。
- 权限弹窗（`StoragePermissionPromptView.cpp`）：`layoutPrompt()` 按分档缩放卡片宽、内边距、图标与按钮；按钮 `controlHeight(48)`。
- 字体缩放（`MOMDesignTokens.h`）：新增 `setUserFontScale` / `userFontScale` / `scaledPointSize`，`iosSystemFont` 先收敛 iOS 标准字号再乘系统字体缩放（0.85–1.60），并取 0.5pt 步进；解决 UiUi `fontAdjustedForContentSizeCategory` 不作用于 `systemFont` 的问题。
- Kotlin/JNI：`UiUiShellHost.refreshLayoutEnvironment()` 通过 `PackageManager.hasSystemFeature`（`hinge_angle`、`android.hardware.screen.foldable`、Samsung 兼容）识别折叠屏并读取 `Configuration.fontScale`，调用 `UiUiNative.setLayoutEnvironment(handle, foldable, fontScale)`；`MainActivity.onConfigurationChanged` 刷新；native `UiUiShell.cpp` 写入 `mom::layout::setFoldableHardware` 与 `mom::design::setUserFontScale`。

## 门禁

新增 BH74 `round61_responsive_phone_pad_foldable_metrics`（正反夹具）：校验分档表数值、三类机型/宽度档、限宽居中 frame、44pt 下限、字体缩放链路、折叠屏与 fontScale 上报、文档登记。

## 验证边界

静态检查 + JVM 单测 + 三大门禁 + Release 构建；**真机未验收**（Phone/Pad/折叠屏展开合上的真实视觉、系统字体最大/最小档观感、横竖屏切换与折叠屏铰链切换后的布局稳定性需真机复核）。

## 第六十一轮审查修复（D1–D4，BH75）

针对三技能只读审查（性能 / 故障诊断 / 架构）发现的缺陷做原因级修复，版本保持 0.4.4 / build 8 不滚动：

- **D1 头部重叠/越界**：`addHeader` 不再把 `usable` 当整页宽用；新增 `usableRight = margin + width`，刷新按钮 `x = usableRight - navSide`，标题/副标题宽度统一 `usableRight - refreshReserve - titleX`（副标题在显示刷新按钮时同样避让），标题与副标题共用同一宽度基准，`y` 按 `max(navSide, titleH + subH) + 12` 递增。LTX 专区头部同步改用可用区右边界定位返回/更多按钮与文字。
- **D2 系统字号放大裁切**：`MOMDesignTokens.h` 新增 `scaledLineHeight(requested) = ceil(scaledPointSize(requested) × 1.25)`；发现/订阅头部标题与副标题、发现/订阅/LTX 专区/设置主标题、设置副标题与分组标题均按缩放行高设置 frame 与 y 递增；设置页 `RowView::heightFor` 与 `layoutSubviews` 按缩放后的标题/副标题行高动态算行高，`PillButton::setFrame` 重设胶囊圆角与最终高度一致。
- **D3 快闪圆角未随分档**：`GlassIconButton::setFrame` 与 `GlassCapsuleButton::setFrameAt` 每次布局按当前 frame 高度重设连续圆角；`privacyLock_`、`centerPlay_`、`idleCenterPlay` 在 `layout()` / `layoutIdleStage()` 按 `actionSide()/centerPlaySide()` 重设圆角，消除 build 期手机档圆角锁定。
- **D4 底栏标题字体缩放**：`ShellTabTemplates.cpp` 的 3x 模板标题字号取 `10 × userFontScale` 并限幅 8.5–12pt，标题槽位扩至 15pt（y=33..48）；栅格缓存键改为 `tuple<kind, selected, 字号×100>`，系统字号变化不会命中旧位图。
- **门禁**：新增 BH75 `round61_review_fix_header_lineheight_radius_tabfont` 与正反夹具，登记 `docs/GATES.md` 与 `docs/BUILD_REPORT.md`。
- **验证边界**：静态检查 + JVM 单测 + 三大门禁 + Release 构建；**真机未验收**（大字号视觉、Pad/折叠屏圆角与底栏观感、横竖屏/折叠切换需真机复核）。
