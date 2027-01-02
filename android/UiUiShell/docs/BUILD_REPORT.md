# MOM-Android 0.4.4 验收报告（第五十九轮：发现封面加速 + ONE 自适应 + LTX精选/JAV 等价 + 图标核查 + 底栏）

## 范围与版本

- 应用：MOM-Android（包名 `com.hzs.mo`，启动器显示名 `MOM`）
- 版本：**0.4.4（build 8）**，用户未要求「滚动版本」，同版本重建（`versionName=0.4.4` / `versionCode=8` 不变）。
- 当前构建标识：`UPDATE_BUILD_ID=15d87c1d0c551fa6`（第58轮旧构建 `dc9cc1e475f4ba62`）。
- 本轮依据：用户要求「发现页封面加载太慢；ONE 封面按屏幕宽度自适应封面比例与列数；用项目代码实测全模块分类/封面秒加载/视频秒播放、回环网关/HLS/分片器/解密与 iOS 0.13.0 等价；核查所有图标；底栏收起像 Safari 搜索靠左、选中色改 iOS 健身 App 绿色」。
- 硬约束保持：液态玻璃只使用 UiUi 官方 `GlassEffect`（`Regular` / `Clear`）；只保留 `arm64-v8a`；原生库 DEFLATE 压缩；165Hz 适配与防卡死链路不回退。

## 第五十九轮改动

### 1. 发现页封面加速
- `DomainHttp.kt`：成功读完后不 `disconnect()`，启用 `http.keepAlive=true` / `http.maxConnections=16`，复用 TCP/TLS 连接；失败路径仍断开。
- `CoverCache.kt`：缓存目录 `discover_covers_v2`，`COVER_MAX_SIDE=900`（对齐 iOS `OneImageLoader.downsample(maxPixel:900)`），并发默认 12、预取硬上限 420；ONE 动图 WebP（4–5MB ANIM）用 HTTP Range 先取 128KB（必要时 1MB）头段，解析首个 `ANMF` 帧的 `VP8 `/`VP8L` chunk 重包为可解码静帧 WebP（`VP8 ` 与 `VP8L` 判断修正）；HTTPS 默认校验失败（私有出口证书链）时对公开封面回退 `insecureHttpsGetBytes`；黄果/买瓜 AES-128-CBC 解密保持不变。
- `AsyncImageDecoder.cpp`：解码 worker 2 → 3；`DiscoverViewModel.prefetchCovers` 并发恢复为 12（第46轮契约并更快）。

### 2. ONE 封面按屏宽自适应（对齐 iOS 0.13.0 `OneViews.swift`）
- `DiscoverSubscriptionPages.cpp`：ONE 时间线由固定单列改为自适应网格（列宽 min 300 / max 420 / gap 8，`floor((usable+8)/(min+8))` 求列数，16:9 封面随列宽等比缩放，`oneCardHeightFor` / `buildOneVideoCard(item,index,cardW,accent)`）；ONE 专区 min150 / max240、默认 3:4（`zoneColumns` / `oneZoneCardHeightFor` / `buildOneZoneCard`）。
- `OneSource.kt`：ONE“全部”双 model（3/6）改并发竞速；`orderPlaybackPlan` 同时排序 MP4 与 HLS；`orderCandidates` 使用 `ExecutorCompletionService`，首个可达线路立即置顶后返回；`published_at` 兜底。

### 3. 播放等价与实网探针（宿主机测试，不是真机）
- ONE 回环网关 `OneMediaResourceLoader`：`OneHlsCrypto`（内置 key `saIZXc4yMvq0Iz56`，AES-128-ECB/PKCS5；清单明文与 TS 解密/明文透传）、64MB 缓存、Range 切片。
- JAV 回环网关 `JavPlaybackGateway`/`JavPlaylistFilter`：127.0.0.1 租约、请求头注入、手动重定向、Range、HLS 改写、广告分片过滤、JPLP/JPVR 容器解包；修复 `JavPlaybackSource.resolveJavPlayPro` 误过滤 `.png` 导致 javplaypro `asset.url=*.png`（PNG 内嵌 JPLP）全部“没有可播放的正片资源”：放行 javplaypro / `/sp/` PNG 并交给网关解包。
- LTX精选按 iOS 0.13.0 `LTXSelectLocalClient` 纯本机直连 javcosmos（不用 MOM-Cloud）：五分类（recent/rated/daily/weekly/sales），`rated` 走 `parseZoneHtml`，过门/登录并行安全（`gateReady/loginReady @Volatile`），详情/磁力并行，播放走 javcosmos `/api/video/prepare` → `/api/video/sessions` → `/api/video/media/stream`。
- 实网探针（`Round59LiveParityTest`，云主机出口 + 本机 mihomo 代理或直连，**非真机**）：
  - ONE：feed 3450ms / 131 条；封面 8/8 总 1.6s（3 张 ANIM WebP 首帧 15/48/17KB，原 4.8/3.5MB）；detail 577ms、orderMs 197ms、HLS 8 条；回环 manifest 552ms、首分片 1.1MB/1361ms、TS 头 `47 40 11 10 00 42 f0 25`。
  - JAV：feed 2095ms / 60 条；封面 8/8 607ms；SNOS-334 detail 481ms、resources 11、resolve 384ms；回环 manifest 669ms、首分片 1.39MB/563ms、TS 有效。
  - 黄果：feed 603ms / 30 条、封面 8/8 288ms（解密 JPEG）；detail 986ms、resources 21、播放地址已取到 m3u8。
  - 买瓜：feed 985ms / 25 条、封面 8/8 487ms（解密 JPEG）；detail 367ms、resources 1。
  - LTX精选：五分类 23/24/50/50/19 条；封面 8/8（代理 0.79s，无代理直连 DMM 4.36s）；详情 3742ms、resources 13（magnet 12、ed2k 0）；**播放列表源站侧 403**：javcosmos `/api/video/sessions` 返回的 playlistUrl 当前返回 `Upstream error: 403 Forbidden`，多作品（IPZZ-033/246/672 等）、多 variant、直连/代理均复现；请求流程与 iOS 0.13.0 一致，属上游源站侧，客户端回环网关能力已由 ONE/JAV 两条链路实测；**LTX精选源站播放本轮未通过，待上游恢复复测，不伪造通过**。

### 4. 图标核查
- 新增 `tools/gates/icon_audit/audit.py`（宿主机 g++ 桩编译 `SettingsIcons.cpp`/`FlashIcons.cpp` 枚举逐枚渲染 72×72 检查非零 alpha）；结果：设置 **52/52**、快闪 **27/27** 全部非空；6 张品牌 PNG 签名尺寸有效、5 个底栏模板与 5 个启动图标存在。
- `AndroidManifest.xml` 原来缺少 `android:icon`，已从 iOS 0.13.0 `AppIcon-1024.png` 生成 `mipmap-{mdpi,hdpi,xhdpi,xxhdpi,xxxhdpi}/ic_launcher.png` 并补 `android:icon` / `android:roundIcon`。

### 5. 底栏
- `ShellRootViewController.cpp`：Phone 收起态 `compactBar_` 使用 `frame = {0.0, height-fitted.height, min(width,144.0), fitted.height}`（102pt 药丸居左显示，约 21pt 左边距；Pad `safe.left+21`），不再整屏居中；保留 identity transform。
- `tabBar_` 与 `compactBar_` 均 `setTintColor(uiui::Color(0.66f,1.0f,0.0f,1.0f))`（#A8FF00，iOS 健身 App 绿）。

### 6. 测试/门禁/文档登记
- 新增 `DiscoverRound59Test` 5 条（ANIM WebP VP8L/VP8 首帧、截断/ALPH 拒绝、ONE AES-ECB 解密/明文透传、JAV 广告分片过滤、JavPlayPro PNG→JPLP 回环解包）；新增/扩展 `Round59LiveParityTest` 实网探针；`REQUIRED_TEST_CLASSES` 登记 5 条。
- `run_gates.py`：新增 **BH72** `discover_covers_one_layout_ltx_icons_round59`（含正反夹具、宿主机图标审计）；BH71 改判 LTX精选为纯本机 javcosmos（禁止 `MOMCloudClient` / cloud.ltxSpotlight / cloud.peachFetchHtml）。
- 新增 `docs/ROUND59_DISCOVER_LTX_ONE_ICONS.md`；`docs/GATES.md` 登记 BH72。

## 静态验证（已完成）

- 全量构建：`./gradlew :app:assembleDebug :app:assembleRelease :app:testDebugUnitTest` → **BUILD SUCCESSFUL**（`../build_round59_full.log`，2m20s）；Kotlin/Java 告警 0、C/C++/CMake 告警 0、R8 Missing class 0。
- JVM 单测：**70 个测试类 / 364 条用例（0 failures、0 errors、7 条既有/实网跳过）**，含新增 `DiscoverRound59Test` 5 条。
- `tools/gates/run_gates.py --selftest`：**ALL PASS**（含 BH72 正反夹具）。
- `tools/gates/run_gates.py --test-results app/build/test-results/testDebugUnitTest --build-log ../build_round59_full.log --apk-dir ../dist --record`：三大门禁族 **87 项 ALL PASS**（含 BH72，见 `../gates_round59_record.log`）。
- 产物（`dist/`）：
  - Release APK：`MOM-Android-0.4.4-release.apk`（22,028,867 字节，SHA-256 `39c14e30f5c5015aa5c5efcf387408fa629a008776f88c923fdf223b09ffbd06`，`apksigner verify` 通过，`zipalign -c -P 16` 通过，仅 `arm64-v8a`，versionCode=8 / versionName=0.4.4）。
  - Debug APK：`MOM-Android-0.4.4-debug.apk`（SHA-256 `d44528c39759b2113fbb0735fc7f6679f752fef09c06a07c7c899f91624698f8`）。
  - 更新清单：`UiUiShellUpdate.json`、`UiUiShell/docs/UiUiShellUpdate.json`、`dist/UiUiShellUpdate.json` 一致（`build_id=15d87c1d0c551fa6`、`apk_size=22028867`、`apk_sha256` 与 Release APK 一致；更新说明为通俗 1.–17. 列表）。
  - 源码 ZIP：`dist/MOM-Android-0.4.4-source.zip`（排除构建缓存 `.cxx` 等，含本轮源码/测试/门禁/文档/台账）。
  - 报告与校验和：本文件（与 `dist/MOM-Android-0.4.4-BUILD_REPORT.md` 一致）、`dist/MOM-Android-0.4.4-SHA256SUMS.txt`。

## 真机验收边界（真机未验收）

当前环境无 adb 真机、无 `/dev/kvm`；以下项**仅完成静态检查、构建、单测、全量门禁与宿主机实网探针，真机未验收**：

- 发现页真实设备网络下封面秒开体感、ONE 动图首帧静图显示（GIF 原图仍可能 1.38–3.15MB 全量下载）；
- ONE 时间线/专区在不同屏宽（尤其 REDMI K Pad 2 165Hz 平板）自适应列数、封面比例与横向留白像素观感；
- 底栏收起态靠左位置与 iOS 健身绿选中色（展开/收起切换、深浅模式）；
- 桌面启动图标、设置 52 个图标、快闪 27 个图标的真机显示效果；
- ONE/JAV/LTX精选真机播放：ONE/JAV 回环链路宿主机探针通过但真机解码/首帧待测；LTX精选播放当前受 javcosmos 源站 403 阻断，未取得可用播放列表，待上游恢复后真机复测；
- LTX精选无代理真机网络耗时（云主机直连 DMM 2.4–8s 仅反映云主机线路）、其他模块实网稳定性与 165Hz 帧率；
- 第58轮动态背景/默认授权弹窗/首次授权返回不卡死链路本轮未做真机回归。
- 需用户安装 `build_id=15d87c1d0c551fa6` 后上传 `app.log` / `render.log` 复核。


## 第六十轮（0.4.4 / build 8，同版本重建）

- 整改项：字体/字号对齐 iOS 原生规范并解决深浅模式文字可读性；冷启动首帧默认发现页；底栏缩放回退上一版本并保留深浅动态健身绿；详情页取消底部「在浏览器打开原页面」并对齐 iOS 封面/标题/动作行；更新包 8 路并发 Range 下载；封面原字节直存 + 预取取消旧任务/并发提升。
- 门禁：BH72 改判 + 新增 BH73 `round60_typography_firstframe_tabbar_detail_update_covers`（详见 `docs/GATES.md` 与 `docs/ROUND60_TYPOGRAPHY_FIRSTFRAME_TABBAR_DETAIL_UPDATE_COVERS.md`）。
- 验证性质：静态检查 + JVM 单测 + 三大门禁 + Release 构建；真机未验收（首帧视觉、字体字号观感、底栏回退手感、详情页逐像素对照、真实网络下载速度与封面秒开体感需真机复核）。
- 全量构建：`./gradlew :app:assembleDebug :app:assembleRelease :app:testDebugUnitTest` → **BUILD SUCCESSFUL**（`../build_round60_full.log`，1m32s）；Kotlin/Java 告警 0、C/C++/CMake 告警 0、R8 Missing class 0。
- JVM 单测：**71 个测试类 / 367 条用例（0 failures、0 errors、7 条既有/实网跳过）**；新增 `UpdateClientMultiRangeTest` 3 条全部通过（302 保留 Range + 8 路并发 + 单分片 500 重试；200 单流回退；坏 SHA 自动切换候选）。
- 更新产物：Release APK `dist/MOM-Android-0.4.4-release.apk`（22,041,155 字节，SHA-256 `660df9e5b74ed65b9824bd6f72a224ff8c0bdf43bad9041709e990de3a5360cf`，v2/v3 签名验证通过，`zipalign -c -P 16 4` 通过）；Debug APK `dist/MOM-Android-0.4.4-debug.apk`（34,603,933 字节，SHA-256 `815f8adef9d78249f0c42ff6cb8e47e049aefc2b7b6f1059e1c78daad16525c1`）；idsig SHA-256 `525257e3465d519239cc0ae901e65015866d944617f67023137157418cabab18`。
- 门禁：`--selftest` ALL PASS（含 BH72 改判与 BH73 正反夹具）；正式三大门禁 **ALL PASS（共 88 项）**，BH05/BH23/BH35/BH47 旧断言已按本轮合法改动更新后全部通过，允许交付。


## 第六十一轮（0.4.4 / build 8，同版本重建）

