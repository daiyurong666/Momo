# 第六十二轮：控件默认前景色与快捷入口图标字号修复（BH76）

## 背景

用户提供三张真机截图并要求核查全部代码、举一反三修复同类问题：

- **图1**：发现页 JAV 首页六个快捷入口（全部榜单 / 精选专栏 / 神作榜 / 女优榜 / 4K专区 / 片商榜）图标偏小、文字偏大。
- **图2**：视频时间线顶部「分类」「日历」胶囊按钮及右侧账号胶囊图标文字偏灰，未使用默认前景色。
- **图3**：详情页「播放」按钮与下载图标偏灰，深浅模式下可读性不足。

## 修复内容

1. **快捷入口（图1）**：`rebuildJavModule` 的每个快捷卡片改用 `mom::layout::visual(22.0)` 图标（原 13pt），文字改用新增的 `mom::design::compactSystemFont(10.0, Semibold)`（真实 10pt 紧凑字号，仍乘系统 `userFontScale` 并限幅 7–24pt），图标与文字按卡片高度整体垂直居中。
2. **胶囊按钮（图2）**：`makePillButton` 未选中态文字与图标由 `Color::secondaryLabel()` 恢复为 `Color::label()`（深浅模式自适应），选中态文字 `Color::label()`、图标保留 `adaptiveAccent`；覆盖发现/订阅所有分类、日历、重试、加载更多、返回首页、专区、评分等调用。
3. **详情操作行（图3）**：ONE 详情「播放」胶囊随 `makePillButton` 恢复默认前景；下载图标移除 `setAlpha(0.4f)` 压暗，始终使用 `Color::label()`，是否可点仍由 `downloadHit` 手势控制。
4. **举一反三**：
   - 日历弹层日期按钮未选中文字由 `secondaryLabel` 改为 `Color::label()`；
   - ONE 账号面板「返回账号」文字按钮改为 `Color::label()`；
   - 设置页 Sheet 关闭 X 图标由 `secondaryLabel` 改为 `Color::label()`；
   - 快闪识图结果关闭 X 图标由 `secondaryLabel` 改为 `Color::label()`；
   - 识图搜索清除图标与候选未选中指示由 `tertiaryLabel` 提升为 `secondaryLabel`；
   - 筛选菜单与订阅频道菜单选中对勾由固定 `hexColor` 改为 `Color::systemBlue()` / `adaptiveAccent`，保证深浅模式自适应。

## 门禁

新增 BH76 `round62_control_default_color_quick_icon_font`（正反夹具）：校验紧凑字号辅助、快捷入口 22pt 图标 + 10pt 字号、`makePillButton` 默认前景、ONE 下载不再压暗、设置/快闪/识图关闭清除控件颜色、固定色选中对勾清除、文档登记。

## 验证边界

静态检查 + JVM 单测 + 三大门禁 + Release 构建；**真机未验收**（浅色/深色模式下的快捷入口比例、胶囊按钮与详情播放/下载按钮观感、系统大字号下快捷入口文字需真机复核）。
