package com.hzs.mo.ui.host

import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.text.InputType
import android.text.TextUtils
import android.util.Log
import android.view.KeyEvent
import android.view.Surface
import android.view.SurfaceHolder
import android.view.inputmethod.BaseInputConnection
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.view.inputmethod.InputMethodManager
import com.hzs.mo.data.MomStorage
import com.hzs.mo.data.MomStoragePaths
import me.ktiays.uiui.UiUiHostView
import me.ktiays.uiui.UiUiHostView.HostDelegate
import java.io.File
import java.time.LocalDateTime
import java.time.format.DateTimeFormatter
import java.util.Locale
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.atomic.AtomicBoolean

/**
 * UiUiHostView 的子类：增加供 native 层（libUiUiShell.so）回调的公开方法。
 *
 *  - 点按底栏 tab：native 的 ShellRootViewController 通过 JNI 调 [onTabSelectedFromNative]；
 *  - 快闪页用户事件：native 的 FlashPageView / FlashRecognitionOverlay 通过 JNI 调 [onFlashEventFromNative]，
 *    事件字符串形如 `active|2`、`refresh`、`mute`、`favorite`、`download`、`recognize`、`recognizeClose`、
 *    `recognizeSelect|0`、`recognizeSearch|ABC-123`、`searchBeginEdit|abc`、`searchSubmit|abc`、
 *    `searchLoadMore`、`searchClose`、`searchCover|jav|3`、`playPause`、`scrubBegan`、`scrub|12345`、
 *    `scrubEnded`、`seek|12345`、`rotate|landscape`、`retry`；
 *  - 设置页用户事件：native 的 SettingsPageView 通过 JNI 调 [onSettingsEventFromNative]；
 *  - 渲染诊断：IPR 渲染错误经 native 诊断 sink 回调 [onNativeRenderDiagnosticFromNative]，同时写 logcat 与
 *    `mom/Logs/render.log` 便于真机取证；
 *  - 搜索关键词输入：只通过系统 [InputMethodManager] 调起软键盘，并用 [BaseInputConnection] 接收/回显文本，
 *    不创建任何原生输入框控件（全部界面仍由 UiUi 绘制）。
 */
class ShellHostView(context: Context, delegate: HostDelegate) : UiUiHostView(context, delegate) {

    /** 底栏 tab 被点按：0=媒体库，1=快闪，2=发现，3=订阅，4=设置。 */
    var tabSelectedListener: (Int) -> Unit = {}

    /** 快闪页用户事件（见类注释的事件表）。 */
    var flashEventListener: (String) -> Unit = {}

    /** 设置页用户事件（set|key|value / taskScan / backupExport / updateCheck / info|...）。 */
    var settingsEventListener: (String) -> Unit = {}

    /** 发现页用户事件（module|id / moduleClose / gate）。 */
    var discoverEventListener: (String) -> Unit = {}

    /** 订阅页用户事件（import / gate / refresh / select|kind|id / delete|kind|id / selectClear）。 */
    var subscriptionEventListener: (String) -> Unit = {}

    /** 启动文件夹权限弹窗事件：open（去系统授权）/ later（稍后再说）。 */
    var storagePermissionEventListener: (String) -> Unit = {}

    private val renderLogTimeFormat = DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm:ss.SSS", Locale.CHINA)

    private var imeActive = false
    private var searchInputPassword = false
    private var searchInputNumeric = false
    private var nativeTextInputActive = false
    private var nativeTextInputKeyboard = 0
    private var nativeTextInputReturnKey = 0
    private var nativeTextInputSecure = false
    private var nativeTextInputInitial = ""

    /** Native UiUi TextInputView -> InputConnection event sender (kind, text, arg0, arg1). */
    var textInputEventSender: (Int, String, Int, Int) -> Unit = { _, _, _, _ -> }
    private var preferredFrameRateHz = 0f
    private var searchInputBuffer = ""
    private var searchChangedCallback: ((String) -> Unit)? = null
    private var searchSubmitCallback: ((String) -> Unit)? = null

