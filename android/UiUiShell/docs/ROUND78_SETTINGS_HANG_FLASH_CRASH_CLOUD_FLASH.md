# 第七十八轮：设置页整页花屏、检查更新闪退、组件演示入口与 Cloud 快闪对齐（静态/单测/门禁，真机未验收）

## 1. 用户反馈与证据

- 用户上传 2027-01-02 00:18 设置页截图（1440×2304）：仅设置页出现大面积洋红/黑色块状花屏，动态背景风格分段、存储与流量四行、自动化过门能力、更新与诊断四行及底部区域均损坏。
- 同轮附件 `app.log`：00:17:23 与 00:18:21 两次检查更新均正常命中三源；00:18:26 输出「检查更新：当前已是最新 0.4.4」后应用直接退出，没有 Java 堆栈（原生层崩溃）。
- 同轮附件 `render.log`：00:18:05.783 出现 `SceneSnapshot: render dependency cycle -> SegmentContentCapture -> SegmentContentRow -> SegmentView -> MultiLayer -> SegmentContentCapture`，紧接着 layers 飙升到 1297、玻璃采集面积 83.68Mpx、池 252MB、GLASS_BACKDROP 慢帧；00:18:21 检查更新弹窗重建时再次 layers=1185、cm=13/9/17.27Mpx，随后玻璃预算 FAIL。
- 当前安装的 `build_id=b1de3a0bac408c44`（旧构建），线上最新为 `aa30f4d666847abe`；旧构建没有本轮修复。

## 2. 根因

### 2.1 设置页大面积花屏：分段标题在玻璃卡片里重新生成 MultiLayer 造成渲染依赖环

第七十七轮按用户要求恢复 `SettingsSegmentedControl : uiui::SegmentedControl` 原生液态透镜后，第六十八轮遗留的 `shieldSegmentedControlFromMaterials()` 被移除。`SegmentLabel` 继承 `Label`，在玻璃卡片环境中 `Label::resolveMaterialColor()` 会依据 `shouldAdaptToMaterials()` 生成 backdrop-aware 的 `MultiLayer` 内容效果；而 `SegmentView` 又位于 `SegmentContentCapture` 的 `LayerOutput` 捕获行内，于是形成：

`SegmentContentCapture → SegmentContentRow → SegmentView → MultiLayer → SegmentContentCapture`

该依赖环让场景快照层数、玻璃背板采样面积成倍膨胀，池内存与预算超限后 Vulkan 画面出现整页洋红/黑色块。

**修复**：`UiUi/Source/Views/SegmentedControl/Internal/SegmentLabel.{h,cpp}`（并逐字节同步 `uiui-overlay/Source/Views/SegmentedControl/Internal/`）在 `SegmentLabel::SegmentLabel()` 构造期固定 `setShouldAdaptToMaterials(false); setContentEffects({});`。只清一次 `ContentEffect` 不够——`SegmentView::setColor()` 之后 `Label::resolveMaterialColor()` 会再次检查材质适配开关；构造期关闭后，分段标题永远走普通文字渲染，由外层捕获层与液态透镜统一出图，依赖环从源头断开，同时保留原生 `SegmentedControl` 的液态透镜、拖动与点击弹簧。

### 2.2 检查更新直接闪退：每次状态变化销毁并新建玻璃弹窗面板，且与 Toast 玻璃层叠加

旧 `rebuildUpdateDialog()` 在 `checking → latest` 每次状态变化时都会 `updateDialogPanel->removeFromSuperview(); updateDialogPanel.reset();`，再新建 `makeGlassSurface(28.0, false)`；弹窗内图标圆底还是第二块嵌套 `VisualEffectView`，同时 `SettingsViewModel` 在检查结束调用 `toast()`，原生 `applyState` 又用 `ToastCenter` 叠一块玻璃层。检查更新返回结果瞬间（00:18:26）旧玻璃面板销毁 + 新玻璃面板 + Toast 同时入场，在已经因依赖环膨胀的图层树上触发原生崩溃。

