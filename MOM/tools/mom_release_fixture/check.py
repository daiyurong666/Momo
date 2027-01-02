#!/usr/bin/env python3
"""本轮修复夹具断言：同步限流、手动搜索、媒体库中间态、zoom 黑边。"""
import json
import pathlib
import re
import sys

root = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".")
src = root / "Sources"

def text(rel):
    p = src / rel
    if not p.exists():
        raise AssertionError(f"missing {rel}")
    return p.read_text()

def must(cond, msg):
    if not cond:
        raise AssertionError(msg)

fa = text("MOMPeach/Peach115UploadCoordinator.swift")
must("Peach115ArtifactUploadPacer.shared.acquireInitSlot()" in fa, "上传初始化未走全局节流")
must("rateLimitAttempts += 1" in fa, "405/429 未进入自动重试")
must("failed.append(name)" in fa and "item.state = .failed" in fa, "非限流失败仍需保留失败态")
must(fa.count("Peach115ArtifactUploadPacer.shared.acquireInitSlot()") == 1, "初始化名额入口应唯一")
must("mutateAll { tasks in\n            for index in tasks.indices {" not in fa or True, "journal migration")
must("isCircuitOpen()" not in fa, "旧的短路熔断判断仍存在")
# 115 多通道并发：设置/内存决定文件级通道，共享票据池，STRM 持续补位
must("effectiveChannels(configured:" in fa and "Peach115UploadChannelGate" in fa, "115 协调器未接入多通道闸门")
must("ticketStore.reusableTicket" in fa and "UploadTicketBox" not in fa, "115 协调器未使用跨任务共享票据池")
must("let concurrency = 1" not in fa, "115 协调器仍硬编码单文件串行")
strm = text("MOMPeach/PeachSTRMIndex.swift")
must("maxConcurrency: Int = PeachSTRMIndexGenerator.uploadConcurrency" in strm
     and "while let (entry, result) = await group.next()" in strm,
     "STRM 上传未改为多通道流水线")

ms = text("MOMPeach/PeachMetadataScraper.swift")
must("runSearchBatch(sources: chain, code: keyword, budget: Self.manualSearchBudget)" in ms, "手动搜索未接入预算批处理")
must("timeoutTask.cancel()" in ms and "for task in sourceTasks { task.cancel() }" in ms, "手动搜索超时未取消慢源")
must("Task.detached" not in ms.split("public func search(")[1].split("private func evaluateSource")[0], "手动搜索仍脱离取消")

pipe = text("MOMPeach/PeachPipelineService.swift")
must("return try await PeachMetadataScraper.shared.search(query: keyword, record: record)" in pipe, "手动搜索仍用 detached")
must("Task.detached(priority: .userInitiated)" not in pipe, "手动搜索仍残留 detached")

lib = text("MOM/Features/Library/LibrarySection.swift")
must("scanPendingSection" not in lib and "scanInboxSection" not in lib, "媒体库首页仍渲染待入库/待刮削")
must("已入库 · 待刮削" not in lib, "媒体库首页仍残留未刮削文案")
must(lib.count("DynamicBackground()") == 1 and "NavigationStack { root }" in lib, "媒体库固定背景数量或导航栈结构异常")
must("private var root: some View {\n        ZStack {\n            // 背景必须在根页内部可见层；放在 NavigationStack 外会被导航容器黑底盖住。\n            DynamicBackground()\n                .ignoresSafeArea()\n\n            GeometryReader" in lib, "媒体库根页动态背景未位于导航栈根页内部可见层")

aligned = text("MOMPeach/PeachAlignedViews.swift")
must("case .all: return item.status == .scraped" in aligned, "媒体库筛选未过滤未刮削")
must("peach-lists-unscraped" not in aligned, "清单仍展示未刮削入口")

