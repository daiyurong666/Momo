package com.hzs.mo.ui.flash

import android.content.Context
import android.graphics.SurfaceTexture
import android.media.AudioAttributes
import android.media.MediaPlayer
import android.media.PlaybackParams
import android.net.TrafficStats
import android.opengl.EGL14
import android.opengl.EGLConfig
import android.opengl.EGLContext
import android.opengl.EGLDisplay
import android.opengl.EGLSurface
import android.opengl.GLES11Ext
import android.opengl.GLES20
import android.os.Handler
import android.os.HandlerThread
import android.net.Uri
import android.os.Looper
import android.os.Process
import android.os.SystemClock
import android.view.Surface
import java.io.IOException
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer
import java.util.ArrayDeque
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import com.hzs.mo.ui.player.VideoPlaybackController

/** 预加载条目：当前条 + 前后各 1 条 + 后 2 条（最多 4 个播放器），对应 Swift FlashVideoAssetCache。 */
data class FlashPlayerEntry(val itemId: Int, val url: String)

/**
 * 快闪视频播放器（等价 MOM 0.12.1 FlashCell + FlashVideoAssetCache 的视频能力，专为「UiUi 是唯一 UI 层」设计）：
 *
 *  - 解码：Android 系统 [MediaPlayer] 硬解 H.264/HEVC，自带音频、循环、精确 seek；
 *  - 分级预热：当前条立即创建并优先 prepare；相邻 3 条排入预热队列，在当前条准备完成/开始后按 160ms 间隔
 *    逐个创建，避免首开时同时拉起 4 个硬解实例抢占解码器导致黑屏、卡顿和首帧迟到；
 *  - 真实首帧门控：SurfaceTexture 的 setOnFrameAvailableListener 是唯一允许读回/展示的入口；
 *    prepare / start / seekComplete 不再强行 drainSlot(force=true)，从根上消除「把 GL 清屏黑帧当首帧推给
 *    UiUi ImageView」造成的首次打开黑色方块；
 *  - 出帧：GL 线程把活跃播放器画到共享 EGL pbuffer → glReadPixels 读回 RGBA（自下而上）→
 *    主线程 [onFrame] → UiUiNative.presentFlashFrame → FlashCellView 的 UiUi ImageView；
 *    帧缓冲使用最多 3 个 ByteArray 的轮转池，主线程未消费时自动丢帧（背压），避免 900KB/帧的持续分配与 GC 抖动；
 *  - 节流：真实帧按 30fps（33ms）上限推给主线程；心跳每 250ms 回报当前播放位置与暂停状态；
 *  - 线程模型：主线程持有 MediaPlayer 生命周期；GL 线程持有 EGL 上下文、各槽纹理、读回与帧池回收。
 */
