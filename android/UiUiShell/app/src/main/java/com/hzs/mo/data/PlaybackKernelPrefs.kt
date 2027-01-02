package com.hzs.mo.data

import android.content.Context
import android.os.Build
import com.hzs.mo.domain.model.MpvHwdec
import com.hzs.mo.domain.model.PlaybackKernel
import java.io.File

/**
 * 播放内核选择的同步镜像。
 *
 * 权威配置仍然是 DataStore 中的 [com.hzs.mo.domain.model.PlaybackSettings]；SettingsViewModel 每次收到
 * 新配置时同步写入本 SharedPreferences，让 DiscoverViewModel 在起播路径上无需阻塞等待 DataStore。
 */
object PlaybackKernelPrefs {
    const val PREFS_NAME = "mom_playback_kernel"
    private const val KEY_KERNEL = "kernel"
    private const val KEY_MPV_HWDEC = "mpv_hwdec"

    data class Snapshot(
        val kernel: PlaybackKernel = PlaybackKernel.System,
        val mpvHwdec: MpvHwdec = MpvHwdec.Copy,
    ) {
        val isKernelPlayer: Boolean get() = kernel != PlaybackKernel.System
    }

    fun read(context: Context): Snapshot {
        val prefs = context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        return Snapshot(
            kernel = PlaybackKernel.fromWire(prefs.getString(KEY_KERNEL, null)),
            mpvHwdec = MpvHwdec.fromWire(prefs.getString(KEY_MPV_HWDEC, null)),
        )
    }

    @Synchronized
    fun write(context: Context, kernel: PlaybackKernel, mpvHwdec: MpvHwdec) {
        context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit()
            .putString(KEY_KERNEL, kernel.wire)
            .putString(KEY_MPV_HWDEC, mpvHwdec.wire)
            .apply()
    }

    /**
     * 只做文件级静态探测，不真正 dlopen：MPV 仅随包提供 arm64-v8a，在其它 ABI 或缺失运行时库时
     * 由 DiscoverViewModel 回退到系统播放器，避免启动即 UnsatisfiedLinkError。
     */
    fun isMpvBundled(context: Context): Boolean {
        if (!Build.SUPPORTED_64_BIT_ABIS.contains("arm64-v8a")) return false
        val dir = context.applicationInfo.nativeLibraryDir?.let(::File) ?: return false
        return File(dir, "libmpv.so").isFile && File(dir, "libplayer.so").isFile
    }
}