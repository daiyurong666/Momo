package com.hzs.mo.ui

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * 第七十二轮静态契约单测：
 *  - TextInputView 通过 AndroidTextInputBridge 接入 Android IME / JNI，并在订阅导入弹层实际使用；
 *  - 设置页轻提示与快捷菜单改用 ToastCenter / PopoverPresentationController；
 *  - GlassPerfMonitor 接入 AndroidHost 真实 FrameMetrics 与窗口树玻璃计数；
 *  - uiui-overlay 与 vendored UiUi 的本轮文件逐字节一致，文档如实披露真机未验收。
 */
class UiUiArchitectureRound72Test {

    private fun projectRoot(): File {
        val candidates = listOf("../..", "..", ".")
        for (candidate in candidates) {
            val dir = File(candidate)
            if (File(dir, "UiUiShell").exists() || File(dir, "UiUi").exists()) return dir
        }
        return File(candidates.last())
    }

    private fun uiui(relative: String): File = File(File(projectRoot(), "UiUi"), relative)

    private fun appCpp(name: String): File = File(projectRoot(), "UiUiShell/app/src/main/cpp/$name")

    private fun appJava(relative: String): File = File(projectRoot(), "UiUiShell/app/src/main/java/com/hzs/mo/$relative")

    private fun doc(name: String): File = File(projectRoot(), "UiUiShell/$name")

    private fun overlay(relative: String): File = File(File(projectRoot(), "UiUiShell/uiui-overlay"), relative)

    private fun assertContains(scope: String, needle: String, text: String) {
        assertTrue("$scope 缺少：$needle", text.contains(needle))
    }

    private fun assertMirrored(relative: String) {
        val source = uiui(relative)
        assertTrue("缺少 UiUi 源文件：$relative", source.exists())
        val mirrored = overlay(relative)
        assertTrue("uiui-overlay 缺少镜像：$relative", mirrored.exists())
        assertTrue("uiui-overlay 与 UiUi 不一致：$relative",
            source.readBytes().contentEquals(mirrored.readBytes()))
    }

    @Test
    fun androidTextInputBridgeAndTextInputPlatformDelegateAreComplete() {
        val bridgeH = uiui("Platform/Android/include/UiUiAndroidTextInputBridge.h").readText()
        val bridgeCpp = uiui("Platform/Android/UiUiAndroidTextInputBridge.cpp").readText()
        for (needle in listOf(
            "class AndroidTextInputBridge final", "public TextInputViewPlatformDelegate",
            "enum class AndroidTextInputEvent : int", "CommitText = 1", "SetComposingText = 2",
            "FinishComposingText = 3", "DeleteBackward = 4", "DeleteForward = 5", "Submit = 6",
            "EndEditing = 7", "SetSelection = 8", "static std::shared_ptr<AndroidTextInputBridge> shared()",
            "void attach(const std::shared_ptr<TextInputView> &input)", "void detach()", "void handleEvent(",
            "setOnShowKeyboard", "setOnHideKeyboard", "setOnSyncText", "utf16ToUtf8Index",
            "utf8ToUtf16Index", "textInputDidBeginEditing", "textInputDidEndEditing", "textInputDidChangeText"
        )) {
            assertContains("UiUiAndroidTextInputBridge.h", needle, bridgeH)
        }
        for (needle in listOf(
            "utf16Index <= 0", "byteIndex + width > limit", "PlatformDispatchScope",
            "input->setPlatformSyncSuppressed(true)", "input->insertText(text)", "input->setMarkedText(text)",
            "input->commitMarkedText()", "input->deleteBackward()", "input->deleteForward()", "input->submit()",
            "input->setSelection(start, end)", "onSyncText_", "weak_from_this()", "input_.lock()"
        )) {
            assertContains("UiUiAndroidTextInputBridge.cpp", needle, bridgeCpp)
        }
        val inputH = uiui("include/UiUi/Views/TextInput/TextInputView.h").readText()
        val inputCpp = uiui("Source/Views/TextInput/TextInputView.cpp").readText()
        for (needle in listOf(
            "class TextInputViewPlatformDelegate", "void setPlatformDelegate(", "setPlatformSyncSuppressed",
            "void deleteForward()", "void didMoveFromWindow(", "void notifyPlatformTextDidChange()",
            "std::weak_ptr<TextInputViewPlatformDelegate> platformDelegate_"
        )) {
            assertContains("TextInputView.h", needle, inputH)
        }
        for (needle in listOf(
            "textInputDidBeginEditing(*this)", "textInputDidEndEditing(*this)", "textInputDidChangeText(*this)",
            "if (!platformSyncSuppressed_)", "void TextInputView::deleteForward()", "void TextInputView::setMarkedText("
        )) {
            assertContains("TextInputView.cpp", needle, inputCpp)
        }
        assertContains("UiUi/cmake/Android.cmake",
            "Platform/Android/UiUiAndroidTextInputBridge.cpp",
            uiui("cmake/Android.cmake").readText())
        listOf(
            "Platform/Android/include/UiUiAndroidTextInputBridge.h",
            "Platform/Android/UiUiAndroidTextInputBridge.cpp",
            "Platform/Android/include/UiUiAndroidHost.h",
            "Platform/Android/UiUiAndroidHost.cpp",
            "cmake/Android.cmake",
            "include/UiUi/Views/TextInput/TextInputView.h",
            "Source/Views/TextInput/TextInputView.cpp"
        ).forEach { assertMirrored(it) }
    }

