# 第八十四轮：JAV 四源可见选择与发现/订阅端到端接线审查

## 范围与版本

- 实际修改对象：`UiUiShell` Android 工程；iOS 对照为 `ios_ref_013/src/Sources/MOMJav`、`MOMHub`、`MOMBox`。
- 版本保持 `0.4.4 / build 8`，用户未要求「滚动版本」。
- 不关闭或降级液态玻璃、弹簧、卡片 zoom、左缘交互返回，不用静态材质换性能。
- 新增门禁：**BH100**。本文中的“通过”只指源码装配、JVM 夹具、宿主原生回归或构建；真机未验收、模拟器未验收。

## 已确认并修复的问题

| 问题 / 根因 | 修复 | 当前证据 |
| --- | --- | --- |
| JAV「线路」按钮只弹提示，没有逐源状态或选择行为 | `DiscoverViewModel` 并行解析 JavPlayPro、123AV、JavDay、Jable；原生 Sheet 显示准备中、可用、失败原因、线路数和清晰度 | Kotlin/C++ 编译；BH100 装配契约 |
| 云端 `parseCloudPlayback` 只保留第一条播放结果，且可能混入其他源 | 按 `source_id` 过滤，保留全部 streams、顺序、去重质量及每条线路 headers，单源最多 16 条 | `JavSourceSelectionAndParsingTest` 多源/多线路用例 |
| 自动选源“谁先成功用谁”，低优先级源可能提前顶替 | `automaticSource` 实现 iOS 的 Pro → 123AV → JavDay → Jable 优先级与高优先级等待规则 | 四组优先级行为用例 |
| 手动选源会被后台自动结果覆盖的风险 | `javManuallySelected` / `javDidSelectSource` 锁定；主播放按钮只使用当前源的缓存或重新解析该源 | BH100 装配契约 |
| 清晰度解析结果未进入 UI | 可用线路立即显示；未知质量后台 `JavQualityProbe` 回填，“自动”不作为可见清晰度 | 解析器单测 + 原生质量行契约 |
| 关闭 MOM-Cloud 后只有 JavPlayPro 本机源 | 新增 `JavLocalSources`：123AV 搜索/episodes/stream/master，JavDay 搜索与正片提取，Jable 搜索与 HLS/MP4 提取；统一走 `DomainHttp` 过门能力 | 12 条 JAV 行为回归 |
| 123AV 转义 JSON 的播放器闭括号匹配不完整，episodes 为空 | 修正 `player(JSON.parse('…'))` 双闭括号识别，并保留修复前失败的回归 | 同一用例先失败后通过 |
| Jable 搜索可能借用相邻卡片番号误选推荐位 | 按 `video-img-box` 卡片切段，再做精确/包含匹配 | 相邻卡片边界回归 |
| JAV 详情没有 iOS 的独立 115 / PikPak 入口 | JAV 与 LTX 共用真实云播按钮、进度、账号与播放器；二者仍不进入四源 `primarySources` | BH100 独立入口契约 |
| JAV 云播账号按钮显示后弹层仍被 LTX 条件隐藏 | 原生账号 Sheet 可见条件扩展为 LTX / JAV | BH100 装配契约 |
| JAV 云端解析成功后结果被完成回调的 LTX 专属 guard 丢弃 | 完成回调按详情 ID 和 LTX / JAV 双模块归属接收 | BH100 装配契约 |
| 宿主关闭线路 Sheet 时过早清理类型，面板可能留在屏幕上 | 保留 `javSources` 类型至 `shouldShow=false` 的下滑关闭分支执行 | BH100 生命周期契约 |
| 四源质量探测可能瞬时发出过多媒体请求 | 每 ViewModel 以 `Semaphore(4)` 限制后台质量探测并发；起播不等待未知质量探测 | Kotlin 编译 + BH100 |
| ONE 长按忽略设置页倍速，始终硬编码 2x，关闭时仍伪报“2x 播放中” | 保留已有 `onePlayerLongPress|1/0` 宿主路由与原倍速恢复状态机，新增设置页 0/1.5/2/3 倍配置消费；关闭时明确提示 | BH100 + 长按事件/设置回归 |
| 逐源状态刷新可能触发整个详情页重建 | JAV 源状态纳入 volatile 签名，仅重建 Sheet 内容 | BH100 局部刷新契约 |

## iOS JAV 对照矩阵

