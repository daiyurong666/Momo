package com.hzs.mo.ui.host

import android.content.ComponentCallbacks2
import android.content.Context
import android.provider.Settings
import android.util.Log
import android.view.Surface
import com.hzs.mo.domain.model.ShellAppearance
import com.hzs.mo.domain.model.ShellTab
import com.hzs.mo.ui.discover.DiscoverViewModel
import com.hzs.mo.ui.flash.FlashUiState
import com.hzs.mo.ui.settings.SettingsUiState
import com.hzs.mo.ui.subscription.SubscriptionViewModel
import com.hzs.mo.ui.shell.ShellUiState
import me.ktiays.uiui.UiUiHostView
import java.util.Locale

/**
 * UI 层的 UiUi 宿主适配器：
 *  - 创建 ShellHostView（UiUiHostView 的子类）并实现其 HostDelegate，把 Surface / 触摸 / 环境变化原样转发给 native；
 *  - 把 ShellUiState 单向映射到 UiUi 的外观（UserInterfaceStyle）与底栏选中 tab；
 *  - 把状态栏样式、导航栏自动隐藏等 UiUi 回调转给主线程监听器，由 MainActivity 操作 WindowInsetsController；
 *  - 把 native 底栏的选中回调（tabSelectedListener）与快闪页用户事件（flashEventListener）转给 MainActivity；
 *  - 把 FlashUiState 单向映射到 native 快闪页（setFlashState / setFlashThumbnail），并把 FlashPlayerController
 *    产出的视频帧（presentFlashFrame）与视频尺寸（setFlashVideoSize）直送 native。
 *
 * native 库 libUiUiShell.so 的加载在 UiUiNative 的静态块里完成（首次触碰该类即加载）。
 */
class UiUiShellHost(private val context: Context) : UiUiHostView.HostDelegate {

    val view: ShellHostView = ShellHostView(context, this)

    /** UiUi StatusBarStyle：0 = Default，1 = LightContent（深色背景），2 = DarkContent（浅色背景）。 */
    var statusBarStyleListener: (Int) -> Unit = {}

    var homeIndicatorListener: (Boolean) -> Unit = {}

    /** 发现封面单张就绪：按缓存路径直推 native ImageView，不重建整页。 */
    fun updateDiscoverCover(path: String) {
        if (nativeHandle == 0L || path.isBlank()) return
        val perf = perfStart()
        UiUiNative.updateDiscoverCover(nativeHandle, path)
        perfEnd(7, "updateDiscoverCover", perf)
    }

    /** 订阅封面单张就绪：按缓存路径异步解码并贴到占位图，不重建整页。 */
    fun updateSubscriptionCover(path: String) {
        if (nativeHandle == 0L || path.isBlank()) return
        val perf = perfStart()
        UiUiNative.updateSubscriptionCover(nativeHandle, path)
        perfEnd(7, "updateSubscriptionCover", perf)
    }

    /** native 底栏上报的点按：0..4（见 ShellTab.ordinal）。必须在 start() 之前绑定。 */
    var tabSelectedListener: (Int) -> Unit = {}

    /** native 快闪页上报的用户事件（active|i / refresh / mute / …，见 ShellHostView 注释）。 */
    var flashEventListener: (String) -> Unit = {}

    /** native 设置页上报的用户事件（set|key|value / taskScan / backupExport / …）。 */
    var settingsEventListener: (String) -> Unit = {}

    /** native 发现页上报的用户事件（module|id / moduleClose / gate）。 */
    var discoverEventListener: (String) -> Unit = {}

    /** native 订阅页上报的用户事件（import / gate / refresh / select|kind|id / delete|kind|id / selectClear）。 */
    var subscriptionEventListener: (String) -> Unit = {}

    /** 启动文件夹权限弹窗事件：open（去系统授权）/ later（稍后再说）。 */
    var storagePermissionEventListener: (String) -> Unit = {}

