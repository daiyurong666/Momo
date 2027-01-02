# 第五十轮：卡死/播放器布局/ONE 详情慢修复 + MOM-Cloud 默认接入

## 日志定位（用户 2026-12-29 真机日志，构建 `9e9c9a7f3d917bfc`）

- `app.log`：`17:22:26` ONE 列表 30 条 30ms，但 `17:22:40` 变为 3126ms；`17:23:04` ONE 播放 `id=67997 mp4=1 hls=1` 系统播放器 9 条候选连续失败切换；`17:23:50` 黄果列表 9525ms；`17:25:43`、`17:26:05` JAV 首页两次成功 21372ms / 35951ms（同一请求重复/并发）。
- `render.log`：`17:24:21` 播放器页 `layers=1322`、`bd0=mom.player.glass.liquid/1m/145x87`、`fps=19.6`；`17:25:03` `win=24.55s frames=40 drawn=2 fps=0.1`；`17:25:26` 起 `layers=4380`、`bc=26/22.08Mpx`、`fps=0.6~4.6`；`17:26:05` JAV 落地 `tick=100.46ms ren=73.70 atl=45.50 layers=4365/4380`；`17:27:49` `win=68.21s frames=70 drawn=18 fps=0.3 tickHz=1.0`、`MAIN_THREAD_GAP tickMax=67.49ms`；播放器 `bd0=mom.player.glass.liquid/15m/940x1469` 单组背板 21.89 Mpx。

## 根因

1. **字幕按钮不跟随控件隐藏**：`applyOnePlayerControlsVisibility()` 隐藏了返回/标题/静音/画中画/旋转/倍速/面板，唯独漏了 `onePlayerSubtitleButton`。
2. **网速与进度条重叠**：`onePlayerNetworkLabel` 固定在 `{120,36,84,18}`，与进度触摸区 `{touchX,30,touchW,32}` 完全重叠。
3. **播放器玻璃共享组撑成整屏背板**：播放器 15 个 Liquid 玻璃控件共享 `mom.player.glass` group，并集 940×1469 = 21.89 Mpx，每帧整屏重捕获，实测 0.1~8 fps。
4. **播放器打开时底层发现页仍常驻**：只隐藏 `onePlayerOverlay` 之外的自身，底层 `scroll` 整页（JAV 首页 4380 层）仍参与场景分析与玻璃捕获。
5. **发现模块列表全量建卡**：`rebuildJavHomeSections()` 等直接一次性创建全部玻璃卡；上一轮只窗口化了 LTX。
6. **JAV 首页重复加载**：`loadJavHome()` 无在途去重，切走再切回会并发发起多轮请求，先后完成各建一次全页。
7. **ONE 详情慢**：`articleDetail` 无单飞，预取与详情重复请求；`fetchLegacyDetail` 3 轮×3 并发最多 9 次 `article/detail`；`requestEnvelope` 每次新建 `newFixedThreadPool(minOf(16, hosts.size))` 并对全部线路竞速、`poll(10s)+get(2s)`；`collectionBundle` 最多 6+3 页；详情同时并发剧集/评论/合集/4 张封面，且缓存未命中时整页空白等待。
8. **本机抓取/过门链路慢且重复**：JAV/LTX 走本机直连或过门，JAV 播放需本机 JavPlayPro 单源解析，切源/超时容易串行失败。

## 修复

- `DiscoverSubscriptionPages.cpp`
  - `applyOnePlayerControlsVisibility()` 增加 `onePlayerSubtitleButton->setHidden(!show)`，字幕按钮随播放器控件同步显隐。
  - 播放器面板高度 124→128；网速标签移到独立行 `{touchX,63,min(touchW,128),16}`，按钮行从 y=80 下移到 y=85，不再与进度轨道/拖动热区重叠。
  - `makeLiquidGlassCard()` 去掉共享 `mom.player.glass` group，改为每控件独立紧贴自身区域捕获（仍用 `GlassEffectStyle::Liquid`，材质不降级）。
  - 播放器打开时把底层 `scroll` 从父视图摘离（`removeFromSuperview`），关闭时插回索引 0；底层发现页整棵树不再参与每帧场景分析。
  - 用通用 `CardWindowSlot`（`addWindowedCard`/`mountCardSlot`/`unmountCardSlot`/`syncCardWindow`/`scheduleCardWindowSync`）替换并删除旧 `LtxCardSlot`/`ltxCardSlots`/`syncLtxCardWindow`/`scheduleLtxCardWindowSync`；ONE 主列表、ONE 专区、黄果、JAV 首页分区、JAV 子页、买瓜、LTX、通用列表统一只在视口上下 0.35 屏范围内挂载真实卡片，离屏卸载，滚动/布局/重建后合并调度同步。
