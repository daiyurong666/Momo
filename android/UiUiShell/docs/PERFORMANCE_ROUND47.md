# 第四十七轮：P2-8 / P2-9 / P2-10 整文件重写修复卡顿掉帧

版本：`MOM-Android 0.4.4（build 8）`（用户未要求滚动版本，versionName / versionCode 保持不变）
边界：本文件记录静态检查、JVM 单测、构建与门禁结果；**真机流畅度未验收**（当前环境无真机 / adb 设备）。

## 修复内容

| 编号 | 问题 | 本轮修复 |
| --- | --- | --- |
| P2-8 | `DiagnosticsLogger.log()` 在调用线程（含主线程/网络回调）直接 `appendText` 同步写 `app.log`，高频日志导致主线程磁盘 I/O 顿挫 | `DiagnosticsLogger.kt` 整文件重写：新增 `internal class AsyncLogQueue(capacity = 512)`（`ArrayBlockingQueue<Item>` + 后台 daemon 单线程 `mom-diagnostics-log`），`log()` 只格式化并 `queue.offer` 入队，满队列丢弃并 `dropped` 计数；写线程最多 64 行一批用 `FileOutputStream(...).buffered()` 追加；`flush(timeoutMs)` 通过 `Item.Barrier(CountDownLatch)` 屏障等待此前日志落盘；`exportArchive` 与崩溃处理器先 `flushPending()` 再读/写文件，避免丢日志 |
| P2-9 | 发现页首屏在主线程读/解析 512KB 快照缓存；进入模块同步读分类/黄果 SharedPreferences；`init` 主线程读 115/PikPak 会话、黄果偏好并拷贝品牌 PNG | `DiscoverViewModel.kt` 整文件重写相关链路：`init` 启动兜底读取全部下沉 `Dispatchers.IO`（`BootstrapState`）；`onModuleClicked` 进入模块先作废旧请求 `feedGeneration += 1`，分类/黄果线路/探针读取放 IO（`LocalModuleSettings`），回来后校验模块再刷新并 `loadFeed`；`loadFeed` 保持非 suspend 签名，首屏缓存条件命中时用 `withContext(Dispatchers.IO) { readCachedFeed(cacheKey) }` 读取并经 LRU 6 内存快照缓存复用，token 校验后应用过期快照并继续网络；网络请求抽到 `fetchFeed`，成功后 IO 写盘并 `rememberCachedFeed` |
| P2-10 | 设置页 `applyState` 任意状态变化无条件 `rebuild(true)` 重建整页液态玻璃树；快闪页任意状态变化都遍历全部 cell `setPrivacy` 并刷新 Chrome/占位/识图 | `SettingsPageView.cpp`：新增 `changedKeys` 差异键与 `mainKeys`/`mainInlineKeys`/`sheetKeys` 集合；`RowView` 增加 `setSubtitleText`/`setValueText`/`setSwitchOn`；主页面用弱引用跟踪媒体任务、文件源、播放、凭证、隐私、缓存、流量、备份、更新、诊断等行与页脚，`updateMainInline()` 原地更新文字/开关；仅 `theme`/`flipSource` 变化或原地更新失败时 `rebuild(true)`；主页面无关字段变化直接返回；Sheet 打开时仅当前 Sheet 相关键变化才 `rebuildSheet(true, savedOffset)`，关闭 Sheet 时若 `mainStale` 再一次性刷新主页面；`FlashPageView.cpp` 记录 `privacyChanged`/`chromeChanged`/`placeholderChanged`/`itemsChanged`，只同步受影响节点 |

## 未改变 / 已知边界

- UiUi 原生液态玻璃未降级，动态背景保持删除；未恢复 `GlassSurfaceView`/`makeContentCard`。
- 设置页二级/三级页面变化仍走整页重建；本轮聚焦主设置页高频回流与 Sheet 局部更新。
- BH48 旧契约随 P2-8 同步更新：诊断日志由「必须同步写」改为「有界异步队列 + 导出/崩溃屏障 flush」，仍禁止无界队列与主线程同步 `appendText`。
- **真机未验收**：真机帧率、掉帧率、滑动跟手度、日志队列实际磁盘延迟与设置页/快闪页交互观感需真机与 `render.log` 复测确认。本轮仅完成静态检查、JVM 单测、构建与 BH60 门禁。

## 门禁与夹具

- 新增 `PerformanceRound47Test` 2 条：有界队列顺序/flush 屏障、满队列非阻塞丢弃计数。
- BH48 更新日志与设置页契约；新增 BH60 `jank_round47_p2_fix` 覆盖 P2-8/P2-9/P2-10 与快闪条件同步；正反夹具见 `tools/gates/run_gates.py`。
