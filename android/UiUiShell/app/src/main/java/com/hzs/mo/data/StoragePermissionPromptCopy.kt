package com.hzs.mo.data

/**
 * 首次启动「开启文件夹权限」UiUi 玻璃弹窗的纯 Kotlin 文案与触发决策（不依赖 Android，可在 JVM 单测）。
 *
 * - 弹窗只负责解释与确认，确认后仍交由系统权限流程：
 *   · 小米 HyperOS / MIUI 的 Redmi K Pad 2 等机型：优先调用本机系统权限弹窗（不进 AOSP 全屏设置页）；
 *   · 其它 Android 11+ 机型：进入系统「所有文件访问权限」设置页；
 *   · Android 8–10：弹出系统运行时授权对话框；
 * - payload 使用 key=value 行协议，供 native StoragePermissionPromptView 解析。
 */
object StoragePermissionPromptCopy {
    const val TITLE = "开启文件夹权限"
    const val CONFIRM = "开启权限"
    const val CANCEL = "稍后再说"
    private const val ANDROID_11_API = 30

    fun payload(sdkInt: Int): String = payload(sdkInt, vendorPopup = false)

    fun payload(sdkInt: Int, vendorPopup: Boolean): String {
        val message = when {
            sdkInt >= ANDROID_11_API && vendorPopup ->
                "允许 MOM 访问内部存储中的 mom 文件夹，用于保存日志、下载与备份文件。点击「开启权限」后将调用本机系统权限弹窗完成授权。"
            sdkInt >= ANDROID_11_API ->
                "允许 MOM 访问内部存储中的 mom 文件夹，用于保存日志、下载与备份文件。点击「开启权限」后将进入系统授权页面。"
            else ->
                "允许 MOM 访问存储空间，用于保存日志、下载与备份文件。点击「开启权限」后将弹出系统授权提示。"
        }
        return listOf(
            "title=$TITLE",
            "message=$message",
            "confirm=$CONFIRM",
            "cancel=$CANCEL",
        ).joinToString("\n")
    }

    fun shouldPrompt(actions: List<MomStartupPermissionAction>): Boolean =
        actions.any {
            it == MomStartupPermissionAction.REQUEST_STORAGE ||
                it == MomStartupPermissionAction.OPEN_ALL_FILES_ACCESS
        }
}