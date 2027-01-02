package com.hzs.mo.data

import java.io.File
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL

/**
 * GoSpeed 下载引擎（Android 本地实现）：所有 MOM 下载统一经此入口落到 `mom/Downloads`。
 * 采用 .part 临时文件 + 原子改名，失败自动清理，避免留下半截文件。
 */
object GoSpeedDownloadEngine {
    fun download(
        url: String,
        headers: Map<String, String>,
        directory: File,
        target: File,
        timeoutMs: Int = 30_000,
        onBytes: ((Long) -> Unit)? = null,
    ): String {
        if (!directory.exists() && !directory.mkdirs()) {
            throw IOException("无法创建下载目录：${directory.absolutePath}")
        }
        val temp = File(directory, "${target.name}.part")
        if (temp.exists() && !temp.delete()) {
            throw IOException("无法清理临时文件")
        }
        val connection = URL(url).openConnection() as HttpURLConnection
        connection.connectTimeout = timeoutMs
        connection.readTimeout = timeoutMs
        connection.instanceFollowRedirects = true
        connection.useCaches = false
        headers.forEach { (key, value) -> connection.setRequestProperty(key, value) }
        try {
            if (connection.responseCode !in 200..299) {
                throw IOException("HTTP ${connection.responseCode}")
            }
            connection.inputStream.use { input ->
                temp.outputStream().use { output ->
                    val buffer = ByteArray(64 * 1024)
                    var total = 0L
                    while (true) {
                        val read = input.read(buffer)
                        if (read <= 0) break
                        output.write(buffer, 0, read)
                        total += read
                        onBytes?.invoke(total)
                    }
                    if (total <= 0L) throw IOException("下载内容为空")
                }
            }
            if (target.exists() && !target.delete()) {
                throw IOException("无法覆盖已有文件")
            }
            if (!temp.renameTo(target)) {
                temp.copyTo(target, overwrite = true)
                temp.delete()
            }
            return target.absolutePath
        } finally {
            connection.disconnect()
            if (temp.exists()) temp.delete()
        }
    }
}