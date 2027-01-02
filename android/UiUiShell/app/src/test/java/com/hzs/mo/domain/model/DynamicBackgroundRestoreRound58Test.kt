package com.hzs.mo.domain.model

import com.hzs.mo.ui.settings.SettingsReducer
import com.hzs.mo.ui.settings.SettingsUiState
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * 第五十八轮契约：恢复 iOS 同款动态背景（流动渐变 / 虹彩流光 / 北极光）。
 *  - 原生侧 MOMDynamicBackground 基于 UiUi/IPR GradientLayer + UpdateLink 30fps 绘制，挂在根画布最底层；
 *  - 业务页根背景透明以透出动态背景；
 *  - 设置侧 dynamicBackground 默认 true、dynamicBackgroundStyle 默认 flowingGradient，支持三风格与旧值兜底；
 *  - 权限恢复 Android 默认系统流程，不再走 UiUi 预授权弹窗或厂商弹窗。
 */
class DynamicBackgroundRestoreRound58Test {
    private fun appFile(relativeToApp: String): File {
        val candidates = listOf(File("UiUiShell/app/$relativeToApp"), File("app/$relativeToApp"), File(relativeToApp))
        return candidates.firstOrNull { it.exists() } ?: candidates.first()
    }

    @Test
    fun nativeDynamicBackgroundExistsAndIsWiredIntoRoot() {
        val header = appFile("src/main/cpp/MOMDynamicBackground.h")
        val impl = appFile("src/main/cpp/MOMDynamicBackground.cpp")
        assertTrue(header.exists())
        assertTrue(impl.exists())
        val h = header.readText()
        val cpp = impl.readText()
        for (token in listOf("class MOMDynamicBackground", "setEnabled", "setStyle", "setAnimating", "ipr::GradientLayer", "UpdateLink")) {
            assertTrue("动态背景头文件缺少 $token", h.contains(token))
        }
        for (token in listOf("ipr::GradientType::Radial", "ipr::GradientType::Axial", "angularSpeed = 0.5", "0.80", "0.68", "0.55", "pickColor")) {
            assertTrue("动态背景实现缺少 $token", cpp.contains(token))
        }
        val cmake = appFile("src/main/cpp/CMakeLists.txt").readText()
        assertTrue(cmake.contains("MOMDynamicBackground.cpp"))
        val rootH = appFile("src/main/cpp/ShellRootViewController.h").readText()
        val rootCpp = appFile("src/main/cpp/ShellRootViewController.cpp").readText()
        for (token in listOf("class MOMDynamicBackground;", "dynamicBackground_", "setDynamicBackground")) {
            assertTrue("ShellRootViewController.h 缺少 $token", rootH.contains(token))
        }
        for (token in listOf("make_shared<MOMDynamicBackground>", "addSubview(dynamicBackground_)", "dynamicBackground_->setStyle", "dynamicBackground_->setEnabled")) {
            assertTrue("ShellRootViewController.cpp 缺少 $token", rootCpp.contains(token))
        }
    }

    @Test
    fun pagesUseTransparentBackgroundsToRevealDynamicBackground() {
        val discover = appFile("src/main/cpp/DiscoverSubscriptionPages.cpp").readText()
        assertEquals(2, Regex("owner->setBackgroundColor\\(Color::clear\\(\\)\\)").findAll(discover).count())
        val settings = appFile("src/main/cpp/SettingsPageView.cpp").readText()
        assertTrue(settings.contains("owner->setBackgroundColor(Color::clear())"))
        assertTrue(settings.contains("dynamicBackground"))
        assertTrue(settings.contains("dynamicBackgroundStyle"))
        assertTrue(settings.contains("flowingGradient"))
        assertTrue(settings.contains("iridescence"))
        assertTrue(settings.contains("northernLights"))
        val flash = appFile("src/main/cpp/FlashPageView.cpp").readText()
        assertTrue(flash.contains("owner->setBackgroundColor(uiui::Color::clear())"))
    }

    @Test
    fun settingsPersistAndReducerSupportsThreeStyles() {
        val base = SettingsPersisted()
        assertTrue(base.dynamicBackground)
        assertEquals("flowingGradient", base.dynamicBackgroundStyle)
        val off = SettingsReducer.reduce(base, "set|dynamicBackground|0")
        assertNotNull(off)
        assertFalse(off!!.dynamicBackground)
        assertEquals("iridescence", SettingsReducer.reduce(base, "set|dynamicBackgroundStyle|iridescence")?.dynamicBackgroundStyle)
        assertEquals("northernLights", SettingsReducer.reduce(base, "set|dynamicBackgroundStyle|northernLights")?.dynamicBackgroundStyle)
        assertEquals("flowingGradient", SettingsReducer.reduce(base, "set|dynamicBackgroundStyle|bogus")?.dynamicBackgroundStyle)
        val encoded = SettingsPersisted(dynamicBackground = false, dynamicBackgroundStyle = "northernLights").encode()
        assertTrue(encoded.contains("dynamicBackground=0"))
        assertTrue(encoded.contains("dynamicBackgroundStyle=northernLights"))
        val decoded = SettingsPersisted.decode(encoded)
        assertFalse(decoded.dynamicBackground)
        assertEquals("northernLights", decoded.dynamicBackgroundStyle)
        val payload = SettingsUiState(persisted = SettingsPersisted(dynamicBackground = false, dynamicBackgroundStyle = "northernLights")).toNativePayload()
        assertTrue(payload.contains("dynamicBackground=0"))
        assertTrue(payload.contains("dynamicBackgroundStyle=northernLights"))
    }

    @Test
    fun shellBridgeForwardsStyleAndEnabledToNative() {
        val jni = appFile("src/main/cpp/UiUiShell.cpp").readText()
        val native = appFile("src/main/java/com/hzs/mo/ui/host/UiUiNative.java").readText()
        val host = appFile("src/main/java/com/hzs/mo/ui/host/UiUiShellHost.kt").readText()
        val main = appFile("src/main/java/com/hzs/mo/MainActivity.kt").readText()
        for (token in listOf("Java_com_hzs_mo_ui_host_UiUiNative_setDynamicBackground", "setDynamicBackground")) {
            assertTrue("UiUiShell.cpp 缺少 $token", jni.contains(token))
        }
        assertTrue(native.contains("public static native void setDynamicBackground(long handle, boolean enabled, String style);"))
        assertTrue(host.contains("UiUiNative.setDynamicBackground"))
        assertTrue(main.contains("shellHost.setDynamicBackground"))
        assertTrue(main.contains("MomStorage.requestStartupPermissions(this)"))
        assertFalse(main.contains("showStoragePermissionPrompt"))
    }
}
