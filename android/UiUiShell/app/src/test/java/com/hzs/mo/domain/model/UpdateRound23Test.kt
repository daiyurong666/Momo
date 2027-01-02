package com.hzs.mo.domain.model

import com.hzs.mo.data.UpdateClient
import com.hzs.mo.ui.settings.SettingsUiState
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class UpdateRound23Test {

    private val sha = "df129f0bab8f35c99361a302aebb0b439a9c73778eff4b83ad0016fe98fe87c4"

    @Test
    fun manifestParserExtractsVersionNotesAndApkMetadata() {
        val body = """
            {
              "platform": "android",
              "app": "MOM",
              "version": "0.4.4",
              "apk_url": "https://github.com/daiyurong666/Momo/releases/download/android-v0.4.4/MOM-Android-0.4.4-release.apk",
              "apk_mirrors": [
                "https://gh-proxy.com/https://github.com/daiyurong666/Momo/releases/download/android-v0.4.4/MOM-Android-0.4.4-release.apk",
                "https://ghproxy.net/https://github.com/daiyurong666/Momo/releases/download/android-v0.4.4/MOM-Android-0.4.4-release.apk"
              ],
              "apk_sha256": "$sha",
              "apk_size": 12991681,
              "notes": "1. 支持应用内下载更新\n2. 支持 SHA-256 校验"
            }
        """.trimIndent()
        val manifest = UpdateManifestParser.parse(body)
        assertEquals("0.4.4", manifest.version)
        assertEquals(
            "https://github.com/daiyurong666/Momo/releases/download/android-v0.4.4/MOM-Android-0.4.4-release.apk",
            manifest.apkUrl,
        )
        assertEquals(
            listOf(
                "https://gh-proxy.com/https://github.com/daiyurong666/Momo/releases/download/android-v0.4.4/MOM-Android-0.4.4-release.apk",
                "https://ghproxy.net/https://github.com/daiyurong666/Momo/releases/download/android-v0.4.4/MOM-Android-0.4.4-release.apk",
            ),
            manifest.apkMirrors,
        )
        assertEquals(sha, manifest.apkSha256)
        assertEquals(12991681L, manifest.apkSizeBytes)
        assertTrue(manifest.notes.contains("支持应用内下载更新"))
        assertTrue(UpdateManifestParser.isValidSha256(manifest.apkSha256))
    }

    @Test
    fun manifestParserRejectsNonSemverAndDropsUnsafeUrls() {
        var rejected = false
        try {
            UpdateManifestParser.parse("""{"version":"0.4"}""")
        } catch (_: IllegalArgumentException) {
            rejected = true
        }
        assertTrue(rejected)
        val manifest = UpdateManifestParser.parse(
            """{"version":"0.4.4","apk_url":"javascript:alert(1)","apk_mirrors":["ftp://bad","https://ok.example/a.apk","https://gh-proxy.com/https://github.com/daiyurong666/Momo/releases/download/v1/a.apk"]}"""
        )
        assertEquals("", manifest.apkUrl)
        assertEquals(
            listOf("https://gh-proxy.com/https://github.com/daiyurong666/Momo/releases/download/v1/a.apk"),
            manifest.apkMirrors,
        )
        assertFalse(UpdateManifestParser.isValidSha256("1234"))
    }

    @Test
    fun manifestCandidatesUseBuiltInMirrorsBeforeGithubPrimary() {
        val urls = UpdateManifestParser.manifestCandidateUrls()
        assertTrue(urls.any { it.contains("gh-proxy.com") })
        assertTrue(urls.any { it.contains("ghproxy.net") })
        assertTrue(urls.any { it.contains("cdn.jsdelivr.net") })
        assertEquals(SettingsFormat.UI_UI_SHELL_UPDATE_MANIFEST_URL, urls.last())
        assertTrue(urls.all { it.endsWith("UiUiShellUpdate.json") })
        assertFalse(urls.any { it.endsWith("MOMUpdate.json") })
        assertEquals("gh-proxy 内置镜像", UpdateManifestParser.manifestSourceLabel(SettingsFormat.UI_UI_SHELL_UPDATE_MANIFEST_MIRRORS.first()))
        assertEquals("jsDelivr 内置镜像", UpdateManifestParser.manifestSourceLabel("https://cdn.jsdelivr.net/gh/daiyurong666/Momo@main/UiUiShellUpdate.json"))
        assertEquals("GitHub 直连", UpdateManifestParser.manifestSourceLabel(SettingsFormat.UI_UI_SHELL_UPDATE_MANIFEST_URL))
    }

    @Test
    fun apkCandidatesTryDeclaredThenBuiltInGithubProxies() {
        val direct = UpdateManifestParser.apkCandidateUrls(
            "https://github.com/daiyurong666/Momo/releases/download/v1/mom.apk",
            listOf(
                "https://gh-proxy.com/https://github.com/daiyurong666/Momo/releases/download/v1/mom.apk",
                "http://insecure.example.com/mom.apk",
            ),
        )
        assertEquals(
            listOf(
                "https://github.com/daiyurong666/Momo/releases/download/v1/mom.apk",
                "https://gh-proxy.com/https://github.com/daiyurong666/Momo/releases/download/v1/mom.apk",
                "https://ghproxy.net/https://github.com/daiyurong666/Momo/releases/download/v1/mom.apk",
            ),
            direct,
        )
        val github = UpdateManifestParser.apkCandidateUrls(
            "https://github.com/daiyurong666/Momo/releases/download/v1/mom.apk",
            emptyList(),
        )
        assertTrue(github.first().startsWith("https://github.com/"))
        assertTrue(github.any { it == "https://gh-proxy.com/https://github.com/daiyurong666/Momo/releases/download/v1/mom.apk" })
        assertTrue(github.any { it == "https://ghproxy.net/https://github.com/daiyurong666/Momo/releases/download/v1/mom.apk" })
        assertFalse(github.any { it.contains("ghfast.top") })
        assertEquals(github.distinct().size, github.size)
        val raw = UpdateManifestParser.apkCandidateUrls(
            "https://raw.githubusercontent.com/daiyurong666/Momo/main/app.apk",
            emptyList(),
        )
        assertTrue(raw.contains("https://cdn.jsdelivr.net/gh/daiyurong666/Momo@main/app.apk"))
    }

    @Test
    fun manifestRequestsCarryCacheBusterToAvoidStaleMirrorEdges() {
        val plain = "https://ghproxy.net/https://raw.githubusercontent.com/daiyurong666/Momo/main/UiUiShellUpdate.json"
        assertEquals("$plain?t=123", UpdateClient.cacheBustedUrl(plain, 123L))
        val withQuery = "https://cdn.jsdelivr.net/gh/daiyurong666/Momo@main/UiUiShellUpdate.json?x=1"
        assertEquals("$withQuery&t=456", UpdateClient.cacheBustedUrl(withQuery, 456L))
    }

    @Test
    fun uiStateExposesDownloadProgressAndInstallText() {
        val downloading = SettingsUiState(
            updateStatus = "available",
            updateVersion = "0.4.4",
            updateDownloading = true,
            updateProgress = 42,
            updateApkSize = 12_991_681L,
            updateManifestSource = "gh-proxy 内置镜像",
        )
        assertEquals("正在下载安装包 42%", downloading.updateStatusText)
        assertEquals("下载进度：42%", downloading.updateProgressText)
        assertEquals("12.4 MB", downloading.updateSizeText)
        val ready = downloading.copy(updateDownloading = false, updateReady = true, updateProgress = 100)
        assertEquals("安装包已下载并通过 SHA-256 校验", ready.updateStatusText)
        assertEquals("下载完成，校验通过，可立即安装", ready.updateProgressText)
        assertTrue(ready.toNativePayload().contains("updateReady=1"))
    }
}