class FlashPlayerController(
    /** 主线程回调：RGBA8888 自下而上（GL 读回顺序）、alpha=255；回调返回后缓冲可能被复用。 */
    private val onFrame: (itemId: Int, width: Int, height: Int, rgba: ByteArray) -> Unit,
    /** 主线程回调：当前活跃视频准备完成 / 尺寸变化（时长毫秒 + 原始视频像素尺寸）。 */
    private val onPrepared: (itemId: Int, durationMs: Int, videoWidth: Int, videoHeight: Int) -> Unit,
    /** 主线程回调：约每 250ms 一次的位置心跳。 */
    private val onPosition: (positionMs: Int, durationMs: Int, paused: Boolean) -> Unit,
    /** 主线程回调：当前活跃播放失败的真实原因。 */
    private val onError: (message: String) -> Unit,
    /** 单次播放器（options.loop=false）自然播放结束时回调。 */
    private val onFinished: (() -> Unit)? = null,
    /** 约每秒一次的实时网速回调（字节/秒；基于当前 UID 网络计数差值，-1 表示不可用）。 */
    private val onNetworkSpeed: ((bytesPerSec: Long) -> Unit)? = null,
    /** 第十八轮：播放器模式配置；默认值保持快闪原有行为（循环播放、4 槽预热、640 长边、33ms 帧节流）。 */
    private val options: Options = Options(),
) : VideoPlaybackController {
    data class Options(
        val loop: Boolean = true,
        val maxPlayers: Int = MAX_PLAYERS,
        val maxFrameLongSide: Double = MAX_FRAME_LONG_SIDE,
        val frameIntervalMs: Long = MIN_FRAME_INTERVAL_MS,
        val prewarm: Boolean = true,
        val context: Context? = null,
    )

    private var mediaHeaders: Map<String, String> = emptyMap()
    private var pendingStartPositionMs: Int = 0
    private val maxPlayers: Int get() = options.maxPlayers.coerceAtLeast(1)
    private val maxFrameLongSide: Double get() = options.maxFrameLongSide.coerceAtLeast(240.0)
    private val frameIntervalMs: Long get() = options.frameIntervalMs.coerceAtLeast(16L)
    private class Slot(val url: String, var itemId: Int) {
        var player: MediaPlayer? = null
        var prepared: Boolean = false
        var videoWidth: Int = 0
        var videoHeight: Int = 0
        var durationMs: Int = 0

        @Volatile var disposed: Boolean = false
        @Volatile var surfaceTexture: SurfaceTexture? = null
        @Volatile var surface: Surface? = null
        @Volatile var glTextureId: Int = 0
        @Volatile var frameWidth: Int = 0
        @Volatile var frameHeight: Int = 0

        // hasSurfaceFrame 在 GL 线程写、主线程预加载状态读取；其余标志只在 GL 线程读写。
        @Volatile var hasSurfaceFrame: Boolean = false
        var firstFrameDrawn: Boolean = false
        var forceNextFrame: Boolean = false
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val glThread = HandlerThread("FlashVideoGL").apply { start() }
    private val glHandler = Handler(glThread.looper)

    // ---- 主线程状态 ----
    private val slots = LinkedHashMap<String, Slot>()
    @Volatile private var activeUrl: String? = null
    @Volatile private var activeItemId: Int = 0
    @Volatile private var glActiveUrl: String? = null
    @Volatile private var glActiveItemId: Int = 0
    private var muted = true
    private var userPaused = false
    @Volatile private var playbackSpeed: Float = 1f
    @Volatile private var released = false
    private var lastTrafficSampleMs = 0L
    private var lastTrafficRxBytes = 0L
    private var hasTrafficSample = false

    private var prewarmQueue: ArrayDeque<FlashPlayerEntry> = ArrayDeque()
    private var prewarmDesiredUrls: Set<String> = emptySet()
    private var prewarmScheduled = false
    private val prewarmRunnable = object : Runnable {
        override fun run() {
            prewarmScheduled = false
            if (released) return
            while (prewarmQueue.isNotEmpty()) {
                val next = prewarmQueue.removeFirst()
                if (!prewarmDesiredUrls.contains(next.url)) continue
                if (slots.containsKey(next.url)) continue
                if (!options.prewarm) break
                if (slots.size >= maxPlayers) break
                val slot = createSlot(next.url, next.itemId)
                applyVolume(slot)
                if (prewarmQueue.isNotEmpty()) schedulePrewarm(PREWARM_STAGGER_MS)
                return
            }
        }
    }

    // ---- GL 线程状态（仅 glHandler 线程读写） ----
    // 用可空字段延迟到 GL 线程真正初始化时再取 EGL 常量，避免在 JVM 单测构造 ViewModel 时触发 Android stub。
    private var eglDisplay: EGLDisplay? = null
    private var eglContext: EGLContext? = null
    private var eglSurface: EGLSurface? = null
    private var eglConfig: EGLConfig? = null
    private var program = 0
    private var positionLocation = -1
    private var texCoordLocation = -1
    private var texMatrixLocation = -1
    private var samplerLocation = -1
    private var quadBuffer: FloatBuffer? = null
    private var texCoordBuffer: FloatBuffer? = null
    private val texMatrix = FloatArray(16)
    private var pbufferWidth = 0
    private var pbufferHeight = 0
    private var frameByteBuffer: ByteBuffer? = null
    private var lastFramePushMs = 0L
    private var glReleased = false

    // 帧缓冲池：GL 线程 acquire，主线程回调返回后 recycle；最多 3 帧在途，主线程来不及消费时 GL 线程直接丢帧。
    private val framePoolLock = Any()
    private val framePool = ArrayDeque<ByteArray>()
    private var frameInFlight = 0

    private val ticker = object : Runnable {
        override fun run() {
            if (released) return
            val slot = activeUrl?.let { slots[it] } ?: return
            val player = slot.player
            if (slot.prepared && player != null) {
                try {
                    val position = player.currentPosition
                    val duration = player.duration
                    val playing = player.isPlaying
                    onPosition(position, duration, !playing)
                    if (playing) sampleNetworkSpeed() else resetNetworkSpeedSample()
                } catch (_: IllegalStateException) {
                    // MediaPlayer 正在切换状态：忽略这一拍。
                }
            }
            mainHandler.postDelayed(this, POSITION_TICK_MS)
        }
    }

    init {
        glHandler.post { initGl() }
    }

    // ---- 主线程 API ----

    /**
     * 激活 [activeId]，并按 [entries]（当前、前 1、后 1、后 2，最多 4 条）分级预热相邻播放器。
     * 当前播放器若未就绪会在 onPrepared 后自动开始；[userPaused] 会重置为 false。
     */
    override fun playAround(entries: List<FlashPlayerEntry>, activeId: Int, muted: Boolean, autoPlay: Boolean) {
        if (released) return
        this.muted = muted
        if (autoPlay) userPaused = false
        val active = entries.firstOrNull { it.itemId == activeId && it.url.isNotBlank() }
        if (active == null) {
            stop()
            return
        }
        val desired = LinkedHashMap<String, FlashPlayerEntry>()
        desired[active.url] = active
        for (entry in entries) {
            if (entry.url.isBlank()) continue
            if (desired.size >= maxPlayers) break
            if (!desired.containsKey(entry.url)) desired[entry.url] = entry
        }

        // 1) 淘汰不再需要的槽位，并取消旧的预热队列。
        mainHandler.removeCallbacks(prewarmRunnable)
        prewarmScheduled = false
        val toRemove = slots.entries.filter { !desired.containsKey(it.key) }.map { it.key }
        for (key in toRemove) slots.remove(key)?.let(::disposeSlot)

        // 2) 暂停非活跃播放器；同一 URL 再次激活则从当前位置继续，不重复创建解码器。
        for ((key, slot) in slots) {
            if (key != active.url) {
                slot.player?.let { mp ->
                    if (slot.prepared) runCatching { if (mp.isPlaying) mp.pause() }
                }
            }
        }

        val sameActive = activeUrl == active.url
        activeUrl = active.url
        activeItemId = activeId
        glActiveUrl = active.url
        glActiveItemId = activeId

        // 3) 当前播放器：立即创建/复用，优先拿到解码器。
        val existing = slots[active.url]
        val activeSlot = if (existing != null) {
            existing.itemId = activeId
            existing
        } else {
            createSlot(active.url, activeId)
        }
        applyVolume(activeSlot)
        if (activeSlot.prepared) {
            if (autoPlay) {
                startPreparedSlot(activeSlot)
                if (!sameActive) {
                    mainHandler.removeCallbacks(ticker)
                    mainHandler.post(ticker)
                }
            } else if (sameActive) {
                applyVolume(activeSlot)
            }
        }
        // 复用旧槽位切回当前条时，若该槽已有真实帧，允许 GL 线程立即用缓存纹理刷一帧，避免闪回缩略图。
        glHandler.post {
            if (!activeSlot.disposed && activeSlot.hasSurfaceFrame) {
                activeSlot.forceNextFrame = true
                drainSlot(activeSlot, force = true, allowCached = true)
            }
        }

        // 4) 其余相邻条目排入分级预热队列：等当前条准备完成/已经就绪后再逐个创建，避免首开抢解码器。
        prewarmQueue = ArrayDeque()
        prewarmDesiredUrls = desired.keys
        if (options.prewarm) {
            for ((url, entry) in desired) {
                if (url == active.url) continue
                if (slots.containsKey(url)) continue
                prewarmQueue.addLast(entry)
            }
        }
        if (prewarmQueue.isNotEmpty()) {
            schedulePrewarm(if (activeSlot.prepared) PREWARM_IMMEDIATE_MS else PREWARM_AFTER_PREPARED_MS)
        }
    }

    override fun setMuted(muted: Boolean) {
        this.muted = muted
        for (slot in slots.values) applyVolume(slot)
    }

    /** ONE 播放器倍速（0.5x–2.0x）；仅在正在播放时立即套用，暂停/未就绪时在下次启动前补套用。 */
    override fun setPlaybackSpeed(speed: Float) {
        playbackSpeed = speed.coerceIn(0.5f, 2.0f)
        val slot = activeUrl?.let { slots[it] } ?: return
        val player = slot.player ?: return
        if (!slot.prepared) return
        if (runCatching { player.isPlaying }.getOrDefault(false)) applySpeed(slot)
    }

    private fun applySpeed(slot: Slot) {
        val player = slot.player ?: return
        runCatching {
            val params = player.playbackParams ?: PlaybackParams()
            params.speed = playbackSpeed
            params.pitch = 1f
            player.playbackParams = params
        }
    }

    /** ONE 单次播放器：每次播放前更新媒体请求头与起始续播位置（仅主线程调用；切换后自动清零）。 */
    override fun configureSinglePlayback(headers: Map<String, String>, startPositionMs: Int) {
        mediaHeaders = headers.toMap()
        pendingStartPositionMs = startPositionMs.coerceAtLeast(0)
    }

    private fun resetNetworkSpeedSample() {
        hasTrafficSample = false
        lastTrafficSampleMs = 0L
    }

    /** 实时网速：使用应用 UID 的 Rx 字节计数按 >=1 秒窗口求差，只做状态上报、不参与解码路径。 */
    private fun sampleNetworkSpeed() {
        val callback = onNetworkSpeed ?: return
        val rx = runCatching { TrafficStats.getUidRxBytes(Process.myUid()) }.getOrDefault(TrafficStats.UNSUPPORTED.toLong())
        if (rx < 0) {
            resetNetworkSpeedSample()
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

    override fun pause() {
        userPaused = true
        resetNetworkSpeedSample()
        if (onNetworkSpeed != null) onNetworkSpeed(0L)
        mainHandler.removeCallbacks(ticker)
        val slot = activeUrl?.let { slots[it] } ?: return
        val player = slot.player ?: return
        if (slot.prepared) {
            runCatching { if (player.isPlaying) player.pause() }
            onPosition(
                runCatching { player.currentPosition }.getOrDefault(0),
                runCatching { player.duration }.getOrDefault(slot.durationMs),
                true,
            )
        }
    }

    /**
     * 后台预加载当前条：只准备首条（不拉起相邻预热队列），保持暂停态等待进入页面后 resume。
     * 进入快闪页时直接复用已 prepared 的槽位，达到「打开即见视频」。
     */
    fun preload(entries: List<FlashPlayerEntry>, activeId: Int, muted: Boolean) {
        if (released) return
        userPaused = true
        playAround(entries.take(1), activeId, muted, autoPlay = false)
    }

    override fun resume() {
        userPaused = false
        val slot = activeUrl?.let { slots[it] } ?: return
        if (slot.prepared) startPreparedSlot(slot)
    }

    /** 精确 seek（API 26+ SEEK_CLOSEST）；越界自动夹取。 */
    override fun seekTo(positionMs: Int) {
        val slot = activeUrl?.let { slots[it] } ?: return
        val player = slot.player ?: return
        if (!slot.prepared) return
        val duration = runCatching { player.duration }.getOrDefault(0)
        val target = positionMs.coerceIn(0, max(duration, 0))
        runCatching { player.seekTo(target.toLong(), MediaPlayer.SEEK_CLOSEST) }
        if (userPaused) {
            // 暂停状态保持暂停，只等待 onSeekComplete / SurfaceTexture 新帧刷新画面。
            onPosition(target, duration, true)
        }
    }

    override fun currentPositionMs(): Int = currentPositionMsOrNull() ?: 0

    /**
     * 当前激活播放器已就绪时返回播放位置；播放器未激活/尚未 prepare 完成返回 null。
     * 对应 Swift FlashPlaybackCenter.currentTime(for:) 的 nil 语义：识图截帧时回退到 1.0 秒。
     */
    override fun currentPositionMsOrNull(): Int? {
        val slot = activeUrl?.let { slots[it] } ?: return null
        if (!slot.prepared) return null
        val value = runCatching { slot.player?.currentPosition ?: 0 }.getOrDefault(0)
        return if (value >= 0) value else null
    }

    /** 离开快闪页：暂停并释放全部预热播放器（保留 GL 线程供再次进入复用）。 */
    override fun stop() {
        mainHandler.removeCallbacks(ticker)
        mainHandler.removeCallbacks(prewarmRunnable)
        prewarmScheduled = false
        prewarmQueue.clear()
        prewarmDesiredUrls = emptySet()
        activeUrl = null
        activeItemId = 0
        glActiveUrl = null
        glActiveItemId = 0
        userPaused = false
        resetNetworkSpeedSample()
        for (slot in slots.values) disposeSlot(slot)
        slots.clear()
        glHandler.post { lastFramePushMs = 0L }
    }

    override fun release() {
        if (released) return
        released = true
        stop()
        glHandler.post {
            releaseGl()
            glReleased = true
            glHandler.removeCallbacksAndMessages(null)
            glThread.quitSafely()
        }
    }

    private fun schedulePrewarm(delayMs: Long) {
        mainHandler.removeCallbacks(prewarmRunnable)
        prewarmScheduled = true
        mainHandler.postDelayed(prewarmRunnable, delayMs.coerceAtLeast(0L))
    }

    private fun createSlot(url: String, itemId: Int): Slot {
        val slot = Slot(url, itemId)
        slots[url] = slot
        glHandler.post {
            if (slot.disposed || glReleased) return@post
            ensureGl()
            if (glContextInvalid()) return@post
            val textures = IntArray(1)
            GLES20.glGenTextures(1, textures, 0)
            val textureId = textures[0]
            GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, textureId)
            GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR)
            GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR)
            GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE)
            GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE)
            val frameWidth = DEFAULT_FRAME_WIDTH
            val frameHeight = DEFAULT_FRAME_HEIGHT
            val texture = SurfaceTexture(textureId)
            texture.setDefaultBufferSize(frameWidth, frameHeight)
            texture.setOnFrameAvailableListener({
                if (!slot.disposed && !glReleased) {
                    slot.hasSurfaceFrame = true
                    val force = !slot.firstFrameDrawn || slot.forceNextFrame
                    slot.forceNextFrame = false
                    drainSlot(slot, force = force)
                }
            }, glHandler)
            slot.glTextureId = textureId
            slot.surfaceTexture = texture
            slot.frameWidth = frameWidth
            slot.frameHeight = frameHeight
            mainHandler.post {
                if (slot.disposed || released || slots[url] !== slot) return@post
                slot.surface = Surface(texture)
                prepareSlotOnMain(slot)
            }
        }
        return slot
    }

    private fun prepareSlotOnMain(slot: Slot) {
        val surface = slot.surface ?: return
        val player = MediaPlayer()
        slot.player = player
        slot.prepared = false
        player.setLooping(options.loop)
        // 等价 Swift configureAudioSession 的 .ambient + .moviePlayback：按媒体/影片类型输出，不抢占系统音频焦点。
        runCatching {
            player.setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE)
                    .build()
            )
        }
        applyVolume(slot)
        player.setOnPreparedListener { mp ->
            if (slot.player !== mp || slot.disposed) return@setOnPreparedListener
            slot.prepared = true
            slot.durationMs = runCatching { mp.duration }.getOrDefault(0)
            slot.videoWidth = runCatching { mp.videoWidth }.getOrDefault(0)
            slot.videoHeight = runCatching { mp.videoHeight }.getOrDefault(0)
            if (slot.videoWidth > 0 && slot.videoHeight > 0) {
                glHandler.post { configureSlotFrameSize(slot, slot.videoWidth, slot.videoHeight) }
            }
            val pendingSeek = pendingStartPositionMs
            pendingStartPositionMs = 0
            if (pendingSeek > 0 && slot.durationMs > pendingSeek) {
                runCatching { mp.seekTo(pendingSeek.toLong(), MediaPlayer.SEEK_CLOSEST) }
            }
            if (activeUrl == slot.url) {
                if (!userPaused) {
                    startPreparedSlot(slot)
                    mainHandler.removeCallbacks(ticker)
                    mainHandler.post(ticker)
                    // 当前条已就绪：启动相邻条的分级预热，且不强制 drainSlot（等待真实 SurfaceTexture 帧）。
                    if (!prewarmScheduled && prewarmQueue.isNotEmpty()) {
                        schedulePrewarm(PREWARM_IMMEDIATE_MS)
                    }
                } else {
                    onPrepared(activeItemId, slot.durationMs, slot.videoWidth, slot.videoHeight)
                    // 第二十五轮续：暂停预加载时定位到 1ms，促使硬解器渲染首帧并经 GL 读回缓存，
                    // 用户点开快闪页时 UiUi ImageView 直接有首帧，不等下一次 onFrameAvailable 才出画。
                    if (!slot.hasSurfaceFrame) {
                        runCatching { mp.seekTo(1L, MediaPlayer.SEEK_CLOSEST_SYNC) }
                    }
                }
            }
        }
        player.setOnVideoSizeChangedListener { mp, width, height ->
            if (slot.player !== mp || slot.disposed || width <= 0 || height <= 0) return@setOnVideoSizeChangedListener
            slot.videoWidth = width
            slot.videoHeight = height
            glHandler.post { configureSlotFrameSize(slot, width, height) }
            if (activeUrl == slot.url && slot.prepared) {
                onPrepared(activeItemId, slot.durationMs, width, height)
            }
        }
        player.setOnErrorListener { mp, what, extra ->
            if (slot.player !== mp || slot.disposed) return@setOnErrorListener true
            val wasActive = activeUrl == slot.url
            slot.prepared = false
            if (wasActive) {
                onError("播放失败（$what/$extra）")
            }
            mainHandler.post {
                if (slots[slot.url] === slot) {
                    slots.remove(slot.url)
                    disposeSlot(slot)
                }
            }
            true
        }
        player.setOnCompletionListener { mp ->
            if (slot.player !== mp || slot.disposed || options.loop) return@setOnCompletionListener
            if (activeUrl != slot.url) return@setOnCompletionListener
            val duration = runCatching { mp.duration }.getOrDefault(slot.durationMs)
            onPosition(duration, duration, true)
            onFinished?.invoke()
        }
        player.setOnSeekCompleteListener { mp ->
            if (slot.player !== mp || slot.disposed) return@setOnSeekCompleteListener
            if (activeUrl != slot.url || !slot.prepared) return@setOnSeekCompleteListener
            val pos = runCatching { mp.currentPosition }.getOrDefault(0)
            val dur = runCatching { mp.duration }.getOrDefault(slot.durationMs)
            val playing = runCatching { mp.isPlaying }.getOrDefault(false)
            onPosition(pos, dur, !playing)
            // seek 不直接读回：等待 SurfaceTexture 下一帧回调并强制推送一次，避免把旧帧/黑帧当 seek 结果。
            glHandler.post {
                if (!slot.disposed) {
                    slot.forceNextFrame = true
                }
            }
        }
        try {
            player.setSurface(surface)
            if (mediaHeaders.isEmpty() || options.context == null) {
                player.setDataSource(slot.url)
            } else {
                player.setDataSource(options.context, Uri.parse(slot.url), mediaHeaders)
            }
            player.prepareAsync()
        } catch (error: IOException) {
            onSlotOpenFailed(slot, "无法打开视频：${error.message ?: "IO 错误"}")
        } catch (error: IllegalStateException) {
            onSlotOpenFailed(slot, "播放器状态异常：${error.message ?: "IllegalState"}")
        } catch (error: SecurityException) {
            onSlotOpenFailed(slot, "无权限播放该视频")
        }
    }

    private fun onSlotOpenFailed(slot: Slot, message: String) {
        val wasActive = activeUrl == slot.url
        if (slots[slot.url] === slot) {
            slots.remove(slot.url)
            disposeSlot(slot)
        }
        if (wasActive) onError(message)
    }

    private fun startPreparedSlot(slot: Slot) {
        if (!slot.prepared) return
        val player = slot.player ?: return
        applyVolume(slot)
        if (!userPaused) {
            applySpeed(slot)
            runCatching { if (!player.isPlaying) player.start() }
        } else {
            runCatching { if (player.isPlaying) player.pause() }
        }
        onPrepared(
            activeItemId,
            runCatching { player.duration }.getOrDefault(slot.durationMs),
            slot.videoWidth,
            slot.videoHeight,
        )
        if (!userPaused) {
            mainHandler.removeCallbacks(ticker)
            mainHandler.post(ticker)
        }
    }

    private fun disposeSlot(slot: Slot) {
        if (slot.disposed) return
        slot.disposed = true
        val player = slot.player
        slot.player = null
        slot.prepared = false
        if (player != null) {
            runCatching { player.setSurface(null) }
            runCatching { player.reset() }
            runCatching { player.release() }
        }
        val surface = slot.surface
        slot.surface = null
        runCatching { surface?.release() }
        glHandler.post {
            val texture = slot.surfaceTexture
            slot.surfaceTexture = null
            runCatching {
                texture?.setOnFrameAvailableListener(null)
                texture?.release()
            }
            val textureId = slot.glTextureId
            slot.glTextureId = 0
            if (textureId != 0 && !glContextInvalid()) {
                runCatching { GLES20.glDeleteTextures(1, intArrayOf(textureId), 0) }
            }
        }
    }

    private fun applyVolume(slot: Slot) {
        val player = slot.player ?: return
        val volume = if (muted || slot.url != activeUrl) 0f else 1f
        runCatching { player.setVolume(volume, volume) }
    }

    // ---- GL 线程实现 ----

    private fun acquireFrameBuffer(size: Int): ByteArray? = synchronized(framePoolLock) {
        if (frameInFlight >= MAX_INFLIGHT_FRAMES) return null
        var picked: ByteArray? = null
        while (framePool.isNotEmpty()) {
            val candidate = framePool.removeLast()
            if (candidate.size == size) {
                picked = candidate
                break
            }
        }
        val buffer = picked ?: ByteArray(size)
        frameInFlight++
        buffer
    }

    private fun recycleFrameBuffer(buffer: ByteArray) {
        synchronized(framePoolLock) {
            frameInFlight = max(0, frameInFlight - 1)
            if (frameInFlight == 0) {
                framePool.clear()
            }
            if (framePool.size < MAX_INFLIGHT_FRAMES) {
                framePool.addLast(buffer)
            }
        }
    }

    private fun glContextInvalid(): Boolean =
        glReleased || eglContext == null || eglDisplay == null

    private fun ensureGl() {
        if (!glContextInvalid()) return
        try {
            initGlLocked()
        } catch (error: RuntimeException) {
            onError("视频渲染初始化失败：${error.message ?: error.javaClass.simpleName}")
        }
    }

    private fun initGl() {
        ensureGl()
    }

    private fun initGlLocked() {
        val display = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY)
        if (display == EGL14.EGL_NO_DISPLAY) throw IllegalStateException("no EGL display")
        val version = IntArray(2)
        if (!EGL14.eglInitialize(display, version, 0, version, 1)) throw IllegalStateException("eglInitialize failed")
        val configAttributes = intArrayOf(
            EGL14.EGL_RENDERABLE_TYPE, EGL14.EGL_OPENGL_ES2_BIT,
            EGL14.EGL_SURFACE_TYPE, EGL14.EGL_PBUFFER_BIT,
            EGL14.EGL_RED_SIZE, 8,
            EGL14.EGL_GREEN_SIZE, 8,
            EGL14.EGL_BLUE_SIZE, 8,
            EGL14.EGL_ALPHA_SIZE, 8,
            EGL14.EGL_NONE,
        )
        val configs = arrayOfNulls<EGLConfig>(1)
        val configCount = IntArray(1)
        if (!EGL14.eglChooseConfig(display, configAttributes, 0, configs, 0, 1, configCount, 0) || configCount[0] <= 0) {
            throw IllegalStateException("no EGL config")
        }
        val config = configs[0] ?: throw IllegalStateException("null EGL config")
        val contextAttributes = intArrayOf(EGL14.EGL_CONTEXT_CLIENT_VERSION, 2, EGL14.EGL_NONE)
        val context = EGL14.eglCreateContext(display, config, EGL14.EGL_NO_CONTEXT, contextAttributes, 0)
        if (context == EGL14.EGL_NO_CONTEXT) throw IllegalStateException("eglCreateContext failed")
        eglDisplay = display
        eglConfig = config
        eglContext = context
        createPbuffer(DEFAULT_FRAME_WIDTH, DEFAULT_FRAME_HEIGHT)
        pbufferWidth = DEFAULT_FRAME_WIDTH
        pbufferHeight = DEFAULT_FRAME_HEIGHT

        val (programId, position, texCoord, texMatrixLoc, sampler) = buildProgram()
        program = programId
        positionLocation = position
        texCoordLocation = texCoord
        texMatrixLocation = texMatrixLoc
        samplerLocation = sampler
        quadBuffer = floatArrayOf(-1f, -1f, 1f, -1f, -1f, 1f, 1f, 1f).toFloatBuffer()
        // SurfaceTexture 的标准顶点/纹理坐标配对：左下(0,0)、右下(1,0)、左上(0,1)、右上(1,1)，
        // 统一由 getTransformMatrix 处理缓冲方向；GL 读回后再由 FrameImageSource 翻转一次行序得到顶行优先。
        // 旧实现把纹理 V 轴预先翻成 (0,1)/(0,0)，与 SurfaceTexture 矩阵及读回行翻转叠加后画面上下颠倒。
        texCoordBuffer = floatArrayOf(0f, 0f, 1f, 0f, 0f, 1f, 1f, 1f).toFloatBuffer()
    }

    private fun createPbuffer(width: Int, height: Int) {
        if (glContextInvalid()) return
        val display = eglDisplay ?: return
        val context = eglContext ?: return
        val config = eglConfig ?: return
        val oldSurface = eglSurface
        if (oldSurface != null && oldSurface != EGL14.EGL_NO_SURFACE) {
            EGL14.eglMakeCurrent(display, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT)
            EGL14.eglDestroySurface(display, oldSurface)
            eglSurface = null
        }
        val attributes = intArrayOf(
            EGL14.EGL_WIDTH, max(2, width),
            EGL14.EGL_HEIGHT, max(2, height),
            EGL14.EGL_NONE,
        )
        val surface = EGL14.eglCreatePbufferSurface(display, config, attributes, 0)
        if (surface == EGL14.EGL_NO_SURFACE) throw IllegalStateException("eglCreatePbufferSurface failed")
        if (!EGL14.eglMakeCurrent(display, surface, surface, context)) {
            EGL14.eglDestroySurface(display, surface)
            throw IllegalStateException("eglMakeCurrent failed")
        }
        eglSurface = surface
        pbufferWidth = max(2, width)
        pbufferHeight = max(2, height)
    }

    /** 按视频原始尺寸与长边上限决定该槽位的读回分辨率，并通知 SurfaceTexture 使用同尺寸缓冲。 */
    private fun configureSlotFrameSize(slot: Slot, videoWidth: Int, videoHeight: Int) {
        if (slot.disposed || glContextInvalid()) return
        if (videoWidth <= 0 || videoHeight <= 0) return
        val scale = min(1.0, maxFrameLongSide / max(videoWidth, videoHeight).toDouble())
        val width = max(2, (videoWidth * scale).roundToInt())
        val height = max(2, (videoHeight * scale).roundToInt())
        if (slot.frameWidth == width && slot.frameHeight == height) return
        slot.surfaceTexture?.setDefaultBufferSize(width, height)
        slot.frameWidth = width
        slot.frameHeight = height
        slot.forceNextFrame = true
    }

    private fun drainSlot(slot: Slot, force: Boolean = false, allowCached: Boolean = false) {
        if (slot.disposed || glReleased) return
        val texture = slot.surfaceTexture ?: return
        if (glContextInvalid()) return
        if (!slot.hasSurfaceFrame && !allowCached) {
            // 尚未收到真实视频帧：绝不能用 GL 清屏黑帧充当首帧（首次打开黑色方块的根因）。
            return
        }
        try {
            texture.updateTexImage()
        } catch (_: RuntimeException) {
            return
        }
        slot.hasSurfaceFrame = true
        if (activeUrl != slot.url) return
        val textureId = slot.glTextureId
        val frameWidth = slot.frameWidth
        val frameHeight = slot.frameHeight
        if (frameWidth <= 0 || frameHeight <= 0 || textureId == 0 || program == 0) return
        val now = SystemClock.uptimeMillis()
        if (!force && now - lastFramePushMs < frameIntervalMs) return
        val pixels = acquireFrameBuffer(frameWidth * frameHeight * 4)
        if (pixels == null) {
            // 主线程尚未消费完上一批帧：直接丢弃这一帧，避免回调与 900KB 缓冲在主线程排队雪崩。
            return
        }
        lastFramePushMs = now

        try {
            if (pbufferWidth != frameWidth || pbufferHeight != frameHeight) {
                createPbuffer(frameWidth, frameHeight)
            }
        } catch (_: RuntimeException) {
            recycleFrameBuffer(pixels)
            return
        }
        texture.getTransformMatrix(texMatrix)
        GLES20.glViewport(0, 0, frameWidth, frameHeight)
        GLES20.glClearColor(0f, 0f, 0f, 1f)
        GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT)
        GLES20.glUseProgram(program)
        val quad = quadBuffer ?: run {
            recycleFrameBuffer(pixels)
            return
        }
        val texCoords = texCoordBuffer ?: run {
            recycleFrameBuffer(pixels)
            return
        }
        quad.position(0)
        texCoords.position(0)
        GLES20.glEnableVertexAttribArray(positionLocation)
        GLES20.glVertexAttribPointer(positionLocation, 2, GLES20.GL_FLOAT, false, 0, quad)
        GLES20.glEnableVertexAttribArray(texCoordLocation)
        GLES20.glVertexAttribPointer(texCoordLocation, 2, GLES20.GL_FLOAT, false, 0, texCoords)
        GLES20.glUniformMatrix4fv(texMatrixLocation, 1, false, texMatrix, 0)
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
        GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, textureId)
        GLES20.glUniform1i(samplerLocation, 0)
        GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4)
        GLES20.glDisableVertexAttribArray(positionLocation)
        GLES20.glDisableVertexAttribArray(texCoordLocation)

        val size = frameWidth * frameHeight * 4
        var buffer = frameByteBuffer
        if (buffer == null || buffer.capacity() < size) {
            buffer = ByteBuffer.allocateDirect(size).order(ByteOrder.nativeOrder())
            frameByteBuffer = buffer
        }
        buffer.position(0)
        GLES20.glReadPixels(0, 0, frameWidth, frameHeight, GLES20.GL_RGBA, GLES20.GL_UNSIGNED_BYTE, buffer)
        buffer.position(0)
        buffer.get(pixels, 0, size)
        slot.firstFrameDrawn = true
        val itemId = glActiveItemId
        mainHandler.post {
            val accepted = !released && activeItemId == itemId && activeUrl == slot.url
            if (accepted) {
                onFrame(itemId, frameWidth, frameHeight, pixels)
            }
            recycleFrameBuffer(pixels)
        }
    }

    private fun releaseGl() {
        for (slot in slots.values) {
            val texture = slot.surfaceTexture
            slot.surfaceTexture = null
            runCatching {
                texture?.setOnFrameAvailableListener(null)
                texture?.release()
            }
            val textureId = slot.glTextureId
            slot.glTextureId = 0
            if (textureId != 0 && eglContext != null) {
                runCatching { GLES20.glDeleteTextures(1, intArrayOf(textureId), 0) }
            }
        }
        val display = eglDisplay
        if (display != null) {
            EGL14.eglMakeCurrent(display, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT)
            val surface = eglSurface
            if (surface != null && surface != EGL14.EGL_NO_SURFACE) {
                EGL14.eglDestroySurface(display, surface)
                eglSurface = null
            }
            val context = eglContext
            if (context != null && context != EGL14.EGL_NO_CONTEXT) {
                EGL14.eglDestroyContext(display, context)
                eglContext = null
            }
            EGL14.eglTerminate(display)
            eglDisplay = null
        }
        program = 0
    }

    private fun buildProgram(): Tuple5<Int, Int, Int, Int, Int> {
        val vertexShader = compileShader(GLES20.GL_VERTEX_SHADER, VERTEX_SHADER)
        val fragmentShader = compileShader(GLES20.GL_FRAGMENT_SHADER, FRAGMENT_SHADER)
        val programId = GLES20.glCreateProgram()
        GLES20.glAttachShader(programId, vertexShader)
        GLES20.glAttachShader(programId, fragmentShader)
        GLES20.glLinkProgram(programId)
        val linkStatus = IntArray(1)
        GLES20.glGetProgramiv(programId, GLES20.GL_LINK_STATUS, linkStatus, 0)
        if (linkStatus[0] == 0) {
            val log = GLES20.glGetProgramInfoLog(programId)
            GLES20.glDeleteProgram(programId)
            throw IllegalStateException("program link failed: $log")
        }
        GLES20.glDeleteShader(vertexShader)
        GLES20.glDeleteShader(fragmentShader)
        return Tuple5(
            programId,
            GLES20.glGetAttribLocation(programId, "aPosition"),
            GLES20.glGetAttribLocation(programId, "aTexCoord"),
            GLES20.glGetUniformLocation(programId, "uTexMatrix"),
            GLES20.glGetUniformLocation(programId, "sTexture"),
        )
    }

    private fun compileShader(type: Int, source: String): Int {
        val shader = GLES20.glCreateShader(type)
        GLES20.glShaderSource(shader, source)
        GLES20.glCompileShader(shader)
        val status = IntArray(1)
        GLES20.glGetShaderiv(shader, GLES20.GL_COMPILE_STATUS, status, 0)
        if (status[0] == 0) {
            val log = GLES20.glGetShaderInfoLog(shader)
            GLES20.glDeleteShader(shader)
            throw IllegalStateException("shader compile failed: $log")
        }
        return shader
    }

    private fun FloatArray.toFloatBuffer(): FloatBuffer =
        ByteBuffer.allocateDirect(size * 4).order(ByteOrder.nativeOrder()).asFloatBuffer().apply {
            put(this@toFloatBuffer)
            position(0)
        }

    private data class Tuple5<A, B, C, D, E>(val a: A, val b: B, val c: C, val d: D, val e: E)

    private companion object {
        const val MAX_PLAYERS = 4
        const val MIN_FRAME_INTERVAL_MS = 33L
        const val POSITION_TICK_MS = 250L
        const val NETWORK_SAMPLE_INTERVAL_MS = 1000L
        const val PREWARM_IMMEDIATE_MS = 120L
        const val PREWARM_AFTER_PREPARED_MS = 260L
        const val PREWARM_STAGGER_MS = 160L
        const val MAX_INFLIGHT_FRAMES = 3
        const val MAX_FRAME_LONG_SIDE = 640.0
        const val DEFAULT_FRAME_WIDTH = 640
        const val DEFAULT_FRAME_HEIGHT = 360

        const val VERTEX_SHADER = """
            attribute vec2 aPosition;
            attribute vec2 aTexCoord;
            uniform mat4 uTexMatrix;
            varying vec2 vTexCoord;
            void main() {
                gl_Position = vec4(aPosition, 0.0, 1.0);
                vTexCoord = (uTexMatrix * vec4(aTexCoord, 0.0, 1.0)).xy;
            }
        """

        const val FRAGMENT_SHADER = """
            #extension GL_OES_EGL_image_external : require
            precision mediump float;
            varying vec2 vTexCoord;
            uniform samplerExternalOES sTexture;
            void main() {
                gl_FragColor = texture2D(sTexture, vTexCoord);
            }
        """
    }
}
