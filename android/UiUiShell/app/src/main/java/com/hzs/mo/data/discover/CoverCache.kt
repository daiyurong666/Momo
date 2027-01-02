package com.hzs.mo.data.discover

import android.content.Context
import com.hzs.mo.data.AtomicCacheWriter
import dagger.hilt.android.qualifiers.ApplicationContext
import java.io.File
import java.net.URI
import java.net.URL
import java.security.MessageDigest
import java.util.Locale
import javax.crypto.Cipher
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.SecretKeySpec
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext

/**
 * 发现页封面磁盘缓存：URL → SHA-256 文件名，写入 `cacheDir/discover_covers_v2/`。
 *  - 每张封面独立并发（默认 8 路，对齐 iOS OneImageLoader 且降低解码峰值内存），下载/解码成功立刻回调 onReady；
 *  - 黄果封面 pic.bnghgs.cn 为 AES-128-CBC 加密图（key/iv 对齐 HGService.decryptedCoverData），
 *    解码前透明解密；
 *  - 首次下载失败时带同源 Referer 重试一次，缩短超时到 6 秒，避免单张坏图拖垮首屏。
 */
@Singleton
class CoverCache @Inject constructor(
    @ApplicationContext context: Context,
) {
    private val dir: File = File(context.cacheDir, "discover_covers_v2")

    // 第四十六轮：URL → 缓存文件名键的 LRU 记忆，避免 payload / 列表构建时对同一封面重复做 SHA-256 与十六进制格式化。
    private val keyCache = object : LinkedHashMap<String, String>(512, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, String>?): Boolean = size > 4096
    }

    fun directoryPath(): String {
        runCatching { dir.mkdirs() }
        return dir.absolutePath
    }

    fun localPath(url: String): String {
        if (url.isBlank()) return ""
        val file = File(dir, key(url) + ".img")
        return if (file.isFile && file.length() > 32) file.absolutePath else ""
    }

    fun cachedFile(url: String): File = File(dir, key(url) + ".img")

    /** 纯路径（不要求文件已存在）：native 用它预先占位并绑定封面刷新，下载完成后按同一路径直推图像。 */
    fun expectedPath(url: String): String {
        if (url.isBlank()) return ""
        return File(dir, key(url) + ".img").absolutePath
    }

    /** 对齐 LTXSection「刷新封面列表」：清空全部已下载封面，随后重新预取。 */
    fun clear(): Int {
        val files = dir.listFiles() ?: return 0
        var removed = 0
        for (file in files) {
            if (file.isFile && runCatching { file.delete() }.getOrDefault(false)) removed += 1
        }
        return removed
    }

    /**
     * 并发预取封面。每成功落盘一张立即调用 [onReady]（参数为本次已成功数量），
     * 调用线程是 IO 线程，调用方自行切回主线程更新状态。
     */
    suspend fun prefetch(
        urls: List<String>,
        limit: Int = 48,
        concurrency: Int = 16,
        onFile: ((String) -> Unit)? = null,
        onReady: ((Int) -> Unit)? = null,
    ): Int = withContext(Dispatchers.IO) {
        val targets = urls.map { it.trim() }.filter { it.startsWith("http") }.distinct()
            .take(limit.coerceIn(1, PREFETCH_MAX))
        if (targets.isEmpty()) return@withContext 0
        runCatching { dir.mkdirs() }
        val semaphore = Semaphore(concurrency.coerceIn(1, 24))
        val ready = java.util.concurrent.atomic.AtomicInteger(0)
        coroutineScope {
            targets.map { url ->
                async {
                    semaphore.withPermit {
                        if (download(url)) {
                            val path = cachedFile(url).absolutePath
                            runCatching { onFile?.invoke(path) }
                            val count = ready.incrementAndGet()
                            runCatching { onReady?.invoke(count) }
                            count
                        } else {
                            0
                        }
                    }
                }
            }.awaitAll().sum()
        }
    }

    /**
     * 第六十轮：下载后直接落盘原始图片字节，不再在 Kotlin 里「完整解码 → 缩放 → JPEG82 重编码」。
     * native 侧 Image::fromFile(path, 1.0, maxPixelDimension) 已用 AImageDecoder 按目标尺寸下采样解码，
     * 之前 Kotlin 重编码既多一次全尺寸解码（1100+px 封面），又丢失 WebP/PNG 的原生硬件解码优势。
     * 黄果 AES-128-CBC 加密封面只做透明解密后同样按原始字节落盘。
     */
    private fun download(url: String): Boolean {
        val target = cachedFile(url)
        if (target.isFile && target.length() > 32) return false
        return runCatching {
            val bytes = fetchCoverBytesFor(url)
            if (bytes.size < 64 || bytes.size > 8 * 1024 * 1024) return false
            val plain = if (isPlainImage(bytes)) bytes else decryptHuangguoCover(data = bytes) ?: return false
            if (!isPlainImage(plain)) return false
            AtomicCacheWriter.writeBytes(target, plain)
            true
        }.getOrDefault(false)
    }

    private fun isPlainImage(bytes: ByteArray): Boolean {
        if (bytes.size < 12) return false
        val b0 = bytes[0].toInt() and 0xFF
        val b1 = bytes[1].toInt() and 0xFF
        val b2 = bytes[2].toInt() and 0xFF
        val b3 = bytes[3].toInt() and 0xFF
        if (b0 == 0xFF && b1 == 0xD8) return true
        if (b0 == 0x89 && b1 == 0x50 && b2 == 0x4E && b3 == 0x47) return true
        if (b0 == 0x47 && b1 == 0x49 && b2 == 0x46) return true
        if (b0 == 0x52 && b1 == 0x49 && b2 == 0x46 && b3 == 0x46 &&
            bytes[8].toInt() == 0x57 && bytes[9].toInt() == 0x45 && bytes[10].toInt() == 0x42 && bytes[11].toInt() == 0x50
        ) return true
        return false
    }

    private fun key(url: String): String {
        synchronized(keyCache) {
            keyCache[url]?.let { return it }
        }
        val digest = MessageDigest.getInstance("SHA-256").digest(url.toByteArray(Charsets.UTF_8))
        val hex = StringBuilder(64)
        for (byte in digest) {
            val value = byte.toInt() and 0xFF
            hex.append(HEX_DIGITS[value ushr 4]).append(HEX_DIGITS[value and 0x0F])
        }
        val computed = hex.substring(0, 40)
        synchronized(keyCache) {
            keyCache[url] = computed
        }
        return computed
    }

    internal companion object {
        const val COVER_MAX_SIDE = 900
        private const val PREFETCH_MAX = 420
        private val HEX_DIGITS = "0123456789abcdef".toCharArray()
        private val ONE_COVER_MIRRORS = listOf(
            "http://imgpw807.s7n7ue8.com",
            "http://imgpw807.2u7qzt7.com",
            "https://8bgg5z92803jp.gdliren123.com",
            "https://9gveb3ty1130jp.kzjyh.com",
            "https://enimg0203.u3wwetf.com",
            "https://enimg807.m6qzbb4.com",
        )

        /** 与 CoverCache.download 相同口径的封面字节下载（含 ONE 动图 WebP 首帧 Range 快取），供真网探针复用。 */
        internal fun fetchCoverBytesFor(url: String): ByteArray {
            val host = runCatching { URI(url).host }.getOrNull().orEmpty()
            val headers = LinkedHashMap<String, String>()
            headers["Accept"] = "image/avif,image/webp,image/apng,image/*,*/*;q=0.8"
            // ONE 封面镜像按上游 OneImageLoader 口径使用 macOS Safari UA + 接口域 Referer；
            // 普通站点维持原有 Android UA，避免黄果等加密图/防盗链站点拒绝。
            if (OneSource.isCoverHost(host)) {
                headers["User-Agent"] = OneSource.LEGACY_UA
                headers["Referer"] = OneSource.COVER_REFERER
            }
            // ONE 的 /storage/thumb/*.webp 实际是 4–5MB 的 ANIM 动图，原图直下在移动网络要 8–15 秒；
            // 对齐首屏封面只需要静帧：用 Range 取文件头 + 第一帧 ANMF，重包成 15–100KB 的静图 WebP。
            if (url.contains("/storage/thumb/") && url.contains(".webp", ignoreCase = true)) {
                val candidates = buildList {
                    add(url)
                    val uri = runCatching { URI(url) }.getOrNull()
                    val path = uri?.rawPath.orEmpty()
                    if (path.isNotEmpty()) {
                        for (mirror in ONE_COVER_MIRRORS) {
                            if (mirror.contains(host, ignoreCase = true)) continue
                            add(mirror + path)
                            if (size >= 2) break
                        }
                    }
                }
                for (candidate in candidates) {
                    val rangeHeaders = LinkedHashMap(headers)
                    rangeHeaders["Range"] = "bytes=0-131071"
                    val partial = DomainHttp.getBytes(
                        candidate,
                        headers = rangeHeaders,
                        timeoutMs = 2400,
                        limit = 160 * 1024,
                    )
                    var still = extractFirstAnimatedWebpFrame(partial)
                    if (still == null && looksAnimatedWebpHeader(partial)) {
                        // 首帧超过 128KB：只对确实是 ANIM WebP 的响应再取 1MB 头段，避免误伤超时/404 线路。
                        val widerHeaders = LinkedHashMap(rangeHeaders)
                        widerHeaders["Range"] = "bytes=0-1048575"
                        val wider = DomainHttp.getBytes(candidate, headers = widerHeaders, timeoutMs = 2400, limit = 1056 * 1024)
                        still = extractFirstAnimatedWebpFrame(wider)
                    }
                    if (still != null) return still
                }
            }
            var bytes = DomainHttp.getBytes(url, headers = headers, timeoutMs = 6000, limit = 8 * 1024 * 1024)
            if (bytes.size < 64 && url.startsWith("https://")) {
                // 部分封面 CDN / 私有出口网关的证书链在系统根中缺失，默认 HttpsURLConnection 会 PKIX 失败；
                // 封面是公开图片且不带登录 Cookie，默认校验失败时回退到独立连接重试一次（解密与缩放仍按原流程）。
                bytes = insecureHttpsGetBytes(url, headers, timeoutMs = 6000, limit = 8 * 1024 * 1024)
            }
            if (bytes.size < 64 && host.isNotBlank()) {
                val fallback = LinkedHashMap(headers)
                if (!fallback.containsKey("Referer")) fallback["Referer"] = "https://$host/"
                bytes = DomainHttp.getBytes(
                    url,
                    headers = fallback,
                    timeoutMs = 6000,
                    limit = 8 * 1024 * 1024,
                )
            }
            return bytes
        }

        private fun insecureHttpsGetBytes(
            url: String,
            headers: Map<String, String>,
            timeoutMs: Int,
            limit: Int,
        ): ByteArray {
            var connection: javax.net.ssl.HttpsURLConnection? = null
            return runCatching {
                val trustAll = object : javax.net.ssl.X509TrustManager {
                    override fun checkClientTrusted(chain: Array<java.security.cert.X509Certificate>?, authType: String?) {}
                    override fun checkServerTrusted(chain: Array<java.security.cert.X509Certificate>?, authType: String?) {}
                    override fun getAcceptedIssuers(): Array<java.security.cert.X509Certificate> = emptyArray()
                }
                val context = javax.net.ssl.SSLContext.getInstance("TLS")
                context.init(null, arrayOf<javax.net.ssl.TrustManager>(trustAll), java.security.SecureRandom())
                val conn = (URL(url).openConnection() as javax.net.ssl.HttpsURLConnection).apply {
                    requestMethod = "GET"
                    connectTimeout = timeoutMs
                    readTimeout = timeoutMs
                    instanceFollowRedirects = true
                    useCaches = false
                    sslSocketFactory = context.socketFactory
                    hostnameVerifier = javax.net.ssl.HostnameVerifier { _, _ -> true }
                    setRequestProperty("User-Agent", headers["User-Agent"] ?: OneSource.LEGACY_UA)
                    for ((key, value) in headers) {
                        if (key.equals("Cookie", true) || key.equals("User-Agent", true)) continue
                        setRequestProperty(key, value)
                    }
                }
                connection = conn
                if (conn.responseCode !in 200..299) return ByteArray(0)
                conn.inputStream.use { input ->
                    val out = java.io.ByteArrayOutputStream()
                    val buffer = ByteArray(16 * 1024)
                    while (true) {
                        val read = input.read(buffer)
                        if (read < 0) break
                        out.write(buffer, 0, read)
                        if (out.size() > limit) return ByteArray(0)
                    }
                    out.toByteArray()
                }
            }.getOrDefault(ByteArray(0)).also {
                if (connection != null) runCatching { connection?.disconnect() }
            }
        }

        private fun looksAnimatedWebpHeader(data: ByteArray): Boolean {
            if (data.size < 32) return false
            val prefix = String(data, 0, minOf(data.size, 512), Charsets.ISO_8859_1)
            return prefix.startsWith("RIFF") && prefix.contains("WEBP") && prefix.contains("ANMF")
        }

        /** 从带 Range 的 ANIM WebP 头部提取第一帧 VP8 / VP8L 子块并重包为可解码静帧；ALPH 帧或数据不完整返回 null。 */
        internal fun extractFirstAnimatedWebpFrame(data: ByteArray): ByteArray? {
            if (data.size < 20 || !data.copyOfRange(0, 4).contentEquals("RIFF".toByteArray(Charsets.US_ASCII)) ||
                !data.copyOfRange(8, 12).contentEquals("WEBP".toByteArray(Charsets.US_ASCII))
            ) return null
            var offset = 12
            while (offset + 8 <= data.size) {
                val tag = String(data, offset, 4, Charsets.US_ASCII)
                val size = (data[offset + 4].toInt() and 0xFF) or
                    ((data[offset + 5].toInt() and 0xFF) shl 8) or
                    ((data[offset + 6].toInt() and 0xFF) shl 16) or
                    ((data[offset + 7].toInt() and 0xFF) shl 24)
                if (size < 0) return null
                val payloadStart = offset + 8
                val payloadEnd = payloadStart + size
                if (tag == "ANMF") {
                    if (size < 24 || payloadEnd > data.size) return null
                    val subStart = payloadStart + 16
                    val subTag = String(data, subStart, 4, Charsets.US_ASCII)
                    if (subTag != "VP8 " && subTag != "VP8L") return null
                    val subSize = (data[subStart + 4].toInt() and 0xFF) or
                        ((data[subStart + 5].toInt() and 0xFF) shl 8) or
                        ((data[subStart + 6].toInt() and 0xFF) shl 16) or
                        ((data[subStart + 7].toInt() and 0xFF) shl 24)
                    if (subSize < 0 || subStart + 8 + subSize > payloadEnd) return null
                    val frame = data.copyOfRange(subStart, subStart + 8 + subSize)
                    val riffSize = 4 + frame.size
                    val out = ByteArray(12 + frame.size)
                    System.arraycopy("RIFF".toByteArray(Charsets.US_ASCII), 0, out, 0, 4)
                    out[4] = (riffSize and 0xFF).toByte()
                    out[5] = ((riffSize shr 8) and 0xFF).toByte()
                    out[6] = ((riffSize shr 16) and 0xFF).toByte()
                    out[7] = ((riffSize shr 24) and 0xFF).toByte()
                    System.arraycopy("WEBP".toByteArray(Charsets.US_ASCII), 0, out, 8, 4)
                    System.arraycopy(frame, 0, out, 12, frame.size)
                    return out
                }
                offset = payloadEnd + (size and 1)
            }
            return null
        }

        private val HG_COVER_KEY = "f5d965df75336270".toByteArray(Charsets.UTF_8)
        private val HG_COVER_IV = "97b60394abc2fbe1".toByteArray(Charsets.UTF_8)

        /** 黄果封面 AES-128-CBC（无填充 + PKCS 兼容去补位），与 Swift HGService.decryptedCoverData 对齐。 */
        fun decryptHuangguoCover(data: ByteArray): ByteArray? {
            if (data.isEmpty() || data.size % 16 != 0) return null
            return runCatching {
                val cipher = Cipher.getInstance("AES/CBC/NoPadding")
                cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(HG_COVER_KEY, "AES"), IvParameterSpec(HG_COVER_IV))
                val plain = cipher.doFinal(data)
                val pad = plain.lastOrNull()?.toInt()?.and(0xFF) ?: 0
                if (pad in 1..16 && plain.size >= pad && (plain.size - pad until plain.size).all { plain[it].toInt() == pad }) {
                    plain.copyOf(plain.size - pad)
                } else {
                    plain
                }
            }.getOrNull()
        }
    }
}