- 整改项：新增 Phone / Foldable / Pad × Compact / Regular / Expanded 尺寸分档表；发现/订阅/设置内容区按档位限宽居中；封面圆角、头部按钮、详情主播放行、快闪动作/中心/胶囊/进度面板、权限弹窗按档位缩放且按钮最小 44pt；系统字体缩放经 `Configuration.fontScale` 真正进入 `systemFont`；折叠屏硬件能力经 JNI 上报。
- 门禁：新增 BH74 `round61_responsive_phone_pad_foldable_metrics`（正反夹具，详见 `docs/GATES.md` 与 `docs/ROUND61_RESPONSIVE_PHONE_PAD_FOLDABLE.md`）。
- 验证性质：静态检查 + JVM 单测 + 三大门禁 + Release 构建；真机未验收（Phone/Pad/折叠屏视觉、系统字体最大/最小档、横竖屏及折叠展开合上布局待真机复核）。
- 全量构建：`./gradlew :app:assembleDebug :app:assembleRelease :app:testDebugUnitTest` → **BUILD SUCCESSFUL**（`../build_round61_full.log`，3m19s）；Kotlin/Java 告警 0、C/C++/CMake 告警 0、R8 Missing class 0。
- JVM 单测：**71 个测试类 / 367 条用例（0 failures、0 errors、7 条既有/实网跳过）**。
- `tools/gates/run_gates.py --selftest`：**ALL PASS**（含 BH74 正反夹具）。
- `tools/gates/run_gates.py --test-results app/build/test-results/testDebugUnitTest --build-log ../build_round61_full.log --apk-dir ../dist --record`：三大门禁族 **89 项 ALL PASS**（BH74 新增，见 `../gates_round61_record.log`）。
- 产物（`dist/`）：
  - Release APK：`MOM-Android-0.4.4-release.apk`（22,049,347 字节，SHA-256 `6ac64d83f1d7b31989d3ca4bd7dec57fdfdeee6358eeafe03323c6b495dd4cd4`，`apksigner verify` v2/v3 通过，`zipalign -c -P 16 4` 通过）。
  - Debug APK：`MOM-Android-0.4.4-debug.apk`（43,059,853 字节，SHA-256 `6c84ec79ebc0313df85adbd47d52cea0019752e0e4a4523d6466da3cb5f5032f`）；idsig SHA-256 `b16b0ae38608bb0d5c22d7f38bbdefa25b32635e81b6190da816299ca4f477a2`。
  - 更新清单三处一致：`build_id=9c844e05927c2881`、`apk_size=22049347`、`apk_sha256=6ac64d83...`，versionCode=8 / versionName=0.4.4（未滚动版本）。
  - 源码 ZIP：`dist/MOM-Android-0.4.4-source.zip`；报告与校验和：`dist/MOM-Android-0.4.4-BUILD_REPORT.md`、`dist/MOM-Android-0.4.4-SHA256SUMS.txt`。


## 第六十一轮审查修复（0.4.4 / build 8，同版本重建）

- 整改项：D1 发现/订阅/LTX 头部以可用区右边界定位刷新/更多按钮并统一标题/副标题宽度；D2 新增 `scaledLineHeight`，发现/订阅/LTX/设置主标题、设置列表行与分组标题随系统字号动态算高；D3 快闪玻璃按钮、隐私锁、中心播放键圆角在布局时按档位重设；D4 底栏标题按 `userFontScale` 限幅 8.5–12pt 并更新 15pt 槽位与含字号缓存键；`PillButton` 圆角与最终高度一致。
- 门禁：新增 BH75 `round61_review_fix_header_lineheight_radius_tabfont`（正反夹具，详见 `docs/GATES.md` 与 `docs/ROUND61_RESPONSIVE_PHONE_PAD_FOLDABLE.md`）。
- 验证性质：静态检查 + JVM 单测 + 三大门禁 + Release 构建；**真机未验收**（大字号、Pad/折叠屏圆角与底栏观感、横竖屏/折叠切换待真机复核）。
- 全量构建：`./gradlew :app:assembleDebug :app:assembleRelease :app:testDebugUnitTest` → **BUILD SUCCESSFUL**（`../build_round61fix_full.log`，5m17s）；Kotlin/Java 告警 0、C/C++/CMake 告警 0、R8 Missing class 0。
- JVM 单测：**71 个测试类 / 367 条用例（0 failures、0 errors、7 条既有/实网跳过）**。
- `tools/gates/run_gates.py --selftest`：**ALL PASS**（含 BH75 正反夹具，见 `../gates_round61fix_selftest.log`）。
- `tools/gates/run_gates.py --test-results app/build/test-results/testDebugUnitTest --build-log ../build_round61fix_full.log --apk-dir ../dist --record`：三大门禁族 **90 项 ALL PASS**（BH75 新增，见 `../gates_round61fix_record.log`）。
- 产物（`dist/`）：
  - Release APK：`MOM-Android-0.4.4-release.apk`（22,049,347 字节，SHA-256 `936c5fda45f26d0ca814bb1599387c8f2d840a0e93002bdcae0b26d3fe0d41a6`，`apksigner verify` v2/v3 通过，`zipalign -c -P 16 4` 通过）。
  - Debug APK：`MOM-Android-0.4.4-debug.apk`（43,062,044 字节，SHA-256 `6162530fe3ada4000428bbed20e7bd532c87129d50f8f65dd78962f5b616319a`）；idsig SHA-256 `d4548d12341c67a380fc0a9f4357752f02216b1c94cb47dadd42b8aeb54d2e28`。
  - 更新清单三处一致：`build_id=2a43af643018b88e`、`apk_size=22049347`、`apk_sha256=936c5fda...`，versionCode=8 / versionName=0.4.4（未滚动版本）。


## 第六十二轮（0.4.4 / build 8，同版本重建）

- 整改项：图1 榜单快捷入口图标放大到视觉 22pt、文字改用 10pt 紧凑系统字号；图2 胶囊按钮文字与图标恢复默认 `Color::label()`（深浅自适应，选中态图标保留强调色）；图3 ONE 详情播放按钮随胶囊修复、下载图标移除低透明度压暗；举一反三修复日历日期按钮、账号返回按钮、设置/快闪/识图关闭清除控件前景色，并把筛选/频道选中对勾改为自适应色。
- 门禁：新增 BH76 `round62_control_default_color_quick_icon_font`（正反夹具，详见 `docs/GATES.md` 与 `docs/ROUND62_CONTROL_DEFAULT_COLOR_AND_QUICK_ICONS.md`）。
- 验证性质：静态检查 + JVM 单测 + 三大门禁 + Release 构建；**真机未验收**（浅色/深色模式、系统大字号下快捷入口比例与按钮可读性需真机复核）。
- 全量构建：`./gradlew :app:assembleDebug :app:assembleRelease :app:testDebugUnitTest` → **BUILD SUCCESSFUL**（`../build_round62_full.log`，5m35s）；Kotlin/Java 告警 0、C/C++/CMake 告警 0、R8 Missing class 0。
- JVM 单测：**71 个测试类 / 367 条用例（0 failures、0 errors、7 条既有/实网跳过）**。
- `tools/gates/run_gates.py --selftest`：**ALL PASS**（含 BH76 正反夹具，见 `../gates_round62_selftest.log`）。
- `tools/gates/run_gates.py --test-results app/build/test-results/testDebugUnitTest --build-log ../build_round62_full.log --apk-dir ../dist --record`：三大门禁族 **91 项 ALL PASS**（BH76 新增，见 `../gates_round62_record.log`）。
- 产物（`dist/`）：
  - Release APK：`MOM-Android-0.4.4-release.apk`（22,049,347 字节，SHA-256 `1bd590fa4be649cdab06552773937336324ba14d9c301f8ee1d8a000bf0fd130`，`apksigner verify` v2/v3 通过，`zipalign -c -P 16 4` 通过）。
  - Debug APK：`MOM-Android-0.4.4-debug.apk`（43,061,709 字节，SHA-256 `57e234fece1b67b25482890f65a1cc3c35fc7af9cf817a2794263b529d4fc687`）；idsig SHA-256 `25896e4174c0d79d90e372d6e7420dcd04eb4489c69fa27d27257fe307c1b666`。
  - 更新清单三处一致：`build_id=f1844fb2719ccac6`、`apk_size=22049347`、`apk_sha256=1bd590fa...`，versionCode=8 / versionName=0.4.4（未滚动版本）。


## 第六十三轮（0.4.4 / build 8，同版本重建）

- 审计与整改项：全项目 5 个 UI 源文件交互控件审计——ONE 详情无视频播放钮移除 `setAlpha(0.4f)`；章节可点标题/详情圆形按钮文字/云播副标题与箭头/搜索放大镜与清除图标/账号标签与登录键/Cookie 标签/详情 chip 与正文/播放器字幕与网速标签恢复默认前景；实心播放/选集按钮改用不透明 `accentControl(accent)` 与纯白副标题；黄果播放键移除 0.86 透明底；搜索与输入占位统一 `placeholderText()`；设置行值/快闪时间与加载标签/识图胶囊禁用态与候选相似度、未选中圆圈、加载更多文案恢复 `Color::label()`；识图失败占位与来源说明提升 `secondaryLabel`。非交互副标题/尾注/展开 chevron 保留次级层级。
- 门禁：新增 BH77 `round63_full_interactive_foreground_audit`（正反夹具，详见 `docs/GATES.md` 与 `docs/ROUND63_FULL_INTERACTIVE_FOREGROUND_AUDIT.md`）；BH76 识图断言同步升级。
- 验证性质：静态检查 + JVM 单测 + 三大门禁 + Release 构建；**真机未验收**（浅色/深色模式、系统大字号下按钮/输入/弹层前景观感需真机复核）。
- 全量构建：`./gradlew :app:assembleDebug :app:assembleRelease :app:testDebugUnitTest` → **BUILD SUCCESSFUL**（`../build_round63_full.log`，5m39s）；Kotlin/Java 告警 0、C/C++/CMake 告警 0、R8 Missing class 0。
- JVM 单测：**71 个测试类 / 367 条用例（0 failures、0 errors、7 条既有/实网跳过）**。
- `tools/gates/run_gates.py --selftest`：**ALL PASS**（含 BH77 正反夹具，见 `../gates_round63_selftest.log`）。
- `tools/gates/run_gates.py --test-results app/build/test-results/testDebugUnitTest --build-log ../build_round63_full.log --apk-dir ../dist --record`：三大门禁族 **92 项 ALL PASS**（BH77 新增，见 `../gates_round63_record.log`）。
- 产物（`dist/`）：
  - Release APK：`MOM-Android-0.4.4-release.apk`（22,049,347 字节，SHA-256 `abf99ead9cde5ccb0b54d0d82abb7701d6100dfe47c4e6528f49d9087679c3de`，`apksigner verify` v2/v3 通过，`zipalign -c -P 16 4` 通过）。
  - Debug APK：`MOM-Android-0.4.4-debug.apk`（43,060,858 字节，SHA-256 `f2afad20a6ea6b6e30d9363f20fa19355293d9d234dc47b31ac32eafcbd9664f`）；idsig SHA-256 `d4f17594142b8ea294205f6779cd8fe35c88b117036d4ec214c5a90822f3b8f6`。
  - 更新清单三处一致：`build_id=879ed4b8bfe73e00`、`apk_size=22049347`、`apk_sha256=abf99ead...`，versionCode=8 / versionName=0.4.4（未滚动版本）。

## 第六十四轮（BH78）：检查更新弹窗 + 全站 Sheet 拖动 + Hub/BOX 内置播放与 HLS 网关（真机未验收）

- 检查更新：设置行改为独立居中 iOS 液态玻璃 Alert `openUpdateDialog(true)`，无论检查中/有更新/已最新/失败均弹窗展示；下载进度留在弹窗内；下方新增「取消」「后台下载」，取消清理 `.part` 临时分片并复位状态，后台下载完成只提示不自动安装；返回键优先关闭弹窗（下载中自动转后台）。
- Sheet 拖动：设置通用 Sheet、ONE 弹层保留拖动；新增通用 `attachSheetTopDrag`（弱引用防循环）接入订阅导入、订阅 Cookie、发现 ONE 账号与 LTX 账号面板（顶部热区跟手、下拖超阈值/快速下扫关闭、松手回弹、busy 拦截）；删除确认框保持 Alert 不参与拖动。
- 订阅播放：`SubscriptionViewModel` 内置 `FlashPlayerController` + 帧/进度 listener；`DiscoverSubscriptionPages` 新增订阅全屏液态玻璃播放器 overlay（关闭/标题/播放暂停/进度点按拖动/加载/错误重试）；`UiUiNative`/`UiUiShell`/`UiUiShellHost`/`MainActivity`/`ShellRootViewController` 完成 JNI/宿主/隐藏底栏/Tab 切换关闭接线；BOX 全部线路与 Hub 内联 m3u8/streams 统一经 `BoxLoopbackGateway` 注册为候选，失败自动切线路。
- HLS/分片器：`BoxLoopbackGateway` 重写路由精确匹配、主/子列表递归改写、KEY/MAP/MEDIA URI、Content-Steering/DATERANGE 清理、内容嗅探、手动 3xx、Range/206/Content-Range/Accept-Ranges、HEAD、Referer/Cookie 注入、空格转义、15s 播放列表缓存。
- Hub 解析/详情：`HubValueParser.playback` 对齐 iOS（内联 m3u8、streams、lines、playlistBaseUrl、headers/title/episode/poster，legacy 回退）；详情解析 `seasons` 并新增季切换胶囊与 `sourceSeason` 事件。
- 测试：新增 `BoxLoopbackGatewayTest` 2 条、`HubPlaybackParityTest` 4 条；BH78 正反夹具；三大门禁与全量单测见发布记录。
- **真机未验收**：弹窗点按/拖动手势/内置播放器 HLS 画面声音与源站站点验证均未真机验证；内置播放器倍速/画中画/字幕/画质/双击快进等 iOS WMPlayer 高级控制与 Hub 手动关联续作仍未复刻，后续轮次继续。

### 第六十四轮静态验证结果

- 版本：0.4.4 / versionCode 8（同版本重建），构建标识 `UPDATE_BUILD_ID=a6a90d4f06931192`。
- 全量构建：`./gradlew :app:assembleDebug :app:assembleRelease :app:testDebugUnitTest` → **BUILD SUCCESSFUL**（`../build_round64_full.log`，3m 15s，107 tasks）；Kotlin/Java/C/C++ 告警 0、R8 Missing class 0。
- JVM 单测：**73 个测试类 / 373 条用例（0 failures、0 errors、7 条既有跳过）**，含新增 `BoxLoopbackGatewayTest` 2 条、`HubPlaybackParityTest` 4 条。
- `python3 tools/gates/run_gates.py --selftest`：**ALL PASS**（含 BH78 正反夹具）；`BH04` 必需测试类已登记两个新测试类。
- Release APK：`dist/MOM-Android-0.4.4-release.apk` 22,094,403 字节，SHA-256 `7aceeea2e7167e3650a467fa5e94e7b7e1c3eb015d67531f9c2935506ac2261b`，v2/v3 签名验证通过，`zipalign -c -P 16 4` 通过，仅 `arm64-v8a`。
- Debug APK：`dist/MOM-Android-0.4.4-debug.apk` 43,142,925 字节，SHA-256 `18635854b24166db51749919f8750b8969f9a96bb52553a010d0ce9b8cf26549`。
- 更新清单三处一致：`build_id=a6a90d4f06931192`、`apk_size=22094403`、`apk_sha256=69e416e9...`、notes 44 条（第 40–44 条为第六十四轮内容）。

