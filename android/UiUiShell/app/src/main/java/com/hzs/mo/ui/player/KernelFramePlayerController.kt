package com.hzs.mo.ui.player

import android.content.Context
import android.net.TrafficStats
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.Process
import android.os.SystemClock
import android.view.Surface
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.VideoSize
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import com.hzs.mo.domain.model.MpvHwdec
import com.hzs.mo.domain.model.PlaybackKernel
import com.hzs.mo.ui.flash.FlashPlayerEntry
import `is`.xyz.mpv.MPVLib
import java.io.File
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * MPVLib 是进程单例：所有 MPV 会话共用一条串行调度线程，确保旧会话 destroy 一定先于新会话 create 执行。
 */
private object MpvRuntimeDispatcher {
    val handler: Handler = Handler(HandlerThread("MpvKernel").apply { start() }.looper)
}

/**
 * 应用内 ONE 播放器的 ExoPlayer（Media3 1.11.1）/ MPV（WeBox libmpv）实现。
 *
 * 帧输出继续走 UiUi ImageView 所需的离屏 EGL 读回，不向 UiUi 视图树引入任何 Android 原生播放控件；
 * 业务侧通过 [VideoPlaybackController] 与系统 MediaPlayer 控制器无缝切换。
 */
class KernelFramePlayerController(
    private val context: Context,
    private val backend: PlaybackKernel,
    private val mpvHwdec: MpvHwdec,
    private val onFrame: (itemId: Int, width: Int, height: Int, rgba: ByteArray) -> Unit,
    private val onPrepared: (itemId: Int, durationMs: Int, videoWidth: Int, videoHeight: Int) -> Unit,
    private val onPosition: (positionMs: Int, durationMs: Int, paused: Boolean) -> Unit,
    private val onError: (message: String) -> Unit,
    private val onFinished: (() -> Unit)? = null,
    private val onNetworkSpeed: ((bytesPerSec: Long) -> Unit)? = null,
    private val options: Options = Options(),
) : VideoPlaybackController {
    data class Options(
        val maxFrameLongSide: Double = 640.0,
        val frameIntervalMs: Long = 33L,
    )

    private val appContext = context.applicationContext
    private val mainHandler = Handler(Looper.getMainLooper())
    private val pipeline = SurfaceFramePipeline(
        maxFrameLongSide = options.maxFrameLongSide,
        frameIntervalMs = options.frameIntervalMs,
        onSurfaceReady = ::onSurfaceReady,
        onFrame = ::onPipelineFrame,
        onError = { message -> if (!released) onError(message) },
    )

    private var outputSurface: Surface? = null
    private var session: KernelSession? = null
    private var activeUrl = ""
    private var activeItemId = 0
    private var mediaHeaders: Map<String, String> = emptyMap()
    private var pendingStartPositionMs = 0
    private var muted = false
    private var paused = false
    private var playbackSpeed = 1f
    private var sessionToken = 0
    private var released = false

    private var lastTrafficSampleMs = 0L
    private var lastTrafficRxBytes = 0L
    private var hasTrafficSample = false
    private val networkTicker = object : Runnable {
        override fun run() {
            if (released || session == null) return
            sampleNetworkSpeed()
            mainHandler.postDelayed(this, NETWORK_SAMPLE_INTERVAL_MS)
        }
    }

    private fun onSurfaceReady(surface: Surface) {
        if (released) return
        outputSurface = surface
        if (activeUrl.isNotBlank() && session == null) startActiveSession()
    }

    private fun onPipelineFrame(width: Int, height: Int, rgba: ByteArray) {
        if (!released) onFrame(activeItemId, width, height, rgba)
    }

    override fun configureSinglePlayback(headers: Map<String, String>, startPositionMs: Int) {
        mediaHeaders = headers.toMap()
        pendingStartPositionMs = startPositionMs.coerceAtLeast(0)
    }

    override fun setPlaybackSpeed(speed: Float) {
        playbackSpeed = speed.coerceIn(0.5f, 2.0f)
        session?.setSpeed(playbackSpeed)
    }

    override fun playAround(entries: List<FlashPlayerEntry>, activeId: Int, muted: Boolean, autoPlay: Boolean) {
        if (released) return
        val active = entries.firstOrNull { it.itemId == activeId && it.url.isNotBlank() }
        if (active == null) {
            stop()
            return
        }
        this.muted = muted
        paused = !autoPlay
        if (activeUrl == active.url && session != null) {
            activeItemId = activeId
            session?.setMuted(muted)
            session?.setSpeed(playbackSpeed)
            session?.setPaused(paused)
            if (autoPlay) mainHandler.removeCallbacks(networkTicker).also { mainHandler.post(networkTicker) }
            return
        }
        stopActiveSession()
        sessionToken += 1
        pipeline.setSessionToken(sessionToken)
        activeUrl = active.url
        activeItemId = activeId
        if (outputSurface != null) startActiveSession()
    }

    private fun startActiveSession() {
        val surface = outputSurface ?: return
        val url = activeUrl
        if (url.isBlank()) return
        val token = sessionToken
        val callbacks = SessionCallbacks(
            onVideoSize = { width, height ->
                if (released || token != sessionToken) return@SessionCallbacks
                pipeline.configureVideoSize(width, height)
                val scaled = scaledSize(width, height)
                session?.setSurfaceSize(scaled.first, scaled.second)
            },
            onPrepared = { durationMs, width, height ->
                if (released || token != sessionToken) return@SessionCallbacks
                pipeline.configureVideoSize(width, height)
                onPrepared(activeItemId, durationMs.coerceAtLeast(0), width, height)
            },
            onPosition = { positionMs, durationMs, isPaused ->
                if (!released && token == sessionToken) onPosition(positionMs, durationMs, isPaused)
            },
            onError = { message -> if (!released && token == sessionToken) onError(message) },
            onFinished = {
                if (!released && token == sessionToken) {
                    mainHandler.removeCallbacks(networkTicker)
                    if (onNetworkSpeed != null) onNetworkSpeed(0L)
                    onFinished?.invoke()
                }
            },
        )
        val created = runCatching {
            when (backend) {
                PlaybackKernel.ExoPlayer -> ExoKernelSession(
                    context = appContext,
                    surface = surface,
                    url = url,
                    headers = mediaHeaders,
                    startPositionMs = pendingStartPositionMs,
                    muted = muted,
                    startPaused = paused,
                    speed = playbackSpeed,
                    callbacks = callbacks,
                )
                PlaybackKernel.Mpv -> MpvKernelSession(
                    context = appContext,
                    surface = surface,
                    url = url,
                    headers = mediaHeaders,
                    startPositionMs = pendingStartPositionMs,
                    muted = muted,
                    startPaused = paused,
                    speed = playbackSpeed,
                    mpvHwdec = mpvHwdec,
                    callbacks = callbacks,
                )
                PlaybackKernel.System -> error("System kernel must use FlashPlayerController")
            }
        }
        created.onSuccess { kernelSession ->
            session = kernelSession
            pendingStartPositionMs = 0
            kernelSession.start()
            resetNetworkSpeedSample()
            mainHandler.removeCallbacks(networkTicker)
            if (onNetworkSpeed != null) mainHandler.postDelayed(networkTicker, NETWORK_SAMPLE_INTERVAL_MS)
        }.onFailure { error ->
            onError("${backend.title} 初始化失败：${error.message ?: error.javaClass.simpleName}")
        }
    }

    private fun scaledSize(videoWidth: Int, videoHeight: Int): Pair<Int, Int> {
        if (videoWidth <= 0 || videoHeight <= 0) return DEFAULT_FRAME_WIDTH to DEFAULT_FRAME_HEIGHT
        val scale = min(1.0, options.maxFrameLongSide / max(videoWidth, videoHeight).toDouble())
        return max(2, (videoWidth * scale).roundToInt()) to max(2, (videoHeight * scale).roundToInt())
    }

    private fun stopActiveSession() {
        mainHandler.removeCallbacks(networkTicker)
        session?.release()
        session = null
        resetNetworkSpeedSample()
        if (onNetworkSpeed != null) onNetworkSpeed(0L)
    }

    override fun setMuted(muted: Boolean) {
        this.muted = muted
        session?.setMuted(muted)
    }

    override fun pause() {
        paused = true
        session?.setPaused(true)
        mainHandler.removeCallbacks(networkTicker)
        resetNetworkSpeedSample()
        if (onNetworkSpeed != null) onNetworkSpeed(0L)
    }

    override fun resume() {
        paused = false
        session?.setPaused(false)
        if (session != null && onNetworkSpeed != null) {
            mainHandler.removeCallbacks(networkTicker)
            mainHandler.postDelayed(networkTicker, NETWORK_SAMPLE_INTERVAL_MS)
        }
    }

    override fun seekTo(positionMs: Int) {
        session?.seekTo(positionMs.coerceAtLeast(0))
    }

    override fun currentPositionMs(): Int = currentPositionMsOrNull() ?: 0

    override fun currentPositionMsOrNull(): Int? = session?.currentPositionMs()?.takeIf { it >= 0 }

    override fun stop() {
        stopActiveSession()
        sessionToken += 1
        pipeline.setSessionToken(sessionToken)
        activeUrl = ""
        activeItemId = 0
        pendingStartPositionMs = 0
        paused = false
    }

    override fun release() {
        if (released) return
        released = true
        stop()
        mainHandler.removeCallbacksAndMessages(null)
        pipeline.release()
    }

    private fun resetNetworkSpeedSample() {
        hasTrafficSample = false
        lastTrafficSampleMs = 0L
    }

    private fun sampleNetworkSpeed() {
        val callback = onNetworkSpeed ?: return
        val rx = runCatching { TrafficStats.getUidRxBytes(Process.myUid()) }
            .getOrDefault(TrafficStats.UNSUPPORTED.toLong())
        if (rx < 0) {
            callback(-1L)
            return
        }
        val now = SystemClock.uptimeMillis()
        if (!hasTrafficSample) {
            hasTrafficSample = true
            lastTrafficSampleMs = now
            lastTrafficRxBytes = rx
            return
        }
        val elapsed = now - lastTrafficSampleMs
        if (elapsed < NETWORK_SAMPLE_INTERVAL_MS) return
        val delta = (rx - lastTrafficRxBytes).coerceAtLeast(0L)
        lastTrafficSampleMs = now
        lastTrafficRxBytes = rx
        callback((delta * 1000L) / elapsed.coerceAtLeast(1L))
    }

    private data class SessionCallbacks(
        val onVideoSize: (Int, Int) -> Unit,
        val onPrepared: (durationMs: Int, width: Int, height: Int) -> Unit,
        val onPosition: (positionMs: Int, durationMs: Int, paused: Boolean) -> Unit,
        val onError: (String) -> Unit,
        val onFinished: () -> Unit,
    )

    private interface KernelSession {
        fun start()
        fun setPaused(paused: Boolean)
        fun setMuted(muted: Boolean)
        fun setSpeed(speed: Float)
        fun seekTo(positionMs: Int)
        fun setSurfaceSize(width: Int, height: Int) {}
        fun currentPositionMs(): Int?
        fun release()
    }

    /** ExoPlayer（AndroidX Media3 1.11.1）：所有操作在创建它的主线程执行。 */
    private class ExoKernelSession(
        private val context: Context,
        private val surface: Surface,
        private val url: String,
        headers: Map<String, String>,
        startPositionMs: Int,
        muted: Boolean,
        startPaused: Boolean,
        speed: Float,
        private val callbacks: SessionCallbacks,
    ) : KernelSession {
        private val mainHandler = Handler(Looper.getMainLooper())
        private var released = false
        private var reportedPrepared = false
        private var paused = startPaused
        private var durationMs = 0
        @Volatile private var positionMs = startPositionMs.coerceAtLeast(0)
        private var videoWidth = 0
        private var videoHeight = 0
        private var pendingSeekMs = startPositionMs.coerceAtLeast(0)

        private val httpFactory = DefaultHttpDataSource.Factory()
            .setUserAgent("MOM-Android")
            .setConnectTimeoutMs(15_000)
            .setReadTimeoutMs(20_000)
            .setAllowCrossProtocolRedirects(true)
            .also { factory ->
                if (headers.isNotEmpty()) factory.setDefaultRequestProperties(headers)
            }

        private val player: ExoPlayer = ExoPlayer.Builder(
            context,
            DefaultMediaSourceFactory(httpFactory),
        ).setVideoScalingMode(C.VIDEO_SCALING_MODE_SCALE_TO_FIT).build().also { exo ->
            exo.addListener(object : Player.Listener {
                override fun onVideoSizeChanged(videoSize: VideoSize) {
                    if (released || videoSize.width <= 0 || videoSize.height <= 0) return
                    videoWidth = videoSize.width
                    videoHeight = videoSize.height
                    callbacks.onVideoSize(videoWidth, videoHeight)
                    maybeReportPrepared()
                }

                override fun onRenderedFirstFrame() {
                    if (!released) maybeReportPrepared()
                }

                override fun onPlaybackStateChanged(playbackState: Int) {
                    if (released) return
                    when (playbackState) {
                        Player.STATE_READY -> maybeReportPrepared()
                        Player.STATE_ENDED -> {
                            stopTicker()
                            callbacks.onFinished()
                        }
                    }
                }

                override fun onIsPlayingChanged(isPlaying: Boolean) {
                    if (released || !reportedPrepared) return
                    emitPosition()
                }

                override fun onPlayerError(error: PlaybackException) {
                    if (!released) callbacks.onError("ExoPlayer 播放失败：${error.errorCodeName} ${error.message.orEmpty()}".trim())
                }
            })
            exo.volume = if (muted) 0f else 1f
            exo.setPlaybackSpeed(speed.coerceIn(0.5f, 2.0f))
            exo.setVideoSurface(surface)
            exo.setMediaItem(MediaItem.fromUri(url))
        }

        private val ticker = object : Runnable {
            override fun run() {
                if (released) return
                emitPosition()
                mainHandler.postDelayed(this, 250L)
            }
        }

        override fun start() {
            if (released) return
            player.prepare()
            if (pendingSeekMs > 0) player.seekTo(pendingSeekMs.toLong())
            pendingSeekMs = 0
            player.playWhenReady = !paused
            startTicker()
        }

        private fun maybeReportPrepared() {
            if (released || reportedPrepared) return
            val duration = player.duration.takeIf { it > 0 && it != C.TIME_UNSET }?.toInt() ?: 0
            if (duration > 0 || (videoWidth > 0 && videoHeight > 0 && player.playbackState == Player.STATE_READY)) {
                reportedPrepared = true
                durationMs = duration
                if (videoWidth > 0 && videoHeight > 0) callbacks.onVideoSize(videoWidth, videoHeight)
                callbacks.onPrepared(durationMs, videoWidth, videoHeight)
                emitPosition()
            }
        }

        private fun emitPosition() {
            if (released) return
            val duration = player.duration
            if (duration > 0 && duration != C.TIME_UNSET) durationMs = duration.toInt()
            val pos = player.currentPosition.coerceAtLeast(0L)
            positionMs = pos.toInt()
            callbacks.onPosition(positionMs, durationMs, paused)
        }

        private fun startTicker() {
            mainHandler.removeCallbacks(ticker)
            mainHandler.postDelayed(ticker, 250L)
        }

        private fun stopTicker() {
            mainHandler.removeCallbacks(ticker)
        }

        override fun setPaused(paused: Boolean) {
            this.paused = paused
            player.playWhenReady = !paused
            emitPosition()
        }

        override fun setMuted(muted: Boolean) {
            player.volume = if (muted) 0f else 1f
        }

        override fun setSpeed(speed: Float) {
            player.setPlaybackSpeed(speed.coerceIn(0.5f, 2.0f))
        }

        override fun seekTo(positionMs: Int) {
            if (released) return
            val duration = player.duration.takeIf { it > 0 && it != C.TIME_UNSET }?.toInt() ?: durationMs
            val target = if (duration > 0) positionMs.coerceIn(0, duration) else positionMs.coerceAtLeast(0)
            player.seekTo(target.toLong())
            this.positionMs = target
            emitPosition()
        }

        override fun currentPositionMs(): Int? = if (released || !reportedPrepared) null else positionMs

        override fun release() {
            if (released) return
            released = true
            stopTicker()
            runCatching { player.setVideoSurface(null) }
            runCatching { player.stop() }
            runCatching { player.release() }
        }
    }

    /** MPV（WeBox libmpv/libplayer）：MPVLib 是进程单例，全部调用集中在专用线程串行执行。 */
    private class MpvKernelSession(
        private val context: Context,
        private val surface: Surface,
        private val url: String,
        private val headers: Map<String, String>,
        private val startPositionMs: Int,
        private val muted: Boolean,
        private val startPaused: Boolean,
        private val speed: Float,
        private val mpvHwdec: MpvHwdec,
        private val callbacks: SessionCallbacks,
    ) : KernelSession {
        private val mainHandler = Handler(Looper.getMainLooper())
        private val mpvHandler = MpvRuntimeDispatcher.handler
        @Volatile private var released = false
        @Volatile private var reportedPrepared = false
        @Volatile private var paused = startPaused
        @Volatile private var positionMs = 0
        @Volatile private var durationMs = 0
        private var videoWidth = 0
        private var videoHeight = 0
        @Volatile private var lastError = ""

        private val eventObserver = object : MPVLib.EventObserver {
            override fun event(event: Int) {
                mpvHandler.post {
                    if (released) return@post
                    when (event) {
                        MPVLib.MpvEvent.MPV_EVENT_FILE_LOADED -> onFileLoaded()
                        MPVLib.MpvEvent.MPV_EVENT_END_FILE -> {
                            if (lastError.isNotBlank()) {
                                callbacks.onError("MPV 播放失败：$lastError")
                                lastError = ""
                            } else if (reportedPrepared) {
                                mpvHandler.removeCallbacks(ticker)
                                callbacks.onFinished()
                            }
                        }
                    }
                }
            }

            override fun eventProperty(property: String) = Unit
            override fun eventProperty(property: String, value: Double) = Unit
            override fun eventProperty(property: String, value: Long) = Unit
            override fun eventProperty(property: String, value: String) = Unit
            override fun eventProperty(property: String, value: Boolean) = Unit
        }

        private val logObserver = object : MPVLib.LogObserver {
            override fun logMessage(prefix: String, level: Int, text: String) {
                if (level <= MPVLib.MpvLogLevel.MPV_LOG_LEVEL_ERROR) {
                    lastError = (if (prefix.isBlank()) text else "$prefix: $text").take(300)
                }
            }
        }

        private val ticker = object : Runnable {
            override fun run() {
                if (released) return
                if (!reportedPrepared) {
                    mpvHandler.postDelayed(this, 250L)
                    return
                }
                runCatching {
                    val lib = MPVLib.INSTANCE
                    val time = lib.getPropertyDouble("time-pos")
                    val duration = lib.getPropertyDouble("duration")
                    if (time != null && time >= 0.0) positionMs = (time * 1000.0).toInt()
                    if (duration != null && duration > 0.0) durationMs = (duration * 1000.0).toInt()
                }
                val pos = positionMs
                val dur = durationMs
                val isPaused = paused
                mainHandler.post { if (!released) callbacks.onPosition(pos, dur, isPaused) }
                mpvHandler.postDelayed(this, 250L)
            }
        }

        override fun start() {
            mpvHandler.post {
                if (released) return@post
                try {
                    val caFile = ensureCaFile()
                    val lib = MPVLib.INSTANCE
                    lib.create(context)
                    lib.setOptionString("config", "no")
                    lib.setOptionString("profile", "fast")
                    lib.setOptionString("vo", "gpu")
                    lib.setOptionString("gpu-context", "android")
                    lib.setOptionString("opengl-es", "yes")
                    lib.setOptionString("hwdec", mpvHwdec.mpvValue)
                    lib.setOptionString("ao", "audiotrack,opensles")
                    lib.setOptionString("tls-verify", "yes")
                    lib.setOptionString("tls-ca-file", caFile.absolutePath)
                    lib.setOptionString("idle", "yes")
                    lib.setOptionString("force-window", "no")
                    lib.setOptionString("keep-open", "no")
                    lib.setOptionString("network-timeout", "90")
                    lib.setOptionString("msg-level", "all=warn")
                    if (headers.isNotEmpty() && !url.startsWith("http://127.0.0.1:") && !url.startsWith("http://localhost:")) {
                        val headerLine = headers.entries.joinToString(",") { "${it.key}: ${it.value}" }
                        lib.setOptionString("http-header-fields", headerLine)
                    }
                    lib.init()
                    MPVLib.addObserver(eventObserver)
                    MPVLib.addLogObserver(logObserver)
                    lib.attachSurface(surface)
                    lib.setPropertyString("android-surface-size", "${DEFAULT_FRAME_WIDTH}x${DEFAULT_FRAME_HEIGHT}")
                    lib.setPropertyBoolean("mute", muted)
                    lib.setPropertyDouble("speed", speed.toDouble())
                    lib.setPropertyBoolean("pause", startPaused)
                    lib.command(arrayOf("loadfile", url))
                    mpvHandler.postDelayed(ticker, 250L)
                } catch (error: Throwable) {
                    val message = error.message ?: error.javaClass.simpleName
                    if (!released) callbacks.onError("MPV 内核启动失败：$message")
                }
            }
        }

        private fun onFileLoaded() {
            runCatching {
                val lib = MPVLib.INSTANCE
                val duration = lib.getPropertyDouble("duration")
                if (duration != null && duration > 0.0) durationMs = (duration * 1000.0).toInt()
                videoWidth = lib.getPropertyInt("width") ?: 0
                videoHeight = lib.getPropertyInt("height") ?: 0
                if (startPositionMs > 0 && positionMs == 0) {
                    lib.command(arrayOf("seek", (startPositionMs / 1000.0).toString(), "absolute+exact"))
                }
            }
            if (released) return
            reportedPrepared = true
            val width = videoWidth
            val height = videoHeight
            val dur = durationMs
            mainHandler.post {
                if (released) return@post
                if (width > 0 && height > 0) callbacks.onVideoSize(width, height)
                callbacks.onPrepared(dur, width, height)
                callbacks.onPosition(positionMs, dur, paused)
            }
        }

        private fun ensureCaFile(): File {
            val target = File(context.filesDir, "mpv-cacert.pem")
            if (target.isFile && target.length() > 0L) return target
            context.assets.open("mpv-cacert.pem").use { input ->
                target.outputStream().use { output -> input.copyTo(output) }
            }
            return target
        }

        override fun setSurfaceSize(width: Int, height: Int) {
            if (width <= 0 || height <= 0) return
            mpvHandler.post {
                if (!released) runCatching { MPVLib.INSTANCE.setPropertyString("android-surface-size", "${width}x${height}") }
            }
        }

        override fun setPaused(paused: Boolean) {
            this.paused = paused
            mpvHandler.post {
                if (!released) runCatching {
                    MPVLib.INSTANCE.setPropertyBoolean("pause", paused)
                    callbacks.onPosition(positionMs, durationMs, paused)
                }
            }
        }

        override fun setMuted(muted: Boolean) {
            mpvHandler.post {
                if (!released) runCatching { MPVLib.INSTANCE.setPropertyBoolean("mute", muted) }
            }
        }

        override fun setSpeed(speed: Float) {
            mpvHandler.post {
                if (!released) runCatching { MPVLib.INSTANCE.setPropertyDouble("speed", speed.coerceIn(0.5f, 2.0f).toDouble()) }
            }
        }

        override fun seekTo(positionMs: Int) {
            mpvHandler.post {
                if (released) return@post
                val target = if (durationMs > 0) positionMs.coerceIn(0, durationMs) else positionMs.coerceAtLeast(0)
                runCatching { MPVLib.INSTANCE.command(arrayOf("seek", (target / 1000.0).toString(), "absolute+exact")) }
                this.positionMs = target
                callbacks.onPosition(target, durationMs, paused)
            }
        }

        override fun currentPositionMs(): Int? = if (released || !reportedPrepared) null else positionMs

        override fun release() {
            if (released) return
            released = true
            mpvHandler.removeCallbacks(ticker)
            mpvHandler.post {
                runCatching { MPVLib.removeObserver(eventObserver) }
                runCatching { MPVLib.removeLogObserver(logObserver) }
                runCatching { MPVLib.INSTANCE.command(arrayOf("stop")) }
                runCatching { MPVLib.INSTANCE.detachSurface() }
                runCatching { MPVLib.INSTANCE.destroy() }
            }
        }
    }

    private companion object {
        const val NETWORK_SAMPLE_INTERVAL_MS = 1000L
        const val DEFAULT_FRAME_WIDTH = 640
        const val DEFAULT_FRAME_HEIGHT = 360
    }
}