    private var nativeHandle: Long = 0L
    private var renderedAppearance: ShellAppearance? = null
    private var renderedDynamicBackground: Pair<Boolean, String>? = null
    private var renderedTab: ShellTab? = null
    private var renderedFlashPayload: String? = null
    private var renderedFlashState: FlashUiState? = null
    private var renderedSettingsPayload: String? = null
    private var renderedSettingsState: SettingsUiState? = null
    private var renderedDiscoverPayload: String? = null
    private var renderedSubscriptionPayload: String? = null
    private val pushedThumbIds = HashSet<Int>()
    private val perfLogTimes = LongArray(8)

    /** 主线程 UI 重建耗时 ≥ 8ms 时写入 render.log（同一操作 500ms 内只记一条，避免刷屏）。 */
    private fun perfStart(): Long = System.nanoTime()

    private fun perfEnd(slot: Int, op: String, startNanos: Long, extra: String = "") {
        val ms = (System.nanoTime() - startNanos) / 1_000_000.0
        if (ms < 8.0) return
        val now = System.nanoTime()
        if (perfLogTimes[slot] != 0L && now - perfLogTimes[slot] < 500_000_000L) return
        perfLogTimes[slot] = now
        val extraText = if (extra.isEmpty()) "" else " $extra"
        view.logPerformance("op=$op ms=${String.format(Locale.US, "%.2f", ms)}$extraText")
    }

    init {
        view.tabSelectedListener = { index -> tabSelectedListener(index) }
        view.flashEventListener = { event -> flashEventListener(event) }
        view.settingsEventListener = { event -> settingsEventListener(event) }
        view.discoverEventListener = { event -> discoverEventListener(event) }
        view.subscriptionEventListener = { event -> subscriptionEventListener(event) }
        view.storagePermissionEventListener = { event -> storagePermissionEventListener(event) }
        view.textInputEventSender = { kind, text, arg0, arg1 ->
            val handle = nativeHandle
            if (handle != 0L) {
                UiUiNative.nativeTextInputEvent(handle, kind, text, arg0, arg1)
            }
        }
    }

    /** 创建 native 会话并交给 ShellHostView；之后由 UiUiHostView 驱动每帧 tick。 */
    fun start() {
        if (nativeHandle != 0L) return
        // 先写入折叠屏与系统字体缩放（handle=0 只更新 native 全局令牌），保证 createSession 时
        // 首批 Label 创建字体就已经乘上 Configuration.fontScale。
        pushLayoutEnvironment(0L)
        // 第一次调用会触发 UiUiNative 类初始化 → System.loadLibrary("UiUiShell") → JNI_OnLoad。
        nativeHandle = UiUiNative.createSession(view)
        if (nativeHandle == 0L) {
            // 句柄为 0 表示 AndroidHost::create 失败（通常是设备无法创建带 surface 扩展的 Vulkan 设备）。
            // 不抛异常：界面会停留在系统窗口背景，logcat 里可按 "UiUiShell" 过滤到此条。
            Log.e(TAG, "UiUiNative.createSession failed: AndroidHost/Vulkan device unavailable, shell stays blank")
            return
        }
        // 新会话的 native 状态是默认值（跟随系统外观、第一个 tab、空的快闪页）；清掉缓存以便下一次 render 全量下发。
        renderedAppearance = null
        renderedDynamicBackground = null
        renderedTab = null
        renderedFlashPayload = null
        renderedFlashState = null
        renderedSettingsPayload = null
        renderedSettingsState = null
        renderedDiscoverPayload = null
        renderedSubscriptionPayload = null
        pushedThumbIds.clear()
        view.setNativeHandle(nativeHandle)
        refreshLayoutEnvironment()
        refreshMotionEnvironment()
    }

