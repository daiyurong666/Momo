package com.hzs.mo.data

import com.hzs.mo.domain.model.SettingsFormat
import com.hzs.mo.domain.model.UpdateManifest
import com.hzs.mo.domain.model.UpdateManifestCandidate
import com.hzs.mo.domain.model.UpdateManifestParser
import com.hzs.mo.domain.model.UpdateManifestSelector
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.io.RandomAccessFile
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.util.concurrent.Callable
import java.util.concurrent.ExecutionException
import java.util.concurrent.ExecutorCompletionService
import java.util.concurrent.Executors
import java.util.concurrent.Future
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicLong

data class ManifestFetchResult(
    val manifest: UpdateManifest,
    val sourceUrl: String,
)

data class ApkDownloadResult(
    val file: File,
    val sha256: String,
    val mirrorUrl: String,
    val sizeBytes: Long,
)

/**
 * 更新检查 / 安装包下载的纯 JVM 网络客户端（不依赖 Android SDK，便于宿主机实网探针直接调用）。
 *
 * 镜像策略：
 *  - 清单：内置 gh-proxy.com / ghproxy.net / jsDelivr + GitHub raw 主源；快速轮并发拉取后**收集全部成功结果**，
 *    由 [UpdateManifestSelector] 按版本号/updated_at/build/build_id/来源可信度选最新清单，避免第一个返回的
 *    旧缓存盖住新构建；全部失败后带时间戳向 jsDelivr 兜底；请求附加 no-cache/no-store 与 `?t=<毫秒>`。
 *  - 安装包：清单 apk_url → apk_mirrors → 对 GitHub 直链自动补内置代理（gh-proxy / ghproxy.net），
 *    所有候选都限制为 GitHub 与 GitHub 直连镜像（拒绝豆包 CDN/Feishu 等非 GitHub 地址），
 *    每个候选都做大小与 SHA-256 校验，通过后才原子替换目标文件。
 *  - 第六十轮提速：先 `Range: bytes=0-0` 探测总大小与是否支持分段；支持 206 时拆 8 路并发 Range
 *    各写各自偏移（RandomAccessFile），单分片失败重试 2 次，最后校验大小与 SHA-256；
 *    若镜像不支持 Range（探测返回 200）则单流读完该响应，功能不退化。
 */
object UpdateClient {

    private const val MAX_MANIFEST_CHARS = 256 * 1024
    private const val MAX_APK_BYTES = 512L * 1024L * 1024L
    private const val APK_RANGE_CHUNKS = 8
    private const val MAX_REDIRECTS = 5
    private const val PROGRESS_INTERVAL_MS = 180L
    private const val PART_RETRIES = 2

    /** 清单 URL 追加时间戳查询参数，避免 gh-proxy / ghproxy.net 等边缘缓存返回发布前的旧清单。 */
    fun cacheBustedUrl(url: String, stamp: Long = System.currentTimeMillis()): String {
        val separator = if (url.contains('?')) '&' else '?'
        return "$url${separator}t=$stamp"
    }

    fun fetchManifest(currentVersion: String, log: (String) -> Unit = {}): ManifestFetchResult {
        val primary = SettingsFormat.UI_UI_SHELL_UPDATE_MANIFEST_URL
        val builtIn = UpdateManifestParser.manifestCandidateUrls().filterNot { it == primary }
        val stamp = System.currentTimeMillis()
        val fastUrls = (builtIn.filterNot { it.contains("jsdelivr.net") } + primary)
            .distinct()
            .map { cacheBustedUrl(it, stamp) }
        val errors = mutableListOf<String>()

        fetchNewestManifest(fastUrls, currentVersion, primary, 8500L, errors, log)?.let { hit ->
            log(
                "更新清单选定：version=${hit.manifest.version} build=${hit.manifest.build} " +
                    "buildId=${hit.manifest.buildId.ifBlank { "-" }} updatedAt=${hit.manifest.updatedAt.ifBlank { "-" }} " +
                    "来源=${UpdateManifestParser.manifestSourceLabel(hit.sourceUrl)}"
            )
            return hit
        }

        val slowUrls = builtIn.filter { it.contains("jsdelivr.net") }.flatMap { url ->
            listOf(cacheBustedUrl(url, stamp), url)
        }.distinct()
        fetchNewestManifest(slowUrls, currentVersion, primary, 6000L, errors, log)?.let { hit ->
            log("更新清单兜底选定：version=${hit.manifest.version} 来源=${UpdateManifestParser.manifestSourceLabel(hit.sourceUrl)}")
            return hit
        }

        val tail = errors.takeLast(2).joinToString("；").ifBlank { "网络不可达" }
        throw IOException("所有更新镜像均不可用：$tail")
    }

