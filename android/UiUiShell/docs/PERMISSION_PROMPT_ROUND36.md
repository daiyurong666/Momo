# 第三十六轮：首启「开启文件夹权限」UiUi Liquid 玻璃弹窗

## 问题
安装后首次启动直接跳到系统「所有文件访问权限」全屏设置页，页面观感生硬，与 UiUi 液态玻璃风格割裂。

## 方案
- 新增 native `StoragePermissionPromptView`（`app/src/main/cpp/StoragePermissionPromptView.h/.cpp`），完全由 UiUi 框架绘制：
  - 全屏暗色遮罩（浅色 0.28 / 深色 0.46）+ 居中 320pt 卡片（最宽 `屏宽 - 44pt`）；
  - 卡片使用 `VisualEffectView` + `GlassEffect::effectWithStyle(uiui::GlassEffectStyle::Liquid)`，连续圆角 34，非交互；
  - 52pt 文件夹图标圆底（`SettingsIcons::Folder` + `secondarySystemFill` 圆底）+ 17pt Semibold 标题 + 14pt 说明；
  - 两个 48pt 高胶囊按钮与卡片同层（避免嵌套玻璃回退 Regular）：「稍后再说」为交互态 Liquid 玻璃胶囊，「开启权限」为 iOS 主操作 `systemBlue` 实心胶囊 + 白字；
  - 显示/隐藏使用 `uiui::View::animateSpring` 仅动画 alpha；按钮事件通过回调上报 `open` / `later`；
  - 显示期间覆盖底栏并优先消费返回键（等同「稍后再说」），点击后先隐藏阻断重入再回调。
- `ShellRootViewController` 在 `compactBar_` 之后把弹窗挂在 root 顶层，随根视图铺满全屏；新增 `showStoragePermissionPrompt(payload)` / `hideStoragePermissionPrompt()` 与可选 `StoragePermissionEventCallback` 构造参数（默认空，不破坏既有调用）。
- JNI / 回调链：`UiUiShell.cpp` 新增 `showStoragePermissionPrompt` / `hideStoragePermissionPrompt` 导出与 `notifyStoragePermissionEvent`，`UiUiNative.java`、`ShellHostView.kt`、`UiUiShellHost.kt`、`proguard-rules.pro` 同步声明与 keep。
- Kotlin：
  - `StoragePermissionPromptCopy`（纯 Kotlin）提供 `title=开启文件夹权限`、按 API 区分「系统授权页面 / 系统授权提示」的说明文案、`confirm=开启权限`、`cancel=稍后再说`，以及仅文件访问动作触发的 `shouldPrompt(actions)`；
  - `MomStorage.needsStartupPermissionPrompt(activity)` 判断是否需要弹窗；`requestStartupPermissions(activity)` 保留原系统授权流，只在用户点「开启权限」后调用；
  - `MainActivity` 删除首帧直接调用系统权限流，改为 `window.decorView.post` 调 `showStoragePermissionPromptIfNeeded()`；`storagePermissionEventListener` 处理 `open`（隐藏弹窗并进系统授权）/ `later`（本次会话不再自动弹）；`onResume` 与 `onRequestPermissionsResult` 重新判断（已授权隐藏 / 未授权且未稍后再弹）；不再使用任何 Android `AlertDialog` / `Dialog` / `PopupWindow` 自绘。
- 平台约束：Android 11+ 的所有文件访问权限页是系统页面，应用无法替代；弹窗确认后仍跳到系统授权页面，返回后由 `onResume` 重新判定，已授权则收起弹窗。Android 8–10 仍弹系统运行时授权弹窗。

## 门禁与测试
- BH14 改写为新契约：首帧只弹 UiUi Liquid 权限弹窗，确认后才调用 `MomStorage.requestStartupPermissions`，保留 Manifest 权限与无 Android 自绘弹窗约束。
- BH04 登记 `StoragePermissionPromptTest` 3 条（文案与按钮行、Android 10 系统提示文案、仅文件访问动作触发）。
- 新增 BH50 `storage_permission_prompt_round36`：校验 Liquid 材质、圆角/按钮尺寸、systemBlue 主操作、spring 动画、事件上报、返回键消费、根控制器挂载/布局、JNI/回调/ProGuard/CMake、MainActivity 弹窗流、单测与文档；含正反夹具。
- 版本保持 `0.4.4`（versionCode `8`），未滚动版本。

## 验证边界
- 本环境无 adb 设备、无 `/dev/kvm`：真机未验收。弹窗实际渲染像素、Liquid 玻璃边缘折射/高光、点击与返回键手势、跳转系统所有文件访问权限页后的返回刷新、Android 8–10 系统运行时弹窗返回刷新均未真机复测。

## 第五十八轮变更：恢复 Android 默认系统权限流程
- 按用户最新要求，首次授权文件管理弹窗恢复安卓默认：`MainActivity` 首帧后直接调用 `MomStorage.requestStartupPermissions(this)`。
- Android 11+ 统一打开 Android 系统「所有文件访问权限」设置页；Android 8–10 使用系统运行时权限对话框。
- 移除 `MomVendorPermission`、MIUI/HyperOS 厂商权限管理界面回退与 UiUi 预授权弹窗调度；BH14/BH50/BH69 门禁同步更新。
- 验证边界：静态检查与单测通过；真机未验收。
