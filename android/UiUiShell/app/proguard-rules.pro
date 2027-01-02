# UiUi 通过 JNI 调用 native 层，类名/方法名不可被 R8 重命名或裁剪。
-keep class com.hzs.mo.ui.host.UiUiNative { *; }
-keep class me.ktiays.uiui.** { *; }

# UiUiHostView 由 native 通过 JNI 回调（scheduleFrame / performUiUiHaptic / on*FromNative）。
-keepclassmembers class me.ktiays.uiui.UiUiHostView {
    public void scheduleFrame();
    public void performUiUiHaptic(int, double);
    public void onStatusBarStyleFromNative(int);
    public void onHomeIndicatorAutoHiddenFromNative(boolean);
    public void setDrawsPointer(boolean);
}

# ShellHostView（UiUiHostView 的子类）由 native 通过 GetMethodID 回调：
#   onTabSelectedFromNative(int)        —— 底栏点按
#   onFlashEventFromNative(String)      —— 快闪页用户事件（refresh / mute / favorite / download / …）
#   onSettingsEventFromNative(String)   —— 设置页用户事件（set|key|value / taskScan / backupExport / …）
#   onDiscoverEventFromNative(String)   —— 发现页用户事件（module|id / moduleClose / gate）
#   onSubscriptionEventFromNative(String) —— 订阅页用户事件（import / gate / refresh / select|… / delete|…）
#   onStoragePermissionEventFromNative(String) —— 启动文件夹权限弹窗事件（open / later）
#   onNativeRenderDiagnosticFromNative(String) —— IPR 渲染诊断（写 MOM/Logs/render.log）
#   onBeginTextInputFromNative(int, int, String, boolean) —— native TextInputView 请求显示系统输入法
#   onEndTextInputFromNative() —— native TextInputView 结束编辑并收起输入法
#   onSyncTextInputFromNative(String) —— native TextInputView 同步输入缓冲并重启输入法
-keep class com.hzs.mo.ui.host.ShellHostView {
    public void onTabSelectedFromNative(int);
    public void onFlashEventFromNative(java.lang.String);
    public void onSettingsEventFromNative(java.lang.String);
    public void onDiscoverEventFromNative(java.lang.String);
    public void onSubscriptionEventFromNative(java.lang.String);
    public void onStoragePermissionEventFromNative(java.lang.String);
    public void onNativeRenderDiagnosticFromNative(java.lang.String);
    public void onBeginTextInputFromNative(int, int, java.lang.String, boolean);
    public void onEndTextInputFromNative();
    public void onSyncTextInputFromNative(java.lang.String);
}
# WeBox 0.2.4(175) MPV 内核：MPVLib 与 JNI 导出 Java_is_xyz_mpv_MPVLib_* 严格按类名/方法名绑定，不可混淆或裁剪。
-keep class is.xyz.mpv.** { *; }
-keepclasseswithmembernames class is.xyz.mpv.** {
    native <methods>;
}
