# AGENTS.md — UiUiShell

用 [UiUi](https://github.com/ktiays/UiUi) 框架构建的**空壳 Android 应用**（项目名/启动器名 **MOM**，当前 0.4.4：MOM 0.12.1 快闪页全功能等价移植 + MOM 0.12.0 设置页等价移植 + 第十轮发现页（5 个上游入口）与订阅页（Hub/BOX 第一阶段，独立解析/存储，UiUi 原生视图）+ Hentai-Park 策略过门能力 + 带 SF 风格图标的 Safari 式自缩放底栏；媒体库仍为空壳滚动页）。本文件面向在本仓库工作的编码智能体，只写必须知道的事；细节见链接文档。

## 硬约束

- **UI 框架唯一**：全部绘制、视图层级、触摸/手势、深浅模式走 UiUi（C++20 / Vulkan / `me.ktiays.uiui.UiUiHostView`），不要用 Jetpack Compose / XML 布局 / Material 组件替代。
- **其余一切遵循 Android 应用架构指南**：分层（UI / Domain / Data）、单向数据流（UDF）、ViewModel + StateFlow、Repository + DataStore、协程与 Flow、Hilt 依赖注入、单一 Activity。
- **构建遵循 Gradle 构建指南**：Kotlin DSL（`*.gradle.kts`，官方「强烈建议」）、Gradle Wrapper 固定 8.14.3、版本目录 `gradle/libs.versions.toml`、声明式 DSL 不写命令式构建逻辑、仓库只在 `settings.gradle.kts` 声明。
- **SDK 工具遵循命令行工具指南**：`adb`、`build-tools/36.0.0/{aapt2,apksigner,zipalign,dexdump}`；AI 智能体入口用 `android` CLI（`describe` / `analyze` / `build` / `skills` / `docs`）。
- 代码改动整文件交付，不提交补丁式增量修改。
- 交付说明必须区分「静态检查」与「真机验收」，未在真机上跑过的项显性标记。
- **UiUi 补丁可追溯**：优先在 `UiUiShell/` 内做应用扩展；确需修改 vendored `../UiUi` 框架时（仅限第七十轮 Spring/IPR/UI 强制规则收口），必须整文件同步一份到 `UiUiShell/uiui-overlay/` 并在 `docs/BUILD_REPORT.md` 登记，`BH85`/覆盖层一致性门禁通过后才允许交付。
- **UI 强制规则（第七十轮）**：所有权与线程、Frame 布局、IPR 渲染边界、动态颜色/特征传播、WindowScene 事件与手势仲裁、`Spring`/`SpringState` 动画六条规则见 [docs/UIUI_MANDATORY_RULES.md](docs/UIUI_MANDATORY_RULES.md)，对所有 UI 代码与 UiUi 补丁强制生效；禁止新增 `AnimationCurve`、自定义缓动曲线或手写触摸状态机。
- **交付必须先过三大门禁**：`python3 tools/gates/run_gates.py --test-results app/build/test-results/testDebugUnitTest --build-log ../build_uiuishell_gate.log --apk-dir ../dist` 必须全部 PASS（以脚本输出的 SQ / BW / BH 计数为准；第 70 轮为 100 项），任一 FAIL 禁止交付；全 PASS 后加 `--record` 写发布台账。细则见 [docs/GATES.md](docs/GATES.md)。
- **零告警**：Kotlin/Java 编译告警、C/C++/CMake 告警、R8 `Missing class` 均必须为 0；门禁构建日志用 `touch` 触发重编后生成（不要 `--rerun-tasks`）。
- **新 bug 必须补门禁**：每修一个 bug，在 `run_gates.py` 对应门禁族新增一条检查 + 在 `run_selftest()` 增加夹具断言 + 在 `docs/GATES.md` 登记；否则下次还会犯。
- **第八十三轮 BH99**：快闪 Cloud 空批次/续页无新条必须回退本机，普通续页不得回收已看队列；图片 trim 后“成功但像素已释放”必须可重新入队；发现/订阅 zoom 锚点统一父视图坐标且左缘返回不得重复插入同一类；JAV/黄果卡片保持 0.93/0.76 与 light impact。JAV 清晰度可见 UI 由第八十四轮 BH100 接续闭合；设备性能仍未闭合，真机未验收、模拟器未验收，详见 `docs/ROUND83_IOS_PARITY_PERFORMANCE.md`。
- **第八十四轮 BH100**：JAV 四源必须有可见逐源状态/清晰度、优先级等待、手动锁定与同源播放；Cloud 关闭仍有四源本机解析；115/PikPak 独立入口的按钮、账号弹层、完成回调都必须接通。源任务按详情 generation 取消，面板局部刷新且宿主关闭必须真正执行下滑；清晰度探测并发上限 4。发现/订阅全事件扫描和 BOX/Hub 解密、回环、播放回归纳入审计。ONE 长按事件必须真实控制倍速并读取设置，0 为关闭，松手恢复原倍速，不能只显示 HUD。真机未验收、模拟器未验收，详见 `docs/ROUND84_JAV_SOURCE_PARITY.md`。
- **默认不滚动版本**：用户未说「滚动版本」时，`versionName` / `versionCode` 保持当前值（当前 `0.4.4` / `8`），修 bug 只重建同版本产物；**只有用户明确说「滚动版本」** 时才把 `versionCode` 与三段式 `versionName` 同步递增，`SQ02` 对照 `tools/gates/release_ledger.json` 拦截降级与只滚其一的写法。

## 常用命令

```bash
# 环境（本机工具链）
export JAVA_HOME=/home/user/android-toolchain/jdk21
export ANDROID_HOME=/home/user/android-toolchain/android-sdk
export ANDROID_NDK_HOME=$ANDROID_HOME/ndk/29.0.14206865
export PATH=$JAVA_HOME/bin:$HOME/.local/bin:$PATH
# 本机网关环境：Gradle 守护进程需信任 gateway-truststore（直连公网环境可省略）
export GRADLE_OPTS="-Djavax.net.ssl.trustStore=/home/user/android-toolchain/gateway-truststore.p12 -Djavax.net.ssl.trustStorePassword=changeit -Djavax.net.ssl.trustStoreType=PKCS12"

./gradlew assembleDebug --console=plain        # → app/build/outputs/apk/debug/app-debug.apk
./gradlew testDebugUnitTest --console=plain    # JVM 单元测试（127 项 / 17 类）
./gradlew assembleRelease --console=plain      # R8 + 资源压缩（未签名，用 apksigner 以 debug key 签）
./gradlew :app:buildCMakeDebug --console=plain # 仅重编 native（增量约 20~45 秒）
android describe --project_dir .               # 项目结构/产物元数据（需要 gradlew）
android analyze app/build/outputs/apk/release/app-release-unsigned.apk

# 交付门禁（三大门禁族 37 项；详见 docs/GATES.md）
python3 tools/gates/run_gates.py --selftest                      # 门禁夹具自检
python3 tools/gates/run_gates.py --test-results app/build/test-results/testDebugUnitTest \
        --build-log ../build_uiuishell_gate.log --apk-dir ../dist --record
```

指定 UiUi 源码位置（默认同级的 `../UiUi`）：`./gradlew assembleDebug -PuiuiRoot=/path/to/UiUi`。

## 目录速查

| 路径 | 作用 |
| --- | --- |
| `settings.gradle.kts` / `build.gradle.kts` / `app/build.gradle.kts` | Kotlin DSL 构建脚本（仓库 / 插件 / 应用配置） |
| `gradle/libs.versions.toml` | 版本目录：AGP 8.11.1、Kotlin 2.2.21、KSP、Hilt 2.57.2、AndroidX、SDK/NDK |
| `app/src/main/java/com/hzs/mo/MainActivity.kt` | 唯一 Activity：生命周期、系统栏、UDF 收集入口、底栏 tab 事件上行 |
| `app/src/main/java/com/hzs/mo/ui/host/` | `ShellHostView.kt`（UiUiHostView 子类，`onTabSelectedFromNative`）+ `UiUiShellHost.kt`（HostDelegate）+ `UiUiNative.java`（JNI 门面） |
| `app/src/main/java/com/hzs/mo/ui/shell/` | `ShellViewModel` + `ShellUiState`（appearance + selectedTab） |
| `app/src/main/java/com/hzs/mo/domain/` | 纯 Kotlin：`ShellAppearance`、`ShellTab`、`ShellRepository` 接口、4 个 UseCase |
| `app/src/main/java/com/hzs/mo/data/` | `ShellRepositoryImpl` + `ShellPreferencesDataSource`（DataStore：`shell_appearance` / `shell_selected_tab`） |
| `app/src/main/java/com/hzs/mo/di/` | Hilt 模块（DataStore、仓库绑定） |
| `app/src/main/cpp/UiUiShell.cpp` | JNI 实现：AndroidHost + 根控制器工厂 + `setAppearance` / `setSelectedTab` / `setSettingsState` + 底栏/快闪/设置回调 |
| `app/src/main/cpp/ShellRootViewController.h/.cpp` | 根控制器：5 个空白 `ScrollView` 页 + `tabBar_`（5 项）+ `compactBar_`（1 项药丸）+ Safari 式自缩放 |
| `app/src/main/cpp/ShellTabTemplates.h/.cpp` | 5 个 tab 的自绘矢量图标 + 中文标题 → 模板 `ipr::ImageContent`（94×54 pt，scale 3） |
| `app/src/main/java/com/hzs/mo/{domain/flash,domain/model,domain/repository,data/FlashRepositoryImpl.kt,data/FlashSearchRepositoryImpl.kt,data/GoSpeedDownloadEngine.kt,ui/flash}/` | 快闪页 0.12.1：信息流解析/过滤/引擎、`FlashViewModel`/`FlashUiState`、4 槽 `FlashPlayerController`、avscan、JavRanking 全站索引 `JavSearchIndex`、LTX 目录 `LtxCatalog`、GoSpeed 下载引擎 |
| `app/src/main/cpp/{FlashPageView,FlashRecognitionOverlay,FlashIcons}.h/.cpp` | 快闪页 UiUi 视图（分页视频流、玻璃控件、隐私模糊、进度条、占位、Toast）与识图半屏 Sheet / JAV+LTX 搜索页 / 详情预览覆盖层 |
| `app/src/main/cpp/{SettingsPageView,SettingsIcons}.h/.cpp` | 设置页 UiUi 自绘视图（pImpl + `prepare()`；16 个页面构建器、玻璃卡片/按钮、Sheet/UIMenu/Alert/Toast、`Impl::defer` 手势延迟安全）与设置自绘图标 |
| `app/src/main/cpp/{DiscoverSubscriptionPages.h,.cpp}` | 第十轮发现页（5 入口卡 + LTX 过门卡）/ 订阅页（Hub/BOX 双区、导入/过门/刷新胶囊、defer 安全重建）UiUi 原生视图 |
| `app/src/main/java/com/hzs/mo/{domain/discover,domain/subscription,domain/gate,ui/discover,ui/subscription,ui/gate,data/SubscriptionStore.kt,data/GateWebSession.kt}` | 发现 5 模块定义、Hub/BOX 订阅解析/编解码/存储/VM、Hentai-Park 过门策略/脚本/隐藏 WebView 会话/VM（AGPL 声明见 `THIRD_PARTY_NOTICES.md`） |
| `app/src/main/java/com/hzs/mo/ui/settings/` + `data/{SettingsRepositoryImpl,SettingsFileStore,DiagnosticsLogger}.kt` + `data/datasource/SettingsPreferencesDataSource.kt` + `domain/{model/Settings*.kt,repository/SettingsRepository.kt}` | MOM 0.12.0 设置状态层：`SettingsPersisted` / `SettingsUiState` / `SettingsReducer` / `SettingsViewModel` / DataStore / 本地文件与诊断日志 |
| `app/src/test/java/` | JVM 单元测试 127 项 / 17 类（历史 14 类 100 项 + 本轮 SubscriptionParserTest 16、GateChallengePolicyTest 8、DiscoverModulesTest 3） |
| `tools/gates/run_gates.py` · `tools/gates/tests/fixtures/` | 交付门禁（SQ/BW/BH 三大门禁族）+ 夹具（`ctor_bad.cpp` / `ctor_good.cpp`） |
| `tools/gates/release_ledger.json` | 发布台账（`--record` 写入；默认不滚动版本，仅「滚动版本」时递增） |
| `docs/architecture.md` · `docs/BUILD_REPORT.md` · `docs/GATES.md` | 架构细节 · 构建与验收证据 · 门禁规则 |

## 关键事实

- 包名 `com.hzs.mo`（namespace/applicationId/JNI 前缀一致；旧包 `com.uiui.shell` 不兼容覆盖安装）；`minSdk 26` / `targetSdk 36` / `compileSdk 36`；仅 `arm64-v8a`；当前 `versionName 0.4.4` / `versionCode 8`。
- JNI 符号规则：`Java_com_hzs_mo_ui_host_UiUiNative_*`（23 个 = 基座 + 快闪 `setFlashState`/`setFlashThumbnail`/`presentFlashFrame`/`presentFlashImage`/`setFlashVideoSize`/`setFlashProgress` + 设置 `setSettingsState` + 发现/订阅 `setDiscoverState`/`setSubscriptionState` 等），改名时 `UiUiNative.java` 与 `UiUiShell.cpp` 必须同步。
- `UiUiNative` 是**手写 Java 文件**（static native 方法，Kotlin `external fun` 在 `.java` 里是语法错误）。
- **native 库加载**：`UiUiNative` 的静态块 `System.loadLibrary("UiUiShell")` 不能删——0.1 漏掉这一行，安装后点开即 `UnsatisfiedLinkError` 闪退；首次触碰 `UiUiNative` 时完成加载并触发 `JNI_OnLoad`（注册 `AndroidPlatformGraphics` 桥）。`createSession` 返回 0 时 `UiUiShellHost` 会打 `Log.e("UiUiShell", "UiUiNative.createSession failed…")`，可用 `adb logcat -s UiUiShell AndroidRuntime` 排查。
- **底栏 = 两个 UiUi 官方 `uiui::TabBar`**：`tabBar_`（5 项，展开态）与 `compactBar_`（1 项 = 当前选中 tab 的药丸，最小化态）。按 `UiUi/KitGallery/.../TabBarDemo.cpp` 的标准用法：`setItems(shellTabBarItems(...))` → `setSelectedIndex(index, false)` → `setSelectionChanged(...)`；玻璃 platter（`GlassGroupView` + `GlassMaterialProvider`）、`LiquidLensView` 选中透镜、`FlexInteraction(OnContact)` 按压形变、`ContinuousSelectionGestureRecognizer` 点按/按住滑动切换全部由 UiUi 自带，应用侧不再自建底栏或自绘玻璃。`ShellRootViewController::handlePageScrolled` 只做 Safari 式自缩放（向下 ≥14 pt 收起、向上 ≥12 pt 或到顶展开）；收起态药丸的 item 重建 `updateCompactBar` 只在切页/初始创建时调用，不在药丸自身手势回调内重建。`TabBar::sizeThatFits` 在手机返回 `{superview 宽, 49 + safeBottom}`（1 项时内部居中画成 102 pt 药丸），Pad 为 `{16+86n, 62}` 居中。
- **tab 下标即 `ShellTab.ordinal`**：0 媒体库、1 快闪、2 发现、3 订阅、4 设置；`ShellTabTemplates.cpp` 的描述表、`ShellTab.kt` 的枚举顺序、`shellTabBarItems` 传入下标三处必须一致。
- **快闪页桥接（0.4）**：native 回调 `ShellHostView.onFlashEventFromNative(String)`（R8 keep）→ `UiUiShellHost.flashEventListener` → `MainActivity.handleFlashEvent` → `FlashViewModel`；状态下行 `renderFlash` 对 `toNativePayload()` 去重，缩略图按 itemId 去重，视频帧走 `pushFlashFrame` 不进 StateFlow。native 事件串、状态行协议见 `docs/BUILD_REPORT.md` §2.3 与 `FlashPageView.cpp` 文件头注释。`drawIcon` 的命中判定必须与光栅化处于同一坐标系（0.3 混用坐标系导致图标全透明）。
- **快闪空闲态（0.4.3）**：无 item（加载 / 错误 / 空）时顶部刷新胶囊与 4 个动作钮常显；`idleTapCatcher` 整屏承接单击 → `toggleIdleControls()` 显隐 `idleControls`（居中玻璃播放钮 + 底部播放圆钮 + 进度面板 0:00/0:00，4 秒自动隐藏）；有 item 时隐藏空闲层并在 `updateChrome()` 立即复位。`BH07` 门禁守住这条。
- **快闪 0.12.1 等价（0.4.3 第五/六/七轮，BH15）**：状态协议 36 key（含 `privacy`、`recognition*`、`recognizeCandidate` 5 字段含 `thumbUrl`、`search*`、`searchJavRow`/`searchLtxRow`、`detailCopied`）/ 25 个事件 token，Kotlin `FlashUiState.toNativePayload()` 用 `lines.add("key=...")` 生成，`SQ07`/`SQ08` 已同时读取 `FlashPageView.cpp` 与 `FlashRecognitionOverlay.cpp`。识图/搜索/详情全部在 `FlashRecognitionOverlay` 内用 UiUi 视图实现；搜索栏只通过系统 `InputMethodManager` + `BaseInputConnection`（`ShellHostView.kt`），禁止 EditText/自绘键盘；搜索清除按钮发 `searchClear` 并调用 `resetSearchInputIfActive()` 清空输入缓冲、重启系统输入法；系统返回键经 `FlashPageView::handleBack()` → overlay `handleBack()` 按详情→搜索→Sheet 逐级关闭，详情返回/关闭发 `detailClose`。**UiUi `GestureRecognizer` 只以 `std::weak_ptr` 保存 target，自绘点击/拖拽必须使用强持有 target 的 `RetainingTapGestureRecognizer` / `RetainingPanGestureRecognizer`（`FlashPageView.cpp`、`FlashRecognitionOverlay.cpp`、`SettingsPageView.cpp`），禁止把局部 shared_ptr target 直接交给 UiUi 手势**；识图 Sheet 顶部有拖拽指示条，支持 medium↔large 拖拽与 medium 下拉关闭，拖拽/结束重建走 `defer`（`weak_from_this()` + 1 ms 定时器）防 UAF。识图主路径 `FlashViewModel.onRecognizeClicked` 用 `player.currentPositionMsOrNull()`（未就绪 null→1.0s）+ `repository.captureFrame`（`FlashFrameCapture`：MediaMetadataRetriever 零误差→关键帧→±0.12s，长边 960/JPEG 84），失败回退最近渲染帧；对比图按真实宽高比 `imageAspect` 布局并带加载态；候选 52×34 缩略图走 `search:avscan:<i>`（`searchCover|avscan|idx`）；候选到达/点击与详情复制触发 UiUi 轻触觉/选择触觉。进入搜索必须关闭识图 Sheet（`dismissRecognitionSheet=true`），关闭搜索回快闪主页面不弹回 Sheet；搜索先 LTX 内置目录后 JAV 索引，错误重试提交搜索框当前输入；搜索/详情封面 96×64、spinner/失败态（LTX「暂无封面」）与占位 URL 过滤；加载/空/错行分别用透明 spinner/放大镜/图标+「重试」，计数「n 条」；详情封面按 `imageAspect` 自适应。搜索/详情封面隐私：JAV 模糊 22+锁 40、LTX 18+锁 34、详情 `makePrivacyLayer(contentWidth, coverHeight, isLtx ? 44.0 : 40.0, 22.0)`；LTX Referer `https://ltxlib.dpdns.org/` 并过滤占位封面；LTX 资源行「复制」调用 `FlashClipboard`（`AndroidFlashClipboard` 系统 `ClipboardManager`）并写 `copiedDetail=<group>|detail|<res>`。播放器设 `AudioAttributes(USAGE_MEDIA/CONTENT_TYPE_MOVIE)`。overlay 状态签名用 FNV-1a 64-bit 哈希（`hashAppendField`），候选 hash 变化清 `search:avscan:` 图片。进度棘轮触觉仅 `active_ && scrubbing_` 触发。快闪横屏时 `ShellRootViewController` 隐藏 `tabBar_`/`compactBar_`，滚动/最小化/展开不得把底栏唤回并复位 `minimized_`；60s 自动刷新轮询仅快闪可见且 `autoRefreshHours > 0` 时运行。`mom` 目录统一小写，下载落 `mom/Downloads`（GoSpeed，`.part` 完成后改名）。**第九轮（BH17/BH18）**：`FlashPlayerController.kt` GL 顶点 BL/BR/TL/TR 必须配标准纹理坐标 `(0,0)(1,0)(0,1)(1,1)`（旧 `(0,1)(1,1)(0,0)(1,0)` 与 `uTexMatrix`、`FrameImageSource` 的 `sourceY = h - 1 - y` 行翻转叠加会导致画面上下颠倒）；`FlashCellView::gestureView_` 必须为普通可命中 `std::shared_ptr<uiui::View>`，禁止 `PassthroughView`（否则触摸穿透到父 cell，单击显隐控件/双击播放暂停/横向快进全部失效），`chrome_`/`controls_` 继续用 `PassthroughView` 仅让空白区透传。
- **第十轮快闪流畅/首帧门控（BH19/BH20）**：`FlashPlayerController.kt` 仅在 `SurfaceTexture.setOnFrameAvailableListener` 收到真实帧后 `slot.hasSurfaceFrame = true` 才允许 `drainSlot`/展示；`prepare/startPreparedSlot` 绝不直接 `drainSlot`；3 帧轮转池 + `frameInFlight >= MAX_INFLIGHT_FRAMES` 背压 + 33ms 出帧 + 当前条优先/相邻 3 条 160ms 分级预热；`FrameImageSource::update` 原地像素、同尺寸 `memcpy`；JNI 用 `GetByteArrayElements`；进度心跳走 `UiUiShellHost.isProgressOnlyChange` → `UiUiNative.setFlashProgress` → `FlashPageView::setProgressFromNative` 只改当前 cell，不序列化整包、不触发布局；`handleScroll` 不 `owner->setNeedsLayout()`。
- **发现/订阅（第十轮，BH21）**：发现页 5 个模块卡（ONE/黄果短剧/JAV/LTX/买瓜），LTX 点击走 `GateTargets.LTX_URL` 过门；订阅页 Hub(JSON) 与 BOX(WeBox) 必须严格隔离（`hubRecords`/`boxRecords`、`SubscriptionKind.Hub/Box`、独立 `packages/hub|box`、解析先 BOX 后 Hub）；旧 `vod_node/category` 拒绝、`WBXJS` 加密脚本显式失败提示（未实现解密）；页面 `applyState` 重建走 `deferOnOwner`/`scheduleRebuild`（禁止手势回调内同步 `rebuildContent`）。这是第一阶段：子模块内部页面与 Hub/BOX QuickJS 运行时尚未移植。
- **Hentai-Park 过门（第十轮，BH22）**：`GateWebSession` 隐藏 WebView 仅作引擎（`alpha=0`、不可点击、反射挂到 `decorView` 最底层；源码不出现 Android 原生 UI 类型被 `SQ04` 禁止）；`WebViewCompat.addDocumentStartJavaScript` 注入 `GateChallengeScripts.CHALLENGE_INPUT_SCRIPT`（shadow root hook + 仅 `https://challenges.cloudflare.com` iframe + 290–310×60–85 + `elementFromPoint` + 3 次/8 秒冷却）；`GateChallengePolicy` 归一化地址去 `__cf_chl_*` 并校验 token/同文档/比例≤0.02/坐标/1500ms；`MotionEvent` DOWN/UP（失败 CANCEL）；文档/Cookie 稳定 500ms 后 Ready，12h 按 host 复用；AGPL-3.0 来源写入 `THIRD_PARTY_NOTICES.md`。`requireAnyCookie=true` 存在 LTX 不回写 Cookie 时误超时风险（真机未验收）。
- **设置页桥接（0.4.3）**：native 回调 `ShellHostView.onSettingsEventFromNative(String)`（R8 keep）→ `UiUiShellHost.settingsEventListener` → `MainActivity` → `SettingsViewModel.onEvent`；状态下行 `renderSettings(state)` 对 `toNativePayload()` 去重。协议：Kotlin → native 逐行 `key=value`（列表 `;`）；native → Kotlin `set|key|value` / 动作字符串（`taskScan`、`backupExport`、`updateCheck` 等）/ `info|...`（空壳未接入 Toast）。`SettingsPageView` 构造期只建 pImpl，必须 `prepare()` 后再 `addSubview`；手势回调内重建/移除视图一律走 `Impl::defer`（弱持有 owner + 1 ms 定时器）。`BH08` 门禁守住页面/组件/key 对齐/延迟安全；`RowView` 构造器只保存配置，必须在 `make_shared<RowView>` 后调用 `row->prepare()` 再构建子视图（`BH09` 守住，且 `BH01` 已识别 `using uiui::View;` 别名继承）。
- **底栏渲染与交互（0.4.3 第四轮，BH10/BH12/BH13）**：底栏直接使用 UiUi 官方 `uiui::TabBar`（`#include "UiUi/Views/TabBar/TabBar.h"`），禁止再自建 `ShellTabBar` 或用 `GradientLayer`/`platterFill`/`platterSheen`/`VisualEffectView` 仿玻璃。用户 `render.log` 实证第一轮花屏根因是设置页 `SegmentedControl` 放进玻璃 `contentView()` 后 `SegmentLabel` 产生 backdrop-aware `MultiLayer`，与 `ContentView` 的 `LayerOutput` 捕获形成依赖环（`SegmentContentCapture → SegmentContentRow → SegmentView → MultiLayer → SegmentContentCapture`）；3 个创建点必须调用 `shieldSegmentedControlFromMaterials()` 把 `vibrancy=None`、`renderingMode=Standard`，递归 `setShouldAdaptToMaterials(false)` **并 `setContentEffects({})` 回收已生成的 MultiLayer**（BH13 守住；用户 12-26 回传 `render.log` 仍报同一环后补齐）。`uiui::TabBar` 的 `ContentView` 源层只含 `ImageContent` 模板，不会成环。设置页动态背景只允许在设置 tab 可见时启动（`SettingsPageView::setActive`）。IPR 诊断 sink 经 `ShellHostView.onNativeRenderDiagnosticFromNative` 落盘 `mom/Logs/render.log`。
- **首次启动系统权限（0.4.3 第三轮，BH14）**：`MainActivity.onCreate` 在 `window.decorView.post` 内立即调用一次 `MomStorage.requestStartupPermissions(this)`，完全交由系统界面，不允许 `AlertDialog`/`Dialog`/`PopupWindow` 自绘。`MomStartupPermissions.actions()` 纯 Kotlin 决策：缺 `INTERNET`/`ACCESS_NETWORK_STATE` → 系统 `requestPermissions`（AOSP 为安装期普通权限，安装即授予、无运行时弹窗）；Android 11+ 未授权 `MANAGE_EXTERNAL_STORAGE` → 系统 `ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION` 页面；Android 8–10 未授权写 → 系统 `WRITE_EXTERNAL_STORAGE` 弹窗。`onResume` 调 `MomStorage.refresh(this)` 在授权返回后切到 `/storage/emulated/0/mom` 并迁移 `Logs/Crashes/Exports`。
- **设置页范围与限制**：主页面 + 16 个二级/三级页 + Sheet（媒体任务中心及各子页）/UIMenu/Alert/Toast 全部 UiUi 自绘；本地媒体扫描/入库/STRM、缓存、账本备份、诊断 ZIP、检查更新（专属清单 `UiUiShellUpdate.json`，禁止指向根目录 iOS `MOMUpdate.json`）为本机等价；115/PikPak 云端登录未接入、播放设置仅持久化、App 图标不切换桌面启动器、刮削不访问在线源、内存守卫仅展示，统一给「空壳版未接入」提示，不伪造云端成功。
- **防回环**：用户点按 → native `applySelectedTab` + JNI 回调 `ShellHostView.onTabSelectedFromNative(int)`（R8 keep 在 `proguard-rules.pro`）→ ViewModel → DataStore → `UiUiNative.setSelectedTab` → `selectTab()` → `selectedIndex_` 相等直接返回。`TabBar::setSelectedIndex` 不触发 `selectionChanged`，只有手势回调才会。
- **模板**：`shellTabBarItems()` 用 `ipr::Path`（even-odd）+ 4×4 超采样自绘 24×24 pt 图标，再用 `uiui::StringLayout`（`Font::systemFont(10, Medium/Semibold)`，白色）栅格化 10 pt 中文标题，合成 94×54 pt（3x = 282×162 px）透明底预乘 BGRA 的 normal/selected 模板；`ipr::ImageContent::setScale(3)`；`ipr::ImageSource` 要求 `contentSize == pixelSize`；`TabBarItem` 的 `identifier` 非空唯一、`title` 为中文显示名。
- **动画**：全部进程内动画统一由 `uiui::Spring` / `SpringState` 驱动；`View::animateSpring(duration, bounce, 0, 0, AnimationOptions(1, false, false, false, /*beginsFromCurrentState=*/true), animations, completion)`，`View::animate` 也已映射为临界阻尼 Spring，`AnimationCurve` / `ViewAnimation::progress` 已从框架和业务源码移除；底边锚定缩放 `m42 = (62 − h/2) × (1 − s)`；`animationGeneration_` 丢弃过期 completion；`setTransform`/`setAlpha` 的赋值在动画闭包内才被记录为动画。
- **Sheet 拖拽统一（第七十轮）**：`SpringSheetDrag.h` 以 UiUi `PanGestureRecognizer` + `SpringState` 统一发现/订阅 Sheet、设置 Sheet、识图 Sheet 的跟手、detent 切换、回弹与下滑关闭，禁止再新增 `attachPan` 手写 `setFrame` 拖拽；设置分段控件 `SettingsSegmentedControl` 已按用户要求迁移回 UiUi 原生 `uiui::SegmentedControl`（`LiquidLensView` 液态透镜 + 内容捕获/Portal + 原生 SpringState 手势动画），不再为 Adreno 花屏保留普通 View 规避。
- **UiUi P0 组件（第七十一轮，BH86）**：`UiUi/Views/{Checkbox,ButtonGroup,TextInput,Toast}` 与 `Controllers/Presentation/PopoverPresentationController` 已加入 vendored UiUi 并逐字节同步到 `uiui-overlay/`；所有修改/新增 UiUi 文件必须整文件同步覆盖层。组件强制走 `SpringState`/`Spring`，禁止 `AnimationCurve`/`ViewAnimation::progress`；ButtonGroup 整组只允许一块 `VisualEffectView`，Toast 最多 3 条且空白区点击穿透；`momui/MotionTokens.h` 统一下压/悬停/滑动/拖拽/Sheet 参数，`momui/GlassPerfMonitor.h` 的未采集字段保持 0 不编造。第七十一轮初始边界（TextInputView 未接 Android IME/JNI 桥、GlassPerfMonitor 未接入 FrameMetrics 实时数据流、Toast/Popover 尚无页面使用点）已在第七十二轮（BH87）接入：`TextInputView` 经 `AndroidTextInputBridge` + JNI `nativeTextInputEvent` 接入系统输入法并在订阅导入弹层实际使用；设置页改用 `ToastCenter` 与 `PopoverPresentationController`；`momui/GlassPerfSampler.h` 从 UiUi 窗口树统计玻璃层并叠加到 AndroidHost 真实 `FrameMetrics`，每 2 秒输出 `Perf: GLASS` 摘要；详见 `docs/ROUND71_UIUI_P0_COMPONENTS.md` 与 `docs/ROUND72_UIUI_PLATFORM_INTEGRATION.md`；真机未验收。
- **启动图标（第七十三轮，BH88）**：浅色默认 `mipmap-*` 与深色 `mipmap-night-*` 启动图标替换为会话「色彩渲染」最新镭射背景笑脸（`smile_light.png` / `smile_dark.png` 2048×2048 源图 LANCZOS 缩放 48/72/96/144/192）；第六十五轮故障炸弹图标归档到 `docs/icon_archive/round65_glitch_bomb/`，BH79 改为校验历史归档，BH88 锁定 10 张笑脸资源哈希、Manifest 引用、三份更新清单本轮文案与文档登记；真机未验收。
- UiUi Java 层源码不复制进仓库：`app/build.gradle.kts` 的 `sourceSets` 引用 `../UiUi/Platform/Android/java`，CMake 用 `add_subdirectory(${UIUI_ROOT_DIR})` 链接 `UiUi::Android`。
- UiUi 顶层 CMake 在 `UIUI_BUILD_ANDROID=ON` 时总会定义 `KitGalleryAndroid`（画廊 + 27MB 资源）；本工程不链接它，并由 `packaging.jniLibs.excludes += "**/libKitGalleryAndroid.so"` 挡在 APK 外。
- 首次 CMake 构建约 9 分钟（编译 IPR + UiUi 静态库），之后增量 20~45 秒。
- Debug APK 若增量打包异常变大（>30 MB），删除 `app/build/outputs/apk/debug` 重新 `assembleDebug` 即可（0.3 曾出现 45 MB 残留填充，重建后 24.5 MB）。
- 无设备/模拟器：`adb devices` 为空、无 `/dev/kvm`、SDK 无 `emulator` 系统镜像 → 只能做静态检查与 JVM 单测；真机项标「未验收」。
- 网络：直连 `dl.google.com` / `repo1.maven.org` 可用；若需代理，mihomo 在 `http://127.0.0.1:17890`（`/home/user/mihomo_home/mihomo.sh renew` 更新订阅）。

- **UiUi 融合排查（第七十七轮，BH92）**：新增 `momui/PageTransition.h`（alpha 弹簧进出）、`momui/SheetPresentationKit.h`（iOS 紧凑贴底整宽 / 常规两侧 25pt 浮窗几何）、`momui/SearchBarView.{h,cpp}`（统一 Clear/Regular 玻璃搜索栏）；设置页 5 处分段控件使用 UiUi 原生 `SegmentedControl` 液态透镜（`LiquidLensView` + 内容捕获/Portal + 原生拖动/点击弹簧）；设置 Sheet、发现 ONE Sheet、订阅导入/Cookie Sheet、识图 Sheet 统一 `adaptiveSheetGeometry` + `SpringSheetDrag::presentFrom` 从底部升起；Tab/设置二级/发现订阅 stage/识图搜索详情补弹簧过渡；底栏删除 `kCollapsedScale/kCompactEntranceScale`，改 alpha 交叉淡入并加 `barCrossfading_` 防布局截断；真机未验收，详见 `docs/ROUND77_UIUI_FUSED_POLISH.md`。

## 详细文档

- 架构与数据流：[docs/architecture.md](docs/architecture.md)
- 构建与验收报告：[docs/BUILD_REPORT.md](docs/BUILD_REPORT.md)
- 交付门禁（源码质量 / 构建告警 / 行为）：[docs/GATES.md](docs/GATES.md)
- **UiUi 规划 Phase 2/3/4（第七十四轮，BH89）**：`app/src/main/cpp/momui/` 新增 23 组 `.h/.cpp` 并注册 `CMakeLists.txt`：Phase 2 P1 组合组件 `SearchFieldView/SelectButton/SelectListPanel/SlideToConfirmView/ActionButtonView/AccordionView/DateReelView/CounterView/CarouselView/GlassDialogController/MenuPresentationAnimator/GlassCardView/BadgeView`；Phase 3 `GlassOptics`（折射 37、色散 0.12、阴影 0.12/34/22）、`GlassEnvironment`（0.2s 限频/滚动暂停）、`GlassPressEffect`（0.965）、`GlassPullStretch`（0.16）、`DropletMorph`（SDF 融合）、`GlassTextSwap/GlassRevealView/SweepTransitionAnimator(0.48s)/ZoomTransitionController(0.42s)`；Phase 4 `GlassRenderPolicy`（可见裁剪、8Mpx/2 屏并集预算、嵌套审计、脏区合并、纹理缓存、滚动解耦、单帧提交、页面预算 30 层/1% 长帧）。新组件零旧动画路径；本轮未新增运行期演示页，真机未验收；详见 `docs/ROUND74_UIUI_PHASE2_3_4.md`。
- **UiUi 规划收口（第七十五轮，BH90）**：新增 `momui/ComponentShowcaseView.{h,cpp}` 组件演示页（设置 → 更新与诊断 → 组件演示，顶部「截图」「关闭」，覆盖搜索/选择/滑动确认/异步按钮/折叠/日期/计数/轮播/玻璃卡片/徽标/文字替换/揭示/玻璃弹窗与动效光学参数行）；`ShellRootViewController` 叠加全屏覆盖层并拦截返回键；`MainActivity` 处理 `componentShowcaseScreenshot` 用 PixelCopy 保存 `mom/Exports/Screenshots/showcase-*.png`。`uiui::GlassOpticOverride` 在 `GlassEffect` → `GlassMaterialProvider::resolve` → `VisualEffectView::setGlassOpticOverride` 折入解析，`momui/GlassStyleKit.h` 从 `GlassEnvironment::effectiveOptics()` 写入并同步 `uiui-overlay` 5 个文件。`GlassRenderScheduler` 新增 `noteScrollActivity/tickScrollIdle`，`ShellRootViewController::handlePageScrolled` 标记滚动，`UiUiShell.cpp::observeFrameMetrics` 做单帧提交与 `evaluateSample` 并在 `Perf: GLASS` 日志追加 `scroll=`/`budget=`；`MOMDynamicBackground` 滚动期间暂停重绘。新增 `tools/perf/glass_baseline.py`、`glass_pixel_diff.py`、`frozen_frame_capture.py`；所有真机项（小米 15 基线、A/B、冻结帧实拍、组件视觉/手势）未真机验收；详见 `docs/ROUND75_UIUI_CLOSEOUT.md`。
- **UiUi LiquidDroid 对标九项提升（第七十六轮，BH91）**：新增 `momui/GlassRecipeKit.{h,cpp}`（尺寸分层玻璃配方 Small/Medium/Large/ClearLarge、`GlassContactLight` 接触光、`GlassSettings`、`GlassBackdropHost`）、`ColorPickerView.{h,cpp}`（IPR GradientLayer HSV 取色板 + 色相滑杆 + `ColorWellView`）、`CalendarView.{h,cpp}`（7×6 月历/闰年/日期钳制）、`DateTimeExtra.{h,cpp}`（`MonthYearPickerView` + `DurationPickerView` Countdown/Timer）、`SearchTokenView.{h,cpp}`（令牌输入 + `FloatingSearchView`）、`GlassPageSkeleton.{h,cpp}`（`GlassToolbarView/GlassScaffoldView/GlassListPageView/GlassDockView/GlassTabHost`）、`ListInteractionViews.{h,cpp}`（`PullToRefreshView` + `SwipeRowView`）；`GlassPressEffect` 接入接触光；`ComponentShowcaseView` 接入全部新组件；静态单测 `UiUiArchitectureRound76Test` 与门禁 BH91 守住；全部真机视觉/手势/性能项未真机验收（无真机）；详见 `docs/ROUND76_LIQUIDDROID_UPGRADE.md`。
- **Sheet 遮罩进度联动（第七十七轮修订，BH93）**：`SpringSheetDrag` 新增 `onDismissProgress` 与 `reportProgress()`，把跟手拖动、回弹、detent 切换、手动下滑与按钮/遮罩点击关闭的 0→1 进度回传给调用方；设置页、发现 ONE/订阅导入/Cookie/账号面板、识图 Sheet 的遮罩 alpha 改为 `1 - progress` 连续插值，移除旧 0.22s 独立遮罩淡出；导入/Cookie/识图取消与遮罩点击走 `dismissAnimated` 弹簧下滑；发现 ONE 手动下滑后直接清理不再二次 `closeOneSheet`；真机未验收。

- **第七十八轮（BH94，设置页花屏/检查更新闪退/Cloud 快闪）**：`UiUi` 与 `uiui-overlay` 的 `SegmentLabel` 构造期固定 `setShouldAdaptToMaterials(false); setContentEffects({});`，永久断开 `SegmentContentCapture → SegmentContentRow → SegmentView → MultiLayer → SegmentContentCapture` 依赖环；设置页更新弹窗只建一块液态玻璃面板、状态变化仅刷新普通子视图，弹窗内不叠 Toast，并从「更新与诊断」删除「组件演示」入口；`MOMCloudClient.flashRandom` 对接 MOM-Cloud 0.12.4 `/api/flash/random`，`FlashRepositoryImpl` Cloud 开启时优先云端并带 `source_blocked` 5 分钟/空池 60 秒/异常 30 秒熔断与本机直连回退；Cloud 线上 0.12.4 与本地源码版本一致，但 `/api/flash/random` 当前 `source_blocked=true`（Worker 出口被源站拒绝），Android 自动回退本机直连；无真机，真机未验收；详见 `docs/ROUND78_SETTINGS_HANG_FLASH_CRASH_CLOUD_FLASH.md`。


## 第七十九轮（BH95）

- 修复 SearchBarView 构造期 `setBackgroundColor` 触发 `shared_from_this()` 抛 `bad_weak_ptr` 导致发现页模块打开后重建中断、无反应。
- UiUi 动画 lifetime 守卫改为 `weak_from_this().lock()`，未托管视图不记录动画轨道（UiUi 与 uiui-overlay 镜像一致）。
- `PageTransition` 进入/退出弹簧同时驱动 alpha 与 0.975/0.985 缩放，布局 `setFrame` 前 `resetPageTransition`；发现页点击增加原位按压弹簧。
- 发现页页面玻璃卡共享 `mom.discover.shared` 视口裁剪捕获组；`MOMDynamicBackground` 增加 30fps 时间门控，降低玻璃背板每帧重捕获。
- 真机未验收（无真机/模拟器）。

- **第八十轮（BH96，安装后整机卡死）**：`UiUi/Source/Views/View/View.cpp` 的 `View::setFrame` 遇非 identity `transform()` 不再抛 `std::invalid_argument("frame can only be set with an identity transform")`，改为清空 `interactionBaseTransform_` / `interactionTransforms_` 并把 `outermostLayer()` 复位 identity 后继续布局；发现页 `RetainingTapGestureRecognizer::touchesEnded`/`touchesCancelled` 先 `press(false)` 再派发回调，避免同步重建时按压缩放撞上 `setFrame`；新增 `UiUiArchitectureRound80Test`（5 条）与 BH96 门禁，详见 `docs/ROUND80_FRAME_TRANSFORM_FREEZE.md`；真机未验收。

- **第八十一轮（BH97，UiUi 审查 P0/P1/P2 修复）**：修复快速切页取消回调误删新页；`ViewAnimationState::cancelProperty` 按属性取消 Transform、保留 alpha 与加性显示快照，进程内 Spring 接管以 `finished=false` 结束；`setFrame` 同步取消轨道、清理交互并复位呈现层；`UiUiAndroidHost` 增加 tick/touch 异常退避与指针清理；发现/订阅接通卡片原位展开及保留旧退出层的 zoom 返回、滚动位置恢复；ZoomTransition 改 transform 驱动；玻璃卡内部去嵌套，持续超预算时动态背景 30fps→12fps，并运行嵌套/BackdropGroupBudget 审计；SelectButton/SelectListPanel 修复生命周期、过滤和滚动。新增 `UiUiArchitectureRound81Test`（5 条）、独立 `UiUiRound81AnimationTests`（实际运行通过）与 BH97 正反夹具，详见 `docs/ROUND81_UIUI_REVIEW_FIX.md`；无真机/模拟器，真实触摸、线上加载、低端机 FPS 与 GPU 耗时未验收。

- **第八十二轮（BH98，全项目状态/生命周期/文件提交审查）**：JAV 首页成功与失败均清除 `refreshing`；`DiscoverViewModel.onCleared` 首先解绑单例归档回调；新增 `data/AtomicCacheWriter.kt`，非续传缓存/快照使用独立临时文件、完整关闭后同目录替换提交、失败保留旧目标。已接入发现封面/详情/列表、订阅索引与包、BOX 合集与图片、LTX 目录与导出、快闪快照/过滤缓存/搜索索引；续传 `.part` 语义不变。`rectForBounds` 对非法枚举增加空边界防御返回，`SystemColors` 显式使用 `<cstddef>` / `std::size_t`，两处均同步 overlay，合法输入行为不变。新增 `ProjectAuditRound82Test` 6 条、`AtomicCacheWriterTest` 3 条和 BH98 正反夹具，详见 `docs/ROUND82_PROJECT_AUDIT.md`；真机未验收，不把 JVM 并发验证外推为外部存储或设备运行保证。
