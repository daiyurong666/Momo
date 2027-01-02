# UiUiShell 架构说明

> 强制规则：整体 UI 框架使用 **UiUi（ktiays/UiUi）**；除此之外的分层、状态管理、数据流、依赖注入与线程模型遵循
> Android 官方应用架构指南 <https://developer.android.com/topic/architecture?hl=zh-cn>。

## 1. 分层总览

```
┌──────────────────────────── UI 层（app/src/main/java/com/hzs/mo/ui）────────────────────────────┐
│  MainActivity（唯一 Activity）                                                                      │
│    ├─ enableEdgeToEdge() + WindowInsetsController（状态栏/导航栏明暗与可见性）                       │
│    ├─ repeatOnLifecycle(STARTED) { viewModel.uiState.collect(shellHost::render) }   ← 状态向下       │
│    ├─ tabSelectedListener = { ordinal -> ShellTab.fromOrdinal(ordinal)?.let(viewModel::onTabSelected) } │
│    │                                                                                 ← 事件向上（native 底栏点按）│
│    └─ UiUiShellHost : UiUiHostView.HostDelegate                                                     │
│           ├─ ShellHostView（UiUiHostView 的子类）— surface / pointer / hover / scroll / environment  │
│           │      + onTabSelectedFromNative(index)：native 底栏点按回调（JNI GetMethodID）             │
│           └─ UiUiNative（JNI 门面，14 个 static native）                                             │
│  ShellViewModel（@HiltViewModel）                                                                   │
│    uiState: StateFlow<ShellUiState> = combine(observeAppearance(), observeSelectedTab(), ::ShellUiState) │
│                                          .stateIn(WhileSubscribed(5s))                              │
│    onAppearanceSelected(appearance) / onTabSelected(tab) → viewModelScope.launch { set… }           │
└─────────────────────────────────────────────────────────────────────────────────────────────────────┘
                              │ 依赖 UseCase（Domain 层接口，不依赖 Android）
┌──────────────────────────── Domain 层（纯 Kotlin，无 Android import）───────────────────────────────┐
│  model/ShellAppearance（System / Light / Dark）                                                     │
│  model/ShellTab（MediaLibrary / Flash / Discover / Subscriptions / Settings；ordinal = native 下标） │
│  repository/ShellRepository（interface：appearance + selectedTab 两条 Flow，setAppearance / setSelectedTab）│
│  usecase/ObserveShellAppearanceUseCase、SetShellAppearanceUseCase                                  │
│  usecase/ObserveSelectedTabUseCase、SetSelectedTabUseCase                                          │
└─────────────────────────────────────────────────────────────────────────────────────────────────────┘
                              │ 仓库实现（接口反转）
┌──────────────────────────── Data 层（app/src/main/java/com/hzs/mo/data）─────────────────────────┐
│  ShellRepositoryImpl（@Singleton，组合数据源，Single Source of Truth）                               │
│  datasource/ShellPreferencesDataSource（DataStore Preferences：key = "shell_appearance" / "shell_selected_tab"）│
└─────────────────────────────────────────────────────────────────────────────────────────────────────┘
                              │ Hilt（SingletonComponent）
              DataStoreModule（@Provides DataStore<Preferences>） + RepositoryModule（@Binds ShellRepository）
```

native 层（`app/src/main/cpp/`）：
- `UiUiShell.cpp`：JNI 门面 + `Session`（`AndroidHost` + 根控制器 `ShellRootViewController`）。`createSession` 的工厂 lambda 创建根控制器（try/catch，失败打印日志并返回 nullptr）；`setAppearance` / `setSelectedTab` 分别把状态下发给根控制器。
- `ShellRootViewController.h/.cpp`：`uiui::ViewController` 子类 = 根视图 + 5 个空白滚动页（`uiui::ScrollView`）+ 整条底栏 `tabBar_`（5 项 `uiui::TabBar`）+ 最小化态药丸 `compactBar_`（1 项 `uiui::TabBar`）。滚动方向/位移阈值驱动的 Safari 式自缩放（`animateSpring` + `ipr::Transform3D` 底边锚定缩放）。
- `ShellTabTemplates.h/.cpp`：5 个 tab 的模板内容（自绘 `ipr::Path` 图标 + `StringLayout` 中文标题 → 4×4 超采样 → 预乘 BGRA `ipr::ImageSource` → 94×54 pt / scale=3 的 `ipr::ImageContent`）。

