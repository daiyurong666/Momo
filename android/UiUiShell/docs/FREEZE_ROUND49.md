# 第四十九轮：发现页卡死修复（LTX 同步锁外移 + 加载动画 + 网格窗口化）

## 日志定位

用户 2026-12-29 16:43 上传的 `app.log` / `render.log`（真机 `build_id=0292801013ddc76c`，0.4.4 build 8）显示：

- `16:41:31` 打开 LTX，`16:41:41` 才返回「发现列表成功 ltx/ p1：60 条 10427ms」，耗时与 `LTX 同步失败` 完全重合；期间 `render.log` 只出现 1 帧，`Perf: SUMMARY` 窗口仅 0.4 fps，用户看到的就是「点开模块后卡死 10 秒」。
- `16:41:16` 打开买瓜失败等待 6108ms、`16:41:52` 打开 JAV 过门失败等待约 16s、`16:42:20` 打开 ONE 等待 9759ms；等待期间页面只有静态「正在加载…」卡，没有任何动画/帧变化。
- LTX 列表落地后 `setDiscoverState` 触发 `tick=143.74ms`、`ren=90.23ms`、`atl=51.51ms`，随后 `layers=4134`、`GLASS_BACKDROP` 20 组，场景分析与背板重建导致 `SCENE_ANALYSIS` / `UI_UPDATE_LAYOUT` 持续慢帧。

## 根因

1. **LTX 目录锁跨网络同步**：`LtxSource.sync()` 在 `synchronized(lock)` 内执行 sitemap/API 网络请求、分页节流与超时；首次进入 LTX 时 `feed()` 的 `items()` 若早于同步初始化完成，就会在目录锁上等待整个网络同步结束（10 秒以上）。
2. **加载态无动画**：发现页加载卡只是静态文字 Label，UiUi 空闲停帧后等待网络/过门超时期间完全没有帧输出，视觉上等同卡死。
3. **LTX 全量 60 卡常驻**：`rebuildLtxModule` 一次创建 60 张液态玻璃卡（约 4134 层），首次构建触发 143ms 主线程尖峰，滚动时 4000+ 层场景分析持续超预算。

## 修复

- `LtxSource.kt`：`sync()` 仅在入口检查/设置 `syncInFlight` 与 `finally` 复位两处持有短锁；目录读取、网络同步、分页节流全部在锁外执行，并发同步快速返回「正在同步目录…」。`applyAndPersist` 在锁内先与当前最新目录做 `mergeItem` 合并（保留同步期间详情补链写入的资源），再原子写盘，避免旧快照覆盖新补链。
- `DiscoverSubscriptionPages.cpp`：
  - 新增 `addLoadingCard`，使用 UiUi 官方 `ActivityIndicatorView`（Medium、`startAnimating()`）驱动持续帧动画，接入通用发现加载、JAV 首页、LTX 专区与模块通用加载态；
  - LTX 网格改用 `LtxCardSlot` 空 View 占位保持滚动高度，仅在视口上下各 0.35 屏范围内挂载真实玻璃卡片，离屏卸载；滚动回调合并到 `deferOnOwner` 调度，重建/布局后同步窗口。卡片本身仍使用 `makePageGlassCard`，UiUi 液态玻璃不降级；动态背景保持已删除。

## 验证

- 静态：`./gradlew assembleDebug assembleRelease testDebugUnitTest`、BH62 正反夹具、三大门禁族全部通过（见 `docs/BUILD_REPORT.md` 与 `../gate_round49_full.log`）。
- 未做真机 A/B 性能测量；真机流畅度、加载动画观感、LTX 快速进入与滚动窗口切换、慢网/过门失败场景均为**真机未验收**。