    /**
     * 并发请求一组清单镜像，收集截止时间内的全部成功结果后选出最新清单；
     * 不再「第一个成功即返回」，防止旧边缘缓存抢先导致更新漏检。
     */
    private fun fetchNewestManifest(
        urls: List<String>,
        currentVersion: String,
        primaryUrl: String,
        timeoutMs: Long,
        errors: MutableList<String>,
        log: (String) -> Unit,
    ): ManifestFetchResult? {
        val distinct = urls.distinct()
        if (distinct.isEmpty()) return null
        val executor = Executors.newFixedThreadPool(minOf(4, distinct.size)) { runnable ->
            Thread(runnable, "mom-update-check").apply { isDaemon = true }
        }
        val completion = ExecutorCompletionService<ManifestFetchResult>(executor)
        for (url in distinct) {
            completion.submit(Callable {
                val body = fetchManifestBody(url, currentVersion)
                ManifestFetchResult(UpdateManifestParser.parse(body), url)
            })
        }
        val candidates = mutableListOf<UpdateManifestCandidate>()
        try {
            val deadline = System.currentTimeMillis() + timeoutMs
            for (i in 0 until distinct.size) {
                val remain = deadline - System.currentTimeMillis()
                if (remain <= 0L) break
                val future = completion.poll(remain, TimeUnit.MILLISECONDS) ?: break
                try {
                    val hit = future.get()
                    candidates += UpdateManifestCandidate(hit.manifest, hit.sourceUrl)
                } catch (error: Exception) {
                    val cause = error.cause ?: error
                    val message = (cause.message ?: "请求失败").take(80)
                    synchronized(errors) { errors.add(message) }
                    log("更新清单镜像失败：$message")
                }
            }
        } finally {
            executor.shutdownNow()
        }
        val best = UpdateManifestSelector.newest(candidates, primaryUrl) ?: return null
        if (candidates.size > 1) {
            log(
                "更新清单并发命中 ${candidates.size} 源，已选最新：version=${best.manifest.version} " +
                    "updatedAt=${best.manifest.updatedAt.ifBlank { "-" }} source=${UpdateManifestParser.manifestSourceLabel(best.sourceUrl)}"
            )
        }
        return ManifestFetchResult(best.manifest, best.sourceUrl)
    }

    private fun fetchManifestBody(url: String, currentVersion: String): String {
        val connection = (URL(url).openConnection() as HttpURLConnection).apply {
            requestMethod = "GET"
            connectTimeout = 3500
            readTimeout = 5000
            instanceFollowRedirects = true
            useCaches = false
            setRequestProperty("Accept", "application/json")
            setRequestProperty("Cache-Control", "no-cache, no-store, max-age=0")
            setRequestProperty("Pragma", "no-cache")
            setRequestProperty("Expires", "0")
            setRequestProperty("User-Agent", "UiUiShell/$currentVersion Android")
        }
        try {
            val code = connection.responseCode
            if (code !in 200..299) throw IOException("HTTP $code")
            val body = connection.inputStream.bufferedReader(Charsets.UTF_8).use { reader ->
                val builder = StringBuilder()
                val buffer = CharArray(4096)
                while (true) {
                    val read = reader.read(buffer)
                    if (read <= 0) break
                    builder.append(buffer, 0, read)
                    if (builder.length > MAX_MANIFEST_CHARS) throw IOException("更新清单体积异常")
                }
                builder.toString()
            }
            if (body.isBlank()) throw IOException("更新清单为空")
            return body
        } finally {
            connection.disconnect()
        }
    }

    fun downloadApk(
        currentVersion: String,
        apkUrl: String,
        apkMirrors: List<String>,
        expectedSha256: String,
        expectedSizeBytes: Long,
        targetFile: File,
        onProgress: (downloadedBytes: Long, totalBytes: Long, percent: Int) -> Unit = { _, _, _ -> },
        log: (String) -> Unit = {},
    ): ApkDownloadResult {
        if (!UpdateManifestParser.isValidSha256(expectedSha256)) {
            throw IOException("更新清单缺少有效的 SHA-256 校验值，已停止下载")
        }
        val candidates = UpdateManifestParser.apkCandidateUrls(apkUrl, apkMirrors)
        if (candidates.isEmpty()) throw IOException("更新清单未提供可用的安装包下载地址")
        return downloadApkFromCandidates(
            currentVersion, candidates, expectedSha256, expectedSizeBytes, targetFile, onProgress, log
        )
    }

