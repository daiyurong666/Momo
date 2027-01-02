package com.hzs.mo.data.box

import android.annotation.SuppressLint
import android.content.Context
import android.os.Handler
import android.os.Looper
import org.json.JSONTokener
import android.webkit.JavascriptInterface
import android.webkit.WebView
import android.webkit.WebViewClient
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicLong
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.TimeoutCancellationException
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import org.json.JSONArray
import org.json.JSONObject
import kotlin.coroutines.resume

/**
 * BOX 内嵌 WeBox JS 运行时宿主（Android WebView 版，等价 MOMBox/BOXRuntime.swift）：
 *  - 隐藏 WebView 加载 `assets/box_runtime/box_runtime.html`，页面内加载官方 cheerio.js / widget.js / webox.js；
 *  - 注入 `MomBoxBridge`（同步 @JavascriptInterface），向上提供 BOXNativeBridge 的完整原生桥；
 *  - 装载用户脚本 `WeBox.define(...)`，暴露 `manifest()/filters()/list()/search()/detail()/play()`；
 *  - 所有调用按模块隔离，使用独立 WebView 实例，不与 HubQuickJS/网页 Cookie 混用；
 *  - `close()` 释放 WebView 并让挂起调用以“运行时已关闭”失败。
 */
class BoxWebRuntime private constructor(
    private val moduleId: String,
    private val source: String,
    private val context: Context,
) {
    private val appContext = context.applicationContext
    private val mainHandler = Handler(Looper.getMainLooper())
    private val bridge = BoxNativeBridge(appContext, moduleId)
    private val pending = ConcurrentHashMap<String, CompletableDeferred<Pair<Boolean, String>>>()
    private val callSeed = AtomicLong(0)
    private val initMutex = Mutex()
    private var bootDeferred: CompletableDeferred<Pair<Boolean, String>>? = null
    @Volatile
    private var webView: WebView? = null
    @Volatile
    private var initialized = false
    @Volatile
    private var closed = false
    @Volatile
    private var lastError: String = ""

    suspend fun initialize(): String? = initMutex.withLock {
        if (initialized) return@withLock lastError.takeIf { it.isNotEmpty() }
        if (closed) {
            lastError = "BOX 运行时已关闭"
            initialized = true
            return@withLock lastError
        }
        if (source.isBlank()) {
            lastError = "BOX 源脚本为空"
            initialized = true
            return@withLock lastError
        }
        try {
            val deferred = CompletableDeferred<Pair<Boolean, String>>()
            bootDeferred = deferred
            val view = withContext(Dispatchers.Main.immediate) { createWebView() }
            waitForPage(view)
            val bootScript = "(function(){try{" +
                "window.__momBoxBoot(${JSONObject.quote(source)}, ${JSONObject.quote(moduleId)}, ${JSONObject.quote("{}")})" +
                ".then(function(){MomBoxBridge.bootDone(true,'')})" +
                ".catch(function(e){MomBoxBridge.bootDone(false,String(e&&e.message||e))});" +
                "}catch(e){MomBoxBridge.bootDone(false,String(e&&e.message||e));}})()"
            withContext(Dispatchers.Main.immediate) { view.evaluateJavascript(bootScript, null) }
            val (ok, error) = try {
                withTimeout(20_000L) { deferred.await() }
            } catch (_: TimeoutCancellationException) {
                false to "BOX 脚本装载超时"
            }
            lastError = if (ok) "" else (error.ifBlank { "BOX 脚本装载失败" })
        } catch (error: Exception) {
            lastError = "BOX 运行时初始化失败：${error.message ?: error.javaClass.simpleName}"
        } finally {
            bootDeferred = null
        }
        initialized = true
        return@withLock lastError.takeIf { it.isNotEmpty() }
    }

    suspend fun manifest(): BoxModuleManifest {
        ensureReady("读取清单")
        val raw = evaluateAwait("window.__momBoxMetadata()")
        val text = unwrapJsString(raw)
        val parsed = runCatching { JSONObject(text) }.getOrElse {
            throw BoxRuntimeException("无法读取 WeBox 清单：${it.message}")
        }
        if (parsed.has("error")) throw BoxRuntimeException("无法读取 WeBox 清单：${parsed.optString("error")}")
        return BoxModuleManifest.fromMetadata(parsed, moduleId)
    }

    suspend fun filters(): List<JSONObject> {
        val value = call("__wbx_momo_filters", JSONObject(), timeoutMs = 30_000L)
        val array = value as? JSONArray ?: return emptyList()
        val out = ArrayList<JSONObject>()
        for (i in 0 until array.length()) array.optJSONObject(i)?.let(out::add)
        return out
    }

    suspend fun list(
        cursor: String? = null,
        filters: JSONObject = JSONObject(),
        refresh: Boolean = false,
    ): BoxCatalogPage {
        val input = JSONObject().put("filters", filters).put("refresh", refresh)
        if (!cursor.isNullOrBlank()) input.put("cursor", cursor)
        val value = call("__wbx_momo_list", input, timeoutMs = 45_000L)
        return if (value is JSONArray) BoxValueParser.pageFromJsonArray(value)
        else BoxValueParser.page(value as? JSONObject ?: JSONObject())
    }

    suspend fun search(
        query: String,
        cursor: String? = null,
        filters: JSONObject = JSONObject(),
    ): BoxCatalogPage {
        val input = JSONObject().put("filters", filters).put("query", query.trim())
        if (!cursor.isNullOrBlank()) input.put("cursor", cursor)
        val value = call("__wbx_momo_search", input, timeoutMs = 45_000L)
        return if (value is JSONArray) BoxValueParser.pageFromJsonArray(value)
        else BoxValueParser.page(value as? JSONObject ?: JSONObject())
    }

    suspend fun detail(id: String, fallback: BoxCatalogItem): BoxDetail {
        val value = call("__wbx_momo_detail", JSONObject().put("id", id), timeoutMs = 35_000L)
        val raw = value as? JSONObject ?: throw BoxRuntimeException("BOX 详情接口未返回 JSON 对象")
        return BoxValueParser.detail(raw, fallback)
    }

    suspend fun play(
        contentId: String,
        groupId: String,
        episodeId: String,
        refresh: Boolean = false,
    ): List<BoxPlaybackSource> {
        val input = JSONObject()
            .put("contentId", contentId)
            .put("groupId", groupId)
            .put("episodeId", episodeId)
            .put("purpose", "playback")
            .put("refresh", refresh)
        val value = call("__wbx_momo_play", input, timeoutMs = 35_000L)
        return when (value) {
            is JSONObject -> BoxValueParser.playbackSources(value)
            is JSONArray -> BoxValueParser.playbackSourcesFromArray(value)
            else -> emptyList()
        }
    }

    suspend fun call(function: String, input: JSONObject = JSONObject(), timeoutMs: Long = 30_000L): Any? {
        ensureReady("调用 $function")
        if (!function.matches(Regex("^[A-Za-z_$][A-Za-z0-9_$]*$"))) {
            throw BoxRuntimeException("非法的 BOX 函数名：$function")
        }
        val token = callSeed.incrementAndGet().toString()
        val deferred = CompletableDeferred<Pair<Boolean, String>>()
        pending[token] = deferred
        try {
            val script = "(function(){try{" +
                "window.__momBoxCall(${JSONObject.quote(function)}, ${JSONObject.quote(input.toString())})" +
                ".then(function(v){MomBoxBridge.finish(${JSONObject.quote(token)}, true, v)})" +
                ".catch(function(e){MomBoxBridge.finish(${JSONObject.quote(token)}, false, String(e&&e.message||e))});" +
                "}catch(e){MomBoxBridge.finish(${JSONObject.quote(token)}, false, String(e&&e.message||e));}})()"
            withContext(Dispatchers.Main.immediate) {
                (webView ?: throw BoxRuntimeException("BOX 运行时尚未就绪")).evaluateJavascript(script, null)
            }
            val (ok, payload) = try {
                withTimeout(timeoutMs) { deferred.await() }
            } catch (_: TimeoutCancellationException) {
                throw BoxRuntimeException("调用 $function 超时（${timeoutMs / 1000} 秒）")
            }
            if (!ok) throw BoxRuntimeException(payload.ifBlank { "BOX 调用 $function 失败" })
            return parseJson(payload)
        } finally {
            pending.remove(token)
        }
    }

    fun close() {
        closed = true
        initialized = false
        pending.values.forEach { it.complete(false to "运行时已关闭") }
        pending.clear()
        bootDeferred?.complete(false to "运行时已关闭")
        val view = webView
        webView = null
        if (view != null) {
            mainHandler.post {
                runCatching {
                    view.stopLoading()
                    view.removeJavascriptInterface("MomBoxBridge")
                    view.loadUrl("about:blank")
                    view.destroy()
                }
            }
        }
    }

    private suspend fun ensureReady(action: String) {
        if (closed) throw BoxRuntimeException("BOX 运行时已关闭")
        val error = initialize()
        if (error != null) throw BoxRuntimeException("$error（$action）")
    }

    private suspend fun evaluateAwait(script: String): String {
        val view = webView ?: throw BoxRuntimeException("BOX 运行时尚未就绪")
        return withContext(Dispatchers.Main.immediate) {
            suspendCancellableCoroutine { continuation ->
                view.evaluateJavascript(script) { raw -> if (continuation.isActive) continuation.resume(raw ?: "null") }
            }
        }
    }

    private suspend fun waitForPage(view: WebView) {
        withTimeout(12_000L) {
            suspendCancellableCoroutine<Unit> { continuation ->
                view.webViewClient = object : WebViewClient() {
                    override fun onPageFinished(v: WebView?, url: String?) {
                        if (continuation.isActive) continuation.resume(Unit)
                    }
                }
                view.loadUrl("file:///android_asset/box_runtime/box_runtime.html")
                continuation.invokeOnCancellation { runCatching { view.stopLoading() } }
            }
        }
    }

    @SuppressLint("SetJavaScriptEnabled", "AddJavascriptInterface")
    @Suppress("DEPRECATION")
    private fun createWebView(): WebView {
        val view = WebView(appContext)
        view.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            allowFileAccess = true
            allowContentAccess = true
            allowFileAccessFromFileURLs = true
            // 官方 cheerio/widget/webox 仅在本页内执行，不需要跨域 XHR；请求全部走 MomBoxBridge。
            allowUniversalAccessFromFileURLs = false
            loadsImagesAutomatically = false
            blockNetworkImage = true
            cacheMode = android.webkit.WebSettings.LOAD_NO_CACHE
        }
        view.setBackgroundColor(0x00000000)
        view.addJavascriptInterface(Bridge(), "MomBoxBridge")
        webView = view
        return view
    }

    private inner class Bridge {
        @JavascriptInterface
        fun handleSync(payload: String): String {
            return try {
                val request = JSONObject(payload)
                val method = request.optString("method")
                val params = request.optJSONObject("params") ?: JSONObject()
                BoxNativeBridge.toJson(bridge.handle(method, params))
            } catch (error: Exception) {
                JSONObject().put("error", error.message ?: error.javaClass.simpleName).toString()
            }
        }

        @JavascriptInterface
        fun log(message: String) {
            // 运行日志由 ViewModel 在调用边界记录，桥线程避免额外 I/O。
        }

        @JavascriptInterface
        fun cryptoResource(): String {
            return runCatching {
                appContext.assets.open("box_runtime/cryptojs.js").bufferedReader(Charsets.UTF_8).use { it.readText() }
            }.getOrDefault("")
        }

        @JavascriptInterface
        fun bootDone(ok: Boolean, error: String) {
            bootDeferred?.complete(ok to error)
        }

        @JavascriptInterface
        fun finish(token: String, ok: Boolean, payload: String) {
            pending[token]?.complete(ok to payload)
        }
    }

    private fun unwrapJsString(raw: String): String {
        val value = runCatching { JSONTokener(raw).nextValue() }.getOrNull()
        return when (value) {
            is String -> value
            null -> ""
            else -> raw
        }
    }

    private fun parseJson(payload: String): Any? {
        if (payload.isBlank()) return null
        return runCatching {
            val value = JSONTokener(payload).nextValue()
            if (value == JSONObject.NULL) null else value
        }.getOrNull()
    }

    companion object {
        suspend fun launch(context: Context, moduleId: String, source: String): BoxWebRuntime {
            return BoxWebRuntime(boxModuleIdForRuntime(moduleId), source, context)
        }
    }
}

class BoxRuntimeException(message: String) : IllegalStateException(message)

/** 供门禁/测试用：把 JS 字符串安全转为单引号/双引号字面量。 */
internal fun boxJsQuote(value: String): String = JSONObject.quote(value)

/** 供门禁/测试用：模块 ID 清洗规则与运行时一致。 */
internal fun boxModuleIdForRuntime(raw: String): String =
    raw.replace(Regex("[^A-Za-z0-9_.-]"), "_").lowercase(Locale.ROOT).ifBlank { "box" }.take(80)