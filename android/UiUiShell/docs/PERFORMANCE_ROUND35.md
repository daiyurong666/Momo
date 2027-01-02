# MOM-Android 第三十五轮性能优化记录（120 Hz · 液态玻璃保真）

## 目标
- 按 **120 Hz** 高刷新率驱动渲染与动画，交互、滚动、弹簧尽可能跑满屏幕刷新率。
- **不牺牲液态玻璃视觉**：保留 `GlassEffectStyle::Liquid` 的边缘折射/色散/高光/按压反馈，不再因为帧耗时或低端设备标记静默降级为 Regular。
- 降低掉帧来源：动态背景背板重采样、设置下载进度整页重建、`render.log` 主线程同步写文件。

## 改动
1. **120 Hz 链路**：`MainActivity` 通过 `preferredDisplayModeId` 选与当前分辨率一致的最高不超过 120 Hz 的显示模式（回退 `preferredRefreshRate`）；`ShellHostView` Android 11+ 调用 `Surface.setFrameRate`；`AndroidHost::setDisplayRefreshRate` 把刷新率写入 `FrameTargetClock::setPreferredInterval`，首帧按 `1/120 s` 推进，不再从 60 Hz 慢慢收敛。
2. **液态玻璃保真**：`GlassPerformancePolicy` 帧预算改为 **8.33 ms**（120 Hz）/ 3 帧轮转池，`throttled` 仅作遥测；保留显式总开关、嵌套透明玻璃与同屏 6 层上限回退。
3. **动态背景 60 Hz 上限**：`AmbientBackdropAnimator` 用 `UpdateLink` 手工推进 4 个 blob，在 120 Hz 屏上每两帧更新一次（**60 Hz**）；页面隐藏 `stop()` 断开 link 并恢复基准帧，后台不再重绘。UI 交互和液态玻璃仍按屏幕刷新率呈现。
4. **设置页下载进度直推**：`SettingsProgressUpdate.isProgressOnly` 判定只有 `updateProgress` 变化时，经 JNI `setSettingsProgress` 原地改更新 Sheet 进度文案与下载按钮标题，不序列化整包、不重建设置页液态玻璃视图树。
5. **渲染诊断异步落盘**：`ShellHostView` 的 `render.log` 改为 256 条有界队列 + 单后台线程批量 `drainTo` 追加，主线程零文件 IO（`app.log` 诊断日志保持 BH48 要求的同步语义不变）。
6. **门禁**：新增 `BH49 performance_120hz_round35` + 正反夹具；BH42 更新为 8.33 ms / 3 帧遥测不降级 Liquid；BH04 登记 `RefreshRatePolicyTest` 6 条、`SettingsProgressUpdateTest` 3 条。

## 静态验证
- JVM 单测、Kotlin/C++ 编译与全量门禁结果见 `docs/BUILD_REPORT.md` 与构建日志。

## 真机验收边界（真机未验收）
当前环境无 adb 设备、无 `/dev/kvm`。以下项目仅完成静态检查与 JVM 单测，**真机未验收**：
- 真机是否实际切到 120 Hz（受系统设置、省电模式、厂商高刷白名单约束）；
- 冷冻帧/掉帧率、GPU 帧耗时与液态玻璃背板重采样收益（需 Perfetto / GPU 帧分析实测）；
- 动态背景 60 Hz 节流与交互 120 Hz 的实际观感；
- 更新下载 Sheet 进度直推的视觉刷新与 CPU 占用。