    private val mainHandler = Handler(Looper.getMainLooper())

    /**
     * native 手势/定时器回调统一延后到下一轮主循环：避免 StateFlow 收集器在触摸事件栈内同步执行
     * setSettingsState/setDiscoverState 触发整页重建，销毁正在派发事件的控件（重入 UAF/卡死）。
     */
    private fun postEvent(action: () -> Unit) {
        mainHandler.post(action)
    }

    /** 由 native 调用（Android 主线程 / UI 线程）。 */
    @Suppress("unused")
    fun onTabSelectedFromNative(index: Int) {
        postEvent { tabSelectedListener(index) }
    }

    /** 由 native 调用（Android 主线程 / UI 线程）。 */
    @Suppress("unused")
    fun onFlashEventFromNative(event: String) {
        postEvent { flashEventListener(event) }
    }

    /** 由 native 调用（Android 主线程 / UI 线程）。 */
    @Suppress("unused")
    fun onSettingsEventFromNative(event: String) {
        postEvent { settingsEventListener(event) }
    }

    /** 由 native 调用（Android 主线程 / UI 线程）。 */
    @Suppress("unused")
    fun onDiscoverEventFromNative(event: String) {
        postEvent { discoverEventListener(event) }
    }

    /** 由 native 调用（Android 主线程 / UI 线程）。 */
    @Suppress("unused")
    fun onSubscriptionEventFromNative(event: String) {
        postEvent { subscriptionEventListener(event) }
    }

    /** 由 native 调用（Android 主线程 / UI 线程）。 */
    @Suppress("unused")
    fun onStoragePermissionEventFromNative(event: String) {
        postEvent { storagePermissionEventListener(event) }
    }

    /** 由 native UiUi TextInputView 经 AndroidTextInputBridge 调用：显示输入法并重建输入连接。 */
    @Suppress("unused")
    fun onBeginTextInputFromNative(keyboardType: Int, returnKeyType: Int, initial: String, secure: Boolean) {
        imeActive = false
        nativeTextInputActive = true
        nativeTextInputKeyboard = keyboardType
        nativeTextInputReturnKey = returnKeyType
        nativeTextInputSecure = secure
        nativeTextInputInitial = initial
        requestFocus()
        val imm = context.getSystemService(Context.INPUT_METHOD_SERVICE) as? InputMethodManager ?: return
        imm.restartInput(this)
        post {
            if (nativeTextInputActive) {
                imm.showSoftInput(this, InputMethodManager.SHOW_IMPLICIT)
            }
        }
    }

    /** 由 native UiUi TextInputView 调用：结束编辑并收起输入法。 */
    @Suppress("unused")
    fun onEndTextInputFromNative() {
        nativeTextInputActive = false
        nativeTextInputInitial = ""
        val imm = context.getSystemService(Context.INPUT_METHOD_SERVICE) as? InputMethodManager
        imm?.hideSoftInputFromWindow(windowToken, 0)
    }

    /** 由 native UiUi TextInputView 调用（清空/程序设置文本）：同步本地输入缓冲并刷新输入法。 */
    @Suppress("unused")
    fun onSyncTextInputFromNative(text: String) {
        postEvent {
            if (!nativeTextInputActive) return@postEvent
            nativeTextInputInitial = text
            val imm = context.getSystemService(Context.INPUT_METHOD_SERVICE) as? InputMethodManager
            imm?.restartInput(this)
        }
    }