**底栏布局**（`ShellRootViewController::layoutBar`，与 UiUi 官方 `TabBarDemo` 一致）：`TabBar::sizeThatFits` 在手机返回 `{超级视图宽, 49 + 底部安全区}`（platter 左右内缩 21 pt、高 62 pt），在 Pad 返回 `{min(可用宽, 16 + 86 × 项数), 62}`。最小化态药丸 = 1 项时的同一规则（手机 102 pt 宽，Pad 同公式），在手机布局中 TabBar 自己把 platter 居中绘出。

**自缩放状态机**：`minimized_`（false 展开 / true 收起）+ `scrollAccumulation_`（方向累计位移）+ `animationGeneration_`（每次切换自增，旧动画 completion 以 generation 比对后丢弃）。收起：`tabBar_` alpha 1→0、scale 1→0.86（底边锚定）→ 完成后 `hidden`；`compactBar_` 62%→100% 淡入、可点。展开反向。

## 2. 单向数据流（UDF）

### 2.1 外观

```
用户/系统事件 ──► MainActivity / UiUiShellHost ──► ShellViewModel.onAppearanceSelected()（事件向上）
                                                         │ viewModelScope.launch
                                                         ▼
                                       SetShellAppearanceUseCase ─► ShellRepository.setAppearance()
                                                         │ DataStore.edit（事务写入）
                                                         ▼
                                       DataStore.data（Flow）─► ShellRepositoryImpl.appearance
                                                         │
                                       ObserveShellAppearanceUseCase ─┐
                                                         ▼            ├─ combine ─► StateFlow<ShellUiState>
                         uiState ──► MainActivity.collect ──► UiUiShellHost.render()
                                                         ▼
                                        UiUiNative.setAppearance(handle, 0/1/2) ──► ShellRootViewController::setOverrideUserInterfaceStyle
```

### 2.2 底栏选中 tab（0.3 新增）

```
用户点按底栏 ──► uiui::TabBar::handleSelection ──► ShellRootViewController::handleTabBarSelection(index)
                     │ ① native 立即 applySelectedTab(index)：切页、同步 compactBar_ 模板（若 minimized 则展开）
                     │ ② onTabSelected_(index)
                     ▼
        JNI CallVoidMethod ──► ShellHostView.onTabSelectedFromNative(index)   （JNI 线程 = Android 主线程）
                     ▼
        UiUiShellHost.tabSelectedListener ──► MainActivity ──► ShellTab.fromOrdinal(index)?.let(viewModel::onTabSelected)
                     ▼
        SetSelectedTabUseCase ─► ShellRepository.setSelectedTab(tab) ─► DataStore.edit("shell_selected_tab")
                     ▼
        ObserveSelectedTabUseCase ─► combine ─► uiState.selectedTab ─► UiUiShellHost.render(state)
                     ▼
        UiUiNative.setSelectedTab(handle, ordinal) ─► ShellRootViewController::selectTab(index)
                     ▼
        applySelectedTab：index == selectedIndex_ → 直接返回（不回传 Kotlin，无回环）
```

- 状态层下发的其它值（进程重建后 DataStore 恢复的非 0 tab）：`selectTab(index)` → `applySelectedTab` 切页、`tabBar_->setSelectedIndex(index, false)` 同步透镜与选中项、`compactBar_` 换模板；若处于最小化态则 `expandBar(false)`。
- `TabBar::setSelectedIndex` 不触发 `selectionChanged`；只有用户手势（`ContinuousSelectionGestureRecognizer`）结束才会回调，这也是不会形成回环的依据。

- **单一事实来源（SSOT）**：外观偏好与选中 tab 只存在 DataStore；UI 不自持副本，`ShellViewModel.uiState` 只是它们的映射。
- **状态不可变**：`ShellUiState` 为 `data class`，只由 ViewModel 通过 StateFlow 推送。
- **事件向上**：Activity / host 只调用 ViewModel 方法，不直接写状态。
- **生命周期安全**：`stateIn(viewModelScope, WhileSubscribed(5s), ShellUiState())` —— 配置变更（旋转、深浅模式切换）不丢状态；UI 不可见 5 秒后停止上游订阅。
- **UI 层收集**：`repeatOnLifecycle(Lifecycle.State.STARTED)`，后台自动取消收集。
- **字段级去重**：`UiUiShellHost.render()` 用 `renderedAppearance` / `renderedTab` 分别去重；`start()` 后清空缓存以对新 native 会话全量下发。

## 3. 依赖注入（Hilt）

