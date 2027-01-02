# 第三十八轮（已改判）：滚动帧专项 —— 禁止液态玻璃降级 + IPR 视口裁剪前置

版本保持 **0.4.4（versionCode 8）**，未滚动版本。

> **重要改判（第三十九轮已撤销静态轻量玻璃）**：用户明确要求「UiUi 框架的液态玻璃材质不允许降级」，第三十八轮把发现/订阅列表图文卡片替换为 `GlassSurfaceView` 静态轻量玻璃的方案**已全部撤销**。`DiscoverSubscriptionPages.cpp` 中所有卡片恢复 `VisualEffectView` + `GlassEffect` 原生液态玻璃（`makeGlassCard(kCardRadius, true)` / `setInteractive(interactive)` / Liquid 材质入口均保留），不再存在静态卡片替代路径。保留的只有不改变材质与视觉的 IPR 实现级优化。

## 保留内容

### 1. IPR 视口裁剪前置 + 屏外玻璃跳过

- `FrameBuild.cpp`：`buildFrame` 在 `buildSceneComposition()` 之后、`prepareSDFStates` / `updateBackdrops` 之前执行 `cullNodesOutside(extent)`（整帧时），并用 `culledForExtent` 跳过末尾重复裁剪。
- `SceneSnapshot::updateBackdrops(..., const std::vector<bool> *culled)`：屏外节点直接跳过 `commitLayer` / 滤镜准备 / backdrop 记录生成；`updateBackdrops` 保持原共享组语义。
- `prepareSDFStates` 字段循环跳过 `culledNodes_[node]`，不再为屏外玻璃卡准备 SDF 状态。
- `SceneSnapshot::updateFrameBounds`：`frameBounds_.resize(count)` 不复位清零；`frameSublayerSpreads_`、`frameMeshedAncestors_` 提为成员复用缓冲，消除每帧堆分配。

### 2. 保留的 120 Hz 链路

`RefreshRatePolicy` 同分辨率模式选择、`GlassPerformancePolicy` 8.33 ms/3 帧遥测不降 Liquid、动态背景 60 Hz 上限、封面后台异步降采样全部保持不变。

## 验证与门禁

- BH52 `scroll_frame_round38` 已改判：禁止 `GlassSurfaceView` / `makeContentCard` 静态降级，要求滚动卡片恢复 `makeGlassCard(kCardRadius, true)` 与 UiUi 原生液态玻璃；同时继续校验 IPR 视口裁剪前置、屏外 backdrop/SDF 跳过、帧边界零分配。
- 常开性能诊断与真机定位入口见 `docs/PERFORMANCE_ROUND39.md`（BH53）。
- 全量构建、单测与三大门禁结果见 `docs/BUILD_REPORT.md`。

## 真机未验收项

- 本环境无 adb 设备、无 `/dev/kvm`：恢复 UiUi 原生液态玻璃后在真机 120 Hz 屏幕上的实际滚动帧率、jank 率、Vulkan 全量背景采样与 `present` 耗时、深浅模式观感、长列表快速甩动均**真机未验收**。
- 安装后进入发现/订阅长列表上下滑动复测，查看 `mom/Logs/render.log` 中 `Perf: SLOW` / `Perf: SUMMARY` 的 `cause` 与阶段耗时即可定位卡顿来源（无需再开系统属性）。
