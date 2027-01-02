package com.hzs.mo.data

import android.content.Context
import com.hzs.mo.domain.model.LocalScanDirectoryOption
import com.hzs.mo.domain.model.OfflineDirectoryOption
import com.hzs.mo.domain.model.SettingsFormat
import com.hzs.mo.domain.model.SettingsPersisted
import com.hzs.mo.domain.model.UpdateManifestParser
import dagger.hilt.android.qualifiers.ApplicationContext
import java.io.File
import java.io.IOException
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.format.DateTimeFormatter
import java.util.Locale
import javax.inject.Inject
import javax.inject.Singleton

data class CacheSnapshot(
    val totalBytes: Long,
    val imageBytes: Long,
    val videoBytes: Long,
    val otherBytes: Long,
    val fileCount: Int,
)

data class BackupSnapshot(
    val exists: Boolean,
    val sizeBytes: Long,
    val modifiedAt: String,
)

data class LibrarySnapshot(
    val videoFiles: List<File>,
    val bytes: Long,
)

data class UpdateLookupResult(
    val version: String,
    val notes: String,
    val apkUrl: String = "",
    val apkMirrors: List<String> = emptyList(),
    val apkSha256: String = "",
    val apkSizeBytes: Long = 0L,
    val build: Int = 0,
    val updatedAt: String = "",
    val buildId: String = "",
    val manifestSource: String = "",
)

data class DownloadedUpdate(
    val file: File,
    val sha256: String,
    val mirrorUrl: String,
    val sizeBytes: Long,
)

/**
 * 设置页涉及的本机文件链路：本地媒体扫描、缓存统计/清理、账本备份、115 凭证导出、STRM 生成、
 * 更新检查 / 安装包下载（网络细节委托 UpdateClient）。全部运行在 IO 线程（由 ViewModel 调度）。
 */