    /** Android「移除动画/动画时长缩放 0」对应 iOS accessibilityReduceMotion。 */
    fun refreshMotionEnvironment() {
        if (nativeHandle == 0L) return
        val animatorScale = runCatching {
            Settings.Global.getFloat(context.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1.0f)
        }.getOrDefault(1.0f)
        UiUiNative.setReduceMotion(nativeHandle, !(animatorScale > 0.0f))
    }

    /** 上报折叠屏硬件与系统字体缩放；UiUiShell native 侧据此选择 Phone/Foldable/Pad 分档表。 */
    fun refreshLayoutEnvironment() {
        if (nativeHandle == 0L) return
        pushLayoutEnvironment(nativeHandle)
    }

    private fun pushLayoutEnvironment(handle: Long) {
        val pm = context.packageManager
        val foldable = pm.hasSystemFeature("android.hardware.sensor.hinge_angle") ||
            pm.hasSystemFeature("android.hardware.screen.foldable") ||
            pm.hasSystemFeature("com.samsung.android.hardware.sensor.hinge_angle")
        val fontScale = context.resources.configuration.fontScale.toDouble().coerceIn(0.85, 1.60)
        UiUiNative.setLayoutEnvironment(handle, foldable, fontScale)
    }

    /**
     * 回到前台（从系统权限设置页/系统弹窗/后台返回）：
     *  - 若 Surface 已存在但尚未 attach（surfaceCreated 早于 nativeHandle 或返回时未触发重建），立即补挂；
     *  - 已 attach 时请求一次重绘并重置 Choreographer 帧回调，避免离开前台后停帧黑屏。
     */
    fun onAppResumed() {
        if (nativeHandle == 0L) return
        refreshMotionEnvironment()
        view.resumeRendering()
    }

    /** 兼容旧调用：只上报设备当前刷新率，不强制拉高；回退阶梯由 setRefreshRatePlan 传入。 */
    fun setPreferredRefreshRate(hz: Float) {
        if (!(hz.isFinite() && hz > 0f)) return
        view.setPreferredRefreshRate(hz)
        if (nativeHandle != 0L) {
            UiUiNative.setDisplayRefreshRate(nativeHandle, hz.toDouble())
        }
    }

    /**
     * 设备当前显示刷新率 + 设备支持的降档阶梯：native 默认按设备实际模式渲染，
     * 仅当连续 2 个 2 秒窗口出现掉帧/超预算时才逐级降档（如 120 → 90 → 60）。
     */
    fun setRefreshRatePlan(displayHz: Float, fallbackRates: FloatArray) {
        if (!(displayHz.isFinite() && displayHz > 0f)) return
        view.setPreferredRefreshRate(displayHz)
        if (nativeHandle != 0L) {
            UiUiNative.setRefreshFallbackRates(
                nativeHandle,
                fallbackRates.filter { it.isFinite() && it > 0f }.map { it.toDouble() }.toDoubleArray(),
            )
            UiUiNative.setDisplayRefreshRate(nativeHandle, displayHz.toDouble())
        }
    }

    /** native 当前自适应渲染目标刷新率（Hz）；用于同步 Surface.setFrameRate。 */
    fun currentRenderRefreshRate(): Float {
        if (nativeHandle == 0L) return 0f
        val hz = UiUiNative.getEffectiveRefreshRate(nativeHandle)
        return if (hz.isFinite() && hz > 0.0) hz.toFloat() else 0f
    }

    /** 只更新 SurfaceView 的帧率提示（不改 native 已决定的自适应目标）。 */
    fun setSurfaceRefreshRate(hz: Float) {
        if (!(hz.isFinite() && hz > 0f)) return
        view.setPreferredRefreshRate(hz)
    }

    /** UDF 下游：状态 → UiUi。每个字段各自去重，值未变化时不重复下发。 */
    fun render(state: ShellUiState) {
        if (nativeHandle == 0L) return
        val perf = perfStart()
        if (state.appearance != renderedAppearance) {
            renderedAppearance = state.appearance
            UiUiNative.setAppearance(nativeHandle, state.appearance.toNativeAppearance())
        }
        if (state.selectedTab != renderedTab) {
            renderedTab = state.selectedTab
            UiUiNative.setSelectedTab(nativeHandle, state.selectedTab.ordinal)
        }
        perfEnd(0, "setShell", perf, "tab=${state.selectedTab.ordinal}")
    }