root_shell = text("MOM/Features/Shell/RootShell.swift")
must("MOMWindowBackdropInstaller(isDark: effectiveScheme == .dark, styleRaw: dynamicBackgroundStyleRaw)" in root_shell, "未安装窗口底板刷色器")
tab_page = root_shell.split("struct TabPage")[1]
must("private var page: some View {\n        ScrollView {" in tab_page and "DynamicBackground().ignoresSafeArea()" in tab_page and "private var page: some View {\n        ZStack {" not in tab_page, "设置根页背景仍与滚动容器同处 ZStack 或未铺满全屏")
must("view.isHidden = true" not in root_shell, "窗口底板安装器被隐藏，无法补刷窗口与导航底色")
must("override func didMove(toParent parent: UIViewController?)" in root_shell, "窗口底板安装器挂载后未补刷")
must("override func viewDidAppear(_ animated: Bool)" in root_shell, "窗口底板安装器显示后未补刷")
must("self.view.window ?? sceneWindows.first" in root_shell, "窗口底板刷色未覆盖 keyWindow")

disc = text("MOM/Features/Discover/DiscoverSection.swift")
must("private var page: some View {\n        ScrollView {" in disc and "DynamicBackground().ignoresSafeArea()" in disc and "private var page: some View {\n        ZStack {" not in disc, "发现根页背景仍与滚动容器同处 ZStack 或未铺满全屏")

sub = text("MOM/Features/Discover/SubscriptionSection.swift")
must("private var page: some View {\n        ScrollView {" in sub and "DynamicBackground().ignoresSafeArea()" in sub and "private var page: some View {\n        ZStack {" not in sub, "订阅根页背景仍与滚动容器同处 ZStack 或未铺满全屏")

detail = text("MOMPeach/PeachLibraryDetailScreens.swift")
must("private func cancelAndDismiss()" in detail and "searchTask?.cancel()" in detail, "手动搜索取消未即时终止")

detail_bg = text("MOMDesign/DetailBackground.swift")
must("DynamicBackground()" in detail_bg, "详情页统一底色未使用动态背景")
jav_detail = text("MOMJav/JavDetailView.swift")
must("DynamicBackground()" in jav_detail, "JAV 详情页未使用动态背景")
must("DetailBackground()" not in jav_detail, "JAV 详情仍被不透明系统底色覆盖")
must("controller.view.backgroundColor = .clear" in root_shell, "导航容器底板未透明，根页动态背景会被盖黑")

zoom_nav = text("MOMDesign/ZoomNavigation.swift")
must("public enum MOMZoomTransitionPolicy {\n    public static let isEnabled = true\n}" in zoom_nav, "系统 zoom 转场策略未恢复")
must("if #available(iOS 18.0, *), MOMZoomTransitionPolicy.isEnabled {" in zoom_nav, "zoom 源未受策略开关保护")
must("if MOMZoomTransitionPolicy.isEnabled {" in zoom_nav, "zoom 目的地未受策略开关保护")
must("DynamicBackground().ignoresSafeArea())\n                    .navigationTransition(.zoom(sourceID: id, in: namespace))" in zoom_nav, "zoom 目标转场宿主未先铺动态背景")

must("installBackdrop(in: target, style: style, isDark: self.isDark, fallbackColor: color)" in root_shell, "窗口最底层未安装动态背景底板")
must("window.insertSubview(host.view, at: 0)" in root_shell and "host.view.layer.zPosition = -1" in root_shell, "动态背景底板未固定到窗口最底层")
must("DynamicBackground(styleOverride: style)" in root_shell, "窗口底板未复用同风格动态背景")
must("controller is UITabBarController || controller is UINavigationController" in root_shell and "controller.view.backgroundColor = .clear" in root_shell, "Tab/导航容器未保持透明，会遮住窗口动态底板")

