package com.hzs.mo.data

import android.content.Context
import android.os.Build
import dagger.hilt.android.qualifiers.ApplicationContext
import java.io.BufferedOutputStream
import java.io.File
import java.io.FileOutputStream
import java.time.LocalDateTime
import java.time.format.DateTimeFormatter
import java.util.Locale
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import javax.inject.Inject
import javax.inject.Singleton

/**
 * 单线程后台日志队列：
 *  - 调用线程只做有界入队（无锁竞争、无文件 I/O），队列满直接丢弃本条低优先级诊断日志；
 *  - 写线程按顺序批量追加到 app.log，flush 通过队列屏障保证此前日志已落盘；
 *  - 队列有界，避免长时间运行或异常循环写日志无限堆积内存。
 */
internal class AsyncLogQueue(
    private val capacity: Int = 512,
    private val writer: (List<String>) -> Unit,
) {
    private sealed interface Item {
        class Line(val text: String) : Item
        class Barrier(val latch: CountDownLatch) : Item
    }

    private val queue = ArrayBlockingQueue<Item>(capacity)
    private val dropped = AtomicInteger(0)

    init {
        Thread({ runLoop() }, "mom-diagnostics-log").apply {
            isDaemon = true
            start()
        }
    }

    fun enqueue(line: String): Boolean {
        val accepted = queue.offer(Item.Line(line))
        if (!accepted) dropped.incrementAndGet()
        return accepted
    }

    fun flush(timeoutMs: Long): Boolean {
        val latch = CountDownLatch(1)
        val barrier = Item.Barrier(latch)
        try {
            if (!queue.offer(barrier)) {
                queue.put(barrier)
            }
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
            return false
        }
        return try {
            latch.await(timeoutMs.coerceAtLeast(0L), TimeUnit.MILLISECONDS)
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
            false
        }
    }

    fun droppedCount(): Int = dropped.get()

    private fun runLoop() {
        while (true) {
            val first = try {
                queue.take()
            } catch (_: InterruptedException) {
                return
            }
            if (first is Item.Barrier) {
                first.latch.countDown()
                continue
            }
            val batch = ArrayList<String>(32)
            batch.add((first as Item.Line).text)
            var barrier: Item.Barrier? = null
            while (batch.size < 64) {
                val next = queue.poll() ?: break
                if (next is Item.Line) {
                    batch.add(next.text)
                } else if (next is Item.Barrier) {
                    barrier = next
                    break
                }
            }
            try {
                writer(batch)
            } catch (_: Exception) {
                // 日志写入失败不能影响业务线程。
            }
            barrier?.latch?.countDown()
        }
    }
}

/**
 * 本机诊断日志与崩溃记录（等价 MOM Diagnostics 的 Android 实现）：
 *  - 目录：内部存储根目录 `mom/` 下的 `Logs/` 与 `Crashes/`（由 [MomStorage] 解析）；
 *    未取得公共目录权限时自动回退到 Android/data/com.hzs.mo/files/mom/，权限授予后迁移；
 *  - 普通日志经 [AsyncLogQueue] 后台单线程批量落盘，主线程只入队；导出与崩溃路径使用屏障同步刷盘；
 *  - 未捕获异常写入 Crashes/crash-<时间>.log 后继续交给系统默认处理器；
 *  - 导出：把 app.log、全部日志与崩溃记录 + 设备摘要打成 ZIP，保存到 mom/Exports/。
 */