| 绑定 | 位置 | 生命周期 |
| --- | --- | --- |
| `DataStore<Preferences>`（文件 `shell_preferences`） | `di/AppModule.kt` → `DataStoreModule` | `@Singleton` |
| `ShellRepositoryImpl` → `ShellRepository` | `di/AppModule.kt` → `RepositoryModule`（`@Binds`） | `@Singleton` |
| UseCase（构造注入，外观 ×2 + tab ×2） | `domain/usecase/` | 无状态 |
| `ShellViewModel`（`@HiltViewModel`） | `ui/shell/ShellViewModel.kt` | 随 Activity 的 `ViewModelStore` |
| `ShellApplication`（`@HiltAndroidApp`） | `ShellApplication.kt` | 进程级组件 |
| `MainActivity`（`@AndroidEntryPoint`） | `MainActivity.kt` | — |

## 4. UiUi 与 Android 的边界

| Android/架构侧 | UiUi native 侧 | 说明 |
| --- | --- | --- |
| `ShellAppearance.System/Light/Dark` | `uiui::UserInterfaceStyle::Unspecified/Light/Dark`（0/1/2） | 映射在 `UiUiShellHost.toNativeAppearance()`；C++ `setAppearance` 再转枚举 |
| `ShellTab`（ordinal 0..4） | `TabBar` 项下标 0..4（媒体库/快闪/发现/订阅/设置） | `UiUiNative.setSelectedTab(handle, ordinal)` ↔ `onTabSelectedFromNative(index)`；两侧顺序必须一致 |
| `UiUiHostView.HostDelegate` 回调 | `AndroidHost::attachSurface/tick/pointerEvent/...` | `UiUiShellHost` 逐项转发，参数顺序一致 |
| `onStatusBarStyleChanged(int)` | `StatusBarStyle` 0/1/2 | MainActivity 翻成 `isAppearanceLightStatusBars`（1=深色背景→浅色图标；2=浅色背景→深色图标；0=跟随系统） |
| `onHomeIndicatorAutoHiddenChanged(bool)` | Home indicator 自动隐藏 | 隐藏/显示导航栏（`BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE`） |
| `enableEdgeToEdge()` | 安全区来自 `onUpdateEnvironment(safeTop…)` | Activity 全屏绘制，UiUi 负责内容避让系统栏；底栏高度/位置按 `safeAreaInsets()` 计算 |
| `onTrimMemory()` | `AndroidHost::trimMemory()` | 仅在 ≥ `TRIM_MEMORY_RUNNING_LOW` 时调用 |
| `OnBackPressedDispatcher` | `AndroidHost::handleBackPressed()` | UiUi 未消费时交还系统 |

JNI 门面 `UiUiNative` 的符号为 `Java_com_hzs_mo_ui_host_UiUiNative_*`，与 C++ 侧函数名一一对应（0.4 起共 18 个：createSession、destroySession、attachSurface、resizeSurface、detachSurface、tick、setAppearance、**setSelectedTab**、**setFlashState、setFlashThumbnail、presentFlashFrame、setFlashVideoSize**、updateEnvironment、pointerEvent、hoverEvent、scrollWheelEvent、trimMemory、handleBackPressed）。
`proguard-rules.pro` 对 `UiUiNative`、`me.ktiays.uiui.**`、`UiUiHostView` 的 native 回调方法，以及 **`ShellHostView.onTabSelectedFromNative(int)`**、**`ShellHostView.onFlashEventFromNative(java.lang.String)`** 做了 keep（后者是 R8 下 `GetMethodID` 能找到方法的前提）。

**native 库加载时机**：`UiUiNative` 类内的 `static { System.loadLibrary("UiUiShell"); }`。`UiUiShellHost.start()` 首次调用
`UiUiNative.createSession(view)` 时触发类初始化 → `dlopen libUiUiShell.so` → `JNI_OnLoad` 用
`FindClass("me/ktiays/uiui/AndroidPlatformGraphics")` 注册 IPR 图形桥 → 解析 14 个 JNI 符号。
`UiUiHostView` 构造函数本身不调用 native，所以加载放在 `UiUiNative` 里即可覆盖所有 native 调用路径
（0.1 曾漏掉静态块，导致 `createSession` 抛 `UnsatisfiedLinkError`，应用启动即崩溃，0.2 修复）。

**自定义视图的边界**：`ShellHostView` 继承 `UiUiHostView`（`SurfaceView` 子类）以增加一个 native 回调入口，不触碰 UiUi 上游；
`ShellRootViewController` 继承 `uiui::ViewController`，`ShellTabTemplates` 用 `ipr::Path / ImageSource / uiui::StringLayout / uiui::ImageContent` 在应用侧生成模板位图。

## 5. 线程与协程模型