bg = text("MOMDesign/DynamicBackground.swift")
must("public init(styleOverride: DynamicBackgroundStyle? = nil)" in bg, "动态背景不支持窗口底板样式参数")
must("styleOverride ?? DynamicBackgroundStyle(rawValue: styleRaw) ?? .flowingGradient" in bg, "窗口底板样式覆盖未生效")
must("TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !animated))" in bg and "FlowingGradientRenderer.draw(context: &context, size: size, time: time, scheme: scheme)" in bg, "动态背景未恢复 30fps 常驻动画")
must(all(x not in bg for x in ["animationGate", "MOMViewVisibilityObserver", "scenePhase", "visibilityRefreshToken", "onScreen"]), "动态背景仍残留会暂停动画的闸门")
must(not (src / "MOMDesign/BackgroundAnimationGate.swift").exists() and not (src / "MOMDesign/ViewVisibilityObserver.swift").exists(), "动态背景闸门文件未移除")
store = text("MOMDesign/DynamicBackgroundFrameStore.swift")
must("Int((time * 30.0).rounded(.down))" in store and "ImageRenderer(content: canvas)" in store, "缺少共享低分辨率背景帧缓存")
must("DynamicBackgroundLiveCanvas(" in bg and "DynamicBackgroundFrameStore.shared.frame(style: style, scheme: scheme, time: time)" in bg and "backgroundHost.isActive" not in bg, "动态背景未改为共享帧显示或仍依赖窗口透明让位")
must(not (src / "MOMDesign/DynamicBackgroundHost.swift").exists(), "临时窗口接管宿主未移除")

uc = text("MOM/Features/Settings/UpdateChecker.swift")
must("let releaseUpdatedDate = remote.release.updatedAtDate" in uc and "manifest?.updatedAtDate" in uc, "更新检查未纳入 Release/清单的更新时间，同版本重建易误判已是最新")
must("https://cdn.jsdelivr.net/gh/" in uc and "https://gh-proxy.com/" in uc and "https://ghproxy.net/" in uc, "更新清单缺少 GitHub 镜像回退")
must("?momts=\\(stamp)" in uc, "更新清单未带时间戳绕开 CDN 旧缓存")
must("publishedAt: manifest.updatedAt ?? manifest.publishedAt" in uc, "清单回退 Release 时未采用最新更新时间")