@Singleton
class DiagnosticsLogger @Inject constructor(
    @param:ApplicationContext private val context: Context,
) {
    private val timeFormat = DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm:ss", Locale.CHINA)
    private val stampFormat = DateTimeFormatter.ofPattern("yyyyMMdd-HHmmss", Locale.CHINA)
    private val logQueue = AsyncLogQueue(LOG_QUEUE_CAPACITY) { batch -> appendBatch(batch) }

    val momRoot: File get() = MomStorage.momRoot(context)
    val logsDir: File get() = MomStoragePaths.ensureDir(File(momRoot, "Logs"))
    val crashesDir: File get() = MomStoragePaths.ensureDir(File(momRoot, "Crashes"))
    val exportsDir: File get() = MomStoragePaths.ensureDir(File(momRoot, "Exports"))

    init {
        MomStoragePaths.ensureDir(logsDir)
        MomStoragePaths.ensureDir(crashesDir)
        MomStoragePaths.ensureDir(exportsDir)
        installCrashHandler()
    }

    /**
     * 非阻塞写日志：格式化后在调用线程只入有界队列，磁盘追加由后台单线程批量完成。
     * 线程安全，可从主线程、IO 线程、网络回调与播放线程调用。
     */
    fun log(message: String) {
        try {
            val line = "${LocalDateTime.now().format(timeFormat)} $message\n"
            logQueue.enqueue(line)
        } catch (_: Exception) {
            // 日志写入失败不能影响业务主流程。
        }
    }

    /** 导出诊断包前/测试刷新队列：等待此前已入队日志落盘。 */
    internal fun flushPending(timeoutMs: Long = 1_500L): Boolean = logQueue.flush(timeoutMs)

    private fun appendBatch(lines: List<String>) {
        if (lines.isEmpty()) return
        try {
            val file = File(logsDir, "app.log")
            FileOutputStream(file, true).buffered().use { out ->
                for (line in lines) {
                    out.write(line.toByteArray(Charsets.UTF_8))
                }
                out.flush()
            }
        } catch (_: Exception) {
            // 日志写入失败不能影响业务主流程。
        }
    }

    fun counts(): Pair<Int, Int> {
        val logs = logsDir.listFiles()?.count { it.isFile } ?: 0
        val crashes = crashesDir.listFiles()?.count { it.isFile } ?: 0
        return logs to crashes
    }

    fun exportArchive(versionName: String, versionCode: Int): File {
        flushPending()
        MomStoragePaths.ensureDir(exportsDir)
        val stamp = LocalDateTime.now().format(stampFormat)
        val zip = File(exportsDir, "MOM-诊断日志-$stamp.zip")
        ZipOutputStream(BufferedOutputStream(FileOutputStream(zip))).use { out ->
            val summary = buildString {
                appendLine("MOM Android 空壳版诊断包")
                appendLine("版本：$versionName ($versionCode)")
                appendLine("导出时间：${LocalDateTime.now().format(timeFormat)}")
                appendLine("设备：${Build.MANUFACTURER} ${Build.MODEL}")
                appendLine("Android：${Build.VERSION.RELEASE} (API ${Build.VERSION.SDK_INT})")
                appendLine("ABI：${Build.SUPPORTED_ABIS.joinToString(",")}")
                appendLine("日志目录：${logsDir.absolutePath}")
                appendLine("崩溃目录：${crashesDir.absolutePath}")
            }
            writeEntry(out, "device-summary.txt", summary.toByteArray(Charsets.UTF_8))
            val seen = HashSet<String>()
            for ((prefix, dir) in listOf("logs" to logsDir, "crashes" to crashesDir)) {
                dir.listFiles()?.filter { it.isFile }?.sortedBy { it.name }?.forEach { file ->
                    val name = "$prefix/${file.name}"
                    if (seen.add(name)) {
                        writeEntry(out, name, file.readBytes())
                    }
                }
            }
        }
        log("导出诊断日志：${zip.absolutePath}")
        return zip
    }

    private fun writeEntry(out: ZipOutputStream, name: String, bytes: ByteArray) {
        out.putNextEntry(ZipEntry(name))
        out.write(bytes)
        out.closeEntry()
    }

    @Synchronized
    private fun installCrashHandler() {
        if (installed) return
        installed = true
        val previous = Thread.getDefaultUncaughtExceptionHandler()
        Thread.setDefaultUncaughtExceptionHandler { thread, throwable ->
            try {
                runCatching { flushPending(250L) }
                val stamp = LocalDateTime.now().format(stampFormat)
                val text = buildString {
                    appendLine("时间：${LocalDateTime.now().format(timeFormat)}")
                    appendLine("线程：${thread.name}")
                    appendLine("异常：${throwable.javaClass.name}: ${throwable.message}")
                    appendLine(throwable.stackTraceToString())
                }
                File(crashesDir, "crash-$stamp.log").writeText(text, Charsets.UTF_8)
            } catch (_: Exception) {
                // 忽略二次异常，保证系统默认处理器继续执行。
            }
            previous?.uncaughtException(thread, throwable)
        }
    }

    private companion object {
        const val LOG_QUEUE_CAPACITY = 512

        @Volatile
        var installed = false
    }
}