package com.hzs.mo.domain.model

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** 第二十四轮：更新检测与 APK 下载只允许 GitHub 与 GitHub 直连镜像，禁止豆包 CDN / Feishu 链接。 */
class UpdateRound24Test {

    private val releaseApk =
        "https://github.com/daiyurong666/Momo/releases/download/android-v0.4.3/UiUiShell-Android-0.4.3-release.apk"
    private val proxyApk = "https://gh-proxy.com/$releaseApk"
    private val ghproxyApk = "https://ghproxy.net/$releaseApk"
    private val sha = "7cb75fa904fdd36134b2fa1b7e99907af85b1914a39b2e50f1c41daf55cf9057"

    @Test
    fun githubOnlyWhitelistAcceptsGitHubAndMirrors() {
        assertTrue(UpdateManifestParser.isAllowedUpdateUrl(releaseApk))
        assertTrue(UpdateManifestParser.isAllowedUpdateUrl(proxyApk))
        assertTrue(UpdateManifestParser.isAllowedUpdateUrl(ghproxyApk))
        assertTrue(
            UpdateManifestParser.isAllowedUpdateUrl(
                "https://raw.githubusercontent.com/daiyurong666/Momo/main/UiUiShellUpdate.json"
            )
        )
        assertTrue(
            UpdateManifestParser.isAllowedUpdateUrl(
                "https://cdn.jsdelivr.net/gh/daiyurong666/Momo@main/UiUiShellUpdate.json"
            )
        )
        assertFalse(UpdateManifestParser.isAllowedUpdateUrl("https://aka.doubaocdn.com/s/YtfttRsGIk"))
        assertFalse(UpdateManifestParser.isAllowedUpdateUrl("https://my.feishu.cn/file/PRmSbjkV3o9FExxlSRkco3vK6df"))
        assertFalse(UpdateManifestParser.isAllowedUpdateUrl("https://ghfast.top/$releaseApk"))
        assertFalse(UpdateManifestParser.isAllowedUpdateUrl("https://gh-proxy.com/https://aka.doubaocdn.com/s/x"))
        assertFalse(UpdateManifestParser.isAllowedUpdateUrl("https://gh-proxy.com/https://example.com/a.apk"))
        assertFalse(UpdateManifestParser.isAllowedUpdateUrl("http://github.com/daiyurong666/Momo/releases/download/v1/a.apk"))
        assertFalse(UpdateManifestParser.isAllowedUpdateUrl("https://cdn.jsdelivr.net/gh/other/repo@main/a.apk"))
    }

    @Test
    fun manifestParserDropsDoubaoFeishuAndUnknownHosts() {
        val body = """
            {
              "version": "0.4.4",
              "apk_url": "https://aka.doubaocdn.com/s/YtfttRsGIk",
              "apk_mirrors": [
                "https://my.feishu.cn/file/PRmSbjkV3o9FExxlSRkco3vK6df",
                "$proxyApk",
                "$ghproxyApk",
                "https://ghfast.top/$releaseApk"
              ],
              "source_zip_url": "https://my.feishu.cn/file/LQmibUvHMoLKRLxOSEkc0hLT6dc",
              "page_url": "https://github.com/daiyurong666/Momo/releases/tag/android-v0.4.3",
              "apk_sha256": "$sha",
              "apk_size": 13040833
            }
        """.trimIndent()
        val manifest = UpdateManifestParser.parse(body)
        assertEquals("", manifest.apkUrl)
        assertEquals(listOf(proxyApk, ghproxyApk), manifest.apkMirrors)
        assertEquals("https://github.com/daiyurong666/Momo/releases/tag/android-v0.4.3", manifest.pageUrl)
    }

    @Test
    fun builtInMirrorsUseOnlyReachableGithubProxies() {
        val mirrors = UpdateManifestParser.builtInMirrorsFor(releaseApk)
        assertEquals(listOf(proxyApk, ghproxyApk), mirrors)
        assertFalse(mirrors.any { it.contains("ghfast.top") })
        val rawMirrors = UpdateManifestParser.builtInMirrorsFor(
            "https://raw.githubusercontent.com/daiyurong666/Momo/main/UiUiShellUpdate.json"
        )
        assertTrue(
            rawMirrors.contains(
                "https://cdn.jsdelivr.net/gh/daiyurong666/Momo@main/UiUiShellUpdate.json"
            )
        )
    }

    @Test
    fun apkCandidatesIgnoreDoubaoAndFeishuEvenIfManifestCarriesThem() {
        val candidates = UpdateManifestParser.apkCandidateUrls(
            "https://aka.doubaocdn.com/s/YtfttRsGIk",
            listOf(
                "https://my.feishu.cn/file/PRmSbjkV3o9FExxlSRkco3vK6df",
                releaseApk,
            ),
        )
        assertEquals(
            listOf(releaseApk, proxyApk, ghproxyApk),
            candidates,
        )
        assertFalse(candidates.any { it.contains("doubaocdn") || it.contains("feishu.cn") })
    }
}