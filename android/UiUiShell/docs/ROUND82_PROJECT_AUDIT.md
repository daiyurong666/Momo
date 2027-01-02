# 第八十二轮：全项目架构审查与缺陷修复（BH98）

## 范围与证据等级

- 快照：`UiUiShell` + vendored `UiUi` + `uiui-overlay`，工作目录不是 Git worktree，因此以本轮实际文件、修复前后测试 XML 和构建日志作为版本基线。
- 版本：`0.4.4 / versionCode 8`；用户未要求“滚动版本”，保持同版本重建。
- 纳入：Kotlin/Java 状态与数据层、JNI/宿主、C++ 页面与 UiUi 动画/交互、测试、门禁、构建和发布配置。
- 对照但不修改：`mom_src/`、`ios_ref_013/`、`Hentai-Park/` 等参考工程；`dist/` 只接收重新生成的最终产物。
- 当前证据可证明源码行为、宿主机并发行为和构建结果；没有真机或模拟器，不能证明设备上的网络成功率、触感、像素、FPS 或 GPU 耗时。

## 证据矩阵

| named stage | literal locator | observed branch/callee | claim scope | status |
| --- | --- | --- | --- | --- |
| 状态层到原生 UI | `UiUiShell/app/src/main/java/com/hzs/mo/MainActivity.kt` → `ui/host/UiUiShellHost.kt` → `app/src/main/cpp/UiUiShell.cpp` | StateFlow 序列化后经 JNI `applyState` 分发到根控制器 | 当前源码装配与条件可达，不等于设备已执行 | confirmed |
| 页面动画与卡死防线 | `UiUi/Source/Animation/ViewAnimation/Internal/ViewAnimationState.h`；`UiUi/Source/Views/View/View.cpp`；`UiUiShell/app/src/main/cpp/momui/PageTransition.h` | 属性级取消、Transform 复位、Spring 替换取消和退出页完成守卫 | 第八十一轮已有行为回归覆盖的路径 | confirmed |
| JAV 首页刷新 | `UiUiShell/app/src/main/java/com/hzs/mo/ui/discover/DiscoverViewModel.kt:loadJavHome:630` | `onRefresh` 置 `refreshing=true`，成功/失败原先均只清除 `javHomeLoading` | 修复前刷新状态会滞留；设备观感未知 | confirmed |
| 单例归档回调生命周期 | `DiscoverViewModel.kt:onCleared:3671` → `DiscoverRepository.setOneArchiveUpdatedListener` | 初始化注册 lambda 捕获 ViewModel；旧 `onCleared` 未置空 | 单例可长期持有已销毁 ViewModel；静态生命周期结论 | confirmed |
| 封面并发落盘 | `UiUiShell/app/src/main/java/com/hzs/mo/data/discover/CoverCache.kt:download:113` | 两个预取任务写同一个 `target.name + ".tmp"`，再删除/重命名目标 | 修复前本机 HTTP 夹具实测 `[1,0]`，其中一次成功被吞 | confirmed |
| 非续传快照提交 | `UiUiShell/app/src/main/java/com/hzs/mo/data/AtomicCacheWriter.kt:write:30` → `moveReplacing:50` | 每次独立临时文件，完整关闭后 `ATOMIC_MOVE + REPLACE_EXISTING`；不支持时同目录替换移动 | 覆盖接入该函数的缓存/快照；不覆盖分片续传与外部网络语义 | confirmed |
| 原生确定性边界 | `UiUi/External/IPR/Source/Core/Rendering/LayerGeometry.cpp:rectForBounds:115` | 三个合法枚举结果不变；非法/损坏枚举回退空边界 | 宿主编译与静态契约；不是设备渲染故障证明 | confirmed |
| 宿主标准类型可移植性 | `UiUi/Source/Colors/Internal/SystemColors.cpp:6`、`:413` | 显式 `<cstddef>` + `std::size_t`；颜色表和索引语义不变 | 修复前 GCC 编译失败，修复后原生测试目标生成并运行 | confirmed |
| 真机运行 | 无设备边界 | 未执行 | 真实触摸恢复、线上模块加载、动画观感与低端机帧率 | unknown |

## 已确认缺陷与修复

### 1. JAV 首页下拉刷新状态没有收尾

`onRefresh` 在 JAV 首页设置 `refreshing=true` 后进入 `loadJavHome(force=true)`。旧成功和失败分支只更新 `javHomeLoading`，导致刷新状态与首页加载状态不一致。现成功与失败两条路径都显式写入 `refreshing=false`；取消/切页仍由原 generation 与新请求所有权机制处理，不用延时或强制重置掩盖竞态。

### 2. 单例 OneSource 持有已销毁 ViewModel

`DiscoverViewModel.init` 通过 `DiscoverRepository` 向单例 `OneSource` 注册归档更新回调，lambda 捕获 ViewModel。旧 `onCleared` 释放播放器与任务，却未解除该回调。现销毁第一步即 `repository.setOneArchiveUpdatedListener(null)`，再取消任务和释放播放资源，避免销毁过程中继续收到归档回调。

### 3. 多模块非续传文件共用固定 `.tmp`，并发提交会混写或丢成功

旧实现先写固定临时文件，再删除目标并重命名；两个调用可同时打开同一路径，其中一个完成重命名后，另一个找不到自己的临时文件，或直接覆盖目标。除了封面，详情、列表、订阅索引、BOX 合集、LTX 目录和快闪快照也复用了这一模式。

统一新增 `AtomicCacheWriter`：

