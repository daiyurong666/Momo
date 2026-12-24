# MOM Android 更新通道

本目录为 MOM Android 版独立更新通道，**不修改仓库根目录 iOS 使用的 `MOMUpdate.json` / `ReleasePlan.json`**，避免破坏 iOS 更新链路。

- 最新版本：0.31.0（build 31）
- 更新清单：android/MOMUpdate.json
- Release：[android-v0.31.0](https://github.com/daiyurong666/Momo/releases/tag/android-v0.31.0)
- APK：https://my.feishu.cn/file/DwWnbgBhjodPXtxXFm9cwpTC6nf
- 源码 ZIP：https://my.feishu.cn/file/Xa2qb9DsHoxYh0xqNpmcKWQF6ab
- 验收报告：https://my.feishu.cn/file/UTdlbQ7iFoBKZVxCALzc9cNV6ke
- APK SHA-256：`bf9033e59cb509b29d657f5e09b1db55d957de79f6f77b01e7b61888e4097692`
- 源码 ZIP SHA-256：`34861be8f8e30dff083ba34c64b1edaa3086e8f936b26ad6fdad5af640b3d15a`

## 更新内容

MOM Android 0.31.0（build 31）更新内容：
1. 修复 0.30.0 真机启动失败：0.30.0 新增的标题栏、分区标题、居中容器、菜单行与玻璃分组在构造阶段提前触发了 UiUi 的共享所有权检查，导致根界面初始化异常；现已全部改为两段式初始化，媒体库、发现、订阅与设置页组件可正常创建。
2. 启动失败提示不再一律显示“Vulkan 设备不可用”：原生层会回传具体原因（根界面初始化失败 / 原生初始化异常 / 图形宿主创建失败），并同步写入运行日志，便于后续定位。
3. 本次为修复版发布，保留 0.30.0 的界面重排与全部功能；当前环境无真机，0.31.0 已完成构建与静态检查，真机启动与页面显示待覆盖安装确认。

## 0.31.0 修复说明

- 0.29.0 可正常运行，说明设备 Vulkan 驱动与 UiUi Android 宿主可用。
- 0.30.0 的启动失败弹窗是误导性文案：实际根因是 0.30.0 新增的 `MomTitleBarView`、`MomSectionHeaderView`、`MomCenteredHostView`、`MomMenuRowView`、`MomGlassGroupView` 在构造函数中直接调用 `addSubview` / `setBackgroundColor`，而对象尚未由 `shared_ptr` 接管，UiUi 内部 `shared_from_this()` 抛出 `std::bad_weak_ptr`，最终被 `nativeCreateSession` 外层 catch 转成返回 0。
- 0.31.0 将所有构建/背景/子视图挂载迁移到 `initialize()`，由 `create()` 在共享所有权建立后调用；同时新增“构造函数禁止裸调 addSubview / addAction / setBackgroundColor”的静态守卫。
- 启动失败弹窗改为显示真实原生错误；若仍失败，可直接查看弹窗中的“根界面初始化失败 / 原生初始化异常 / 图形宿主创建失败”原因。

## 验证边界

- 已执行：Linux 宿主机 UiUi + momui 复现工程定位 `bad_weak_ptr` 并回归 6 个新增组件 `create()`；静态检查 8/8；Release 构建、单 `arm64-v8a`、16 KB ELF 对齐、zipalign 与 apksigner 校验。
- 未执行：当前执行环境无 adb 设备、无 `/dev/kvm`、宿主无 Android Binder，0.31.0 真机启动、页面显示与交互未真机验收。