    @Test
    fun androidTextInputJniAndKotlinConnectionPlumbed() {
        val shellCpp = appCpp("UiUiShell.cpp").readText()
        for (needle in listOf(
            "#include \"UiUiAndroidTextInputBridge.h\"", "setOnShowKeyboard", "setOnHideKeyboard",
            "setOnSyncText", "onBeginTextInputFromNative", "onEndTextInputFromNative",
            "onSyncTextInputFromNative", "Java_com_hzs_mo_ui_host_UiUiNative_nativeTextInputEvent",
            "uiui::AndroidTextInputBridge::shared()->handleEvent("
        )) {
            assertContains("UiUiShell.cpp", needle, shellCpp)
        }
        val nativeJava = appJava("ui/host/UiUiNative.java").readText()
        assertContains("UiUiNative.java",
            "public static native void nativeTextInputEvent(long handle, int kind, String text, int arg0, int arg1);",
            nativeJava)
        val hostKt = appJava("ui/host/ShellHostView.kt").readText()
        for (needle in listOf(
            "class UiUiTextInputConnection", "BaseInputConnection(target, false)", "override fun commitText",
            "override fun setComposingText", "override fun finishComposingText", "override fun deleteSurroundingText",
            "override fun performEditorAction", "override fun setSelection", "nativeTextInputActive",
            "textInputEventSender(kind, text, arg0, arg1)", "onBeginTextInputFromNative",
            "onEndTextInputFromNative", "onSyncTextInputFromNative", "codePointCount(0, beforeText.length)"
        )) {
            assertContains("ShellHostView.kt", needle, hostKt)
        }
        val shellHostKt = appJava("ui/host/UiUiShellHost.kt").readText()
        for (needle in listOf("view.textInputEventSender", "UiUiNative.nativeTextInputEvent(handle, kind, text, arg0, arg1)")) {
            assertContains("UiUiShellHost.kt", needle, shellHostKt)
        }
        val mainKt = appJava("MainActivity.kt").readText()
        for (needle in listOf(
            "event.startsWith(\"importInput|\")", "event.startsWith(\"importSubmit|\")", "onImportUrlChanged",
            "submitImportUrl"
        )) {
            assertContains("MainActivity.kt", needle, mainKt)
        }
        assertFalse("MainActivity.kt 不应保留旧 importField 系统输入框分支",
            mainKt.contains("event == \"importField\""))
    }

    @Test
    fun subscriptionImportUsesTextInputViewWithoutRebuildingOverlayPerKeystroke() {
        val discoverCpp = appCpp("DiscoverSubscriptionPages.cpp").readText()
        for (needle in listOf(
            "#include \"UiUiAndroidTextInputBridge.h\"", "#include \"UiUi/Views/TextInput/TextInputView.h\"",
            "std::weak_ptr<uiui::TextInputView> importInput", "void updateImportOverlayOnly()",
            "auto input = std::make_shared<uiui::TextInputView>();", "input->setPlaceholder(\"输入订阅地址\");",
            "input->setShowsClearButton(true)", "input->setReturnKeyType(uiui::TextInputReturnKey::Go);",
            "emit(\"importInput|\" + text)", "emit(\"importSubmit|\" + text)",
            "uiui::AndroidTextInputBridge::shared()->attach(input);", "key != \"importUrl\"",
            "updateImportOverlayOnly();", "uiui::AndroidTextInputBridge::shared()->detach();"
        )) {
            assertContains("DiscoverSubscriptionPages.cpp", needle, discoverCpp)
        }
        assertFalse("订阅导入弹层不应保留旧的 importField 单击触发",
            discoverCpp.contains("emit(\"importField\")"))
        assertFalse("订阅导入弹层不应再用 Label 当作输入框",
            discoverCpp.contains("hasUrl ? importUrl : \"输入订阅地址\""))
    }