## 第六十五轮（BH79）：启动图标替换为最新「故障炸弹」深浅模式（真机未验收）

- 来源：会话「色彩渲染」最新故障炸弹浅/深 1024 源图 `05_bomb_glitch_light.png` / `05_bomb_glitch_dark.png`，仅等比缩放，不重绘主体。
- 资源：默认 `mipmap-{mdpi,hdpi,xhdpi,xxhdpi,xxxhdpi}/ic_launcher.png` 使用浅色版；新增 `mipmap-night-{mdpi,hdpi,xhdpi,xxhdpi,xxxhdpi}/ic_launcher.png` 使用深色版（48/72/96/144/192 px）。`AndroidManifest.xml` 仍为 `@mipmap/ic_launcher` / `roundIcon`，系统深浅模式由 Android 资源限定符自动选择。
- 门禁：新增 BH79（10 张图标存在性/尺寸/PNG 签名/SHA-256 + Manifest 引用 + 文档登记，含正反夹具）。
- **真机未验收**：桌面实际图标渲染、深浅模式切换时启动器刷新行为未真机验证。

### 第六十五轮静态验证结果

- 版本 0.4.4 / versionCode 8（同版本重建），构建标识 `UPDATE_BUILD_ID=d7d32cfd3134f8d0`。
- 全量构建：`./gradlew :app:assembleDebug :app:assembleRelease :app:testDebugUnitTest` → **BUILD SUCCESSFUL**（`../build_round65_full.log`）；Kotlin/Java/C/C++ 告警 0、R8 Missing class 0。
- JVM 单测：373 条（0 failures、0 errors、7 条跳过）；首次全量运行中出现 1 条 Flash 剪贴板单测偶发主线程 Looper 异常，单独重跑与随后全量重跑均 PASS。
- `run_gates.py --selftest`：ALL PASS（含 BH79 正反夹具）；三大门禁族见本次记录。
- Release APK：22127451 字节，SHA-256 `9456b4aa965ccbd211e990658f02daa693712c2921a7ba97b1941e19f59e3dcf`，v2/v3 签名与 zipalign 通过，仅 arm64-v8a。
- Debug APK：43143361 字节，SHA-256 `10df76b5b1e5d5ea2fb75c6fc975a051e7d3746329a81a34102e337e13d65311`。
- 三处更新清单同步为 `build_id=d7d32cfd3134f8d0`、`apk_size=22127451`、`apk_sha256=9456b4aa965ccbd211e990658f02daa693712c2921a7ba97b1941e19f59e3dcf`。

## 第六十六轮（BH80 + BH81）：LTX 专区顶部卡片删除 + 买瓜正文链接可点击 + 买瓜分类精简 + 小米15花屏修复 + Cloud/UiUi 核查（真机未验收）

- LTX 专区：`rebuildLtxModule` 删除顶部 `notice` 提示卡与过门会话卡；右上菜单「过门」与错误态「手动过门」保留。
- 买瓜/51吃瓜：正文段落内 `<a>` 解析为 `link` 块（`DiscoverContentBlock.url`），native 用 `Color::systemBlue()` 渲染并点按发 `openLink|`，`MainActivity` 调 `openExternalUrl` 打开系统浏览器；广告锚点/非 http 锚点不生成链接，仅包图片的锚点仍为图片块；详情磁盘缓存补齐正文块/链接/标签/日期。
- 买瓜分类：`BuyGuaSource.categories()` 只保留「最新」「每日大赛」「热门大瓜」，删除「成人视频」「网红黑料」「明星爆料」「海外吃瓜」。
- 小米15花屏：根因是 Swapchain 图像申请了 `VK_IMAGE_USAGE_SAMPLED_BIT`，液态玻璃背板/圆角遮罩在 Adreno 上直接采样交换链图像出现黑角与块状残影；已移除 Swapchain 的 SAMPLED 用途，使玻璃/圆角帧统一走离屏 `frameTarget()` 后整帧拷贝到 Swapchain（代码修复，非骁龙 8 Elite 芯片不适配）。
- MOM-Cloud：引用会话最新 `MOM-Cloud` 为 0.12.3，线上 `/api/health` 返回 0.12.3 且 `/api/ltx/highlights` 可用，确认线上已是最新版；Android 客户端目前使用基础端点，未接 0.12.3 的 highlights/fast=1 增值能力。
- UiUi：无内置 iOS zoom/shared-element 返回转场，仅支持 `NavigationController` push/pop + 交互返回与自定义 `AnimatedTransitioning` 扩展；本项目发现页当前为 `stage` 切换，无 zoom 返回动画。
- 门禁：BH80（LTX 卡片删除/买瓜链接链路/分类精简/缓存/文档 + 正反夹具）+ BH81（Swapchain 禁止 SAMPLED/离屏帧目标回退/整帧拷贝/overlay 同步/文档 + 正反夹具）；`DiscoverRound66Test` 4 条。
- **真机未验收**：LTX 顶部观感、买瓜链接点击外跳、分类精简后的分类栏、深浅模式蓝色可读性、小米 15 花屏修复后的实际显示均未真机验证。

### 本轮最终构建与验证（同版本 0.4.4 / versionCode 8，不改版本号）

- 构建标识：`UPDATE_BUILD_ID=b21285e6e282ca9a`（含 UiUi/Vulkan 源码改动）。
- 全量构建：`:app:assembleDebug :app:assembleRelease :app:testDebugUnitTest` BUILD SUCCESSFUL；Kotlin/Java 告警 0，C/C++/CMake 告警 0，R8 Missing class 0；APK 仅含 `arm64-v8a` 单一 ABI。
- JVM 单测：74 个测试类 / 377 条用例，0 失败 / 0 错误 / 7 跳过；`DiscoverRound66Test` 4 条全部通过。
- 门禁：`run_gates.py --selftest` ALL PASS；正式门禁 BH01–BH81 共 96 项全部 PASS（含 BH80 分类精简、BH81 Swapchain 离屏目标）。
- Release APK：`MOM-Android-0.4.4-release.apk`，22,127,451 字节，SHA-256 `80021b1cee1a2221dd9e1cafa41775d4f1c5f2f36850ccf024601e340879d034`；v2/v3 签名验证通过，`zipalign -c -p 4` 通过。
- Debug APK：`MOM-Android-0.4.4-debug.apk`，43,147,094 字节，SHA-256 `58527c5d913f292656841f62b4705c9809fb62b10dd9b2fa119c7de5caefa80d`。
- **真机未验收**：小米 15 花屏修复后的实际画面、LTX 专区顶部卡片删除、买瓜链接外跳与分类栏、深浅模式颜色均需真机复核。

## 第六十七轮（BH82）：更新说明只显示本轮 + 51吃瓜云镜像回退 + Hub/BOX 订阅黄果式界面（真机未验收）

- 更新说明：根、docs、dist 三份 `UiUiShellUpdate.json` 的 notes 只保留本轮 3 条（检查更新只显示本轮内容、51吃瓜加载修复、Hub/BOX 订阅列表与详情对齐黄果），使用 `1. 2. 3.` 序号与分号分隔，不含历史累计换行；`android/releases/0.4.4.json` 与 Release body 同步。
- 51吃瓜：`BuyGuaSource` 云优先调用 MOM-Cloud `/api/buygua/page?path=` 并校验正文/列表；Cloud 不可用回退候选镜像 `51cg5.com`/`51cg5.crodbjgy.cc`/`51cg5.jqxjdqms.cc`/`51cg1.com`/`51cg2.com`/`51cg9.com`，遇到 302 活动页给出「文章已下架或站点已跳转到活动页，请刷新列表后重试」；`MOMCloudClient.buyGuaPage` 接入；新增 `DiscoverRound67Test` 5 条。
- Hub/BOX 订阅：封面列表改黄果同款三列 4:3 海报卡；Hub 直接铺首页+频道胶囊，BOX 直接铺第一组筛选全部+选项并保留其余筛选菜单；详情页改居中 244×366 Hero、居中标题/meta、强调色 54 高播放胶囊 + 48 心形 + 48 齿轮（详情操作菜单）、标签流、简介 3 行折叠/展开、季切换胶囊、4 列 38 高选集玻璃卡与「加载更多（还有 N 集）」、相关推荐横滑。
- 门禁：新增 BH82（买瓜云/候选镜像/活动页文案/5 条单测/HubBOX 黄果详情关键实现/更新清单仅本轮 3 条；正反夹具），同步更新 BH29 第十五轮订阅契约。
- **真机未验收**：51吃瓜在真机网络下的云/镜像回退与活动页提示、Hub/BOX 三列封面/分类按钮/详情页布局与按钮、检查更新弹窗只显示本轮 3 条、LTX 专区顶部两张卡片是否已消失，均需真机复核。

### 第六十七轮静态验证结果

- 版本 0.4.4 / versionCode 8（同版本重建，未滚动版本），构建标识 `UPDATE_BUILD_ID=fb75e62703150aff`。
- 全量构建：`./gradlew :app:assembleDebug :app:assembleRelease :app:testDebugUnitTest` → **BUILD SUCCESSFUL**（`../build_round67_full.log`，5m 28s，107 tasks）；Kotlin/Java/C/C++ 告警 0，R8 Missing class 0；APK 仅含 `arm64-v8a`。
- JVM 单测：75 个测试类 / 382 条用例（0 failures、0 errors、7 skipped），含 `DiscoverRound67Test` 5 条。
- Release APK：`dist/MOM-Android-0.4.4-release.apk` 22,143,835 字节，SHA-256 `cfdbe6edef3c5a3a1e9bbeccd601f574b04fc6350c3bad30a675df9b39634e97`，v2/v3 签名验证通过，`zipalign -c -p 4` 通过。
- Debug APK：`dist/MOM-Android-0.4.4-debug.apk` 43,173,978 字节，SHA-256 `8b07e07f3b35a56295d05388ca39f3cf2cc84174f30cdb2df74f9c24019d9a26`。
- 更新清单三处一致：`build_id=fb75e62703150aff`、`apk_size=22143835`、`apk_sha256=cfdbe6ed...`、notes 3 条（仅本轮）。

## 第六十八轮（BH83）：小米15 设置页花屏根因修复——无透镜分段控件（真机未验收）

- 根因：设置页是 app 中唯一使用 UiUi `SegmentedControl` 的页面（5 处：主题、翻牌来源、动态背景风格、刮削源、下载标签）。`SegmentedControl` 的 `ContentView` 用 `SegmentContentCapture`（`LayerOutputContent`）捕获整行，`LiquidLensView` 叠加 `LiquidLensContentCutout`（`DestinationOut` 抠洞）、`SelectionContentPortal` 内容回放与位移回放；放进设置卡片 `VisualEffectView`（外层 backdrop group）后形成嵌套 glass/LayerOutput/Portal 链路，在骁龙 8 至尊版 Adreno Vulkan 上把选中行内容回放到相邻行并留下黑色圆角方块。第六十六轮的 Swapchain 离屏目标修复未触及这条 frameTarget 内部链路，所以设置页仍花屏。
- 修复：`SettingsPageView.cpp` 新增普通 `View`/`Label` 实现的 `SettingsSegmentedControl`（背景轨 + 半透明纯色选中胶囊 + 点击命中视图 + `traitCollectionDidChange` 更新深浅色，无 BackdropLayer/LayerOutput/Portal/DestinationOut），5 处创建点全部替换；删除 `shieldSegmentedControlFromMaterials` 与 `SegmentedControl` 头文件引用。
- 门禁：新增 BH83（5 个 `SettingsSegmentedControl` 创建点、禁止旧 `SegmentedControl`/`SegmentContentCapture`/`LiquidLensContentCutout`/`SelectionContentPortal`/`DestinationOut` 残留、三份更新清单仅本轮 1 条 notes、文档登记；正反夹具）；同步改判 BH13/BH42/BH43/BH65/BH68 的旧 shield 契约为无透镜分段控件；更新 `PerformanceRound52Test` 类型断言。
- 更新说明：本轮只保留 1 条——「1. 修复小米15设置页花屏、文字重叠的问题，设置页显示恢复正常。」
- **真机未验收**：小米15 设置页外观卡片、5 处分段控件点击切换与深浅色选中胶囊仍需真机复核。

### 第六十八轮静态验证结果

- 版本 0.4.4 / versionCode 8（同版本重建，未滚动版本），构建标识 `UPDATE_BUILD_ID=259dc35ad61197dc`。
- 全量构建：`./gradlew :app:assembleDebug :app:assembleRelease :app:testDebugUnitTest` → **BUILD SUCCESSFUL**（`../build_round68_full.log`，2m 11s，107 tasks）；构建日志 `warning:` 0 行、R8 Missing class 0；APK 仅含 `arm64-v8a`。
- JVM 单测：75 个测试类 / 382 条用例（0 failures、0 errors、7 skipped）。
- `run_gates.py --selftest`：ALL PASS（含 BH83 正反夹具）；正式三大门禁结果见本次 `gates_round68_record.log`。
- Release APK：`dist/MOM-Android-0.4.4-release.apk`，22,102,875 字节，SHA-256 `578ce0b65fa4772dd69859e77f038cfdb4a0e8d7d36e63d1a9994160855dc3b7`，v2/v3 签名验证通过，`zipalign -c -p 4` 通过。
- Debug APK：`dist/MOM-Android-0.4.4-debug.apk`，43,093,156 字节，SHA-256 `e651b8f53b418cb913a928b52b43e76c377de322aaeefbde1b08fab9c259d220`。
- 更新清单三处一致：`build_id=259dc35ad61197dc`、`apk_size=22102875`、`apk_sha256=578ce0b6...`、notes 仅本轮 1 条。


## 第六十九轮（BH84）：源广场滑动卡顿 + Hub/BOX 订阅界面黄果风格真正生效（真机未验收）

