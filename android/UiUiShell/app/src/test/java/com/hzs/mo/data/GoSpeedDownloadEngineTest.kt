package com.hzs.mo.data

import java.io.File
import java.io.IOException
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.nio.file.Files
import kotlin.concurrent.thread
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** GoSpeed 下载引擎（`mom/Downloads` 落盘、.part 清理、HTTP 错误）单测，内置最小回环 HTTP 服务。 */
class GoSpeedDownloadEngineTest {

    private class MiniHttpServer(private val payload: ByteArray, private val replacement: ByteArray) {
        private val socket = ServerSocket(0, 8, InetAddress.getByName("127.0.0.1"))
        @Volatile private var running = true
        val port: Int get() = socket.localPort
        private val worker: Thread = thread(start = true, isDaemon = true, name = "mom-mini-http") {
            while (running) {
                try {
                    socket.accept().use { client -> serve(client) }
                } catch (_: IOException) {
                    if (!running) break
                }
            }
        }

        private fun serve(client: Socket) {
            val input = client.getInputStream().bufferedReader(Charsets.ISO_8859_1)
            val requestLine = input.readLine() ?: return
            while (true) {
                val line = input.readLine() ?: break
                if (line.isEmpty()) break
            }
            val path = requestLine.split(' ').getOrNull(1).orEmpty()
            val output = client.getOutputStream()
            when (path) {
                "/ok" -> writeResponse(output, 200, "OK", payload)
                "/second" -> writeResponse(output, 200, "OK", replacement)
                "/empty" -> writeResponse(output, 200, "OK", ByteArray(0))
                else -> writeResponse(output, 404, "Not Found", "not found".toByteArray())
            }
            output.flush()
        }

        private fun writeResponse(output: java.io.OutputStream, code: Int, reason: String, body: ByteArray) {
            val headers = "HTTP/1.1 $code $reason\r\n" +
                "Content-Length: ${body.size}\r\n" +
                "Connection: close\r\n" +
                "\r\n"
            output.write(headers.toByteArray(Charsets.ISO_8859_1))
            if (body.isNotEmpty()) output.write(body)
        }

        fun close() {
            running = false
            runCatching { socket.close() }
            worker.join(2_000)
        }
    }

    @Test
    fun downloadWritesPayloadIntoDownloadsAndRemovesPartFile() {
        val base = Files.createTempDirectory("mom-gospeed-").toFile()
        val payload = ByteArray(128 * 1024) { (it % 251).toByte() }
        val replacement = "second".toByteArray()
        val server = MiniHttpServer(payload, replacement)
        try {
            val downloads = MomStoragePaths.downloadDir(File(base, "mom"))
            val target = File(downloads, "clip.mp4")

            var lastBytes = 0L
            val saved = GoSpeedDownloadEngine.download(
                url = "http://127.0.0.1:${server.port}/ok",
                headers = mapOf("Referer" to "http://127.0.0.1:${server.port}/"),
                directory = downloads,
                target = target,
                timeoutMs = 5_000,
                onBytes = { lastBytes = it },
            )
            assertEquals(target.absolutePath, saved)
            assertArrayEquals(payload, target.readBytes())
            assertEquals(payload.size.toLong(), lastBytes)
            assertFalse(File(downloads, "clip.mp4.part").exists())

            // 覆盖已有目标文件。
            GoSpeedDownloadEngine.download(
                url = "http://127.0.0.1:${server.port}/second",
                headers = emptyMap(),
                directory = downloads,
                target = target,
                timeoutMs = 5_000,
            )
            assertArrayEquals(replacement, target.readBytes())
            assertFalse(File(downloads, "clip.mp4.part").exists())

            // HTTP 错误：抛 IOException，且不留下 .part 或半截目标。
            val badTarget = File(downloads, "bad.mp4")
            val failed = runCatching {
                GoSpeedDownloadEngine.download(
                    url = "http://127.0.0.1:${server.port}/missing",
                    headers = emptyMap(),
                    directory = downloads,
                    target = badTarget,
                    timeoutMs = 5_000,
                )
            }
            assertTrue(failed.exceptionOrNull() is IOException)
            assertFalse(badTarget.exists())
            assertFalse(File(downloads, "bad.mp4.part").exists())

            // 空响应：抛 IOException 并清理临时文件。
            val empty = runCatching {
                GoSpeedDownloadEngine.download(
                    url = "http://127.0.0.1:${server.port}/empty",
                    headers = emptyMap(),
                    directory = downloads,
                    target = badTarget,
                    timeoutMs = 5_000,
                )
            }
            assertTrue(empty.exceptionOrNull() is IOException)
            assertFalse(badTarget.exists())
            assertFalse(File(downloads, "bad.mp4.part").exists())
        } finally {
            server.close()
            base.deleteRecursively()
        }
    }
}