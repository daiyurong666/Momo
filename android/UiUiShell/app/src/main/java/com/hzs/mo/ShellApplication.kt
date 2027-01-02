package com.hzs.mo

import android.app.Application
import com.hzs.mo.data.DiagnosticsLogger
import dagger.hilt.android.HiltAndroidApp
import javax.inject.Inject

/**
 * 应用入口：Hilt 在应用进程内构建 SingletonComponent 依赖图。
 * 这里不放置任何业务逻辑，依赖装配由各 @Module 负责。
 */
@HiltAndroidApp
class ShellApplication : Application() {
    /** 提前实例化诊断日志，安装未捕获异常落盘处理器（mom/Crashes 与 mom/Logs）。 */
    @Inject
    lateinit var diagnostics: DiagnosticsLogger

    override fun onCreate() {
        super.onCreate()
        diagnostics.log("应用启动：ShellApplication.onCreate")
    }
}