**修复**（`SettingsPageView.cpp`，整文件重写交付）：
1. 弹窗液态玻璃面板只在首次打开时创建，关闭时销毁；`rebuildUpdateDialog()` 保留同一块面板，只清空 `contentView()->subviews()` 里的普通子视图并原地重排（`checking → latest → downloading` 全程不销毁玻璃层）。
2. 图标圆底改为普通填充 `View`（`Color::secondarySystemFill()` + 圆角 21），不再嵌套第二块 `VisualEffectView`。
3. 弹窗打开期间 `applyState` 更新 `lastToastId` 但不调用 `showToast()`，检查结果只在弹窗内展示，避免 Toast 与弹窗玻璃叠层。
4. `build()` 阶段不再预建 `updateDialogPanel`/`updateDialogScroll`，减少隐藏玻璃层与悬空引用。

### 2.3 删除「更新与诊断」中的「组件演示」入口

用户要求删除设置页「组件演示」行。`SettingsPageView.cpp` 删除该 `appendRow` 与 `send("componentShowcase")`；`ComponentShowcaseView` 源码、根控制器覆盖层通道和截图函数保留（不再从设置页可达），BH90 门禁改为反向拦截设置页残留该入口。

### 2.4 Cloud 是否同步、代码是否匹配、快闪异常是否与 Cloud 有关

- **Cloud 线上与本地源码同步**：探测 `https://huzhongsha.ccwu.cc/api/health` 返回 `name=MOM-Cloud`、`version=0.12.4`、`feature_version=0.12.0`，与本地 `MOM-Cloud/backend/package.json`（0.12.4）和 `features.ts` 的 `FEATURE_VERSION`（0.12.0）一致；`/api/remote-config` 的 `remote_config_version=0.12.0`、`features.flash=true`、`features.flash_random=true`、`cloud_toggle_subtitle` 声明「刮削 / 快闪 / 目录 / 图片走云端」。
- **Cloud 快闪当前降级**：线上 `/api/flash/random?limit=3` 返回 `{"ok":true,"version":"0.12.0","items":[],"total":0,"seen":0,"exhausted":true,"source_blocked":true}` —— Cloudflare Worker 机房出口被快闪源站拒绝（520~530/挑战），云端快闪池为空。该状态是服务端出口问题，需在 Cloud 部署侧修复；当前环境没有 Cloudflare 部署凭据，未改动云端产物。
- **Android 代码原匹配度**：MOM-Cloud 0.12.4 已提供 `/api/flash/random`、`/api/remote-config`、`/api/hub/*`、`/api/box/source`、`/api/one/config` 等，Android 端原本只接入 JAV 中转/解析、LTX 目录/详情/榜单、买瓜聚合、浏览器抓取与图片代理，**快闪、remote-config、Hub/BOX/ONE 云端接口未接入**。
- **快闪异常是否与 Cloud 有关**：修复前 Android 快闪 `FlashRepositoryImpl` 完全直连 `pektino.com`，不调用 Cloud，因此 **Cloud 的 `source_blocked` 不是旧版 Android 快闪异常的原因**；不匹配之处在于 Cloud 已宣称快闪走云端，而 Android 仍只走本机直连。另核对本机直连当前可用：入口页 6/7/8/1/2 均返回 200，每页 62 条、时长/动漫初筛后约 53~56 条，`/api/media/{url_cd}` 返回 200 且字段结构未变，说明源站本身未改版。

**修复与优化**（`MOMCloudClient.kt`、`FlashRepositoryImpl.kt`，整文件重写交付）：
1. `MOMCloudClient` 新增 `flashRandom(client, seenIds, limit, timeoutMs)`，严格按 Cloud 0.12.4 返回字段对接。
2. `FlashRepositoryImpl.fetchPage()`：Cloud 开关开启时优先请求 `/api/flash/random`（60 条、匿名安装级 `client` 持久化 + `seen` 已看集合兜底），成功后映射为同一个 `FlashItem` 数据模型继续走时长/动漫过滤；云端返回 `source_blocked` 时熔断 5 分钟，空池熔断 60 秒，网络异常熔断 30 秒，立即无感回退本机 `pektino.com` 直连，不影响首屏速度。
3. 本机直连遇到 HTTP 5xx/IOException 自动重试一次，减少 VPN 抖动导致的「网络请求失败」。
4. 该方案在 Cloud 恢复快闪池后自动启用云端聚合，在 Cloud 仍被源站拒绝时快速回退本机直连，两端行为确定、不产生空白页。

