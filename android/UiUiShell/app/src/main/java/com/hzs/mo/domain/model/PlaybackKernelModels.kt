package com.hzs.mo.domain.model

/**
 * WeBox 0.2.4(175) 双播放内核接入到 MOM-Android 后的用户可选内核。
 *
 * - [System]：原有 Android MediaPlayer 离屏 EGL 帧通路，快闪页与默认播放继续使用，保证零回归；
 * - [ExoPlayer]：AndroidX Media3 1.11.1（WeBox APK 同版本），应用内 ONE 播放器可选；
 * - [Mpv]：WeBox 随包 libmpv/libplayer + FFmpeg 原生栈（arm64-v8a），应用内 ONE 播放器可选。
 *
 * 仅做「可选 + 可回退」，不替换快闪页已自证的 MediaPlayer 帧通路。
 */
enum class PlaybackKernel(val wire: String, val title: String, val shortLabel: String, val detail: String) {
    System("system", "系统播放器", "系统", "Android MediaPlayer（默认，兼容快闪与 ONE 播放）"),
    ExoPlayer("exo", "ExoPlayer", "ExoPlayer", "AndroidX Media3 1.11.1（支持 MP4 / HLS / DASH）"),
    Mpv("mpv", "MPV", "MPV", "WeBox libmpv + FFmpeg（arm64-v8a）"),
    ;

    val label: String get() = shortLabel

    companion object {
        fun fromWire(value: String?): PlaybackKernel =
            entries.firstOrNull { it.wire == value?.trim()?.lowercase() } ?: System
    }
}

/** MPV 硬件解码模式，取值与 WeBox 0.2.4 适配器 `mpv_hwdec` 行为对齐。 */
enum class MpvHwdec(val wire: String, val label: String, val mpvValue: String, val detail: String) {
    Copy("copy", "硬解副本", "mediacodec-copy", "MediaCodec 解码后拷贝到 GPU，兼容性最好"),
    ZeroCopy("zero", "硬解零拷贝", "mediacodec,mediacodec-copy", "优先零拷贝，失败时回退硬解副本"),
    Off("off", "软件解码", "no", "关闭 MediaCodec 硬解，使用 FFmpeg 软件解码"),
    ;

    companion object {
        fun fromWire(value: String?): MpvHwdec =
            entries.firstOrNull { it.wire == value?.trim()?.lowercase() } ?: Copy
    }
}