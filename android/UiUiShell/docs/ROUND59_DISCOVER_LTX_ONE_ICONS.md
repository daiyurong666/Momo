# 第五十九轮：发现封面加速 · ONE 自适应布局 · LTX精选/JAV 回环等价 · 图标审计 · 底栏

> 版本保持 **0.4.4 / versionCode 8**（用户未说「滚动版本」，不递增版本号）。
> 划分：**静态/单测/门禁/宿主机真网探针** 与 **真机未验收** 严格区分；本轮没有 adb 真机，所有真机视觉/帧率/系统弹窗项未验收。

## 1. 发现页封面加载加速
- `DomainHttp.getBytes` 成功后不再 `disconnect()`，归还 HTTP 连接池；初始化 `http.keepAlive=true`、`http.maxConnections=16`，避免每张封面重新 TCP/TLS 握手。
- `CoverCache` 缓存目录升级 `discover_covers_v2`，最长边从 720 提到 **900px**（对齐 iOS `OneImageLoader`），默认并发 8；原生 `AsyncImageDecoder` 解码 worker 从 2 提到 3。
- **ONE 动图 WebP 首帧快径**：ONE `/storage/thumb/*.webp` 实为 4–5MB 的 ANIM 动图（首帧 `VP8 ` / `VP8L`，约 15–50KB）。`CoverCache.fetchCoverBytesFor` 先以 `Range: bytes=0-131071` 取文件头 + 第一帧 `ANMF`，重包成可解码静帧 WebP（首帧超 128KB 时再取 1MB 头段；`ALPH` 帧/不完整数据回退全量），避免移动网络下载整段 4.8MB 动图。
- 默认 HTTPS 校验失败（部分 CDN/私有出口证书链不完整）时，封面下载回退 `insecureHttpsGetBytes` 再试一次；封面为公开图片，不带登录 Cookie。黄果/买瓜加密封面仍走 AES-128-CBC 解密后缩放。

**宿主机真网探针（非真机）**
| 模块 | 封面 8 张 | 说明 |
| --- | --- | --- |
| ONE | 8/8，总 1.6s，最大 1.6s | 3 张 ANIM WebP 首帧分别约 15/48/17KB（原 4.8/3.5MB 级） |
| LTX精选 | 8/8，总 0.79s | 走本机代理；无代理云主机直连 DMM 约 4.36s（线路差异） |
| 黄果 | 8/8，总 0.29s | 解密后 `plainOk=true`（JPEG） |
| 买瓜 | 8/8，总 0.49s | 解密后 `plainOk=true`（JPEG） |
| JAV | 8/8，总 0.6s | 总耗时随网络波动 |

## 2. ONE 自适应封面（对齐 iOS 0.13.0 OneViews.swift）
- ONE 封面比例随屏幕宽度自适应：列数与列宽按可用宽度动态计算，封面保持 16:9 等比；ONE 专区保持 3:4。
- ONE 时间线由固定单列 16:9 改为 `LazyVGrid(.adaptive(minimum: 300, maximum: 420), spacing: 8)` 等价算法：按可用宽度计算列数，列宽 300–420pt 且封面 16:9 随列宽等比缩放；`buildOneVideoCard`/`oneCardHeightFor` 支持多列按行排布。
- ONE 专区由固定两列改为 `adaptive(minimum: 150, maximum: 240)`，默认 3:4 封面随列宽缩放；新增 `buildOneZoneCard`/`oneZoneCardHeightFor`。
- ONE `feed("all")` 的影视(3)/点播(6) 两条 discovery 时间线改为并发请求（共享 8 线程池，各自 4 线路竞速），探针从约 4.7s 降到 3.45s（云主机线路）。
- HLS 线路起播前排序：`orderPlaybackPlan` 对 MP4 与 HLS 都并发测速（前 4 条、1.4s 超时），`ExecutorCompletionService` 首个可达线路立即置顶，死线路留后；探针 orderMs 197–305ms。