- 根因：第六十七轮只改了 `stage == "source"` 的 `rebuildSource` 与 `stage == "sourceDetail"` 的 `rebuildSourceDetail`；用户实际首先看到的 `rebuildList`（订阅根列表）、`rebuildCatalog`（源广场）、`rebuildDetail`（订阅详情）仍是旧版单列玻璃卡/单列来源行。源广场每条目一次创建「整张宽玻璃卡 + 嵌套导入玻璃胶囊」且全量挂载，是滑动卡顿的主要来源。
- 修复：`DiscoverSubscriptionPages.cpp` 整文件脚本重写——订阅根列表与订阅广场改为三列 4:3 海报卡（单层玻璃，封面/格式/版本/导入角标，两行标题）；源广场增加「全部 / 未安装 / 已安装」分类胶囊；订阅详情改为居中 244×366 Hero、居中标题、标签流、简介 3 行折叠、强调色「浏览来源内容 / 进入来源内容」胶囊 + 分享圆钮 + 齿轮菜单（分享 JSON/重新加载订阅/删除此订阅），BOX 来源行统一发 `sourceOpen|i` 可进入对应 WeBox 模块；`rebuildSource` 三列海报和分类胶囊接入视口窗口挂载，仅挂载视口上下 0.45 屏内卡片（最多 24 张缓存），分类胶囊与搜索清除改为普通圆角 View 去掉嵌套玻璃。
- 门禁：新增 BH84 + `SubscriptionRound69Test` 4 条（正反夹具），BH83 改判为只校验更新清单结构；`docs/ROUND69_SUBSCRIPTION_YELLOW_FRUIT_AND_CATALOG_PERF.md` 登记。
- 更新说明：本轮只保留 3 条（订阅广场卡顿、订阅页/广场三列封面、BOX 详情进入来源与菜单）。
- **真机未验收**：源广场滑动、三列海报观感、订阅详情按钮与 BOX 模块切换、深浅色可读性均需真机复核。

### 第六十九轮静态验证结果

- 版本 0.4.4 / versionCode 8（同版本重建，未滚动版本），构建标识 `UPDATE_BUILD_ID=14f0f2ab2a0a577c`。
- 全量构建：`./gradlew :app:assembleDebug :app:assembleRelease :app:testDebugUnitTest` → **BUILD SUCCESSFUL**（`../build_round69_full.log`，5m 9s，107 tasks）；构建日志 `warning:` 0 行、R8 Missing class 0；APK 仅含 `arm64-v8a` 单一 ABI。
- JVM 单测：76 个测试类 / 386 条用例（0 failures、0 errors、7 skipped），含 `SubscriptionRound69Test` 4 条全部通过。
- `run_gates.py --selftest`：ALL PASS（含 BH52 玻璃卡计数口径更新、BH84 正反夹具）；正式门禁 BH01–BH84 共 99 项全部 PASS（`../gates_round69_record.log`，三大门禁族完整通过并已刷新 release_ledger）。
- Release APK：`dist/MOM-Android-0.4.4-release.apk`，22,119,259 字节，SHA-256 `1d8ba88418a3f995efdd847ab8ef6053f7ad6e62cdf3ecba793440c2b3ed9291`，v2/v3 签名验证通过，`zipalign -c -p 4` 通过。
- Debug APK：`dist/MOM-Android-0.4.4-debug.apk`，43,127,136 字节，SHA-256 `04e19be77ac1d353ce400fa631aa9e89060f6948f7ed012db7870e4439de661d`。
- 三处更新清单一致：`build_id=14f0f2ab2a0a577c`、`apk_size=22119259`、`apk_sha256=1d8ba884...`、notes 仅本轮 3 条。
- **真机未验收**：源广场滑动帧率、三列海报观感、订阅详情按钮与 BOX 模块切换、深浅色可读性均需真机复核。

## 第七十轮（BH85）：UiUi 全局统一——弹簧模拟状态、原生控件与材质、SpringSheetDrag 手势（真机未验收）

- 审计结论：UiUi 此前为「部分满足」——框架有 `Spring`/`SpringState`/`FlexInteraction` 与完整手势仲裁，但运行时仍有 35 处 `AnimationCurve`（15 文件）、9 个非弹簧 `View::animate` 与三次贝塞尔 `ViewAnimation::progress`；应用层发现/设置/识图三个 Sheet 各自手写 `PanTarget`/`attachPan` 拖拽，设置分段控件只有旧曲线点击动画。
- 动画统一：删除 UiUi `AnimationCurve` 枚举、`curve()`、`ViewAnimation::progress()` 与 `evaluateCubicBezier`；`View::animate` 统一映射临界阻尼 `Spring`；Button/ContentTransition、ScrollView、SegmentView、PageControl、ProgressView、ScrollEdgeEffectView、VisualEffectView、LumaDodgePillView 的动画状态迁移到 `uiui::Spring`/`SpringState`；应用层 `AnimationOptions(AnimationCurve::...)` 全部清除。修改的 29 个 UiUi 运行时文件整文件同步到 `uiui-overlay/` 并通过逐字节一致性校验。
- 手势统一：新增 `SpringSheetDrag.h`（UiUi `PanGestureRecognizer` + `SpringState` + 弱引用 Ticker，支持跟手/阻尼/回弹/detent/下滑关闭），发现/订阅、设置、识图三个 Sheet 全部接入并删除 `attachPan` 手写拖拽；设置 `SettingsSegmentedControl` 保留普通 View 外观规避 Adreno 花屏，升级为 `SpringState` 选中胶囊 + `SegmentPanRecognizer` 连续拖动选择。
- 原生控件与材质：底栏仍为 UiUi 官方 `uiui::TabBar`，卡片/弹层继续使用 `VisualEffectView` + UiUi 官方 `GlassEffect::effectWithStyle`，未降级、未引入非 UiUi 玻璃参数。
- 强制规则：新增 `docs/UIUI_MANDATORY_RULES.md`（所有权与线程、Frame 布局、IPR 渲染边界、Color/TraitCollection、WindowScene 事件与手势仲裁、`Spring`/`SpringState` 每帧动画、落地清单、已知例外），`AGENTS.md` 同步硬约束与动画写法。
- 门禁与测试：新增 `UiUiArchitectureRound70Test` 4 条静态契约单测与 `BH85` 门禁（正反夹具），BH78 Sheet 拖动契约同步改判；`docs/ROUND70_UIUI_GLOBAL_UNIFICATION.md` 与 `docs/GATES.md` 登记；更新清单仅保留本轮 3 条通俗更新内容。
- **真机未验收**：三个 Sheet 拖拽跟手感/回弹时长、设置分段控件拖动选中、发现/订阅/识图在小米 15 上的弹簧流畅度与深浅色观感均需真机复核。

### 第七十轮静态验证结果

- 版本 0.4.4 / versionCode 8（同版本重建，未滚动版本），构建标识 `UPDATE_BUILD_ID=5d75053e34eb2a5c`。
- 全量构建：`./gradlew :app:assembleDebug :app:assembleRelease :app:testDebugUnitTest --max-workers=1 --console=plain --no-daemon` → **BUILD SUCCESSFUL**（`../build_uiuishell_gate.log`，6m 27s，107 tasks）；构建日志 `warning:` 0、`Missing class` 0；APK 仅含 `arm64-v8a` 单一 ABI。
- JVM 单测：77 个测试类 / 390 条用例（0 failures、0 errors、7 skipped），含 `UiUiArchitectureRound70Test` 4 条全部通过。
- `run_gates.py --selftest`：ALL PASS（含 BH15/BH78 改判与 BH85 正反夹具）；正式门禁三大门禁族共 100 项全部 PASS（`../gates_round70_record.log`，已刷新 `release_ledger.json`）。
- Release APK：`dist/MOM-Android-0.4.4-release.apk`，22,131,547 字节，SHA-256 `f5eadebef44c81a5cd19b3b98620072f7f7b46de689f8e6af2caa06e11164b1d`，v2/v3 签名验证通过，`zipalign -c -P 16 4` 通过。
- Debug APK：`dist/MOM-Android-0.4.4-debug.apk`，43,147,812 字节，SHA-256 `6ae431ccc3b6e5fd347282ab3e8bcf29b67e4c75f0a309f458513f5c0d282e27`。
- 三处更新清单一致：`build_id=5d75053e34eb2a5c`、`apk_size=22131547`、`apk_sha256=f5eadebe...`、notes 仅本轮 3 条。

## 第七十一轮（BH86）：UiUi 核心 P0 组件与性能观测基础（真机未验收）

- 范围：执行《UiUi 缺口补齐与全局优化提升方案》首个切片（Phase 0 观测基础 + Phase 1 的 P0 基础控件）。新增 UiUi 核心组件 `Checkbox`、`ButtonGroupView`、`TextInputView`、`ToastCenter`、`PopoverPresentationController`，并接入 `PresentationStyle::Popover` / `ViewController::popoverPresentationController()`；新增应用层 `momui/MotionTokens.h` 与 `momui/GlassPerfMonitor.h`。
- 设计要点：Checkbox 三态由 `SpringState` 驱动、`ipr::ShapeLayer` 绘制且不嵌套 backdrop；ButtonGroup 整组只创建一块 `VisualEffectView`，条目为普通 Button；TextInput 具备 UTF-8 边界安全编辑、IME 组字标记 API、安全输入掩码、清除按钮与摇晃校验；Toast 最多同时 3 条、弹簧进出、空白区点击穿透；Popover 支持四向箭头、外部点击关闭、玻璃面板与弹簧转场；`uiui-overlay/` 同步 14 个文件并逐字节校验一致。
- 缺陷自查修正：Checkbox 的 `setChecked(false)` 在混合态下现在会清除 `mixed`；点击切换后补发 `ValueChanged`，避免只触发 `TouchUpInside` 时 `ValueChanged` 动作不执行。
- 未接入项（如实披露）：TextInputView 尚未连接 Android IME/JNI 桥（需宿主调用 `insertText/deleteBackward/setMarkedText` 等）；GlassPerfMonitor 尚未在 `UiUiAndroidHost` 中接入 `FrameMetrics` 实时数据流，`glassLayerCount/nestedGlassCount/offscreenGlassSkipped` 未采集时保持 0 不编造；ToastCenter 与 Popover 尚无页面使用点；未新增运行期演示页。
- 门禁与测试：新增 `UiUiArchitectureRound71Test` 5 条静态契约单测并登记入 `REQUIRED_TEST_CLASSES`；`run_gates.py` 新增 **BH86** 与正反夹具（三份更新清单只允许本轮 3 条通俗说明）；`docs/ROUND71_UIUI_P0_COMPONENTS.md`、`docs/GATES.md`、`AGENTS.md` 已登记。
- **真机未验收**：输入法联动、Toast 触控穿透与堆叠、Popover 锚点/箭头/转场手感、Checkbox 与 ButtonGroup 观感均需在真机复核。

### 第七十一轮静态验证结果

- 版本 0.4.4 / versionCode 8（同版本重建，未滚动版本），构建标识 `UPDATE_BUILD_ID=cace884a4eab72ec`。
- 全量构建：`./gradlew :app:assembleDebug :app:assembleRelease :app:testDebugUnitTest --max-workers=1 --console=plain --no-daemon` → **BUILD SUCCESSFUL**（`../build_uiuishell_gate.log`，2m 12s，107 tasks）；构建日志 `warning:` 0、`Missing class` 0；APK 仅含 `arm64-v8a` 单一 ABI。
- JVM 单测：78 个测试类 / 395 条用例（0 failures、0 errors、7 skipped），含 `UiUiArchitectureRound71Test` 5 条全部通过。
- `run_gates.py --selftest`：ALL PASS（含 BH86 正反夹具，`../gates_round71_selftest.log`）。
- 正式门禁：`run_gates.py --test-results app/build/test-results/testDebugUnitTest --build-log ../build_uiuishell_gate.log --apk-dir ../dist --record` → **三大门禁族共 101 项 ALL PASS**（`../gates_round71_record.log`，已刷新 `release_ledger.json`）；BH85 改判为更新清单结构校验（内容由当轮门禁 BH86 负责）。
- Release APK：`dist/MOM-Android-0.4.4-release.apk`，22,143,835 字节，SHA-256 `826042fa2862455c6fd458c4f704ff4a3944937ad91b42cf0c6a7151305e058e`，v2/v3 签名验证通过，`zipalign -c -P 16 4` 通过。
- Debug APK：`dist/MOM-Android-0.4.4-debug.apk`，43,175,476 字节，SHA-256 `ca6a7f5837405d96e72e7165e793f2df50cc17756c4a5e1e16b26f8f3ad8cee0`。
- 三处更新清单一致：`build_id=cace884a4eab72ec`、`apk_size=22143835`、`apk_sha256=826042fa...`、notes 仅本轮 3 条。
- **真机未验收**：需安装 `build_id=cace884a4eab72ec` 后在真机逐项复核。

## 第七十二轮（BH87）：UiUi 平台接入与页面落地（真机未验收）

- 范围：承接第七十一轮披露的三项未接入项，完成 `TextInputView` ↔ Android IME/JNI 桥并在订阅导入弹层实际使用；设置页轻提示与快捷菜单改用 `ToastCenter` 与 `PopoverPresentationController`；`GlassPerfMonitor` 接入 `UiUiAndroidHost` 真实 `FrameMetrics` 与 `GlassPerfSampler` 窗口树玻璃计数。
- 输入法：新增 `UiUiAndroidTextInputBridge`（8 类事件、UTF-16↔UTF-8 光标换算、show/hide/sync 回调与平台派发防回推）、`TextInputViewPlatformDelegate` 与 JNI `nativeTextInputEvent`；`ShellHostView` 的 `UiUiTextInputConnection` 处理提交/组字/删除/提交动作/选区；订阅导入输入框改用 `TextInputView`，按 `importUrl` 排除整页结构重建并 `updateImportOverlayOnly()` 原地同步。
- 设置页：删除 `menuOverlay/menuDim/menuPanel/toastView/toastLabel/toastTimer/rebuildMenu` 手写浮层；Toast 走 `ToastCenter::shared().show(window, ToastOptions)`；快捷菜单走 `PresentationStyle::Popover` + 锚点视图 + 玻璃面板。
- 性能观测：`AndroidHost::setFrameMetricsObserver` 每帧回调 `FrameMetrics`；`GlassPerfSampler` 统计可见玻璃层、嵌套玻璃层与越界玻璃层；`UiUiShell.cpp` 每帧 `fromFrameMetrics` + `applyTreeCounts` + `ingest`，每 2 秒输出 `Perf: GLASS` 摘要到 `render.log`，未采集字段保持 0 不编造。
- 自查修正：`setMarkedText("")` 取消组字重绘、`deleteBackward()` 清除组字保留光标、`utf8ToUtf16Index` 多字节中间偏移钳制、`UiUiTextInputConnection.deleteSurroundingText` 按实际文本码点计数、弹层重建前解绑输入法桥；`ShellHostView` 三个原生输入回调加入 `proguard-rules.pro` 的 keep 规则（SQ06 门禁拦截后补齐）。
- 门禁与测试：新增 `UiUiArchitectureRound72Test` 5 条静态契约并登记 `REQUIRED_TEST_CLASSES`；`run_gates.py` 新增 **BH87** 与正反夹具；BH08 设置页组件检查改判为 ToastCenter/Popover；BH86 更新说明交由当轮 BH87 校验；`docs/ROUND72_UIUI_PLATFORM_INTEGRATION.md`、`docs/GATES.md`、`AGENTS.md` 已登记。
- 未完成项：`Checkbox`、`ButtonGroupView` 尚无业务页面使用点，未新增运行期演示页；真机输入法/Toast 穿透/Popover 锚点手感/性能采样值均未验收。