    /**
     * 从已通过更新通道白名单校验的候选地址列表逐个下载安装包。
     * [internal] 仅供同模块单测注入本地 HTTP 服务器验证 Range 并发与 200 回退；生产路径仍只走 [downloadApk] 的白名单。
     */
    internal fun downloadApkFromCandidates(
        currentVersion: String,
        candidates: List<String>,
        expectedSha256: String,
        expectedSizeBytes: Long,
        targetFile: File,
        onProgress: (downloadedBytes: Long, totalBytes: Long, percent: Int) -> Unit = { _, _, _ -> },
        log: (String) -> Unit = {},
    ): ApkDownloadResult {
        val directory = targetFile.parentFile ?: throw IOException("安装包保存目录不可用")
        if (!directory.exists()) directory.mkdirs()
        directory.listFiles()?.filter { it.name.endsWith(".part") }?.forEach { it.delete() }
        val temp = File(directory, targetFile.name + ".part")
        var lastError = "全部镜像下载失败"

        for (candidate in candidates) {
            temp.delete()
            var probe: HttpURLConnection? = null
            try {
                probe = openGetFollowingRedirects(candidate, "bytes=0-0", currentVersion)
                val code = probe.responseCode
                if (code == HttpURLConnection.HTTP_PARTIAL) {
                    val contentRange = probe.getHeaderField("Content-Range").orEmpty()
                    val total = parseContentRangeTotal(contentRange)
                        ?: if (expectedSizeBytes > 0L) expectedSizeBytes else throw IOException("Range 探测缺少总大小")
                    if (total <= 0L || total > MAX_APK_BYTES) throw IOException("安装包体积异常（$total B）")
                    if (expectedSizeBytes > 0L && total != expectedSizeBytes) {
                        throw IOException("安装包大小不一致（$total ≠ $expectedSizeBytes）")
                    }
                    runCatching { probe.inputStream?.close() }
                    probe.disconnect()
                    probe = null
                    log("安装包 Range 探测成功：mirror=${hostOf(candidate)} total=$total chunks=$APK_RANGE_CHUNKS")
                    downloadWithRanges(candidate, temp, total, currentVersion, onProgress, log)
                    return verifyAndCommit(
                        temp, targetFile, candidate, expectedSha256, expectedSizeBytes, onProgress, log
                    )
                }
                if (code == HttpURLConnection.HTTP_OK) {
                    val declared = probe.contentLengthLong
                    if (declared > MAX_APK_BYTES) throw IOException("安装包体积异常（$declared B）")
                    val total = if (declared in 1..MAX_APK_BYTES) declared else expectedSizeBytes.coerceAtLeast(0L)
                    log("安装包镜像不支持 Range，回退单流下载：mirror=${hostOf(candidate)}")
                    streamConnectionToFile(probe, temp, total, onProgress)
                    val finished = probe
                    probe = null
                    finished.disconnect()
                    return verifyAndCommit(
                        temp, targetFile, candidate, expectedSha256, expectedSizeBytes, onProgress, log
                    )
                }
                throw IOException("HTTP $code")
            } catch (error: IOException) {
                temp.delete()
                lastError = error.message ?: "下载失败"
                log("更新包镜像失败：${hostOf(candidate)} $lastError")
            } catch (error: Exception) {
                temp.delete()
                lastError = error.message ?: "下载失败"
                log("更新包镜像失败：${hostOf(candidate)} $lastError")
            } finally {
                probe?.let { runCatching { it.disconnect() } }
            }
        }
        temp.delete()
        throw IOException(lastError)
    }