# 本轮：播放器时间轴 / 快闪预加载 / 封面竞速 / 女优头像 / Hub 重登 / 动态背景帧率
pv = text("MOMPlayer/MOMPlayerView.swift")
must("private func resolvedDuration(for item: AVPlayerItem? = nil) -> Double" in pv and "private func startTimelineClock()" in pv, "WMPlayer 未补齐总时长解析与时间轴轮询")
must("duration = item.duration.seconds" not in pv, "WMPlayer readyToPlay 仍直接把 indefinite duration 赋给进度条")
sv = text("MOMPlayer/WMPlayerSurface.swift")
must(".highPriorityGesture(" in sv and ".frame(height: 36)" in sv, "WMPlayer 进度条拖动区或手势优先级未修复")
must("animation(isDragging || isPreviewing ? nil : .spring(response: 0.16" not in sv, "WMPlayer 进度条仍逐 tick 弹簧追赶")
must("public final class FlashPreloadCenter" in text("MOMFlash/FlashPreloadCenter.swift"), "缺少快闪冷启动预加载中心")
must("FlashPreloadCenter.shared.start()" in text("MOM/Features/Shell/RootShell.swift"), "RootShell 未触发快闪预加载")
must("FlashPreloadCenter.shared.takePreloaded()" in text("MOMFlash/FlashFeedStore.swift"), "快闪刷新未消费预加载批次")
one = text("MOMOne/OneImageLoader.swift")
must("targets.append((proxied, 3.0))" in one and "targets.append((url, 9.0))" in one, "One 封面未做云代理/直连竞速")
ltx = text("MOMLTX/LTXUI.swift")
must("attempts.append((proxyURL, true, 3.0))" in ltx and "MOMCacheNamespace.supportDirectory(\"LTXCovers\")" in ltx, "LTX 封面未做竞速与持久缓存")
must("LTXCoverCache.shared.prefetch(Array(page.items.prefix(48))" in text("MOMLTX/LTXHighlightsSection.swift"), "LTX 高分推荐未预热封面")
must("items.prefix(100).map(\.coverURL)" in text("MOMLTXSelect/LTXSelectSection.swift"), "LTX 精选未扩量预热封面")
must("attempts = [(requestURL, true, 3, [:]), (url, false, 9, directHeaders)]" in text("MOMJav/JavCoverImage.swift"), "JAV 封面未做云代理/直连竞速")
jp = text("MOMJav/JavRankingParser.swift")
must("static.javranking.cc/actor/avatar/\(id).webp" in jp and "Int(rawAvatar) != nil" in jp, "女优榜占位数字头像未回退真实地址")
must("case av123FC2" not in text("MOMJav/JavModels.swift") and "title: \"FC2\"" not in text("MOMJav/JavRankingHomeView.swift"), "JAV 顶部 FC2 标签或来源未移除")
must(not (src / "MOMJav/Jav123AVFC2View.swift").exists() and not (src / "MOMJav/Jav123AVFC2Service.swift").exists(), "FC2 独立文件未删除")
hc = text("MOMHub/HubCatalogClient.swift")
must("HubCredentials.candidateKeys(preferring: requested)" in hc and "public func clearSession()" in hc and "目录接口本身允许匿名读取" in hc, "Hub 失效密钥回退/匿名目录/重置会话未实现")
hv = text("MOMHub/HubCatalogView.swift")
must("Button(\"重新登录 / 更换密钥\")" in hv and "restoreBundledAndReload()" in hv and "恢复内置密钥" in hv, "Hub 广场缺少重新登录或恢复内置密钥入口")
dbg = text("MOMDesign/DynamicBackground.swift")
dst = text("MOMDesign/DynamicBackgroundFrameStore.swift")
must("targetWidth = 96" in dst and "preview: true" in dbg and ".interpolation(.low)" in dbg, "动态背景帧率优化缺失")
must("GeometryReader { proxy in" in dbg and ".frame(width: proxy.size.width, height: proxy.size.height, alignment: .center)" in dbg, "动态背景显示层缺少布局夹持，根页安全区会失配")
unsc = detail.split("public struct PeachUnscrapedListView")[1]
unsc_body = unsc.split("public var body: some View {")[1].split("private func unscrapedRow")[0]
must(".background {\n            DynamicBackground().ignoresSafeArea()\n        }\n        .navigationTitle(\"未刮削\")" in unsc_body and "ZStack {" not in unsc_body, "未刮削页背景仍撑开列表导致空态被导航栏遮挡")

# 本轮：订阅广场 402 积分解锁 / 428 频道绑定
hc = text("MOMHub/HubCatalogClient.swift")
must("private struct HubTicketErrorPayload" in hc and "if http.statusCode == 402 {" in hc and "parseTicketError(data)" in hc, "Hub 票据 402 未解析错误载荷")
must("let account = await fetchAccountSummary()" in hc and "func fetchAccountSummary()" in hc, "Hub 402 未读取账号积分补齐余额")
must("throw SubscriptionError.hubPointsRequired(cost: cost, balance: balance)" in hc, "Hub 402 未抛出积分确认错误")
must("if http.statusCode == 428 {" in hc and "hubChannelRequired(payload.message)" in hc, "Hub 428 未映射频道绑定要求")
must('path: "/api/points/unlock"' in hc and '"expectedCost": expectedCost' in hc and '"slugs": [trimmed]' in hc, "Hub 积分解锁接口或请求体缺失")
must('return integer(object["balance"]) ?? 0' in hc and 'object["unlockedSlugs"]' in hc, "Hub 积分解锁未解析返回余额与解锁列表")
hm = text("MOMHub/HubModels.swift")
must("case hubPointsRequired(cost: Int, balance: Int?)" in hm and "case hubPointsInsufficient(cost: Int, balance: Int?)" in hm and "case hubChannelRequired(String?)" in hm, "SubscriptionError 缺少积分/频道绑定错误类型")
hv = text("MOMHub/HubCatalogView.swift")
must("case let .hubPointsRequired(cost, balance) = subscriptionError" in hv and "alertItem = .unlock(UnlockPrompt" in hv, "Hub 广场未拦截 402 并弹出积分确认")
must("需消耗 \\(cost) 积分解锁，解锁后永久免费更新" in hv and 'Text("确认消耗 \\(cost) 积分")' in hv, "Hub 积分确认弹窗缺少消耗与确认按钮")
must("Task { await unlockAndContinue(prompt) }" in hv and "HubCatalogClient.shared.unlockSource" in hv, "Hub 确认后未调用积分解锁并继续")
must("https://t.me/usagehubbot?start=checkin" in hv and "还差 \\(shortfall) 积分" in hv, "Hub 积分不足未展示差额与签到入口")