### 第七十二轮静态验证结果

- 版本 0.4.4 / versionCode 8（同版本重建，未滚动版本），构建标识 `UPDATE_BUILD_ID=6c362c15ec9f2b28`。
- 全量构建：`./gradlew :app:assembleDebug :app:assembleRelease :app:testDebugUnitTest --max-workers=1 --console=plain --no-daemon` → **BUILD SUCCESSFUL**（`../build_uiuishell_gate.log`，4m，107 tasks）；构建日志 `warning:` 0、`Missing class` 0；APK 仅含 `arm64-v8a` 单一 ABI。
- JVM 单测：79 个测试类 / 400 条用例（0 failures、0 errors、7 skipped），含 `UiUiArchitectureRound72Test` 5 条全部通过。
- `run_gates.py --selftest`：ALL PASS（含 BH87 正反夹具，`../gates_round72_selftest.log`）。
- 正式门禁：`run_gates.py --test-results app/build/test-results/testDebugUnitTest --build-log ../build_uiuishell_gate.log --apk-dir ../dist --record` → **三大门禁族共 102 项 ALL PASS**（`../gates_round72_record.log`，已刷新 `release_ledger.json`）；BH24 导入提交/输入事件同步改判为 `importSubmit|` / `importInput|`，BH08 改判为 ToastCenter/Popover 新实现，SQ06 新增三个输入法回调 keep 校验。
- Release APK：`dist/MOM-Android-0.4.4-release.apk`，22,192,987 字节，SHA-256 `b0f107b383a9f516c14fb8fec73a7865a0f39fbb66fb1752852a61773ec23afd`，v2/v3 签名验证通过，`zipalign -c -P 16 4` 通过。
- Debug APK：`dist/MOM-Android-0.4.4-debug.apk`，43,258,863 字节，SHA-256 `f074540f6020ae0babf14f0630fe20029a3e95790e89d1e8c2149e29f9bae119`。
- 三处更新清单一致：`build_id=6c362c15ec9f2b28`、`apk_size=22192987`、`apk_sha256=b0f107b3...`、notes 仅本轮 3 条通俗说明。
- **真机未验收**：需安装 `build_id=6c362c15ec9f2b28` 后在真机复核系统输入法组字/删除/提交、设置页 Toast 与 Popover 手感、`Perf: GLASS` 输出与帧指标。

## 第七十三轮（BH88）：启动图标替换为最新「液态玻璃笑脸」浅/深模式（真机未验收）

- 来源：会话「色彩渲染」（38463110618850562）最新一轮生成的 `smile_light.png` / `smile_dark.png`（2048×2048）；浅色为冷调淡紫白底 + 紫色霓虹玻璃笑脸（带柔投影），深色为 `#1C1C1E` 底 + 液态铬玻璃笑脸（无光晕/无投影）。
- 实现：浅色版本经 LANCZOS 等比缩放写入 `mipmap-{mdpi,hdpi,xhdpi,xxhdpi,xxxhdpi}/ic_launcher.png`（48/72/96/144/192）；深色版本写入 `mipmap-night-{...}/ic_launcher.png`，系统深色模式自动选用 night 资源；Manifest 保持 `android:icon` 与 `android:roundIcon` 指向 `@mipmap/ic_launcher`。源图主体未重绘/未裁切，10 张资源均为不透明 RGBA PNG。
- 历史归档：第六十五轮故障炸弹 10 张图标复制到 `docs/icon_archive/round65_glitch_bomb/`，BH79 改为校验历史归档，不因当前图标切换而失效。
- 门禁与测试：`run_gates.py` 新增 **BH88**（10 张资源 PNG 签名/尺寸/SHA-256、Manifest 双引用、`ROUND73_APP_ICON_CHROME_SMILE.md`、BUILD_REPORT、GATES.md、三份更新清单本轮 3 条文案与正反夹具）；BH86/BH87 更新清单校验改为结构/历史/内部信息，当前轮文案由 BH88 校验。
- APK 内资源核验：aapt2 资源表包含 `mipmap/ic_launcher` 的 5 个默认密度 + 5 个 `night-*` 密度；解包 APK 的 mdpi/hdpi PNG 尺寸与平均色与浅色/深色源图一致（48×48 / 72×72）。
- **真机未验收**：桌面图标实际视觉效果、系统切换深浅模式时启动器即时刷新 night 图标、不同厂商启动器对自适应/圆角处理的观感均需真机复核。

### 第七十三轮静态验证结果

- 版本 0.4.4 / versionCode 8（同版本重建，未滚动版本），构建标识 `UPDATE_BUILD_ID=0240881095e17bdd`。
- 全量构建：`./gradlew :app:assembleDebug :app:assembleRelease :app:testDebugUnitTest --max-workers=1 --console=plain --no-daemon` → **BUILD SUCCESSFUL**（`../build_uiuishell_gate.log`，5m 49s，107 tasks）；构建日志 `warning:` 0、`Missing class` 0；APK 仅含 `arm64-v8a` 单一 ABI。
- JVM 单测：79 个测试类 / 400 条用例（0 failures、0 errors、7 skipped）。
- `run_gates.py --selftest`：ALL PASS（含 BH88 正反夹具，`../gates_round73_selftest.log`）。
- 正式门禁：`run_gates.py --test-results app/build/test-results/testDebugUnitTest --build-log ../build_uiuishell_gate.log --apk-dir ../dist --record` → **三大门禁族共 103 项 ALL PASS**（`../gates_round73_record.log`，已刷新 `release_ledger.json`）；BH88 新增正反夹具，BH85/BH86/BH87 更新说明校验改为结构/历史/内部信息，当前轮文案由 BH88 校验。
- Release APK：`dist/MOM-Android-0.4.4-release.apk`，22,192,987 字节，SHA-256 `ec3a7b9406ba655f01b854fffb80a7f746dbed12f22ff6e42a0d2d6925916c6f`，v2/v3 签名验证通过，`zipalign -c -P 16 4` 通过。
- Debug APK：`dist/MOM-Android-0.4.4-debug.apk`，43,258,863 字节，SHA-256 `7225419dbc73ce05e5c311d81f2810fc8c897bfa72454f697f4fc338b9ce78b3`。
- 三处更新清单一致：`build_id=0240881095e17bdd`、`apk_size=22192987`、`apk_sha256=ec3a7b94...`、notes 仅本轮 3 条通俗说明。
- **真机未验收**：需安装 `build_id=0240881095e17bdd` 后在真机复核桌面图标、深浅切换与启动器刷新。

## 第七十四轮（BH89）：规划 Phase 2/3/4 组件、玻璃光学与动效、渲染调度策略（真机未验收）

- 承接 `docs/UIUI_GAP_AND_UPGRADE_PLAN.md` 未完成项，在 `app/src/main/cpp/momui/` 新增 23 组 `.h/.cpp`：Phase 2 P1 组合组件 13 个（SearchFieldView、SelectButton、SelectListPanel、SlideToConfirmView、ActionButtonView、AccordionView、DateReelView、CounterView、CarouselView、GlassDialogController、MenuPresentationAnimator、GlassCardView、BadgeView），Phase 3 光学/玻璃动效 9 个（GlassOptics、GlassEnvironment、GlassPressEffect、GlassPullStretch、DropletMorph、GlassTextSwap、GlassRevealView、SweepTransitionAnimator、ZoomTransitionController），Phase 4 渲染调度策略 1 个（GlassRenderPolicy）；全部 `.cpp` 已注册进 `CMakeLists.txt` 的 `UiUiShell` 目标。
- 光学预设写入 `refraction 6→37`、`bevelWidthRatio 0.42→0.62`、`dispersion 0.12`、`blur 0.35→2.2`、`rim 0.55`、`topReflection 0.3`、`innerShading 0.1`、`caustic 0.08`、阴影 `0.12/34/22`；`GlassEnvironment` 5Hz（0.2s）限频并在滚动/动画期间暂停自适应；按压 0.965、橡胶拉伸 0.16、水滴 SDF 融合、扫过转场 0.48s、缩放转场 0.42s 均使用 `SpringState`/`motion` 且支持 reduce motion。
- `GlassRenderPolicy` 实现可见区裁剪、背板组并集预算（8Mpx / 2 屏）、嵌套玻璃审计、脏区合并、模糊纹理 LRU 缓存、滚动期间暂停动态背景、单渲染线程帧提交与页面预算（捕获 8Mpx/10 次、draw call 220、encoder 48、池 256MB、玻璃层 30、长帧 1%）。
- 门禁与测试：新增 `UiUiArchitectureRound74Test` 6 条静态契约并登记 `REQUIRED_TEST_CLASSES`；`run_gates.py` 新增 **BH89** 与正反夹具；BH88 更新说明移除「笑脸/图标」当轮绑定，BH85–BH88 继续校验结构与内部信息；`docs/ROUND74_UIUI_PHASE2_3_4.md`、`docs/GATES.md`、`AGENTS.md` 已登记。
- **真机未验收**：本轮未新增运行期演示页与 KitGallery 入口，组件未接入真实业务页面；真机视觉/手感/键盘避让/转场帧率/120Hz 帧时间目标（P95 ≤ 8.3ms、长帧 < 1%）与冻结帧像素回归均未验收。当前证据仅为静态契约单测、native 编译与门禁。

### 第七十四轮静态验证结果

- 版本 0.4.4 / versionCode 8（同版本重建，未滚动版本），构建标识 `UPDATE_BUILD_ID=61e21f29211670c9`。
- 全量构建：`./gradlew :app:assembleDebug :app:assembleRelease :app:testDebugUnitTest --max-workers=1 --console=plain --no-daemon` → **BUILD SUCCESSFUL**（`../build_uiuishell_gate.log`，1m 58s，107 tasks）；`buildCMakeDebug[arm64-v8a]` 与 `buildCMakeRelWithDebInfo[arm64-v8a]` 均执行；构建日志 `warning:` 0、`Missing class` 0；APK 仅含 `arm64-v8a` 单一 ABI。
- JVM 单测：80 个测试类 / 406 条用例（0 failures、0 errors、7 skipped），含 `UiUiArchitectureRound74Test` 6 条全部通过。
- `run_gates.py --selftest`：ALL PASS（含 BH89 正反夹具，`../gates_round74_selftest.log`）。
- Release APK：`dist/MOM-Android-0.4.4-release.apk`，22,344,539 字节，SHA-256 `c55048dec1a8f862711b4797a275256569ea3c7f04a6a3014d0b306dccf0178f`，v2/v3 签名验证通过，`zipalign -c -P 16 4` 通过。
- Debug APK：`dist/MOM-Android-0.4.4-debug.apk`，43,564,901 字节，SHA-256 `330d37232bbcf8d54e0c21124aab2a9be5abe4ab9094ad8ee99d29980dc36487`。
- 三处更新清单一致：`build_id=61e21f29211670c9`、`apk_size=22344539`、`apk_sha256=c55048de...`、notes 仅本轮 3 条通俗说明。
- **真机未验收**：需安装 `build_id=61e21f29211670c9` 后在真机复核全部新组件视觉/手感/布局、弹窗与转场帧率、滚动期间动态背景与玻璃层预算、键盘避让及 120Hz 帧时间目标。

## 第七十五轮（BH90）：UiUi 规划未完成项收口（组件演示 / 光学接入 / 运行期调度 / Phase 0 工具；真机未验收）

- 组件演示页：新增 `momui/ComponentShowcaseView.{h,cpp}` 并注册 `CMakeLists.txt`，设置页「更新与诊断」新增「组件演示」行；`ShellRootViewController` 全屏覆盖层、返回键优先关闭；`MainActivity.captureComponentShowcaseScreenshot()` 用 PixelCopy 保存 PNG 至 `mom/Exports/Screenshots/`。覆盖 P0 五组件（TextInputView 输入/校验、Checkbox、ButtonGroupView 共享玻璃动作组、ToastCenter 轻提示、PopoverPresentationController 锚定浮层）与 SearchFieldView、SelectButton/SelectListPanel、SlideToConfirmView、ActionButtonView、AccordionView、DateReelView、CounterView、CarouselView、GlassCardView/BadgeView、GlassTextSwap、GlassRevealView、GlassDialogController 以及动效/光学参数行。
- 光学真实接入：`GlassEffect.h` 新增 `uiui::GlassOpticOverride`；`GlassConfiguration` 携带可选覆盖，`GlassMaterialProvider::resolve` 统一 fold-in（折射/色散/边缘高光/焦散/投影）；`VisualEffectView::setGlassOpticOverride` 持久化到 Storage 并在所有独立玻璃解析调用传入；`momui/GlassStyleKit.h` 将 `GlassEnvironment::shared().effectiveOptics()` 转为覆盖值；同步 `uiui-overlay` 5 个文件（GlassEffect.h、VisualEffectView.h/.cpp、GlassMaterialProvider.h/.cpp）。
- 运行期调度：`GlassRenderScheduler` 新增 `noteScrollActivity()` / `tickScrollIdle()`（steady_clock + 0.12s 空闲回收）；`ShellRootViewController::handlePageScrolled` 标记滚动活跃；`UiUiShell.cpp::observeFrameMetrics` 每帧 `tickScrollIdle` → `beginFrame/appendGlassSubmission/endFrame` → `evaluateSample`，`Perf: GLASS` 摘要追加 `scroll=` 与 `budget=PASS/FAIL`；`MOMDynamicBackground` 在滚动期间暂停重绘并在结束后恢复。
- Phase 0 工具：`tools/perf/glass_baseline.py`（解析真实 `Perf: GLASS`、输出 JSON/预算判定、缺失日志退出 2 不编数、A/B ≥12 轮中位数+MAD、3×MAD 且 5%）、`tools/perf/glass_pixel_diff.py`（PNG 像素 diff）、`tools/perf/frozen_frame_capture.py`（adb 截图，无设备退出 2 NO_DEVICE）。
- 工具自检：`glass_baseline.py --selftest` PASS、`glass_pixel_diff.py --selftest` PASS（合成夹具，不代表真机数据）；`frozen_frame_capture.py` 当前无设备按设计 NO_DEVICE。
- 门禁与测试：新增 `UiUiArchitectureRound75Test` 6 条静态契约并登记 `REQUIRED_TEST_CLASSES`；`run_gates.py` 新增 BH90 与正反夹具；`docs/ROUND75_UIUI_CLOSEOUT.md`、`GATES.md`、`AGENTS.md` 登记。
- **真机未验收**：组件演示页视觉/手势、PixelCopy 截图、GlassOptics 真实 GPU 观感、冻结帧像素回归、小米 15 真机滚动 P95/lateFrame 对比与 1/10/30 玻璃基准、A/B 测量全部未真机验收；当前环境 `adb devices` 为空、无 `/dev/kvm` 与模拟器镜像。

