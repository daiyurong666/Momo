package com.hzs.mo.data.subscription

import android.annotation.SuppressLint
import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Base64
import android.webkit.JavascriptInterface
import android.webkit.WebView
import android.webkit.WebViewClient
import java.security.MessageDigest
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicLong
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.SecretKeySpec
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
 * Hub 订阅源运行时（等价 MOM 0.12.1 MOMHub/HubRuntime.swift 的 QuickJS 宿主）：
 *  - 隐藏 WebView + file:// 宿主页，开启 file URL 通用访问，使源脚本可用同步 XHR 发任意跨域请求；
 *  - 注入与上游一致的 `host`：info / auth.token / storage / fetch / fetchAsync / browserFetch / htmlQuery / crypto；
 *  - crypto 通过同步 @JavascriptInterface 桥调用 Android JCA（SHA-256、Base64、AES-256-GCM、AES-CBC）；
 *  - 独立 SharedPreferences 命名空间，按订阅包隔离存储与 Cookie（WebView CookieManager 全局，不与其他源共享 token）。
 */
class HubWebRuntime(
    context: Context,
    private val packageId: String,
    private val packageName: String,
    private val packageVersion: String,
    private val apiVersion: String,
    private val baseUrl: String,
    private val origins: List<String>,
    private val mediaOrigins: List<String>,
    private val publishOrigins: List<String>,
    private val networkMode: String,
    private val code: String,
) {
    private val appContext = context.applicationContext
    private val mainHandler = Handler(Looper.getMainLooper())
    private val prefs = appContext.getSharedPreferences("mom_hub_runtime", Context.MODE_PRIVATE)
    private val storagePrefix = "pkg.${sanitize(packageId)}."
    private val initMutex = Mutex()
    private val pending = ConcurrentHashMap<String, CompletableDeferred<Pair<Boolean, String>>>()
    private val tokenSeed = AtomicLong(0)
    @Volatile
    private var webView: WebView? = null
    @Volatile
    private var initialized = false
    @Volatile
    private var loadError: String = ""

    suspend fun initialize(): String? = initMutex.withLock {
        if (initialized) return@withLock loadError.takeIf { it.isNotEmpty() }
        if (code.isBlank()) {
            loadError = "订阅包缺少可执行 code"
            return@withLock loadError
        }
        try {
            val view = withContext(Dispatchers.Main.immediate) { createWebView() }
            waitForPage(view)
            val infoJson = JSONObject().apply {
                put("id", packageId)
                put("sourceId", packageId)
                put("name", packageName)
                put("version", packageVersion.ifBlank { "1.0" })
                put("apiVersion", apiVersion.ifBlank { "1" })
                put("baseUrl", baseUrl)
                put("origins", JSONArray(origins))
                put("mediaOrigins", JSONArray(mediaOrigins))
                put("publishOrigins", JSONArray(publishOrigins))
                put("mode", networkMode.ifBlank { "http" })
                put("networkMode", networkMode.ifBlank { "http" })
                put("limits", JSONObject().apply {
                    put("timeoutMs", 15000)
                    put("maxHtmlBytes", 2 * 1024 * 1024)
                    put("maxResponseBytes", 2 * 1024 * 1024)
                })
            }.toString()
            val storageJson = JSONObject().apply {
                val all = prefs.all
                for ((key, value) in all) {
                    if (key.startsWith("$storagePrefix storage.") && value is String) {
                        put(key.removePrefix("$storagePrefix storage."), value)
                    }
                }
            }.toString()
            val token = prefs.getString("$storagePrefix auth.token", "").orEmpty()
            withContext(Dispatchers.Main.immediate) {
                evaluateSync(
                    view,
                    "window.__momHub.init(${JSONObject.quote(infoJson)}, ${JSONObject.quote(token)}, ${JSONObject.quote(storageJson)});",
                )
            }
            val loadResult = withContext(Dispatchers.Main.immediate) {
                evaluateAwait(view, "window.__momHub.load(${JSONObject.quote(code)})")
            }
            val decoded = runCatching { JSONObject("{\"v\":$loadResult}").optString("v") }.getOrDefault(loadResult)
            if (decoded.startsWith("ERR:")) {
                loadError = "源脚本加载失败：${decoded.removePrefix("ERR:")}"
            } else {
                loadError = ""
            }
        } catch (error: Exception) {
            loadError = "Hub 运行时初始化失败：${error.message ?: error.javaClass.simpleName}"
        }
        initialized = true
        return@withLock loadError.takeIf { it.isNotEmpty() }
    }

    suspend fun call(method: String, inputJson: String = "{}", timeoutMs: Long = 42000L): String {
        val initFailure = initialize()
        if (initFailure != null) throw IllegalStateException(initFailure)
        val view = webView ?: throw IllegalStateException("Hub 运行时尚未就绪")
        val token = tokenSeed.incrementAndGet().toString()
        val deferred = CompletableDeferred<Pair<Boolean, String>>()
        pending[token] = deferred
        try {
            withContext(Dispatchers.Main.immediate) {
                evaluateSync(
                    view,
                    "window.__momHub.invoke(${JSONObject.quote(token)}, ${JSONObject.quote(method)}, ${JSONObject.quote(inputJson)});",
                )
            }
            val pair = try {
                withTimeout(timeoutMs) { deferred.await() }
            } catch (_: TimeoutCancellationException) {
                throw IllegalStateException("调用 $method 超时（${timeoutMs / 1000} 秒）")
            }
            if (!pair.first) throw IllegalStateException(pair.second.ifBlank { "源调用 $method 失败" })
            return pair.second
        } finally {
            pending.remove(token)
        }
    }

    fun close() {
        initialized = false
        val view = webView
        webView = null
        pending.values.forEach { it.complete(false to "运行时已关闭") }
        pending.clear()
        if (view != null) {
            mainHandler.post {
                runCatching {
                    view.stopLoading()
                    view.removeJavascriptInterface("MomHubBridge")
                    view.destroy()
                }
            }
        }
    }

    private suspend fun waitForPage(view: WebView) {
        withTimeout(9000L) {
            suspendCancellableCoroutine<Unit> { continuation ->
                view.webViewClient = object : WebViewClient() {
                    override fun onPageFinished(v: WebView?, url: String?) {
                        if (continuation.isActive) continuation.resume(Unit)
                    }
                }
                view.loadUrl("file:///android_asset/hub_runtime.html")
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
            allowUniversalAccessFromFileURLs = true
            mixedContentMode = android.webkit.WebSettings.MIXED_CONTENT_ALWAYS_ALLOW
            loadsImagesAutomatically = false
            blockNetworkImage = true
            userAgentString = "Mozilla/5.0 (Linux; Android 16; Pixel 9) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36"
            cacheMode = android.webkit.WebSettings.LOAD_DEFAULT
        }
        view.setBackgroundColor(0x00000000)
        view.addJavascriptInterface(Bridge(), "MomHubBridge")
        webView = view
        return view
    }

    private fun evaluateSync(view: WebView, script: String) {
        view.evaluateJavascript(script, null)
    }

    private suspend fun evaluateAwait(view: WebView, script: String): String = suspendCancellableCoroutine { continuation ->
        view.evaluateJavascript(script) { raw -> if (continuation.isActive) continuation.resume(raw ?: "null") }
    }


    private inner class Bridge {
        @JavascriptInterface
        fun storageGet(key: String): String? {
            return prefs.getString("$storagePrefix storage.$key", null)
        }

        @JavascriptInterface
        fun storageSet(key: String, value: String) {
            prefs.edit().putString("$storagePrefix storage.$key", value).apply()
        }

        @JavascriptInterface
        fun storageRemove(key: String) {
            prefs.edit().remove("$storagePrefix storage.$key").apply()
        }

        @JavascriptInterface
        fun crypto(method: String, argsJson: String): String {
            val result = runCatching { HubCryptoBridge.handle(method, argsJson) }.getOrNull()
            return JSONObject().apply {
                if (result != null) put("result", result) else put("result", JSONObject.NULL)
            }.toString()
        }

        @JavascriptInterface
        fun cookieHeader(url: String): String =
            HubCookieJar.cookieHeader(appContext, packageId, url, origins)

        @JavascriptInterface
        fun onResult(token: String, ok: Boolean, payload: String) {
            val deferred = pending[token] ?: return
            deferred.complete(ok to payload)
        }

        @JavascriptInterface
        fun log(message: String) {
            // 运行日志由 DiagnosticsLogger 在调用边界记录；此处避免桥线程额外 I/O。
        }
    }

    private fun sanitize(value: String): String =
        value.replace(Regex("[^A-Za-z0-9_.-]"), "_").take(80)
}

/** WebView 同步桥可调用的 Java 加密实现（与上游 HubCrypto.swift 字段保持一致）。 */
object HubCryptoBridge {
    fun handle(method: String, argsJson: String): Any? {
        val args = runCatching { JSONObject(argsJson) }.getOrDefault(JSONObject())
        return when (method) {
            "sha256Hex" -> sha256Hex(args.optString("text"))
            "md5Hex" -> md5Hex(args.optString("text"))
            "base64Encode" -> JSONObject().put("b64", Base64.encodeToString(args.optString("text").toByteArray(Charsets.UTF_8), Base64.NO_WRAP))
            "base64Decode" -> String(decodeFlexible(args.optString("text")) ?: ByteArray(0), Charsets.UTF_8)
            "base64DecodeBytes" -> {
                val bytes = decodeFlexible(args.optString("text")) ?: ByteArray(0)
                JSONArray().apply { for (b in bytes) put(b.toInt() and 0xFF) }
            }
            "bytesToUtf8" -> {
                val array = args.optJSONArray("bytes") ?: JSONArray()
                val bytes = ByteArray(array.length()) { index -> (array.optInt(index) and 0xFF).toByte() }
                String(bytes, Charsets.UTF_8)
            }
            "aes256GcmEncrypt" -> aesGcmEncrypt(args)
            "aes256GcmDecrypt" -> aesGcmDecrypt(args)
            "aesCbcDecrypt" -> aesCbcDecrypt(args)
            "aesCbcEncrypt" -> aesCbcEncrypt(args)
            else -> null
        }
    }

    private fun aesGcmEncrypt(args: JSONObject): Any? {
        val key = decodeFlexible(args.optString("keyB64")) ?: return null
        val nonce = decodeFlexible(args.optString("nonceB64")) ?: return null
        if (key.size != 32 || nonce.size != 12) return null
        val plain = args.optString("plaintextUtf8").toByteArray(Charsets.UTF_8)
        val aad = args.optString("aadUtf8").toByteArray(Charsets.UTF_8)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, nonce))
        if (aad.isNotEmpty()) cipher.updateAAD(aad)
        val combined = cipher.doFinal(plain)
        return JSONObject()
            .put("ciphertextB64", Base64.encodeToString(combined, Base64.NO_WRAP))
            .put("ciphertextB64Url", android.util.Base64.encodeToString(combined, Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING))
    }

    private fun aesGcmDecrypt(args: JSONObject): Any? {
        val key = decodeFlexible(args.optString("keyB64")) ?: return null
        val nonce = decodeFlexible(args.optString("nonceB64")) ?: return null
        if (key.size != 32 || nonce.size != 12) return null
        val cipherText = args.optString("ciphertextB64Url").ifBlank { args.optString("ciphertextB64") }
        val sealed = decodeFlexible(cipherText) ?: return null
        if (sealed.size < 16) return null
        val aad = args.optString("aadUtf8").toByteArray(Charsets.UTF_8)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, nonce))
        if (aad.isNotEmpty()) cipher.updateAAD(aad)
        val plain = cipher.doFinal(sealed)
        return JSONObject().put("plaintextUtf8", String(plain, Charsets.UTF_8))
    }

    private fun aesCbcDecrypt(args: JSONObject): Any? {
        val key = dataFrom(args, "key") ?: return null
        val iv = dataFrom(args, "iv") ?: ByteArray(0)
        val cipherBytes = cipherFrom(args) ?: return null
        val ivBytes = if (iv.isEmpty()) ByteArray(16) else iv
        val cipher = Cipher.getInstance("AES/CBC/PKCS5Padding")
        cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), IvParameterSpec(ivBytes))
        val plain = cipher.doFinal(cipherBytes)
        return JSONObject()
            .put("plaintextUtf8", String(plain, Charsets.UTF_8))
            .put("plaintextHex", plain.joinToString("") { "%02x".format(Locale.ROOT, it) })
    }

    private fun aesCbcEncrypt(args: JSONObject): Any? {
        val key = dataFrom(args, "key") ?: return null
        val iv = dataFrom(args, "iv") ?: ByteArray(0)
        val ivBytes = if (iv.isEmpty()) ByteArray(16) else iv
        val plain = args.optString("plaintextUtf8").toByteArray(Charsets.UTF_8)
        val cipher = Cipher.getInstance("AES/CBC/PKCS5Padding")
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), IvParameterSpec(ivBytes))
        val out = cipher.doFinal(plain)
        return JSONObject()
            .put("ciphertextB64", Base64.encodeToString(out, Base64.NO_WRAP))
            .put("ciphertextB64Url", android.util.Base64.encodeToString(out, Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING))
    }

    private fun dataFrom(args: JSONObject, prefix: String): ByteArray? {
        val hex = args.optString("${prefix}Hex")
        if (hex.isNotBlank()) return hexToBytes(hex)
        val text = args.optString("${prefix}Utf8")
        if (text.isNotEmpty()) return text.toByteArray(Charsets.UTF_8)
        val b64 = args.optString("${prefix}B64")
        if (b64.isNotBlank()) return decodeFlexible(b64)
        return null
    }

    private fun cipherFrom(args: JSONObject): ByteArray? {
        val hex = args.optString("ciphertextHex")
        if (hex.isNotBlank()) return hexToBytes(hex)
        val b64 = args.optString("ciphertextB64").ifBlank { args.optString("ciphertextB64Url") }
        if (b64.isNotBlank()) return decodeFlexible(b64)
        val utf8 = args.optString("ciphertextUtf8")
        if (utf8.isNotEmpty()) return utf8.toByteArray(Charsets.UTF_8)
        return null
    }

    private fun hexToBytes(text: String): ByteArray? {
        val clean = text.trim()
        if (clean.length % 2 != 0 || clean.isEmpty()) return null
        return runCatching {
            ByteArray(clean.length / 2) { index -> clean.substring(index * 2, index * 2 + 2).toInt(16).toByte() }
        }.getOrNull()
    }

    private fun decodeFlexible(text: String): ByteArray? {
        val compact = text.trim().replace(Regex("\\s+"), "").replace('-', '+').replace('_', '/')
        if (compact.isEmpty()) return null
        val padded = compact + "=".repeat((4 - compact.length % 4) % 4)
        return runCatching { Base64.decode(padded, Base64.DEFAULT) }.getOrNull()
            ?: runCatching { java.util.Base64.getDecoder().decode(padded) }.getOrNull()
    }

    private fun sha256Hex(text: String): String =
        MessageDigest.getInstance("SHA-256").digest(text.toByteArray(Charsets.UTF_8))
            .joinToString("") { "%02x".format(Locale.ROOT, it) }

    private fun md5Hex(text: String): String =
        MessageDigest.getInstance("MD5").digest(text.toByteArray(Charsets.UTF_8))
            .joinToString("") { "%02x".format(Locale.ROOT, it) }
}