    /** 由 native 诊断 sink 调用：主线程只组行入队，落盘交给后台批量写入，避免渲染热点同步 IO 掉帧。 */
    @Suppress("unused")
    fun onNativeRenderDiagnosticFromNative(diagnostic: String) {
        if (diagnostic.startsWith("Perf:")) {
            Log.i("UiUiPerf", diagnostic)
        } else {
            Log.e("UiUiShell", "render diagnostic: $diagnostic")
        }
        val line = "${LocalDateTime.now().format(renderLogTimeFormat)} $diagnostic\n"
        RenderLogWriter.enqueue(context.applicationContext, line)
    }

    /**
     * Kotlin 侧主线程重活诊断（状态序列化 / JNI 重建页面 / 视频帧入 native 等），追加到同一份
     * `mom/Logs/render.log`。与 native `Perf: SLOW/SUMMARY` 对照即可区分“主线程被 Kotlin 占住”
     * 与“渲染/玻璃合成慢”。主线程只组行入队，不写文件。
     */
    fun logPerformance(detail: String) {
        val line = "${LocalDateTime.now().format(renderLogTimeFormat)} Perf: APP $detail\n"
        Log.i("UiUiPerf", "APP $detail")
        RenderLogWriter.enqueue(context.applicationContext, line)
    }

    /**
     * 显式告诉 SurfaceFlinger 该 SurfaceView 期望的刷新率（Android 11+）。
     * 与 MainActivity 的 Window.setFrameRate 双重声明，保证 Vulkan FIFO 交换链按 120 Hz 节拍呈现。
     */
    fun setPreferredRefreshRate(hz: Float) {
        if (!(hz.isFinite() && hz > 0f)) return
        preferredFrameRateHz = hz
        applySurfaceFrameRate()
    }