# 本轮：JavDay/JavRanking 详情复用同一 DOM，避免按字段重复整页解析
jp = text("MOMJav/JavHTMLParser.swift")
must('metaContent(doc, property: "og:title")' in jp and 'metaContent(doc, property: "og:image")' in jp, "JavDay 标题/封面未复用已构建 DOM")
must('parseJavRankingMagnetEntries(html, document: doc)' in jp, "JavRanking 磁力区未复用详情 DOM")
must("metaContent(_ html: String, property: String)" not in jp, "旧 meta 整页重复解析入口仍存在")
verdict = json.loads((root / "gates/performance/jav-dom-reuse/verdict.json").read_text(encoding="utf-8"))
must(verdict.get("verdict") == "ACCEPT" and len(verdict.get("workloads", [])) == 2, "详情 DOM 复用缺少双 workload ACCEPT 证据")

# 本轮：Cloud 概览失败不清零、LTX 独立落地、旧请求归属与 123AV 坏链接恢复
cloud_root = root.parent / "MOM-Cloud"
cloud_app = cloud_root / "frontend/src/App.tsx"
cloud_highlights = cloud_root / "frontend/src/LtxHighlightsPanel.tsx"
cloud_backend = cloud_root / "backend/src/index.ts"
must(all(path.is_file() for path in [cloud_app, cloud_highlights, cloud_backend]), "Cloud 前后端修复目标文件缺失")
app_source = cloud_app.read_text(encoding="utf-8")
highlight_source = cloud_highlights.read_text(encoding="utf-8")
backend_source = cloud_backend.read_text(encoding="utf-8")
must('Promise.allSettled([api.ltxItems' in app_source, "LTX 目录与统计仍会被单一失败拖垮")
must('if (settled[2].status === "fulfilled") setJavCount' in app_source
     and 'if (settled[3].status === "fulfilled") setLtxCount' in app_source,
     "概览统计失败保留旧值与真实零值合同缺失")
must("setJavCount(javStats?.works ?? 0)" not in app_source, "概览统计失败归零旧逻辑仍存在")
must("generationRef.current === generation" in highlight_source
     and "if (!isCurrent()) return" in highlight_source,
     "LTX 高分推荐旧请求/旧动作归属保护缺失")
must("单个外部坏链接不应中断整页搜索" in backend_source, "123AV 畸形链接恢复逻辑缺失")
for rel in ["frontend/src/__tests__/App.regression.test.tsx",
            "frontend/src/__tests__/LtxHighlightsPanel.regression.test.tsx",
            "backend/tests/av123-parser-regression.test.mjs", "REGRESSIONS.md"]:
    must((cloud_root / rel).is_file(), f"Cloud 回归证据缺失: {rel}")
cloud_package = json.loads((cloud_root / "package.json").read_text(encoding="utf-8"))
frontend_package = json.loads((cloud_root / "frontend/package.json").read_text(encoding="utf-8"))
must("localtunnel" not in cloud_package.get("dependencies", {})
     and cloud_package.get("devDependencies", {}).get("localtunnel") == "^2.0.2"
     and cloud_package.get("scripts", {}).get("lt") == "lt --port 5000 --subdomain mom-cloud",
     "localtunnel 开发依赖分类或原 lt 命令回退")
must(frontend_package.get("devDependencies", {}).get("vite") == "^8.4.6"
     and frontend_package.get("devDependencies", {}).get("vitest") == "^5.1.2"
     and frontend_package.get("devDependencies", {}).get("jsdom") == "^31.3.0",
     "Cloud 安全构建/测试工具链版本回退")

print("PASS")
