package com.hzs.mo.data

import android.annotation.SuppressLint
import android.app.Activity
import android.graphics.Color
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.InputDevice
import android.view.MotionEvent
import android.webkit.CookieManager
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import androidx.webkit.ProfileStore
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import com.hzs.mo.domain.gate.GateChallengePolicy
import com.hzs.mo.domain.gate.GateChallengeScripts
import com.hzs.mo.domain.gate.GateErrorKind
import com.hzs.mo.domain.gate.GateOutcome
import com.hzs.mo.domain.gate.GatePhase
import com.hzs.mo.domain.gate.GateRuleRegistry
import com.hzs.mo.domain.gate.GateSiteRule
import com.hzs.mo.domain.gate.GateTargets
import com.hzs.mo.domain.gate.GateTransportPolicy
import org.json.JSONObject
import org.json.JSONTokener
import java.net.URI
import java.util.ArrayDeque
import java.util.Locale

/**
 * Hentai-Park 过门能力的 Android 落地（策略与脚本来源见 THIRD_PARTY_NOTICES.md）：
 *
 *  - 隐藏 WebView 只作为过门引擎，不承担任何可见界面（界面仍由 UiUi 绘制）；自动过门时以 0 alpha
 *    挂在 decorView 最底层并保持 attached/laid out/shown，满足 Turnstile 对真实渲染与触摸的条件；
 *    手动过门时临时以可见全屏页面置于最上层，由用户手动完成确认后收割 Cookie；
 *  - 文档开始注入 CHALLENGE_INPUT_SCRIPT 与 CONFIRMATION_SCRIPT（WebViewCompat.addDocumentStartJavaScript），
 *    不伪造任何浏览器指纹，使用设备 WebView 真实默认 UA 并同步给原生 HTTP；
 *  - 站点规则由 GateRuleRegistry 声明：FC2/MGStage/JavBus/JavDB 等走同源确认引擎，
 *    LTX/Jable/MissAV 等走浏览器模式；确认完成后按 requiredCookies 精确判定 Cookie；
 *  - 最多 3 个 WebView 缓存、30 秒空闲回收、同来源请求合并/排队；应用退到后台时暂停计时，
 *    连续后台超过 300 秒取消；自动总预算默认 55 秒、手动 180 秒；
 *  - 多 Profile 内核（WebViewFeature.MULTI_PROFILE）按来源桶隔离 Cookie，旧内核回退为逻辑隔离：
 *    加载前清理其他过门站点 Cookie，并把当前来源桶 Cookie 注入 WebView；
 *  - 浏览器回退（DomainHttp/LtxClient 通过 GateRuntimeBridge 调用）要求同源 HTTPS，只在主线程驱动
 *    WebView，从 IO 线程阻塞等待结果；所有失败返回类型化 GateOutcome。
 */
