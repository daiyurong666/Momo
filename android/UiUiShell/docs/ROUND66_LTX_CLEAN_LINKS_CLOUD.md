# 第六十六轮：LTX 专区顶部卡片清理、买瓜正文链接可点击、MOM-Cloud 与 UiUi zoom 核查

## 1. LTX专区删除顶部两张卡片

按截图红框要求，`DiscoverSubscriptionPages.cpp` 的 `rebuildLtxModule` 移除：

- `notice` 提示卡（“LTX 详情资源需先完成过门”等过门提示）；
- `buildGateCard(usable)` 过门会话卡（“LTX 过门会话 / 过门失败，可点按重试”）。

过门能力未删除：LTX 右上「…」菜单仍保留「过门」入口，错误态仍保留「手动过门」按钮；`addDiscoverModuleNotices` 未在 LTX 模块调用。

## 2. 51吃瓜/买瓜正文源站链接可点击

问题根因：`BuyGuaSource.parseBlocks` 只收集段落内纯文本，原站 `<a href="…" class="btn btn-primary">` 被 `HtmlText.plain` 压平成不可点击文字。

修复：

- `DiscoverContentBlock` 新增 `val url: String = ""`（默认值保持旧调用方兼容）；
- `BuyGuaSource` 在段落内识别 `<a href>`，相对地址用 `HtmlText.absolute(home, …)` 补全，`</a>` 时产出 `kind="link"` 正文块；广告锚点（非段落 / 忽略 class）与 `javascript:` 等非 http(s) 锚点不生成链接；仅包图片的锚点仍走图片块；
- `DiscoverViewModel` 输出 `detailBlock.N.url`，新增 `wireUrl` 保留查询串 `=` 并把 `|` 转义为 `%7C`；
- `DiscoverSubscriptionPages.cpp` 解析 `BlockEntry.url`，以系统蓝 `Color::systemBlue()` 渲染 `link` 块，点按发送 `openLink|<url>`；
- `MainActivity` 处理 `openLink|` 并复用 `openExternalUrl`（仅 http/https，系统 `ACTION_VIEW` 直接跳转）；
- `DiscoverDetailCache` 补齐正文块（含 `url`）、标签与日期的磁盘读写，避免二开/重进缓存后链接丢失。

举一反三核查：订阅列表来源 URL 行与 BOX 来源“打开”原本已走 `openSourceUrl`/`sourceOpen` 外跳；ONLY/LTX/JAV 详情资源行均已有独立打开逻辑；本轮未发现其他把 HTML `<a>` 压平成不可点击文本的解析器（`HtmlText.plain` 仅用于标题/标签/非链接字段）。

分类精简：`BuyGuaSource.categories()` 只保留「最新（home）」「每日大赛（mrds）」「热门大瓜（rdsj）」三项，删除「成人视频（ysyl）」「网红黑料（whhl）」「明星爆料（whmx）」「海外吃瓜（hwcg）」；`DiscoverRound66Test` 新增分类断言（4 条）。

## 3. MOM-Cloud 版本核查

- 引用会话「小码酱·工作契约」的项目 `/home/user/Doubao/chats/38460364028546050/MOM-Cloud` 本地 `backend/package.json` 版本为 **0.12.3**；
- 线上 `https://huzhongsha.ccwu.cc/api/health` 返回 **0.12.3**，`/api/ltx/highlights` 正常返回条目，说明线上 Cloud 已是该会话最新版；
- 本项目 Android 端 `MOMCloudClient` 默认开启 Cloud，使用稳定的 `/api/jav/*`、`/api/ltx/items`、`/api/ltx/items/{code}`、`/api/fetch` 基础端点；0.12.3 新增的 `/api/ltx/highlights` 高分推荐与 `fast=1/link_pending` 尚未在客户端 UI 使用（不影响当前 Cloud 为最新版，仅属客户端未接入最新增值能力，留待后续按需补齐）。

## 4. UiUi 是否支持 iOS zoom 返回

结论：**UiUi 框架没有内置 iOS 式 zoom / shared-element（Hero）返回转场**。现有能力：

- `NavigationController` 内置 push/pop 视差转场与屏幕边缘/内容区交互返回（`ScreenEdgePanGestureRecognizer`、`interactivePopGestureRecognizer`）；
- 可通过 `NavigationControllerDelegate.animationController` 返回自定义 `AnimatedTransitioning`，配合 `PercentDrivenInteractiveTransition` 与 `TransitionContext` 自定义交互进度，技术上限能自写 zoom；
- 本项目发现页当前用单页 `stage` 切换（非 `NavigationController`），返回为即时重建列表，未接入 zoom 动画。若需 iOS zoom 返回，需在宿主层新增共享元素转场实现。

## 5. 小米 15 花屏诊断与修复（代码问题，非骁龙 8 至尊版芯片不适配）

现象：小米15（Snapdragon 8 Elite / Adreno）设置页液态玻璃卡片与分段控件出现硬边矩形、圆角黑洞、内容错位残影，截图见本轮附件；`render.log` 仅有 Perf/SLOW 统计、无 Vulkan validation error；`app(4).log` 记录当时安装的是旧同版本构建 `a6a90d4f06931192`，且 13:07 更新下载因三镜像返回 22094403 字节 ≠ 清单 22127451 字节失败（round65 已修正 Release 资产为 22127451 / SHA-256 `9456b4aa…`）。

根因：`UiUi/External/IPR/Source/Platform/Vulkan/RenderOutput.cpp` 的 `WindowOutput::recreateSwapchain()` 给 Android Swapchain 图像申请了 `VK_IMAGE_USAGE_SAMPLED_BIT`，同时 `FrameBuild.cpp` 只有 `!backend.isSampleable(drawable)` 时才把玻璃背板/圆角遮罩帧改为离屏 `frameTarget()`。因此开启液态玻璃的页面当时直接在 swapchain 图像上渲染并采样/拷贝该图像作为背板，在 Adreno 上会读到黑色或旧 tile，表现为玻璃黑角、块状错乱与残影；不是 CPU 型号不兼容，也无需为骁龙 8 Elite 单独写芯片分支。

修复：

- `WindowOutput::recreateSwapchain()` 不再为 Swapchain 图像申请 `VK_IMAGE_USAGE_SAMPLED_BIT`（仅保留 COLOR_ATTACHMENT / INPUT_ATTACHMENT / TRANSFER_SRC / TRANSFER_DST 能力检测后的用途），`isSampleable(drawable)` 恒为 false；
- 现有 `FrameBuild` 自动把所有含玻璃背板（`containsBackdrop`）或圆角遮罩读帧目标（`cornerMasksReadFrameTarget_`）的帧画到离屏 `frameTarget()`，随后 `LayerRenderer` 通过 `BlitStep::copy(built.target, …, drawable_, …)` 整帧拷贝到 Swapchain，不再采样 Swapchain 图像；
- `UiUiShell/uiui-overlay/External/IPR/Source/Platform/Vulkan/RenderOutput.cpp` 与 UiUi 逐字节同步；新增 BH81 门禁（禁止 Swapchain 申请 SAMPLED、要求离屏回退与整帧拷贝、overlay 同步、文档登记）与正反夹具。

## 6. 验证性质

- 静态检查 + JVM 单测 + 三大门禁 + Release 构建；**真机未验收**（LTX 顶部卡片实际消失、买瓜链接点击外跳、深浅模式下链接蓝色可读性、小米 15 花屏修复后的实际显示均需真机复核）。
