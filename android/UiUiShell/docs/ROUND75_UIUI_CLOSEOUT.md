# ROUND 75 · UiUi 规划未完成项收口（组件演示 / 光学接入 / 运行期调度 / Phase 0 工具）

> 版本保持 `0.4.4` / `versionCode 8`（用户未要求滚动版本，按强制规则不滚动）。
> 本轮只做静态检查、JVM 单测与 native 编译验证；**所有真机项显式标记为「真机未验收」**。
> 当前环境无真机：`adb devices` 为空、无 `/dev/kvm`、SDK 无模拟器系统镜像。

## 1. 规划剩余项逐条收口

| 规划项 | 本轮落地 | 验收边界 |
| --- | --- | --- |
| Phase 1/2 每个新组件独立 demo + KitGallery 演示入口 | 新增 `momui/ComponentShowcaseView.{h,cpp}`（完整演示页：P0 五组件 TextInputView 输入/校验、Checkbox、ButtonGroupView 共享玻璃动作组、ToastCenter 轻提示、PopoverPresentationController 锚定浮层；以及 SearchFieldView、选择按钮/面板、滑动确认、异步按钮、折叠面板、日期飞轮、计数器、轮播、玻璃卡片/徽章、文字替换、揭示、玻璃弹窗、动效参数与光学参数行），设置 → 更新与诊断 → **组件演示** 打开，顶部有「截图」「关闭」 | 静态 + 编译 + JVM 契约；页面在真机上的手势/视觉与截图**未真机验收** |
| 截图入口 + 冻结帧像素回归 | `SettingsPageView` 新增组件演示行；`ShellRootViewController` 新增覆盖层与返回键优先关闭；`MainActivity.captureComponentShowcaseScreenshot()` 用 PixelCopy 写入 `mom/Exports/Screenshots/showcase-*.png` | 编译与静态契约；PixelCopy 实际出图**未真机验收** |
| Phase 3 `GlassOptics` 接入真实渲染链路 | 新增 `uiui::GlassOpticOverride`（`GlassEffect.h`），`GlassMaterialProvider::resolve` 统一 fold-in；`VisualEffectView::setGlassOpticOverride`；`momui/GlassStyleKit.h` 的 `makeGlassSurface` 从 `GlassEnvironment::shared().effectiveOptics()` 取参数并写入；同步 5 个文件到 `uiui-overlay` 镜像 | C++ 编译 + 单测源码契约；真实 GPU 像素观感、冻结帧像素 diff **未真机验收** |
| Phase 4 `GlassRenderPolicy` 运行期接入 | `GlassRenderScheduler` 新增 `noteScrollActivity()` / `tickScrollIdle()`；`ShellRootViewController::handlePageScrolled` 标记滚动；`UiUiShell.cpp::observeFrameMetrics` 每帧回收滚动空闲、`beginGlassFrame/appendGlassSubmission/endGlassFrame` 单帧提交、`evaluateSample` 判定并在 `GLASS` 日志追加 `scroll=` / `budget=`（失败附 violations）；`MOMDynamicBackground` 滚动期间暂停重绘，滚动结束自动恢复 | C++ 编译 + 静态契约；小米 15 真机 P95/lateFrame 对比与 A/B 测量**未真机验收** |
| Phase 0 性能基线 + 冻结帧截图 + 1/10/30 玻璃基准 | 新增 `tools/perf/glass_baseline.py`（解析 `Perf: GLASS` 真实 render.log，输出 JSON、预算判定，缺失日志退出 2 不编数；`ab_compare` 要求 ≥12 轮、中位数 + MAD、3×MAD 且 5%）、`tools/perf/glass_pixel_diff.py`（PNG 像素 diff + 自检）、`tools/perf/frozen_frame_capture.py`（adb 截图 + UI dump，无设备退出 2 NO_DEVICE） | 三脚本 `--selftest` 通过（合成夹具，不代表真机数据）；**真机 render.log 基线、1/10/30 玻璃基准、小米 15 滚动基线未真机验收** |
| 规划验收文档与门禁 | 新增本文件；`tools/gates/run_gates.py` 新增 BH90（Round75 文件/链路/性能脚本/文档契约 + 正反夹具）；新增 `UiUiArchitectureRound75Test.kt` 6 条静态契约单测并登记 `REQUIRED_TEST_CLASSES` | 三大门禁族执行结果见构建记录；真机项仍单独标未验收 |
| Phase 3 冻结帧像素 diff / 无布局抖动验证 | 像素 diff 工具与截图入口就位；无布局抖动由 `GlassPressEffect`（仅 transform）与 `GlassDialogController` 等组件既有单测覆盖 | 冻结帧实拍对比与无布局抖动真机测量**未真机验收**（当前环境无 adb 设备、无模拟器镜像） |
| 真机验收（全部新组件、演示页视觉、截图、小米 15 性能） | 当前环境 `adb devices` 为空、无 `/dev/kvm`、SDK 无模拟器系统镜像，无法执行 | **未真机验收**，不得将静态检查表述为真机通过 |

