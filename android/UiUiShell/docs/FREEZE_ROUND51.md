# 第五十一轮：隐藏浮层摘离 + 列表窗口缓存复用/收紧余量（卡死修复）

## 日志定位（用户 2026-12-29 18:46–18:49 真机日志）

- `app.log`：`18:46:13`、`18:47:24`、`18:49:07` 连续三次「应用启动」（18:46/18:47 为上一构建日志尾部），18:48:28 打开 ONE、18:48:43 切黄果、18:49:11 打开 JAV、18:49:22 打开 LTX；`18:49:23` LTX 目录同步成功 14583 条、`18:49:25` 列表 60 条 2034ms、`18:49:43` 详情预取失败 STAR-979；期间未出现崩溃/ANR 记录。
- `render.log`：
  - 18:48:08–18:48:13 快闪页周期性 `SLOW cause=UI_UPDATE_LAYOUT tick≈84–100ms upd≈75–90ms lrh=17 lrc=2 layers=861`，`bd1=LiquidLensRestingMateri/1m/266x154`。
  - 18:49:21 切到发现 JAV/LTX 窗口 `tick=42.77ms upd=17.92ms ren=23.40ms layers=1280/1280/1110/25 lrc=2 lrh=24`；18:49:22–25 空闲仍 `tick≈14ms ren≈13.9ms gpu≈4–18ms`。
  - 18:49:28 打开 LTX 列表后 `SUMMARY win=4.41s frames=162 drawn=29 fps=6.6 tickHz=36.7 tickMax=51.99 renMax=38.34 gpuMax=35.03 top=GLASS_BACKDROP(5)`；`SLOW seq=84 tick=24.80 ren=23.98 gpu=35.03 layers=1688/64/1350/42 bc=19(part=0)/31.57Mpx bd0..2=1232x153/940x185/305x364`（滚动帧 19 个背板捕获 31.57Mpx）；seq=86 `cmp=29.85`。
  - 18:49:36–37 滚动中 `layers=1768/1768/1433/39 lrc=2 lrh=2`、`anaGeo=7.63→12.75`、`bc=21/42.29Mpx`、`gpu=20.79ms`，自适应 120→60Hz 后仍 `slow=3~5`、`fps=6.6~25.3`。

## 根因

1. **关闭态播放器整棵控件子树常驻场景树**：`buildOnePlayerOverlay()` 把 15+ Liquid 玻璃按钮、字幕面板、底部控制条一次性 `owner->addSubview(onePlayerOverlay)`，关闭时仅 `setHidden(true)`；IPR `SceneSnapshot` 仍把 hidden 子树计入 `layers`（发现落地页基线 1280 层的一部分），导致任何一次卡片挂载（`lrh=1~24`）都触发全树重建（`lrc=2`、`upd≈18ms`、`anaGeo≈7–13ms`）。发现页其他浮层（LTX 菜单/筛选菜单/ONE 账号面板/ONE 弹层/LTX 账号面板）同样 `setHidden(true)` 但保留在 owner。
2. **列表窗口化滚动反复销毁重建卡片**：`syncCardWindow()` 在视口上下 0.35 屏内挂载，超出即 `clearChildren(host)` 销毁子树；每次卡片进/出视口都会产生 Hierarchy 事件 → `SceneSnapshot` 全量重建（日志 `lrc=2 lrh=1/2`），同时每次进入视口重新 new 玻璃卡并触发封面/文字重建。
3. **窗口预挂载余量过大**：0.35 屏余量让 1469pt 视口一次挂载约 17 张卡（含视口外半屏），LTX 每一帧滚动帧 `bc=19~21`、`allocated≈31.57~42.29Mpx`、GPU 20–35ms；约一半背板捕获来自尚未可见的视口外卡片。
4. **窗口变化额外排队整页 layout**：`syncCardWindow()` 结束调用 `owner->setNeedsLayout()`，每次窗口变化再触发一次 `UI_UPDATE_LAYOUT`（日志 `cause=UI_UPDATE_LAYOUT upd=17.92ms` 与重建叠加）。

## 修复（`DiscoverSubscriptionPages.cpp`）

- 新增 `showOverlay(overlay, topmost)` / `hideOverlay(overlay)`：关闭态直接 `setHidden(true)` + `removeFromSuperview()` 从场景树摘离；显示时按需 `addSubview`（player 始终最上层，其余浮层插在 player 之下）；`build()` 不再把 `onePlayerOverlay`/`ltxMenuOverlay`/`filterMenuOverlay`/`onePanelOverlay`/`ltxAccountOverlay`/`oneSheetOverlay` 常驻挂到 owner。
- `syncOnePlayerOverlay()`：关闭分支把 `onePlayerOverlay` 从 owner 摘离；打开分支 `showOverlay(onePlayerOverlay, true)` 挂回最上层；保留打开时 `scroll->removeFromSuperview()`、关闭时 `owner->insertSubview(scroll, 0)`。
- 各浮层开关（筛选菜单/ONE 账号面板/ONE 弹层/LTX 账号浮层/LTX 菜单）统一走 `showOverlay`/`hideOverlay`。
- `CardWindowSlot` 增加 `card` 缓存与 `cacheStamp`：`mountCardSlot` 优先复用 `slot.card`，`unmountCardSlot` 只 `card->removeFromSuperview()` 保留子树，并以 `kMaxCachedCards = 16` 上限按最久未用回收；`rebuildContent()` 重置缓存计数。
- 窗口余量 `viewport * 0.35` → `viewport * 0.10`；删除 `owner->setNeedsLayout()`，卡片直接按已有 host frame 挂载，不再排队额外整页 layout。
- 不修改 `GlassEffectStyle::Liquid` 入口和 `makeGlassCard/makePageGlassCard` 材质；未恢复动态背景；未修改 HUB/BOX 与 MOM-Cloud 业务逻辑。

## 验证

- 静态：BH64 正反夹具、`PerformanceRound51Test` 3 条、全量单测、`assembleDebug assembleRelease`、三大门禁族（含构建告警零告警、APK 静态形态）——结果见 `docs/BUILD_REPORT.md` 与 `../gate_round51_full.log`。
- 未做真机 A/B：真机上隐藏浮层摘离后的实际 `layers/lrc/lrh` 下降幅度、LTX 滚动 `bc/Mpx/gpu` 降幅、帧率与手感、播放器开关/浮层开关交互、卡片缓存切换显示正确性、快闪页周期 17 层事件是否仍存在，均为**真机未验收**。