    /** UDF 下游（设置 → 外观）：动态背景开关与风格，原地更新 Shell 根画布，不重建业务页。 */
    fun setDynamicBackground(enabled: Boolean, style: String) {
        if (nativeHandle == 0L) return
        val normalized = style.takeIf { it in setOf("flowingGradient", "iridescence", "northernLights") } ?: "flowingGradient"
        val next = enabled to normalized
        if (renderedDynamicBackground == next) return
        renderedDynamicBackground = next
        UiUiNative.setDynamicBackground(nativeHandle, enabled, normalized)
    }

    /** UDF 下游（快闪页）：FlashUiState → UiUiNative.setFlashState / setFlashThumbnail。仅主线程调用。 */
    fun renderFlash(state: FlashUiState) {
        val perf = perfStart()
        renderFlashInner(state)
        perfEnd(1, "setFlash", perf, "items=${state.items.size}")
    }

    private fun renderFlashInner(state: FlashUiState) {
        if (nativeHandle == 0L) return
        val previous = renderedFlashState
        if (previous != null) {
            val progressChanged = isProgressOnlyChange(previous, state)
            val searchInputChanged = previous.search.input != state.search.input
            // 第四十六轮：除进度三字段、缩略图与搜索框文字外完全相同时，不再序列化整包 payload。
            val noStructuralChange = previous.copy(
                positionMs = state.positionMs,
                durationMs = state.durationMs,
                isPaused = state.isPaused,
                thumbnails = state.thumbnails,
                search = state.search.copy(input = previous.search.input),
            ) == state
            if (noStructuralChange) {
                renderedFlashState = state
                if (progressChanged) {
                    UiUiNative.setFlashProgress(nativeHandle, state.positionMs, state.durationMs, state.isPaused)
                }
                if (searchInputChanged) {
                    UiUiNative.setFlashSearchInput(nativeHandle, state.search.input)
                }
                pushNewThumbnails(state)
                return
            }
        }
        val payload = state.toNativePayload()
        if (payload != renderedFlashPayload) {
            renderedFlashPayload = payload
            UiUiNative.setFlashState(nativeHandle, payload)
        }
        renderedFlashState = state
        pushNewThumbnails(state)
    }

    /** 播放进度三字段是否变化；仅用于决定是否走 setFlashProgress 直推。 */
    private fun isProgressOnlyChange(previous: FlashUiState, next: FlashUiState): Boolean =
        previous.positionMs != next.positionMs ||
            previous.durationMs != next.durationMs ||
            previous.isPaused != next.isPaused

    private fun pushNewThumbnails(state: FlashUiState) {
        // 缩略图去重：同一 itemId 只推一次（native 侧按 itemId 永久缓存，重建 cell 时自动回填）。
        for ((itemId, bytes) in state.thumbnails) {
            if (bytes.isNotEmpty() && pushedThumbIds.add(itemId)) {
                UiUiNative.setFlashThumbnail(nativeHandle, itemId, bytes)
            }
        }
    }

    /** UDF 下游（设置页）：SettingsUiState → UiUiNative.setSettingsState。按整包 payload 去重，仅主线程调用。 */
    fun renderSettings(state: SettingsUiState) {
        val perf = perfStart()
        renderSettingsInner(state)
        perfEnd(2, "setSettings", perf)
    }