- `JavRankingSource.kt` / `JavPlaybackSource.kt` / `MOMCloudClient.kt`
  - MOM-Cloud 客户端（`https://huzhongsha.ccwu.cc`）：`/api/jav/relay` 中转 JAV 列表/HTML，`/api/jav/resolve/{code}?source=...` 取元数据与多源播放地址，`/api/ltx/items` 取 LTX 实时目录/详情，封面经 `/api/cover`。
  - JAV 目录与本机回退：云端中转失败自动落本机 `DomainHttp`；详情优先云端 `source=metadata` 元数据（不强制 refresh），失败回退本机/中转 HTML 解析。
  - JAV 播放：云端四源（javplaypro/123av/javday/jable）用 `ExecutorCompletionService` 并行解析（总截止 9.5 秒，取最先可用线路及 headers），全部失败回退本机 `resolveJavPlayPro`；保留请求头。
- `LtxSource.kt`：云端开启时目录 `cloudFeed` 分页、详情读云端缓存 `refresh=false`、目录同步读取 `catalog_live_total` 实时总数、导出走 `cloudExportSnapshot` 分页；关闭云端或失败回退原有加密/过门/本地持久目录；抽出统一 `detailFromItem` 消除详情构建重复。
- `OneSource.kt` / `DiscoverViewModel.kt`
  - 共享 8 线程 `requestPool` + `detailInFlight` 按条目编号单飞；`fetchLegacyDetail` 3 轮×3 并发（最多 9 次）→ 最多 2 次顺序补拉；`requestEnvelope` 每请求最多 4 线路竞速、共享池、总截止 7.2 秒（单请求 5.2 秒）；`collectionBundle` 首轮最多 2 页、回退最多 1 页。
  - 详情缓存未命中时先用列表项标题/封面/简介秒开骨架；封面立即预取，评论延后 180ms、剧集 450ms、合集 1100ms 错峰；线路测速延后 650ms 自动触发；详情依赖按 `条目:合集` 去重。
  - `loadJavHome` 增加 `javHomeJob` 在途复用与 `javHomeGeneration` 防止旧请求串写；强制刷新才取消旧任务；封面预取上限 36→24。
- MOM-Cloud 默认开启与设置入口
  - `CloudModePrefs`（`BASE_URL=https://huzhongsha.ccwu.cc`，prefs `mom_cloud_mode` 默认 `enabled=true`）与 `MOMCloudClient`。
  - `SettingsPersisted.cloudEnabled: Boolean = true`（编码/解码 `cloudEnabled`），`SettingsReducer` 支持 `set|cloudEnabled|0/1`，`SettingsUiState` payload 增 `cloudEnabled=1/0`，`SettingsViewModel` 收集状态时写入 `CloudModePrefs`。
  - `SettingsPageView.cpp` 主页面配置区新增「MOM-Cloud 云端聚合」开关（`IconName::CloudDownload`，默认开），`updateMainInline` 同步开关状态；关闭后 JAV/LTX 回到本机抓取与过门链路；115 扫描/云播/下载保持本地，不代理视频流。

## 验证

- 静态：`./gradlew assembleDebug assembleRelease testDebugUnitTest`、BH63 正反夹具、三大门禁族全部通过（见 `docs/BUILD_REPORT.md`、`../gate_round50_full.log`）。
- 单测：`PerformanceRound50Test` 6 条 + 全量 JVM 单测（见报告）。
- 未做真机 A/B：真机播放器帧率、字幕按钮/网速布局视觉、播放器打开关闭底层页恢复、发现模块滚动窗口切换、ONE 详情实际耗时、MOM-Cloud 在手机网络下的实网耗时与播放成功率、关闭 Cloud 回退本机链路均为**真机未验收**。