- UI 层全部在主线程：Activity 生命周期、`StateFlow` 收集、`render()`（`setAppearance` / `setSelectedTab`）、native 回调（attach/tick/pointer/wake/haptic/status bar/home indicator/`onTabSelectedFromNative`）都在主线程。
- ViewModel 的异步工作都在 `viewModelScope`（`Dispatchers.Main.immediate`）；`SetShellAppearanceUseCase` / `SetSelectedTabUseCase` 是 `suspend`，DataStore 写入切到自己的 IO 调度器，不阻塞主线程。
- Data 层只暴露 `Flow` / `suspend`，内部决定调度器；Repository 接口没有 `Context`、`View` 等 Android 类型。
- native 回调（wake / haptic / status bar / home indicator / tab 选中）通过缓存的 jmethodID 调回 Java 公开方法，异常用 `clearJNIException` 清理。
- 滚动 delegate（`PageScrollDelegate`）由 `ShellRootViewController` 用 `std::vector<std::shared_ptr<ScrollViewDelegate>>` 强引用持有（`ScrollView` 内部只存 `weak_ptr`），生命周期与根控制器一致。

## 6. 配置变更与进程状态

- `MainActivity` 在 Manifest 声明 `configChanges`（orientation/screenSize/density/uiMode 等），旋转不重建；重建时状态从 DataStore 重新读出并经 `uiState` 推给 UiUi。
- 外观偏好与选中 tab 落盘在 `shell_preferences`（`shell_appearance` / `shell_selected_tab`），进程被杀后重启仍然生效；恢复的 tab 经 `setSelectedTab` 同步到 `tabBar_` 选中态。
- Activity `onConfigurationChanged` 时重新计算状态栏图标明暗（`Default` 样式跟随系统深浅模式）。
- 根视图尺寸变化（旋转、分屏、折叠）时 `viewDidLayoutSubviews` 重新计算底栏 frame，并把页面内容高度更新为 `max(H × 2, H + 600)`（`sizeChanged` 时重设，不重置滚动位置）。

## 7. 测试策略

- JVM 单元测试（`app/src/test/java`，0.4 起共 47 项）：除下述 `ShellViewModelTest` 9 项外，新增快闪 38 项——`FlashParserTest`(6)、`FlashContentFilterTest`(8)、`FlashFeedEngineTest`(17)、`FlashUiStateTest`(7)，`FakeFlashRepository` 为内存替身；`ShellViewModelTest` 覆盖初始状态（外观 + 首个 tab）、两条仓库 Flow 推送 → `uiState`、外观事件 → 仓库写入 → 状态更新、tab 事件 → 仓库写入 → `selectedTab` 更新且不影响外观、`ShellAppearance.fromName` 回退、`ShellTab` 顺序/`ordinal`/`storageKey`、`fromOrdinal` 越界、`fromStorageKey` 回退；`FakeShellRepository` 为内存替身（外观 + tab 两条 StateFlow），`MainDispatcherRule` 替换 `Dispatchers.Main`。
- 纯静态检查：`android analyze <apk>`、`android describe`、`aapt2 dump badging`、`apksigner verify`、`zipalign -c -P 16`、`dexdump`/`llvm-nm`/`llvm-readelf` 检查 JNI 符号、R8 keep 与 16KB 对齐。
- 真机/模拟器：需在具备 `/dev/kvm` 或真机的环境执行 `gradle installDebug` + `adb shell am start`；本环境无设备（`adb devices` 为空），相关项在构建报告中标记「未验收」。

## 8. 设计取舍

