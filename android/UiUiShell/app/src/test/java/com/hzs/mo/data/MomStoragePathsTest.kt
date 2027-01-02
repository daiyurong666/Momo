package com.hzs.mo.data

import java.io.File
import java.nio.file.Files
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class MomStoragePathsTest {

    @Test
    fun candidatesPreferPublicThenExternalThenInternalWithLowercaseFolder() {
        val base = tempDir("candidates")
        try {
            val publicDir = File(base, "public")
            val externalDir = File(base, "external")
            val internalDir = File(base, "internal")
            val result = MomStoragePaths.candidates(publicDir, externalDir, internalDir)
            assertEquals(
                listOf(
                    File(publicDir, "mom").absolutePath,
                    File(externalDir, "mom").absolutePath,
                    File(internalDir, "mom").absolutePath,
                ),
                result.map { it.absolutePath },
            )
        } finally {
            base.deleteRecursively()
        }
    }

    @Test
    fun resolveWritablePrefersPublicInternalStorageFolderAndCreatesAllAppSubdirs() {
        val base = tempDir("prefer-public")
        try {
            val publicDir = File(base, "public").also { it.mkdirs() }
            val externalDir = File(base, "external").also { it.mkdirs() }
            val internalDir = File(base, "internal").also { it.mkdirs() }
            val root = MomStoragePaths.resolveWritable(publicDir, externalDir, internalDir)
            assertEquals(File(publicDir, "mom").absolutePath, root.absolutePath)
            assertTrue(root.isDirectory)
            for (sub in listOf("Logs", "Crashes", "Exports", "Downloads")) {
                assertTrue("缺少子目录 $sub", File(root, sub).isDirectory)
            }
            assertFalse(File(root, ".mom-write-probe").exists())
        } finally {
            base.deleteRecursively()
        }
    }

    @Test
    fun resolveWritableFallsBackToExternalFilesWhenPublicBlocked() {
        val base = tempDir("fallback-external")
        try {
            val publicDir = File(base, "public").also { it.mkdirs() }
            val externalDir = File(base, "external").also { it.mkdirs() }
            val internalDir = File(base, "internal").also { it.mkdirs() }
            val root = MomStoragePaths.resolveWritable(
                publicStorageDir = publicDir,
                externalFilesDir = externalDir,
                internalFilesDir = internalDir,
                probe = { it.absolutePath != File(publicDir, "mom").absolutePath },
            )
            assertEquals(File(externalDir, "mom").absolutePath, root.absolutePath)
        } finally {
            base.deleteRecursively()
        }
    }

    @Test
    fun resolveWritableFallsBackToInternalWhenPublicAndExternalBlocked() {
        val base = tempDir("fallback-internal")
        try {
            val publicDir = File(base, "public").also { it.mkdirs() }
            val externalDir = File(base, "external").also { it.mkdirs() }
            val internalDir = File(base, "internal").also { it.mkdirs() }
            val root = MomStoragePaths.resolveWritable(
                publicStorageDir = publicDir,
                externalFilesDir = externalDir,
                internalFilesDir = internalDir,
                probe = { it.absolutePath == File(internalDir, "mom").absolutePath },
            )
            assertEquals(File(internalDir, "mom").absolutePath, root.absolutePath)
        } finally {
            base.deleteRecursively()
        }
    }

    @Test
    fun copyDiagnosticsIfMissingMigratesLogsAndCrashesWithoutOverwriting() {
        val base = tempDir("migrate")
        try {
            val previous = File(base, "fallback").also { it.mkdirs() }
            val target = File(base, "public/mom").also { it.mkdirs() }
            File(previous, "Logs").mkdirs()
            File(previous, "Crashes").mkdirs()
            File(previous, "Exports").mkdirs()
            File(previous, "Downloads").mkdirs()
            File(previous, "Logs/app.log").writeText("old-log")
            File(previous, "Logs/render.log").writeText("old-render")
            File(previous, "Crashes/crash-1.log").writeText("old-crash")
            File(previous, "Exports/diag.zip").writeText("old-zip")
            File(previous, "Downloads/video.mp4").writeText("old-download")
            File(target, "Logs").mkdirs()
            File(target, "Logs/app.log").writeText("new-log")

            MomStoragePaths.copyDiagnosticsIfMissing(previous, target)

            assertEquals("new-log", File(target, "Logs/app.log").readText())
            assertEquals("old-render", File(target, "Logs/render.log").readText())
            assertEquals("old-crash", File(target, "Crashes/crash-1.log").readText())
            assertEquals("old-zip", File(target, "Exports/diag.zip").readText())
            assertFalse(File(target, ".mom-write-probe").exists())
            // 迁移只补齐诊断文件；下载文件不跨存储搬运。
            assertFalse(File(target, "Downloads/video.mp4").exists())
        } finally {
            base.deleteRecursively()
        }
    }

    @Test
    fun ensureAppDirsAndDownloadDirCreateFixedSubdirsUnderMom() {
        val base = tempDir("app-dirs")
        try {
            val mom = File(base, "mom")
            val root = MomStoragePaths.ensureAppDirs(mom)
            assertEquals(mom.absolutePath, root.absolutePath)
            assertEquals(listOf("Crashes", "Downloads", "Exports", "Logs"), mom.list()?.sorted() ?: emptyList<String>())

            val downloads = MomStoragePaths.downloadDir(mom)
            assertEquals(File(mom, "Downloads").absolutePath, downloads.absolutePath)
            assertTrue(downloads.isDirectory)
            // 幂等：重复调用不破坏现有文件。
            File(downloads, "existing.mp4").writeText("x")
            MomStoragePaths.ensureAppDirs(mom)
            assertTrue(File(downloads, "existing.mp4").exists())
        } finally {
            base.deleteRecursively()
        }
    }

    private fun tempDir(prefix: String): File =
        Files.createTempDirectory("mom-$prefix-").toFile()
}