    private fun renderSettingsInner(state: SettingsUiState) {
        if (nativeHandle == 0L) return
        val previous = renderedSettingsState
        if (previous != null && SettingsProgressUpdate.isProgressOnly(previous, state)) {
            // 下载进度按块回流：只原地刷新更新 Sheet 的进度文案，不序列化整包、不重建设置页玻璃视图树。
            renderedSettingsState = state
            renderedSettingsPayload = null
            UiUiNative.setSettingsProgress(nativeHandle, state.updateProgress.coerceIn(0, 100))
            return
        }
        val payload = state.toNativePayload()
        if (payload != renderedSettingsPayload) {
            renderedSettingsPayload = payload
            UiUiNative.setSettingsState(nativeHandle, payload)
        }
        renderedSettingsState = state
    }

    /** 视频帧直送（约 20fps；主线程，来自 FlashPlayerController 的 onFrame）。 */
    fun pushFlashFrame(itemId: Int, width: Int, height: Int, rgbaBottomUp: ByteArray) {
        if (nativeHandle == 0L) return
        val perf = perfStart()
        UiUiNative.presentFlashFrame(nativeHandle, itemId, width, height, rgbaBottomUp)
        perfEnd(5, "presentFlashFrame", perf, "bytes=${rgbaBottomUp.size}")
    }

    /** 视频原始像素尺寸直送（主线程，来自 MediaPlayer onPrepared / onVideoSizeChanged）。 */
    fun pushFlashVideoSize(itemId: Int, width: Int, height: Int) {
        if (nativeHandle == 0L) return
        UiUiNative.setFlashVideoSize(nativeHandle, itemId, width, height)
    }

    /** 识图/搜索图片直送（主线程，来自 FlashViewModel.imageListener；空数组=移除该 key）。 */
    fun pushFlashImage(key: String, bytes: ByteArray) {
        if (nativeHandle == 0L) return
        UiUiNative.presentFlashImage(nativeHandle, key, bytes)
    }

    /** ONE 播放器视频帧直送（RGBA 自下而上，主线程，来自 DiscoverViewModel.oneFrameListener）。 */
    fun pushDiscoverFrame(width: Int, height: Int, rgbaBottomUp: ByteArray) {
        if (nativeHandle == 0L) return
        val perf = perfStart()
        UiUiNative.presentDiscoverFrame(nativeHandle, width, height, rgbaBottomUp)
        perfEnd(6, "presentDiscoverFrame", perf, "bytes=${rgbaBottomUp.size}")
    }

    /** ONE 播放器进度/暂停直推（4Hz，主线程，来自 DiscoverViewModel.oneProgressListener）。 */
    fun pushDiscoverProgress(positionMs: Long, durationMs: Long, paused: Boolean) {
        if (nativeHandle == 0L) return
        UiUiNative.setDiscoverOneProgress(nativeHandle, positionMs, durationMs, paused)
    }

    /** 第六十四轮：订阅页内置 Hub/BOX 播放器 RGBA 帧直送（主线程但来自 GL 读回，不经过 StateFlow）。 */
    fun pushSubscriptionFrame(width: Int, height: Int, rgbaBottomUp: ByteArray) {
        if (nativeHandle == 0L) return
        UiUiNative.presentSubscriptionFrame(nativeHandle, width, height, rgbaBottomUp)
    }

    /** 第六十四轮：订阅页内置 Hub/BOX 播放器进度/暂停直推（不重设整页状态）。 */
    fun pushSubscriptionProgress(positionMs: Long, durationMs: Long, paused: Boolean) {
        if (nativeHandle == 0L) return
        UiUiNative.setSubscriptionPlayerProgress(nativeHandle, positionMs, durationMs, paused)
    }

    /** 第二十六轮：播放器实时网速、字幕文本、字幕轨道列表与播放统计/健康信息直推（不重建发现页）。 */
    fun pushDiscoverPlayerLive(
        bytesPerSec: Long,
        caption: String,
        subtitleStatus: String,
        tracksData: String,
        statsData: String,
    ) {
        if (nativeHandle == 0L) return
        UiUiNative.setDiscoverOneLive(nativeHandle, bytesPerSec, caption, subtitleStatus, tracksData, statsData)
    }