@Singleton
class SettingsFileStore @Inject constructor(
    @param:ApplicationContext private val context: Context,
    private val diagnostics: DiagnosticsLogger,
) {
    private val timeFormat = DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm", Locale.CHINA)

    val momRoot: File get() = ensureDir(diagnostics.momRoot)

    fun scanDirectoryFor(key: String): File =
        ensureDir(File(momRoot, LocalScanDirectoryOption.fromWire(key).relativePath))

    fun offlineDirectoryFor(key: String): File =
        ensureDir(File(momRoot, OfflineDirectoryOption.fromWire(key).relativePath))

    fun scanVideos(localScanDirectoryKey: String, enabled: Boolean): LibrarySnapshot {
        if (!enabled) return LibrarySnapshot(emptyList(), 0L)
        val root = scanDirectoryFor(localScanDirectoryKey)
        val files = collectVideos(root)
        return LibrarySnapshot(files, files.sumOf { it.length() })
    }

    fun downloads(): List<File> {
        val root = ensureDir(File(momRoot, "Downloads"))
        return root.walkTopDown()
            .maxDepth(4)
            .filter { it.isFile }
            .sortedByDescending { it.lastModified() }
            .take(30)
            .toList()
    }

    fun generateStrm(videos: List<File>): Int {
        val strmDir = ensureDir(File(momRoot, "STRM"))
        var count = 0
        for (video in videos) {
            val base = video.nameWithoutExtension.ifBlank { "media-${video.length()}" }
            val target = File(strmDir, "$base.strm")
            try {
                target.writeText(video.absolutePath, Charsets.UTF_8)
                count++
            } catch (_: IOException) {
                // 单个条目失败不影响其余生成。
            }
        }
        return count
    }

    fun cacheSnapshot(): CacheSnapshot {
        val cacheDir = context.cacheDir
        var total = 0L
        var image = 0L
        var video = 0L
        var other = 0L
        var files = 0
        cacheDir.walkTopDown().filter { it.isFile }.forEach { file ->
            val len = file.length()
            total += len
            files++
            when (file.extension.lowercase(Locale.US)) {
                "jpg", "jpeg", "png", "webp", "gif", "bmp" -> image += len
                "mp4", "mkv", "ts", "m4s", "mov", "webm", "avi" -> video += len
                else -> other += len
            }
        }
        return CacheSnapshot(total, image, video, other, files)
    }

    fun clearCache(): Int {
        val cacheDir = context.cacheDir
        var removed = 0
        cacheDir.listFiles()?.forEach { child ->
            if (deleteRecursively(child)) removed++
        }
        return removed
    }

    fun backupFile(): File = File(ensureDir(File(momRoot, "Backup")), "ledger-backup.json")

    fun backupSnapshot(): BackupSnapshot {
        val file = backupFile()
        if (!file.isFile) return BackupSnapshot(false, 0L, "")
        val stamp = LocalDateTime.ofInstant(
            java.time.Instant.ofEpochMilli(file.lastModified()),
            java.time.ZoneId.systemDefault(),
        ).format(timeFormat)
        return BackupSnapshot(true, file.length(), stamp)
    }

    fun exportBackup(settings: SettingsPersisted): File {
        val file = backupFile()
        val now = LocalDateTime.now().format(timeFormat)
        val content = buildString {
            appendLine("# uiui-shell-ledger-backup-v1")
            appendLine("createdAt=$now")
            append(settings.encode())
            appendLine()
        }
        file.writeText(content, Charsets.UTF_8)
        diagnostics.log("导出设置备份：${file.absolutePath}")
        return file
    }

    /** 读取备份文件；格式不匹配时返回 null。 */
    fun readBackup(): SettingsPersisted? {
        val file = backupFile()
        if (!file.isFile) return null
        val raw = runCatching { file.readText(Charsets.UTF_8) }.getOrNull() ?: return null
        if (!raw.contains("# uiui-shell-ledger-backup-v1")) return null
        val payload = raw.lineSequence()
            .filterNot { it.startsWith("#") || it.startsWith("createdAt=") }
            .joinToString("\n")
        if (!payload.contains("theme=")) return null
        return SettingsPersisted.decode(payload)
    }

    fun deleteBackup(): Boolean = backupFile().delete()

    fun credentialsFile(): File = File(ensureDir(File(momRoot, "Backup")), "credentials.json")

    fun exportCredentials(credentialCount: Int): File {
        val file = credentialsFile()
        val now = LocalDateTime.now().format(timeFormat)
        file.writeText(
            "{\n  \"format\": \"uiui-shell-credentials-v1\",\n  \"exportedAt\": \"$now\",\n  \"accounts\": []\n}\n",
            Charsets.UTF_8,
        )
        diagnostics.log("导出凭证文件：count=$credentialCount path=${file.absolutePath}")
        return file
    }

    fun importCredentials(): String {
        val file = credentialsFile()
        if (!file.isFile) return "未找到可导入的凭证文件"
        return "当前空壳版尚未接入 115 登录链路，未导入任何云端凭证"
    }

    /** 检查更新：委托 UpdateClient 并发请求内置镜像与 GitHub 主源。 */
    fun updateCheck(currentVersion: String): UpdateLookupResult {
        diagnostics.log("检查更新：主通道 ${SettingsFormat.UI_UI_SHELL_UPDATE_MANIFEST_URL}（内置镜像并发）")
        val hit = UpdateClient.fetchManifest(currentVersion) { line -> diagnostics.log(line) }
        val manifest = hit.manifest
        val notes = SettingsFormat.notesNumbered(manifest.notes)
            .ifBlank { "1. 发现新版本 ${manifest.version}，请在发布页查看完整说明" }
            .split(';')
            .joinToString(";")
        return UpdateLookupResult(
            version = manifest.version,
            notes = notes,
            apkUrl = manifest.apkUrl,
            apkMirrors = manifest.apkMirrors,
            apkSha256 = manifest.apkSha256,
            apkSizeBytes = manifest.apkSizeBytes,
            build = manifest.build,
            updatedAt = manifest.updatedAt,
            buildId = manifest.buildId,
            manifestSource = UpdateManifestParser.manifestSourceLabel(hit.sourceUrl),
        )
    }

    fun updateDirectory(): File = ensureDir(File(context.filesDir, "updates"))

    fun updateApkFile(): File = File(updateDirectory(), "UiUiShell-update.apk")

    fun verifyUpdateFile(file: File, expectedSha256: String): Boolean {
        if (!file.isFile || file.length() <= 0L) return false
        if (!UpdateManifestParser.isValidSha256(expectedSha256)) return false
        return runCatching { UpdateClient.sha256Of(file).equals(expectedSha256.trim(), ignoreCase = true) }.getOrDefault(false)
    }

    /** 下载更新 APK：委托 UpdateClient 逐镜像下载、进度回调并做 SHA-256/大小校验。 */
    fun downloadUpdate(
        apkUrl: String,
        apkMirrors: List<String>,
        expectedSha256: String,
        expectedSizeBytes: Long,
        currentVersion: String = "0.4.4",
        onProgress: (downloadedBytes: Long, totalBytes: Long, percent: Int) -> Unit = { _, _, _ -> },
    ): DownloadedUpdate {
        val result = UpdateClient.downloadApk(
            currentVersion = currentVersion,
            apkUrl = apkUrl,
            apkMirrors = apkMirrors,
            expectedSha256 = expectedSha256,
            expectedSizeBytes = expectedSizeBytes,
            targetFile = updateApkFile(),
            onProgress = onProgress,
            log = { line -> diagnostics.log(line) },
        )
        return DownloadedUpdate(result.file, result.sha256, result.mirrorUrl, result.sizeBytes)
    }

    fun todayMonth(): String = LocalDate.now().format(DateTimeFormatter.ofPattern("yyyy-MM", Locale.CHINA))

    fun todayDate(): String = LocalDate.now().format(DateTimeFormatter.ofPattern("yyyy-MM-dd", Locale.CHINA))

    fun formatTime(millis: Long): String =
        LocalDateTime.ofInstant(java.time.Instant.ofEpochMilli(millis), java.time.ZoneId.systemDefault()).format(timeFormat)

    private fun collectVideos(root: File): List<File> {
        if (!root.exists()) return emptyList()
        return root.walkTopDown()
            .maxDepth(4)
            .onEnter { dir -> !dir.name.startsWith(".") }
            .filter { it.isFile && it.extension.lowercase(Locale.US) in VIDEO_EXTENSIONS }
            .sortedBy { it.absolutePath.lowercase(Locale.US) }
            .toList()
    }

    private fun deleteRecursively(file: File): Boolean {
        if (file.isDirectory) {
            file.listFiles()?.forEach { child -> deleteRecursively(child) }
        }
        return runCatching { file.delete() }.getOrDefault(false)
    }

    private fun ensureDir(dir: File): File {
        if (!dir.exists()) dir.mkdirs()
        return dir
    }

    private companion object {
        val VIDEO_EXTENSIONS = setOf("mp4", "mkv", "avi", "mov", "wmv", "flv", "ts", "m2ts", "webm", "rmvb", "m4v")
    }
}