package com.hzs.mo.data

import android.Manifest
import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import java.io.File
import java.util.concurrent.Executors

/**
 * MOM 应用目录解析（Android 平台胶水层）：
 *  - 优先创建/使用公共内部存储 `/storage/emulated/0/mom`（文件管理器可直接查看）；
 *  - Android 11+ 通过「所有文件访问权限」(`MANAGE_EXTERNAL_STORAGE`) 获取写根目录能力：
 *    首次授权直接调用 Android 系统默认「所有文件访问权限」设置页，不区分机型、不调用厂商私有权限界面、
 *    不自绘预授权弹窗；
 *  - Android 8–10 请求 `WRITE_EXTERNAL_STORAGE` 并开启 legacy 外部存储；
 *  - 未授权时回退到 `<外部files>/mom`（Android/data/com.hzs.mo/files/mom），再兜底到 `<filesDir>/mom`；
 *  - 权限授予返回后在后台线程重新解析并把早期写进回退目录的日志/崩溃记录迁移到 `mom`：
 *    公共存储写探针、目录创建与文件迁移全部离开主线程，避免授权返回后 onResume 阻塞造成黑屏/卡死。
 *
 * 授权交互全部交由 Android 系统默认权限流程。
 */
object MomStorage {
    private const val APP_FOLDER = MomStoragePaths.APP_FOLDER
    private const val TAG = "MomStorage"

    /** 与 MainActivity.onRequestPermissionsResult 共用的请求码。 */
    const val REQUEST_STARTUP_PERMISSIONS = 1000

    @Volatile
    private var resolvedRoot: File? = null

    /** 单线程顺序刷新：权限变化连续触发 onResume 时不会并发探测/并发复制诊断文件。 */
    private val refreshExecutor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "mom-storage-refresh").apply { isDaemon = true }
    }
    private val mainHandler = Handler(Looper.getMainLooper())

    /**
     * 当前日志/下载等 `mom` 根目录。
     * 已解析过直接返回缓存，不在主线程做目录 stat/权限检查/写探针；仅冷启动首次解析走同步兜底。
     */
    fun momRoot(context: Context): File {
        val cached = resolvedRoot
        if (cached != null) return cached
        return refresh(context)
    }

    /**
     * 同步刷新根目录并迁移早期诊断文件。
     * 只允许后台线程或 JVM 单测调用；主线程生命周期回调统一使用 [refreshAsync]。
     */
    fun refresh(context: Context): File {
        val appContext = context.applicationContext
        val target = computeRoot(appContext)
        migrateDiagnosticsIfNeeded(target)
        return target
    }

    /**
     * 权限返回/回到前台后的异步刷新：公共存储探测、创建子目录与诊断文件迁移全部放到后台单线程，
     * 完成后在主线程序贯回调；失败时保留旧根目录，不阻塞界面渲染。
     */
    fun refreshAsync(context: Context, onComplete: (() -> Unit)? = null) {
        val appContext = context.applicationContext
        refreshExecutor.execute {
            var target: File? = null
            try {
                target = computeRoot(appContext)
                migrateDiagnosticsIfNeeded(target)
            } catch (_: Exception) {
                // 刷新失败保持旧根目录，下一次回到前台再重试。
            }
            if (onComplete != null) {
                mainHandler.post { onComplete() }
            }
        }
    }

    private fun migrateDiagnosticsIfNeeded(target: File) {
        val previous = resolvedRoot
        if (previous != null && previous.absolutePath != target.absolutePath) {
            MomStoragePaths.copyDiagnosticsIfMissing(previous, target)
        }
        resolvedRoot = target
    }

    /**
     * 首启是否存在需要系统处理的文件访问权限动作：仅缺联网权限时直接交给系统（AOSP 为安装期权限）。
     */
    fun needsStartupPermissionPrompt(activity: Activity): Boolean =
        StoragePermissionPromptCopy.shouldPrompt(startupPermissionActions(activity))

    /**
     * 首次启动直接进入 Android 默认权限流程：
     *  - 缺联网权限时调用系统权限请求；
     *  - Android 11+ 未授予所有文件访问权限时打开系统「所有文件访问权限」设置页；
     *  - Android 8–10 未授予外部存储写权限时调用系统运行时权限对话框。
     */
    fun requestStartupPermissions(activity: Activity) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) {
            return
        }
        val actions = startupPermissionActions(activity)
        val systemPermissions = ArrayList<String>(4)
        if (actions.contains(MomStartupPermissionAction.REQUEST_NETWORK)) {
            systemPermissions += Manifest.permission.INTERNET
            systemPermissions += Manifest.permission.ACCESS_NETWORK_STATE
        }
        if (actions.contains(MomStartupPermissionAction.REQUEST_STORAGE)) {
            systemPermissions += Manifest.permission.WRITE_EXTERNAL_STORAGE
        }
        if (systemPermissions.isNotEmpty()) {
            activity.requestPermissions(systemPermissions.toTypedArray(), REQUEST_STARTUP_PERMISSIONS)
        }
        if (actions.contains(MomStartupPermissionAction.OPEN_ALL_FILES_ACCESS)) {
            launchAllFilesAccessSettings(activity)
        }
    }

    private fun startupPermissionActions(activity: Activity): List<MomStartupPermissionAction> {
        val sdk = Build.VERSION.SDK_INT
        val networkGranted =
            activity.checkSelfPermission(Manifest.permission.INTERNET) == PackageManager.PERMISSION_GRANTED &&
                activity.checkSelfPermission(Manifest.permission.ACCESS_NETWORK_STATE) == PackageManager.PERMISSION_GRANTED
        val legacyStorageGranted = sdk < Build.VERSION_CODES.M ||
            activity.checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) == PackageManager.PERMISSION_GRANTED
        val allFilesAccessGranted = sdk >= Build.VERSION_CODES.R && Environment.isExternalStorageManager()
        return MomStartupPermissions.actions(
            sdkInt = sdk,
            networkGranted = networkGranted,
            legacyStorageGranted = legacyStorageGranted,
            allFilesAccessGranted = allFilesAccessGranted,
        )
    }

    private fun launchAllFilesAccessSettings(activity: Activity) {
        val perApp = Intent(
            Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
            Uri.parse("package:${activity.packageName}"),
        )
        try {
            activity.startActivity(perApp)
        } catch (_: ActivityNotFoundException) {
            try {
                activity.startActivity(Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION))
            } catch (_: Exception) {
                // 个别定制系统没有该设置页：静默回退到应用外部文件目录。
            }
        } catch (_: Exception) {
            // 跳转失败不阻塞启动。
        }
    }

    private fun computeRoot(context: Context): File {
        val publicDir = publicStorageDirIfPermitted(context)
        val externalFiles = context.getExternalFilesDir(null)
        val internalFiles = context.filesDir
        return MomStoragePaths.resolveWritable(
            publicStorageDir = publicDir,
            externalFilesDir = externalFiles,
            internalFilesDir = internalFiles,
        )
    }

    @Suppress("DEPRECATION")
    private fun publicStorageDirIfPermitted(context: Context): File? {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            if (!Environment.isExternalStorageManager()) return null
        } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            if (context.checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) !=
                PackageManager.PERMISSION_GRANTED
            ) {
                return null
            }
        }
        val publicDir = Environment.getExternalStorageDirectory() ?: return null
        // 提前验证 `<内部存储>/mom` 可写；不可写时交给下一级回退目录。
        val candidate = File(publicDir, APP_FOLDER)
        return if (MomStoragePaths.probeWritable(candidate)) publicDir else null
    }
}