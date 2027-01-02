# MOM-Android — 基于 UiUi 框架的 Android 应用

用 [UiUi](https://github.com/ktiays/UiUi) 搭建的空壳 Android 应用：**一个 Activity、一个 `UiUiHostView`（SurfaceView）、一个 `ShellRootViewController`** —— 五个页面 + 一条 Liquid Glass 悬浮底栏（从左到右：媒体库、快闪、发现、订阅、设置，均带 SF 风格自绘图标）；其中「快闪」页在 0.4.3 按 MOM 0.12.1 `Sources/MOMFlash` 等价移植（整屏分页视频流 + 液态玻璃控件 + 4 槽播放器预热 + 进度条/触觉 + 静音/收藏/下载 + 识图半屏液态玻璃 Sheet + 候选缩略图/按播放时间精确抽帧 + avscan + 先 LTX 后 JAV 的全站/目录识图搜索 + 详情预览 + 搜索/详情封面隐私模糊锁标 + 横屏隐藏底栏 + 60s 自动刷新 + 系统返回键逐级关闭），「发现」页（第十轮，5 个上游入口卡 + LTX 过门）、「订阅」页（第十轮第一阶段，Hub/BOX 独立解析/存储/导入/删除/选中）与「设置」页（MOM 0.12.0 等价移植）均已是 UiUi 原生页面，仅「媒体库」仍为空白可滚动页；底栏采用 Safari 浏览器 / iOS 26 的**自缩放**行为：页面向下滚动时收起为当前选中项的药丸，向上滚动、回到顶部或点按药丸恢复完整 5 项。工程骨架按 Android 官方指南组织：

- 应用架构：<https://developer.android.com/topic/architecture?hl=zh-cn> — UI / Domain / Data 分层、UDF、`ViewModel + StateFlow`、`Repository + DataStore`、协程 + Flow、Hilt、单一 Activity
- AI 智能体工具：<https://developer.android.com/tools/agents?hl=zh-cn> — `AGENTS.md`、`.md` 文档取阅、Android CLI（`android describe` / `analyze` / `skills`）、Android skills
- Gradle 构建：<https://developer.android.com/build/gradle-build-overview?hl=zh-cn> — Kotlin DSL、Gradle Wrapper 8.14.3、版本目录、声明式 DSL、buildTypes（debug / release+R8）
- SDK 命令行工具：<https://developer.android.com/tools?hl=zh-cn> — `adb`、`aapt2`、`apksigner`、`zipalign`、`apkanalyzer`、`sdkmanager`

0.4.3 第三十一轮已补齐黄果短剧热播/推荐/潜力排行、线路测速与自动选择/核对/自定义/失效处理、黄果详情播放/选集、51吃瓜详情图文与播放视频、Hub 源广场首次积分自动确认解锁及 gzip 订阅包解析修复。

0.4.4（build 8）为发现/订阅空页回归修复后的正式滚动版本，保留 0.4.3 第 31–33 轮全部功能并恢复发现、订阅页面稳定渲染。

编码智能体入口：[AGENTS.md](AGENTS.md) ｜ 架构细节：[docs/architecture.md](docs/architecture.md) ｜ 构建验收报告：[docs/BUILD_REPORT.md](docs/BUILD_REPORT.md)

## 目录结构

```
MOM-Android/
├── AGENTS.md / README.md
├── settings.gradle.kts / build.gradle.kts / gradle.properties
├── gradlew / gradlew.bat / gradle/wrapper/      # Gradle Wrapper 8.14.3
├── gradle/libs.versions.toml                    # 版本目录：AGP 8.11.1、Kotlin 2.2.21、KSP、Hilt 2.57.2、AndroidX、SDK/NDK
├── docs/architecture.md · docs/BUILD_REPORT.md
└── app/
    ├── build.gradle.kts                         # com.hzs.mo，minSdk 26 / targetSdk 36，arm64-v8a，R8 release
    ├── proguard-rules.pro                       # JNI 门面 / UiUiHostView / ShellHostView 回调 keep 规则
    └── src/
        ├── main/
        │   ├── AndroidManifest.xml            # ShellApplication + 唯一 MainActivity + Vulkan uses-feature
        │   ├── java/com/hzs/mo/
        │   │   ├── ShellApplication.kt        # @HiltAndroidApp
        │   │   ├── MainActivity.kt            # @AndroidEntryPoint，edge-to-edge、系统栏、返回键、UDF 入口、tab 事件上行
        │   │   ├── di/AppModule.kt            # DataStore + Repository 绑定
        │   │   ├── domain/model/{ShellAppearance,ShellTab}.kt
        │   │   ├── domain/repository/ShellRepository.kt
        │   │   ├── domain/usecase/{Observe,Set}{ShellAppearance,SelectedTab}UseCase.kt
        │   │   ├── data/ShellRepositoryImpl.kt
        │   │   ├── data/datasource/ShellPreferencesDataSource.kt   # DataStore Preferences
        │   │   ├── domain/flash/{MiniJson,FlashParser,FlashContentFilter,FlashFeedEngine,FlashAVScanParser,JavSearchIndex,LtxCatalog}.kt   # 快闪解析/过滤/信息流/索引
        │   │   ├── domain/model/FlashModels.kt · domain/repository/FlashRepository.kt
        │   │   ├── data/FlashRepositoryImpl.kt                      # 网络/快照/缓存/收藏/下载/识图
        │   │   ├── ui/flash/{FlashUiState,FlashViewModel,FlashPlayerController}.kt
        │   │   ├── ui/shell/{ShellUiState,ShellViewModel}.kt       # StateFlow + 事件（appearance + selectedTab）
        │   │   ├── domain/{discover,subscription,gate}/ · ui/{discover,subscription,gate}/ · data/{SubscriptionStore,GateWebSession}.kt  # 第十轮发现/订阅/过门
        │   │   └── ui/host/{ShellHostView.kt,UiUiShellHost.kt,UiUiNative.java}
        │   └── cpp/
        │       ├── CMakeLists.txt             # add_subdirectory(UiUi) + libUiUiShell.so + 16KB 对齐
        │       ├── UiUiShell.cpp              # JNI：AndroidHost + 根控制器工厂 + setAppearance / setSelectedTab + 5 个快闪 JNI
        │       ├── ShellRootViewController.h/.cpp  # 4 空白滚动页 + 快闪页 + 5 项 TabBar + 选中项药丸 + Safari 式自缩放
        │       ├── ShellTabTemplates.h/.cpp   # 自绘矢量图标（含订阅波纹）+ 中文标题 → 94×54 pt 模板位图
        │       ├── FlashIcons.h/.cpp          # 27 个快闪 SF 风格图标（72×72，模板着色）
        │       └── FlashPageView.h/.cpp       # 快闪页：分页视频流、液态玻璃控件、隐私模糊、进度条、占位、Toast
        │       └── FlashRecognitionOverlay.h/.cpp  # 识图半屏 Sheet / JAV+LTX 搜索页 / 详情预览
        └── test/java/com/hzs/mo/          # JVM 单元测试 245 项（44 个测试类）
```

## 架构一句话

```
MainActivity（唯一 Activity）
  ├─ UiUiShellHost ──► ShellHostView（UiUiHostView 子类）──► JNI ──► uiui::AndroidHost（Vulkan / IPR）
  │                       ▲ onTick / pointer / environment            └─ Window → ShellRootViewController
  │                       │                                              ├─ contentHost_：5 个空白 ScrollView 页
  │                       └─ onTabSelectedFromNative(index) ←── JNI ──    ├─ tabBar_：TabBar × 5（展开态）
  └─ ShellViewModel.uiState: StateFlow<ShellUiState>                      └─ compactBar_：TabBar × 1（最小化药丸）
         ▲ combine(appearance, selectedTab)              │ render(state) → UiUiNative.setAppearance / setSelectedTab
         │                                               ▼
     DataStore("shell_preferences": shell_appearance / shell_selected_tab) ◄── ShellRepositoryImpl ◄── ShellPreferencesDataSource
```

细节（数据流图、Hilt 绑定表、线程模型、UiUi ↔ Android 边界、自缩放状态机）见 [docs/architecture.md](docs/architecture.md)。

## 依赖

- **UiUi 源码**：默认取本工程同级的 `../UiUi` 目录，可用 `-PuiuiRoot=/path/to/UiUi` 覆盖（会同时传给 CMake 的 `UIUI_ROOT_DIR` 与 `sourceSets`）。
- **IPR 渲染引擎**：UiUi 的 `External/IPR`（随 UiUi 源码提供；缺失时首次 CMake 配置会自动拉取）。
- **Gradle 依赖**：经 `gradle/libs.versions.toml` 统一版本；首次构建需要访问 `dl.google.com` 与 `repo1.maven.org`。

## 构建与安装

```sh
export JAVA_HOME=/home/user/android-toolchain/jdk21
export ANDROID_HOME=/home/user/android-toolchain/android-sdk
export ANDROID_NDK_HOME=$ANDROID_HOME/ndk/29.0.14206865
export PATH=$JAVA_HOME/bin:$HOME/.local/bin:$PATH
# 本机网关环境下 Gradle 守护进程需要信任 store（直连公网环境可省略）
export GRADLE_OPTS="-Djavax.net.ssl.trustStore=/home/user/android-toolchain/gateway-truststore.p12 -Djavax.net.ssl.trustStorePassword=changeit -Djavax.net.ssl.trustStoreType=PKCS12"

cd UiUiShell
./gradlew assembleDebug --console=plain      # → app/build/outputs/apk/debug/app-debug.apk（首次 CMake 约 9 分钟）
./gradlew testDebugUnitTest --console=plain  # JVM 单元测试（261 项）

# Android CLI（官方 AI 智能体工具链）
android describe --project_dir .
android analyze app/build/outputs/apk/debug/app-debug.apk

adb install -r app/build/outputs/apk/debug/app-debug.apk
adb shell am start -n com.hzs.mo/.MainActivity
```

0.4.4 产物在 `../dist/`：`MOM-Android-0.4.4-debug.apk`、`MOM-Android-0.4.4-release.apk`（R8 + debug key 签名）、`MOM-Android-0.4.4-source.zip`；内部存储根目录为小写 `mom/`（`Logs/Crashes/Exports/Downloads`）；验收证据与真机未验收边界见 [docs/BUILD_REPORT.md](docs/BUILD_REPORT.md)。

交付前必须通过三大门禁族（源码质量 SQ 11 项 / 构建告警 BW 4 项 / 行为 BH 45 项，共 60 项；夹具自检全部通过）：

```bash
python3 tools/gates/run_gates.py --test-results app/build/test-results/testDebugUnitTest \
        --build-log ../build_uiuishell_gate.log --apk-dir ../dist --record
```

规则与每条门禁对应的历史错误见 [docs/GATES.md](docs/GATES.md)。

## 链路说明

```
MainActivity (Kotlin)
  └─ ShellUiState(StateFlow) ──► UiUiShellHost.render() ──► UiUiNative.setAppearance() / setSelectedTab()
  └─ ShellHostView (SurfaceView + Choreographer.FrameCallback)
       └─ JNI  libUiUiShell.so  (UiUiShell.cpp)
            └─ uiui::AndroidHost  (Vulkan / IPR LayerRenderer + WindowScene)
                 └─ Window.setRootViewController(ShellRootViewController)
                      ├─ contentHost_ → 5 × uiui::ScrollView（空白页，高 max(2H, H+600)）
                      ├─ tabBar_      → uiui::TabBar（5 项：媒体库/快闪/发现/订阅/设置）
                      └─ compactBar_  → uiui::TabBar（1 项：当前选中 tab 的药丸）
```

- **生命周期与输入**：attach/resize/detach surface、trimMemory、Choreographer tick、density/深色/RTL/安全区/圆角半径环境、触摸/悬停/滚轮事件、返回键都由 `UiUiShellHost` 原样转发给 `AndroidHost`。
- **外观**：`ShellAppearance.System/Light/Dark` 经 StateFlow 下发到 `UiUiNative.setAppearance`，C++ 调用 `ViewController::setOverrideUserInterfaceStyle` 覆盖整棵视图树的深浅模式；`System` 恢复跟随系统。
- **底栏（0.4.3 第四轮）**：直接使用 UiUi 官方 `uiui::TabBar`（与 `KitGallery/.../TabBarDemo.cpp` 相同用法）：`setItems(shellTabBarItems({0,1,2,3,4}))` → `setSelectedIndex(selectedIndex_, false)` → `setSelectionChanged(handleTabBarSelection)`。`shellTabBarItems()` 只按 `TabBarItem` 约定生成 94×54 pt（3x 位图）normal/selected 模板：自绘 24×24 pt 矢量图标 + `StringLayout` 渲染的 10 pt 中文标题。玻璃 platter、`LiquidLensView` 选中透镜、`FlexInteraction(OnContact)` 按压形变、点按与按住滑动切换全部由 UiUi 官方 TabBar 自带。滚动时由 `ScrollViewDelegate` 回传偏移：向下 ≥14 pt 收起（5 项栏缩到 86% 并淡出，选中项药丸从 62% 弹入），向上 ≥12 pt 或回到顶部、或点按药丸则展开；动画为 `View::animateSpring`（`beginsFromCurrentState`）。**第八轮修复**：收起/展开动画期间底栏带非单位缩放 transform，`layoutBar` 不再调用 `bar->setFrame`（会触发 UiUi identity 断言并中断整棵视图树 layout），改为直接更新 `outermostLayer` 的 bounds/position 保留 transform，`applyBarTransformsForSizeChange()` 在尺寸变化时按 `minimized_` 重算锚点缩放；`BH16` 守住。
- **选中态（UDF）**：点按底栏 → native 立即切页并经 `ShellHostView.onTabSelectedFromNative(index)` 回传 Kotlin → `ShellViewModel.onTabSelected` → `SetSelectedTabUseCase` → DataStore（`shell_selected_tab`）→ `uiState.selectedTab` → `UiUiNative.setSelectedTab(handle, ordinal)` → `selectTab()`（值相等直接返回，无回环）。进程重建后从 DataStore 恢复上次 tab。
- **页面内容**：媒体库仍是同一背景色的空白可滚动视图（`ScrollView` + 不可交互的空 `View`）；**发现页（index 2）** 与 **订阅页（index 3）** 为第十轮新增的 UiUi 原生页面（发现 5 入口 + LTX 过门；订阅 Hub/BOX 双区 + 导入/删除/选中/刷新，第一阶段）；**快闪页（index 1）** 是 `FlashPageView`：`FlashUiState → toNativePayload() → UiUiNative.setFlashState` 单向下发；视频帧由 `FlashPlayerController`（MediaPlayer + 离屏 EGL + glReadPixels）经 `presentFlashFrame` 直送 `uiui::ImageView`；用户操作以事件串 `onFlashEventFromNative` 回传 `FlashViewModel`；**设置页（index 4）** 为 MOM 0.12.0 等价移植（16 个页面构建器、Sheet/UIMenu/Alert/Toast、39 个设置 key），状态经 `setSettingsState` / `onSettingsEventFromNative` 双向同步。快闪 0.12.1 的识图/搜索/详情通过 `FlashRecognitionOverlay`（UiUi 视图）、`presentFlashImage` 与系统输入法 `BaseInputConnection` 接入。**第九轮修复**：`FlashPlayerController.kt` 的 GL 顶点 BL/BR/TL/TR 改用标准纹理坐标配对 `(0,0)(1,0)(0,1)(1,1)`（保留 `uTexMatrix` 与 `FrameImageSource` 的 `sourceY = h - 1 - y` 单次行翻转），修复视频画面上下颠倒（`BH17`）；`FlashCellView` 整屏手势层 `gestureView_` 从 `PassthroughView` 改为普通可命中的 `uiui::View`，修复单击唤出控件、双击播放/暂停、横向拖动快进全部失效（`BH18`）。**第十轮**：真实首帧门控消除首次黑色方块（仅 `onFrameAvailable` 后 drain/展示，`BH19`）；3 帧池背压 + 33ms 节流 + 当前条优先/相邻 3 条分级预热 + 原地像素/同尺寸 memcpy + `setFlashProgress` JNI 进度直推，治理掉帧（`BH20`）。
- **包体**：UiUi 顶层 CMake 在 `UIUI_BUILD_ANDROID=ON` 时总会定义 `KitGalleryAndroid`（画廊 + 27MB 资源）；本工程不链接它，并由 `packaging.jniLibs.excludes += "**/libKitGalleryAndroid.so"` 排除。
- **16 KB ELF 页对齐**：`target_link_options(UiUiShell PRIVATE "-Wl,-z,max-page-size=16384")`，实测 `LOAD Align 0x4000`，满足 Android 15+ 要求。
- **资源**：不注册 `KitGallery.resources` 等资源包；图标为自绘 `ipr::Path`，不依赖 `UIUI_BUILD_SYSTEM_RESOURCES`。