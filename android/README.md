# MOM Android 更新通道

本目录为 MOM Android 版独立更新通道，**不修改仓库根目录 iOS 使用的 `MOMUpdate.json` / `ReleasePlan.json`**，避免破坏 iOS 更新链路。

- 最新版本：0.33.0（build 33）
- 更新清单：android/MOMUpdate.json
- Release：[android-v0.33.0](https://github.com/daiyurong666/Momo/releases/tag/android-v0.33.0)
- APK：https://my.feishu.cn/file/WVq0b7v1soZB2Gx5XqlcuKRp66g
- 源码 ZIP：https://my.feishu.cn/file/BrFfbETCVoCpcGx2YZncj8V96PH
- 验收报告：https://my.feishu.cn/file/G8TZbnbFQof82HxSvF5c5Vea6vh
- APK SHA-256：`98b77143882f578145c8d8e0b32a9f9db447af69a42e1fbdc5447981a3bd518b`
- 源码 ZIP SHA-256：`17d164780a0077b7203629b4e81dcc2709e69b60ef277b772f5054323b11ce66`

## 更新内容

MOM Android 0.33.0（build 33）更新内容：
1. 恢复默认背景：动态渐变背景默认关闭，启动即使用深/浅色默认画布，仍可在设置中手动开启。
2. 全量液态玻璃：底栏、开关、按钮、卡片、列表行与搜索框统一升级为真实液态玻璃效果。
3. 适配深浅模式：文字、图标、玻璃填充与品牌强调色随系统深浅色自动切换，浅色模式清晰可读。
4. 改用 Android 原生风格：全局采用系统默认字体，自绘 PNG 与字符图标替换为 Material 原生图标。
5. 对齐 iOS 源码布局：底栏恢复“媒体库 / 快闪 / 发现 / 搜索 / 设置”，补齐独立搜索页、发现页“订阅 / 模块”切换、媒体库翻牌页几何与设置页行高。
6. 修复动态背景关闭后顶部与内容区底色不同步的问题。

## 0.33.0 整改说明

- 默认背景：`SettingsStore::dynamicBackground()` 默认改为 `false`，深色画布恢复 `#17171C`、浅色恢复 `#F7F4F1`；动态背景开关保留在设置页。
- 液态玻璃：新增 `MomGlassView` / `MomGlassControl` / `MomGlassButton`，统一使用 UiUi 原生 `VisualEffectView + GlassEffectStyle::Regular`；按钮、卡片、列表行、分组容器与搜索框全部接入。
- 深浅模式：文本、次级文本、玻璃填充改为动态语义色，强调色统一为品牌红 `#C70A3C`；根视图、底栏与开关选中态同步。
- 原生字体与图标：字体映射到 `Typeface.DEFAULT`；新增 `scripts/generate_material_icons.py`，从 Material Filled SVG 生成 52 个 96×96 图标与底栏精灵模板，替换自绘 PNG 和字符图标。
- 源码等价布局：底栏顺序恢复 `Library / Flash / One / Search / Settings`；新增独立 `SearchPageController`；发现页新增“订阅 / 模块”52pt 玻璃胶囊；媒体库翻牌页 Hero 520pt、`立即开抽` 200×50；设置行高 56pt、任务行 62pt。

## 验证边界

- 已执行：Release 构建成功；`scripts/static_checks.sh` 8/8 通过（含 momcore 单测、UiUi-only 扫描、16KB ELF、zipalign、单 ABI、Peach 网关 64 项、构造期守卫/禁 GradientLayer/诊断入口、gate JS 单测）；APK Manifest 版本 `0.33.0 / 33`、单 ABI `arm64-v8a`、启动入口核验通过。
- 未执行：当前执行环境无 adb 设备、无 `/dev/kvm`；真机启动、液态玻璃真实渲染与滚动性能、系统深浅模式切换、发现/搜索页输入与跳转、宿主机全页面构造回归均未验收。