## 3. 发现播放能力与 iOS 0.13.0 等价核对
- **ONE 回环网关** `OneMediaResourceLoader`：加入 `OneHlsCrypto`（AES-128-ECB，内置密钥 `saIZXc4yMvq0Iz56`）、64MB 缓存、明文/密文嗅探、`.ts` 解密后本地 Range 切片、清单改写、HTTPS 信任（媒体代理）。探针：manifest 287–552ms，首分片约 1.1MB / 1.2–2.1s，TS 头 `47 40 11 10 00 42 f0 25`，`manifestOk=true`、`segmentOk=true`。
- **JAV 回环网关** `JavPlaybackGateway` + `JavPlaylistFilter`：127.0.0.1 临时端口、租约路由、请求头注入、手动重定向、Range、HLS 改写、JavDay 广告分片过滤、JPLP/JPVR 容器解包、64MB LRU 缓存、预取；拒绝 115 主机。修复 `JavPlaybackSource` 过滤掉 JavPlayPro PNG 容器（`asset.url=*.png`）导致「没有可播放的正片资源」的问题：放行 javplaypro / `/sp/` PNG 候选，由网关解包。探针 SNOS-334：detail 481ms、playback 384ms、manifest 669ms、首分片 1.39MB/563ms，TS 同步字节正常。Cloud 四源并发解析 `resolveWithCloud` 保持不动。
- **LTX精选**：对齐 iOS 0.13.0 `LTXSelectLocalClient`，全部本机直连 javcosmos（不再依赖 MOM-Cloud）：`fetchPageHtml`/`loadWork`/`fetchPlayback`；修复评分最高用 `parseZoneHtml`；修复 `ensureGate @Synchronized` 与 `loadWork` 并行磁力死锁（`gateReady/loginReady @Volatile` + 已过门跳过）；登录账号 `huzhongsha / syea0109@d`；详情后台预取播放并入网关预热。
- 探针：五分类 recent 23 / rated 24 / daily 50 / weekly 50 / sales 19；详情 2.95s、13 个资源（磁力 12、ed2k 0）；封面 8/8。
- **未通过项（源站侧）**：LTX精选 `fetchPlayback` 当前访问 javcosmos 返回的播放列表 URL 时，javcosmos 自身返回 `Upstream error: 403 Forbidden`（复测 3 个作品、2 个 variant，直连与代理均 403；请求头/流程与 iOS 0.13.0 源码一致，iOS 客户端同样只能拿到该 403）。本机回环网关能力已由 JAV 与 ONE 两条链路实测通过，LTX精选源站播放需待上游恢复后复测；本项未达成，不伪造通过。
- 其余源：黄果 feed 0.4–0.6s、detail 0.99s；买瓜 feed 1.0–1.2s、detail 0.37s；JAV feed 1.0–2.1s、8 分类可用；ONE feed 3.45s、131 条。

## 4. 图标核查
- 新增 `tools/gates/icon_audit/audit.py` 宿主机桩编译 `SettingsIcons.cpp` / `FlashIcons.cpp`，逐枚举渲染 72×72 并检查 alpha 覆盖率：**设置 52/52、快闪 27/27** 全部非空，报告 `tools/gates/icon_audit/last_report.json`。
- 底栏 5 个模板图标（媒体库/快闪/发现/订阅/设置）函数齐备，C++ 编译通过。
- 资源图：6 张发现模块品牌 PNG 签名/宽高有效；**Manifest 原先无 `android:icon`**（桌面显示系统默认图标）→ 已从 iOS 0.13.0 `AppIcon-1024.png` 生成 5 个密度 `mipmap-*/ic_launcher.png` 并配置 `android:icon` / `android:roundIcon`。

## 5. 底栏（Safari 收起左靠 + iOS 健身绿）
- `ShellRootViewController::layoutBar`：Phone 收起态 `compactBar_` 使用 `frame = {0, height-fitted.height, min(width,144), fitted.height}`（UiUi 单药丸 102pt 居中于 144pt 框 → 实际左外边距 21pt，贴左显示，不再横跨整屏居中）；Pad 收起态 `x = safe.left + 21`；展开态不变。保留 identity transform 防 `setFrame` 断言。
- `tabBar_` 与 `compactBar_` 均 `setTintColor(uiui::Color(0.66f,1.0f,0.0f,1.0f))`（#A8FF00，iOS 健身 App 荧光绿）。

## 6. 单测/门禁与真机未验收
- 新增 `DiscoverRound59Test`（5 条）：ANIM WebP VP8/VP8L 首帧提取、截断/ALPH 拒绝、ONE AES-ECB 解密/明文透传、JAV 广告分片过滤、JavPlayPro PNG→JPLP 回环解包。
- 新增 **BH72** `discover_covers_one_layout_ltx_icons_round59`（含正反夹具，含宿主机图标审计）；BH71 同步改判 LTX精选为纯本机 javcosmos（禁止 MOMCloudClient）。
- 真机未验收：所有真机视觉效果（封面秒开体感、ONE 自适应列宽实际像素、底栏左靠/健身绿、桌面图标）、165Hz 帧率、LTX精选源站播放恢复、Android 默认授权流程均需真机复测。