## 2. 关键改动文件

- `UiUiShell/app/src/main/cpp/momui/ComponentShowcaseView.{h,cpp}`（新增）
- `UiUiShell/app/src/main/cpp/SettingsPageView.cpp`（新增「组件演示」入口行）
- `UiUiShell/app/src/main/cpp/ShellRootViewController.{h,cpp}`（展示页 Overlay / 关闭 / 截图事件 / 滚动活跃标记）
- `UiUiShell/app/src/main/java/com/hzs/mo/MainActivity.kt`（`componentShowcaseScreenshot` → PixelCopy 保存 PNG）
- `UiUiShell/app/src/main/cpp/momui/GlassStyleKit.h`（把 `GlassEnvironment::effectiveOptics()` 折入 `GlassOpticOverride`）
- `UiUiShell/app/src/main/cpp/momui/GlassRenderPolicy.{h,cpp}`（滚动活跃/空闲回收运行期钩子）
- `UiUiShell/app/src/main/cpp/UiUiShell.cpp`（`observeFrameMetrics` 接入调度器与 `budget=` 日志）
- `UiUiShell/app/src/main/cpp/MOMDynamicBackground.cpp`（滚动期间暂停动态背景重绘）
- `UiUi/include/UiUi/VisualEffects/GlassEffect.h`、`UiUi/include/UiUi/Views/VisualEffectView/VisualEffectView.h`、`UiUi/Source/Views/VisualEffectView/VisualEffectView.cpp`、`UiUi/Source/Glass/GlassMaterialProvider/GlassMaterialProvider.{h,cpp}`（光学覆盖接入；已同步 `UiUiShell/uiui-overlay/` 对应 5 个文件）
- `UiUiShell/tools/perf/glass_baseline.py`、`glass_pixel_diff.py`、`frozen_frame_capture.py`（新增）
- `UiUiShell/app/src/test/java/com/hzs/mo/ui/UiUiArchitectureRound75Test.kt`（新增 6 条静态契约）
- `UiUiShell/tools/gates/run_gates.py`（新增 BH90 正反夹具）
- `UiUiShell/docs/GATES.md`、`BUILD_REPORT.md`、`AGENTS.md`（登记本轮）

## 3. 验证结果与边界

### 3.1 静态检查 / 编译验证（本轮执行）

- Python 工具自检：
  - `python3 tools/perf/glass_baseline.py --selftest` → PASS（合成夹具，非真机基线）
  - `python3 tools/perf/glass_pixel_diff.py --selftest` → PASS（合成 32×32 夹具）
- 工程构建：`./gradlew :app:assembleDebug :app:assembleRelease :app:testDebugUnitTest` 结果见 `docs/BUILD_REPORT.md` 第七十五轮追加记录；日志 `warning:` 0、`Missing class` 0。
- 三大门禁：`run_gates.py` 结果见 `docs/BUILD_REPORT.md` 与门禁日志；BH90 正反夹具在 `--selftest` 校验。

### 3.2 未真机验收（显性标记）

- 组件演示页在真机上的排布、手势与视觉：**未真机验收**。
- PixelCopy 截图与 `glass_pixel_diff.py` 实拍对比：**未真机验收**（当前无连接设备）。
- `GlassOptics` 在真实 GPU 上的观感与冻结帧像素回归：**未真机验收**。
- `GlassRenderPolicy` 在小米 15 真机上的 P95 / lateFrame / 背板捕获对比基线、1/10/30 玻璃基准与 A/B 测量：**未真机验收**；当前 render.log 无真实设备 GLASS 行，脚本按设计退出 2，不编造统计数字。
- 所有 Round 74 新组件的真机验收：**未真机验收**。

### 3.3 后续真机执行入口

1. 连接设备后执行 `python3 tools/perf/frozen_frame_capture.py --out docs/perf/golden/<mode>.png --ui-dump` 截图。
2. 打开 **设置 → 更新与诊断 → 组件演示**，点「截图」保存到 `mom/Exports/Screenshots/`。
3. 用 `python3 tools/perf/glass_baseline.py --input mom/Logs/render.log --json baseline.json` 取真实基线；用 `--ab-baseline/--ab-candidate` 做 ≥12 轮 A/B 判定。
4. 用 `python3 tools/perf/glass_pixel_diff.py --baseline a.png --candidate b.png` 做冻结帧回归。
