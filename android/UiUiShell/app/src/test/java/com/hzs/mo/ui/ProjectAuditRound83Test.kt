package com.hzs.mo.ui

import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** 第八十三轮源码装配契约；行为验证由对应 JVM / 原生用例承担。 */
class ProjectAuditRound83Test {
    private fun projectRoot(): File {
        for (candidate in listOf("../..", "..", ".")) {
            val dir = File(candidate)
            if (File(dir, "UiUiShell").exists() || File(dir, "UiUi").exists()) return dir
        }
        return File(".")
    }

    private fun rootFile(relative: String): File = File(projectRoot(), "UiUiShell/$relative")

    @Test
    fun flashPersistsSeenIdsAndUsesBoundedConcurrentOffMainFiltering() {
        val engine = rootFile("app/src/main/java/com/hzs/mo/domain/flash/FlashFeedEngine.kt").readText()
        val repository = rootFile("app/src/main/java/com/hzs/mo/data/FlashRepositoryImpl.kt").readText()
        for (needle in listOf("PeachFlashSeenIDs", "loadSeenIds", "saveSeenIds", "3_500")) {
            assertTrue("FlashRepositoryImpl 缺少 $needle", repository.contains(needle) || engine.contains(needle))
        }
        for (needle in listOf("Dispatchers.IO", "METADATA_BATCH_SIZE = 20", "pageQueue", "cloudBatchSize = 24")) {
            assertTrue("FlashFeedEngine 缺少 $needle", engine.contains(needle))
        }
    }

    @Test
    fun imageDecoderBoundsCompletedPixelOwnershipAndTrimsOnMemoryPressure() {
        val decoder = rootFile("app/src/main/cpp/AsyncImageDecoder.cpp").readText()
        val header = rootFile("app/src/main/cpp/AsyncImageDecoder.h").readText()
        val jni = rootFile("app/src/main/cpp/UiUiShell.cpp").readText()
        for (needle in listOf("bool succeeded", "trimMemory", "cacheBytes_", "static AsyncImageDecoder &shared")) {
            assertTrue("图片解码器缺少 $needle", decoder.contains(needle) || header.contains(needle))
        }
        assertTrue("完成历史仍持有像素强引用", decoder.contains("done.image.reset()"))
        assertTrue("系统内存回收未接入封面 LRU", jni.contains("AsyncImageDecoder::shared().trimMemory()"))
        val pages = rootFile("app/src/main/cpp/DiscoverSubscriptionPages.cpp").readText()
        assertTrue("内存回收后的成功记录必须重新入队而非误判失败",
            pages.split("entry.succeeded && !entry.image").size - 1 >= 2)
    }

    @Test
    fun nativeInteractionMatchesModuleFeedbackAndUsesConsistentZoomCoordinates() {
        val press = rootFile("app/src/main/cpp/momui/PressFeedbackTapGestureRecognizer.h").readText()
        for (needle in listOf("ImpactFeedbackGenerator::create", "pressedScale_", "setPressed(view(), true, pressedScale_, pressedAlpha_)")) {
            assertTrue("公共按压反馈缺少 $needle", press.contains(needle))
        }
        val pages = rootFile("app/src/main/cpp/DiscoverSubscriptionPages.cpp").readText()
        assertTrue("JAV/黄果未使用 iOS 0.93 缩放", pages.contains("strongFeedback ? 0.93 : 0.96"))
        assertEqualsForTwo("左缘返回必须同时接入发现和订阅", pages, "InteractiveEdgeBackController::attach(page")
        assertEqualsForTwo("zoom 锚点必须统一记录到父视图坐标", pages, "pageRectOfViewInContainer(source, container, rect)")
        val host = rootFile("app/src/main/java/com/hzs/mo/ui/host/UiUiShellHost.kt").readText()
        assertTrue("系统减弱动态效果未桥接 native", host.contains("ANIMATOR_DURATION_SCALE") && host.contains("setReduceMotion"))
    }

    private fun assertEqualsForTwo(message: String, text: String, needle: String) {
        assertTrue(message, text.split(needle).size - 1 == 2)
    }

    @Test
    fun javQualityAndStreamFilteringHaveRealAndroidImplementations() {
        val stream = rootFile("app/src/main/java/com/hzs/mo/data/discover/JavStreamFilter.kt")
        val quality = rootFile("app/src/main/java/com/hzs/mo/data/discover/JavQualityProbe.kt")
        assertTrue("缺少 iOS JavStreamFilter 对应实现", stream.isFile)
        assertTrue("缺少 iOS JavQualityProbe 对应实现", quality.isFile)
        if (stream.isFile && quality.isFile) {
            assertTrue(stream.readText().contains("preroll_card"))
            assertTrue(quality.readText().contains("resolutionFromMedia"))
            assertTrue(quality.readText().contains("h264SPSDimensions"))
        }
    }

    @Test
    fun round83DocsGateAndDeviceBoundaryAreRegistered() {
        val doc = rootFile("docs/ROUND83_IOS_PARITY_PERFORMANCE.md")
        assertTrue("缺少第八十三轮审查文档", doc.isFile)
        if (doc.isFile) {
            val text = doc.readText()
            for (needle in listOf("第八十三轮", "BH99", "真机未验收", "模拟器未验收", "完全等价")) {
                assertTrue("第八十三轮文档缺少 $needle", text.contains(needle))
            }
        }
        for (path in listOf("docs/GATES.md", "docs/BUILD_REPORT.md", "AGENTS.md")) {
            assertTrue("$path 未登记 BH99", rootFile(path).readText().contains("BH99"))
        }
        val gates = rootFile("tools/gates/run_gates.py").readText()
        assertTrue("缺少 BH99 行为门禁", gates.contains("(\"BH99\", \"round83_ios_parity_performance\", gate_round83)"))
    }
}
