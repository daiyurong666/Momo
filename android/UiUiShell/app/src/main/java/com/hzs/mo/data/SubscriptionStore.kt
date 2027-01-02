package com.hzs.mo.data

import android.content.Context
import com.hzs.mo.domain.subscription.SubscriptionCodec
import com.hzs.mo.domain.subscription.SubscriptionRecord
import dagger.hilt.android.qualifiers.ApplicationContext
import java.io.File
import java.util.Locale
import javax.inject.Inject
import javax.inject.Singleton

/**
 * Hub / BOX 订阅本地存储（等价 MOMHub.HubStore + MOMBox.BOXStore 的索引与包文件落盘）：
 *  - 统一放在 `mom/Subscriptions/`（由 MomStorage 解析，权限授予后自动迁移公共目录）；
 *  - `index.json` 保存已导入记录索引，`packages/` 保存原始导入包（按 kind 分目录 hub/、box/）；
 *  - index.json 损坏时备份为 `index.json.corrupt-<时间戳>` 后从空索引恢复，并明确回报恢复状态；
 *  - 删除订阅时同时删除包文件，但绝不碰另一种 kind 的任何记录。
 */
@Singleton
class SubscriptionStore @Inject constructor(
    @param:ApplicationContext private val context: Context,
) {
    data class LoadResult(val records: List<SubscriptionRecord>, val recoveryNotice: String?)

    private val rootDir: File
        get() = MomStoragePaths.ensureDir(File(MomStorage.momRoot(context), SUBSCRIPTION_DIR))
    private val indexFile: File get() = File(rootDir, "index.json")
    private val packagesDir: File get() = MomStoragePaths.ensureDir(File(rootDir, "packages"))

    fun load(): LoadResult {
        val file = indexFile
        if (!file.exists()) return LoadResult(emptyList(), null)
        val text = runCatching { file.readText(Charsets.UTF_8) }.getOrNull()
        if (text.isNullOrBlank()) return LoadResult(emptyList(), null)
        val parsed = runCatching { SubscriptionCodec.decode(text) }.getOrNull()
        val looksValid = text.contains("\"records\"") && parsed != null
        if (!looksValid) {
            val backup = File(rootDir, "index.json.corrupt-${System.currentTimeMillis()}")
            runCatching { file.copyTo(backup, overwrite = true) }
            return LoadResult(emptyList(), "订阅索引损坏，已备份为 ${backup.name} 并重建空索引")
        }
        return LoadResult(parsed.orEmpty(), null)
    }

    fun save(records: List<SubscriptionRecord>): Boolean {
        return try {
            AtomicCacheWriter.writeText(indexFile, SubscriptionCodec.encode(records))
            true
        } catch (_: Exception) {
            false
        }
    }

    /** 保存原始包文件，返回包相对文件名（失败返回 null，不影响索引记录）。 */
    fun savePackage(record: SubscriptionRecord, bytes: ByteArray): String? {
        return try {
            val dir = MomStoragePaths.ensureDir(File(packagesDir, record.kind.wireName))
            val ext = when {
                record.kind.wireName == "hub" -> ".json"
                record.fileName.lowercase(Locale.ROOT).endsWith(".json") -> ".json"
                else -> ".js"
            }
            val safeBase = record.id.replace(Regex("[^A-Za-z0-9._-]"), "_").take(80).ifBlank { "package" }
            val file = File(dir, "$safeBase$ext")
            AtomicCacheWriter.writeBytes(file, bytes)
            "packages/${record.kind.wireName}/${file.name}"
        } catch (_: Exception) {
            null
        }
    }

    fun deletePackage(kind: String, recordId: String) {
        runCatching {
            val dir = File(packagesDir, kind)
            val safeBase = recordId.replace(Regex("[^A-Za-z0-9._-]"), "_").take(80)
            if (safeBase.isEmpty()) return
            dir.listFiles()?.filter { it.isFile && (it.name.startsWith("$safeBase.") || it.name == safeBase) }
                ?.forEach { it.delete() }
        }
    }

    /** 读取导入时落盘的原始订阅包（运行时解码/执行用）；不存在时返回 null。 */
    fun readPackage(kind: String, recordId: String): ByteArray? {
        return runCatching {
            val safeKind = kind.replace(Regex("[^a-z]"), "")
            if (safeKind != "hub" && safeKind != "box") return null
            val dir = File(packagesDir, safeKind)
            val safeBase = recordId.replace(Regex("[^A-Za-z0-9._-]"), "_").take(80)
            if (safeBase.isEmpty()) return null
            val file = dir.listFiles()?.firstOrNull { it.isFile && (it.name.startsWith("$safeBase.") || it.name == safeBase) }
                ?: return null
            if (file.length() <= 0L || file.length() > 3L * 1024 * 1024) return null
            file.readBytes()
        }.getOrNull()
    }

    private companion object {
        const val SUBSCRIPTION_DIR = "Subscriptions"
    }
}
