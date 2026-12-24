# MOM Android 更新通道

本目录为 MOM Android 版独立更新通道，**不修改仓库根目录 iOS 使用的 `MOMUpdate.json` / `ReleasePlan.json`**，避免破坏 iOS 更新链路。

- 最新版本：0.28.0（build 28）
- 更新清单：android/MOMUpdate.json
- Release：[android-v0.28.0](https://github.com/daiyurong666/Momo/releases/tag/android-v0.28.0)
- APK：https://my.feishu.cn/file/Kd1mbMM1OoRrXkxsfUmc90FN66e
- 源码 ZIP：https://my.feishu.cn/file/Loq1brR9loExUIxYajScZ8eH6Vf
- 验收报告：https://my.feishu.cn/file/LBR5b7xZaoMeAGxMZsZcoNJv6kd
- APK SHA-256：`12840426df8fb23443b952b990cf23ff6a7ea13e42e79482f7df88e81de49eea`
- 源码 ZIP SHA-256：`827ee5f4903fe0837a4271c07603e6318339dff13bd262ba8e40d876d25db0f7`

## 更新内容

MOM Android 0.28.0（build 28）更新内容：
1. 修复真机闪退：根据 0.27.0 真机异常记录定位 FrameLayout.onMeasure 的 LayoutParams 类型转换问题，重写视频叠加层尺寸更新逻辑，保留 FrameLayout 自身的布局参数，播放器区域显示和切换不再触发崩溃。
2. 新增本地日志与崩溃文件夹：运行日志、Java 异常与原生崩溃分别保存在 MOM/Logs、MOM/Crashes，并在 Android 10 及以上同步到文件管理器可直接查看的 Download/MOM/Logs 与 Download/MOM/Crashes。
3. 完善崩溃留存与诊断：崩溃记录按时间戳归档，保留最近 40 份并继续在下次启动弹窗提示；设置页新增文件夹路径卡片，诊断 ZIP 自动收集日志与崩溃文件。
4. 保持单一 arm64-v8a 包体，Release 约 17.3 MB；新增静态检查防止通用 MarginLayoutParams 再次赋给内容视图。
5. 已通过 Release/Debug 构建、静态检查 8/8、host 单测、Peach 网关 64 项与过门 JS 单测；当前构建环境无 adb/模拟器/binder，真机启动与播放器交互验收未执行，请安装后确认。

## 验证边界

- 已执行：静态检查 8/8、host 单测、Peach 回环网关 64 项、过门 JS Node VM 单测、Release/Debug 构建、16 KB ELF 对齐、zipalign 与 apksigner 校验。
- 未执行：当前执行环境无 adb 设备、无 `/dev/kvm`、宿主无 `CONFIG_ANDROID_BINDER_IPC`，真机/Waydroid/Android 模拟器安装启动、播放器区域更新、页面交互与 MediaPlayer 首帧均未真机验收。