    /**
     * 8 路并发 Range 下载：每个分片独立连接并用 RandomAccessFile 写入自己的区间；
     * 单分片失败最多重试 [PART_RETRIES] 次（重试前回滚该分片已计入的进度）。
     */
    private fun downloadWithRanges(
        url: String,
        temp: File,
        total: Long,
        currentVersion: String,
        onProgress: (Long, Long, Int) -> Unit,
        log: (String) -> Unit,
    ) {
        RandomAccessFile(temp, "rw").use { it.setLength(total) }
        val chunkCount = minOf(APK_RANGE_CHUNKS.toLong(), total).toInt().coerceAtLeast(1)
        val chunkSize = (total + chunkCount - 1L) / chunkCount
        val written = AtomicLong(0L)
        val progressLock = Any()
        var lastEmitAt = 0L
        var lastPercent = -1

        fun report(force: Boolean) {
            synchronized(progressLock) {
                val now = System.currentTimeMillis()
                val done = written.get().coerceIn(0L, total)
                val percent = ((done * 100L) / total).toInt().coerceIn(0, 100)
                if (force || (percent != lastPercent && (now - lastEmitAt >= PROGRESS_INTERVAL_MS || lastPercent < 0))) {
                    lastPercent = percent
                    lastEmitAt = now
                    onProgress(done, total, percent)
                }
            }
        }
        report(true)

        val executor = Executors.newFixedThreadPool(chunkCount) { runnable ->
            Thread(runnable, "mom-apk-range").apply { isDaemon = true }
        }
        val futures = ArrayList<Future<*>>(chunkCount)
        try {
            for (i in 0 until chunkCount) {
                val start = i.toLong() * chunkSize
                val end = minOf(total - 1L, start + chunkSize - 1L)
                if (start > end) continue
                futures += executor.submit(Callable {
                    downloadRangePart(url, temp, start, end, total, currentVersion, written) { report(false) }
                    Unit
                })
            }
            for (future in futures) {
                try {
                    future.get()
                } catch (error: ExecutionException) {
                    val cause = error.cause
                    throw if (cause is IOException) cause else IOException(cause?.message ?: "分片下载失败", cause)
                } catch (error: InterruptedException) {
                    Thread.currentThread().interrupt()
                    throw IOException("分片下载被中断", error)
                }
            }
        } catch (error: Exception) {
            futures.forEach { it.cancel(true) }
            if (error is IOException) throw error
            throw IOException(error.message ?: "分片下载失败", error)
        } finally {
            executor.shutdownNow()
        }
        report(true)
        log("安装包 $chunkCount 路并发 Range 下载完成：bytes=$total")
    }

    private fun downloadRangePart(
        url: String,
        temp: File,
        start: Long,
        end: Long,
        total: Long,
        currentVersion: String,
        written: AtomicLong,
        onChunk: () -> Unit,
    ) {
        val expectedLength = end - start + 1L
        var lastError: IOException? = null
        for (attempt in 0..PART_RETRIES) {
            var connection: HttpURLConnection? = null
            var attemptBytes = 0L
            try {
                connection = openGetFollowingRedirects(url, "bytes=$start-$end", currentVersion)
                val code = connection.responseCode
                if (code != HttpURLConnection.HTTP_PARTIAL) {
                    throw IOException("Range 分片返回 HTTP $code")
                }
                val rangeHeader = connection.getHeaderField("Content-Range").orEmpty()
                if (!rangeHeader.startsWith("bytes $start-")) {
                    throw IOException("Range 响应区间不匹配：$rangeHeader")
                }
                RandomAccessFile(temp, "rw").use { raf ->
                    raf.seek(start)
                    var remaining = expectedLength
                    connection.inputStream.use { input ->
                        val buffer = ByteArray(128 * 1024)
                        while (remaining > 0L) {
                            val want = minOf(buffer.size.toLong(), remaining).toInt()
                            val read = input.read(buffer, 0, want)
                            if (read <= 0) throw IOException("分片提前结束（缺 ${remaining}B）")
                            raf.write(buffer, 0, read)
                            remaining -= read.toLong()
                            attemptBytes += read.toLong()
                            if (written.addAndGet(read.toLong()) > total) {
                                throw IOException("下载数据超过声明大小")
                            }
                            onChunk()
                        }
                    }
                }
                return
            } catch (error: IOException) {
                if (attemptBytes > 0L) written.addAndGet(-attemptBytes)
                lastError = error
                if (attempt < PART_RETRIES) {
                    try {
                        Thread.sleep(120L)
                    } catch (interrupted: InterruptedException) {
                        Thread.currentThread().interrupt()
                        throw IOException("分片重试被中断", interrupted)
                    }
                }
            } finally {
                connection?.let { runCatching { it.disconnect() } }
            }
        }
        throw lastError ?: IOException("分片下载失败")
    }

