package com.hzs.mo.domain.model

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * 第五十五轮静态契约单测（玻璃材质只使用 UiUi 官方 GlassEffect，停用 LiquidDroid 衍生参数）：
 *  - GlassEffectStyle 仅保留官方 Regular/Clear，无 Liquid 扩展；
 *  - 材质配方/IPR shader 不再含 Liquid 变体、liquidGlass 标记与 GlassPerformancePolicy；
 *  - App 层全部玻璃入口使用 GlassEffectStyle::Regular，无 makeLiquidGlassCard/setGlassEffectStyle/JNI 开关；
 *  - 本轮文档记录上游核对结果与真机未验收边界。
 */
class PerformanceRound55Test {

    private fun rootFile(relative: String): File {
        val candidates = listOf("../../$relative", "../$relative", relative)
        for (candidate in candidates) {
            val file = File(candidate)
            if (file.exists()) return file
        }
        return File(candidates.last())
    }

    private fun read(relative: String): String = rootFile(relative).readText()

    @Test
    fun uiUiGlassApiAndPipelineUseOfficialVariantsOnly() {
        val effect = read("UiUi/include/UiUi/VisualEffects/GlassEffect.h")
        assertTrue(effect.contains("enum class GlassEffectStyle : int { Regular = 0, Clear = 1 };"))
        assertFalse(effect.contains("Liquid"))

        val providerH = read("UiUi/Source/Glass/GlassMaterialProvider/GlassMaterialProvider.h")
        val providerCpp = read("UiUi/Source/Glass/GlassMaterialProvider/GlassMaterialProvider.cpp")
        assertTrue(providerH.contains("enum class GlassVariant { Regular, Clear, Control, Slider };"))
        for (token in listOf("GlassVariant::Liquid", "resolveLiquid", "liquidGlass", "continuousCorners")) {
            assertFalse("GlassMaterialProvider.h 仍含 $token", providerH.contains(token))
            assertFalse("GlassMaterialProvider.cpp 仍含 $token", providerCpp.contains(token))
        }

        val frag = read("UiUi/External/IPR/Source/Platform/Vulkan/Shaders/Glass.frag")
        for (token in listOf("kGlassFlagLiquid", "evaluateLiquidEdgeBand", "hasLiquid", "liquidGain")) {
            assertFalse("Glass.frag 仍含 $token", frag.contains(token))
        }
        val inputs = read("UiUi/External/IPR/Source/Core/Scene/GlassBackgroundInputs.h")
        assertFalse(inputs.contains("liquidGlass"))
        assertFalse(rootFile("UiUi/Source/Glass/GlassPerformancePolicy").exists())
    }

    @Test
    fun appGlassSurfacesUseUiUiRegularAndNoLiquidSwitch() {
        val discover = read("UiUiShell/app/src/main/cpp/DiscoverSubscriptionPages.cpp")
        assertTrue(discover.contains("uiui::GlassEffectStyle style = uiui::GlassEffectStyle::Regular"))
        assertTrue(discover.contains("effect->setInteractive(interactive)"))
        assertFalse(discover.contains("makeLiquidGlassCard"))
        assertFalse(discover.contains("GlassEffectStyle::Liquid"))

        val flash = read("UiUiShell/app/src/main/cpp/FlashPageView.cpp")
        assertTrue(flash.contains("makeGlassSurface"))
        assertFalse(flash.contains("GlassEffectStyle::Liquid"))

        val prompt = read("UiUiShell/app/src/main/cpp/StoragePermissionPromptView.cpp")
        assertTrue(prompt.contains("makeGlassSurface"))
        assertFalse(prompt.contains("makeLiquidSurface"))
        assertFalse(prompt.contains("GlassEffectStyle::Liquid"))

        val root = read("UiUiShell/app/src/main/cpp/ShellRootViewController.cpp")
        assertFalse(root.contains("setGlassEffectStyle"))
        val settings = read("UiUiShell/app/src/main/cpp/SettingsPageView.cpp")
        assertFalse(settings.contains("setGlassEffectStyle"))
        val java = read("UiUiShell/app/src/main/java/com/hzs/mo/ui/host/UiUiNative.java")
        assertFalse(java.contains("setGlassLiquidEnabled"))
        assertFalse(java.contains("glassPerfSnapshot"))
        val host = read("UiUiShell/app/src/main/java/com/hzs/mo/ui/host/UiUiShellHost.kt")
        assertFalse(host.contains("liquid_material_enabled"))
        val shell = read("UiUiShell/app/src/main/cpp/UiUiShell.cpp")
        assertFalse(shell.contains("GlassPerformancePolicy"))
        assertFalse(shell.contains("beginFrame("))
    }

    @Test
    fun glassMaterialAndFreezeDocsRecordRound55ScopeAndBoundary() {
        val glassDoc = read("UiUiShell/docs/GLASS_MATERIAL.md")
        for (needle in listOf("不引入 LiquidDroid 运行时", "UiUi 官方", "真机未验收", "上游检查", "02fb4205", "76ece46c")) {
            assertTrue("GLASS_MATERIAL.md 缺少 $needle", glassDoc.contains(needle))
        }
        val freeze = read("UiUiShell/docs/FREEZE_ROUND55.md")
        for (needle in listOf("第五十五轮", "BH68", "真机未验收", "LiquidDroid")) {
            assertTrue("FREEZE_ROUND55.md 缺少 $needle", freeze.contains(needle))
        }
        val overlayFlex = read("UiUiShell/uiui-overlay/Source/Interactions/FlexInteraction/FlexInteraction.cpp")
        val coreFlex = read("UiUi/Source/Interactions/FlexInteraction/FlexInteraction.cpp")
        assertEquals("uiui-overlay 与 UiUi 的 FlexInteraction 必须一致", coreFlex, overlayFlex)
        val overlayHeader = read("UiUiShell/uiui-overlay/include/UiUi/Interactions/FlexInteraction/FlexInteraction.h")
        val coreHeader = read("UiUi/include/UiUi/Interactions/FlexInteraction/FlexInteraction.h")
        assertEquals("uiui-overlay 与 UiUi 的 FlexInteraction.h 必须一致", coreHeader, overlayHeader)
    }
}