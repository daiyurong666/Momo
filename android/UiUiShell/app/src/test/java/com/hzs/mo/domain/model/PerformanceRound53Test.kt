package com.hzs.mo.domain.model

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * 第五十三轮静态契约单测（授权文件权限返回后卡死黑屏）：
 *  - 授权返回后的公共存储写探针、目录创建、诊断文件迁移全部移出主线程，改用后台单线程刷新；
 *  - 回到前台强制补挂有效 Surface 并重置帧回调/请求重绘，覆盖 surfaceCreated 早于 nativeHandle 与返回时停帧；
 *  - AndroidHost 在 attach/resize/detach 重置 frameScheduled，resize 强制 setNeedsRedraw；
 *  - 权限弹窗确认/取消统一走 hide(false) 复位展示动画 alpha 与 generation。
 */
class PerformanceRound53Test {

    private fun rootFile(relative: String): File {
        val candidates = listOf("../../$relative", "../$relative", relative)
        for (candidate in candidates) {
            val file = File(candidate)
            if (file.exists()) return file
        }
        return File(candidates.last())
    }

    private fun mainActivity(): String =
        rootFile("UiUiShell/app/src/main/java/com/hzs/mo/MainActivity.kt").readText()

    private fun momStorage(): String =
        rootFile("UiUiShell/app/src/main/java/com/hzs/mo/data/MomStorage.kt").readText()

    private fun uiUiShellHost(): String =
        rootFile("UiUiShell/app/src/main/java/com/hzs/mo/ui/host/UiUiShellHost.kt").readText()

    private fun hostView(): String =
        rootFile("UiUi/Platform/Android/java/me/ktiays/uiui/UiUiHostView.java").readText()

    private fun androidHostOverlay(): String =
        rootFile("UiUiShell/uiui-overlay/Platform/Android/UiUiAndroidHost.cpp").readText()

    private fun androidHostCore(): String =
        rootFile("UiUi/Platform/Android/UiUiAndroidHost.cpp").readText()

    private fun promptView(): String =
        rootFile("UiUiShell/app/src/main/cpp/StoragePermissionPromptView.cpp").readText()

    @Test
    fun permissionReturnStorageRefreshRunsOffMainThread() {
        val storage = momStorage()
        assertFalse(storage.contains("@Synchronized"))
        assertTrue(storage.contains("private val refreshExecutor = Executors.newSingleThreadExecutor"))
        assertTrue(storage.contains("fun refreshAsync(context: Context, onComplete: (() -> Unit)? = null)"))
        assertTrue(storage.contains("refreshExecutor.execute"))
        assertTrue(storage.contains("if (cached != null) return cached"))
        assertTrue(storage.contains("private fun migrateDiagnosticsIfNeeded(target: File)"))
        assertTrue(storage.contains("mainHandler.post { onComplete() }"))

        val activity = mainActivity()
        assertTrue(activity.contains("shellHost.onAppResumed()"))
        assertTrue(activity.contains("MomStorage.refreshAsync(this)"))
        assertTrue(activity.contains("MomStorage.refreshAsync(this) {"))
        assertTrue(activity.contains("回到前台：异步刷新存储目录"))
        assertFalse(activity.contains("        MomStorage.refresh(this)"))
    }

    @Test
    fun hostViewReattachesSurfaceAndResumesFrameLoopOnResume() {
        val host = uiUiShellHost()
        assertTrue(host.contains("fun onAppResumed()"))
        assertTrue(host.contains("view.resumeRendering()"))
        val java = hostView()
        assertTrue(java.contains("private boolean surfaceAttached;"))
        assertTrue(java.contains("public void resumeRendering()"))
        assertTrue(java.contains("private void attachSurfaceIfReady(SurfaceHolder holder)"))
        assertTrue(java.contains("if (surface == null || !surface.isValid())"))
        assertTrue(java.contains("if (w <= 0 || h <= 0)"))
        assertTrue(java.contains("delegate.onAttachSurface(nativeHandle, surface, w, h);"))
        assertTrue(java.contains("redrawOrResizeIfNeeded(w, h);"))
        assertTrue(java.contains("delegate.onRequestRedraw(nativeHandle);"))
        assertTrue(java.contains("protected void onWindowVisibilityChanged(int visibility)"))
        assertTrue(java.contains("resumeRendering();"))
        assertTrue(java.contains("Choreographer.getInstance().removeFrameCallback(this);"))
    }

    @Test
    fun androidHostResetsFrameScheduledAndRequestsRedraw() {
        val overlay = androidHostOverlay()
        val core = androidHostCore()
        assertEquals("UiUiShell/uiui-overlay 与 UiUi 的 AndroidHost 必须保持一致", core, overlay)
        for (source in listOf(overlay)) {
            assertTrue(source.contains("state.frameClock.markPaused();\n    state.frameScheduled = false;\n    state.wake()"))
            assertTrue(source.contains("if (state.renderer) {\n        state.renderer->setNeedsRedraw();\n    }\n    state.frameScheduled = false;\n    state.wake()"))
            assertTrue(source.contains("void AndroidHost::detachSurface() {\n    State &state = *state_;\n    state.frameScheduled = false;"))
        }
    }

    @Test
    fun storagePermissionPromptAndWindowResumeResetAlpha() {
        val prompt = promptView()
        assertTrue(prompt.contains("// 统一走 hide(false)：清掉展示动画 generation 并复位 alpha，避免动画途中点击留下透明隐藏态。"))
        assertTrue(prompt.contains("hide(false);\n            emit(\"open\");"))
        assertFalse(prompt.contains("shown = false;\n            ++generation;\n            owner->setHidden(true);\n            emit(\"open\");"))
        assertTrue(prompt.contains("impl_->hide(false);\n    impl_->emit(\"later\");"))

        val java = hostView()
        assertTrue(java.contains("private boolean surfaceAttached;"))
        assertTrue(java.contains("surfaceAttached = false;"))
        assertTrue(java.contains("if (nativeHandle == 0) {\n            return;\n        }\n        attachSurfaceIfReady(holder);"))
    }
}