    @Test
    fun settingsUseToastCenterAndPopoverInsteadOfHandRolledOverlays() {
        val settings = appCpp("SettingsPageView.cpp").readText()
        for (needle in listOf(
            "#include \"UiUi/Controllers/Presentation/PopoverPresentationController.h\"",
            "#include \"UiUi/Controllers/Transition/TransitionTypes.h\"",
            "#include \"UiUi/Controllers/ViewController.h\"",
            "#include \"UiUi/Views/Toast/ToastCenter.h\"",
            "uiui::ToastCenter::shared().show(window, std::move(options))",
            "options.identifier = \"settings\"", "options.duration = 2.4",
            "controller->setModalPresentationStyle(uiui::PresentationStyle::Popover)",
            "controller->popoverPresentationController()", "popover->setSourceView(anchor)",
            "popover->setSourceRect({0.0, 0.0, 1.0, 1.0})",
            "popover->setPermittedArrowDirections(uiui::PopoverArrowDirection::Any)",
            "popover->setDismissOnOutsideTap(true)",
            "popover->setGlassStyle(uiui::GlassEffectStyle::Regular)",
            "menuController->dismiss("
        )) {
            assertContains("SettingsPageView.cpp", needle, settings)
        }
        for (stale in listOf(
            "menuOverlay", "menuDim", "menuPanel", "toastView", "toastLabel", "toastTimer", "rebuildMenu"
        )) {
            assertFalse("SettingsPageView.cpp 仍残留手写浮层字段：$stale", settings.contains(stale))
        }
    }

    @Test
    fun glassPerfMonitorUsesRealFrameMetricsAndWindowTreeCounts() {
        val sampler = appCpp("momui/GlassPerfSampler.h").readText()
        for (needle in listOf(
            "struct GlassTreeCounts", "isGlassEffectView", "dynamic_cast<const uiui::GlassEffect *>",
            "dynamic_cast<const uiui::GlassContainerEffect *>", "collectGlassTreeCountsForView",
            "isHidden()", "alpha() <= 0.01", "offscreenGlassSkipped", "collectGlassTreeCounts(const uiui::WindowScene &scene)"
        )) {
            // GlassTreeCounts 定义在 GlassPerfMonitor.h，由采样器包含后使用；这里检查跨文件契约。
            val haystack = if (needle == "struct GlassTreeCounts") sampler + appCpp("momui/GlassPerfMonitor.h").readText() else sampler
            assertContains("GlassPerfSampler.h", needle, haystack)
        }
        val hostH = uiui("Platform/Android/include/UiUiAndroidHost.h").readText()
        val hostCpp = uiui("Platform/Android/UiUiAndroidHost.cpp").readText()
        for (needle in listOf(
            "struct FrameMetrics;", "setFrameMetricsObserver(std::function<void(const ipr::FrameMetrics &)> callback);"
        )) {
            assertContains("UiUiAndroidHost.h", needle, hostH)
        }
        for (needle in listOf(
            "std::function<void(const ipr::FrameMetrics &)> frameMetricsObserver;",
            "state_->frameMetricsObserver = std::move(callback);",
            "if (rendered && metrics && state.frameMetricsObserver)", "state.frameMetricsObserver(*metrics);"
        )) {
            assertContains("UiUiAndroidHost.cpp", needle, hostCpp)
        }
        val shellCpp = appCpp("UiUiShell.cpp").readText()
        for (needle in listOf(
            "#include \"momui/GlassPerfSampler.h\"", "setFrameMetricsObserver",
            "momui::perf::collectGlassTreeCounts(*scene)", "GlassPerfMonitor::fromFrameMetrics(metrics)",
            "GlassPerfMonitor::applyTreeCounts(sample, session->glassPerfTreeCounts)",
            "ipr::reportDiagnostic(ipr::DiagnosticLevel::Error, \"Perf\"", "\"GLASS \"",
            "metrics.sceneHierarchyEvents > 0", "now - session->glassPerfLastTreeTime >= 0.5"
        )) {
            assertContains("UiUiShell.cpp", needle, shellCpp)
        }
        val monitor = appCpp("momui/GlassPerfMonitor.h").readText()
        for (needle in listOf(
            "applyTreeCounts", "glassLayerCount", "not collected", "never fabricated",
            "fromFrameMetrics(const ipr::FrameMetrics &metrics)"
        )) {
            assertContains("GlassPerfMonitor.h", needle, monitor)
        }
        val roundDoc = doc("docs/ROUND72_UIUI_PLATFORM_INTEGRATION.md").readText()
        for (needle in listOf(
            "第七十二轮", "TextInputView", "Android IME", "ToastCenter", "PopoverPresentationController",
            "GlassPerfSampler", "FrameMetrics", "BH87", "真机未验收", "未新增运行期演示页"
        )) {
            assertContains("ROUND72_UIUI_PLATFORM_INTEGRATION.md", needle, roundDoc)
        }
    }
}
