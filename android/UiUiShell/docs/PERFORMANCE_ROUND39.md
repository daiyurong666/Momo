# 第三十九轮：性能分析落到日志 + 液态玻璃不允许降级（安卓）

版本保持 **0.4.4（versionCode 8）**，未滚动版本。本轮两项诉求：

1. 性能分析写入日志：查看 `mom/Logs/render.log` 就能知道卡顿/掉帧原因，不再靠猜；
2. UiUi 框架的液态玻璃不允许降级：撤销第三十八轮发现/订阅卡片的静态轻量玻璃替换，全部恢复 UiUi 原生液态玻璃。

## 1. 液态玻璃恢复（不允许降级）

- `DiscoverSubscriptionPages.cpp`：删除 `GlassSurfaceView` 与 `makeContentCard`，12 个页面/卡片构建函数返回类型恢复 `std::shared_ptr<VisualEffectView>`，全部 `makeGlassCard(...)` 调用恢复（核心滚动卡片 `makeGlassCard(kCardRadius, true)` 5 处），`GlassEffect::effectWithStyle(style)`、`setInteractive(interactive)` 与 `GlassEffectStyle::Liquid` 入口原样保留。
- 保留不改变材质/视觉的实现级优化：IPR 视口裁剪前置、屏外背景/SDF 跳过、帧边界复用缓冲零分配（见 `docs/PERFORMANCE_ROUND38.md`）。

## 2. 常开性能日志（性能日志写入 render.log）

### 2.1 Native 帧级诊断（`UiUi/Platform/Android/UiUiAndroidHost.cpp`）

- `setRecordsFrameMetrics(true)`、`setRecordsGPUTimestamps(true)` 默认开启，**不再依赖 `debug.uiui.frame_log` 系统属性**；`debug.uiui.frame_log=1` 仍保留为逐帧详细日志开关（`IPR_ANDROID_FRAME`）。
- 每帧只做无堆分配的时间戳记录（`tick` 总耗时、`upd` 场景更新、`lay` 布局、`ren` 渲染调用、`acq` 取帧等待、`sub` 提交、`pres` 呈现等待），并按 120 Hz 帧预算 `budget = 1000 / refreshHz`（120 Hz 下 8.33 ms）判断慢帧。
- 慢帧输出 `Perf: SLOW ...`：包含 `cause`（原因枚举）、`dt/budget/tick/missed`、`input`（最近 350ms 是否有触摸/滚轮输入）、各阶段耗时、`ren[cpu ana res atl cmp fin]`、GPU 耗时、`layers=分析/重算/裁剪/被裁剪子树`、`bc` 玻璃背景采样次数与 Mpx、`flt` 滤镜次数与 Mpx、`fld` SDF 场次数与 Mpx、`cm` 圆角遮罩、`draws/inst`、`enc/blt/cmp`、资源池命中/分配/回收、纹理/缓冲分配、显存池 MB；同帧最多每 0.25s 记一条，被抑制条数写在 `sup`，汇总里仍有完整 slow 计数。
- 每 2 秒（且至少 10 帧）输出 `Perf: SUMMARY ...`：`frames/drawn/fps/slow/dropped/input/budget`、tick/upd/lay/ren/acq/sub/pres/gpu 的均值与最大值、玻璃背景/场/滤镜/圆角平均次数、合成 draw 平均次数、窗口内占比最高的 `top=原因(次数)`。
- `cause` 枚举与判定：
  - `MAIN_THREAD_GAP`：相邻帧间隔远大于帧内耗时（主线程在 tick 之外被占住，如 Kotlin 序列化/JNI 重建）；
  - `GPU_BACKPRESSURE_ACQUIRE` / `PRESENT_WAIT` / `SUBMIT_WAIT`：交换链取帧、呈现、提交等待占比高；
  - `UI_UPDATE_LAYOUT`：`upd+lay` 占比高；
  - `GLASS_BACKDROP` / `GLASS_SDF_FIELD` / `GLASS_FILTER`：背景采样、SDF 场、滤镜像素占比高（UiUi 原生液态玻璃真实开销，不允许通过降级材质规避）；
  - `SCENE_ANALYSIS` / `RESOURCE_ATLAS` / `COMPOSE_DRAW` / `FINAL_ENCODE` / `RENDER_CPU`：渲染 CPU 阶段细分；
  - `VSYNC_PACING`：帧内不慢但节奏失配。
