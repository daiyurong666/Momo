package com.hzs.mo.ui.player

import android.graphics.SurfaceTexture
import android.opengl.EGL14
import android.opengl.EGLConfig
import android.opengl.EGLContext
import android.opengl.EGLDisplay
import android.opengl.EGLSurface
import android.opengl.GLES11Ext
import android.opengl.GLES20
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.SystemClock
import android.view.Surface
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * 把任意输出到 Android [Surface] 的播放内核（ExoPlayer / MPV）转换成 UiUi ImageView 可消费的 RGBA 帧。
 *
 * 与快闪页已自证的 MediaPlayer EGL 读回通路保持同样的边界：
 *  - SurfaceTexture 的真实 onFrameAvailable 是唯一读回入口，绝不用 GL 清屏黑帧充当首帧；
 *  - 最多 3 个字节缓冲轮转，主线程未消费时直接丢帧，避免 900KB/帧分配与排队；
 *  - 读回顺序自下而上，由 native FrameImageSource 统一翻转。
 */
class SurfaceFramePipeline(
    private val maxFrameLongSide: Double,
    private val frameIntervalMs: Long,
    private val onSurfaceReady: (Surface) -> Unit,
    private val onFrame: (width: Int, height: Int, rgbaBottomUp: ByteArray) -> Unit,
    private val onError: (String) -> Unit,
) {
    private val mainHandler = Handler(Looper.getMainLooper())
    private val glThread = HandlerThread("KernelVideoGL").apply { start() }
    private val glHandler = Handler(glThread.looper)

    private var eglDisplay: EGLDisplay? = null
    private var eglConfig: EGLConfig? = null
    private var eglContext: EGLContext? = null
    private var eglSurface: EGLSurface? = null
    private var pbufferWidth = DEFAULT_FRAME_WIDTH
    private var pbufferHeight = DEFAULT_FRAME_HEIGHT
    private var program = 0
    private var positionLocation = -1
    private var texCoordLocation = -1
    private var texMatrixLocation = -1
    private var samplerLocation = -1
    private var quadBuffer: FloatBuffer? = null
    private var texCoordBuffer: FloatBuffer? = null
    private val texMatrix = FloatArray(16)
    private var frameByteBuffer: ByteBuffer? = null

    private var textureId = 0
    private var surfaceTexture: SurfaceTexture? = null
    private var surface: Surface? = null
    private var frameWidth = DEFAULT_FRAME_WIDTH
    private var frameHeight = DEFAULT_FRAME_HEIGHT
    private var forceNextFrame = true
    private var lastFramePushMs = 0L

    @Volatile private var hasSurfaceFrame = false
    @Volatile private var released = false
    @Volatile private var glReleased = false
    @Volatile private var sessionToken = 0

    private val framePoolLock = Any()
    private val framePool: ArrayDeque<ByteArray> = ArrayDeque(MAX_INFLIGHT_FRAMES)
    private var framesInFlight = 0

    init {
        glHandler.post { initGl() }
    }

    fun setSessionToken(token: Int) {
        sessionToken = token
    }

    fun configureVideoSize(videoWidth: Int, videoHeight: Int) {
        if (released || videoWidth <= 0 || videoHeight <= 0) return
        glHandler.post {
            if (released || glReleased) return@post
            val scale = min(1.0, maxFrameLongSide / max(videoWidth, videoHeight).toDouble())
            val width = max(2, (videoWidth * scale).roundToInt())
            val height = max(2, (videoHeight * scale).roundToInt())
            if (frameWidth == width && frameHeight == height) return@post
            frameWidth = width
            frameHeight = height
            forceNextFrame = true
            runCatching { surfaceTexture?.setDefaultBufferSize(width, height) }
        }
    }

    fun release() {
        if (released) return
        released = true
        glHandler.post {
            if (glReleased) return@post
            glReleased = true
            runCatching {
                surfaceTexture?.setOnFrameAvailableListener(null)
                surfaceTexture?.release()
            }
            surfaceTexture = null
            runCatching { surface?.release() }
            surface = null
            if (textureId != 0 && eglContext != null) {
                runCatching { GLES20.glDeleteTextures(1, intArrayOf(textureId), 0) }
            }
            textureId = 0
            releaseGl()
            glHandler.removeCallbacksAndMessages(null)
            glThread.quitSafely()
        }
    }

    private fun initGl() {
        if (released) return
        try {
            initGlLocked()
            val textures = IntArray(1)
            GLES20.glGenTextures(1, textures, 0)
            textureId = textures[0]
            GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, textureId)
            GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR)
            GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR)
            GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE)
            GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE)
            val texture = SurfaceTexture(textureId)
            texture.setDefaultBufferSize(frameWidth, frameHeight)
            texture.setOnFrameAvailableListener({
                if (released || glReleased) return@setOnFrameAvailableListener
                hasSurfaceFrame = true
                val force = forceNextFrame
                forceNextFrame = false
                drain(force = force)
            }, glHandler)
            surfaceTexture = texture
            val outSurface = Surface(texture)
            surface = outSurface
            mainHandler.post { if (!released) onSurfaceReady(outSurface) }
        } catch (error: RuntimeException) {
            val message = "视频帧渲染初始化失败：${error.message ?: error.javaClass.simpleName}"
            mainHandler.post { if (!released) onError(message) }
        }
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
        program = programId
        positionLocation = GLES20.glGetAttribLocation(programId, "aPosition")
        texCoordLocation = GLES20.glGetAttribLocation(programId, "aTexCoord")
        texMatrixLocation = GLES20.glGetUniformLocation(programId, "uTexMatrix")
        samplerLocation = GLES20.glGetUniformLocation(programId, "sTexture")
        quadBuffer = floatArrayOf(-1f, -1f, 1f, -1f, -1f, 1f, 1f, 1f).toFloatBuffer()
        texCoordBuffer = floatArrayOf(0f, 0f, 1f, 0f, 0f, 1f, 1f, 1f).toFloatBuffer()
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

    private fun createPbuffer(width: Int, height: Int) {
        val display = eglDisplay ?: return
        val context = eglContext ?: return
        val config = eglConfig ?: return
        val oldSurface = eglSurface
        if (oldSurface != null && oldSurface != EGL14.EGL_NO_SURFACE) {
            EGL14.eglMakeCurrent(display, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT)
            EGL14.eglDestroySurface(display, oldSurface)
            eglSurface = null
        }
        val attributes = intArrayOf(EGL14.EGL_WIDTH, max(2, width), EGL14.EGL_HEIGHT, max(2, height), EGL14.EGL_NONE)
        val outSurface = EGL14.eglCreatePbufferSurface(display, config, attributes, 0)
        if (outSurface == EGL14.EGL_NO_SURFACE) throw IllegalStateException("eglCreatePbufferSurface failed")
        if (!EGL14.eglMakeCurrent(display, outSurface, outSurface, context)) {
            EGL14.eglDestroySurface(display, outSurface)
            throw IllegalStateException("eglMakeCurrent failed")
        }
        eglSurface = outSurface
        pbufferWidth = max(2, width)
        pbufferHeight = max(2, height)
    }

    private fun drain(force: Boolean) {
        if (released || glReleased) return
        val texture = surfaceTexture ?: return
        if (!hasSurfaceFrame) return
        try {
            texture.updateTexImage()
        } catch (_: RuntimeException) {
            return
        }
        val now = SystemClock.uptimeMillis()
        if (!force && now - lastFramePushMs < frameIntervalMs) return
        val width = frameWidth
        val height = frameHeight
        val currentTextureId = textureId
        if (width <= 0 || height <= 0 || currentTextureId == 0 || program == 0) return
        val pixels = acquireFrameBuffer(width * height * 4) ?: return
        lastFramePushMs = now
        try {
            if (pbufferWidth != width || pbufferHeight != height) createPbuffer(width, height)
        } catch (_: RuntimeException) {
            recycleFrameBuffer(pixels)
            return
        }
        texture.getTransformMatrix(texMatrix)
        GLES20.glViewport(0, 0, width, height)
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
        GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, currentTextureId)
        GLES20.glUniform1i(samplerLocation, 0)
        GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4)
        GLES20.glDisableVertexAttribArray(positionLocation)
        GLES20.glDisableVertexAttribArray(texCoordLocation)

        val size = width * height * 4
        var buffer = frameByteBuffer
        if (buffer == null || buffer.capacity() < size) {
            buffer = ByteBuffer.allocateDirect(size).order(ByteOrder.nativeOrder())
            frameByteBuffer = buffer
        }
        buffer.position(0)
        GLES20.glReadPixels(0, 0, width, height, GLES20.GL_RGBA, GLES20.GL_UNSIGNED_BYTE, buffer)
        buffer.position(0)
        buffer.get(pixels, 0, size)
        val token = sessionToken
        mainHandler.post {
            if (!released && sessionToken == token) onFrame(width, height, pixels)
            recycleFrameBuffer(pixels)
        }
    }

    private fun acquireFrameBuffer(size: Int): ByteArray? = synchronized(framePoolLock) {
        if (framesInFlight >= MAX_INFLIGHT_FRAMES) return null
        val buffer = framePool.removeFirstOrNull()?.takeIf { it.size == size } ?: ByteArray(size)
        framesInFlight += 1
        buffer
    }

    private fun recycleFrameBuffer(buffer: ByteArray) {
        synchronized(framePoolLock) {
            framesInFlight = (framesInFlight - 1).coerceAtLeast(0)
            if (framePool.size < MAX_INFLIGHT_FRAMES) framePool.addLast(buffer)
        }
    }

    private fun releaseGl() {
        val display = eglDisplay
        if (display != null) {
            EGL14.eglMakeCurrent(display, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT)
            val outSurface = eglSurface
            if (outSurface != null && outSurface != EGL14.EGL_NO_SURFACE) {
                EGL14.eglDestroySurface(display, outSurface)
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

    private fun FloatArray.toFloatBuffer(): FloatBuffer =
        ByteBuffer.allocateDirect(size * 4).order(ByteOrder.nativeOrder()).asFloatBuffer().apply {
            put(this@toFloatBuffer)
            position(0)
        }

    companion object {
        private const val MAX_INFLIGHT_FRAMES = 3
        private const val DEFAULT_FRAME_WIDTH = 640
        private const val DEFAULT_FRAME_HEIGHT = 360

        private const val VERTEX_SHADER = """
            attribute vec2 aPosition;
            attribute vec2 aTexCoord;
            uniform mat4 uTexMatrix;
            varying vec2 vTexCoord;
            void main() {
                gl_Position = vec4(aPosition, 0.0, 1.0);
                vTexCoord = (uTexMatrix * vec4(aTexCoord, 0.0, 1.0)).xy;
            }
        """

        private const val FRAGMENT_SHADER = """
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