## 3. 改动文件

- `../UiUi/Source/Views/SegmentedControl/Internal/SegmentLabel.{h,cpp}` 与 `uiui-overlay/Source/Views/SegmentedControl/Internal/SegmentLabel.{h,cpp}`：构造期永久禁用材质适配，断开 `SegmentContentCapture` 依赖环。
- `app/src/main/cpp/SettingsPageView.cpp`：更新弹窗单面板复用、普通图标圆底、弹窗内不叠 Toast、删除组件演示入口。
- `app/src/main/java/com/hzs/mo/data/cloud/MOMCloudClient.kt`：新增 `flashRandom()`。
- `app/src/main/java/com/hzs/mo/data/FlashRepositoryImpl.kt`：Cloud 快闪优先 + 熔断 + 本机直连回退 + 直连重试。
- `app/src/test/java/com/hzs/mo/ui/UiUiArchitectureRound78Test.kt`：新增 5 条静态契约单测。
- `tools/gates/run_gates.py`：新增 BH94 门禁与正反夹具，BH90 改判为禁止设置页残留组件演示入口，登记 Round78 必测类；`docs/GATES.md`、`AGENTS.md`、`BUILD_REPORT.md` 同步登记。

## 4. 验证结果

- 静态契约：`SegmentLabel` UiUi 与 overlay 文件逐字节一致；设置页更新弹窗仅保留一次 `updateDialogPanel->removeFromSuperview()`（关闭弹窗）、重建流程零销毁玻璃面板；设置页无「组件演示」/`componentShowcase` 残留。
- 构建：`./gradlew :app:assembleDebug :app:assembleRelease :app:testDebugUnitTest --max-workers=1 --console=plain --no-daemon` → **BUILD SUCCESSFUL**（`../build_uiuishell_gate.log`）；构建日志 `warning:` / `error:` / `Missing class` 均为 0；APK 仅 `arm64-v8a` 单 ABI。
- JVM 单测：84 个测试类 / 429 条用例（0 失败 / 0 错误 / 7 跳过），`UiUiArchitectureRound78Test` 5 条全部通过；`UiUiArchitectureRound75Test` 同步改为断言设置页不再残留组件演示入口。
- 构建标识：`build_id = 76ec6459a9edd9dd`；版本保持 `versionName 0.4.4` / `versionCode 8`。
- Release APK：22,647,643 字节，SHA-256 `1ebf5affc7b04df0d03c4ecd79cd3b70d796d44d2e99ce32f11547e72f03a75b`，`zipalign -c -P 16 4` 与 `apksigner verify` v2/v3 通过；Debug APK SHA-256 `20af74f441d2f95ca99a4d9e5c1c6270e7b4aa7c9399dd72ab84c419344ad106`。
- 门禁：`run_gates.py --selftest` ALL PASS（含 BH94 正反夹具）；正式门禁 `python3 tools/gates/run_gates.py --test-results app/build/test-results/testDebugUnitTest --build-log ../build_uiuishell_gate.log --apk-dir ../dist --record` → **三大门禁族共 109 项 ALL PASS**（SQ 11 + BW 4 + BH 94，含新增 BH94）。
- **真机未验收 / 无真机**：当前环境 `adb devices` 为空、无模拟器、无 `/dev/kvm`；设置页花屏是否消除、检查更新弹窗是否仍闪退、组件演示入口删除后的页面观感、Cloud/本机回退快闪播放均需真机安装新包复测；Cloud 服务端 `source_blocked` 需在具备 Cloudflare 凭据的环境修复并重新部署。
