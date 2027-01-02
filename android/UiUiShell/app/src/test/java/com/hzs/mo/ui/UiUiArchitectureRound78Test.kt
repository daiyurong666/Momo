package com.hzs.mo.ui

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * 第七十八轮静态契约单测（2027-01-02 设置页花屏 / 检查更新闪退 / 组件演示入口 / Cloud 快闪):
 *  - 分段标题在构造期永久禁用材质适配，从源头断开 SegmentContentCapture 渲染依赖环；
 *  - 检查更新弹窗只创建一块玻璃面板，状态变化仅刷新普通子视图，弹窗打开时不叠加 Toast 玻璃层；
 *  - 设置「更新与诊断」不再包含组件演示入口；
 *  - 快闪在 Cloud 开启时优先 `/api/flash/random`，带熔断与本机直连回退，与本机版 MOM-Cloud 0.12.4 字段对齐；
 *  - 文档与 BH94 门禁登记齐全，真机验收项按惯例显式标注未验收。
 */
class UiUiArchitectureRound78Test {

    private fun projectRoot(): File {
        val candidates = listOf("../..", "..", ".")
        for (candidate in candidates) {
            val dir = File(candidate)
            if (File(dir, "UiUiShell").exists() || File(dir, "UiUi").exists()) return dir
        }
        return File(candidates.last())
    }

    private fun rootFile(relative: String): File = File(projectRoot(), "UiUiShell/$relative")
    private fun projectFile(relative: String): File = File(projectRoot(), relative)
    private fun cpp(name: String): String = rootFile("app/src/main/cpp/$name").readText()

    private fun assertContains(scope: String, needle: String, text: String) {
        assertTrue("$scope 缺少：$needle", text.contains(needle))
    }

    @Test
    fun segmentedLabelPermanentlyDisablesMaterialAdaptation() {
        val relative = "Source/Views/SegmentedControl/Internal/SegmentLabel"
        val header = projectFile("UiUi/$relative.h").readText()
        val source = projectFile("UiUi/$relative.cpp").readText()
        val mirrorHeader = rootFile("uiui-overlay/$relative.h").readText()
        val mirrorSource = rootFile("uiui-overlay/$relative.cpp").readText()
        assertEquals("SegmentLabel.h 的 overlay 镜像必须与 vendored UiUi 逐字节一致", header, mirrorHeader)
        assertEquals("SegmentLabel.cpp 的 overlay 镜像必须与 vendored UiUi 逐字节一致", source, mirrorSource)
        for (needle in listOf("SegmentLabel();", "SegmentContentCapture")) {
            assertContains("SegmentLabel.h", needle, header)
        }
        for (needle in listOf(
            "SegmentLabel::SegmentLabel()",
            "setShouldAdaptToMaterials(false);",
            "setContentEffects({});",
            "resolveMaterialColor()",
        )) {
            assertContains("SegmentLabel.cpp", needle, source)
        }
    }

    @Test
    fun updateDialogReusesSingleGlassPanelAcrossStateChanges() {
        val settings = cpp("SettingsPageView.cpp")
        for (needle in listOf(
            "if (!updateDialogPanel) {",
            "updateDialogPanel = makeGlassSurface(28.0, false);",
            "const auto children = content->subviews();",
            "child->removeFromSuperview();",
            "iconCircle->setBackgroundColor(Color::secondarySystemFill());",
            "if (!updateDialogOpen) showToast(toast);",
            "不再每次检查/下载进度都 remove + 重建 VisualEffectView",
        )) {
            assertContains("SettingsPageView.cpp", needle, settings)
        }
        assertFalse("更新弹窗不得再嵌套玻璃图标圆底", settings.contains("iconCircle = makeGlassSurface"))
        assertEquals(
            "updateDialogPanel 只能在一处（关闭弹窗）移出视图树，重建弹窗时必须复用同一块玻璃面板",
            1,
            Regex("updateDialogPanel->removeFromSuperview\\(\\)").findAll(settings).count(),
        )
    }

    @Test
    fun componentShowcaseEntryRemovedFromUpdateAndDiagnostics() {
        val settings = cpp("SettingsPageView.cpp")
        assertFalse("设置页不应再包含组件演示行", settings.contains("组件演示"))
        assertFalse("设置页不应再发出 componentShowcase 事件", settings.contains("componentShowcase"))
        for (needle in listOf("\"检查更新\"", "\"诊断日志\"", "\"导出诊断日志\"")) {
            assertContains("SettingsPageView.cpp", needle, settings)
        }
    }

    @Test
    fun flashUsesCloudRandomWithCircuitBreakerAndLocalFallback() {
        val client = rootFile("app/src/main/java/com/hzs/mo/data/cloud/MOMCloudClient.kt").readText()
        for (needle in listOf(
            "fun flashRandom(",
            "\"/api/flash/random?",
            "limit: Int = 24",
            "client=",
        )) {
            assertContains("MOMCloudClient.kt", needle, client)
        }
        val repository = rootFile("app/src/main/java/com/hzs/mo/data/FlashRepositoryImpl.kt").readText()
        for (needle in listOf(
            "private val cloudClient by lazy { MOMCloudClient(context) }",
            "override fun cloudRandomEnabled()",
            "override suspend fun fetchCloudRandom(limit: Int)",
            "cloudCircuitShouldSkip()",
            "recordCloudFailure(CLOUD_SOURCE_BLOCKED_COOLDOWN_MS, threshold = 1)",
            "recordCloudFailure(CLOUD_FAILURE_COOLDOWN_MS, threshold = 2)",
            "root.optBoolean(\"source_blocked\", false)",
            "CLOUD_SOURCE_BLOCKED_COOLDOWN_MS = 120_000L",
            "CLOUD_FAILURE_COOLDOWN_MS = 90_000L",
            "obj.optString(\"video_url\")",
            "obj.optString(\"url_code\")",
            "obj.optString(\"thumb_url\")",
            "obj.optString(\"anime_title\")",
        )) {
            assertContains("FlashRepositoryImpl.kt", needle, repository)
        }
        val engine = rootFile("app/src/main/java/com/hzs/mo/domain/flash/FlashFeedEngine.kt").readText()
        for (needle in listOf("CLOUD_BATCH_SIZE", "cloudFallback = true", "takeFreshFromRandomPages", "METADATA_BATCH_SIZE = 20")) {
            assertContains("FlashFeedEngine.kt", needle, engine)
        }
    }

    @Test
    fun docsAndGatesRegisterRound78WithDeviceBoundary() {
        val doc = rootFile("docs/ROUND78_SETTINGS_HANG_FLASH_CRASH_CLOUD_FLASH.md")
        assertTrue("缺少 Round78 文档", doc.exists())
        val text = doc.readText()
        for (needle in listOf(
            "第七十八轮", "SegmentContentCapture", "SegmentLabel", "依赖环",
            "检查更新", "闪退", "组件演示", "MOM-Cloud", "source_blocked",
            "/api/flash/random", "本机直连", "BH94", "真机未验收", "无真机",
        )) {
            assertContains("ROUND78 doc", needle, text)
        }
        assertContains("GATES.md", "BH94", rootFile("docs/GATES.md").readText())
        assertContains("BUILD_REPORT.md", "第七十八轮", rootFile("docs/BUILD_REPORT.md").readText())
        assertContains("AGENTS.md", "BH94", rootFile("AGENTS.md").readText())
    }
}
