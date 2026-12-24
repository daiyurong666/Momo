# MOM Android 更新通道

本目录为 MOM Android 版独立更新通道，**不修改仓库根目录 iOS 使用的 `MOMUpdate.json` / `ReleasePlan.json`**，避免破坏 iOS 更新链路。

- 最新版本：0.30.0（build 30）
- 更新清单：android/MOMUpdate.json
- Release：[android-v0.30.0](https://github.com/daiyurong666/Momo/releases/tag/android-v0.30.0)
- APK：https://my.feishu.cn/file/SS1ObVCSOosHcXxihrmcnTNn65U
- 源码 ZIP：https://my.feishu.cn/file/XkaqbezWwo2YRKxN60EciDad65c
- 验收报告：https://my.feishu.cn/file/Symybdb46oFus7xGPIUc0wU762d
- APK SHA-256：`5839e076b41b463b762148a1f847d194ef8bc11f86f00c2dd6384265b1da45c8`
- 源码 ZIP SHA-256：`2892f1fe98951508e0b725b2692377c2abfcfb2e9b2b726ddc16b20a8785c240`

## 更新内容

MOM Android 0.30.0（build 30）更新内容：
1. 全局界面按 iOS 0.10.17 截图重排：应用全屏采用黄绿到紫的动态渐变背景，页面与滚动区域透明，底栏升级为图标加中文标签的五项悬浮胶囊，选中态使用亮青绿色，并在快闪页自动隐藏底栏。
2. 媒体库翻牌页重构：新增大标题与右上角玻璃胶囊“库”入口，三张叠放占位卡改为左蓝、中墨绿、右暗红配色，抽卡按钮居中，继续播放与随机区域改为标题加玻璃卡片的空态与内容布局。
3. 快闪页与视频卡片重排：移除返回、标题、时间、提示和上一首/下一首等旧控件，改为左上角刷新胶囊、右侧静音/收藏/下载/全屏四枚圆形玻璃按钮和左下角闪电按钮，视频区域改为卡片并避开控制区。
4. 发现页与订阅页对齐：发现页改为五条全宽玻璃模块入口卡片；订阅页改为标题加“订阅广场”“导入订阅”并排胶囊，导入弹层支持 Hub JSON、BOX WeBox 与取消，列表行统一为玻璃菜单行。
5. 设置页分组卡片化：按媒体任务、配置、外观、自动化、关于分组展示，每行提供彩色圆角图标块、标题副标题、右侧箭头或开关、分段控件与版本号，保留本地文件夹、缓存管理、诊断导出、过门能力与检查更新入口。
6. 验证与边界：已完成 Debug 与 Release 构建、宿主机单测、8 项静态检查和 64 项 Peach 网关测试，保持单一 arm64-v8a；当前环境无 adb 设备与模拟器能力，真机界面渲染、视频卡片与控制按钮交互尚未真机验收。

## 0.30.0 界面说明

- 对应 5 张目标截图：媒体库翻牌页、快闪页、发现页、订阅页、设置页（长截图）。
- 快闪页因 Android 原生视频 SurfaceView 层级高于 UiUi 控件，视频卡右侧留出约 70pt 控制列、顶部/底部留出刷新与闪电按钮区，确保按钮可见可点。
- 设置页「数据」分组额外保留「本地文件夹」行，用于访问日志、崩溃记录、下载与诊断 ZIP（上一轮用户明确要求，截图本身未含该行）。

## 相对 0.10.17 仍未完全移植

- MOMGoSpeed 仅完成统一下载目录、原子写入与快闪下载接入，尚未实现全套分段队列、HLS 合并入统一队列与断点续传。
- MOMHub 0.10.7 的持久 Cookie Jar、独立 HubSiteAccessView、HubPostDetailView、HubSeriesLinkView、HubWatchStore 尚未逐项拆分移植。
- 快闪识图仍先下载视频后本地截帧，仅新增按当前播放比例优先选帧。
- BOX 线上源、应用图标切换、播放器比例与设置扩展页尚未真机验收。

## 验证边界

- 已执行：静态检查 8/8、host 单测、Peach 回环网关 64 项、过门 JS Node VM 单测、Release/Debug 构建、16 KB ELF 对齐、zipalign 与 apksigner 校验。
- 未执行：当前执行环境无 adb 设备、无 `/dev/kvm`、宿主无 `CONFIG_ANDROID_BINDER_IPC`，真机/Waydroid/Android 模拟器安装启动、动态背景与玻璃卡渲染、快闪视频卡片与控制按钮交互、页面跳转均未真机验收。