- **Domain 层保留 UseCase 而非直调 Repository**：外观与 tab 各一对 Observe/Set，保持「ViewModel → UseCase → Repository」的依赖方向，后续加页面/数据源不改 UI 层。
- **不使用 Compose / XML 布局**：UiUi 自有的视图系统渲染到 `SurfaceView`，Activity 只作为宿主；edge-to-edge 与系统栏仍按 Android 规范用 `WindowInsetsControllerCompat` 处理。
- **两个 TabBar 实现「塌缩为选中项药丸」**：UiUi `TabBar` 没有内置 minimize 行为；复用它自己的 Liquid Glass / 透镜 / FlexInteraction 需要一个 5 项完整栏和一个 1 项药栏，由应用层在两者间做弹簧过渡。没有自绘玻璃，也没有改上游 TabBar。
- **自绘矢量图标而非 SF Symbols**：`Image::systemNamed` 依赖 `UIUI_BUILD_SYSTEM_RESOURCES=ON` 的自带符号资源（且许可受限），`LayerOutputContent` 拼合又要求 layer 在场景中；改用 `ipr::Path` 在 24×24 单元框画 5 个图标、4×4 超采样，再与 `StringLayout` 标题合成为一张模板位图。模板是白色蒙版（TabBar 只取 alpha 做 vibrancy），深浅模式统一由 TabBar 的材质着色。
- **原生立即切页 + 状态层异步确认**：点按 tab 时 native 先切页（无等待 DataStore 的延迟感），Kotlin 侧写库后回传同一下标时 native 检测到 `selectedIndex_` 相同直接返回；若写库失败，`renderedTab` 仍等于新值——这是空壳里的已知简化（DataStore 写失败仅影响重启后的恢复，界面已切换）。
- **仅 arm64-v8a**：与 UiUi 官方 Android 目标一致，减小包体（IPR/UiUi 静态库体积大）。
- **外置 UiUi 源码引用（`../UiUi`）**：不把框架源码拷进本仓库，升级 UiUi 只需更新同级目录；`-PuiuiRoot=` 可指向任意位置。
## 9. 快闪页（0.4 新增）

- **分层**：`domain/flash/{MiniJson,FlashParser,FlashContentFilter,FlashFeedEngine}`（纯 Kotlin，无 Android 依赖）← `domain/repository/FlashRepository` ← `data/FlashRepositoryImpl`（HttpURLConnection + org.json 原子写快照/过滤缓存 + SharedPreferences 收藏/自动刷新设置）；`ui/flash/FlashViewModel` 是唯一状态枢轴，`ui/flash/FlashUiState` 是不可变状态快照。
- **数据流**：`FlashViewModel.uiState: StateFlow<FlashUiState>` → `MainActivity` 收集 → `UiUiShellHost.renderFlash`（payload 去重 + 缩略图按 itemId 去重）→ `UiUiNative.setFlashState / setFlashThumbnail` → `FlashPageView::applyState`（无状态呈现）。用户事件（`active|i`、`refresh`、`mute`、`favorite`、`download`、`recognize`、`recognizeClose`、`playPause`、`scrubBegan`、`scrub|ms`、`scrubEnded`、`seek|ms`、`rotate|landscape|portrait`、`retry`）经 `ShellHostView.onFlashEventFromNative(String)` → `MainActivity.handleFlashEvent` → `FlashViewModel.on*`。
- **视频通道（决定：CPU 读回后交给 UiUi ImageView）**：`FlashPlayerController` 在主线程创建 `MediaPlayer`，GL 线程用 EGL14 pbuffer + OES 外部纹理（`SurfaceTexture` → `outputSurface` 给播放器），`OnFrameAvailableListener(listener, glHandler)` 触发 `updateTexImage` → `glReadPixels`（自下而上 RGBA）→ 50ms 节流、长边 ≤640px → 主线程 `onFrame` → `frameListener` → `pushFlashFrame` → `UiUiNative.presentFlashFrame` → native 转预乘 BGRA 顶行优先 → `FrameImageSource` → cell 内 `uiui::ImageView`。不叠加任何原生 Surface/TextureView，不改 UiUi 上游（`UiUiHostView` 是 OPAQUE Vulkan swapchain 的 SurfaceView，透明叠层与 TextureView 都会盖住或需改上游，已排除）。
- **控件**：全部 `VisualEffectView(GlassEffect::effectWithStyle(Regular)->setInteractive(true))` / `uiui::ImageView`（模板 tint）/ `uiui::Label`；手势用 `TapGestureRecognizer` / `PanGestureRecognizer`（整屏横向 scrub 0.9×时长、双击 playPause、单击显隐控件 + 4s `uiui::Timer` 自动隐藏）。
- **进入/离开 tab**：`MainActivity` 收集 `ShellUiState.selectedTab` 时同步调 `FlashViewModel.onSelectedTabChanged(tab)`；进入 → `engine.hydrate()`（12h 快照 + 24h 过滤缓存）→ `loadFirstPageIfNeeded()` → 首次 `reshuffle()` → 缩略图预取 → `syncPlayer(forceRestart=true)`；离开 → `player.stop()`、暂停并重置进度与识图卡。
- **自动刷新**：VM `init` 起每 60s 轮询 `repository.autoRefreshHours()`；到期且处于快闪页、非加载中时 `engine.refresh()` + Toast「已自动刷新」。
- **测试与边界**：47 项 JVM 单测覆盖解析/过滤/引擎/状态协议；视频解码、EGL 出帧、手势、转屏、真机网络与下载落盘均为「真机未验收」（无设备环境）。
