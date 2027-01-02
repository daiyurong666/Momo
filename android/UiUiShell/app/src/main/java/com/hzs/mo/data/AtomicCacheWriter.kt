package com.hzs.mo.data

import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.io.OutputStream
import java.nio.file.AtomicMoveNotSupportedException
import java.nio.file.Files
import java.nio.file.StandardCopyOption

/**
 * 非续传缓存与快照的同目录原子提交器。
 *
 * 每次写入使用独立临时文件；写入、刷新或关闭失败时仅清理自己的临时文件，
 * 不删除旧目标。成功后先替换再对读取者可见，避免并发写入共用 `.tmp` 导致
 * 文件混写、丢失或其中一个调用被误判失败。
 *
 * 这里不用于断点续传分片：续传文件必须跨会话保留，生命周期与提交语义不同。
 */
internal object AtomicCacheWriter {

    fun writeBytes(target: File, bytes: ByteArray) {
        write(target) { output -> output.write(bytes) }
    }

    fun writeText(target: File, text: String) {
        writeBytes(target, text.toByteArray(Charsets.UTF_8))
    }

    fun write(target: File, writer: (OutputStream) -> Unit) {
        val destination = target.absoluteFile
        val parent = destination.parentFile
            ?: throw IOException("目标文件没有父目录：${destination.path}")
        if (!parent.isDirectory && !parent.mkdirs() && !parent.isDirectory) {
            throw IOException("无法创建缓存目录：${parent.path}")
        }
        val temp = Files.createTempFile(parent.toPath(), ".${destination.name}.", ".tmp")
        var committed = false
        try {
            FileOutputStream(temp.toFile()).use { output -> writer(output) }
            moveReplacing(temp, destination)
            committed = true
        } finally {
            if (!committed) {
                runCatching { Files.deleteIfExists(temp) }
            }
        }
    }

    private fun moveReplacing(temp: java.nio.file.Path, destination: File) {
        try {
            Files.move(
                temp,
                destination.toPath(),
                StandardCopyOption.ATOMIC_MOVE,
                StandardCopyOption.REPLACE_EXISTING,
            )
        } catch (_: AtomicMoveNotSupportedException) {
            Files.move(temp, destination.toPath(), StandardCopyOption.REPLACE_EXISTING)
        }
    }
}
