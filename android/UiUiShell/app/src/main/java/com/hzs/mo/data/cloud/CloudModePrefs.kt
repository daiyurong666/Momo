package com.hzs.mo.data.cloud

import android.content.Context

/**
 * MOM-Cloud 运行模式（默认开启）：
 *  - 开启时 JAV / LTX 目录、详情与播放解析优先走 MOM-Cloud 云端聚合；
 *  - 关闭时回退本机抓取与过门链路；
 *  - 115 / PikPak 本地云下载与视频流代理不在此开关范围内。
 */
object CloudModePrefs {
    const val BASE_URL = "https://huzhongsha.ccwu.cc"
    private const val PREFS = "mom_cloud_mode"
    private const val KEY_ENABLED = "enabled"

    fun isEnabled(context: Context): Boolean {
        val app = context.applicationContext
        return app.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getBoolean(KEY_ENABLED, true)
    }

    fun setEnabled(context: Context, enabled: Boolean) {
        val app = context.applicationContext
        app.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putBoolean(KEY_ENABLED, enabled).apply()
    }
}