### 第七十五轮静态验证结果

- 版本 0.4.4 / versionCode 8（同版本重建，未滚动版本），构建标识 `UPDATE_BUILD_ID=93cb6967ad9ec04e`。
- 全量构建：`./gradlew :app:assembleDebug :app:assembleRelease :app:testDebugUnitTest --max-workers=1 --console=plain --no-daemon` → **BUILD SUCCESSFUL**（`../build_uiuishell_gate.log`，5m 39s，107 tasks）；构建日志 `warning:` 0、`error:` 0、`Missing class` 0；APK 仅含 `arm64-v8a` 单一 ABI。
- JVM 单测：81 个测试类 / 412 条用例（0 failures、0 errors、7 skipped），含 `UiUiArchitectureRound75Test` 6 条全部通过。
- `run_gates.py --selftest`：ALL PASS（含 BH90 正反夹具，`../gates_round75_selftest.log`）。
- 正式门禁：`run_gates.py --test-results app/build/test-results/testDebugUnitTest --build-log ../build_uiuishell_gate.log --apk-dir ../dist --record` → **三大门禁族共 105 项 ALL PASS**（`../gates_round75_record.log`，已刷新 `release_ledger.json`）；BH90 新增正反夹具。
- Release APK：`dist/MOM-Android-0.4.4-release.apk`，22,393,691 字节，SHA-256 `20b37370f8686db374254c9fc3f460a4cf02d793765cf87fa4a05bae4feb9b3e`，v2/v3 签名验证通过，`zipalign -c -P 16 4` 通过。
- Debug APK：`dist/MOM-Android-0.4.4-debug.apk`，43,668,738 字节，SHA-256 `b3167abba63ca16fb9535fb569e0b8785046045fab627b67bc5cb71222f8a1c7`。
- 三处更新清单一致：`build_id=93cb6967ad9ec04e`、`apk_size=22393691`、`apk_sha256=20b37370...`、notes 仅本轮 3 条通俗说明。
- **真机未验收**：需安装 `build_id=93cb6967ad9ec04e` 后在真机复核组件演示页全部 P0/P1/P2/P3 组件视觉与手势、PixelCopy 截图、玻璃光学 GPU 观感、滚动预算日志与动态背景联动、冻结帧像素回归、小米 15 性能基线与 1/10/30 玻璃基准。

## 第七十六轮（BH91）：LiquidDroid 对标九项提升（静态/单测/门禁，真机未验收）

- 承接用户对 LiquidDroid 对比表九项（排除最后三项：演示与文档、测试与性能、Material3 兼容层）的提升要求。
- 玻璃核心/样式/主题背板：新增 `momui/GlassRecipeKit.{h,cpp}`：`GlassSizeTier` 四档（Small/Medium/Large/ClearLarge）与 `GlassSizeRecipe`、`makeTieredGlassSurface`（写入 `GlassOpticOverride`）、`GlassContactLight`（10Hz 起亮 / 2Hz 慢衰减）、`GlassSettings`（触感/扩散/降低透明度并同步 `GlassEnvironment`）、`GlassBackdropHost`（内容+覆盖层与 `submitAmbientSample`）。
- 取色与日期时间：新增 `ColorPickerView.{h,cpp}`（IPR `GradientLayer` 三层合成 HSV 取色板、色相滑杆、Hex 预览、`ColorWellView`）；新增 `CalendarView.{h,cpp}`（7×6 日期网格、闰年与月天数、最小/最大日期钳制、翻月）；新增 `DateTimeExtra.{h,cpp}`（`MonthYearPickerView` 年/月双列、`DurationPickerView` Countdown 时/分与 Timer 时/分/秒）。
- 文字编辑/搜索：新增 `SearchTokenView.{h,cpp}`（令牌去重/添加/删除/清空/回调 + 输入框 + `FloatingSearchView` 玻璃胶囊展开 `SearchFieldView`）。
- 页面骨架/列表导航：新增 `GlassPageSkeleton.{h,cpp}`（`GlassToolbarView`、`GlassScaffoldView`、`GlassListPageView`、`GlassDockView`、`GlassTabHost`）；新增 `ListInteractionViews.{h,cpp}`（`PullToRefreshView` 下拉刷新、`SwipeRowView` 左滑操作行，均为 `PanGestureRecognizer` 手势）。
- 玻璃动效：`GlassPressEffect` 接入 `GlassContactLight`（`contactIntensity()`、`contactLight()`，`isRunning()` 覆盖接触光）；所有新组件注册 `CMakeLists.txt` 并接入 `ComponentShowcaseView` 演示区。
- 门禁与测试：新增 `UiUiArchitectureRound76Test` 5 条静态契约并登记 `REQUIRED_TEST_CLASSES`；`run_gates.py` 新增 BH91 与正反夹具；`docs/ROUND76_LIQUIDDROID_UPGRADE.md`、`GATES.md`、`AGENTS.md` 登记。
- **真机未验收**：新组件视觉与触摸手势（取色板拖动、日历点击、滚轮、令牌删除、浮动搜索展开、Dock/Tab、下拉刷新、左滑揭示）、接触光观感与页面骨架布局均未在真机验证；当前环境 `adb devices` 为空、无模拟器。

### 第七十六轮静态验证结果

- 版本 0.4.4 / versionCode 8（用户未要求滚动版本，保持当前版本重建），构建标识 `UPDATE_BUILD_ID=b1de3a0bac408c44`。
- 全量构建：`./gradlew :app:assembleDebug :app:assembleRelease :app:testDebugUnitTest --max-workers=1 --console=plain --no-daemon` → **BUILD SUCCESSFUL**（`../build_uiuishell_gate.log`，2m 24s，107 tasks）；构建日志 `warning:` 0、`error:` 0、`Missing class` 0；APK 仅含 `arm64-v8a` 单一 ABI；`app-release-unsigned.apk` 经 `zipalign -P 16 4` 与 `apksigner` v2/v3 签名。
- JVM 单测：82 个测试类 / 417 条用例（0 failures、0 errors、7 skipped），含新增 `UiUiArchitectureRound76Test` 5 条全部通过。
- `run_gates.py --selftest`：ALL PASS（含 BH91 正反夹具，`../gates_round76_selftest.log`）。
- 正式门禁：`run_gates.py --test-results app/build/test-results/testDebugUnitTest --build-log ../build_uiuishell_gate.log --apk-dir ../dist --record` → **三大门禁族共 106 项 ALL PASS**（`../gates_round76_formal.log` / `../gates_round76_record.log`）。
- Release APK：`dist/MOM-Android-0.4.4-release.apk`，22,479,707 字节，SHA-256 `50416ddda03e15e9f62f3fa42ae2dbe1b065cd97e02026d9294bb621d776aa28`，v2/v3 签名与 `zipalign -P 16` 验证通过。
- Debug APK：`dist/MOM-Android-0.4.4-debug.apk`，43,819,883 字节，SHA-256 `314ba3f63e680076f9fe0510ede257088bfc9f8ad8c2ac55a4d3ff99910b974a`。
- 三处更新清单一致：`build_id=b1de3a0bac408c44`、`apk_size=22479707`、`apk_sha256=50416ddd...`、notes 仅本轮 3 条通俗说明。
- **真机未验收**：需安装 `build_id=b1de3a0bac408c44` 后在真机复核取色板拖动、日历点击、年月/时长滚轮、搜索令牌删除、浮动搜索展开、Dock/Tab 切换、下拉刷新、左滑操作行、接触光观感与页面骨架布局。

## 第七十七轮（BH92）：UiUi 融合排查与液态玻璃交互修复（静态/单测/门禁，真机未验收）

- 版本：`versionName 0.4.4` / `versionCode 8`（未收到滚动版本指令，保持同版本重建）；源码指纹 `build_id = bfccb30f09709dfb`，三份 `UiUiShellUpdate.json` 已同步同版本 SHA、大小、时间与三条通俗更新说明。
- 全量构建：`./gradlew :app:assembleDebug :app:assembleRelease :app:testDebugUnitTest --max-workers=1 --console=plain --no-daemon` → **BUILD SUCCESSFUL**（`../build_uiuishell_gate.log`，5m 24s）；构建日志 `warning:` 0、`error:` 0、`Missing class` 0；APK 仅含 `arm64-v8a` 单一 ABI。
- JVM 单测：83 个测试类 / 423 条用例（0 失败 / 0 错误 / 7 跳过），其中新增 `UiUiArchitectureRound77Test` 6 条静态契约。
- Release APK：`dist/MOM-Android-0.4.4-release.apk`，22,487,899 字节，SHA-256 `3a823113ac5abe8d08445d9429509cc4411b4c1224b04d18c6190982a31d2a63`；`zipalign -c -P 16 4` 通过，`apksigner verify` v2/v3 签名通过。
- Debug APK：`dist/MOM-Android-0.4.4-debug.apk`，43,858,081 字节，SHA-256 `4070ae9ad656f3bcbf9108b7238d2c2e02c74f98323569b9dcfdc68abbe754fe`。
- 门禁：`run_gates.py --selftest` ALL PASS；正式门禁（`--test-results app/build/test-results/testDebugUnitTest --build-log ../build_uiuishell_gate.log --apk-dir ../dist --record`）**三大门禁族共 107 项 ALL PASS**（SQ 11 + BW 4 + BH 92，含新增 BH92）。旧门禁 BH15/BH36/BH76/BH77/BH84/BH85 已同步到 `SearchBarView`、自适应 Sheet 与新 `attachSheetTopDrag` 返回类型，其余约束保持不变。
- 静态交付物：源码 ZIP `dist/MOM-Android-0.4.4-source.zip` 与校验清单 `dist/MOM-Android-0.4.4-SHA256SUMS.txt`（最终 SHA 见清单与交付消息）。
- **真机未验收**：当前环境无真机、无模拟器、无 `/dev/kvm`，以上仅为静态检查、native/JVM 单测与门禁结果；液态玻璃观感、小米 15 Adreno Vulkan 嵌套玻璃无花屏、分段拖动跟手、Sheet 底部手势与折叠屏/平板自适应、页面切换帧率、底栏交叉淡入、搜索栏输入法联动均需真机复测。详见 `docs/ROUND77_UIUI_FUSED_POLISH.md`。

## 第七十七轮修订（同版本重建）：设置页分段控件改用 UiUi 原生液态玻璃

- 用户 2027-01-01 明确指示「设置页液态玻璃分段，不用管小米15花屏」，撤销第六十八/七十七轮为小米 15 Adreno Vulkan 花屏保留的普通 `View` 自绘分段规避；`SettingsSegmentedControl` 改为继承 `uiui::SegmentedControl`，使用其 `LiquidLensView(Large)` 液态透镜、内容捕获/Portal 回放、原生拖动连续选择、点击与 SpringState 动画；5 处创建点（主题/翻牌来源/动态背景风格/115 过滤/下载来源）接口不变。
- 门禁与单测同步：BH13 / BH83 / BH85 / BH92 及 `UiUiArchitectureRound70Test` / `UiUiArchitectureRound77Test` 改为校验「继承原生 SegmentedControl + 完整源码头 + ValueChanged 事件」，并反向拦截旧普通 View 自绘实现（`indicatorTint_` / `SegmentPanRecognizer` / `installPanRecognizer`）；`docs/UIUI_MANDATORY_RULES.md` 与 `AGENTS.md` 删除 Adreno 花屏例外。
- 版本：`versionName 0.4.4` / `versionCode 8`（用户未要求滚动版本，保持同版本重建）；构建标识 `build_id = e3760ded6ab8875d`。
- 全量构建：`./gradlew :app:assembleDebug :app:assembleRelease :app:testDebugUnitTest --max-workers=1 --console=plain --no-daemon` → **BUILD SUCCESSFUL**（`../build_uiuishell_gate.log`，5m 38s）；构建日志 `warning:` 0、`error:` 0、`Missing class` 0；APK 仅含 `arm64-v8a` 单一 ABI。
- JVM 单测：83 个测试类 / 423 条用例（0 失败 / 0 错误 / 7 跳过）。
- Release APK：`dist/MOM-Android-0.4.4-release.apk`，22,524,763 字节，SHA-256 `1c2d01065f0746e7adf3d0a4b0ab5adf563a3d05e3209041af5c234ab20b8fe4`；`zipalign -c -P 16 4` 通过，`apksigner verify` v2/v3 签名通过。
- Debug APK：`dist/MOM-Android-0.4.4-debug.apk`，43,927,673 字节，SHA-256 `9ffbbacc43b62a897b476d01eeca1d46d55419379105d7b5af4b5231cd4fdd60`。
- 源码 ZIP：`dist/MOM-Android-0.4.4-source.zip`，19,401,465 字节，SHA-256 `2c5d2d40445db288fff21dee1bb0d6439de6d0eab584982bfcc9b9f943a7b23b`（671 项，结构与上一版一致，已剔除 `app/.cxx` 与 `app/build`）。
- **真机未验收**：当前环境无真机、无模拟器、无 `/dev/kvm`；原生液态玻璃分段在小米 15 Adreno Vulkan 嵌套玻璃卡片内的实际显示/回放效果、拖动跟手与点击切换需真机复测。

## 第七十七轮修订补充（BH93）：Sheet 遮罩进度联动（同版本重建，真机未验收）