- 输出走 `ipr::reportDiagnostic(..., "Perf", ...)` 现有诊断 sink，不新开 JNI；`UiUiShell.cpp` 对 `Perf` 类别使用 `ANDROID_LOG_INFO`，`ShellHostView.onNativeRenderDiagnosticFromNative` 将 `Perf:` 行按 INFO 记录并异步入 `mom/Logs/render.log`。

### 2.2 Kotlin 主线程诊断（`UiUiShellHost.kt` / `ShellHostView.kt`）

- `perfEnd(slot, op, startNanos, extra)`：对主线程 ≥ 8ms 的操作记录 `Perf: APP op=... ms=...`（同一操作 500ms 内最多一条），覆盖 `setShell`、`setFlash`、`setSettings`、`setDiscoverState`、`setSubscriptionState`、`presentFlashFrame`、`presentDiscoverFrame`、`updateDiscoverCover`、`updateSubscriptionCover`。
- 与 native 慢帧对照：若 `Perf: SLOW cause=MAIN_THREAD_GAP` 附近有 `Perf: APP op=setDiscoverState ms=...`，可直接定位为主线程重建页面；若 `cause=GLASS_BACKDROP/GLASS_SDF_FIELD/GLASS_FILTER` 且 `bc/flt/fld` 像素高，则是原生液态玻璃绘制成本，应继续在 IPR 内部优化而不是降级材质。

### 2.3 日志字段速查

| 字段 | 含义 |
| --- | --- |
| `cause` | 掉帧主因枚举（见上） |
| `dt` / `budget` / `tick` / `missed` | 帧间隔 / 帧预算 / 帧内总耗时 / 估算丢帧槽数 |
| `upd` / `lay` / `ren` | 场景更新 / 布局 / 渲染调用耗时 ms |
| `ren[cpu ana res atl cmp fin]` | 渲染总 CPU / 场景分析 / 资源 / 图集 / 合成 / 最终编码 |
| `acq` / `sub` / `pres` | 取帧等待 / 提交 / 呈现等待 ms |
| `gpu` | 最近完成帧 GPU 耗时 ms（`gpuAvail=1` 有效） |
| `bc` / `flt` / `fld` / `cm` | 背景采样 / 滤镜 / SDF 场 / 圆角遮罩次数与 Mpx |
| `layers` | 分析图层 / 重算 / 裁剪 / 被裁剪子树 |
| `pool` / `tex` / `buf` | 表面池命中/分配/回收 / 纹理分配 / 缓冲分配 |
| `Perf: SUMMARY` | 2 秒窗口均值/峰值与最高占比原因 |

## 3. 验证与门禁

- 新增 BH53 `performance_logging_round39` 及正反夹具：校验 FrameMetrics/GPU 时间戳默认开启、慢帧与 2 秒汇总格式、cause 枚举齐全、0.25s 节流、Perf 诊断类别与 INFO 优先级、Kotlin 主线程 8ms/500ms 计时与全部接入点、本文档与 `GATES.md` 登记。
- BH52 改判为「禁止静态降级 + 保留 UiUi 原生液态玻璃 + IPR 裁剪/零分配」并更新正反夹具。
- 全量构建、单测与三大门禁结果见 `docs/BUILD_REPORT.md`。

## 4. 真机未验收项

- 本环境无 adb 设备、无 `/dev/kvm`：`Perf: SLOW` / `Perf: SUMMARY` / `Perf: APP` 在真机 120 Hz 上的实际输出频率、日志写入对帧耗时的实际影响、GPU 时间戳可用性、恢复 UiUi 原生动效玻璃后的滚动帧率与 jank 率均**真机未验收**。
- 真机复测方式：滑动发现/订阅长列表后导出 `mom/Logs/render.log`，优先看 `SUMMARY` 的 `slow/dropped/fps/top` 与对应时刻 `SLOW` 行的 `cause`、`bc/flt/fld`、`ren[...]` 和附近 `Perf: APP` 行。
