package com.hzs.mo.domain.model

/**
 * 空壳界面的外观：跟随系统 / 浅色 / 深色。
 *
 * 这是 Domain 层对「外观」的唯一表述，不依赖 Android Framework 或 UiUi 的任何类型；
 * 到 native 层（UiUi UserInterfaceStyle）的映射在 UI 层完成。
 */
enum class ShellAppearance {
    System,
    Light,
    Dark,
    ;

    companion object {
        /** 把 DataStore 中存放的名字还原为枚举；未知或缺失时回退到跟随系统。 */
        fun fromName(name: String?): ShellAppearance =
            entries.firstOrNull { it.name == name } ?: System
    }
}