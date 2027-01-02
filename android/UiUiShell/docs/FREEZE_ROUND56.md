# 第五十六轮整改记录：REDMI K Pad 2 165Hz + 授权返回卡死 + 小米系统权限弹窗

## 用户要求
- 适配 REDMI K Pad 2 机型的 165Hz 刷新率。
- 首次授权文件管理权限后点击返回软件会卡死，需修复并审视整个授权返回链路。
- 首次授权文件管理权限弹窗调用此机型的系统弹窗，不再进入安卓原生全屏系统设置页面。

## 165Hz 刷新率适配（REDMI K Pad 2）
- `RefreshRatePolicy.MAX_TARGET_HZ` 从 120Hz 提升到 165Hz；同分辨率显示模式里：
  - 面板支持 165Hz 且系统当前档 ≥120Hz（例如 120/144）时目标升到 165Hz；
  - 系统当前 60Hz（省电/手动锁 60）保持 60Hz，不强制拉高；
  - 当前模式高于 165Hz 才降到同分辨率 ≤165Hz 档。
- MainActivity 只在**当前分辨率**的模式集合里计算目标与降档阶梯（165/144/120/90/60），通过同分辨率 `preferredDisplayModeId` 申请 165Hz 模式，不改分辨率、不重建整窗；`Surface.setFrameRate` 轮询按 native 自适应目标同步 165Hz。
- 刷新率计划按 `appliedRefreshPlanKey` 去重：同显示配置 `onResume` 不重复改 `window.attributes`、不重复下发 native。

## 授权返回卡死整改
- `MainActivity` 不再用 `repeatOnLifecycle(STARTED)` 收集 StateFlow（离开前台再返回会重放全部页面状态，触发 render/renderDiscover/renderSettings 大量 JNI 重建与主线程长任务），改为 Activity 创建期单次收集。
- `onResume` 的刷新率应用与 `shellHost.onAppResumed()` 延后到 `window.decorView.post` 下一帧执行，并把 `applyHz / resumeRendering / total` 毫秒耗时写入 app.log 便于真机定位。
- `UiUiHostView` 记录 `lastAttachedWidth/Height`：Surface 尺寸未变的恢复/`onSizeChanged`/`surfaceChanged` 只调用 `onRequestRedraw`，不再重复 `resizeSurface` 重建交换链；新增 `AndroidHost::requestRedraw()`（`setNeedsRedraw + frameScheduled=false + wake`，不 resize）及 JNI `UiUiNative.requestRedraw`，`uiui-overlay/Platform/Android/UiUiAndroidHost.cpp` 与 UiUi 核心逐字节同步。
- `MomStorage.onRequestPermissionsResult` 与权限回调中的存储异步刷新保持在后台单线程，主线程不做目录探测/文件迁移。

## 小米 HyperOS / MIUI 系统权限弹窗
- 新增 `MomVendorPermission`：Redmi / Xiaomi / POCO（HyperOS/MIUI）且 Android 11+ 时 `prefersVendorPermissionPopup=true`。
- 点击 UiUi 玻璃「开启权限」后，小米机型把 `MANAGE_EXTERNAL_STORAGE` 并入系统 `requestPermissions`，优先弹本机系统权限弹窗；不再直接跳 AOSP 全屏「所有文件访问权限」设置页。
- 若 MIUI 框架不拦截该请求、500ms 内立即回调仍未授权，回退到本机 MIUI/HyperOS 权限管理界面（`miui.intent.action.APP_PERM_EDITOR` → `com.miui.permcenter.permissions.PermissionsEditorActivity`，次选 `PermissionAppsEditorActivity`）；只有该机型裁剪了安全中心界面才使用系统标准设置页兜底。
- 应用内 UiUi 玻璃权限说明文案在小米机型改为「调用本机系统权限弹窗完成授权」；其它机型仍显示原系统授权页面说明。

## 验证边界
- 已做（宿主机）：静态契约单测 `PerformanceRound56Test` 5 条、刷新率/权限单测更新、门禁 `BH69` 正反夹具、Debug/Release 构建与全量门禁（以构建日志与门禁报告为准）。
- 未做：REDMI K Pad 2 真机 165Hz 帧率/视觉效果、HyperOS 真实权限弹窗样式与首次授权返回是否卡死的真机复测——当前环境无 adb 设备与 `/dev/kvm`，以上为**真机未验收**。
- 门禁：`BH69` 登记本轮 165Hz 策略、授权返回卡死整改与小米系统弹窗路径；`BH04` 登记 `PerformanceRound56Test` 5 条与刷新率/权限单测数量更新。