1. 在目标同目录通过 `Files.createTempFile` 取得独立临时文件；
2. 写入与关闭全部成功后才提交；
3. 优先 `ATOMIC_MOVE + REPLACE_EXISTING`，文件系统明确不支持原子移动时退化为同目录替换移动；
4. 失败只清理本次临时文件，不先删除旧目标；
5. `.part` 等断点续传文件保持独立生命周期，没有混入本修复。

已接入 `CoverCache`、`DiscoverDetailCache`、`DiscoverFeedCache`、`SubscriptionStore`、`FlashRepositoryImpl`、`FlashSearchRepositoryImpl`、`BoxCollectionInstaller`、`BoxMediaSupport`、`LtxSource`、`LtxExportManager`。

### 4. 原生宿主编译的可移植性缺口

宿主机 GCC 编译实际报告 `LayerGeometry.cpp:rectForBounds` 的 `control reaches end of non-void function`。三个已声明枚举均有返回，因此这不是已证实的设备渲染故障；但非法或损坏的枚举值会落入未定义行为。现保留三个合法分支原结果，在 switch 后增加 `nullRect` 防御返回。

同一原生构建随后在 `SystemColors.cpp` 真实失败：`size_t` 未声明，编译器指出缺少 `<cstddef>`，导致第八十一轮动画测试二进制未能生成。现显式包含 `<cstddef>` 并使用 `std::size_t`，不改变颜色表或索引语义。

两个文件均逐字节同步 `uiui-overlay`。合法输入行为不变；宿主机重编译已完成，未再出现 `LayerGeometry` 告警或 `SystemColors` 类型错误，`UiUiRound81AnimationTests` 实际输出 `UiUi Round81 animation regression tests passed`，六组既有动画行为仍通过。该结果只证明宿主机原生行为，不外推为设备 GPU 或触摸验收。

## 责任闭合卡（仅对本轮跨模块效果主张）

| 对象/范围 | 触发者 | 当前装配/选择/开关 | 实际执行者 | 成功副作用与观察点 | 失败是否返回且被检查 | 重试/重放来源 | 不能覆盖的对象 | status |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 接入清单内的非续传缓存/快照 | 各现有 `save` / `download` / `writeDisk` 调用 | 各文件直接调用 `AtomicCacheWriter.write*`；无运行时开关 | `AtomicCacheWriter.write:30` 与 `moveReplacing:50` | 目标文件在一次完整写入后被替换；JVM 并发读取只观察完整版本 | IO/写入异常按原调用方既有策略返回 false、捕获或抛出；未新增统一重试 | 仍由原页面刷新、预取或用户操作决定 | 续传分片、网络请求、外部存储持久化保证、未接入的第三方文件 | conditional |
| 归档更新回调解绑 | Android 调用 `DiscoverViewModel.onCleared` | 无开关；销毁路径固定执行 | `DiscoverViewModel.onCleared:3671` → `DiscoverRepository.setOneArchiveUpdatedListener` | 单例回调引用置空 | 无返回值；源码只证明引用清理，不证明设备销毁时序 | 新 ViewModel 初始化时重新注册 | 其他 ViewModel、Activity 监听器和系统进程回收 | conditional |
| JAV 首页刷新状态 | 用户刷新触发 `onRefresh` | JAV + home 分类选择 `loadJavHome(force=true)` | 成功/失败状态写回 | `refreshing=false` 与 `javHomeLoading=false` 同时提交 | 网络失败保留错误文案并结束刷新；取消由 generation/新请求处理 | 用户再次刷新或重新进入 | 上游是否能返回有效数据、原生刷新控件的设备像素 | conditional |

## 修复前后验证

- 修复前 `ProjectAuditRound82Test`：**5/5 失败、0 错误**；并发封面实测 `expected [1,1], actual [1,0]`，JAV 成功分支、回调解绑、原子提交与文档登记均能区分旧实现。
- 修复后聚焦验证：并发封面、JAV 成功/失败、回调解绑、统一提交路径均通过；`AtomicCacheWriterTest` 3 条通过：
  - 两个写入者同时打开不同临时文件；
  - 多写入者压力下读取者只观察到完整版本；
  - 写入异常保留旧目标且清理临时文件。
- 新增 **BH98** 和正反夹具；`ProjectAuditRound82Test` 6 条、`AtomicCacheWriterTest` 3 条已登记进必需测试清单。项目审查测试覆盖封面竞争、JAV 双分支、回调解绑、原子提交装配、原生确定性边界与 `std::size_t` 可移植性及 overlay 镜像、文档登记。
- 最终结果：全量 JVM **89 类 / 453 条，0 失败、0 错误、7 跳过**；Debug/Release **BUILD SUCCESSFUL**；Release 签名、16KB 对齐与单 ABI 通过；正式三大门禁 **113 项 ALL PASS**，BH98 已登记。详细哈希、日志定位与构建标识见 `BUILD_REPORT.md`。

## 未覆盖与最小设备验证

- 真机/模拟器未运行：JAV 下拉刷新控件实际停止动画、ViewModel 销毁后的内存占用、线上封面与订阅缓存恢复均需设备复核。
- 本轮不宣称“所有潜在问题已消除”；静态扫描未命中的模块不等于运行时正确。
- 最小验证：JAV 首页分别成功/失败刷新；快速退出发现页并重建；并行加载相同封面后检查图片与回调；飞行模式下用已有缓存进入页面；同时观察 `app.log` / `render.log`。
- **真机未验收**，不编造低端机 FPS、GPU 耗时或线上加载成功率。
