# 第六十三轮：全项目交互控件图标与文字前景色审计与修复

## 背景

针对图1、图2、图3 所反映的控件前景色与可读性问题，用户在第六十二轮修复后继续要求：核查本项目全部图标及文字代码（全项目审计），找出仍不满足「按钮中的图标文字恢复默认颜色、浅色/深色模式自适应可读；榜单快捷入口图标放大文字缩小」要求的同类问题。本轮对全部 5 个 UI 源码文件（`DiscoverSubscriptionPages.cpp`、`SettingsPageView.cpp`、`FlashPageView.cpp`、`FlashRecognitionOverlay.cpp`、`StoragePermissionPromptView.cpp`）逐项审计交互控件，而非只改用户截图三处。

## 审计口径

- **交互控件**（按钮、胶囊、可点击行/卡片、输入框、搜索框、候选行、日期/选集/章节按钮、弹层操作键）：未选中态文字与图标一律 `Color::label()`（自动随浅色/深色模式切换）；选中态图标保留自适应强调色；禁用态只关闭交互，不以低透明度或 `tertiaryLabel` 压暗。
- **实心强调按钮**（白字红/蓝/紫底）：底色统一 `accentControl(accent)`（不透明且保证白字对比度 ≥ 4.6:1），文字与图标统一 `Color::white()`，不再叠加 0.82 / 0.86 / 0.92 透明度。
- **输入占位文字**：统一系统占位语义色 `Color::placeholderText()`，已输入文字为 `Color::label()`。
- **非交互补充信息**（卡片副标题、简介正文、列表尾注、筛选菜单标题、弹窗说明、设置行副标题）：保留 `secondaryLabel` / `tertiaryLabel` 的信息层级；列表右侧可点行内的值文字按交互文本恢复 `Color::label()`。

## 本轮发现并修复的问题

### 发现 / 订阅 / ONE / LTX / Hub（`DiscoverSubscriptionPages.cpp`）

| 位置 | 问题 | 修复 |
| --- | --- | --- |
| ONE 详情播放按钮（无视频态） | 仍执行 `setAlpha(0.4f)` 整钮压暗，与图3同类 | 删除压暗，禁用仍由点击逻辑拦截 |
| ONE 详情章节标题（可点） | `secondaryLabel` | `Color::label()` |
| 通用详情圆形按钮（喜欢/线路/磁力/下载）文字 | `secondaryText()`（primary 0.62） | `Color::label()` |
| 通用详情主播放按钮 | `accentControl(accent).withAlphaComponent(0.86f)` + 副标题白色 0.92 | 不透明 `accentControl(accent)` + 纯白副标题 |
| 黄果短剧播放按钮 | `hexColor(accent, 0.86f)` + 副标题白色 0.82 | 不透明 `accentControl(accent)` + 纯白副标题 |
| 黄果选集选中格 | `adaptiveAccent(accent)`（浅色对比不足 4.6:1） | `accentControl(accent)` |
| LTX/115 云播按钮 | 副标题 `running ? label : secondaryLabel`，箭头 `tertiaryLabel`，图标/进度固定 `hexColor` | 副标题/箭头 `Color::label()`，图标/进度 `adaptiveAccent(color)` |
| 搜索栏（发现、LTX 专区、模块列表、Hub 来源） | 放大镜与清除 `Xmark` 用 `secondaryLabel`，占位用 `tertiaryLabel` | 图标 `Color::label()`，占位 `Color::placeholderText()`；动态刷新同步 |
| ONE 账号面板 | 忙碌时图标转 `tertiaryLabel`；手机号/密码标签 `secondaryLabel`；登录键禁用 `tertiaryLabel` | 图标保持 `adaptiveAccent`；标签/登录文字 `Color::label()`；占位 `placeholderText()` |
| 115 Cookie 输入行 | 标签 `secondaryLabel`，占位 `tertiaryLabel` | 标签 `Color::label()`，占位 `placeholderText()` |
| 详情页标签 chip 与正文 | `label` 叠加 0.88 / 0.92 透明度 | 恢复 `Color::label()` |
| 播放器控件浮层 | 字幕状态、网速标签白色叠加 0.82 | `Color::white()` |
| Hub 目录「已安装」胶囊 | `secondaryLabel` | `Color::label()` |
| 导入订阅按钮 | 禁用文字 `tertiaryLabel` 且禁用态不显示图标并存留错位 | 文字/图标均始终显示；可导入时纯白，禁用时 `Color::label()`，布局始终含图标位 |
| 导入 URL 输入行 | 空值占位 `tertiaryLabel` | `Color::placeholderText()` |

### 设置（`SettingsPageView.cpp`）

- 可点击设置行的右侧值文字（初始与动态更新）由 `secondaryLabel` 改为 `Color::label()`；标题、开关、操作胶囊本身保持默认前景。行副标题保留 `secondaryLabel` 作为说明层级。

### 快闪（`FlashPageView.cpp`）

- 播放器进度面板当前/总时长标签（含空闲态）与顶部「正在加载」胶囊文字由 `secondaryLabel` 改为 `Color::label()`。占位图标/占位文字仍为次级色（非交互占位）。

### 快闪识图浮层（`FlashRecognitionOverlay.cpp`）

- `GlassPill::setEnabled(false)` 不再 `setAlpha(0.45)` + `tertiaryLabel`，改为保持 `alpha=1.0` 与 `Color::label()`。
- 顶栏按钮（取消/跳过等）禁用态由 `tertiaryLabel` 改为 `Color::label()`。
- 候选番号行相似度值、未选中单选圆圈由 `secondaryLabel` 改为 `Color::label()`（选中仍 `systemBlue` 对勾）。
- 搜索放大镜、清除图标、加载更多按钮加载中文案由 `secondaryLabel` 改为 `Color::label()`。
- 失败占位图标与详情页来源说明由 `tertiaryLabel` 提升为 `secondaryLabel`。

### 权限弹窗（`StoragePermissionPromptView.cpp`）

- 标题/取消/确认按钮均为 `Color::label()`，图标 `systemBlue`，无交互前景压暗；仅显隐动画使用整体 alpha。

## 保留为次级色的非交互项（有意）

- 卡片副标题、摘要、简介正文、评论内容、列表尾注、加载/空状态说明、表单说明段落；
- 筛选/频道菜单标题、弹窗说明文字；
- 可点击行右侧的 `ChevronRight` 展开指示符（iOS 标准 tertiary 装饰符）；
- 封面/空状态占位图标与文本；
- 加载旋转指示器默认 `secondaryLabel`。

## 门禁与验证

- 新增 BH77 `round63_full_interactive_foreground_audit`（正反夹具，见 `docs/GATES.md`），扫描上述 5 个 UI 文件与本文档、`BUILD_REPORT.md`、`GATES.md`，断言修复后的关键前景写法存在、旧压暗/次级前景/半透明实心按钮/占位次级色写法消失，并保留非交互尾注次级色以防误删层级。
- BH76 断言同步升级：识图搜索清除与候选未选中指示由“提升为 secondary”升级为“恢复 label”。
- 验证性质：静态检查 + JVM 单测 + 三大门禁 + Release 构建；**真机未验收**（浅色/深色模式、系统大字号下所有按钮/输入/弹层前景观感需真机复核）。

## 未做项 / 风险

- 本轮不调整非交互文字层级，也不改榜单快捷入口的 22pt/10pt 比例（第六十二轮已定，需用户真机观感确认）。
- 没有新增运行期主题单测（C++ 自绘控件以源码门禁 + 构建 + 既有 JVM 单测为准）；真机双主题截图尚未采集。
