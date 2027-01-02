package com.hzs.mo.ui.player

import com.hzs.mo.ui.flash.FlashPlayerEntry

/**
 * ONE 播放器可替换的播放控制面。
 *
 * 系统 MediaPlayer（[com.hzs.mo.ui.flash.FlashPlayerController]）、ExoPlayer（Media3 1.11.1）与
 * MPV（WeBox libmpv）都通过同一组方法被 DiscoverViewModel 驱动，避免业务状态层关心内核差异。
 */
interface VideoPlaybackController {
    fun configureSinglePlayback(headers: Map<String, String>, startPositionMs: Int)
    fun setPlaybackSpeed(speed: Float)
    fun playAround(entries: List<FlashPlayerEntry>, activeId: Int, muted: Boolean, autoPlay: Boolean = true)
    fun setMuted(muted: Boolean)
    fun pause()
    fun resume()
    fun seekTo(positionMs: Int)
    fun stop()
    fun release()
    fun currentPositionMs(): Int
    fun currentPositionMsOrNull(): Int?
}