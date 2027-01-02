# 第七十六轮：LiquidDroid 对标九项提升（Round 76）

> 日期：2027-01-01 · 版本：0.4.4（build 8，默认不滚动版本） · 门禁：BH91

## 目标与边界

按用户要求，对 LiquidDroid 对比表中除最后三项（演示与文档、测试与性能、Material3 兼容层）之外的九项进行提升：

1. 玻璃效果核心
2. 玻璃样式
3. 全局主题与背板
4. 基础控件
5. 取色与日期时间
6. 文字编辑
7. 列表与导航
8. 页面骨架
9. 玻璃动效

本轮只做 C++ `momui` 组件库增强、组件演示页接入、静态契约单测与门禁；不引入 Jetpack Compose 或 Rust/Rune 运行时。所有真机视觉/手势/性能项未真机验收（本环境无设备、无模拟器、`adb devices` 为空）。

## 九项落地对照

| 序号 | 项目 | 本轮落地 | 证据/文件 |
| --- | --- | --- | --- |
| 1 | 玻璃效果核心 | 新增 `GlassSizeRecipe` 与 `makeTieredGlassSurface`，把折射、色散、rim、顶部反射、焦散、投影参数折入 `uiui::GlassOpticOverride`；新增接触光模型 `GlassContactLight`（10Hz 快起 / 2Hz 慢落） | `momui/GlassRecipeKit.{h,cpp}` |
| 2 | 玻璃样式 | 新增 `GlassSizeTier` 四档：Small / Medium / Large / ClearLarge，分别给出圆角与光学配方；ClearLarge 使用 Clear 玻璃基材 | `GlassRecipeKit.{h,cpp}` |
| 3 | 全局主题与背板 | 新增 `GlassSettings`（触感开关/强弱、扩散倍率 0.5–1.5、降低透明度并同步 `GlassEnvironment`）；新增 `GlassBackdropHost`（内容层 + 玻璃覆盖层 + 低频环境样本提交 `submitAmbientSample`） | `GlassRecipeKit.{h,cpp}` |
| 4 | 基础控件 | 新增 `ColorWellView`、`ColorPickerPad`、`ColorPickerView`、`SearchTokenView`、`PullToRefreshView`、`SwipeRowView`；复用 `Control`/`Button`/`Slider` 现有交互 | `ColorPickerView.*`、`SearchTokenView.*`、`ListInteractionViews.*` |
| 5 | 取色与日期时间 | `ColorPickerView` 使用 IPR `GradientLayer` 合成 HSV 二维取色板与色相滑杆；`ColorWellView` 为色块入口；新增 7×6 `CalendarView`（闰年/月天数/最小最大日期钳制/翻月）；新增 `MonthYearPickerView`（年+月双列）；新增 `DurationPickerView`（Countdown 时/分与 Timer 时/分/秒统一为总秒数） | `ColorPickerView.*`、`CalendarView.*`、`DateTimeExtra.*` |
| 6 | 文字编辑 | `SearchTokenView` 支持令牌去重、添加/删除/清空/包含判断、查询文本与令牌变化回调；`FloatingSearchView` 由玻璃胶囊点击展开为 `SearchFieldView`，取消后收起 | `SearchTokenView.{h,cpp}` |
| 7 | 列表与导航 | 新增 `PullToRefreshView`（`PanGestureRecognizer` 下拉、阈值触发、`beginRefreshing/endRefreshing`）；`SwipeRowView`（横向 Pan 揭示、半宽/速度吸附、操作后自动收起）；`GlassDockView`（单层玻璃浮动 Dock + 选中指示）；`GlassTabHost`（标签栏 + 内容切换） | `ListInteractionViews.*`、`GlassPageSkeleton.*` |
| 8 | 页面骨架 | 新增 `GlassToolbarView`、`GlassScaffoldView`、`GlassListPageView`（工具栏/底部栏/内容区/列表行骨架），并统一使用尺寸分层玻璃 | `GlassPageSkeleton.{h,cpp}` |
| 9 | 玻璃动效 | `GlassPressEffect` 接入 `GlassContactLight`，按压快速起亮、松手慢衰减；`isRunning()` 覆盖接触光弹簧；尺寸分层玻璃与页面骨架统一复用光学参数 | `GlassPressEffect.{h,cpp}`、`GlassRecipeKit.*` |

## 组件演示页接入

`ComponentShowcaseView` 新增第七十六轮演示区：`ColorPickerView`、`CalendarView`、`SearchTokenView`、`FloatingSearchView`、`MonthYearPickerView`、`DurationPickerView`、`GlassDockView`、`GlassListPageView`。入口仍为设置 → 更新与诊断 → 组件演示。

## 验证与门禁

- 静态契约单测：`app/src/test/java/com/hzs/mo/ui/UiUiArchitectureRound76Test.kt`，覆盖 CMake 注册、九项组件/API 存在性、`GlassPressEffect` 接触光接入、演示页接入与文档登记。
- 门禁：`tools/gates/run_gates.py` 新增 `BH91`（`round76_liquiddroid_nine_row_upgrade_contract`）。
- 构建：Debug/Release 构建、JVM 单测、`run_gates.py` 结果见 `docs/BUILD_REPORT.md` 第七十六轮记录。
- 真机未验收：颜色/日历/滚轮/搜索令牌/页面骨架视觉与触摸手势、下拉刷新与左滑操作真机手感、接触光实际观感均未在真机验证；本环境无设备、无模拟器（无真机）。

## 未覆盖/后续项

- LiquidDroid 的 Compose Material3 兼容层、Rust/Rune 整运行时、32 页 gallery 与外部基准工具不在本轮范围。
- 搜索令牌多行换行瀑布流、跨行拖拽重排列表、取色吸管等可在后续轮次继续补齐。
