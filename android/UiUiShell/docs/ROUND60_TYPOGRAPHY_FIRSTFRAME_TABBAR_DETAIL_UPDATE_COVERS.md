# 第六十轮：字体/字号与深浅自适应、发现首帧、底栏回退、详情页对齐 iOS、更新并发下载、封面秒开

> 版本保持 `0.4.4`（versionCode 8，用户未要求滚动版本时不升版本）。本文件为静态检查、单测与门禁依据；真机未验收项在 `BUILD_REPORT.md` 中显性标注。

## 1. 字体、字号与文字颜色（深浅模式自适应）

- 新增 `app/src/main/cpp/MOMDesignTokens.h`：
  - `iosSystemFont(size, weight)` 统一使用系统字体，并把散值字号收敛到 Apple HIG / SwiftUI 标准文本样式：
    caption2 11 / caption 12 / footnote 13 / subheadline 15 / callout 16 / body 17 / title3 20 / title2 22 / title 28 / largeTitle 34。
  - `adaptiveAccent(rgb)`：深色保持原强调色，浅色自动压暗到与白色至少 3.2:1（图标、进度、描边用）。
  - `accentControl(rgb)`：实心强调控件底持续压暗到白字对比度 ≥ 4.6:1（播放按钮、数量角标、导入按钮）。
  - `accentText()` = `Color::label()`（对齐 iOS `Brand.accentText == Color.primary`），`secondaryText()` = 62% 前景，`tertiaryText()` = 45% 前景。
  - `tabBarTint()`：深色 `#A6FF00` 健身绿，浅色 `#0E6B3D` 同色系深一档。
- 四个文字工厂（发现/订阅页、设置页、识图覆盖层、权限提示）全部改用 `mom::design::iosSystemFont`，并开启 `setAdjustsFontForContentSizeCategory(true)`（Dynamic Type）；单行标签开启 `setAdjustsFontSizeToFitWidth(true)` + 最小缩放 0.80。
- 发现/订阅页 39 处把模块强调色直接当正文色的 `makeLabel` 全部改为 `Color::label()` / `secondaryLabel()` / `systemBlue()`；23 处实色前景/图标改为 `adaptiveAccent(accent)`；白字仅保留在已压暗的 `accentControl` 实心底、播放器蒙版和错误提示上。

## 2. 冷启动首帧直接显示发现页

- 原生 `ShellRootViewController.h`：`selectedIndex_` 初值从 `0`（空白媒体库占位页）改为 `kDiscoverTabIndex(2)`。
- Kotlin `ShellUiState` 默认 tab 改 `ShellTab.Discover`；`ShellTab.fromStorageKey(null)` 回退 `Discover`。
- `ShellPreferencesDataSource` 冷启动首次读取忽略旧持久化 tab 并固定返回 `Discover`（`coldStartTabConsumed`），之后用户点按底栏仍正常持久化切换。
- `MainActivity` 首次系统文件权限弹窗延后到首帧绘制后（`postOnAnimation` + `postDelayed(260ms)`），返回软件时发现页已就绪。

## 3. 底栏缩放回退上一版本 + 选中色保留 iOS 健身绿

- `ShellRootViewController.cpp` `layoutBar` 回退上一版本公式：Phone 一律 `{0, height-fitted.height, fitted.width, fitted.height}`；Pad 按安全区居中 `{safe.left+(safeWidth-fitted.width)/2, height-fitted.height-safe.bottom, fitted.width, fitted.height}`。删除第 59 轮的 `std::min(width, 144.0)` 左靠收起态与 Pad 贴左 21pt。
- 选中色不再使用硬编码 `Color(0.66, 1.0, 0, 1)`，展开态与收起态统一 `mom::design::tabBarTint()`，随深浅模式切换（深色 #A6FF00 / 浅色 #0E6B3D）。

## 4. 详情页取消底部「在浏览器打开原页面」并对齐 iOS 布局