    private fun applySurfaceFrameRate() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R || preferredFrameRateHz <= 0f) return
        val surface = holder.surface
        if (!surface.isValid) return
        runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                surface.setFrameRate(
                    preferredFrameRateHz,
                    Surface.FRAME_RATE_COMPATIBILITY_DEFAULT,
                    Surface.CHANGE_FRAME_RATE_ONLY_IF_SEAMLESS,
                )
            } else {
                surface.setFrameRate(preferredFrameRateHz, Surface.FRAME_RATE_COMPATIBILITY_DEFAULT)
            }
        }
    }

    override fun surfaceCreated(holder: SurfaceHolder) {
        super.surfaceCreated(holder)
        applySurfaceFrameRate()
    }

    override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {
        super.surfaceChanged(holder, format, width, height)
        applySurfaceFrameRate()
    }

    /**
     * 调起系统输入法编辑文本（搜索框 / ONE 登录手机号与密码）；不创建任何可见/隐藏的 EditText 控件。
     * password/numeric 仅切换系统输入法类型，界面仍由 UiUi 绘制。
     */
    fun beginSearchInput(
        initial: String,
        onChanged: (String) -> Unit,
        onSubmit: (String) -> Unit,
        password: Boolean = false,
        numeric: Boolean = false,
    ) {
        searchInputBuffer = initial
        searchChangedCallback = onChanged
        searchSubmitCallback = onSubmit
        searchInputPassword = password
        searchInputNumeric = numeric && !password
        imeActive = true
        requestFocus()
        val imm = context.getSystemService(Context.INPUT_METHOD_SERVICE) as? InputMethodManager ?: return
        imm.restartInput(this)
        post {
            if (imeActive) {
                imm.showSoftInput(this, InputMethodManager.SHOW_IMPLICIT)
            }
        }
    }

    /** 搜索框清空按钮：系统输入法仍在编辑时同步清空缓冲，避免下一字符拼接到旧关键词后面。 */
    fun resetSearchInputIfActive() {
        if (!imeActive) return
        searchInputBuffer = ""
        val imm = context.getSystemService(Context.INPUT_METHOD_SERVICE) as? InputMethodManager ?: return
        imm.restartInput(this)
    }

    /** 收起系统输入法并断开输入连接。 */
    fun hideSearchInput() {
        imeActive = false
        val imm = context.getSystemService(Context.INPUT_METHOD_SERVICE) as? InputMethodManager
        imm?.hideSoftInputFromWindow(windowToken, 0)
    }

    override fun onCreateInputConnection(outAttrs: EditorInfo): InputConnection? {
        if (nativeTextInputActive) {
            outAttrs.inputType = if (nativeTextInputSecure) {
                InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD
            } else {
                when (nativeTextInputKeyboard) {
                    1 -> InputType.TYPE_CLASS_NUMBER
                    2 -> InputType.TYPE_CLASS_PHONE
                    3 -> InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_EMAIL_ADDRESS
                    4 -> InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD
                    else -> InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_NORMAL
                }
            }
            outAttrs.imeOptions = when (nativeTextInputReturnKey) {
                2 -> EditorInfo.IME_ACTION_GO
                3 -> EditorInfo.IME_ACTION_SEARCH
                4 -> EditorInfo.IME_ACTION_SEND
                5 -> EditorInfo.IME_ACTION_NEXT
                else -> EditorInfo.IME_ACTION_DONE
            } or EditorInfo.IME_FLAG_NO_FULLSCREEN
            return UiUiTextInputConnection(this, nativeTextInputInitial)
        }
        if (!imeActive) return null
        outAttrs.inputType = when {
            searchInputPassword -> InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD
            searchInputNumeric -> InputType.TYPE_CLASS_PHONE
            else -> InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_NORMAL
        }
        outAttrs.imeOptions = if (searchInputPassword || searchInputNumeric) {
            EditorInfo.IME_ACTION_DONE or EditorInfo.IME_FLAG_NO_FULLSCREEN
        } else {
            EditorInfo.IME_ACTION_SEARCH or EditorInfo.IME_FLAG_NO_FULLSCREEN
        }
        return SearchInputConnection(this, searchInputBuffer)
    }

    /**
     * Android IME -> native UiUi TextInputView bridge connection. Event kinds match
     * uiui::AndroidTextInputEvent: 1 commit, 2 setComposing, 3 finishComposing, 4 deleteBackward,
     * 5 deleteForward, 6 submit, 7 endEditing, 8 setSelection.
     */
    private inner class UiUiTextInputConnection(
        target: UiUiHostView,
        initial: String,
    ) : BaseInputConnection(target, false) {
        private val buffer = StringBuilder(initial)
        private var cursor: Int = buffer.length
        private var composing: String = ""

        private fun send(kind: Int, text: String = "", arg0: Int = 0, arg1: Int = 0) {
            textInputEventSender(kind, text, arg0, arg1)
        }

        override fun commitText(text: CharSequence?, newCursorPosition: Int): Boolean {
            val incoming = text?.toString().orEmpty()
            composing = ""
            val insertAt = cursor.coerceIn(0, buffer.length)
            buffer.insert(insertAt, incoming)
            cursor = (insertAt + incoming.length).coerceIn(0, buffer.length)
            send(1, incoming)
            return true
        }

        override fun setComposingText(text: CharSequence?, newCursorPosition: Int): Boolean {
            composing = text?.toString().orEmpty()
            send(2, composing)
            return true
        }

        override fun finishComposingText(): Boolean {
            if (composing.isNotEmpty()) {
                val insertAt = cursor.coerceIn(0, buffer.length)
                buffer.insert(insertAt, composing)
                cursor = insertAt + composing.length
                composing = ""
            }
            send(3)
            return true
        }

        override fun deleteSurroundingText(beforeLength: Int, afterLength: Int): Boolean {
            if (composing.isNotEmpty()) {
                composing = ""
                send(4)
                return true
            }
            val before = beforeLength.coerceAtLeast(0)
            val after = afterLength.coerceAtLeast(0)
            val cur = cursor.coerceIn(0, buffer.length)
            val start = (cur - before).coerceIn(0, buffer.length)
            val end = (cur + after).coerceIn(start, buffer.length)
            if (end > start) {
                val beforeText = buffer.substring(start, cur)
                val afterText = buffer.substring(cur, end)
                buffer.delete(start, end)
                cursor = start
                // Native TextInputView deletes by Unicode code point; clamp to the text that
                // actually existed so oversized IME counts cannot eat neighbouring characters.
                repeat(beforeText.codePointCount(0, beforeText.length)) { send(4) }
                repeat(afterText.codePointCount(0, afterText.length)) { send(5) }
            }
            return true
        }

        override fun sendKeyEvent(event: KeyEvent?): Boolean {
            if (event == null || event.action != KeyEvent.ACTION_DOWN) return false
            return when (event.keyCode) {
                KeyEvent.KEYCODE_ENTER, KeyEvent.KEYCODE_NUMPAD_ENTER ->
                    performEditorAction(EditorInfo.IME_ACTION_DONE)
                KeyEvent.KEYCODE_DEL -> {
                    deleteSurroundingText(1, 0)
                    true
                }
                else -> false
            }
        }

        override fun performEditorAction(editorAction: Int): Boolean {
            finishComposingText()
            send(6)
            return true
        }

        override fun getTextBeforeCursor(length: Int, flags: Int): CharSequence? {
            val text = effectiveText()
            val end = (cursor + composing.length).coerceIn(0, text.length)
            val start = (end - length.coerceAtLeast(0)).coerceAtLeast(0)
            return text.substring(start, end)
        }

        override fun getTextAfterCursor(length: Int, flags: Int): CharSequence? {
            val text = effectiveText()
            val start = (cursor + composing.length).coerceIn(0, text.length)
            val end = (start + length.coerceAtLeast(0)).coerceAtMost(text.length)
            return text.substring(start, end)
        }

        override fun getSelectedText(flags: Int): CharSequence? = null

        override fun setSelection(start: Int, end: Int): Boolean {
            val length = effectiveText().length
            cursor = start.coerceIn(0, length)
            val clampedEnd = end.coerceIn(0, length)
            send(8, "", cursor, clampedEnd)
            return true
        }

        override fun getCursorCapsMode(reqModes: Int): Int =
            TextUtils.getCapsMode(effectiveText(), (cursor + composing.length).coerceIn(0, effectiveText().length), reqModes)

        private fun effectiveText(): String {
            val at = cursor.coerceIn(0, buffer.length)
            if (composing.isEmpty()) return buffer.toString()
            return buffer.substring(0, at) + composing + buffer.substring(at)
        }
    }

    /**
     * 纯文本输入连接：维护与 native 搜索框一致的文本缓冲、光标与输入法组合区（拼音等 marked text），
     * 每次变化回调 ViewModel → native 刷新搜索框，按键盘搜索键回调提交。
     */
    private inner class SearchInputConnection(
        target: UiUiHostView,
        initial: String,
    ) : BaseInputConnection(target, false) {
        private val buffer = StringBuilder(initial)
        private var cursor: Int = buffer.length
        private var composing: String = ""

        override fun commitText(text: CharSequence?, newCursorPosition: Int): Boolean {
            val incoming = text?.toString().orEmpty()
            composing = ""
            val insertAt = cursor.coerceIn(0, buffer.length)
            buffer.insert(insertAt, incoming)
            cursor = insertAt + incoming.length
            notifyChanged()
            return true
        }

        override fun setComposingText(text: CharSequence?, newCursorPosition: Int): Boolean {
            composing = text?.toString().orEmpty()
            notifyChanged()
            return true
        }

        override fun finishComposingText(): Boolean {
            commitComposing()
            return true
        }

        override fun deleteSurroundingText(beforeLength: Int, afterLength: Int): Boolean {
            if (composing.isNotEmpty()) {
                composing = ""
                notifyChanged()
                return true
            }
            val before = beforeLength.coerceAtLeast(0)
            val after = afterLength.coerceAtLeast(0)
            val start = (cursor - before).coerceIn(0, buffer.length)
            val end = (cursor + after).coerceIn(start, buffer.length)
            if (end > start) {
                buffer.delete(start, end)
                cursor = start
                notifyChanged()
            }
            return true
        }

        override fun sendKeyEvent(event: KeyEvent?): Boolean {
            if (event == null || event.action != KeyEvent.ACTION_DOWN) return false
            return when (event.keyCode) {
                KeyEvent.KEYCODE_ENTER, KeyEvent.KEYCODE_NUMPAD_ENTER -> performEditorAction(EditorInfo.IME_ACTION_SEARCH)
                KeyEvent.KEYCODE_DEL -> {
                    deleteSurroundingText(1, 0)
                    true
                }
                else -> false
            }
        }

        override fun performEditorAction(editorAction: Int): Boolean {
            commitComposing()
            val value = buffer.toString()
            val submit = searchSubmitCallback
            hideSearchInput()
            submit?.invoke(value)
            return true
        }

        override fun getTextBeforeCursor(length: Int, flags: Int): CharSequence? {
            val end = cursor.coerceIn(0, buffer.length)
            val start = (end - length.coerceAtLeast(0)).coerceAtLeast(0)
            return buffer.substring(start, end)
        }

        override fun getTextAfterCursor(length: Int, flags: Int): CharSequence? {
            val start = cursor.coerceIn(0, buffer.length)
            val end = (start + length.coerceAtLeast(0)).coerceAtMost(buffer.length)
            return buffer.substring(start, end)
        }

        override fun getSelectedText(flags: Int): CharSequence? = null

        override fun setSelection(start: Int, end: Int): Boolean {
            cursor = start.coerceIn(0, buffer.length)
            return true
        }

        override fun getCursorCapsMode(reqModes: Int): Int =
            TextUtils.getCapsMode(effectiveText(), cursor.coerceIn(0, buffer.length), reqModes)

        private fun commitComposing() {
            if (composing.isEmpty()) return
            val insertAt = cursor.coerceIn(0, buffer.length)
            buffer.insert(insertAt, composing)
            cursor = insertAt + composing.length
            composing = ""
            notifyChanged()
        }

        private fun effectiveText(): String {
            val at = cursor.coerceIn(0, buffer.length)
            if (composing.isEmpty()) return buffer.toString()
            return buffer.substring(0, at) + composing + buffer.substring(at)
        }

        private fun notifyChanged() {
            searchInputBuffer = effectiveText()
            searchChangedCallback?.invoke(searchInputBuffer)
        }
    }
}

