package com.hzs.mo.domain.model

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * 第五十四轮静态契约单测（ADAPT 自适应降频后空闲停帧卡死 + Vulkan 动画内容不绘制）：
 *  - AndroidHost 自适应跳帧早退分支只在确实继续下一帧时把 frameScheduled 置 true；
 *    返回 false 时必须复位为 false 并暂停帧时钟，保证后续 wake() 能重新调度 Choreographer；
 *  - UiUiShell/uiui-overlay 与 UiUi 两份 AndroidHost 必须逐字节一致；
 *  - UiUiHostView.doFrame 只在 native 返回 keepRunning 时续挂帧回调；
 *  - Vulkan 内容栅格器在注册工厂之后把 ImageContent 子类交给内置 ImageContent 栅格器，
 *    使 InterpolatedImageContent 不再落入 UnsupportedContent 不绘制。
 */
class PerformanceRound54Test {

    private fun rootFile(relative: String): File {
        val candidates = listOf("../../$relative", "../$relative", relative)
        for (candidate in candidates) {
            val file = File(candidate)
            if (file.exists()) return file
        }
        return File(candidates.last())
    }

    private fun androidHostOverlay(): String =
        rootFile("UiUiShell/uiui-overlay/Platform/Android/UiUiAndroidHost.cpp").readText()

    private fun androidHostCore(): String =
        rootFile("UiUi/Platform/Android/UiUiAndroidHost.cpp").readText()

    private fun hostView(): String =
        rootFile("UiUi/Platform/Android/java/me/ktiays/uiui/UiUiHostView.java").readText()

    private fun contentRegistry(): String =
        rootFile("UiUi/External/IPR/Source/Platform/Vulkan/Contents/ContentRegistry.cpp").readText()

    @Test
    fun adaptivePacingIdleExitReleasesFrameScheduled() {
        val overlay = androidHostOverlay()
        val core = androidHostCore()
        assertEquals("UiUiShell/uiui-overlay 与 UiUi 的 AndroidHost 必须保持一致", core, overlay)
        for (source in listOf(overlay)) {
            assertTrue(source.contains("state.frameScheduled = false;\n    if (!state.device || !state.renderer || !state.output)"))
            assertTrue(
                source.contains(
                    "const bool more = state.renderer->needsRedraw() || state.renderer->hasPendingWork() ||\n" +
                        "                state.windowScene->hasPendingUpdates();\n" +
                        "            state.continuousFrame = more;"
                )
            )
            assertTrue(source.contains("if (more) {\n                state.frameScheduled = true;\n            } else {\n                state.frameScheduled = false;\n                state.frameClock.markPaused();\n            }\n            return more;"))
            assertFalse(source.contains("state.frameScheduled = true;\n            return more;"))
            assertTrue(source.contains("if (!frameScheduled && wakeCallback) {\n            frameScheduled = true;\n            wakeCallback();"))
        }
    }

    @Test
    fun hostViewStopsAndResumesFrameCallbackWithNativeContract() {
        val java = hostView()
        assertTrue(java.contains("public void doFrame(long frameTimeNanos) {"))
        assertTrue(java.contains("frameCallbackPosted = false;\n        if (nativeHandle == 0) {"))
        assertTrue(java.contains("final boolean keepRunning = delegate.onTick(nativeHandle, frameTimeNanos * 1e-9);"))
        assertTrue(java.contains("if (keepRunning && !frameCallbackPosted) {"))
        assertTrue(java.contains("public void scheduleFrame() {\n        if (!frameCallbackPosted && nativeHandle != 0) {"))
    }

    @Test
    fun vulkanRasterizerAcceptsImageContentSubclassesAfterRegisteredFactories() {
        val registry = contentRegistry()
        val registeredLoop = registry.indexOf("for (const ContentRasterizerFactory &factory : factories)")
        val subclassFallback = registry.indexOf("if (dynamic_cast<ipr::ImageContent *>(content.get()) != nullptr)")
        val unsupported = registry.indexOf("return std::make_shared<UnsupportedContent>(*content);")
        assertTrue(registeredLoop in 0 until subclassFallback)
        assertTrue(subclassFallback in 0 until unsupported)
        assertTrue(registry.contains("return createBuiltInRasterizer<ipr::ImageContent, ImageContent>(content);"))
        assertTrue(registry.contains("matchesExactContent<ipr::ImageContent>,"))
        assertTrue(registry.contains("InterpolatedImageContent"))
    }
}