- `rebuildDetail` 删除底部 `makePillButton("在浏览器打开原页面", ...)` 及 `openPage` 触发，资源为空提示同步去掉「或打开原页面」。
- JAV / LTX精选（对齐 iOS `JavDetailView`）：
  - 封面全宽（屏宽 − 20×2）、缺省 800:539、圆角 22；LTX专区（对齐 `LTXDetailView`）封面屏宽 − 12×2、缺省 3:4、圆角 26。
  - hero 标签行：番号 / 发行日期 / 评分胶囊（caption 12，强调胶囊底 `adaptiveAccent` 16%）。
  - 标题 `title3 semibold 20`；来源胶囊「JavRanking」/「javcosmos LTX」+ caption 副标题。
  - 56 高主播放按钮（强调玻璃底 + 白字标题 17 semibold「播放正片」+ caption2 11 副标题，点击 `detailPlay`）+ 50×50 圆形玻璃按钮：喜欢（liked 红心）、线路（仅 JAV，`detailSource`）、磁力/链接（数量角标，`detailMagnet`）。
  - LTX 专区标题改 20 semibold，展开/收起按钮 caption 12。
- 新增 `DiscoverViewModel.onDetailSource()` / `onDetailMagnet()` 与 `MainActivity` 事件路由，按钮点击有明确提示，不再无响应。

## 5. 更新包下载多路并发提速

- `UpdateClient.downloadApk`：
  - 先 `GET Range: bytes=0-0` 探测；手动跟随 301/302/303/307/308（最多 5 跳），每跳保留 Range/UA/Cache-Control，避免 HttpURLConnection 自动跳转丢 Range。
  - 探测 206：校验 `Content-Range` 总大小与清单 `apk_size` 一致，拆 `APK_RANGE_CHUNKS = 8` 路并发分片；每分片独立连接 + `RandomAccessFile` seek 到各自区间写入；单分片失败最多重试 2 次并回滚该片进度；全部完成后统一校验大小与 SHA-256 再原子改名。
  - 探测 200（镜像不支持 Range）：复用该响应单流读完并校验，功能不退化。
  - 进度回调加锁 + 180ms 节流，避免多线程回调竞争。
- 内部入口 `downloadApkFromCandidates` 仅用于同模块单测注入本地 HTTP 服务器；生产 `downloadApk` 仍强制 GitHub/GitHub 镜像白名单。
- 新增 `UpdateClientMultiRangeTest` 3 条：302 重定向保留 Range + 8 路并发 + 单分片 500 重试 + SHA/大小/进度 100；200 单流回退；坏 SHA 镜像自动切下一个候选。

## 6. 所有封面加载优化到秒开

- `CoverCache.download`：去掉 Kotlin 侧 `BitmapFactory` 完整解码 → 缩放 → JPEG82 重编码，改为明文图片直接落盘原始字节；黄果 AES 加密封面只做透明解密后按原始字节落盘，由 native `Image::fromFile(path, 1.0, maxPixelDimension)` 用 AImageDecoder 下采样解码（少一次全尺寸解码与编码，保留 WebP/PNG 原生解码）。
- `DiscoverViewModel.prefetchCovers`：保存 `coverPrefetchJob`，新列表/筛选到来先取消上一轮预取；首屏/列表上限 36→48，并发 12→16。
- `CoverCache.prefetch` 默认 limit 48 / concurrency 16。
- `AsyncImageDecoder`：worker 3→6，内存缓存 96→192 条，预算 96MB→160MB；发现/订阅封面就绪轮询 `Timer::create(0.04)` → `0.016`（16ms）。

## 7. 门禁与自检

- BH72 更新：不再要求第 59 轮左靠 144pt 与硬编码绿色，改为要求整宽旧版几何、禁止 144pt 残留、要求 `tabBarTint()`、AsyncImageDecoder 6 worker。
- 新增 BH73 `round60_typography_firstframe_tabbar_detail_update_covers`：扫描本文件涉及的全部源码、单测、文档与 BUILD_REPORT，含正反夹具自检（`--selftest` 必须 ALL PASS）。

## 8. 验证边界

- 已完成：静态检查、JVM 单测（含新增 `UpdateClientMultiRangeTest`）、三大门禁与 Release 构建。
- 真机未验收：首帧发现页实际视觉、字体/字号在 REDMI K Pad 2 上的观感、底栏回退后的手感、详情页与 iOS 逐像素对比、真实网络下更新包 8 路并发速度、全模块封面秒开体感，均需真机复核。
