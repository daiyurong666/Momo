package com.hzs.mo

import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.app.PictureInPictureParams
import android.content.pm.ActivityInfo
import android.media.AudioManager
import android.util.Rational
import android.view.PixelCopy
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.Canvas
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.OpenableColumns
import android.provider.Settings as AndroidSettings
import androidx.activity.ComponentActivity
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.OnBackPressedCallback
import androidx.activity.enableEdgeToEdge
import androidx.activity.viewModels
import androidx.core.content.FileProvider
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import androidx.lifecycle.lifecycleScope
import com.hzs.mo.data.GateHostStore
import com.hzs.mo.data.DiagnosticsLogger
import com.hzs.mo.data.GateWebSession
import com.hzs.mo.data.MomStorage
import com.hzs.mo.domain.gate.GateCatalog
import com.hzs.mo.domain.gate.GatePhase
import com.hzs.mo.domain.gate.GateTargets
import com.hzs.mo.domain.gate.GateUiState
import com.hzs.mo.domain.model.ShellTab
import com.hzs.mo.domain.performance.DisplayModeCandidate
import com.hzs.mo.domain.performance.RefreshRatePolicy
import com.hzs.mo.domain.subscription.SubscriptionKind
import com.hzs.mo.ui.discover.DiscoverViewModel
import com.hzs.mo.ui.flash.FlashViewModel
import com.hzs.mo.ui.gate.GateViewModel
import com.hzs.mo.ui.host.UiUiShellHost
import com.hzs.mo.ui.settings.SettingsViewModel
import com.hzs.mo.ui.shell.ShellViewModel
import com.hzs.mo.ui.subscription.SubscriptionViewModel
import dagger.hilt.android.AndroidEntryPoint
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import javax.inject.Inject

/**
 * 应用中唯一的 Activity（单一 Activity 架构）。
 *
 * 职责边界：
 *  - 生命周期：ViewModel 的 StateFlow 只在 Activity 创建时收集一次（不随 onStart/onStop 重放，
 *    避免从系统权限页返回时全部页面重复 JNI 下发造成卡顿/黑屏）；
 *  - 视图宿主：setContentView(ShellHostView)，由 UiUi 负责全部绘制与触摸（含快闪页的液态玻璃控件）；
 *  - 事件上行：底栏点按（0..4）→ ShellViewModel；快闪页用户事件字符串 → FlashViewModel；
 *  - 视频通道：FlashPlayerController 的帧/尺寸回调（主线程）→ UiUiShellHost → native；
 *  - 系统栏：把 UiUi 的 StatusBarStyle 回调翻译为 WindowInsetsController 的明暗图标与可见性；
 *  - 转屏：快闪页「横屏 / 竖屏」胶囊事件 → requestedOrientation（manifest 声明了 configChanges，
 *    旋转不重建 Activity，UiUi 只收到 resizeSurface 后重新排版）；
 *  - 应用目录：首次启动先展示 UiUi Liquid 玻璃「开启文件夹权限」弹窗，用户确认后再交由系统权限界面
 *    （Android 11+ 所有文件访问页 / 8–10 系统运行时弹窗）；返回前台时重新解析并迁移日志。
 * 不持有任何业务状态，状态全部在 ShellViewModel / FlashViewModel 里。
 */
@AndroidEntryPoint
class MainActivity : ComponentActivity() {
    private var renderedPagesAppearance: String? = null


    private val viewModel: ShellViewModel by viewModels()
    private val flashViewModel: FlashViewModel by viewModels()
    private val settingsViewModel: SettingsViewModel by viewModels()
    private val discoverViewModel: DiscoverViewModel by viewModels()
    private val subscriptionViewModel: SubscriptionViewModel by viewModels()
    private val gateViewModel: GateViewModel by viewModels()
    private lateinit var shellHost: UiUiShellHost
    @Inject lateinit var gateHostStore: GateHostStore
    @Inject lateinit var diagnosticsLogger: DiagnosticsLogger
    private var gateWebSession: GateWebSession? = null