| 行为 | Android 当前装配 | 证据等级 |
| --- | --- | --- |
| 四源顺序与独立源说明 | `JavPlaybackSource.primarySources` | confirmed：源码与单测 |
| 进入详情并行准备四源 | `startJavSources` + 每源独立 async | confirmed：源码装配 |
| 准备中 / 可用 / 不可用原因 | `JavSourceUiState` → `JavSourceEntry` → Sheet 行 | confirmed：源码装配；设备视觉待测 |
| 去重且保序的清晰度 | `variants.map(quality).distinct()` | confirmed：源码装配；实际媒体待测 |
| 自动源优先级与等待 | `automaticSource` | confirmed：纯 Kotlin 行为用例 |
| 手动选择不被后台覆盖 | `javManuallySelected` + 自动选择 guard | confirmed：源码契约 |
| 同源播放，不跨源兜底 | `javPlaybacks[selectedSource] ?: repository.javPlayback(code, selectedSource)` | confirmed：源码契约 |
| 单线路播放 | 通用 `startGenericResolution` 已具备单资源模式；四源主入口使用所选源 candidates | confirmed：现有装配；设备交互待测 |
| 82% 液态玻璃 Sheet、下滑关闭、可用行才能点按 | `rebuildOneSheet` JAV 分支 + `SpringSheetDrag` | confirmed：原生编译与契约；手感待真机 |
| 115 / PikPak 独立入口 | 共用 `onLtxCloudPlay`，不参与 `primarySources` | confirmed：源码接线；真实账号播放待真机 |

## 发现 / 订阅差分扫描

- 对 `DiscoverSubscriptionPages.cpp` 的原生事件做全量词法枚举，共 **95 个事件键/前缀**；`ProjectAuditRound84Test` 要求每项在 `MainActivity`、`DiscoverViewModel` 或 `SubscriptionViewModel` 有明确处理，不允许只依赖通用转发。
- 订阅封面：`BoxImageSupport` 保留 `webox:image:`、headers、fallbacks 与 AES-CBC；播放：`BoxLoopbackGateway.register` 保留主/子清单、`#EXT-X-KEY`、`#EXT-X-MAP`、分片、Range/206 和最终重定向基准。
- 现有 `BoxLoopbackGatewayTest`、`BoxCryptoTest`、`HubPlaybackParityTest`、`HubRuntimeParserTest` 纳入最终全量 JVM 重跑；本轮没有仅凭这些类名宣称播放已成功。
- 颜色与布局：本轮新增 JAV 行使用 `label` / `secondaryLabel` / `systemGreen` / `systemOrange` / `systemRed` 等动态语义色，未引入固定浅色文字；其他模块未发现有证据支持的未接事件，因此未进行无依据的样式改写。
- 端到端边界：真实 Hub/BOX 脚本种类、线上源站变化、账号 Cookie、系统解码器与 Vulkan 驱动不可能由静态词法扫描全部覆盖。故“源码路径已核验”不等于“所有真实订阅包与所有设备完全等价”。

## 验证与未闭合边界

- 首轮 Kotlin + C++/CMake 编译：`BUILD SUCCESSFUL`，日志未见编译告警。
- JAV 聚焦回归：`JavSourceSelectionAndParsingTest` **12 条通过**；其中 123AV 转义 JSON 用例修复前真实失败。
- 全量 JVM：**96 个测试类、489 条用例，0 失败、0 错误、7 跳过**；旧 `PerformanceRound50` 已迁移为显式四源顺序、来源 ID 完成结果与 iOS 优先级等待契约，Cloud/LTX/本机回退断言保留。
- 宿主原生回归：从当前 UiUi 源码重新构建后，图片缓存所有权/回收、按压与 reduced-motion、zoom 圆角/交互、Round81 弹簧动画四组全部通过。
- BH100 自检：当前源码正例放行，全空反例被拦截，完整 `run_gates.py --selftest` 为 `ALL PASS`。
- 最终 Debug/Release 同版本构建成功；Release 签名与 16KB 对齐通过，正式三族门禁 **115/115 ALL PASS**。产物哈希见最终 `BUILD_REPORT.md`、校验和文件与发布日志。
- **真机未验收、模拟器未验收**：四源实际站点成功率、真实清晰度、面板像素/字体/颜色、弹簧下滑手感、115/PikPak 真实账号、Hub/BOX 真实脚本、播放首帧与低端设备 FPS 均需设备验证。
- 当前没有同设备、同场景、同版本的 A/B FPS 或 GPU 时间戳，不宣称低端机保证流畅，也不编造提升百分比。
- 因此本轮可以声明已消除上述已证实代码断链，但不能把静态检查和 JVM 结果写成所有设备、所有线上资源“完全等价”的终局证明。
