# 第七十七轮：融合升级后的 UiUi 全面排查与液态玻璃交互修复（BH92）

> 静态代码改造 / JVM 单测 / 门禁已验证；**真机未验收（无真机、无模拟器、无 KVM）**。

## 用户反馈与逐项处理

| # | 用户反馈 | 处理结果 | 代码位置 |
| --- | --- | --- | --- |
| 1 | 设置页分段控件「主题 / 翻牌来源 / 动态背景风格」等分段切换没有液态玻璃交互 | 按用户确认「不用管小米15花屏」，5 处 `SettingsSegmentedControl` 直接继承 `uiui::SegmentedControl`，使用 UiUi 原生 `LiquidLensView`（Large 液态透镜 + 内容捕获/Portal 回放 + 原生拖动/点击/SpringState 动画）；保留 `setSegments(titles)` / `setOnChange` / `setSelectedSegmentIndex` 兼容接口与 5 个创建点 | `SettingsPageView.cpp` |
| 2 | Sheet 不是从底部升起，也不按屏幕宽度自适应 | 新增 `momui::SheetPresentationKit.adaptiveSheetGeometry()`：宽度 <600pt 贴底整宽、仅顶部 28pt 圆角；≥600pt 浮窗居中、两侧各留 25pt、宽 `min(preferredWidth, available-50)`、最大 320pt 下限、四角 26pt 圆角。设置通用 Sheet、发现 ONE Sheet、订阅导入/Cookie Sheet、识图 Sheet 全部改用该几何，并通过 `SpringSheetDrag::presentFrom()` 从 `h + 6` 弹簧升起到目标位置，遮罩 alpha 0→1；关闭走 `dismissAnimated()` 下滑并淡出遮罩 | `momui/SheetPresentationKit.h`、`SpringSheetDrag.h`、`SettingsPageView.cpp`、`DiscoverSubscriptionPages.cpp`、`FlashRecognitionOverlay.cpp` |
| 3 | 弹簧动效是否全局适用 | 新增 `momui::PageTransition.pageSpringOptions()` 统一 `AnimationOptions(1,false,false,false,true)`；所有新转场/弹出使用 `View::animateSpring` 或 `SpringState`。原业务 `setHidden` 直切的关键路径（Tab 切换、设置二级进入/返回、发现/订阅 stage 切换、识图搜索/详情进入与返回、Sheet 呈现/关闭、底栏收起/展开）均已补弹簧；设置 Alert/检查更新弹窗属于居中弹窗，本轮未改为底部 Sheet | `momui/PageTransition.h`、各页面 |
| 4 | 页面切换、进入、返回没有动画衔接 | `ShellRootViewController::attachOnlySelectedPage(previousIndex, animated)`：Tab 切换保留旧页作为 outgoing，新页 `animatePageIn` 弹簧淡入、旧页 `animatePageOut` 弹簧淡出后移出场景树并禁用交互；`selectTab/handleTabBarSelection` 改 `animated=true`。设置页 `pushPage/popPage/rebuild`、硬件返回 `popPage()` 触发 `animatePageIn(pageContent)`；发现/订阅 `rebuildContent` 仅在 stage 变化时淡入；识图搜索页、详情页首次呈现淡入，详情返回搜索页时重置 `searchPresented_` 重新淡入 | `ShellRootViewController.{h,cpp}`、`SettingsPageView.cpp`、`DiscoverSubscriptionPages.cpp`、`FlashRecognitionOverlay.cpp` |
| 5 | 底栏缩放展开逻辑有误 | 删除 `kCollapsedScale=0.86`、`kCompactEntranceScale=0.62` 与 `bottomAnchoredScale()`，两套官方 `uiui::TabBar` 始终保持单位 transform，避免双玻璃叠影/压扁/命中偏移与 `setFrame` identity 冲突；改为纯 alpha 交叉淡入淡出弹簧（收起 0.34/0.10，展开 0.38/0.12）。新增 `barCrossfading_` 状态：动画期间 `viewDidLayoutSubviews` 不再中途隐藏目标栏，完成回调按 generation 收口，切全屏播放器/横屏时取消交叉淡入 | `ShellRootViewController.{h,cpp}` |
| 6 | 所有搜索框是否都用最新组件 | 新增统一 `momui::SearchBarView`（与 `SearchFieldView` 同源 `GlassStyleKit` Regular 玻璃胶囊、占位/文本语义色、图标/清除按钮、44pt 高），替换发现页 3 处、订阅来源页 1 处、识图搜索页 1 处旧手写搜索栏；文本变化走原地 `setText()` 不重建页面，保留原输入法桥事件 `searchBegin/searchClear/sourceSearchBegin/sourceSearchClear/searchBeginEdit/searchClear`。`SearchFieldView`/`SearchTokenView`/`FloatingSearchView` 仍用于演示页与需要内联多范围结果的场景；`SelectListPanel` 内部筛选仍用 `TextInputView` | `momui/SearchBarView.{h,cpp}`、`DiscoverSubscriptionPages.cpp`、`FlashRecognitionOverlay.cpp` |
| 7 | 全项目还有哪些不符合融合升级后的 UiUi | 见下方「仍存边界」；本轮同时清理设置页硬件返回绕开 `pendingPageAnimation_` 的路径、`detailPresented_` 缩进、导入弹层 `textW` 计算顺序导致的编译错误 | 全局 |

## 新增 / 修改文件

