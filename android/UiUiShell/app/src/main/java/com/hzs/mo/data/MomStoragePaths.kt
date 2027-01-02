package com.hzs.mo.data

import java.io.File

/**
 * MOM 应用目录的纯路径策略（不依赖 Android API，可直接跑 JVM 单测）。
 *
 * 用户要求：在本地内部存储设备新建 `mom` 应用文件夹，日志、崩溃记录与下载都存放在这里。
 * 解析优先级：
 *  1. 公共内部存储根目录 `<内部存储>/mom`（`/storage/emulated/0/mom`，文件管理器可见）；
 *     只有当进程已获得对应存储权限且目录可写时才会被选中。
 *  2. 应用专属外部目录 `<外部files>/mom`（`/storage/emulated/0/Android/data/com.hzs.mo/files/mom`），
 *     无需权限、始终可写。
 *  3. 应用私有内部目录 `<filesDir>/mom`（最终兜底，保证日志/崩溃记录/下载不会丢失）。
 */
object MomStoragePaths {
    const val APP_FOLDER = "mom"
    const val DOWNLOAD_SUBDIR = "Downloads"
    val DIAGNOSTIC_SUBDIRS = listOf("Logs", "Crashes", "Exports")
    val APP_SUBDIRS = DIAGNOSTIC_SUBDIRS + DOWNLOAD_SUBDIR

    fun candidates(publicStorageDir: File?, externalFilesDir: File?, internalFilesDir: File): List<File> {
        val result = ArrayList<File>(3)
        if (publicStorageDir != null) result.add(File(publicStorageDir, APP_FOLDER))
        if (externalFilesDir != null) result.add(File(externalFilesDir, APP_FOLDER))
        result.add(File(internalFilesDir, APP_FOLDER))
        return result.distinctBy { it.absolutePath }
    }

    fun resolveWritable(
        publicStorageDir: File?,
        externalFilesDir: File?,
        internalFilesDir: File,
        probe: (File) -> Boolean = ::probeWritable,
    ): File {
        for (candidate in candidates(publicStorageDir, externalFilesDir, internalFilesDir)) {
            if (probe(candidate)) {
                return ensureAppDirs(candidate)
            }
        }
        return ensureAppDirs(File(internalFilesDir, APP_FOLDER))
    }

    fun probeWritable(dir: File): Boolean {
        return try {
            if (!dir.exists() && !dir.mkdirs()) return false
            if (!dir.isDirectory) return false
            val probe = File(dir, ".mom-write-probe")
            probe.writeText("ok", Charsets.UTF_8)
            val ok = probe.readText(Charsets.UTF_8) == "ok"
            probe.delete()
            ok
        } catch (_: Exception) {
            false
        }
    }

    fun ensureDir(dir: File): File {
        if (!dir.exists()) dir.mkdirs()
        return dir
    }

    /** 建立 `mom/Logs`、`mom/Crashes`、`mom/Exports` 与 `mom/Downloads` 固定子目录。 */
    fun ensureAppDirs(root: File): File {
        ensureDir(root)
        for (name in APP_SUBDIRS) ensureDir(File(root, name))
        return root
    }

    /** 下载目录固定在 `mom/Downloads`，不写系统相册。 */
    fun downloadDir(root: File): File = ensureDir(File(root, DOWNLOAD_SUBDIR))

    /** 存储根目录从回退目录迁移到公共 `mom` 时，补齐早期日志与崩溃记录（不覆盖目标已有文件）。 */
    fun copyDiagnosticsIfMissing(fromRoot: File, toRoot: File) {
        if (fromRoot.absolutePath == toRoot.absolutePath) return
        for (subdir in DIAGNOSTIC_SUBDIRS) {
            copyMissing(File(fromRoot, subdir), File(toRoot, subdir))
        }
    }

    private fun copyMissing(from: File, to: File) {
        if (!from.exists()) return
        if (from.isDirectory) {
            ensureDir(to)
            from.listFiles()?.forEach { child -> copyMissing(child, File(to, child.name)) }
            return
        }
        if (!to.exists()) {
            try {
                ensureDir(to.parentFile ?: to)
                from.copyTo(to, overwrite = false)
            } catch (_: Exception) {
                // 迁移失败不阻塞运行；原回退目录中的文件仍保留。
            }
        }
    }
}