- 用户追问「与 iOS 还差细节为什么不完成」后补齐 Sheet 遮罩随拖动进度连续插值：`SpringSheetDrag` 新增 `DismissProgressHandler onDismissProgress` 与 `reportProgress()`，把跟手拖动、回弹、detent 切换、手动下滑以及按钮/遮罩点击关闭的 0→1 进度回传给调用方；调用方用 `1 - progress` 连续设置遮罩 alpha。
- 覆盖范围：设置页通用 Sheet、发现页 ONE Sheet / 订阅导入 / 站点 Cookie / LTX 与 ONE 账号面板、识图结果 Sheet。设置/发现页移除关闭时独立运行的 0.22s 遮罩淡出，保证遮罩与面板同一条弹簧进度；订阅导入/Cookie/识图取消、遮罩点击改为 `dismissAnimated(0.0)` 弹簧下滑后再清理；发现 ONE 手动下滑关闭后直接清理，修复重复 `closeOneSheet` 二次下滑。
- 门禁与单测：新增 **BH93** `round77c_sheet_backdrop_drag_progress` 与正反夹具；`UiUiArchitectureRound77Test` 新增第 7 条 `sheetBackdropAlphaTracksDragProgress`；`ROUND77_UIUI_FUSED_POLISH.md`、`GATES.md`、`AGENTS.md` 已登记。
- 版本：`versionName 0.4.4` / `versionCode 8`（用户未要求滚动版本，保持同版本重建）；构建标识 `build_id = 5e625236c3883385`。
- 全量构建：`./gradlew :app:assembleDebug :app:assembleRelease :app:testDebugUnitTest --max-workers=1 --console=plain --no-daemon` → **BUILD SUCCESSFUL**（`../build_uiuishell_gate.log`，6m 00s）；构建日志 `warning:` 0、`error:` 0、`Missing class` 0；APK 仅含 `arm64-v8a` 单一 ABI。
- JVM 单测：83 个测试类 / 424 条用例（0 失败 / 0 错误 / 7 跳过），`UiUiArchitectureRound77Test` 7 条全部通过。
- 门禁：`run_gates.py --selftest` ALL PASS；正式门禁 **三大门禁族共 108 项 ALL PASS**（SQ 11 + BW 4 + BH 93，含新增 BH93）。
- Release APK：`dist/MOM-Android-0.4.4-release.apk`，22,528,859 字节，SHA-256 `e4cbb405bb29c6fa2be94c3726e7ef6ec13402743c3cb4d199a933d1fe7b5504`；`zipalign -c -P 16 4` 通过，`apksigner verify` v2/v3 签名通过。
- Debug APK：`dist/MOM-Android-0.4.4-debug.apk`，43,942,075 字节，SHA-256 `4593d338b8867844ec6674e031daf12b2c4dccd02c6946ff9756ddf5b2c23783`。
- **真机未验收**：当前环境无真机、无模拟器、无 `/dev/kvm`；Sheet 跟手拖动时遮罩连续渐变的观感、松手回弹与下滑关闭速度衔接、导入/Cookie/识图取消与遮罩点击下滑、多尺寸面板适配均需真机复测。


## 启动图标更新：色彩渲染最新镭射背景笑脸（同版本重建，真机未验收）

- 按用户要求将启动图标改为会话「色彩渲染」最新笑脸：浅色 `smile_light.png`（全息镭射背景 + 紫色霓虹笑脸），深色 `smile_dark.png`（镭射纹理深色分级背景 + 液态铬玻璃笑脸），源图均 2048×2048。
- 已替换 10 张 `ic_launcher.png`（默认 `mipmap-*` 48/72/96/144/192 与 `mipmap-night-*` 48/72/96/144/192），均为 2048 源图 LANCZOS 等比缩放的 opaque RGBA PNG，无透明边、无拉伸；`AndroidManifest.xml` 保持 `@mipmap/ic_launcher` 与 roundIcon 引用。
- 门禁：BH88 锁定 10 张新图标 SHA-256 与正反夹具，`run_gates.py --selftest` ALL PASS；文档、GATES、AGENTS 与三份更新清单文案同步更新。
- 版本：`versionName 0.4.4` / `versionCode 8`（未滚动版本）；构建标识 `build_id = aa30f4d666847abe`。
- 全量构建：`BUILD SUCCESSFUL`（4m 52s）；构建日志告警 0、错误 0、Missing class 0；仅 `arm64-v8a` 单 ABI。
- JVM 单测：83 类 / 424 条（0 失败 / 0 错误 / 7 跳过）。
- Release APK：22,647,643 字节，SHA-256 `06c8484a02de2b8685752bef0b3fa9cde2b370dda943061d6a5bdbd515ee83b1`；Debug APK SHA-256 `a8b8e2c97a28233a6e7da6ee678607d5c45eac3ff91ca230c5ac576091efcc06`。
- 正式门禁：三大门禁族共 108 项 ALL PASS（含 BH88 图标哈希更新）。
- **真机未验收**：桌面图标实际渲染、系统深浅模式切换后启动器图标刷新与各密度清晰度仍需真机确认。


## 第七十八轮（BH94）：设置页整页花屏、检查更新闪退、删除组件演示、Cloud 快闪对齐（静态/单测/门禁，真机未验收）

- 设置页花屏根因：`render.log` 依赖环 `SegmentContentCapture → SegmentContentRow → SegmentView → MultiLayer → SegmentContentCapture`；`SegmentLabel` 构造期永久禁用材质适配并清空内容效果，保留原生液态透镜，同步 `uiui-overlay`。
- 检查更新闪退根因：`rebuildUpdateDialog()` 每次状态变化销毁并重建 `VisualEffectView` 玻璃弹窗、嵌套玻璃图标圆底且叠加 Toast 玻璃层；改为单玻璃面板复用 + 普通图标圆底 + 弹窗内不叠 Toast。
- 删除设置「更新与诊断 → 组件演示」入口；BH90 改判为反向拦截设置页残留。
- Cloud：线上 `0.12.4` / 功能版本 `0.12.0` 与本地一致；`/api/flash/random` 当前 `source_blocked=true`；Android 快速快闪优先 Cloud + 熔断 + 本机直连回退，原快闪不走 Cloud 故旧异常与 Cloud 无关。
- 新增 `UiUiArchitectureRound78Test` 5 条与 BH94 门禁 + 正反夹具。
- 版本：`versionName 0.4.4` / `versionCode 8`（未滚动版本，保持同版本重建）；构建标识 `build_id = 76ec6459a9edd9dd`。
- 全量构建：`./gradlew :app:assembleDebug :app:assembleRelease :app:testDebugUnitTest --max-workers=1 --console=plain --no-daemon` → **BUILD SUCCESSFUL**（`../build_uiuishell_gate.log`）；构建日志 `warning:` / `error:` / `Missing class` 均为 0；APK 仅 `arm64-v8a` 单一 ABI。
- JVM 单测：84 个测试类 / 429 条用例（0 失败 / 0 错误 / 7 跳过），`UiUiArchitectureRound78Test` 5 条全部通过；`UiUiArchitectureRound75Test` 改判设置页不得残留组件演示入口。
- 门禁：`run_gates.py --selftest` ALL PASS（含 BH94 正反夹具）；正式门禁 **三大门禁族共 109 项 ALL PASS**（SQ 11 + BW 4 + BH 94，含新增 BH94）。
- Release APK：`dist/MOM-Android-0.4.4-release.apk`，22,647,643 字节，SHA-256 `1ebf5affc7b04df0d03c4ecd79cd3b70d796d44d2e99ce32f11547e72f03a75b`；`zipalign -c -P 16 4` 通过，`apksigner verify` v2/v3 签名通过。
- Debug APK：`dist/MOM-Android-0.4.4-debug.apk`，43,938,953 字节，SHA-256 `20af74f441d2f95ca99a4d9e5c1c6270e7b4aa7c9399dd72ab84c419344ad106`。
- 三份更新清单 `UiUiShellUpdate.json` / `docs/UiUiShellUpdate.json` / `dist/UiUiShellUpdate.json` 一致：`build_id=76ec6459a9edd9dd`、`apk_size=22647643`、`apk_sha256=1ebf5aff...`、notes 仅本轮 3 条通俗说明。
- **真机未验收（无真机）**：设置页花屏、检查更新弹窗跨状态、组件演示入口删除、Cloud/本机回退快闪播放均需真机复测；Cloud 源站出口 `source_blocked` 需在具备 Cloudflare 凭据的环境部署修复。


## 第七十九轮（BH95）：页面弹簧动效、发现页打开无反应、iOS 交互对齐与液态玻璃性能（静态/单测/门禁，真机未验收）

- 根因：`SearchBarView` 构造体内调用 `setBackgroundColor(uiui::Color())`，UiUi `View::setBackgroundColor` 走 `shared_from_this()`，在 `std::make_shared<SearchBarView>()` 尚未绑定 weak_this 时抛 `std::bad_weak_ptr`；`render.log` 44 次 `Frame tick failed: bad_weak_ptr` 与本轮 5 次模块打开后的 0.4–0.9s 一一对应，重建被打断导致发现页打开后无反应。
- 修复：移除 SearchBarView / ComponentShowcaseView 构造期 self setter；UiUi `View.cpp`、`ViewAnimation.cpp`（含 uiui-overlay 逐字节镜像）、`Interaction.cpp` 的 lifetime 守卫统一改 `weak_from_this().lock()`；`ViewAnimationState::record()` 对 `weak_from_this().expired()` 的未托管视图直接即时赋值、不建轨道。
- 交互：`PageTransition` 进入弹簧 0.42/0.12 同时驱动 alpha 0→1 与缩放 0.975→1，退出 0.28/0.0 驱动 alpha 1→0 与缩放 1→0.985，完成复位；发现页/设置页/根控制器每次 `setFrame` 前 `resetPageTransition`；发现页点击手势 `press(bool)` 原位收缩 0.965 并弹簧回弹。
- 性能：发现页页面内容层玻璃卡共享视口裁剪捕获组 `mom.discover.shared`（弹层保持独立捕获，不降级 UiUi 液态玻璃）；`MOMDynamicBackground` 新增 30fps 时间门控 `lastApplyTimestamp_` / `kFrameInterval = 1.0 / 30.0`，降低整屏 damage 与背板重捕获频率。
- 新增 `UiUiArchitectureRound79Test` 5 条与 **BH95** 门禁 + 正反夹具；`ROUND79_SPRING_DISCOVER_PERF_PARITY.md`、`GATES.md`、`AGENTS.md` 已登记。
- 版本：`versionName 0.4.4` / `versionCode 8`（用户未要求滚动版本，保持同版本重建）；构建标识 `build_id = c6a47ebfaa731444`。
- 全量构建：`./gradlew :app:assembleDebug :app:assembleRelease :app:testDebugUnitTest --max-workers=1 --console=plain --no-daemon` → **BUILD SUCCESSFUL**（`../build_uiuishell_gate.log`，6m 06s，107 tasks）；构建日志 `warning:` / `error:` / `Missing class` 均为 0；APK 仅 `arm64-v8a` 单一 ABI。
- JVM 单测：85 个测试类 / 434 条用例（0 失败 / 0 错误 / 7 跳过），`UiUiArchitectureRound79Test` 5 条全部通过。
- 门禁：`run_gates.py --selftest` ALL PASS（含 BH95 正反夹具）；正式门禁 **三大门禁族共 110 项 ALL PASS**（SQ 11 + BW 4 + BH 95，含新增 BH95）。
- Release APK：`dist/MOM-Android-0.4.4-release.apk`，22,651,739 字节，SHA-256 `c7d4ab1cd757fad1c540269848ed4acc807d17e77da5e686c92157807adaf6b6`；`zipalign -c -P 16 4` 通过，`apksigner verify` v2/v3 签名通过。
- Debug APK：`dist/MOM-Android-0.4.4-debug.apk`，43,950,126 字节，SHA-256 `dfe7332236c72e18e2efadd4ec5eca5ecf9a32310f1275a19577201d7ddf2eef`。
- 三份更新清单 `UiUiShellUpdate.json` / `docs/UiUiShellUpdate.json` / `dist/UiUiShellUpdate.json` 一致：`build_id=c6a47ebfaa731444`、`apk_size=22651739`、`apk_sha256=c7d4ab1c...`、notes 仅本轮 3 条通俗说明。
- **真机未验收（无真机）**：当前环境无真机、无模拟器、无 `/dev/kvm`；页面进入/退出弹簧手感、发现页模块打开后的加载态与结果页、卡片按压反馈、动态背景 30fps 观感、玻璃共享组后的帧率与层叠效果均需真机复测。


## 第八十轮（BH96）：`View::setFrame` 非 identity transform 卡死修复（静态/单测/门禁，真机未验收）

- 根因：第七十九轮页面过渡缩放 0.975/0.985 与发现页按压 0.965 给视图施加非 identity transform 后，点按回调经 JNI 同步触发重建/布局调用 `View::setFrame` 抛 `std::invalid_argument("frame can only be set with an identity transform")`；`UiUiAndroidHost` 每帧捕获但不恢复布局标记，导致 tick/touch 每 8ms 持续失败、界面卡死。
- 修复：`View::setFrame` 遇非 identity transform 自动清除 `interactionBaseTransform_`/`interactionTransforms_` 并把 `outermostLayer()` transform 复位为 identity 后继续写入 frame；发现页按压 `touchesEnded`/`touchesCancelled` 先 `press(false)` 再派发点按/取消回调。
- 新增 `UiUiArchitectureRound80Test` 5 条与 **BH96** 门禁 + 正反夹具；`ROUND80_FRAME_TRANSFORM_FREEZE.md`、`GATES.md`、`AGENTS.md` 已登记。
- 版本保持 `versionName 0.4.4` / `versionCode 8`，按新源码指纹重建；构建标识 `build_id = 177c27d349e2d6eb`。
- 构建：`./gradlew :app:assembleDebug :app:assembleRelease :app:testDebugUnitTest --max-workers=1 --console=plain --no-daemon` → **BUILD SUCCESSFUL**（2m 18s 增量完成，原生 `View.cpp` 与测试已重新编译）；构建日志中 `warning:` / `error:` / `Missing class` 均为 0；APK 仅 `arm64-v8a` 单一 ABI。
- JVM 单测：86 个测试类 / 439 条用例（0 失败 / 0 错误 / 7 跳过），新增 `UiUiArchitectureRound80Test` 5 条通过。
- 门禁：`run_gates.py --selftest` ALL PASS（含 BH96 正反夹具）；正式门禁 **三大门禁族共 111 项 ALL PASS**（SQ 11 + BW 4 + BH 96，含新增 BH96）。
- Release APK：`dist/MOM-Android-0.4.4-release.apk`，22,651,739 字节，SHA-256 `f3d8aff44e96e5e62781af66a8d038e02236b7a932bbda4a8b17d14dbd2c7551`；`zipalign -c -P 16 4` 通过，`apksigner verify` v2/v3 签名通过。
- Debug APK：`dist/MOM-Android-0.4.4-debug.apk`，43,950,640 字节，SHA-256 `612182a14b7ee1ddab4076532e15fbed04a5f34b01b6948b232a99c223df03a8`。
- 三份更新清单 `UiUiShellUpdate.json` / `docs/UiUiShellUpdate.json` / `dist/UiUiShellUpdate.json` 一致：`build_id=177c27d349e2d6eb`、`apk_size=22651739`、`apk_sha256=f3d8aff4...`、notes 仅本轮 3 条通俗说明。
- **真机未验收（无真机）**：页面切换、发现页点击、持续滑动与触摸响应需真机复测。