- 新增 `app/src/main/cpp/momui/PageTransition.h`：`pageSpringOptions()`、`animatePageIn(view, initialAlpha)`、`animatePageOut(view, completion)`，只动 alpha 不写 transform，避免 `View::setFrame` identity 断言。
- 新增 `app/src/main/cpp/momui/SheetPresentationKit.h`：iOS 规则 `adaptiveSheetGeometry()` 与 `SheetGeometry`。
- 新增 `app/src/main/cpp/momui/SearchBarView.{h,cpp}` 并注册 `CMakeLists.txt`。
- 修改 `SpringSheetDrag.h`：新增 `presentFrom(initial, target, velocity, onSettled)`（从底部帧弹簧升起到目标帧，x/宽固定）。
- 修改 `SettingsPageView.cpp`、`DiscoverSubscriptionPages.cpp`、`FlashRecognitionOverlay.cpp`、`ShellRootViewController.{h,cpp}`（整文件重写后交付）。

## 仍存边界（诚实披露）

- 设置页分段已改为原生 `uiui::SegmentedControl`（不再做小米 15 花屏规避），在 Adreno Vulkan 嵌套玻璃卡片内的实际花屏/文字回放需真机确认。
- 发现页 LTX 账号面板、ONE 账号/起速面板、删除确认弹层、设置页 Alert/检查更新弹窗属于居中弹窗（非底部 Sheet），仍保留居中几何与原显隐；其中账号/起速面板已有 `SpringSheetDrag` 拖动关闭，但未改为底部升起。下轮可复用 `adaptiveSheetGeometry` 与 `presentFrom` 继续统一。
- 页面转场当前为 alpha 弹簧淡入/淡出，未做位移/缩放转场；原因是 `View::setFrame` 要求单位 transform，直接用 transform 位移会与页面 relayout 冲突，需先封装安全转场容器。
- 搜索栏统一为业务定制的 `SearchBarView`，不是直接实例化 `SearchFieldView`；`SearchFieldView` 的结果列表/防抖接口未接入业务搜索事件流（业务仍由 Kotlin 状态层下发 query 与结果）。
- 未在真机验证：液态玻璃观感、阿德诺 Vulkan 嵌套玻璃是否仍无花屏、分段拖动跟手、Sheet 手势与多尺寸自适应、折叠屏/平板浮窗、页面切换帧率、底栏交叉淡入无闪烁、各搜索栏光标/输入法联动。

## 门禁与单测

- 新增静态契约单测 `UiUiArchitectureRound77Test`（7 条）：CMake 注册、分段液态玻璃、自适应 Sheet/底部升起、搜索栏统一、页面过渡与底栏去缩放、文档与门禁登记、遮罩随拖动进度连续插值。
- `tools/gates/run_gates.py` 新增 **BH92** `round77_uiui_fused_polish_contract` 与正反夹具；登记 `REQUIRED_TEST_CLASSES`。
- 旧门禁 BH08/BH10/BH12/BH13/BH64/BH70/BH78/BH83/BH85 等兼容：保留 `SettingsSegmentedControl` 符号/5 个创建点、`uiui::TabBar` 标准用法、`layoutBar` outermostLayer 写入、`SpringSheetDrag::attach`/`settleToFrame`/`dismissAnimated`/`settleToRest` 字符串。
- 真机未验收：当前环境 `adb devices` 为空，无 `/dev/kvm` 与模拟器镜像。

## 本轮验证结果（静态/单测/门禁）

- 全量构建 `assembleDebug assembleRelease testDebugUnitTest`：BUILD SUCCESSFUL（5m 24s），构建日志 warning 0 / error 0 / Missing class 0。
- JVM 单测：83 个测试类 / 423 条用例（0 失败 / 0 错误 / 7 跳过），含本轮 `UiUiArchitectureRound77Test` 6 条。
- 门禁自检 `--selftest`：ALL PASS；正式门禁：三大门禁族共 107 项 ALL PASS（含 BH92）。
- 版本保持 `0.4.4` / `versionCode 8`，`build_id = bfccb30f09709dfb`。
- 仍未真机验收：无真机、无模拟器、无 KVM。

## 第七十七轮修订补充：Sheet 遮罩随拖动进度连续插值（BH93）

- 用户追问「Sheet 交互关闭或者手动下拉关闭 iOS 原生是淡出吗」后补齐与 iOS 的最后一处差距：`SpringSheetDrag` 新增 `DismissProgressHandler onDismissProgress` 与 `reportProgress()`，以 0=面板静止/展开、1=面板完全滑出屏幕，回传跟手拖动、松手回弹、detent 切换、手动下滑、按钮/遮罩点击关闭的同一条弹簧进度。
- 设置页通用 Sheet（`SettingsPageView.cpp`）、发现页 ONE Sheet / 订阅导入 / 站点 Cookie / LTX 与 ONE 居中账号面板（`DiscoverSubscriptionPages.cpp`）、识图结果 Sheet（`FlashRecognitionOverlay.cpp`）均把遮罩 alpha 设为 `1 - progress` 连续插值；移除关闭时独立运行的 0.22s 遮罩淡出动画，避免遮罩与面板不同步。
- 订阅导入、Cookie、识图 Sheet 的关闭按钮与遮罩点击改为 `dismissAnimated(0.0)` 弹簧下滑后再清理；发现 ONE Sheet 手动下滑关闭后直接清理，不再二次调用 `closeOneSheet()` 造成重复下滑。
- 单测 `UiUiArchitectureRound77Test.sheetBackdropAlphaTracksDragProgress` 与新门禁 **BH93**（正反夹具）锁定：必须回传拖动进度、各 Sheet 必须接入 `onDismissProgress`、禁止旧 0.22s 独立遮罩动画与重复下滑；`BUILD_REPORT.md`、`GATES.md`、`AGENTS.md` 同步登记。
- **真机未验收**：实际拖动时遮罩渐变观感、弹簧速度衔接、取消/遮罩点击下滑与多尺寸 Sheet 适配仍需真机复测；当前仅完成静态检查、native 编译与 JVM 单测。

