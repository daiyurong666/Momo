# MOM Android 更新通道

本目录为 MOM Android 版独立更新通道，**不修改仓库根目录 iOS 使用的 `MOMUpdate.json` / `ReleasePlan.json`**，避免破坏 iOS 更新链路。

- 最新版本：0.27.0（build 27）
- 更新清单：android/MOMUpdate.json
- Release：[android-v0.27.0](https://github.com/daiyurong666/Momo/releases/tag/android-v0.27.0)
- APK：https://my.feishu.cn/file/ZfKSbEmAPoi3I2xEP0gc373c6uh
- 源码 ZIP：https://my.feishu.cn/file/SiYDbtrqHoIP02xG6sdcLhHo6oh
- 验收报告：https://my.feishu.cn/file/XUERbiC5WoTCzyxUr7ZcpxqV6Vh
- APK SHA-256：`7be9dfecb58d3e855cca8b0f8572d4b5bfc29b6609849a78213e33e868b114d4`
- 源码 ZIP SHA-256：`7fcade5dff2b37413ea18ad0cccd7528ad175c26c63d90193c2249bb755da458`

## 更新内容

MOM Android 0.27.0（build 27）更新内容：
1. 安装包恢复单一 arm64-v8a，Release 体积由双 ABI 的 35 MB 回落到约 17.3 MB，并同步收紧静态检查为单 ABI 断言。
2. 冷启动闪退加固：过门 WebView 相关类改为按需加载，冷启动不再触碰 WebView；原生层全部 JNI 入口增加异常兜底，图形表面或渲染会话失败时改为弹出可读诊断说明。
3. 新增本地崩溃诊断：Java 未捕获异常与 native 致命信号会写入应用私有目录，并在下次启动时弹出异常摘要，便于真机定位。
4. 保留隐藏系统 WebView 自动过门（Hentai-Park 风格 Turnstile 点击）、12 小时 Cookie + UA 凭据库、清除联动、过门能力中心与 LTX 自动过门状态。
5. 静态检查 8/8、host 单测、Peach 网关 64 项、过门 JS 单测及 Release/Debug 构建全部通过；当前构建环境无 adb/模拟器/binder，真机启动与交互验收未执行，请安装后确认。

## 验证边界

- 已执行：静态检查 8/8、host 单测、Peach 回环网关 64 项、过门 JS Node VM 单测、Release/Debug 构建、16 KB ELF 对齐、zipalign 与 apksigner 校验。
- 未执行：当前执行环境无 adb 设备、无 `/dev/kvm`、宿主无 `CONFIG_ANDROID_BINDER_IPC`，真机/Waydroid/Android 模拟器安装启动、过门点击、页面交互与 MediaPlayer 首帧均未真机验收。