    /** 打开系统输入法编辑文本框（不创建任何原生输入控件；文本经 InputConnection 回传）。 */
    fun beginSearchInput(
        initial: String,
        onChanged: (String) -> Unit,
        onSubmit: (String) -> Unit,
        password: Boolean = false,
        numeric: Boolean = false,
    ) {
        view.beginSearchInput(initial, onChanged, onSubmit, password, numeric)
    }

    /** 搜索框清空按钮：系统输入法仍在编辑时同步清空缓冲。 */
    fun resetSearchInputIfActive() {
        view.resetSearchInputIfActive()
    }

    /** 收起系统输入法（关闭搜索页/返回识图 Sheet/切条时调用）。 */
    fun hideSearchInput() {
        view.hideSearchInput()
    }

    /**
     * 仅在系统内存告急（≥ TRIM_MEMORY_RUNNING_LOW）时通知 native 释放可再生的缓存。
     * API 35 起该级别常量被标记为 deprecated，但系统 onTrimMemory 仍按其档位回调，故保留比较并显式抑制告警。
     */
    @Suppress("DEPRECATION")
    fun trimMemory(level: Int) {
        if (nativeHandle != 0L && level >= ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW) {
            UiUiNative.trimMemory(nativeHandle)
        }
    }

    /** 返回 true 表示 UiUi 已消费返回键。 */
    fun handleBackPressed(): Boolean = nativeHandle != 0L && UiUiNative.handleBackPressed(nativeHandle)

    fun destroy() {
        view.setNativeHandle(0L)
        if (nativeHandle != 0L) {
            UiUiNative.destroySession(nativeHandle)
            nativeHandle = 0L
        }
    }

    // ---- UiUiHostView.HostDelegate（参数顺序与 Java 接口逐项一致） ----

    /** UDF 下游（发现页）：payload 由 DiscoverViewModel.toNativePayload 构造（含子模块列表/详情/封面缓存路径）。 */
    var discoverPayloadProvider: ((DiscoverViewModel.UiState) -> String)? = null

    /** UDF 下游（订阅页）：payload 由 SubscriptionViewModel.toNativePayload 构造（列表/广场/详情/来源页）。 */
    var subscriptionPayloadProvider: ((SubscriptionViewModel.UiState) -> String)? = null

    /** 发现 / 订阅页共用的外观前缀（theme），来自设置状态；页面侧跳过 theme 的结构签名，只原地换标/动态色。 */
    var appearancePayloadProvider: (() -> String)? = null

    private fun payloadWithAppearance(base: String): String {
        val appearance = appearancePayloadProvider?.invoke().orEmpty()
        return if (appearance.isEmpty()) base else appearance + "\n" + base
    }

    fun renderDiscover(state: DiscoverViewModel.UiState) {
        val perf = perfStart()
        renderDiscoverInner(state)
        perfEnd(3, "setDiscoverState", perf, "payloadChars=${renderedDiscoverPayload?.length ?: 0}")
    }

    private fun renderDiscoverInner(state: DiscoverViewModel.UiState) {
        if (nativeHandle == 0L) return
        val payload = payloadWithAppearance(discoverPayloadProvider?.invoke(state) ?: return)
        if (payload != renderedDiscoverPayload) {
            renderedDiscoverPayload = payload
            UiUiNative.setDiscoverState(nativeHandle, payload)
        }
    }

    /** 显示首启文件夹权限 UiUi Liquid 玻璃弹窗（必须在 start() 之后调用）。 */
    fun showStoragePermissionPrompt(payload: String) {
        if (nativeHandle == 0L) return
        UiUiNative.showStoragePermissionPrompt(nativeHandle, payload)
    }

    /** 隐藏首启权限弹窗（授权完成或进入系统授权页后调用）。 */
    fun hideStoragePermissionPrompt() {
        if (nativeHandle == 0L) return
        UiUiNative.hideStoragePermissionPrompt(nativeHandle)
    }