    /** 不支持 Range 的镜像：直接把探测返回的 200 响应流写入临时文件。 */
    private fun streamConnectionToFile(
        connection: HttpURLConnection,
        temp: File,
        totalHint: Long,
        onProgress: (Long, Long, Int) -> Unit,
    ) {
        var downloaded = 0L
        var lastPercent = -1
        var lastEmitAt = 0L
        connection.inputStream.use { input ->
            FileOutputStream(temp).use { output ->
                val buffer = ByteArray(128 * 1024)
                while (true) {
                    val read = input.read(buffer)
                    if (read <= 0) break
                    output.write(buffer, 0, read)
                    downloaded += read.toLong()
                    if (downloaded > MAX_APK_BYTES) throw IOException("安装包超过 512MB 上限")
                    val total = if (totalHint > 0L) totalHint else downloaded
                    val percent = if (total > 0L) ((downloaded * 100L) / total).toInt().coerceIn(0, 100) else 0
                    val now = System.currentTimeMillis()
                    if (percent != lastPercent && (now - lastEmitAt >= PROGRESS_INTERVAL_MS || percent == 100 || lastPercent < 0)) {
                        lastPercent = percent
                        lastEmitAt = now
                        onProgress(downloaded, total, percent)
                    }
                }
                output.flush()
            }
        }
    }

    private fun verifyAndCommit(
        temp: File,
        targetFile: File,
        candidateUrl: String,
        expectedSha256: String,
        expectedSizeBytes: Long,
        onProgress: (Long, Long, Int) -> Unit,
        log: (String) -> Unit,
    ): ApkDownloadResult {
        val downloaded = temp.length()
        if (downloaded <= 0L) throw IOException("下载内容为空")
        if (expectedSizeBytes > 0L && downloaded != expectedSizeBytes) {
            throw IOException("安装包大小不一致（$downloaded ≠ $expectedSizeBytes）")
        }
        val actualSha = sha256Of(temp)
        if (!actualSha.equals(expectedSha256.trim(), ignoreCase = true)) {
            throw IOException("SHA-256 校验失败")
        }
        if (targetFile.exists()) targetFile.delete()
        if (!temp.renameTo(targetFile)) {
            temp.copyTo(targetFile, overwrite = true)
            temp.delete()
        }
        onProgress(downloaded, downloaded, 100)
        log("更新包下载成功：mirror=${hostOf(candidateUrl)} bytes=$downloaded sha256=$actualSha")
        return ApkDownloadResult(targetFile, actualSha, candidateUrl, downloaded)
    }

    /**
     * 打开 GET 请求并手动跟随 301/302/303/307/308：HttpURLConnection 自动跳转会丢失 Range 头，
     * 因此每一跳都重新附带 Range / UA / Cache-Control，最多 [MAX_REDIRECTS] 跳。
     */
    private fun openGetFollowingRedirects(url: String, range: String?, currentVersion: String): HttpURLConnection {
        var current = url
        for (hop in 0..MAX_REDIRECTS) {
            val connection = (URL(current).openConnection() as HttpURLConnection).apply {
                requestMethod = "GET"
                connectTimeout = 8000
                readTimeout = 20000
                instanceFollowRedirects = false
                useCaches = false
                setRequestProperty("Accept", "application/vnd.android.package-archive,application/octet-stream,*/*")
                setRequestProperty("Cache-Control", "no-cache")
                setRequestProperty("User-Agent", "UiUiShell-Update/$currentVersion Android")
                if (range != null) setRequestProperty("Range", range)
            }
            val code = connection.responseCode
            if (code == HTTP_MOVED_PERM || code == HTTP_MOVED_TEMP || code == HTTP_SEE_OTHER ||
                code == 307 || code == 308
            ) {
                val location = connection.getHeaderField("Location")
                connection.disconnect()
                if (location.isNullOrBlank()) throw IOException("HTTP $code 缺少跳转地址")
                current = URL(URL(current), location).toString()
                continue
            }
            return connection
        }
        throw IOException("重定向次数过多")
    }

    private fun parseContentRangeTotal(header: String): Long? {
        val match = Regex("""(?i)bytes\s+\d+-\d+/(\d+)""").matchEntire(header.trim()) ?: return null
        return match.groupValues[1].toLongOrNull()
    }

    fun sha256Of(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buffer = ByteArray(64 * 1024)
            while (true) {
                val read = input.read(buffer)
                if (read <= 0) break
                digest.update(buffer, 0, read)
            }
        }
        return digest.digest().joinToString("") { "%02x".format(it.toInt() and 0xff) }
    }

    private fun hostOf(url: String): String {
        val value = runCatching { URL(url).host }.getOrNull().orEmpty()
        return value.ifBlank { url.take(48) }
    }

    private const val HTTP_MOVED_PERM = 301
    private const val HTTP_MOVED_TEMP = 302
    private const val HTTP_SEE_OTHER = 303
}
