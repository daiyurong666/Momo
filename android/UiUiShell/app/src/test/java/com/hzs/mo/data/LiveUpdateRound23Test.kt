package com.hzs.mo.data

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.io.File

/**
 * 实网探针（默认跳过）：直接调用项目的 UpdateClient 拉取内置镜像清单并下载安装包、校验 SHA-256。
 * 运行：MOM_LIVE_UPDATE=1 MOM_LIVE_OUT=/tmp/update_probe.json ./gradlew :app:testDebugUnitTest --tests '*LiveUpdateRound23Test*'
 */
class LiveUpdateRound23Test {

    @Test
    fun liveMirrorCheckAndDownload() {
        assumeTrue(System.getenv("MOM_LIVE_UPDATE") == "1")
        val manifestHit = UpdateClient.fetchManifest("0.4.3") { line -> println("MOM_LIVE_LOG $line") }
        val manifest = manifestHit.manifest
        assertTrue(manifest.version.matches(Regex("\\d+\\.\\d+\\.\\d+")))
        assertTrue(UpdateManifestParserProxy.isValidSha(manifest.apkSha256))
        assertTrue("清单未提供 apk_url", manifest.apkUrl.isNotBlank())
        val dir = File(System.getProperty("java.io.tmpdir"), "mom_update_live_test_${System.currentTimeMillis()}").apply { mkdirs() }
        val target = File(dir, "UiUiShell-update.apk")
        val progress = mutableListOf<Int>()
        val started = System.currentTimeMillis()
        val downloaded = UpdateClient.downloadApk(
            currentVersion = "0.4.3",
            apkUrl = manifest.apkUrl,
            apkMirrors = manifest.apkMirrors,
            expectedSha256 = manifest.apkSha256,
            expectedSizeBytes = manifest.apkSizeBytes,
            targetFile = target,
            onProgress = { _, _, percent -> if (progress.lastOrNull() != percent) progress += percent },
            log = { line -> println("MOM_LIVE_LOG $line") },
        )
        val elapsed = System.currentTimeMillis() - started
        assertEquals(manifest.apkSha256, downloaded.sha256)
        assertTrue(downloaded.file.isFile && downloaded.file.length() == manifest.apkSizeBytes)
        assertTrue(progress.last() == 100)
        val json = "{\n" +
            "  \"version\": \"${manifest.version}\",\n" +
            "  \"manifestSource\": \"${UpdateManifestParserProxy.label(manifestHit.sourceUrl)}\",\n" +
            "  \"apkUrlHost\": \"${UpdateManifestParserProxy.host(manifest.apkUrl)}\",\n" +
            "  \"apkSize\": ${downloaded.sizeBytes},\n" +
            "  \"sha256\": \"${downloaded.sha256}\",\n" +
            "  \"downloadMs\": $elapsed,\n" +
            "  \"progressEvents\": ${progress.size}\n" +
            "}\n"
        val outPath = System.getenv("MOM_LIVE_OUT")?.takeIf { it.isNotBlank() }
        if (outPath != null) File(outPath).writeText(json)
        println("MOM_LIVE_OUT $json")
        dir.deleteRecursively()
    }

    private object UpdateManifestParserProxy {
        fun isValidSha(value: String) = com.hzs.mo.domain.model.UpdateManifestParser.isValidSha256(value)
        fun label(url: String) = com.hzs.mo.domain.model.UpdateManifestParser.manifestSourceLabel(url)
        fun host(url: String) = runCatching { java.net.URL(url).host }.getOrDefault("")
    }
}