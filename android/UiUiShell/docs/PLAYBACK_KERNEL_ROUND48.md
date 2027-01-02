# 第四十八轮：WeBox 双播放内核接入 + 设置页入口 + 订阅 Hub/BOX 上游等价修复

日期：2026-12-29　版本：0.4.4（build 8，同版本重建，不滚动版本）

## 1. 输入与参考

- 用户上传 `WeBox-0.2.4-175-beta-playback-kernels.zip`（WeBox 0.2.4(175) 静态提取播放内核包）：
  - MPV：`libplayer.so` JNI 门面 + `libmpv.so` + FFmpeg 运行库（libavcodec/libavformat/libavutil/libswresample/libswscale/libavfilter/libavdevice）+ `libc++_shared.so`，仅 `arm64-v8a`；`is/xyz/mpv/MPVLib.java`；
  - ExoPlayer：AndroidX Media3 `1.11.1`（与包内官方完整源码版本一致）。
- 订阅上游参考：`mom_src/extracted_0.12.1/Sources/MOMBox/BOXViews.swift` 与 `BOXModels.swift`。

## 2. 本轮改动

### 2.1 WeBox 双播放内核接入

- `app/src/main/jniLibs/arm64-v8a/` 随包引入 MPV 全部 10 个 `.so`；`assets/mpv-cacert.pem` 与 `assets/licenses/` 保留 TLS CA 与上游许可证。
- `app/src/main/java/is/xyz/mpv/MPVLib.java` 原样保留 JNI 类名/包名/方法名；`proguard-rules.pro` 新增 `-keep class is.xyz.mpv.**`，避免 R8 裁剪 `Java_is_xyz_mpv_MPVLib_*`。
- `gradle/libs.versions.toml` 与 `app/build.gradle.kts` 接入 `androidx.media3:media3-exoplayer / media3-exoplayer-hls / media3-exoplayer-dash / media3-common:1.11.1`。
- 新增 `ui/player/SurfaceFramePipeline.kt`：把 ExoPlayer / MPV 输出到 `Surface` 的画面经 `SurfaceTexture + EGL pbuffer + glReadPixels` 转换成 UiUi ImageView 消费的 RGBA 帧，保持真实首帧门控、3 帧轮转上限、33ms 节流，不向 UiUi 视图树引入 Android 原生播放控件。
- 新增 `ui/player/KernelFramePlayerController.kt`：
  - ExoPlayer：`ExoPlayer.Builder + DefaultMediaSourceFactory + DefaultHttpDataSource`，支持 MP4/HLS/DASH、请求头、播放/暂停/seek/倍速/静音/结束回调；
  - MPV：`MPVLib.create/init/attachSurface/loadfile`，固定 `vo=gpu`、`gpu-context=android`、`opengl-es=yes`、内置 CA `tls-ca-file`，`hwdec` 由设置项决定（`mediacodec-copy` / `mediacodec,mediacodec-copy` / `no`）；全部 MPV 调用在专用 `MpvKernel` 线程串行执行。
- 新增 `domain/model/PlaybackKernelModels.kt`：`PlaybackKernel`（system/exo/mpv）与 `MpvHwdec`（copy/zero/off）。
- `ui/flash/FlashPlayerController.kt` 实现统一 `VideoPlaybackController` 接口；`DiscoverViewModel` 的 ONE 播放器按设置页内核切换，MPV 仅在 `arm64-v8a` 且随包 `libmpv.so/libplayer.so` 存在时启用，否则回退系统 MediaPlayer；快闪页继续固定系统 MediaPlayer 帧通路，避免回归。

### 2.2 设置页新增「播放内核」与「MPV 硬件解码」

- `SettingsModels.kt`：`PlaybackSettings` 持久化 `playbackKernel`/`playbackMpvHwdec`，新增 `kernelLabel`、`mpvHwdecLabel`、`kernelSummary`、`kernelDetail`。
- `SettingsReducer.kt` 支持 `playbackKernel`、`playbackMpvHwdec` 事件；`SettingsUiState.kt` 输出 `playbackKernel*`/`playbackMpvHwdec*` 协议字段。
- `SettingsViewModel.kt` 在状态更新时同步写入 `PlaybackKernelPrefs` 轻量镜像，供起播路径同步读取。
- `SettingsPageView.cpp`：「播放」Sheet 新增「播放内核」（系统播放器 / ExoPlayer（Media3 1.11.1） / MPV（WeBox libmpv））与「MPV 硬件解码」（硬解副本 / 硬解零拷贝 / 软件解码）两项，主设置行摘要显示当前内核，Sheet 差异键与说明文案同步更新。

### 2.3 订阅 Hub / BOX 对齐上游

- BOX 来源页筛选（对齐 `BOXCatalogViewModel.selectFilters/selectFilter/start`）：
  - 新增 `ui/subscription/BoxFilterModels.kt`：只解析 `type=select`、`key` 非空、`options.value` 非空；标签缺省回退 value 或 key；
  - 进入 BOX 来源页时先取 `runtime.filters()`，失败不阻断列表；`list/search` 请求携带 `BoxFilterParser.toRequestObject(...)`；
  - `SubscriptionViewModel` 处理 `boxFilter|key|value`（再次点已选项清空）与 `boxFilterClear`，重置列表并刷新计数；
  - `DiscoverSubscriptionPages.cpp` 工具栏新增「筛选」胶囊（显示已选数量），点击打开可滚动液态玻璃筛选面板，选项来自当前 BOX 内容源声明。
- Hub 播放请求头保护（对齐上游 `HubPlayerView` 请求头注入语义）：
  - `playEpisode` 解析到 `headers` 后经 `BoxLoopbackGateway.register(url, "", url, headers)` 生成 127.0.0.1 回环地址再交给外部播放器，避免 Referer/Cookie 头丢失造成 403；无请求头保持直链。

## 3. 验证与边界

- 本轮验证：JVM 单测 `Round48PlaybackKernelTest` 4 条；BH61 门禁；三大门禁族；Debug/Release 构建；APK 静态形态检查（arm64-v8a、MPV 库/证书打包、签名与 zipalign）。
- **真机未验收 BH61**：本环境无 `adb` 设备、无 `/dev/kvm`；ExoPlayer/MPV 在真实设备上的 SurfaceTexture 出帧、音画同步、MPV `gpu-context=android` 对 SurfaceTexture 的兼容性、真实站点 HLS/MP4 播放、BOX 筛选面板滚动与点击、Hub 回环请求头播放均未做真机/实网验收。上游 WeBox 包本身亦声明为静态提取材料，未做真机播放验证。
- MPV 仅随包提供 `arm64-v8a`；其它 ABI 或库缺失时自动回退系统播放器（`PlaybackKernelPrefs.isMpvBundled`）。
- 版本保持 `0.4.4 / versionCode 8` 不滚动；更新清单继续使用 GitHub Release 直链与同版本 `build_id`。