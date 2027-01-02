# 第四十一轮：按设备实际刷新率自适应 + 液态玻璃背板共享 + SDF 缓存（0.4.4 / build 8）

> 版本保持 `0.4.4 (versionCode 8)`，未滚动版本。本环境无真机/adb，以下均为静态检查、JVM 单测、门禁与构建验证，**真机未验收**。

## 用户反馈
- 「120Hz 不作为硬性要求，请根据设备实际来，目前还是有掉帧 卡顿」。
- 硬约束不变：**UiUi 液态玻璃材质不允许降级**；性能原因必须写入 `render.log` 可直接定位。

## 根因（上一轮 render.log 证据）
1. 强制目标 120Hz：`budget=8.33ms`，而实际 `gpuAvg=7.8–11.5ms`、`renAvg=6–15ms`，按 120Hz 预算必然判定掉帧。
2. 滚动时 `bc=8/25.17Mpx`：ONE 视频卡（`buildOneVideoCard`）、内联胶囊/头部刷新/搜索栏仍用未分组的 `makeGlassCard`，每张玻璃卡各做一次全屏背板捕获；只有部分卡片加入 `mom.page.glass` 共享组。
3. `fld=11–13 / 2–9Mpx`：单副本玻璃轮廓 SDF 字段因 `kSDFDuplicateMinimumCacheCount=2` 永不进入跨帧缓存，且缓存预算仅 `10×destination pixels`，每帧重画场。
4. `anaAvg=4–5ms` 只有总耗时，无法判断是哪一阶段（几何/合成/裁剪/SDF/背板）。

## 本轮改动
1. **自适应刷新率（不强制 120Hz）**
   - `RefreshRatePolicy.selectTarget(modes, currentHz)` 以设备当前显示模式为起点（60/90/120 跟随，仅当前高于 120 才选同分辨率 ≤120 支持档）；`fallbackLadder` 只使用设备真实支持的档位（如 120 → 90 → 60）。
   - `MainActivity.applyDisplayRefreshRate()` 清除旧版遗留的 `preferredDisplayModeId/preferredRefreshRate` 强制 120 属性（仅在当前 >120 时选同分辨率模式），通过 `ShellHostView.setRefreshRatePlan` 下发显示率与降档阶梯；每秒轮询 native 自适应目标同步 `Surface.setFrameRate`。
   - `UiUiAndroidHost`：`effectiveRefreshHz` 与面板率分离；连续 2 个 2 秒窗口 `slow≥30%` 或 `tickAvg>预算×0.90` 或 `gpuAvg>预算×0.85` 时按设备阶梯降档（严重时直接降一档/最低档），降档后按 `1/effectiveRefreshHz` 跳帧节拍；连续 4 个健康窗口才回升；默认不低于 60Hz。
   - `Perf: SLOW/SUMMARY` 新增 `hz`（目标）、`displayHz`（面板），`SUMMARY` 新增 `anaGeo/anaCmp/anaCull/anaSdf/anaBd` 分析细项；新增 `Perf: ADAPT from=... to=...` 日志。
   - 动态背景 `AmbientBackdropAnimator` 从 60Hz 降到 30Hz（10–19 秒周期慢速环绕），减少背景触发的玻璃重采样。
2. **液态玻璃背板共享（不降级）**
   - `DiscoverSubscriptionPages.cpp`：`makePillButton`（内联共享页面组、弹层保持独立捕获）、`makeBackButton`、头部刷新、信息卡、模块卡、条目卡、搜索栏、`buildOneVideoCard` 卡与角标统一走 `makePageGlassCard`（仍为 `UiUi GlassEffect + VisualEffectView`）。ONE 列表滚动时全页玻璃卡/搜索栏/筛选胶囊合并为同一次背板捕获，弹层保持独立。
3. **SDF 跨帧缓存**
   - `SDFState.h`：`kSDFDuplicateMinimumCacheCount=1`，`kSDFCacheRestInterval=0.12s`，单副本玻璃轮廓在停止改动 0.12s 后进入缓存，滚动纯平移复用缓存表面。
   - `FrameSDF.cpp`：缓存预算 `48×pixels`，范围 `[32MiB, 96MiB]`，覆盖 720p 约 13 个可见玻璃轮廓字段。
4. **可定位日志**
   - `FrameMetrics` 增加 `analysisGeometryMS/analysisCompositionMS/analysisCullMS/analysisSdfMS/analysisBackdropMS`，`FrameBuild` 分段计时并写入 `Perf: SLOW/SUMMARY`。

## 日志阅读方法（新版本）
- 看 `SUMMARY hz= displayHz=`：是否仍跟随面板；若降档，看前一条 `ADAPT from= to= reason=sustained_slow`。
- 看 `bcAvg`：ONE/发现页滚动应从 8 降到 1–2（共享背板后）；若仍高，看是否有未分组的新玻璃控件。
- 看 `fldAvg`：应明显下降（SDF 缓存命中）；若仍高，确认是否在持续动画改变形状/尺寸（非纯平移）。
- 看 `anaGeo/anaCmp/anaCull/anaSdf/anaBd`：定位 4–5ms 场景分析耗时具体阶段。
- 看 `gpuAvg` 与 `renAvg` 是否已低于 `budget`（60Hz 为 16.67ms）。

## 验证
- 宿主机：`:app:compileDebugKotlin`、`:app:externalNativeBuildDebug`、`:app:testDebugUnitTest` 通过；RefreshRatePolicyTest 8 条（含 60Hz 不被强制拉 120、降档阶梯只用设备支持档、30Hz 背景）。
- 门禁：`tools/gates/run_gates.py` 新增 BH55（自适应刷新率/背板分组/SDF 缓存/细项日志/玻璃不降级），selftest 正反夹具；全量门禁以最终构建日志为准。
- 真机未验收：自适应降档阈值、SurfaceFlinger 帧率切换、玻璃分组后的视觉贴合、ONE/发现/订阅实际滑动帧率与功耗需真机安装 0.4.4 新构建后用 `render.log` 验收。
