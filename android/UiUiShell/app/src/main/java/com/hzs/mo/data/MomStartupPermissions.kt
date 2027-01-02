package com.hzs.mo.data

/** 首次启动需要立即交给系统处理的权限动作（全部由系统对话框 / 系统设置页呈现，应用不自绘）。 */
enum class MomStartupPermissionAction {
    /** 联网权限：INTERNET / ACCESS_NETWORK_STATE 缺失时交由系统权限控制器处理（AOSP 为安装期普通权限）。 */
    REQUEST_NETWORK,

    /** Android 8–10：请求系统 WRITE_EXTERNAL_STORAGE 运行时授权对话框。 */
    REQUEST_STORAGE,

    /** Android 11+：请求「所有文件访问权限」（MANAGE_EXTERNAL_STORAGE）。 */
    OPEN_ALL_FILES_ACCESS,
}

/**
 * 纯 Kotlin 的首次启动权限决策（不依赖 Android，可在 JVM 单测中验证）：
 *  - 联网权限缺失时先交给系统权限请求；
 *  - Android 11+ 未授予所有文件访问权限时统一走 Android 系统「所有文件访问权限」设置页；
 *    不再区分机型或调用厂商私有权限界面，保持 Android 默认授权体验；
 *  - Android 8–10 未授予传统外部存储写权限时请求系统运行时对话框。
 */
object MomStartupPermissions {
    private const val ANDROID_11_API = 30

    fun actions(
        sdkInt: Int,
        networkGranted: Boolean,
        legacyStorageGranted: Boolean,
        allFilesAccessGranted: Boolean,
    ): List<MomStartupPermissionAction> {
        val result = ArrayList<MomStartupPermissionAction>(2)
        if (!networkGranted) {
            result += MomStartupPermissionAction.REQUEST_NETWORK
        }
        if (sdkInt >= ANDROID_11_API) {
            if (!allFilesAccessGranted) {
                result += MomStartupPermissionAction.OPEN_ALL_FILES_ACCESS
            }
        } else if (!legacyStorageGranted) {
            result += MomStartupPermissionAction.REQUEST_STORAGE
        }
        return result
    }
}
