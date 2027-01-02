# 第四十轮：滑动掉帧与无法播放修复（0.4.4 同版重建）

依据用户上传的 2026-12-29 `app.log` / `render.log`（0.4.4 build `bf042fe475ef3754`）定位，不滚动版本（0.4.4 / versionCode 8），保持 UiUi 原生液态玻璃材质不降级。

## 日志证据

- `render.log` 共 2689 行：`Perf: SLOW` 424 条、`Perf: SUMMARY` 56 条；慢帧原因统计 `GLASS_BACKDROP 220 / GLASS_SDF_FIELD 110 / SCENE_ANALYSIS 59 / MAIN_THREAD_GAP 21 / PRESENT_WAIT 11 / UI_UPDATE_LAYOUT 2 / SUBMIT_WAIT 1`。
- 重负载滚动汇总：`frames=113 fps=56.1 slow=113 dropped=129 tickAvg=16.70 renAvg=15.09 gpuAvg=14.71 bcAvg=22.2 fldAvg=16.4 fltAvg=4.6 cmAvg=9.2 drawsAvg=137 top=GLASS_BACKDROP(108)`。
- 单帧：`tick=34.61 cause=GLASS_BACKDROP ren[cpu=31.76 ana=13.53 ...] gpu=13.81 layers=5304/307/4798/29 bc=25/67.14Mpx fld=19/19.41Mpx`；另有 `ana=36.62 layers=5311/5311/4831/25` 全量重建帧（30–55ms）。
- 空闲页 `frames=240 drawn=120 fps=119.7`：旧口径 `fps` 实际是 tick 频率（frames/win），真实绘制帧率只有 60；本轮修正为 `fps`=真实绘制帧率、`tickHz`=tick 频率。
- `app.log`：00:20–00:21 打开 ONE/黄果/JAV/买瓜均成功，但此后无任何播放器日志；`buygua/290825` 详情成功 1 个资源后点击「播放视频」无响应，日志无报错。

## 卡顿根因与修复

1. 详情页封面解码反复整页重建（`SCENE_ANALYSIS` / `layers=5304/5304`）
   - 原因：`DiscoverSubscriptionPages.cpp` 发现页 `drainDecodedCovers()` 任意一张待布局封面完成就 `deferOnOwner` 立即 `rebuildContent()`；订阅页也只按批 0.12s 合并、不等 pending 清空且不避让滑动；解码失败项不擦除 pending，pending 可能永不收敛。
   - 修复：发现页与订阅页统一改为 `scheduleCoverLayoutRefresh()`：全部 `pendingCoverLayoutPaths` 清空后，0.12s 合并定时器且 `ScrollView::isDragging()/isDecelerating()` 为真时顺延，松手/停稳后只重建一次；解码失败也擦除 pending；`rebuildContent()` 重置合并定时器。
2. IPR 每帧全量场景 admit/build/cull（`ana` 5–36ms）
   - 原因：`SceneSnapshot::updateConservativeComposition()` 每帧无条件跑 `admitBackdropMeshes/OwnRoundedShapes/BlendingGroups/UnitScaleRestorations/CornerMasks`，其中 `admitCornerMasks()` 会重复 `buildSceneComposition()` 1–4 次；`updateComposition()` 每帧 `culledSubtrees()` 分配 10+ 个 5300 元素临时 vector。
   - 修复：缓存上一帧未经 admit 的 `previousRawNodes_`；若本帧 `SceneNode` 原始标志、绑定与失败入口状态完全一致，直接恢复上一帧已 admit 的 `previousNodes_` 并跳过全部 admit/build；`updateComposition()` 在 `conservativeUnchanged_` 且裁剪阈值未变时跳过 `culledSubtrees()` 与裁剪应用。滚动只移动几百个图层且标志不变时走快路径。
3. 玻璃背板重复采样（`GLASS_BACKDROP` / `bcAvg=22–30`，GPU 14–19ms）
   - 原因：每张玻璃卡是独立 backdrop group，每帧 22–30 次全屏采样。
   - 修复：`makeGlassCard()` 支持 `backdropGroupPrefix`，页面内容卡改用 `makePageGlassCard()` 共享 `mom.page.glass.regular`（Liquid 为 `.liquid`），播放器控件共享 `mom.player.glass.liquid`；仍使用 `uiui::GlassEffect::effectWithStyle(style)` + `VisualEffectView`，材质不降级；弹层/Sheet 不加入页面组，避免跨层采样误差。
4. 日志口径
   - `Perf: SUMMARY` 保留 `SUMMARY win=%.2fs frames=%llu` 前缀，新增 `tickHz`、`anaAvg`；`fps` 改为 `drawn/win`（真实绘制帧率）。
   - 慢帧原因判定：当 `renderCpu >= budget*0.55`、`renderCpu >= gpu*0.90` 且 `analysis >= renderCpu*0.30` 时先报 `SCENE_ANALYSIS`，避免被 `GLASS_BACKDROP` 掩盖；玻璃相关仍保留原枚举。

## 无法播放根因与修复

- 根因：`BuyGuaSource` 详情把「播放视频」做成 `url=""` 的 `DiscoverResource`，由 `DiscoverViewModel.onDetailResource()` 的买瓜分支在线调用 `buyguaVideo()` 解析；但 `MainActivity.openDiscoverResource()` 在调用 `onDetailResource` 之前执行 `val url = resource.url.trim(); if (url.isEmpty()) return`，点击直接静默返回。
- 修复：`openDiscoverResource()` 不再提前拦截空 URL：先处理复制/magnet/ed2k（空地址记日志并返回），再调用 `discoverViewModel.onDetailResource(index)`；未被接管且 URL 为空时写 `资源未打开：地址为空且未被应用内播放器接管`。
- 埋点：`DiscoverViewModel` 在 `onDetailResource`（模块/ID/序号/标签/kind/空 URL）、买瓜/黄果/JAV/通用资源解析开始、`startGenericResolution`（成功候选数/首条 host、结果为空、解析异常、过期丢弃）、`beginGenericCandidates`（起播候选）、`onOneDetailPlay`/`startOnePlayback`（ONE 计划）、`handleOnePlaybackError`（播放器报错、切换备用线路、全部失败）写入 `app.log`，下次日志可直接定位失败阶段。

## 验证边界

- 本机执行：`:app:assembleDebug` 构建通过；`:app:testDebugUnitTest` 全部通过（含新增 `PerformanceRound40Test` 5 条）；静态门禁 BH54 及三大门禁族全量 PASS（见 `GATES.md` / `BUILD_REPORT.md`）。
- **真机未验收**：当前环境无 adb 设备与 `/dev/kvm`，120Hz 实际滚动帧率、液态玻璃分组观感、买瓜/黄果/JAV/ONE 的实际播放起播未在真机复测；需用户安装 0.4.4 同版重建包后上传新的 `render.log` / `app.log` 复核（日志应出现 `播放解析成功`/`播放开始` 或明确失败原因，以及 `anaAvg`/`tickHz`/`fps` 新口径）。
