package com.hzs.mo.domain.model

/**
 * 底栏的五个 tab。
 *
 * - 枚举顺序 = 底栏从左到右的顺序（媒体库 → 快闪 → 发现 → 订阅 → 设置）；
 * - [ordinal] 同时是 native 层（UiUi TabBar）使用的 tab 下标：Kotlin 下发选中态与
 *   native 上报点按事件时都用这个整数，两侧顺序必须保持一致；
 * - [storageKey] 是持久化到 DataStore 的稳定标识，与枚举名解耦（可以安全改名）。
 */
enum class ShellTab(val storageKey: String) {
    /** 媒体库。 */
    MediaLibrary("media_library"),

    /** 快闪。 */
    Flash("flash"),

    /** 发现。 */
    Discover("discover"),

    /** 订阅。 */
    Subscriptions("subscriptions"),

    /** 设置。 */
    Settings("settings"),
    ;

    companion object {
        /** 把 DataStore 中存放的 key 还原为枚举；未知或缺失时回退到「发现」（与 iOS 冷启动首屏一致）。 */
        fun fromStorageKey(key: String?): ShellTab =
            entries.firstOrNull { it.storageKey == key } ?: Discover

        /** 把 native 上报的下标还原为枚举；越界返回 null（忽略非法事件）。 */
        fun fromOrdinal(ordinal: Int): ShellTab? = entries.getOrNull(ordinal)
    }
}