class GateWebSession(
    private val activity: Activity,
    private val verifiedStore: GateHostStore? = null,
) : GateBrowserAccess {

    private class Slot(
        val bucket: String,
        val view: WebView,
        val cookieManager: CookieManager,
        val profileIsolated: Boolean,
    ) {
        var lastUsedAt: Long = SystemClock.elapsedRealtime()
        var idleToken: Long = 0L
    }

    private class AutoRequest(
        val url: String,
        val rule: GateSiteRule?,
        val requireAnyCookie: Boolean,
        val captureHtml: Boolean,
        val budgetMs: Long,
        val force: Boolean,
        val onUpdate: (GatePhase, String) -> Unit,
        val onFinished: (GateOutcome) -> Unit,
    ) {
        val listeners: MutableList<(GateOutcome) -> Unit> = mutableListOf(onFinished)

        fun dedupeKey(): String = "$url|$captureHtml|$requireAnyCookie|$rule?.id"
    }

    private class Run(
        val request: AutoRequest?,
        val manual: Boolean,
        val targetUrl: String,
        val finalAddress: String,
        val rule: GateSiteRule?,
        val host: String,
        val slot: Slot,
        val requireAnyCookie: Boolean,
        val requiredCookies: List<String>,
        val captureHtml: Boolean,
        val budgetMs: Long,
        val startedAt: Long,
        val onUpdate: (GatePhase, String) -> Unit,
        val onManualFinished: ((Boolean, String) -> Unit)? = null,
    ) {
        var finished: Boolean = false
        var stableKey: String = ""
        var stableSince: Long = 0L
        var lastPhase: GatePhase? = null
        var challengeObserverId: Int = 0
        var lastUrl: String = ""
        var lastState: String = ""
        var reloadAttempts: Int = 0
        var submittedDocument: String = ""
        var confirmDeadline: Long = 0L
        var pausedAt: Long = 0L
        var pausedTotal: Long = 0L
        var firewallDetected: Boolean = false
        var capturedHtml: String = ""
        var htmlRequested: Boolean = false
        var lastHttpError: Int = 0
        var cookieMissingSince: Long = 0L
    }

    private val appContext = activity.applicationContext
    private val cookieStore = GateCookieStore(appContext)
    private val handler = Handler(Looper.getMainLooper())
    private val slots = LinkedHashMap<String, Slot>()
    private val pendingRequests = ArrayDeque<AutoRequest>()
    private val verifiedHosts = HashMap<String, Long>()
    private val runStartedAt = HashMap<Int, Long>()

    private val profileSupported: Boolean by lazy {
        runCatching { WebViewFeature.isFeatureSupported(WebViewFeature.MULTI_PROFILE) }.getOrDefault(false)
    }

    private var currentRun: Run? = null
    private var currentManualRun: Run? = null
    private var manualActive: Boolean = false
    private var manualFinished: ((Boolean, String) -> Unit)? = null
    private var manualUpdate: ((GatePhase, String) -> Unit)? = null
    private var manualGeneration: Int = 0
    private var manualStreak: Int = 0
    private var manualTargetHost: String = ""
    private var manualAttachedAtTop: Boolean = false
    private var observerSerial: Int = 0

    init {
        GateRuntimeBridge.attachCookies(cookieStore)
        GateRuntimeBridge.attachBrowser(this)
    }

    // ---- 公共入口：自动过门 / 手动过门 ----

    fun ensureGate(
        url: String,
        onUpdate: (GatePhase, String) -> Unit,
        onFinished: (Boolean, String) -> Unit,
    ) {
        val targetAddress = GateChallengePolicy.normalizedChallengeAddress(url)
        if (targetAddress == null) {
            onFinished(false, "过门地址无效（仅支持 HTTPS 标准端口）")
            return
        }
        val host = hostOf(targetAddress)
        val rule = GateRuleRegistry.ruleFor(host)
        val sessionFresh = verifiedHosts[host]?.let {
            SystemClock.elapsedRealtime() - it <= GateTargets.VERIFIED_TTL_MS
        } ?: false
        val persistedFresh = verifiedStore?.isValid(host) == true
        if ((sessionFresh || persistedFresh) && hasStoredCookie(targetAddress, rule)) {
            onUpdate(GatePhase.Ready, "已复用 12 小时内有效的过门会话")
            onFinished(true, "过门会话有效，无需重复验证")
            return
        }
        cancelAllForNewUiRequest()
        val budget = (rule?.timeoutMs ?: AUTO_BUDGET_MS).coerceIn(5_000L, AUTO_BUDGET_MS)
        val request = AutoRequest(
            url = targetAddress,
            rule = rule,
            requireAnyCookie = true,
            captureHtml = false,
            budgetMs = budget,
            force = true,
            onUpdate = onUpdate,
            onFinished = { outcome ->
                onUpdate(if (outcome.ok) GatePhase.Ready else GatePhase.Failed, outcome.message)
                onFinished(outcome.ok, outcome.message)
            },
        )
        enqueue(request)
    }

    /**
     * 手动过门（对齐 iOS LTXManualGateView / HubSiteVerifyView）：以可见全屏 WebView 置于最上层，
     * 不自动点击确认，由用户手动完成；页面就绪且 Cookie 连续两次满足后收割 Cookie 并关闭页面。
     */
    fun ensureManualGate(
        url: String,
        onUpdate: (GatePhase, String) -> Unit,
        onFinished: (Boolean, String) -> Unit,
    ) {
        val targetAddress = GateChallengePolicy.normalizedChallengeAddress(url)
        if (targetAddress == null) {
            onFinished(false, "过门地址无效（仅支持 HTTPS 标准端口）")
            return
        }
        cancelAllForNewUiRequest()
        manualGeneration += 1
        manualActive = true
        manualTargetHost = hostOf(targetAddress)
        manualAttachedAtTop = false
        manualUpdate = onUpdate
        manualFinished = onFinished
        val run = createRun(
            request = null,
            manual = true,
            url = targetAddress,
            rule = GateRuleRegistry.ruleFor(manualTargetHost),
            requireAnyCookie = true,
            budgetMs = MANUAL_BUDGET_MS,
            onUpdate = onUpdate,
            onManualFinished = onFinished,
        )
        if (run == null) {
            manualActive = false
            manualUpdate = null
            manualFinished = null
            onUpdate(GatePhase.Failed, "当前环境无法启动浏览器过门")
            onFinished(false, "当前环境无法启动浏览器过门")
            return
        }
        currentManualRun = run
        runStartedAt[runStartedAtKey(run)] = run.startedAt
        prepareSlotForLoad(run, atTop = true)
        applyVisible(run.slot)
        updatePhase(run, GatePhase.Loading, "正在打开可见浏览器，请手动完成验证…")
        run.slot.view.loadUrl(targetAddress, loadHeaders())
    }

    // ---- GateBrowserAccess 实现：领域请求层的阻塞回退 ----

    override fun fetchDocumentBlocking(url: String, budgetMs: Long): GateOutcome {
        return runBlockingGate(url, captureHtml = true, budgetMs = budgetMs)
    }

    override fun ensureGateBlocking(url: String, budgetMs: Long): GateOutcome {
        return runBlockingGate(url, captureHtml = false, budgetMs = budgetMs)
    }

    override fun lastCookieHeader(url: String): String {
        val stored = cookieStore.cookieHeaderFor(url)
        if (stored.isNotBlank()) return stored
        return runCatching { CookieManager.getInstance().getCookie(url).orEmpty() }.getOrDefault("")
    }

    private fun runBlockingGate(url: String, captureHtml: Boolean, budgetMs: Long): GateOutcome {
        val targetAddress = GateChallengePolicy.normalizedChallengeAddress(url)
            ?: return GateOutcome.failure(GateErrorKind.INVALID_URL, "过门地址无效（仅支持 HTTPS 标准端口）", url)
        val host = hostOf(targetAddress)
        val rule = GateRuleRegistry.ruleFor(host)
        if (Looper.myLooper() == Looper.getMainLooper()) {
            return GateOutcome.failure(GateErrorKind.UNAVAILABLE, "过门浏览器不能在主线程阻塞等待", targetAddress)
        }
        val budget = budgetMs.coerceIn(3_000L, AUTO_BUDGET_MS)
        val latch = java.util.concurrent.CountDownLatch(1)
        var outcome: GateOutcome? = null
        val request = AutoRequest(
            url = targetAddress,
            rule = rule,
            requireAnyCookie = rule?.requireAnyCookie == true || captureHtml,
            captureHtml = captureHtml,
            budgetMs = budget,
            force = true,
            onUpdate = { _, _ -> },
            onFinished = {
                outcome = it
                latch.countDown()
            },
        )
        // 相同 URL 的并发请求合并到一次过门（对齐 Hentai-Park per-origin queue/coalesce）。
        val key = request.dedupeKey()
        handler.post {
            if (currentRun?.request?.dedupeKey() == key && currentRun?.finished == false) {
                currentRun?.request?.listeners?.add { result ->
                    outcome = result
                    latch.countDown()
                }
            } else {
                enqueueLocked(request)
            }
        }
        val waitMs = budget + 3_000L
        val done = latch.await(waitMs, java.util.concurrent.TimeUnit.MILLISECONDS)
        if (!done) {
            return GateOutcome.failure(GateErrorKind.TIMEOUT, "浏览器过门超时，请稍后重试", targetAddress)
        }
        return outcome ?: GateOutcome.failure(GateErrorKind.CANCELLED, "浏览器过门已取消", targetAddress)
    }

    // ---- 请求队列与槽位生命周期 ----

    private fun enqueue(request: AutoRequest) {
        if (manualActive || currentManualRun != null) {
            // 自动请求与手动过门不并发：先关闭手动页面，再排队。
            finishManualFromQueue()
        }
        enqueueLocked(request)
    }

    private fun enqueueLocked(request: AutoRequest) {
        val key = request.dedupeKey()
        val active = currentRun
        if (active != null && !active.finished && active.request?.dedupeKey() == key) {
            active.request.listeners.addAll(request.listeners)
            return
        }
        val pending = pendingRequests.firstOrNull { it.dedupeKey() == key }
        if (pending != null) {
            pending.listeners.addAll(request.listeners)
            return
        }
        pendingRequests.addLast(request)
        pumpQueue()
    }

    private fun pumpQueue() {
        if (currentRun != null || manualActive || currentManualRun != null) return
        val request = pendingRequests.pollFirst() ?: return
        startAutoRun(request)
    }

    private fun startAutoRun(request: AutoRequest) {
        val targetAddress = GateChallengePolicy.normalizedChallengeAddress(request.url)
        if (targetAddress == null) {
            completeRequest(
                request,
                GateOutcome.failure(GateErrorKind.INVALID_URL, "过门地址无效（仅支持 HTTPS 标准端口）", request.url),
            )
            pumpQueue()
            return
        }
        val host = hostOf(targetAddress)
        val rule = request.rule ?: GateRuleRegistry.ruleFor(host)
        val run = createRun(
            request = request,
            manual = false,
            url = targetAddress,
            rule = rule,
            requireAnyCookie = request.requireAnyCookie,
            budgetMs = request.budgetMs.coerceIn(3_000L, AUTO_BUDGET_MS),
            onUpdate = request.onUpdate,
            onManualFinished = null,
        )
        if (run == null) {
            completeRequest(
                request,
                GateOutcome.failure(GateErrorKind.UNAVAILABLE, "当前环境无法启动浏览器过门", targetAddress),
            )
            pumpQueue()
            return
        }
        currentRun = run
        runStartedAt[runStartedAtKey(run)] = run.startedAt
        updatePhase(run, GatePhase.Loading, "正在打开过门页面…")
        prepareSlotForLoad(run, atTop = false)
        run.slot.view.loadUrl(targetAddress, loadHeaders())
        handler.postDelayed({ pollRun(run) }, 600L)
    }

    private fun createRun(
        request: AutoRequest?,
        manual: Boolean,
        url: String,
        rule: GateSiteRule?,
        requireAnyCookie: Boolean,
        budgetMs: Long,
        onUpdate: (GatePhase, String) -> Unit,
        onManualFinished: ((Boolean, String) -> Unit)?,
    ): Run? {
        val targetAddress = GateChallengePolicy.normalizedChallengeAddress(url) ?: return null
        val host = hostOf(targetAddress)
        val bucket = GateRuleRegistry.bucketFor(host)
        val slot = ensureSlot(bucket) ?: return null
        slot.lastUsedAt = SystemClock.elapsedRealtime()
        val required = rule?.confirmation?.requiredCookies.orEmpty()
        val run = Run(
            request = request,
            manual = manual,
            targetUrl = targetAddress,
            finalAddress = targetAddress,
            rule = rule,
            host = host,
            slot = slot,
            requireAnyCookie = requireAnyCookie || rule?.requireAnyCookie == true || required.isNotEmpty(),
            requiredCookies = required,
            captureHtml = request?.captureHtml == true,
            budgetMs = budgetMs,
            startedAt = SystemClock.elapsedRealtime(),
            onUpdate = onUpdate,
            onManualFinished = onManualFinished,
        )
        return run
    }

    private fun runStartedAtKey(run: Run): Int = if (run.manual) -manualGeneration else observerSerial + 10_000

    private fun prepareSlotForLoad(run: Run, atTop: Boolean) {
        val slot = run.slot
        val view = slot.view
        seedSlotCookies(slot, run.targetUrl)
        refreshChallengeInput(view)
        runCatching { view.stopLoading() }
        runCatching { view.clearAnimation() }
        attachSlot(slot, atTop)
        if (!atTop) applyHidden(slot)
        // 视图尺寸/加载参数在展示时再确认一次，避免上一次手动过门遗留白色背景。
        view.settings.javaScriptEnabled = true
    }

    private fun seedSlotCookies(slot: Slot, targetUrl: String) {
        runCatching { slot.cookieManager.setAcceptCookie(true) }
        runCatching { slot.cookieManager.setAcceptThirdPartyCookies(slot.view, true) }
        if (!slot.profileIsolated) {
            // 旧内核没有多 Profile：逻辑隔离，加载前清掉其他过门来源桶的 Cookie，避免串源。
            clearLegacyOtherBuckets(slot.bucket)
        }
        for ((cookieUrl, attribute) in cookieStore.seedCookiesFor(targetUrl)) {
            runCatching { slot.cookieManager.setCookie(cookieUrl, attribute) }
        }
        runCatching { slot.cookieManager.flush() }
    }

    private fun ensureSlot(bucket: String): Slot? {
        slots[bucket]?.let { existing ->
            existing.lastUsedAt = SystemClock.elapsedRealtime()
            scheduleIdleEvict(existing)
            return existing
        }
        evictIdleSlots()
        if (slots.size >= MAX_WEBVIEW_CACHE) {
            val victim = slots.values
                .filter { it !== currentRun?.slot && it !== currentManualRun?.slot }
                .minByOrNull { it.lastUsedAt }
            if (victim != null) destroySlot(victim)
        }
        val view = runCatching { WebView(activity) }.getOrNull() ?: return null
        var manager: CookieManager = CookieManager.getInstance()
        var isolated = false
        if (profileSupported) {
            runCatching {
                WebViewCompat.setProfile(view, profileName(bucket))
                manager = WebViewCompat.getProfile(view).cookieManager
                isolated = true
            }
        }
        view.setBackgroundColor(Color.TRANSPARENT)
        view.alpha = 0f
        view.visibility = WebView.VISIBLE
        view.isClickable = false
        view.isFocusable = false
        view.importantForAccessibility = WebView.IMPORTANT_FOR_ACCESSIBILITY_NO
        configureSettings(view)
        val slot = Slot(bucket, view, manager, isolated)
        installDocumentStartChallengeScript(view)
        installWebViewClient(slot)
        slots[bucket] = slot
        attachSlot(slot, atTop = false)
        applyHidden(slot)
        scheduleIdleEvict(slot)
        return slot
    }

    @SuppressLint("SetJavaScriptEnabled")
    private fun configureSettings(view: WebView) {
        view.settings.javaScriptEnabled = true
        view.settings.domStorageEnabled = true
        view.settings.javaScriptCanOpenWindowsAutomatically = false
        view.settings.loadsImagesAutomatically = true
        view.settings.useWideViewPort = true
        view.settings.loadWithOverviewMode = true
        view.settings.setSupportZoom(true)
        view.settings.builtInZoomControls = true
        view.settings.displayZoomControls = false
        view.settings.mediaPlaybackRequiresUserGesture = false
        // 真实 UA：与设备 WebView 内核/机型完全一致，不做伪造或改写。
        val realUa = runCatching { WebSettings.getDefaultUserAgent(activity) }.getOrNull()
            ?.takeIf { it.isNotBlank() && it.contains("Chrome/") }
            ?: view.settings.userAgentString?.takeIf { !it.isNullOrBlank() }
            ?: MOBILE_CHROME_UA
        view.settings.userAgentString = realUa
        GateRuntimeBridge.realUserAgent = realUa
        runCatching { WebView.setWebContentsDebuggingEnabled(false) }
    }

    private fun installWebViewClient(slot: Slot) {
        slot.view.webViewClient = object : WebViewClient() {
            override fun onPageStarted(wv: WebView?, url: String?, favicon: android.graphics.Bitmap?) {
                super.onPageStarted(wv, url, favicon)
                val run = activeRunFor(slot) ?: return
                if (run.finished || wv !== run.slot.view) return
                run.lastUrl = url.orEmpty()
                refreshChallengeInput(run.slot.view)
                if (!run.manual) {
                    observerSerial += 1
                    run.challengeObserverId = observerSerial
                    updatePhase(run, GatePhase.Verifying, "正在验证目标站点会话…")
                    observeChallengeInput(run.slot.view, url.orEmpty(), run)
                } else {
                    updatePhase(run, GatePhase.Verifying, "页面加载中，请手动完成验证…")
                }
            }

            override fun onReceivedHttpError(
                wv: WebView?,
                request: android.webkit.WebResourceRequest?,
                errorResponse: android.webkit.WebResourceResponse?,
            ) {
                super.onReceivedHttpError(wv, request, errorResponse)
                if (wv == null || request == null || !request.isForMainFrame || errorResponse == null) return
                val run = activeRunFor(slot) ?: return
                if (run.finished || wv !== run.slot.view) return
                val code = errorResponse.statusCode
                run.lastHttpError = code
                if (code == 403 || code == 429 || code == 503) {
                    updatePhase(run, GatePhase.Verifying, "站点返回 HTTP $code，等待浏览器验证…")
                }
            }

            override fun onReceivedError(
                wv: WebView?,
                request: android.webkit.WebResourceRequest?,
                error: android.webkit.WebResourceError?,
            ) {
                super.onReceivedError(wv, request, error)
                if (wv == null || request == null || !request.isForMainFrame) return
                val run = activeRunFor(slot) ?: return
                if (run.finished || run.manual || wv !== run.slot.view || run.reloadAttempts >= 1) return
                run.reloadAttempts += 1
                run.lastUrl = request.url?.toString().orEmpty()
                wv.postDelayed({
                    if (!run.finished && activeRunFor(slot) === run) {
                        refreshChallengeInput(wv)
                        wv.loadUrl(run.targetUrl, loadHeaders())
                    }
                }, 1200L)
            }

            override fun onPageFinished(wv: WebView?, url: String?) {
                super.onPageFinished(wv, url)
                val run = activeRunFor(slot) ?: return
                if (run.finished || wv !== run.slot.view) return
                run.lastUrl = url.orEmpty()
                if (run.manual) {
                    updatePhase(run, GatePhase.Verifying, "页面已加载，等待手动验证完成…")
                } else {
                    updatePhase(run, GatePhase.Verifying, "正在等待页面稳定与 Cookie…")
                }
            }
        }
    }

    private fun activeRunFor(slot: Slot): Run? {
        currentRun?.let { if (it.slot === slot && !it.finished) return it }
        currentManualRun?.let { if (it.slot === slot && !it.finished) return it }
        return null
    }

    private fun scheduleIdleEvict(slot: Slot) {
        slot.idleToken += 1
        val token = slot.idleToken
        handler.postDelayed({
            if (slot.idleToken != token) return@postDelayed
            if (slots[slot.bucket] !== slot) return@postDelayed
            val busy = currentRun?.slot === slot || currentManualRun?.slot === slot
            if (busy) {
                scheduleIdleEvict(slot)
                return@postDelayed
            }
            if (SystemClock.elapsedRealtime() - slot.lastUsedAt >= SLOT_IDLE_MS) {
                destroySlot(slot)
            } else {
                scheduleIdleEvict(slot)
            }
        }, SLOT_IDLE_MS)
    }

    private fun evictIdleSlots() {
        val now = SystemClock.elapsedRealtime()
        for (slot in slots.values.toList()) {
            val busy = currentRun?.slot === slot || currentManualRun?.slot === slot
            if (!busy && now - slot.lastUsedAt >= SLOT_IDLE_MS) destroySlot(slot)
        }
    }

    private fun destroySlot(slot: Slot) {
        slot.idleToken += 1
        if (slots[slot.bucket] === slot) slots.remove(slot.bucket)
        runCatching { slot.view.stopLoading() }
        removeFromParent(slot.view)
        runCatching { slot.view.destroy() }
    }

    private fun releaseSlotIfIdle(slot: Slot) {
        slot.lastUsedAt = SystemClock.elapsedRealtime()
        scheduleIdleEvict(slot)
    }

    // ---- 手动过门显示/隐藏与槽位挂载 ----

    private fun applyHidden(slot: Slot) {
        val view = slot.view
        view.alpha = 0f
        view.visibility = WebView.VISIBLE
        view.isClickable = false
        view.isFocusable = false
        view.isFocusableInTouchMode = false
        view.importantForAccessibility = WebView.IMPORTANT_FOR_ACCESSIBILITY_NO
        view.setBackgroundColor(Color.TRANSPARENT)
    }

    private fun applyVisible(slot: Slot) {
        val view = slot.view
        view.alpha = 1f
        view.visibility = WebView.VISIBLE
        view.isClickable = true
        view.isFocusable = true
        view.isFocusableInTouchMode = true
        view.importantForAccessibility = WebView.IMPORTANT_FOR_ACCESSIBILITY_YES
        view.setBackgroundColor(Color.WHITE)
        manualAttachedAtTop = true
    }

    private fun attachSlot(slot: Slot, atTop: Boolean) {
        val decor: Any = activity.window?.decorView ?: return
        removeFromParent(slot.view)
        runCatching {
            val lpProvider = decor.javaClass.getMethod("generateDefaultLayoutParams")
            val lp: Any = lpProvider.invoke(decor) ?: error("decorView 未能生成 LayoutParams")
            lp.javaClass.getField("width").setInt(lp, -1)
            lp.javaClass.getField("height").setInt(lp, -1)
            val addView = decor.javaClass.methods.firstOrNull {
                it.name == "addView" && it.parameterTypes.size == 3
            } ?: error("decorView 缺少 addView(View, int, LayoutParams)")
            val view = slot.view
            if (atTop) addView.invoke(decor, view, -1, lp) else addView.invoke(decor, view, 0, lp)
        }
    }

    private fun removeFromParent(view: WebView) {
        runCatching {
            val parent: Any = view.parent ?: return@runCatching
            val removeView = parent.javaClass.methods.firstOrNull {
                it.name == "removeView" && it.parameterTypes.size == 1
            } ?: return@runCatching
            removeView.invoke(parent, view)
        }
    }

    private fun finishManualFromQueue() {
        val run = currentManualRun
        if (run != null && !run.finished) {
            finishRun(run, GateOutcome.failure(GateErrorKind.CANCELLED, "已被新的过门请求替换"))
        } else {
            manualActive = false
            manualFinished = null
            manualUpdate = null
            currentManualRun = null
        }
    }

    // ---- 状态轮询与判定 ----

    private fun pollRun(run: Run) {
        if (run.finished) return
        if (run.manual) {
            if (run !== currentManualRun) return
        } else if (run !== currentRun) {
            return
        }
        val now = SystemClock.elapsedRealtime()
        if (!isActivityForeground()) {
            if (run.pausedAt == 0L) run.pausedAt = now
            if (now - run.pausedAt >= MAX_FOREGROUND_PAUSE_MS) {
                val kind = GateErrorKind.TIMEOUT
                val message = if (run.manual) {
                    "手动验证超时（180 秒），请返回重试"
                } else {
                    GateTransportPolicy.failureMessage(kind, run.rule, run.targetUrl)
                }
                finishRun(run, GateOutcome.failure(kind, message, run.lastUrl.ifBlank { run.targetUrl }))
                return
            }
            handler.postDelayed({ pollRun(run) }, 500L)
            return
        }
        if (run.pausedAt != 0L) {
            run.pausedTotal += now - run.pausedAt
            run.pausedAt = 0L
        }
        if (activeElapsedMs(run, now) >= run.budgetMs) {
            val kind = if (run.firewallDetected) GateErrorKind.BLOCKED else GateErrorKind.TIMEOUT
            val message = if (run.manual) {
                "手动验证超时（180 秒），请返回重试"
            } else {
                GateTransportPolicy.failureMessage(kind, run.rule, run.targetUrl)
            }
            finishRun(run, GateOutcome.failure(kind, message, run.lastUrl.ifBlank { run.targetUrl }))
            return
        }
        if (!run.manual && run.submittedDocument.isNotEmpty() && run.confirmDeadline > 0 &&
            now > run.confirmDeadline && run.lastState !in setOf("READY", "NO_GATE")
        ) {
            val message = run.rule?.confirmation?.message ?: "站点确认未自动完成，请重试"
            finishRun(run, GateOutcome.failure(GateErrorKind.CONFIRM_REQUIRED, message, run.lastUrl.ifBlank { run.targetUrl }))
            return
        }
        val view = run.slot.view
        val actualUrl = view.url
        if (actualUrl.isNullOrBlank()) {
            handler.postDelayed({ pollRun(run) }, 350L)
            return
        }
        val script = if (run.rule?.confirmation != null) {
            GateChallengeScripts.confirmationStateScript(
                rule = run.rule,
                targetUrl = run.targetUrl,
                submitted = run.manual || run.submittedDocument.isNotEmpty(),
            )
        } else {
            GateChallengeScripts.DOCUMENT_STATE_SCRIPT
        }
        runCatching {
            view.evaluateJavascript(script) { raw ->
                if (run.finished) return@evaluateJavascript
                if (run.manual) {
                    if (run !== currentManualRun) return@evaluateJavascript
                } else if (run !== currentRun) {
                    return@evaluateJavascript
                }
                val state = parseJsonObject(raw)
                val name = state?.optString("state").orEmpty()
                run.lastUrl = actualUrl
                run.lastState = name
                if (name == "BLOCKED") run.firewallDetected = true
                handleDocumentState(run, view, actualUrl, state, name)
                if (!run.finished) {
                    handler.postDelayed({ pollRun(run) }, if (run.manual) 600L else 400L)
                }
            }
        }.onFailure {
            if (!run.finished) handler.postDelayed({ pollRun(run) }, 600L)
        }
    }

    private fun handleDocumentState(run: Run, view: WebView, actualUrl: String, state: JSONObject?, name: String) {
        val now = SystemClock.elapsedRealtime()
        when (name) {
            "BLOCKED" -> {
                run.stableKey = ""
                run.firewallDetected = true
                finishRun(
                    run,
                    GateOutcome.failure(
                        GateErrorKind.BLOCKED,
                        GateTransportPolicy.failureMessage(GateErrorKind.BLOCKED, run.rule, run.targetUrl),
                        actualUrl,
                    ),
                )
            }
            "CHALLENGE" -> {
                run.stableKey = ""
                val message = if (run.manual) "请在页面中手动完成人机验证…" else "检测到人机验证，正在自动完成验证…"
                updatePhase(run, GatePhase.Challenge, message)
            }
            "SUBMITTED" -> {
                run.stableKey = ""
                val doc = state?.optString("document").orEmpty()
                if (doc.isNotEmpty()) run.submittedDocument = doc
                if (run.confirmDeadline == 0L) run.confirmDeadline = now + (run.rule?.confirmation?.timeoutMs ?: DEFAULT_CONFIRM_TIMEOUT_MS)
                val message = if (run.manual) "请在页面中手动确认…" else "已确认访问提示，等待页面跳转…"
                updatePhase(run, GatePhase.Confirming, message)
            }
            "WAITING" -> {
                run.stableKey = ""
                val doc = state?.optString("document").orEmpty()
                if (doc.isNotEmpty()) run.submittedDocument = doc
                if (run.confirmDeadline == 0L) run.confirmDeadline = now + (run.rule?.confirmation?.timeoutMs ?: DEFAULT_CONFIRM_TIMEOUT_MS)
                updatePhase(
                    run,
                    GatePhase.Confirming,
                    if (run.manual) "请按页面提示完成确认…" else "已提交确认，等待页面跳转…",
                )
            }
            "NOT_MATCHED", "CONFIRM", "CONFIRM_REQUIRED" -> {
                run.stableKey = ""
                val doc = state?.optString("document").orEmpty()
                if (doc.isNotEmpty() && run.submittedDocument.isEmpty()) run.submittedDocument = doc
                if (run.confirmDeadline == 0L) run.confirmDeadline = now + (run.rule?.confirmation?.timeoutMs ?: DEFAULT_CONFIRM_TIMEOUT_MS)
                updatePhase(
                    run,
                    GatePhase.Confirming,
                    if (run.manual) "请按页面提示手动完成确认…" else "页面出现访问确认，正在等待确认生效…",
                )
                if (!run.manual && now > run.confirmDeadline) {
                    val message = run.rule?.confirmation?.message ?: "站点确认未自动完成，请重试"
                    finishRun(run, GateOutcome.failure(GateErrorKind.CONFIRM_REQUIRED, message, actualUrl))
                }
            }
            "READY", "NO_GATE" -> {
                if (name == "READY" || name == "NO_GATE" || name.startsWith("READY:")) handleReadyState(run, view, actualUrl, state)
            }
            else -> {
                if (name.startsWith("READY:")) {
                    handleReadyState(run, view, actualUrl, state)
                    return
                }
                run.stableKey = ""
                updatePhase(
                    run,
                    GatePhase.Verifying,
                    if (run.manual) "等待页面加载就绪…" else "正在等待验证页面加载完成…",
                )
            }
        }
    }

    private fun handleReadyState(run: Run, view: WebView, actualUrl: String, state: JSONObject?) {
        val name = state?.optString("state").orEmpty()
        val documentKey = state?.optString("document").orEmpty()
        val stateUrl = state?.optString("url").orEmpty()
        val finalDoc = isFinalDocument(run, actualUrl) &&
            (stateUrl.isBlank() || isFinalDocument(run, stateUrl))
        val cookieReady = cookiesSatisfied(run, actualUrl)
        if (!finalDoc || (name == "READY" && documentKey.isEmpty())) {
            run.stableKey = ""
            updatePhase(
                run,
                GatePhase.Verifying,
                if (run.manual) "等待进入目标站点最终页面…" else "正在等待目标站点最终页面…",
            )
            return
        }
        if (!cookieReady) {
            run.stableKey = ""
            val nowMissing = SystemClock.elapsedRealtime()
            if (run.manual) {
                updatePhase(run, GatePhase.Verifying, "等待站点写入 Cookie…")
            } else {
                if (run.cookieMissingSince == 0L) run.cookieMissingSince = nowMissing
                if (run.requiredCookies.isNotEmpty() && nowMissing - run.cookieMissingSince >= 8_000L) {
                    val message = run.rule?.confirmation?.message ?: "站点会话 Cookie 未写入，请重试"
                    finishRun(run, GateOutcome.failure(GateErrorKind.CONFIRM_REQUIRED, message, actualUrl))
                    return
                }
                updatePhase(run, GatePhase.Verifying, "等待站点写入过门会话 Cookie…")
            }
            return
        }
        run.cookieMissingSince = 0L
        val key = "${documentKey.ifBlank { name }}|$actualUrl"
        val now = SystemClock.elapsedRealtime()
        if (run.stableKey != key) {
            run.stableKey = key
            run.stableSince = now
            if (run.manual) {
                manualStreak = 1
                updatePhase(run, GatePhase.Verifying, "页面已就绪，正在保存站点 Cookie（1/2）…")
            }
        }
        val elapsedStable = now - run.stableSince
        if (run.manual) {
            if (run.stableKey == key && elapsedStable >= 300L) {
                manualStreak = maxOf(manualStreak, 2)
                updatePhase(run, GatePhase.Verifying, "页面已就绪，正在保存站点 Cookie（2/2）…")
                finishRun(run, GateOutcome.success("手动验证完成，已保存站点 Cookie", actualUrl))
            }
            return
        }
        if (elapsedStable >= 500L) {
            if (run.captureHtml) {
                if (!run.htmlRequested) {
                    run.htmlRequested = true
                    view.evaluateJavascript(
                        "(function(){try{return document.documentElement?document.documentElement.outerHTML:''}catch(e){return ''}})()",
                    ) { raw ->
                        if (run.finished) return@evaluateJavascript
                        val html = decodeJsString(raw)
                        if (html.isBlank()) {
                            finishRun(
                                run,
                                GateOutcome.failure(GateErrorKind.NETWORK, "浏览器过门后未取到页面内容，请稍后重试", actualUrl),
                            )
                        } else {
                            run.capturedHtml = html
                            finishRun(run, GateOutcome.success("浏览器过门完成", actualUrl, html))
                        }
                    }
                }
            } else {
                finishRun(run, GateOutcome.success("过门成功：已验证页面并取得会话 Cookie", actualUrl))
            }
            return
        }
        updatePhase(run, GatePhase.Verifying, "验证页面已稳定，正在确认会话…")
    }

    private fun isFinalDocument(run: Run, url: String): Boolean {
        if (url.isBlank()) return false
        if (!GateTransportPolicy.isHttps(url)) return false
        val host = hostOf(url)
        val rule = run.rule
        if (rule != null) return GateRuleRegistry.hostMatches(host, rule.host)
        return GateChallengePolicy.normalizedChallengeAddress(url) == run.finalAddress
    }

    private fun cookiesSatisfied(run: Run, url: String): Boolean {
        val header = slotCookieHeader(run.slot, url)
        val stored = cookieStore.cookieHeaderFor(run.targetUrl)
        val combined = if (header.isBlank()) stored else if (stored.isBlank()) header else "$header; $stored"
        if (run.requiredCookies.isNotEmpty()) {
            return com.hzs.mo.domain.gate.GateCookieCodec.hasAllCookies(combined, run.requiredCookies)
        }
        if (!run.requireAnyCookie) return true
        return header.trim().isNotEmpty() || stored.trim().isNotEmpty()
    }

    private fun hasStoredCookie(url: String, rule: GateSiteRule?): Boolean {
        val header = cookieStore.cookieHeaderFor(url)
        val required = rule?.confirmation?.requiredCookies.orEmpty()
        if (required.isNotEmpty()) return com.hzs.mo.domain.gate.GateCookieCodec.hasAllCookies(header, required)
        if (rule?.requireAnyCookie == true || rule?.confirmation != null) return header.trim().isNotEmpty()
        return header.trim().isNotEmpty() || runCatching { CookieManager.getInstance().getCookie(url).orEmpty() }.getOrDefault("").trim().isNotEmpty()
    }

    private fun slotCookieHeader(slot: Slot, url: String): String =
        runCatching { slot.cookieManager.getCookie(url).orEmpty() }.getOrDefault("")

    private fun activeElapsedMs(run: Run, now: Long): Long {
        val pausedNow = if (run.pausedAt > 0L) now - run.pausedAt else 0L
        return now - run.startedAt - run.pausedTotal - pausedNow
    }

    private fun isActivityForeground(): Boolean {
        val owner = activity as? LifecycleOwner
        if (owner != null) {
            return runCatching { owner.lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED) }.getOrDefault(true)
        }
        return !activity.isFinishing && runCatching { activity.window?.decorView?.windowVisibility == WebView.VISIBLE }.getOrDefault(true)
    }

    private fun updatePhase(run: Run, phase: GatePhase, message: String) {
        if (run.finished) return
        if (run.lastPhase == phase && phase != GatePhase.Challenge) return
        run.lastPhase = phase
        run.onUpdate(phase, message)
    }

    private fun completeRequest(request: AutoRequest, outcome: GateOutcome) {
        request.onUpdate(if (outcome.ok) GatePhase.Ready else GatePhase.Failed, outcome.message)
        val listeners = request.listeners.toList()
        request.listeners.clear()
        listeners.forEach { runCatching { it(outcome) } }
    }

    private fun finishRun(run: Run, outcome: GateOutcome) {
        if (run.finished) return
        run.finished = true
        if (run.manual) {
            if (currentManualRun === run) currentManualRun = null
        } else {
            if (currentRun === run) currentRun = null
        }
        runStartedAt.remove(runStartedAtKey(run))
        var finalOutcome = outcome
        if (outcome.ok) {
            val actualUrl = run.lastUrl.ifBlank { run.targetUrl }
            val header = slotCookieHeader(run.slot, actualUrl)
            if (header.isNotBlank()) cookieStore.harvestHeader(run.targetUrl, header)
            runCatching { run.slot.cookieManager.flush() }
            runCatching { CookieManager.getInstance().flush() }
            if (run.manual) {
                markVerifiedHost(manualTargetHost)
            } else {
                val host = run.host
                markVerifiedHost(host)
            }
            val mergedCookie = cookieStore.cookieHeaderFor(run.targetUrl).ifBlank { header }
            finalOutcome = outcome.copy(
                finalUrl = outcome.finalUrl.ifBlank { actualUrl },
                cookieHeader = outcome.cookieHeader.ifBlank { mergedCookie },
            )
        }
        if (run.manual) {
            manualActive = false
            manualFinished = null
            manualUpdate = null
            manualAttachedAtTop = false
            applyHidden(run.slot)
            attachSlot(run.slot, atTop = false)
            runCatching { run.slot.view.loadUrl("about:blank") }
            run.onUpdate(if (finalOutcome.ok) GatePhase.Ready else GatePhase.Failed, finalOutcome.message)
            val callback = run.onManualFinished
            releaseSlotIfIdle(run.slot)
            callback?.invoke(finalOutcome.ok, finalOutcome.message)
            pumpQueue()
            return
        }
        val request = run.request
        releaseSlotIfIdle(run.slot)
        if (request != null) completeRequest(request, finalOutcome)
        pumpQueue()
    }

    private fun failAllPending(kind: GateErrorKind, message: String) {
        val outcome = GateOutcome.failure(kind, message)
        val active = currentRun
        if (active != null && !active.finished) {
            active.finished = true
            currentRun = null
            runStartedAt.remove(runStartedAtKey(active))
            active.request?.let { completeRequest(it, outcome) }
            releaseSlotIfIdle(active.slot)
        }
        while (pendingRequests.isNotEmpty()) {
            completeRequest(pendingRequests.pollFirst()!!, outcome)
        }
    }

    private fun cancelAllForNewUiRequest() {
        failAllPending(GateErrorKind.CANCELLED, "已被新的过门请求替换")
        if (currentManualRun != null || manualActive) finishManualFromQueue()
    }

    // ---- 验证文档轮询辅助 ----

    private fun markVerifiedHost(host: String) {
        val normalized = host.trim().lowercase(Locale.ROOT)
        if (normalized.isBlank()) return
        verifiedHosts[normalized] = SystemClock.elapsedRealtime()
        runCatching { verifiedStore?.markVerified(normalized) }
    }

    fun isVerified(url: String): Boolean {
        val address = GateChallengePolicy.normalizedChallengeAddress(url) ?: return false
        val host = hostOf(address)
        val at = verifiedHosts[host]
        val sessionFresh = at != null && SystemClock.elapsedRealtime() - at <= GateTargets.VERIFIED_TTL_MS
        val persistedFresh = verifiedStore?.isValid(host) == true
        return (sessionFresh || persistedFresh) && hasStoredCookie(address, GateRuleRegistry.ruleFor(host))
    }

    /** 按 host 清除 Cookie 与过门账本；设置页「清除凭据」调用。 */
    fun clearHostCookies(host: String) {
        val normalized = GateCredentialHost.normalize(host)
        if (normalized.isBlank()) return
        verifiedHosts.keys.filter { it == normalized || GateRuleRegistry.hostMatches(it, normalized) }.forEach { verifiedHosts.remove(it) }
        cookieStore.clearHost(normalized)
        val bucket = GateRuleRegistry.bucketFor(normalized)
        val ruleHosts = LinkedHashSet<String>()
        ruleHosts.add(normalized)
        ruleHosts.add(bucket)
        GateRuleRegistry.rules.filter {
            GateRuleRegistry.hostMatches(normalized, it.host) || GateRuleRegistry.hostMatches(it.host, normalized) || it.bucket == bucket
        }.forEach { ruleHosts.add(it.host) }
        for (target in ruleHosts) clearGlobalCookiesForHost(target)
        for (slot in slots.values.filter { it.bucket == bucket }) {
            runCatching { slot.cookieManager.removeAllCookies(null) }
            runCatching { slot.cookieManager.flush() }
        }
        if (profileSupported) {
            runCatching {
                val profile = ProfileStore.getInstance().getProfile(profileName(bucket))
                profile?.cookieManager?.removeAllCookies(null)
                profile?.cookieManager?.flush()
            }
        }
        runCatching { CookieManager.getInstance().flush() }
        // 若当前正在为这个站点过门，取消它，避免把旧 Cookie 写回账本。
        currentRun?.let { run ->
            if (run.host == normalized || GateRuleRegistry.hostMatches(run.host, normalized)) {
                finishRun(run, GateOutcome.failure(GateErrorKind.CANCELLED, "站点凭据已被清除"))
            }
        }
    }

    private fun clearGlobalCookiesForHost(host: String) {
        runCatching {
            val url = "https://$host/"
            val cookie = CookieManager.getInstance().getCookie(url).orEmpty()
            cookie.split(';').forEach { part ->
                val name = part.substringBefore('=').trim()
                if (name.isNotEmpty()) {
                    CookieManager.getInstance().setCookie(url, "$name=; Max-Age=0; Path=/")
                }
            }
            CookieManager.getInstance().flush()
        }
    }

    /** 清除全部站点凭据对应的 WebView Cookie（账本由 GateHostStore.clearAll 负责）。 */
    fun clearAllCookies() {
        verifiedHosts.clear()
        cookieStore.clearAll()
        failAllPending(GateErrorKind.CANCELLED, "站点凭据已被清除")
        if (currentManualRun != null || manualActive) finishManualFromQueue()
        for (slot in slots.values.toList()) {
            runCatching { slot.cookieManager.removeAllCookies(null) }
            runCatching { slot.cookieManager.flush() }
        }
        if (profileSupported) {
            val names = LinkedHashSet<String>()
            GateRuleRegistry.rules.forEach { names.add(profileName(it.bucket)) }
            slots.keys.forEach { names.add(profileName(it)) }
            for (name in names) {
                runCatching { ProfileStore.getInstance().deleteProfile(name) }
            }
        }
        runCatching { CookieManager.getInstance().removeAllCookies(null) }
        runCatching { CookieManager.getInstance().flush() }
    }

    private fun clearLegacyOtherBuckets(currentBucket: String) {
        val hosts = LinkedHashSet<String>()
        GateRuleRegistry.rules.forEach { hosts.add(it.host) }
        for (host in hosts) {
            if (GateRuleRegistry.bucketFor(host) != currentBucket) clearGlobalCookiesForHost(host)
        }
    }

    fun release() {
        manualActive = false
        manualFinished = null
        manualUpdate = null
        currentRun?.finished = true
        currentRun = null
        currentManualRun?.finished = true
        currentManualRun = null
        while (pendingRequests.isNotEmpty()) pendingRequests.pollFirst()!!.listeners.clear()
        handler.removeCallbacksAndMessages(null)
        for (slot in slots.values.toList()) destroySlot(slot)
        slots.clear()
        GateRuntimeBridge.detachBrowser(this)
        GateRuntimeBridge.detachCookiesIfSame(cookieStore)
    }

    // ---- 文档开始注入 + Turnstile 合成触摸（Hentai-Park BrowserChallengeInput 端口） ----

    private fun installDocumentStartChallengeScript(view: WebView) {
        if (WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)) {
            runCatching {
                WebViewCompat.addDocumentStartJavaScript(view, GateChallengeScripts.CHALLENGE_INPUT_SCRIPT, setOf("*"))
            }
            runCatching {
                WebViewCompat.addDocumentStartJavaScript(view, GateChallengeScripts.CONFIRMATION_SCRIPT, setOf("*"))
            }
        }
    }

    private fun refreshChallengeInput(view: WebView) {
        if (!WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)) {
            runCatching { view.evaluateJavascript(GateChallengeScripts.CHALLENGE_INPUT_SCRIPT, null) }
            runCatching { view.evaluateJavascript(GateChallengeScripts.CONFIRMATION_SCRIPT, null) }
        }
    }

    private fun observeChallengeInput(view: WebView, pageUrl: String, run: Run) {
        val documentAddress = GateChallengePolicy.normalizedChallengeAddress(pageUrl) ?: return
        if (documentAddress != run.finalAddress) return
        val observerId = run.challengeObserverId
        val deadline = SystemClock.elapsedRealtime() + 60_000L
        fun sameDocument(): Boolean {
            if (run.finished || run !== currentRun) return false
            if (run.challengeObserverId != observerId) return false
            val current = GateChallengePolicy.normalizedChallengeAddress(view.url) ?: return false
            return current == documentAddress
        }
        fun valid(): Boolean = sameDocument() && view.isAttachedToWindow && view.isShown
        fun attempt() {
            if (!sameDocument() || SystemClock.elapsedRealtime() >= deadline) return
            if (!valid()) {
                handler.postDelayed({ attempt() }, 1000L)
                return
            }
            val currentUrl = view.url ?: return
            val width = view.width
            val height = view.height
            if (width <= 0 || height <= 0) {
                handler.postDelayed({ attempt() }, 1000L)
                return
            }
            val started = SystemClock.uptimeMillis()
            view.evaluateJavascript(GateChallengeScripts.CHALLENGE_SNAPSHOT_PROBE_SCRIPT) { raw ->
                val first = parseJsonObject(raw)
                val token = first?.optString("token").orEmpty()
                if (token.isNotEmpty() && token.length <= 160 && valid() && view.url == currentUrl) {
                    val quoted = JSONObject.quote(token)
                    view.evaluateJavascript(
                        "JSON.stringify(window.__momChallengeInput?.snapshot($quoted, true) || null)"
                    ) { encoded ->
                        if (run.finished || run !== currentRun) return@evaluateJavascript
                        val data = parseJsonObject(encoded) ?: return@evaluateJavascript
                        val frameUrl = data.optString("frame")
                        val vw = data.optDouble("width", Double.NaN)
                        val vh = data.optDouble("height", Double.NaN)
                        val x = data.optDouble("x", Double.NaN)
                        val y = data.optDouble("y", Double.NaN)
                        val ok = GateChallengePolicy.canDispatchSyntheticTouch(
                            token = data.optString("token"),
                            expectedToken = token,
                            snapshotUrl = data.optString("url"),
                            currentUrl = currentUrl,
                            frameUrl = frameUrl,
                            viewWidth = width,
                            viewHeight = height,
                            expectedViewWidth = view.width,
                            expectedViewHeight = view.height,
                            x = x,
                            y = y,
                            pageWidth = vw,
                            pageHeight = vh,
                            elapsedMs = SystemClock.uptimeMillis() - started,
                            attachedAndShown = valid(),
                            sameDocument = sameDocument() && view.url == currentUrl,
                        )
                        if (!ok) return@evaluateJavascript
                        val scale = width / vw
                        val px = (x * scale).toFloat()
                        val py = (y * scale).toFloat()
                        val time = SystemClock.uptimeMillis()
                        var down = false
                        try {
                            down = dispatchTouch(view, time, MotionEvent.ACTION_DOWN, px, py)
                            dispatchTouch(view, time, MotionEvent.ACTION_UP, px, py)
                            down = false
                            updatePhase(run, GatePhase.Challenge, "已向 Turnstile 控件发送确认点击，等待验证结果…")
                        } finally {
                            if (down) dispatchTouch(view, time, MotionEvent.ACTION_CANCEL, px, py)
                        }
                    }
                }
                if (sameDocument()) handler.postDelayed({ attempt() }, 1000L)
            }
        }
        handler.postDelayed({ attempt() }, 1500L)
    }

    private fun dispatchTouch(view: WebView, start: Long, action: Int, x: Float, y: Float): Boolean {
        val event = MotionEvent.obtain(start, SystemClock.uptimeMillis(), action, x, y, 0)
        event.source = InputDevice.SOURCE_TOUCHSCREEN
        return try {
            view.dispatchTouchEvent(event)
        } finally {
            event.recycle()
        }
    }

    private fun parseJsonObject(raw: String?): JSONObject? {
        val text = raw?.trim().orEmpty()
        if (text.isEmpty() || text == "null" || text == "false") return null
        val value = runCatching { JSONTokener(text).nextValue() }.getOrNull()
        val jsonText = when (value) {
            is String -> value
            is JSONObject -> value.toString()
            else -> return null
        }
        return runCatching { JSONObject(jsonText) }.getOrNull()
    }

    private fun decodeJsString(raw: String?): String {
        val text = raw?.trim().orEmpty()
        if (text.isEmpty() || text == "null") return ""
        val value = runCatching { JSONTokener(text).nextValue() }.getOrNull()
        return value as? String ?: text
    }

    private fun loadHeaders(): Map<String, String> = mapOf("Accept-Language" to "zh-CN,zh;q=0.9,en;q=0.6")

    private fun hostOf(url: String): String =
        runCatching { URI(url).host }.getOrNull()?.lowercase(Locale.ROOT)
            ?: runCatching { Uri.parse(url).host }.getOrNull()?.lowercase(Locale.ROOT).orEmpty()

    private fun profileName(bucket: String): String =
        "mom_gate_" + bucket.replace(Regex("[^a-z0-9_]"), "_")

    private object GateCredentialHost {
        fun normalize(host: String): String = host.trim().lowercase(Locale.ROOT).trimEnd('.')
    }

    private companion object {
        const val MAX_WEBVIEW_CACHE = 3
        const val SLOT_IDLE_MS = 30_000L
        const val AUTO_BUDGET_MS = 55_000L
        const val MANUAL_BUDGET_MS = 180_000L
        const val MAX_FOREGROUND_PAUSE_MS = 300_000L
        const val DEFAULT_CONFIRM_TIMEOUT_MS = 18_000L
        const val MOBILE_CHROME_UA =
            "Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) " +
                "Chrome/131.0.0.0 Mobile Safari/537.36"
    }
}