    fun renderSubscription(state: SubscriptionViewModel.UiState) {
        val perf = perfStart()
        renderSubscriptionInner(state)
        perfEnd(4, "setSubscriptionState", perf, "payloadChars=${renderedSubscriptionPayload?.length ?: 0}")
    }

    private fun renderSubscriptionInner(state: SubscriptionViewModel.UiState) {
        if (nativeHandle == 0L) return
        val payload = payloadWithAppearance(subscriptionPayloadProvider?.invoke(state) ?: return)
        if (payload != renderedSubscriptionPayload) {
            renderedSubscriptionPayload = payload
            UiUiNative.setSubscriptionState(nativeHandle, payload)
        }
    }

    override fun onAttachSurface(nativeHandle: Long, surface: Surface, width: Int, height: Int) {
        UiUiNative.attachSurface(nativeHandle, surface, width, height)
    }

    override fun onResizeSurface(nativeHandle: Long, width: Int, height: Int) {
        UiUiNative.resizeSurface(nativeHandle, width, height)
    }

    override fun onRequestRedraw(nativeHandle: Long) {
        UiUiNative.requestRedraw(nativeHandle)
    }

    override fun onDetachSurface(nativeHandle: Long) {
        UiUiNative.detachSurface(nativeHandle)
    }

    override fun onTick(nativeHandle: Long, frameTimeSeconds: Double): Boolean =
        UiUiNative.tick(nativeHandle, frameTimeSeconds)

    override fun onUpdateEnvironment(
        nativeHandle: Long,
        displayScale: Double,
        systemDarkMode: Boolean,
        rightToLeft: Boolean,
        safeTop: Double,
        safeLeft: Double,
        safeBottom: Double,
        safeRight: Double,
        displayCornerRadius: Double,
    ) {
        UiUiNative.updateEnvironment(
            nativeHandle,
            displayScale,
            systemDarkMode,
            rightToLeft,
            safeTop,
            safeLeft,
            safeBottom,
            safeRight,
            displayCornerRadius,
        )
    }

    override fun onPointerEvent(
        nativeHandle: Long,
        phase: Int,
        pointerId: Int,
        kind: Int,
        xPoints: Double,
        yPoints: Double,
        pressure: Double,
        buttonBits: Int,
        modifierBits: Int,
        eventTimeSeconds: Double,
    ) {
        UiUiNative.pointerEvent(
            nativeHandle, phase, pointerId, kind, xPoints, yPoints, pressure, buttonBits, modifierBits, eventTimeSeconds,
        )
    }

    override fun onHoverEvent(
        nativeHandle: Long,
        xPoints: Double,
        yPoints: Double,
        exited: Boolean,
        modifierBits: Int,
        eventTimeSeconds: Double,
    ) {
        UiUiNative.hoverEvent(nativeHandle, xPoints, yPoints, exited, modifierBits, eventTimeSeconds)
    }

    override fun onScrollWheelEvent(
        nativeHandle: Long,
        xPoints: Double,
        yPoints: Double,
        deltaXPoints: Double,
        deltaYPoints: Double,
        modifierBits: Int,
        eventTimeSeconds: Double,
    ) {
        UiUiNative.scrollWheelEvent(nativeHandle, xPoints, yPoints, deltaXPoints, deltaYPoints, modifierBits, eventTimeSeconds)
    }

    override fun onStatusBarStyleChanged(statusBarStyle: Int) {
        statusBarStyleListener(statusBarStyle)
    }

    override fun onHomeIndicatorAutoHiddenChanged(autoHidden: Boolean) {
        homeIndicatorListener(autoHidden)
    }

    private fun ShellAppearance.toNativeAppearance(): Int = when (this) {
        ShellAppearance.System -> 0
        ShellAppearance.Light -> 1
        ShellAppearance.Dark -> 2
    }

    private companion object {
        const val TAG = "UiUiShell"
    }
}