/**
 * render.log 后台批量写入器：256 条有界队列（满则丢最旧，避免诊断刷屏拖垮内存），
 * 单 daemon 线程一次 drain 成批追加，主线程零文件 IO。
 */
private object RenderLogWriter {
    private const val MAX_QUEUE = 256
    private val queue = LinkedBlockingQueue<String>(MAX_QUEUE)
    private val started = AtomicBoolean(false)
    private val lock = Any()

    fun enqueue(context: Context, line: String) {
        while (!queue.offer(line)) {
            queue.poll()
        }
        if (started.compareAndSet(false, true)) {
            Thread({ drainLoop(context) }, "mom-render-log").apply { isDaemon = true }.start()
        }
    }

    private fun drainLoop(context: Context) {
        val batch = ArrayList<String>(64)
        while (true) {
            try {
                batch.add(queue.take())
                queue.drainTo(batch, 63)
                synchronized(lock) {
                    val logs = File(MomStorage.momRoot(context), "Logs")
                    MomStoragePaths.ensureDir(logs)
                    File(logs, "render.log").appendText(batch.joinToString(""), Charsets.UTF_8)
                }
                batch.clear()
            } catch (_: InterruptedException) {
                return
            } catch (_: Exception) {
                batch.clear()
            }
        }
    }
}