## 第八十一轮（BH97）：UiUi 审查 P0/P1/P2 缺陷修复（静态/原生行为/单测/构建，真机未验收）

- 修复内容：`PageTransition` 取消语义与发现/订阅卡片原位 zoom 展开/返回；`ShellRootViewController` 防误移除与尺寸守卫；`ViewAnimationState::cancelProperty` 按属性取消 Transform、保留 alpha 和加性显示快照；进程内 Spring 接管以 `finished=false` 结束；`View::setFrame` 取消 Transform 轨道并通知交互复位；`UiUiAndroidHost` tick/触摸异常退避限流与清理；玻璃预算运行期回灌、动态背景 30fps→12fps 自适应降载、嵌套玻璃/背板组低频审计；玻璃卡内 9 处嵌套角标去嵌套；`SelectButton`/`SelectListPanel` 生命周期与滚动重排；`ZoomTransitionController` transform 驱动；`performWithoutAnimation` 立即落位；overlay 镜像同步。
- 原生行为验证：独立 `UiUiRound81AnimationTests` 已实际编译并运行，输出 `UiUi Round81 animation regression tests passed`；覆盖 Transform 不连停 alpha、`setFrame` 后无回流、无动画立即落位、标准/进程内 Spring 替换取消、多加性轨道连续性六组行为。历史 `UiUiViewAnimationTests` 仍含已移除旧 API，不计入本轮通过范围。
- 新增 `UiUiArchitectureRound81Test` 5 条与 **BH97** 门禁 + 正反夹具；`ROUND81_UIUI_REVIEW_FIX.md`、`GATES.md`、`AGENTS.md` 已登记。
- 版本保持 `versionName 0.4.4` / `versionCode 8`（用户未要求滚动版本，同版本重建）；Debug/Release `build_id = a55e70909746777d` 一致。
- 完整终验：`./gradlew :app:assembleDebug :app:assembleRelease :app:testDebugUnitTest --max-workers=2 --no-daemon` → **BUILD SUCCESSFUL**（`../build_uiuishell_r81_final.log`，1m 50s，107 tasks）；构建日志 `warning:` / `error:` / `Missing class` 均为 0；APK 仅 `arm64-v8a` 单一 ABI。
- JVM 单测：87 个测试类 / 444 条用例（0 失败 / 0 错误 / 7 跳过，437 条通过），`UiUiArchitectureRound81Test` 5 条全部通过。
- Release APK：22,766,427 字节，SHA-256 `e0bc4c0fe0d33342d02a4fd6761a9400c0358b5d6d07e1e43654e38fe17695e3`；`zipalign -c -P 16 4` 通过，`apksigner verify` v2/v3 通过，证书 SHA-256 与旧包一致。
- Debug APK：44,093,204 字节，SHA-256 `e916d622e61dd6107589e4daa990090163c36fb1928f71d6887a0eb4be52ada3`；签名证书与 Release/旧包一致。
- 三份更新清单已同步：`build_id=a55e70909746777d`、`apk_size=22766427`、`apk_sha256=e0bc4c0f...`，notes 仅本轮 3 条通俗说明。
- 门禁：`run_gates.py --selftest` ALL PASS；正式门禁 **三大门禁族共 112 项 ALL PASS**（SQ 11 + BW 4 + BH 97，含新增 BH97），结果见 `../gates_uiuishell_r81_final.log`。
- **真机未验收（无真机/模拟器）**：真实触摸卡死恢复、页面弹簧观感、卡片 zoom 像素与落点、发现页线上模块加载、动态背景降载观感、低端机 FPS/120Hz 抖动及 Adreno/Mali GPU 耗时均需设备复测；本轮不把编译或静态门禁等同于真机流畅度保证。

## 第八十二轮（BH98）：全项目状态、生命周期、文件提交与原生可移植性审查

- 范围：实际发布的 `UiUiShell`、vendored `UiUi` 与 `uiui-overlay`；参考工程不混入改动。版本保持 `0.4.4 / build 8`，用户未要求滚动版本；Debug/Release `build_id=e715097e7a9a0e7b` 一致。
- 已确认修复：JAV 首页成功/失败都结束 `refreshing`；ViewModel 销毁解绑单例归档更新回调；新增 `AtomicCacheWriter`，十类非续传缓存/快照不再共用固定 `.tmp`，并发写入使用独立临时文件，失败不先删除旧目标；续传分片保持不变。
- 原生审查：宿主 GCC 先实测暴露 `rectForBounds` 非 void 收尾告警，随后因 `SystemColors.cpp` 缺少 `<cstddef>` / 未声明 `size_t` 编译失败。现增加空边界防御返回、显式 `<cstddef>` 与 `std::size_t`，合法输入行为不变；两个 UiUi 文件均逐字节同步 overlay。
- 修复前失败证明：`ProjectAuditRound82Test` 当时 **5/5 失败、0 错误**；本机双并发 HTTP 封面夹具实际返回 `[1,0]`，成功回调被固定临时文件竞争吞掉；JAV 刷新与回调解绑也分别失败。原生告警和编译失败均来自真实宿主构建，不把测试夹具自身早期编译问题算作项目缺陷。
- 聚焦修复后验证：最终 `ProjectAuditRound82Test` **6 条**与 `AtomicCacheWriterTest` **3 条**全部通过，覆盖封面竞争、JAV 双分支、回调解绑、原子提交装配、原生确定性/可移植性及镜像、文档登记；原子提交测试覆盖独立临时路径、压力下完整版本、异常保留旧目标并清理临时文件。
- 之前修复复验：`../native_r82_final.log` 中 `UiUiRound81AnimationTests` 已重新编译并实际输出 `UiUi Round81 animation regression tests passed`，六组 Transform/Spring/无动画落位行为仍通过；最终宿主日志未再出现上述原生告警或类型错误。
- 全量 JVM 单测：**89 个测试类 / 453 条用例（0 失败 / 0 错误 / 7 跳过，446 条通过）**，由本轮最终 XML 实际汇总。
- 完整终验：`./gradlew :app:testDebugUnitTest :app:assembleDebug :app:assembleRelease` → **BUILD SUCCESSFUL**（`../build_uiuishell_r82_final.log`，5m 55s）；该 Android 构建日志中 Kotlin/Java 告警、C/C++/CMake 告警、`Missing class` 均为 0。宿主编译证据独立记录，不混入 Android BW 统计。
- 门禁兼容：BH23/BH26/BH36/BH73 不再强制旧 `out.write` / 固定 `tmp.renameTo` 实现，改为校验等价原子提交调用；LTX UTF-8 编码仍通过实际 `AtomicCacheWriter` 源码检查。正反夹具未删除或放空。
- 门禁：`run_gates.py --selftest` **ALL PASS**；正式三大门禁族 **113 项 ALL PASS**（SQ 11 + BW 4 + BH 98），BH98 已写入发布台账，结果见 `../gates_uiuishell_r82_final.log`。
- Release APK：22,766,427 字节，SHA-256 `ce7d0a2e0111170b9a29a4ef6c4dcd02fc4038357cf8b395ede5a40b1afdcf03`；`zipalign -c -P 16 4` 通过，`apksigner verify` v2/v3 通过，仅 `arm64-v8a`，证书 SHA-256 与旧包一致。
- Debug APK：44,093,305 字节，SHA-256 `ac6df4d99009c1ce79312da5c80739729221cbb9f89c9ff596b90279069478c3`；签名证书与 Release/旧包一致。
- 三份更新清单已同步：`build_id=e715097e7a9a0e7b`、`apk_size=22766427`、`apk_sha256=ce7d0a2e...`，notes 仅本轮 3 条通俗说明，永久 GitHub Release 下载地址保持不变。
- **真机未验收（无真机/模拟器）**：刷新控件设备观感、进程内真实生命周期与内存、线上缓存恢复、外部存储持久化、真实触摸卡死恢复、动画观感、低端机 FPS/120Hz 抖动及 Adreno/Mali GPU 耗时均未验证；宿主机并发与原生行为测试不等同于设备或外部系统保证。

## 第八十三轮（BH99）：UiUi 交互、快闪随机池、JAV 链路与图片内存审查

- 版本保持 `0.4.4 / build 8`。快闪改为 iOS 随机页、持久 seen、Cloud 24 条与本机回退；JAV 回环失效监听可重建，线路过滤和清晰度解析有真实回环/二进制夹具；共享图片缓存释放完成历史强像素并支持 trim 后重取；公共按压、模块 0.93/0.76 触感、系统 reduced-motion、zoom 圆角与双页面左缘返回已接入。
- 中间构建真实发现并修复发现/订阅左缘方法归属及订阅 zoom 坐标系错误；全量测试初次失败还暴露固定第 6 页测试夹具与真实 IO 调度假设，已通过覆盖随机页队列和测试调度器注入修正，没有删除生产异步优化。
- 最终全量 JVM：**94 个测试类 / 468 条用例，0 失败 / 0 错误 / 7 跳过（461 条通过）**，由本轮最终 XML 实际汇总；`ProjectAuditRound83Test` 5 条与 `FlashFeedEngineParityRound83Test` 3 条均通过。
- 完整终验：`./gradlew :app:testDebugUnitTest :app:assembleDebug :app:assembleRelease --max-workers=2 --no-daemon` → **BUILD SUCCESSFUL**（`../build_uiuishell_r83_final.log`，6m 18s）；Android 构建日志中 Kotlin/Java、C/C++/CMake 告警与 `Missing class` 均为 0。四组宿主原生回归（图片 trim、按压、zoom、UiUi Round81 动画）均实际运行通过。
- 门禁：`run_gates.py --selftest` **ALL PASS**；正式三大门禁族 **114 项 ALL PASS**（SQ 11 + BW 4 + BH 99），BH99 已写入发布台账，结果见 `../gates_uiuishell_r83_final.log`。
- Release APK：22,786,907 字节，SHA-256 `b9a006306a6f28a6a6baea96fda5cc13eb30b23b4e636bd298028db55658dc1a`；`zipalign -c -P 16 4` 通过，`apksigner verify` v2/v3 通过，仅 `arm64-v8a`。Debug APK：44,143,059 字节，SHA-256 `f74526d12ca2d201990187d0b55d8725ea9d549ffb3b7a1ec479e856cfd930a3`。
- 三份更新清单已同步：`build_id=04e665c93be870a8`、`apk_size=22786907`、`apk_sha256=b9a00630...`，notes 仅本轮 3 条通俗说明，永久 GitHub Release 下载地址保持不变。
- **真机未验收，模拟器未验收**：没有当前构建 FPS、GPU 时间戳或视觉截图，不宣称低端机流畅保证或提升百分比；JAV 清晰度解析尚未接可见线路 UI，发现/订阅完整业务“完全等价”仍未证实。详见 `ROUND83_IOS_PARITY_PERFORMANCE.md`。

## 第八十四轮（BH100）：JAV 四源可见选择、本机解析与发现/订阅接线审查

- 版本保持 `0.4.4 / build 8`。JAV「线路」由提示文案改为四源实时状态、可见清晰度、手动选择与同源播放；自动选择遵守 iOS 的 Pro → 123AV → JavDay → Jable 优先级和等待规则，云端保留全部线路与逐线路 headers。
- 新增 `JavLocalSources`，Cloud 关闭时仍可本机解析 123AV / JavDay / Jable；123AV 包含 episodes、stream JSON 和 HLS master 多清晰度，Jable 搜索按卡片边界匹配，避免相邻推荐串号。
- JAV 详情补齐独立 115 / PikPak 入口，并贯通账号弹层和云播完成回调；115/PikPak 不参与四源自动选择。
- 生命周期与性能：源任务随详情取消，旧 generation 不得回填；宿主关闭 Sheet 保留类型直到下滑执行；源状态只局部重建 Sheet，后台清晰度探测并发限制 4，不降级液态玻璃、弹簧或 zoom。
- 聚焦验证：首轮 Kotlin + C++/CMake 编译成功、未报告编译告警；`JavSourceSelectionAndParsingTest` 12 条通过，123AV 转义 JSON 用例在修复前真实失败后转绿。
- 发现/订阅：审计枚举 95 个原生事件键/前缀并要求明确宿主处理；BOX AES 图片、HLS key/map、Range/206、Hub 播放与运行时解析纳入最终全量回归。
- 新增 `ProjectAuditRound84Test`、BH100 及正反夹具，详见 `ROUND84_JAV_SOURCE_PARITY.md` 与 `GATES.md`。
- 修复 ONE 长按倍速忽略设置的问题：保留已有长按路由与原速恢复，新增 0/1.5/2/3 倍设置消费；关闭时原生不再伪报“2x 播放中”。事件扫描同时修正对 `event|1` 精确分支的识别，避免把已接线路由误报为缺失。
- 全量 JVM：**96 类、489 条、0 失败、0 错误、7 跳过**。`PerformanceRound50` 旧首成功源字面量契约已迁移到四源优先级/来源 ID 结果，聚焦与全量测试均重跑通过。
- 宿主原生：从当前 UiUi 源码重建后，图片缓存 trim、公共按压/reduced-motion、zoom 圆角与交互、Round81 弹簧动画四组全部通过。
- Debug/Release 最终同版本构建：`BUILD SUCCESSFUL in 2m 58s`；新日志未检出 Kotlin/Java/C/C++/CMake 编译告警或 R8 Missing class。首次 R8 daemon 因构建资源消失，清理旧守护进程后以 4GB 堆、2 worker、Kotlin in-process 重跑成功。
- Release 已签名并通过 16KB 对齐与签名校验。build ID `c861e0d0292fd494`；Release 22,811,483 B，SHA-256 `dcfdf4913ed8a349a6d0484f8ab220ee79155cce36d4c2609905d8f3d079fd80`；Debug 44,154,586 B，SHA-256 `bf43ea51ded2cb09d5f1fef3ed00d876bd090fce0ab5779d8b5c5977d295256e`。
- 三处 `UiUiShellUpdate.json` 已同步同一 build ID、Release 大小、哈希和当前构建更新文案。正式三族门禁 **115/115 ALL PASS**，包含门禁正反夹具、新构建日志、全量 JVM XML 和最终 APK 静态形态。
- 最终源码 ZIP 已做全条目 CRC 校验，包含本轮 JAV、本机源、测试、BH63/BH100 门禁与发布台账；五项产物的最终 SHA-256 以 `MOM-Android-0.4.4-SHA256SUMS.txt` 及本轮终验日志为准。**真机未验收、模拟器未验收**。