    /** 订阅文件交给系统文档选择器（SAF），不自绘任何文件选择界面。 */
    private val subscriptionFilePicker = registerForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri != null) readAndImportSubscription(uri)
    }

    /** 播放器字幕导入：交给系统文档选择器，不自绘文件选择界面。 */
    private val subtitleFilePicker = registerForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri != null) readAndImportSubtitle(uri) else discoverViewModel.onOnePlayerSubtitleImportCancelled()
    }

    /** UiUi 最近一次请求的状态栏样式：0 = Default，1 = LightContent，2 = DarkContent。 */
    private var requestedStatusBarStyle = 0

    /** 首帧后只调度一次系统文件访问权限流程，避免重复触发。 */
    private var startupPermissionScheduled = false

    /** 当前设备显示刷新率（Hz）；onPause 清 0，回到前台重新应用。 */
    private var appliedRefreshRateHz = 0f

    /** 上一次真正写入 native/window 的刷新率计划签名；同配置 onResume 不重复改 window.attributes。 */
    private var appliedRefreshPlanKey: String? = null

    /** 最近一次写给 SurfaceFlinger 的帧率提示，避免轮询时重复调用 setFrameRate。 */
    private var surfaceRefreshRateHz = 0f
    private val refreshRateHandler = Handler(Looper.getMainLooper())
    private val refreshRatePoll = object : Runnable {
        override fun run() {
            if (appliedRefreshRateHz <= 0f) return
            val effective = shellHost.currentRenderRefreshRate()
            if (effective > 0f && kotlin.math.abs(effective - surfaceRefreshRateHz) > 0.5f) {
                surfaceRefreshRateHz = effective
                shellHost.setSurfaceRefreshRate(effective)
            }
            refreshRateHandler.postDelayed(this, 1000L)
        }
    }

    /** 已下载但等待用户授予「安装未知应用」权限的更新包；从系统设置返回且已授权时自动续接安装。 */
    private var pendingUpdateInstallFile: File? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()

        // 提前解析一次 mom 根目录；未授权时使用回退目录，授权返回后在后台线程异步迁移（不阻塞主线程）。
        MomStorage.momRoot(this)

        shellHost = UiUiShellHost(this).apply {
            statusBarStyleListener = { style ->
                requestedStatusBarStyle = style
                applyStatusBarAppearance()
            }
            homeIndicatorListener = ::applyHomeIndicatorAutoHidden
            // 底栏点按事件：native 下标 0..4 → ShellTab → ViewModel（必须在 start() 之前绑定）。
            tabSelectedListener = { ordinal ->
                ShellTab.fromOrdinal(ordinal)?.let(viewModel::onTabSelected)
            }
            // 快闪页用户事件：native 事件字符串 → FlashViewModel。
            flashEventListener = ::handleFlashEvent
            // 设置页用户事件：native 事件字符串 → SettingsViewModel（持久化 / 本机链路 / 更新检查）。
            settingsEventListener = ::handleSettingsEvent
            // 发现页 / 订阅页用户事件（模块选中、导入、过门、删除等）。
            discoverEventListener = ::handleDiscoverEvent
            subscriptionEventListener = ::handleSubscriptionEvent
            discoverPayloadProvider = discoverViewModel::toNativePayload
            subscriptionPayloadProvider = subscriptionViewModel::toNativePayload
            appearancePayloadProvider = { settingsViewModel.uiState.value.appearancePayload() }
        }
        gateWebSession = GateWebSession(this, gateHostStore)

        setContentView(shellHost.view)
        shellHost.start()
        applyDisplayRefreshRate()

        // 首次启动直接进入 Android 系统默认的文件访问权限流程，不再自绘预授权弹窗。
        // 延后到首帧（发现页）完成绘制后再拉起系统权限页：避免权限 Activity 抢占首帧，返回时发现页已就绪。
        window.decorView.post {
            window.decorView.postOnAnimation {
                window.decorView.postDelayed({
                    if (!startupPermissionScheduled && !isFinishing) {
                        startupPermissionScheduled = true
                        if (MomStorage.needsStartupPermissionPrompt(this)) {
                            MomStorage.requestStartupPermissions(this)
                        }
                    }
                }, 260L)
            }
        }

        // 视频帧 / 视频原始尺寸：FlashViewModel 在收集前先绑定监听（主线程回调 → native）。
        flashViewModel.frameListener = { itemId, width, height, rgba ->
            shellHost.pushFlashFrame(itemId, width, height, rgba)
        }
        flashViewModel.videoSizeListener = { itemId, width, height ->
            shellHost.pushFlashVideoSize(itemId, width, height)
        }
        // 识图本地帧 / avscan 匹配帧 / 搜索封面：JPEG 等原始图片字节直送 native（不进 StateFlow）。
        flashViewModel.imageListener = { key, bytes ->
            shellHost.pushFlashImage(key, bytes)
        }
        // ONE 单次播放器：RGBA 帧 / 进度直推 host（不经过 StateFlow，避免整页重排）。
        discoverViewModel.oneFrameListener = { width, height, rgba ->
            shellHost.pushDiscoverFrame(width, height, rgba)
        }
        discoverViewModel.oneProgressListener = { positionMs, durationMs, paused ->
            shellHost.pushDiscoverProgress(positionMs, durationMs, paused)
        }
        // 第二十五轮续：网速 / 字幕文本 / 字幕轨道状态直推播放器浮层（不重建发现页）。
        discoverViewModel.oneLiveListener = { bytesPerSec, caption, status, tracksData, statsData ->
            shellHost.pushDiscoverPlayerLive(bytesPerSec, caption, status, tracksData, statsData)
        }
        // 发现封面单张就绪：按缓存路径直推 native，只替换这一张图，不重建整页。
        discoverViewModel.coverListener = { path -> shellHost.updateDiscoverCover(path) }
        subscriptionViewModel.coverListener = { path -> shellHost.updateSubscriptionCover(path) }
        // 第六十四轮：订阅页内置 Hub/BOX 播放器帧与进度直推（不经 StateFlow，避免整页重排）。
        subscriptionViewModel.playerFrameListener = { width, height, rgba ->
            shellHost.pushSubscriptionFrame(width, height, rgba)
        }
        subscriptionViewModel.playerProgressListener = { positionMs, durationMs, paused ->
            shellHost.pushSubscriptionProgress(positionMs, durationMs, paused)
        }

        applyStatusBarAppearance()
        registerBackCallback()

        // UDF：状态向下（StateFlow → render），事件向上（MainActivity/host → ViewModel）。
        // 只在 Activity 创建时启动一次收集器；从系统权限设置页/后台返回不重建收集器，避免 onStart 重放全部
        // StateFlow 触发 render/renderDiscover/renderSettings 等大规模 JNI 重建造成返回瞬间卡死。
        lifecycleScope.launch {
            launch {
                viewModel.uiState.collect { state ->
                    shellHost.render(state)
                    // 让快闪页知道当前是否处于前台 tab（进入时拉取/播放，离开时停止播放）。
                    flashViewModel.onSelectedTabChanged(state.selectedTab)
                    // 发现页 ONE 播放器同样随 tab 切换收尾并保存续播点。
                    discoverViewModel.onSelectedTabChanged(state.selectedTab)
                    subscriptionViewModel.onSelectedTabChanged(state.selectedTab)
                }
            }
            launch {
                flashViewModel.uiState.collect(shellHost::renderFlash)
            }
            launch {
                settingsViewModel.uiState.collect { state ->
                    shellHost.renderSettings(state)
                    shellHost.setDynamicBackground(
                        enabled = state.persisted.dynamicBackground,
                        style = state.persisted.dynamicBackgroundStyle,
                    )
                    // 只有主题（theme）真的变化时才重算发现、订阅整页 payload；
                    // 更新检查进度等高频设置变化不再触发两个大页面串行化与 JNI 回写。
                    val appearance = state.appearancePayload()
                    if (appearance != renderedPagesAppearance) {
                        renderedPagesAppearance = appearance
                        shellHost.renderDiscover(discoverViewModel.uiState.value)
                        shellHost.renderSubscription(subscriptionViewModel.uiState.value)
                    }
                }
            }
            launch {
                discoverViewModel.uiState.collect(shellHost::renderDiscover)
            }
            launch {
                subscriptionViewModel.uiState.collect(shellHost::renderSubscription)
            }
            launch {
                gateViewModel.uiState.collect { gate ->
                    discoverViewModel.onGateState(gate)
                    subscriptionViewModel.onGateState(gate)
                }
            }
            launch {
                settingsViewModel.installRequests.collect { file -> launchUpdateInstaller(file) }
            }
            launch {
                subscriptionViewModel.openUrl.collect { url -> openExternalUrl(url) }
            }
            launch {
                subscriptionViewModel.copyText.collect { text -> copySubscriptionLink(text) }
            }
            launch {
                subscriptionViewModel.shareFile.collect { payload -> shareSubscriptionFile(payload) }
            }
        }
    }

    @Suppress("DEPRECATION")
    @Deprecated("仅用于 Android 8–10 系统运行时权限返回后的弹窗刷新")
    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        diagnosticsLogger.log(
            "系统权限返回：requestCode=$requestCode results=${grantResults.joinToString(",")}"
        )
        MomStorage.refreshAsync(this) {
            diagnosticsLogger.log("系统权限返回：存储目录已刷新 ${MomStorage.momRoot(this)}")
        }
    }

    override fun onResume() {
        super.onResume()
        val resumeStartMs = SystemClock.elapsedRealtime()
        // 回到前台的关键恢复动作延后到当前生命周期消息处理完、Surface 已重新挂载后的下一帧执行：
        //  - applyDisplayRefreshRate 做去重（同显示模式不重复改 window.attributes，避免触发整窗 relayout）；
        //  - shellHost.onAppResumed 只走 requestRedraw/尺寸变更时才 resize，不再重复重建交换链；
        //  - 所有阶段耗时写入 app.log，若仍卡顿可直接按「回到前台」定位阶段。
        val resumeRendering = Runnable {
            val t0 = SystemClock.elapsedRealtime()
            applyDisplayRefreshRate()
            val t1 = SystemClock.elapsedRealtime()
            shellHost.onAppResumed()
            val t2 = SystemClock.elapsedRealtime()
            diagnosticsLogger.log(
                "回到前台：applyHz=${t1 - t0}ms resumeRendering=${t2 - t1}ms total=${t2 - resumeStartMs}ms"
            )
        }
        window.decorView.post(resumeRendering)
        // 用户从「所有文件访问权限」/系统权限弹窗返回后重新解析 mom 根目录并把早期日志/崩溃记录迁移过去；
        // 公共存储写探针、目录创建与诊断文件复制全部放到后台单线程，主线程立即继续渲染。
        diagnosticsLogger.log("回到前台：异步刷新存储目录")
        MomStorage.refreshAsync(this) {
            diagnosticsLogger.log("存储目录刷新完成：${MomStorage.momRoot(this)}")
        }
        discoverViewModel.onAppForeground()
        val pendingApk = pendingUpdateInstallFile
        if (pendingApk != null && packageManager.canRequestPackageInstalls()) {
            pendingUpdateInstallFile = null
            launchUpdateInstaller(pendingApk)
        }
    }

    /** 调起系统安装器安装已下载并通过 SHA-256 校验的更新 APK；无未知来源权限时先去系统设置授权。 */
    private fun launchUpdateInstaller(file: File) {
        if (!file.isFile || file.length() <= 0L) {
            settingsViewModel.notifyUpdateInstaller("安装包不存在，请重新下载")
            return
        }
        if (!packageManager.canRequestPackageInstalls()) {
            pendingUpdateInstallFile = file
            settingsViewModel.notifyUpdateInstaller("请允许 MOM 安装未知应用，返回后自动继续安装")
            val settingsIntent = Intent(
                AndroidSettings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                Uri.parse("package:$packageName"),
            ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            runCatching { startActivity(settingsIntent) }.onFailure {
                pendingUpdateInstallFile = null
                settingsViewModel.notifyUpdateInstaller("无法打开安装权限页面")
            }
            return
        }
        val apkUri = FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
        val installIntent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(apkUri, "application/vnd.android.package-archive")
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            clipData = ClipData.newRawUri("update-apk", apkUri)
        }
        try {
            startActivity(installIntent)
        } catch (_: ActivityNotFoundException) {
            val fallback = Intent("android.intent.action.INSTALL_PACKAGE").apply {
                data = apkUri
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                putExtra(Intent.EXTRA_NOT_UNKNOWN_SOURCE, true)
            }
            runCatching { startActivity(fallback) }.onFailure {
                settingsViewModel.notifyUpdateInstaller("未找到可用的系统安装器")
            }
        }
    }

    override fun onStop() {
        discoverViewModel.onAppBackground()
        super.onStop()
    }

    /** native 快闪页事件字符串 → FlashViewModel / 系统方向 / 系统输入法。 */
    private fun handleFlashEvent(event: String) {
        when {
            event == "refresh" -> flashViewModel.onRefresh()
            event == "mute" -> flashViewModel.onMuteToggled()
            event == "favorite" -> flashViewModel.onFavoriteToggled()
            event == "download" -> flashViewModel.onDownloadClicked()
            event == "recognize" -> flashViewModel.onRecognizeClicked()
            event == "recognizeClose" -> {
                shellHost.hideSearchInput()
                flashViewModel.onRecognizeClose()
            }
            event == "playPause" -> flashViewModel.onPlayPause()
            event == "retry" -> flashViewModel.onRetry()
            event == "scrubBegan" -> flashViewModel.onScrubBegan()
            event == "scrubEnded" -> flashViewModel.onScrubEnded()
            event == "searchLoadMore" -> flashViewModel.onSearchLoadMore()
            event == "searchClear" -> {
                flashViewModel.onSearchCleared()
                shellHost.resetSearchInputIfActive()
            }
            event == "detailClose" -> flashViewModel.onDetailClosed()
            event == "searchClose" -> {
                shellHost.hideSearchInput()
                flashViewModel.onSearchClose()
            }
            event.startsWith("recognizeSelect|") -> {
                event.substringAfter('|').toIntOrNull()?.let(flashViewModel::onRecognizeSelected)
            }
            event.startsWith("recognizeSearch|") -> {
                shellHost.hideSearchInput()
                flashViewModel.onRecognitionSearch(event.substringAfter('|'))
            }
            event.startsWith("searchBeginEdit|") -> {
                // 用户点搜索框：调起系统输入法，文本变化经 InputConnection 回传，提交由键盘搜索键触发。
                shellHost.beginSearchInput(
                    initial = event.substringAfter('|'),
                    onChanged = flashViewModel::onSearchInputChanged,
                    onSubmit = flashViewModel::onSearchSubmitted,
                )
            }
            event.startsWith("searchSubmit|") -> {
                shellHost.hideSearchInput()
                flashViewModel.onSearchSubmitted(event.substringAfter('|'))
            }
            event.startsWith("detailCopy|") -> {
                val parts = event.split('|')
                val detailIndex = parts.getOrNull(2)?.toIntOrNull()
                val resourceIndex = parts.getOrNull(3)?.toIntOrNull()
                if (parts.size >= 4 && parts[1] == "ltx" && detailIndex != null && resourceIndex != null) {
                    flashViewModel.onDetailCopyRequested(parts[1], detailIndex, resourceIndex)
                }
            }
            event.startsWith("searchCover|") -> {
                val parts = event.split('|')
                val index = parts.getOrNull(2)?.toIntOrNull()
                if (parts.size >= 3 && index != null) {
                    flashViewModel.onSearchCoverRequested(parts[1], index)
                }
            }
            event.startsWith("active|") -> {
                shellHost.hideSearchInput()
                event.substringAfter('|').toIntOrNull()?.let(flashViewModel::onActiveIndexChanged)
            }
            event.startsWith("scrub|") -> event.substringAfter('|').toLongOrNull()?.let(flashViewModel::onScrub)
            event.startsWith("seek|") -> event.substringAfter('|').toLongOrNull()?.let(flashViewModel::onSeek)
            event.startsWith("rotate|") -> {
                shellHost.hideSearchInput()
                requestedOrientation = if (event.endsWith("landscape")) {
                    ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
                } else {
                    ActivityInfo.SCREEN_ORIENTATION_SENSOR_PORTRAIT
                }
            }
        }
    }

    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        if (::shellHost.isInitialized) shellHost.trimMemory(level)
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        // 系统深浅模式变化时，Default 样式的状态栏图标需要跟着翻转。
        applyStatusBarAppearance()
        // 折叠屏展开/合上、横竖屏或字体缩放变化时刷新分档环境，页面会在下一次 layout 重建。
        if (::shellHost.isInitialized) shellHost.refreshLayoutEnvironment()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus && ::shellHost.isInitialized) {
            shellHost.onAppResumed()
            if (appliedRefreshRateHz <= 0f) applyDisplayRefreshRate()
        }
    }

    override fun onPause() {
        appliedRefreshRateHz = 0f
        refreshRateHandler.removeCallbacks(refreshRatePoll)
        super.onPause()
    }

    override fun onDestroy() {
        refreshRateHandler.removeCallbacks(refreshRatePoll)
        gateWebSession?.release()
        gateWebSession = null
        if (::shellHost.isInitialized) shellHost.destroy()
        super.onDestroy()
    }

    // ---- 发现页 / 订阅页 / 过门 ----

    private fun handleDiscoverEvent(event: String) {
        when {
            event.startsWith("module|") -> {
                val id = event.substringAfter('|')
                discoverViewModel.onModuleClicked(id)
                if (id == "ltx" && !discoverViewModel.hasFreshLtxVerification()) launchGate(GateTargets.LTX_URL)
            }
            event == "moduleClose" -> discoverViewModel.onModuleClosed()
            event == "back" -> discoverViewModel.onBack()
            event == "gate" -> launchGate(GateTargets.LTX_URL)
            event == "refresh" -> discoverViewModel.onRefresh()
            event == "ltxCoverRefresh" -> discoverViewModel.onLtxCoverRefresh()
            event == "ltxExport" -> discoverViewModel.onLtxExport()
            event == "retry" -> discoverViewModel.onRetry()
            event == "more" -> discoverViewModel.onLoadMore()
            event == "detailClose" -> discoverViewModel.closeDetail()
            event == "detailRefresh" -> discoverViewModel.onDetailRefresh()
            event == "detailLike" -> discoverViewModel.onDetailLike()
            event == "detailSource" -> discoverViewModel.onDetailSource()
            event == "javSourceClose" -> discoverViewModel.onJavSourcePanelClose()
            event.startsWith("javSource|") -> discoverViewModel.onJavSourceSelected(event.substringAfter('|'))
            event == "detailMagnet" -> discoverViewModel.onDetailMagnet()
            event == "detailPlay" -> {
                val detail = discoverViewModel.uiState.value.detail
                val index = when {
                    detail == null -> -1
                    detail.moduleId == "huangguo" || detail.resources.any { it.kind.equals("episode", true) } -> 0
                    else -> detail.resources.indexOfFirst { it.kind.equals("video", true) || it.kind.equals("episode", true) }
                }
                if (index >= 0) openDiscoverResource(index, copy = false)
            }
            event == "detailDownload" -> discoverViewModel.onBuyGuaDownload()
            event == "detailShare" -> shareCurrentDetail()
            event == "ltxManualGate" -> launchManualLtxGate()
            event.startsWith("ltxCloud|") -> {
                shellHost.hideSearchInput()
                discoverViewModel.onLtxCloudPlay(event.substringAfter('|'))
            }
            event.startsWith("ltxCloudLogin|") -> {
                shellHost.hideSearchInput()
                discoverViewModel.onLtxAccountOpen(event.substringAfter('|'))
            }
            event == "ltxAccountClose" -> {
                shellHost.hideSearchInput()
                discoverViewModel.onLtxAccountClose()
            }
            event.startsWith("ltxAccountEdit|") -> {
                val state = discoverViewModel.uiState.value
                shellHost.beginSearchInput(
                    initial = state.ltxCookieDraft,
                    onChanged = { discoverViewModel.onLtxCookieChanged(it) },
                    onSubmit = {
                        discoverViewModel.onLtxCookieChanged(it)
                        shellHost.hideSearchInput()
                    },
                    password = false,
                    numeric = false,
                )
            }
            event.startsWith("ltxAccountSubmit|") -> {
                shellHost.hideSearchInput()
                discoverViewModel.onLtxCookieSubmit()
            }
            event.startsWith("ltxAccountLogout|") -> {
                shellHost.hideSearchInput()
                discoverViewModel.onLtxLogout(event.substringAfter('|'))
            }
            event == "ltxPikPakAuth" -> {
                shellHost.hideSearchInput()
                discoverViewModel.onLtxPikPakAuth()
            }
            event == "ltxPikPakPoll" -> {
                shellHost.hideSearchInput()
                discoverViewModel.onLtxPikPakPoll()
            }
            event == "ltxPikPakOpen" -> {
                val url = discoverViewModel.uiState.value.ltxPikPakVerifyUrl
                if (url.startsWith("https://")) {
                    runCatching {
                        startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                    }
                }
            }
            event == "openPage" -> {
                val url = discoverViewModel.detailPageUrl()
                if (url.isNotBlank()) openExternalUrl(url)
            }
            event.startsWith("openLink|") -> {
                val url = event.substringAfter('|')
                if (url.isNotBlank()) openExternalUrl(url)
            }
            event == "searchBegin" -> shellHost.beginSearchInput(
                initial = discoverViewModel.uiState.value.query,
                onChanged = discoverViewModel::onSearchInputChanged,
                onSubmit = {
                    discoverViewModel.onSearchSubmitted(it)
                    shellHost.hideSearchInput()
                },
            )
            event == "searchClear" -> {
                discoverViewModel.onSearchCleared()
                shellHost.resetSearchInputIfActive()
                shellHost.hideSearchInput()
            }
            event.startsWith("category|") -> discoverViewModel.onCategorySelected(event.substringAfter('|').toIntOrNull() ?: -1)
            event.startsWith("categoryById|") -> discoverViewModel.onCategoryIdSelected(event.substringAfter('|'))
            event.startsWith("oneDate|") -> discoverViewModel.onOneDateSelected(event.substringAfter('|'))
            event.startsWith("oneMonth|") -> discoverViewModel.onOneMonthSelected(event.substringAfter('|'))
            event.startsWith("oneDay|") -> discoverViewModel.onOneDaySelected(event.substringAfter('|'))
            event.startsWith("oneZone|") -> discoverViewModel.onOneZoneSelected(event.substringAfter('|'))
            event.startsWith("oneTag|") -> discoverViewModel.onOneTagSelected(event.substringAfter('|'))
            event.startsWith("onePanelOpen|") -> {
                shellHost.hideSearchInput()
                discoverViewModel.onOnePanelOpen(event.substringAfter('|'))
            }
            event == "onePanelClose" -> {
                shellHost.hideSearchInput()
                discoverViewModel.onOnePanelClose()
            }
            event == "oneAccountSwitchGuest" -> {
                shellHost.hideSearchInput()
                discoverViewModel.onOneAccountSwitchGuest()
            }
            event == "oneAccountLogout" -> {
                shellHost.hideSearchInput()
                discoverViewModel.onOneAccountLogout()
            }
            event == "oneAccountLogin" -> {
                shellHost.hideSearchInput()
                discoverViewModel.onOneAccountLogin()
            }
            event.startsWith("oneAccountEdit|") -> {
                val field = event.substringAfter('|')
                val state = discoverViewModel.uiState.value
                val initial = if (field == "password") state.oneLoginPassword else state.oneLoginMobile
                shellHost.beginSearchInput(
                    initial = initial,
                    onChanged = { discoverViewModel.onOneAccountFieldChanged(field, it) },
                    onSubmit = {
                        discoverViewModel.onOneAccountFieldChanged(field, it)
                        shellHost.hideSearchInput()
                    },
                    password = field == "password",
                    numeric = field == "mobile",
                )
            }
            event.startsWith("oneSpeedToggle|") -> discoverViewModel.onOneSpeedToggle(event.substringAfter('|'))
            event.startsWith("huangguoLine|") -> discoverViewModel.onHuangguoLineSelected(event.substringAfter('|').toIntOrNull() ?: -1)
            event == "huangguoLineProbe" -> discoverViewModel.onHuangguoLineProbe()
            event == "huangguoLineAuto" -> discoverViewModel.onHuangguoLineAuto()
            event == "huangguoLineRefresh" -> discoverViewModel.onHuangguoLineRefresh()
            event == "huangguoLinePublishCheck" -> discoverViewModel.onHuangguoLinePublishCheck()
            event == "huangguoLineReset" -> discoverViewModel.onHuangguoLineReset()
            event == "huangguoLineProbeDead" -> discoverViewModel.onHuangguoLineProbeDead()
            event == "huangguoLineRemoveDead" -> discoverViewModel.onHuangguoLineRemoveDead()
            event == "huangguoLineCustom" -> {
                val active = discoverViewModel.uiState.value.huangguoLines.getOrNull(discoverViewModel.uiState.value.huangguoLineIndex).orEmpty()
                shellHost.beginSearchInput(
                    initial = active,
                    onChanged = {},
                    onSubmit = {
                        discoverViewModel.onHuangguoLineCustom(it)
                        shellHost.hideSearchInput()
                    },
                )
            }
            event == "huangguoEpisodeOrder" -> discoverViewModel.onHuangguoEpisodeOrder()
            event == "huangguoAutoNextToggle" -> discoverViewModel.onHuangguoAutoNext()
            event == "huangguoTopicsOpen" -> discoverViewModel.onHuangguoTopicsOpen()
            event == "huangguoTopicsClose" -> discoverViewModel.onHuangguoTopicsClose()
            event.startsWith("huangguoTopic|") -> discoverViewModel.onHuangguoTopicSelected(event.substringAfter('|').toIntOrNull() ?: -1)
            event == "huangguoTopicClose" -> discoverViewModel.onHuangguoTopicClose()
            event == "javShuffle" -> discoverViewModel.onJavShuffle()
            event.startsWith("javOpen|") -> {
                val rest = event.removePrefix("javOpen|")
                val split = rest.indexOf('|')
                if (split >= 0) discoverViewModel.onJavOpenUrl(rest.substring(split + 1), rest.substring(0, split))
                else discoverViewModel.onJavOpenUrl(rest)
            }
            event == "javBackHome" -> discoverViewModel.onJavBackHome()
            event == "oneDetailPlay" -> discoverViewModel.onOneDetailPlay()
            event == "oneDetailLike" -> discoverViewModel.onOneDetailLike()
            event == "oneDetailDownload" -> discoverViewModel.onOneDetailDownload()
            event == "oneDetailAutoLine" -> discoverViewModel.onOneDetailAutoLine()
            event.startsWith("oneDetailLine|") -> discoverViewModel.onOneDetailLine(event.substringAfter('|').toIntOrNull() ?: -1)
            event == "oneDetailTestLines" -> discoverViewModel.onOneDetailTestLines()
            event.startsWith("oneDetailChapter|") -> discoverViewModel.onOneDetailChapter(event.substringAfter('|').toIntOrNull() ?: -1)
            event.startsWith("oneDetailCollection|") -> discoverViewModel.onOneDetailCollection(event.substringAfter('|').toIntOrNull() ?: -1)
            event == "oneDetailCommentsToggle" -> discoverViewModel.onOneDetailCommentsToggle()
            event == "oneDetailCommentsMore" -> discoverViewModel.onOneDetailCommentsMore()
            event == "onePlayerClose" || event == "onePlayerEpisodes" -> discoverViewModel.onOnePlayerClose()
            event == "onePlayerToggle" -> discoverViewModel.onOnePlayerToggle()
            event == "onePlayerMute" -> discoverViewModel.onOnePlayerMute()
            event.startsWith("onePlayerSpeed|") -> discoverViewModel.onOnePlayerSpeed(event.substringAfter('|').toFloatOrNull() ?: 1f)
            event == "onePlayerRetry" -> discoverViewModel.onOnePlayerRetry()
            event == "onePlayerSwitchLine" -> discoverViewModel.onOnePlayerSwitchLine()
            event == "onePlayerSubtitleSearch" -> discoverViewModel.onOnePlayerSubtitleSearch()
            event == "onePlayerSubtitleImport" -> runCatching {
                subtitleFilePicker.launch(arrayOf("*/*"))
            }.onFailure { discoverViewModel.onOnePlayerSubtitleImported("", null) }
            event == "onePlayerSubtitleCycle" -> discoverViewModel.onOnePlayerSubtitleCycle()
            event.startsWith("onePlayerSubtitleSelect|") ->
                discoverViewModel.onOnePlayerSubtitleSelect(event.substringAfter('|').toIntOrNull() ?: -1)
            event == "onePlayerSubtitleOff" -> discoverViewModel.onOnePlayerSubtitleOff()
            event == "onePlayerSubtitleReset" -> discoverViewModel.onOnePlayerSubtitleOffset(0f, reset = true)
            event.startsWith("onePlayerSubtitleOffset|") ->
                discoverViewModel.onOnePlayerSubtitleOffset(event.substringAfter('|').toFloatOrNull() ?: 0f)
            event.startsWith("onePlayerSeek|") -> discoverViewModel.onOnePlayerSeekPermille(event.substringAfter('|').toIntOrNull() ?: 0)
            event == "onePlayerPip" -> enterOnePlayerPip()
            event == "onePlayerRotate" -> toggleOnePlayerOrientation()
            event.startsWith("onePlayerBrightnessDelta|") -> adjustOnePlayerBrightness(event.substringAfter('|').toIntOrNull() ?: 0)
            event.startsWith("onePlayerVolumeDelta|") -> adjustOnePlayerVolume(event.substringAfter('|').toIntOrNull() ?: 0)
            event == "onePlayerLongPress|1" -> discoverViewModel.onOnePlayerLongPress(true)
            event == "onePlayerLongPress|0" -> discoverViewModel.onOnePlayerLongPress(false)
            event.startsWith("card|") -> discoverViewModel.openItem(event.substringAfter('|').toIntOrNull() ?: -1)
            event.startsWith("resource|") -> openDiscoverResource(event.substringAfter('|').toIntOrNull() ?: -1, copy = false)
            event.startsWith("copyResource|") -> openDiscoverResource(event.substringAfter('|').toIntOrNull() ?: -1, copy = true)
        }
    }

    private fun shareCurrentDetail() {
        val detail = discoverViewModel.uiState.value.detail ?: return
        val text = buildString {
            append(detail.title)
            if (detail.dateText.isNotBlank()) append("\n").append(detail.dateText)
            if (detail.pageUrl.isNotBlank()) append("\n").append(detail.pageUrl)
        }
        val send = Intent(Intent.ACTION_SEND).apply {
            type = "text/plain"
            putExtra(Intent.EXTRA_SUBJECT, detail.title)
            putExtra(Intent.EXTRA_TEXT, text)
        }
        runCatching { startActivity(Intent.createChooser(send, "分享")) }
    }

    private fun openDiscoverResource(index: Int, copy: Boolean) {
        val resource = discoverViewModel.resourceAt(index) ?: return
        val url = resource.url.trim()
        val copyOrMagnet = copy || resource.kind == "magnet" || resource.kind == "ed2k" ||
            url.startsWith("magnet:") || url.startsWith("ed2k:")
        if (copyOrMagnet) {
            if (url.isEmpty()) {
                diagnosticsLogger.log("资源复制跳过：地址为空（${resource.label}/${resource.kind}）")
                return
            }
            copyToClipboard(resource.label, url)
            return
        }
        // 黄果分集 / 买瓜视频 / JAV JavPlayPro 正片统一走应用内播放器；买瓜详情页的「播放视频」
        // 资源 URL 为空、由 ViewModel 调 buyguaVideo 在线解析，所以不能在调用前按空 URL 提前返回。
        if (discoverViewModel.onDetailResource(index)) return
        if (url.isEmpty()) {
            diagnosticsLogger.log("资源未打开：地址为空且未被应用内播放器接管（${resource.label}/${resource.kind}）")
            return
        }
        openExternalUrl(url)
    }

    private fun handleSubscriptionEvent(event: String) {
        when {
            event == "import" -> subscriptionViewModel.showImport()
            event == "importClose" -> {
                shellHost.hideSearchInput()
                subscriptionViewModel.closeImport()
            }
            event == "importFile" -> subscriptionFilePicker.launch(arrayOf("*/*"))
            event == "importSubmit" -> {
                shellHost.hideSearchInput()
                subscriptionViewModel.submitImportUrl()
            }
            event.startsWith("importInput|") -> {
                subscriptionViewModel.onImportUrlChanged(event.substringAfter('|'))
            }
            event.startsWith("importSubmit|") -> {
                subscriptionViewModel.onImportUrlChanged(event.substringAfter('|'))
                shellHost.hideSearchInput()
                subscriptionViewModel.submitImportUrl()
            }
            event == "importPaste" -> {
                val text = runCatching {
                    val manager = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                    manager.primaryClip?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.coerceToText(this)?.toString()
                }.getOrNull()
                subscriptionViewModel.onImportPaste(text)
            }
            event == "gate" -> launchGate(GateTargets.LTX_URL)
            event == "sourceDetailRelated" || event.startsWith("sourceDetailRelated|") -> {
                subscriptionViewModel.openSourceDetailRelated(event.substringAfter('|', "").toIntOrNull() ?: 0)
            }
            event == "sourceDetailVideo" || event.startsWith("sourceDetailVideo|") -> {
                subscriptionViewModel.playEmbeddedVideo(event.substringAfter('|', "").toIntOrNull() ?: 0)
            }
            event == "hubCookiePanelOpen" -> subscriptionViewModel.onCookiePanelOpen()
            event == "hubCookiePanelClose" -> subscriptionViewModel.onCookiePanelClose()
            event == "hubCookieClear" -> subscriptionViewModel.onHubCookieClear()
            event == "hubCookieImport" -> shellHost.beginSearchInput(
                initial = "",
                onChanged = {},
                onSubmit = {
                    subscriptionViewModel.onHubCookieImported(it)
                    shellHost.hideSearchInput()
                },
            )
            event == "hubSiteVerify" -> launchHubSiteVerify()
            event == "sourceSearchBegin" -> shellHost.beginSearchInput(
                initial = subscriptionViewModel.uiState.value.sourceQuery,
                onChanged = subscriptionViewModel::onSearchInputChanged,
                onSubmit = {
                    subscriptionViewModel.onSearchSubmitted(it)
                    shellHost.hideSearchInput()
                },
            )
            event == "sourceSearchClear" -> {
                subscriptionViewModel.onSearchCleared()
                shellHost.resetSearchInputIfActive()
                shellHost.hideSearchInput()
            }
            event.startsWith("select|") || event.startsWith("delete|") || event.startsWith("deleteConfirm|") -> {
                val parts = event.split('|')
                val kind = SubscriptionKind.fromWireName(parts.getOrNull(1))
                val wire = parts.getOrNull(2).orEmpty()
                if (kind != null) {
                    if (parts[0] == "select") subscriptionViewModel.select(kind, wire)
                    else subscriptionViewModel.delete(kind, wire)
                }
            }
            else -> subscriptionViewModel.handleEvent(event)
        }
    }

    private fun copySubscriptionLink(text: String) {
        runCatching {
            val manager = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
            manager.setPrimaryClip(ClipData.newPlainText("订阅链接", text))
        }
        subscriptionViewModel.onNotice("已复制订阅链接")
    }

    /** 用系统分享面板发送 Hub 订阅 JSON（FileProvider 授权临时只读 URI）。 */
    private fun shareSubscriptionFile(payload: SubscriptionViewModel.SharePayload) {
        val file = File(payload.path)
        if (!file.isFile) {
            subscriptionViewModel.onNotice("分享失败：临时订阅文件不存在")
            return
        }
        runCatching {
            val uri = FileProvider.getUriForFile(this, "${packageName}.fileprovider", file)
            val send = Intent(Intent.ACTION_SEND).apply {
                type = payload.mimeType
                putExtra(Intent.EXTRA_STREAM, uri)
                putExtra(Intent.EXTRA_SUBJECT, payload.title)
                putExtra(Intent.EXTRA_TITLE, payload.title)
                clipData = ClipData.newUri(contentResolver, payload.title, uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            startActivity(Intent.createChooser(send, "分享 ${payload.title}"))
        }.onFailure {
            subscriptionViewModel.onNotice("分享失败：${it.message ?: "没有可用的分享目标"}")
        }
    }

    private fun openExternalUrl(url: String) {
        val safe = url.trim()
        if (!safe.startsWith("http://") && !safe.startsWith("https://")) return
        try {
            startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(safe)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        } catch (_: ActivityNotFoundException) {
            val message = "没有可打开该链接的系统应用"
            subscriptionViewModel.onNotice(message)
            discoverViewModel.onGateFailed(message)
        }
    }

    private fun copyToClipboard(label: String, text: String) {
        runCatching {
            val manager = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
            manager.setPrimaryClip(ClipData.newPlainText(label.take(40), text))
        }
        val message = "已复制：${label.take(42)}"
        subscriptionViewModel.onNotice(message)
        discoverViewModel.onGateFailed(message)
    }

    /** 用系统文件选择器读入订阅包（最多 3MB），再交给 IO 线程解析/落盘。 */
    private fun readAndImportSubscription(uri: Uri) {
        lifecycleScope.launch {
            val result = withContext(Dispatchers.IO) {
                runCatching {
                    val name = queryDisplayName(uri) ?: uri.lastPathSegment?.substringAfterLast('/') ?: "subscription"
                    val input = contentResolver.openInputStream(uri)
                        ?: return@runCatching ((null as ByteArray?) to name)
                    val bytes = input.use { stream ->
                        val out = ByteArrayOutputStream()
                        val buffer = ByteArray(16 * 1024)
                        while (true) {
                            val read = stream.read(buffer)
                            if (read < 0) break
                            out.write(buffer, 0, read)
                            if (out.size() > MAX_SUBSCRIPTION_BYTES) break
                        }
                        out.toByteArray()
                    }
                    if (bytes.size > MAX_SUBSCRIPTION_BYTES) null to name else bytes to name
                }.getOrElse { null to "subscription" }
            }
            val (bytes, name) = result
            if (bytes == null) {
                subscriptionViewModel.onImportFailed("文件读取失败或超过 3 MB 限制")
            } else {
                subscriptionViewModel.importBytes(bytes, name)
            }
        }
    }

    /** 读取系统文档选择器返回的字幕文件（最多 4MB），仅接受常见文本字幕格式，交给 ViewModel 校验落盘。 */
    private fun readAndImportSubtitle(uri: Uri) {
        lifecycleScope.launch {
            val result = withContext(Dispatchers.IO) {
                runCatching {
                    val name = queryDisplayName(uri) ?: uri.lastPathSegment?.substringAfterLast('/') ?: "local.srt"
                    val input = contentResolver.openInputStream(uri)
                        ?: return@runCatching ((null as String?) to name)
                    val out = ByteArrayOutputStream()
                    val buffer = ByteArray(16 * 1024)
                    var tooLarge = false
                    input.use { stream ->
                        while (true) {
                            val read = stream.read(buffer)
                            if (read < 0) break
                            out.write(buffer, 0, read)
                            if (out.size() > MAX_SUBTITLE_BYTES) {
                                tooLarge = true
                                break
                            }
                        }
                    }
                    if (tooLarge) {
                        (null as String?) to name
                    } else {
                        val bytes = out.toByteArray()
                        val utf8 = String(bytes, Charsets.UTF_8).removePrefix("\uFEFF")
                        val text = if (utf8.count { it == '\uFFFD' } > 2) {
                            runCatching { String(bytes, java.nio.charset.Charset.forName("GB18030")) }.getOrDefault(utf8)
                        } else utf8
                        text to name
                    }
                }.getOrElse { (null as String?) to "local.srt" }
            }
            val (text, name) = result
            discoverViewModel.onOnePlayerSubtitleImported(name, text)
        }
    }

    private fun queryDisplayName(uri: Uri): String? {
        return runCatching {
            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val index = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (index >= 0) cursor.getString(index) else null
                } else null
            }
        }.getOrNull()
    }

    /** 设置页「过门能力」事件分流：打开可见验证页 / 按 host 清凭据 / 清全部；其余仍交 SettingsViewModel。 */
    private fun handleSettingsEvent(event: String) {
        val forward = settingsViewModel::onEvent
        when {
            event.startsWith("gateOpen|") -> launchGateCenter(event.substringAfter('|'))
            event.startsWith("gateClear|") -> {
                val host = event.substringAfter('|').trim()
                if (host.isNotEmpty()) {
                    gateHostStore.clear(host)
                    gateWebSession?.clearHostCookies(host)
                    settingsViewModel.onEvent("gateRefresh")
                    settingsViewModel.onEvent("info|已清除 $host 的过门凭据")
                }
            }
            event == "gateClearAll" -> {
                gateHostStore.clearAll()
                gateWebSession?.clearAllCookies()
                settingsViewModel.onEvent("gateRefresh")
                settingsViewModel.onEvent("info|已清除全部站点凭据")
            }
            event == "componentShowcaseScreenshot" -> captureComponentShowcaseScreenshot()
            else -> forward(event)
        }
    }

    /**
     * 第七十五轮：组件演示页截图入口。使用 PixelCopy 抓取当前窗口到 mom/Exports/Screenshots，
     * 供冻结帧像素回归（tools/perf/glass_pixel_diff.py）和真机验收记录使用。
     */
    private fun captureComponentShowcaseScreenshot() {
        val decor = window.decorView
        val width = decor.width
        val height = decor.height
        if (width <= 0 || height <= 0) {
            settingsViewModel.onEvent("info|截图失败：窗口尺寸无效")
            return
        }
        val directory = File(MomStorage.momRoot(this), "Exports/Screenshots").apply { mkdirs() }
        val file = File(directory, "showcase-${System.currentTimeMillis()}.png")
        val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        val save: () -> Unit = {
            runCatching {
                FileOutputStream(file).use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
            }.onSuccess {
                settingsViewModel.onEvent("info|组件演示截图已保存：${file.absolutePath}")
            }.onFailure {
                settingsViewModel.onEvent("info|截图保存失败：${it.message ?: "IO 错误"}")
            }
            bitmap.recycle()
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            PixelCopy.request(window, bitmap, { result ->
                if (result == PixelCopy.SUCCESS) {
                    save()
                } else {
                    bitmap.recycle()
                    settingsViewModel.onEvent("info|截图失败（PixelCopy $result）")
                }
            }, Handler(Looper.getMainLooper()))
        } else {
            Canvas(bitmap).also { decor.draw(it) }
            save()
        }
    }

    /** 设置 → 过门能力：按 host 打开可见 WebView 验证页，成功后写入 12h 账本并刷新站点状态。 */
    private fun launchGateCenter(host: String) {
        val normalized = host.trim().lowercase().trimEnd('.')
        if (normalized.isEmpty()) return
        val site = GateCatalog.siteTargets.firstOrNull { it.host.equals(normalized, ignoreCase = true) }
        val scrape = GateCatalog.scrapeSources.firstOrNull { it.host.equals(normalized, ignoreCase = true) }
        val title = site?.title ?: scrape?.title ?: normalized
        if (GateCatalog.shouldSkipAutomaticPass(normalized)) {
            settingsViewModel.onEvent("info|$title 为直连源，无需过门")
            return
        }
        if (scrape?.needsCredential == true) {
            settingsViewModel.onEvent("info|$title 需要 API Key，不支持浏览器过门")
            return
        }
        val initialUrl = site?.initialUrl?.takeIf { it.isNotBlank() }
            ?: scrape?.baseUrl?.takeIf { it.isNotBlank() }
            ?: "https://$normalized/"
        val session = gateWebSession ?: return
        shellHost.hideSearchInput()
        settingsViewModel.onEvent("info|正在打开 $title 验证页…")
        session.ensureManualGate(
            url = initialUrl,
            onUpdate = { _, _ -> },
            onFinished = { ok, message ->
                if (ok) {
                    gateHostStore.markVerified(normalized)
                    settingsViewModel.onEvent("gateRefresh")
                    settingsViewModel.onEvent("info|$title 已过门，凭据有效期 12 小时")
                } else {
                    settingsViewModel.onEvent("gateRefresh")
                    settingsViewModel.onEvent("info|$title 验证未完成：$message")
                }
            },
        )
    }

    /** 发起过门：隐藏 WebView 引擎按 Hentai-Park 策略自动完成 Turnstile/年龄门并回收会话状态。 */
    private fun launchGate(url: String) {
        val session = gateWebSession ?: return
        val current = gateViewModel.uiState.value
        if (current.isRunning) return
        gateViewModel.begin(url)
        session.ensureGate(
            url = url,
            onUpdate = { phase, message ->
                if (phase != GatePhase.Ready) gateViewModel.update(phase, message)
            },
            onFinished = { ok, message ->
                if (ok) gateViewModel.markVerified(message) else gateViewModel.fail(message)
            },
        )
    }

    /** LTX 手动过门：可见 WebView 由用户手动完成年龄门/Turnstile，连续 Ready 两次后收割 Cookie 并刷新详情。 */
    private fun enterOnePlayerPip() {
        try {
            enterPictureInPictureMode(
                PictureInPictureParams.Builder().setAspectRatio(Rational(16, 9)).build()
            )
        } catch (_: Throwable) {
        }
    }

    private fun toggleOnePlayerOrientation() {
        requestedOrientation = if (resources.configuration.orientation == Configuration.ORIENTATION_LANDSCAPE) {
            ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
        } else {
            ActivityInfo.SCREEN_ORIENTATION_LANDSCAPE
        }
    }

    private fun adjustOnePlayerBrightness(deltaPercent: Int) {
        val attrs = window.attributes
        val current = attrs.screenBrightness.takeIf { it in 0f..1f } ?: 0.5f
        attrs.screenBrightness = (current + deltaPercent / 100f).coerceIn(0.02f, 1f)
        window.attributes = attrs
    }

    private fun adjustOnePlayerVolume(deltaPercent: Int) {
        if (deltaPercent == 0) return
        val manager = getSystemService(AudioManager::class.java) ?: return
        val direction = if (deltaPercent > 0) AudioManager.ADJUST_RAISE else AudioManager.ADJUST_LOWER
        val steps = (kotlin.math.abs(deltaPercent) / 15).coerceIn(1, 4)
        repeat(steps) {
            manager.adjustStreamVolume(AudioManager.STREAM_MUSIC, direction, AudioManager.FLAG_SHOW_UI)
        }
    }

    private fun launchManualLtxGate() {
        val session = gateWebSession ?: return
        shellHost.hideSearchInput()
        session.ensureManualGate(
            url = GateTargets.LTX_URL,
            onUpdate = { phase, message -> gateViewModel.update(phase, message) },
            onFinished = { ok, message ->
                if (ok) {
                    gateViewModel.markVerified(message)
                    discoverViewModel.onGateState(
                        GateUiState(
                            phase = GatePhase.Ready,
                            message = message,
                            url = GateTargets.LTX_URL,
                            verifiedAtMs = System.currentTimeMillis(),
                        )
                    )
                    discoverViewModel.onDetailRefresh()
                } else {
                    gateViewModel.fail(message)
                }
            },
        )
    }

    /** Hub 站点验证：可手动操作的可见 WebView，完成后把 Cookie 按授权 origins 写入隔离仓。 */
    private fun launchHubSiteVerify() {
        val session = gateWebSession ?: return
        val url = subscriptionViewModel.hubSiteVerifyUrl()
        if (url.isBlank()) {
            subscriptionViewModel.onNotice("该源未声明授权域名，无法打开站点验证")
            return
        }
        subscriptionViewModel.onCookiePanelClose()
        session.ensureManualGate(
            url = url,
            onUpdate = { _, message -> subscriptionViewModel.onNotice(message) },
            onFinished = { ok, message ->
                if (ok) {
                    val cookie = session.lastCookieHeader(url)
                    subscriptionViewModel.onHubSiteVerified(cookie, url)
                } else {
                    subscriptionViewModel.onNotice(message)
                }
            },
        )
    }

    /** 返回键先交给 UiUi 处理；未消费时再交还系统（退出 Activity）。 */
    private fun registerBackCallback() {
        onBackPressedDispatcher.addCallback(this, object : OnBackPressedCallback(true) {
            override fun handleOnBackPressed() {
                if (subscriptionViewModel.uiState.value.importOpen) {
                    shellHost.hideSearchInput()
                    subscriptionViewModel.closeImport()
                    return
                }
                if (shellHost.handleBackPressed()) return
                isEnabled = false
                onBackPressedDispatcher.onBackPressed()
            }
        })
    }


    /**
     * 按设备实际显示模式配置刷新率（支持 REDMI K Pad 2 的 165Hz 面板，不再把高刷面板压到 120Hz）：
     * - 在同分辨率显示模式里选目标：跟随系统当前 60/90/120/144/165Hz；面板支持 165Hz 且系统当前处于
     *   120Hz 及以上时升到 165Hz；系统当前 60Hz（省电/手动）保持 60Hz；
     * - 目标与当前模式不同时，选择同分辨率的对应显示模式（preferredDisplayModeId），避免改分辨率重建整窗；
     *   目标与当前一致或设备不支持目标档时清除旧版 preferredDisplayModeId / preferredRefreshRate；
     * - 把设备真实支持的降档阶梯（如 165/144/120/90/60）交给 native，连续慢帧窗口后自动降档；
     * - 同一显示配置只应用一次（appliedRefreshPlanKey 去重），避免每次 onResume 改 window.attributes；
     * - SurfaceView 帧率提示由 refreshRatePoll 每秒跟随 native 自适应目标同步。
     */
    private fun applyDisplayRefreshRate() {
        val display = runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                display
            } else {
                @Suppress("DEPRECATION")
                windowManager.defaultDisplay
            }
        }.getOrNull() ?: return
        val modes = runCatching { display.supportedModes?.toList() ?: emptyList() }.getOrDefault(emptyList())
        val currentMode = runCatching { display.mode }.getOrNull()
        val currentHz = currentMode?.refreshRate ?: 0f
        // 165Hz 升档必须在当前分辨率内存在：按当前模式同分辨率的模式集合计算目标与降档阶梯。
        val sameResolutionModes = if (currentMode != null) {
            modes.filter {
                it.physicalWidth == currentMode.physicalWidth && it.physicalHeight == currentMode.physicalHeight
            }.ifEmpty { modes }
        } else {
            modes
        }
        val modeRates = sameResolutionModes.map { it.refreshRate }.toFloatArray()
        val target = RefreshRatePolicy.selectTarget(modeRates, currentHz)
        val ladder = RefreshRatePolicy.fallbackLadder(modeRates, target)
        val planKey = buildString {
            append(currentMode?.modeId ?: -1).append('|').append(String.format(java.util.Locale.US, "%.1f", currentHz))
            append('|').append(String.format(java.util.Locale.US, "%.1f", target))
            for (rate in ladder) append('|').append(String.format(java.util.Locale.US, "%.1f", rate))
        }
        if (planKey == appliedRefreshPlanKey) {
            // onPause 会清空 appliedRefreshRateHz；同显示配置返回前台时只需恢复状态与轮询，不重复改窗口属性。
            appliedRefreshRateHz = target
            refreshRateHandler.removeCallbacks(refreshRatePoll)
            refreshRateHandler.postDelayed(refreshRatePoll, 1000L)
            return
        }
        appliedRefreshPlanKey = planKey
        shellHost.setRefreshRatePlan(target, ladder)
        runCatching {
            val attrs = window.attributes
            val candidate = if (kotlin.math.abs(currentHz - target) > 0.5f && currentMode != null) {
                RefreshRatePolicy.selectModeForTarget(
                    modes.map {
                        DisplayModeCandidate(
                            modeId = it.modeId,
                            width = it.physicalWidth,
                            height = it.physicalHeight,
                            refreshRate = it.refreshRate,
                        )
                    },
                    target,
                    currentMode.physicalWidth,
                    currentMode.physicalHeight,
                )
            } else {
                null
            }
            if (candidate != null &&
                (attrs.preferredDisplayModeId != candidate.modeId || attrs.preferredRefreshRate != 0f)
            ) {
                attrs.preferredDisplayModeId = candidate.modeId
                attrs.preferredRefreshRate = 0f
                window.attributes = attrs
            } else if (candidate == null && (attrs.preferredDisplayModeId != 0 || attrs.preferredRefreshRate != 0f)) {
                attrs.preferredDisplayModeId = 0
                attrs.preferredRefreshRate = 0f
                window.attributes = attrs
            }
        }
        appliedRefreshRateHz = target
        surfaceRefreshRateHz = target
        refreshRateHandler.removeCallbacks(refreshRatePoll)
        refreshRateHandler.postDelayed(refreshRatePoll, 1000L)
    }

    private fun applyStatusBarAppearance() {
        val darkBackground = when (requestedStatusBarStyle) {
            STATUS_BAR_LIGHT_CONTENT -> true  // 深色背景 → 浅色图标
            STATUS_BAR_DARK_CONTENT -> false  // 浅色背景 → 深色图标
            else -> isSystemDarkMode()
        }
        val controller = WindowCompat.getInsetsController(window, window.decorView)
        controller.isAppearanceLightStatusBars = !darkBackground
        controller.isAppearanceLightNavigationBars = !darkBackground
    }

    private fun applyHomeIndicatorAutoHidden(autoHidden: Boolean) {
        val controller = WindowCompat.getInsetsController(window, window.decorView)
        if (autoHidden) {
            controller.systemBarsBehavior =
                WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            controller.hide(WindowInsetsCompat.Type.navigationBars())
        } else {
            controller.show(WindowInsetsCompat.Type.navigationBars())
        }
    }

    private fun isSystemDarkMode(): Boolean =
        (resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES

    private companion object {
        private const val MAX_SUBTITLE_BYTES = 4 * 1024 * 1024

        const val STATUS_BAR_LIGHT_CONTENT = 1
        const val STATUS_BAR_DARK_CONTENT = 2
        const val MAX_SUBSCRIPTION_BYTES = 3 * 1024 * 1024
    }
}