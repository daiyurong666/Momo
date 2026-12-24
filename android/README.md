# MOM Android 更新通道

本目录为 MOM Android 版独立更新通道，**不修改仓库根目录 iOS 使用的 `MOMUpdate.json` / `ReleasePlan.json`**，避免破坏 iOS 更新链路。

- 最新版本：0.32.0（build 32）
- 更新清单：android/MOMUpdate.json
- Release：[android-v0.32.0](https://github.com/daiyurong666/Momo/releases/tag/android-v0.32.0)
- APK：https://my.feishu.cn/file/QKQ9bLFxSoKl83xHGHxcse4w6Hh
- 源码 ZIP：https://my.feishu.cn/file/Fy29bbKnRorticxe4oocoQlH6cf
- 验收报告：https://my.feishu.cn/file/W7UcbJKdxocEkdxhWQLcVrYi6wd
- APK SHA-256：`22d062c38964e5a3c97ad99b1a8d14d9f12b986577e0ae0e9ef213fc2421c5fa`
- 源码 ZIP SHA-256：`141fc80f93b8b3d50d044e8a4e451740b9e2c1c1a283ccb155bf0a2dad6cd35b`

## 更新内容

MOM Android 0.32.0（build 32）更新内容：
1. 修复 0.31.0 真机启动仍闪退的高风险点：移除 0.31.0 新增的 IPR GradientLayer 径向渐变（其水平轴为 0 会触发除零并产生异常着色器坐标），动态背景改为在 CPU 上按原配色栅格化生成图片，复用 0.29.0 已验证的普通图片渲染路径。
2. 新增原生启动阶段记录：启动链路的每个关键节点都会写入 trace，发生原生崩溃时自动内嵌到崩溃记录中，便于精确定位最后停在哪一步。
3. 让崩溃记录找得到、发得出：日志同步镜像到手机文件管理器可见的 Download/MOM 目录并改为扁平文件、逐行即时写入；桌面新增独立的“MOM 诊断”入口，即使主程序闪退也能打开，一键分享或复制全部日志。
4. 本次为修复版发布，保留 0.30.0 的界面重排与全部功能；0.32.0 已完成 Release 构建、静态检查与宿主机全页面构造回归，真机启动与页面显示待覆盖安装确认。

## 0.32.0 修复说明

- 0.31.0 修掉了 0.30.0 原型构造期 `std::bad_weak_ptr` 并让启动弹窗显示真实原因，但真机仍闪退；当前怀疑点是 0.31.0 中唯一新增的 IPR 渲染原语 `ipr::GradientLayer`：`blueGlow_` 径向渐变 `start.x == end.x`，`nearX / axisX` 除零生成 inf/NaN，进入 shader 的 `textureLod` 坐标后可能触发 Android 17 GPU 驱动异常。
- 0.32.0 已将动态背景改为 CPU 像素栅格化的 `MomBackgroundImageSource`（保留原配色与两处光晕），通过 0.29.0 已验证的 `uiui::ImageView` 普通图片路径显示；静态检查禁止 `native/momui/src` 再使用 `ipr::GradientLayer`。
- 原生启动链路每阶段写入 `last_native_crash.txt.trace`，SIGSEGV 崩溃处理会把它内嵌进 `last_native_crash.txt`；Java 归档时也会合并上一轮 trace。
- 日志公开镜像改为 `Download/MOM/` 扁平文件（`MOM-runtime.log`、`java-*.txt`、`native-*.txt`、`MOM-日志位置说明.txt`），每追加一行立即刷新；新增独立「MOM 诊断」启动入口（纯 Canvas 绘制、不加载原生库），可查看并分享/复制私有目录中的全部日志。

## 验证边界

- 已执行：Linux 宿主机基于 UiUi + IPR + momcore + momui 的页面回归（shell/library/flash/discover/subs/settings 全页面 `view()` + `viewWillAppear(false)` + `layoutIfNeeded()`，结果 `ALL PAGES OK`）；静态检查 8/8（含禁用 GradientLayer 与诊断入口守卫）；Release 构建、单 `arm64-v8a`、16 KB ELF 对齐、zipalign 与 apksigner 校验；APK Manifest 版本/启动入口核验。
- 未执行：当前执行环境无 adb 设备、无 `/dev/kvm`，0.32.0 真机启动、页面显示、诊断入口与日志分享未真机验收；0.31.0 真机闪退根因尚未被真机日志最终证实。
