package com.hzs.mo.domain.model

import com.hzs.mo.domain.performance.RefreshRatePolicy
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * 第五十六轮静态契约单测：
 *  - REDMI K Pad 2 165Hz：刷新率上限提升到 165Hz、同分辨率 165Hz 模式升档与 165 降档阶梯；
 *  - 首次文件管理权限授权返回卡死：不再随 STARTED 重放全部页面状态收集器，回前台恢复渲染延后到下一帧，
 *    同尺寸 Surface 只 requestRedraw 不重复 resizeSurface 重建交换链，刷新率计划按签名去重；
 *  - 首次授权弹窗：Redmi/Xiaomi HyperOS/MIUI 优先走本机系统权限弹窗（requestPermissions），
 *    不直接跳 AOSP 全屏「所有文件访问权限」设置页。
 */
class PerformanceRound56Test {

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
    fun redmiKPad2_165HzPolicyAndSameResolutionModeSelection() {
        assertEquals(165f, RefreshRatePolicy.MAX_TARGET_HZ, 0.001f)
        val modes = floatArrayOf(60f, 90f, 120f, 144f, 165f)
        assertEquals(165f, RefreshRatePolicy.selectTarget(modes, 120f), 0.001f)
        assertEquals(165f, RefreshRatePolicy.selectTarget(modes, 165f), 0.001f)
        assertEquals(60f, RefreshRatePolicy.selectTarget(modes, 60f), 0.001f)
        val main = read("UiUiShell/app/src/main/java/com/hzs/mo/MainActivity.kt")
        for (needle in listOf(
            "sameResolutionModes",
            "RefreshRatePolicy.selectTarget(modeRates, currentHz)",
            "RefreshRatePolicy.fallbackLadder(modeRates, target)",
            "appliedRefreshPlanKey",
            "preferredDisplayModeId = 0",
        )) {
            assertTrue("MainActivity 缺少 165Hz 适配片段: $needle", main.contains(needle))
        }
    }

    @Test
    fun permissionReturnNoLongerReplaysAllStateCollectorsOrRepeatedlyResizesSurface() {
        val main = read("UiUiShell/app/src/main/java/com/hzs/mo/MainActivity.kt")
        assertFalse("MainActivity 不应再使用 repeatOnLifecycle(STARTED) 重放收集器", main.contains("repeatOnLifecycle"))
        assertTrue(main.contains("window.decorView.post(resumeRendering)"))
        assertTrue(main.contains("回到前台：applyHz="))
        assertTrue(main.contains("MomStorage.refreshAsync(this)"))
        assertFalse(main.contains("val modeRates = modes.map { it.refreshRate }.toFloatArray()"))

        val hostView = read("UiUi/Platform/Android/java/me/ktiays/uiui/UiUiHostView.java")
        assertTrue(hostView.contains("redrawOrResizeIfNeeded"))
        assertTrue(hostView.contains("delegate.onRequestRedraw(nativeHandle)"))
        assertTrue(hostView.contains("lastAttachedWidth"))
        val nativeHost = read("UiUi/Platform/Android/UiUiAndroidHost.cpp")
        assertTrue(nativeHost.contains("void AndroidHost::requestRedraw()"))
        assertTrue(nativeHost.contains("state.renderer->setNeedsRedraw();\n    state.frameScheduled = false;\n    state.wake();"))
        val jni = read("UiUiShell/app/src/main/cpp/UiUiShell.cpp")
        assertTrue(jni.contains("Java_com_hzs_mo_ui_host_UiUiNative_requestRedraw"))
        val hostKt = read("UiUiShell/app/src/main/java/com/hzs/mo/ui/host/UiUiShellHost.kt")
        assertTrue(hostKt.contains("override fun onRequestRedraw(nativeHandle: Long)"))
    }

    @Test
    fun firstLaunchUsesAndroidDefaultSystemPermissionFlow() {
        val startup = read("UiUiShell/app/src/main/java/com/hzs/mo/data/MomStartupPermissions.kt")
        assertFalse(startup.contains("MomVendorPermission"))
        val storage = read("UiUiShell/app/src/main/java/com/hzs/mo/data/MomStorage.kt")
        for (needle in listOf(
            "Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION",
            "launchAllFilesAccessSettings",
            "requestStartupPermissions",
        )) {
            assertTrue("MomStorage 缺少 Android 默认权限流程片段: $needle", storage.contains(needle))
        }
        for (forbidden in listOf("prefersVendorPermissionPopup", "launchMiuiPermissionEditor", "VENDOR_POPUP_IMMEDIATE_RETURN_MS")) {
            assertFalse("MomStorage 仍含厂商弹窗分支: $forbidden", storage.contains(forbidden))
        }
        val main = read("UiUiShell/app/src/main/java/com/hzs/mo/MainActivity.kt")
        assertTrue(main.contains("MomStorage.requestStartupPermissions(this)"))
        assertFalse(main.contains("showStoragePermissionPrompt("))
        assertFalse(main.contains("StoragePermissionPromptCopy"))
    }

    @Test
    fun round56DocsAndGatesRecorded() {
        val freeze = read("UiUiShell/docs/FREEZE_ROUND56.md")
        for (needle in listOf("第五十六轮", "BH69", "165Hz", "REDMI K Pad 2", "HyperOS", "真机未验收")) {
            assertTrue("FREEZE_ROUND56.md 缺少 $needle", freeze.contains(needle))
        }
        val gates = read("UiUiShell/docs/GATES.md")
        assertTrue(gates.contains("BH69"))
    }
}