package com.hzs.mo.ui.host;

import android.view.Surface;

/**
 * UiUi native 层的 JNI 门面（JNI 符号：Java_com_hzs_mo_ui_host_UiUiNative_*）。
 *
 * <p>只负责把 Kotlin 调用转给 C++（AndroidHost + ShellRootViewController / FlashPageView）；所有句柄都是
 * native 侧强引用对象的裸指针，生命周期由 UiUiShellHost 管理（start → destroy 一一对应）。
 * 参数顺序与 UiUiHostView.HostDelegate 逐项一致：phase/pointerId、modifierBits 不缺位。
 *
 * <p>注意：这是手写 Java 文件（不是 Kotlin），native 方法必须是 static，JNI 第二个参数是 jclass。
 */
public final class UiUiNative {

    static {
        // 必须在任何 native 方法被调用之前加载 libUiUiShell.so：库的 JNI_OnLoad 会向 IPR 注册
        // AndroidPlatformGraphics 桥（me.ktiays.uiui.AndroidPlatformGraphics）。
        // 缺少这一行时，UiUiShellHost.start() 调用 createSession 会直接抛 UnsatisfiedLinkError（启动即闪退）。
        // 与官方 KitGallery 的 MainActivity 静态块 System.loadLibrary("KitGalleryAndroid") 等价。
        System.loadLibrary("UiUiShell");
    }

    private UiUiNative() {
    }

    /** 创建会话（AndroidHost + ShellRootViewController），返回 native 句柄；失败返回 0。 */
    public static native long createSession(Object hostView);

    public static native void destroySession(long handle);

    public static native void attachSurface(long handle, Surface surface, int width, int height);

    public static native void resizeSurface(long handle, int width, int height);

    public static native void detachSurface(long handle);

    /** 回到前台且 Surface 尺寸未变：只标记重绘并唤醒帧调度，不重建交换链。 */
    public static native void requestRedraw(long handle);

    public static native boolean tick(long handle, double frameTimeSeconds);

    /** 设备当前显示刷新率（Hz）：同步给 native，作为自适应渲染目标的起点。 */
    public static native void setDisplayRefreshRate(long handle, double hz);

    /** 自适应刷新率回退阶梯（Hz，降序）；native 连续慢帧窗口后自动降档。 */
    public static native void setRefreshFallbackRates(long handle, double[] rates);

    /** 当前自适应渲染目标刷新率（Hz）；未降档时等于设备实际显示刷新率。 */
    public static native double getEffectiveRefreshRate(long handle);

    /** appearance：0 = 跟随系统，1 = 浅色，2 = 深色（对应 uiui::UserInterfaceStyle）。 */
    public static native void setAppearance(long handle, int appearance);

    /** 第六十一轮：上报折叠屏硬件能力与系统字体缩放（Configuration.fontScale）。 */
    public static native void setLayoutEnvironment(long handle, boolean foldableHardware, double fontScale);

    /** Android animator duration scale = 0 时开启 MOM 减弱动态效果。 */
    public static native void setReduceMotion(long handle, boolean reduceMotion);

    /** iOS DynamicBackground 同款根画布：style = flowingGradient / iridescence / northernLights。 */
    public static native void setDynamicBackground(long handle, boolean enabled, String style);

    /**
     * 底栏选中的 tab：0 = 媒体库，1 = 快闪，2 = 发现，3 = 订阅，4 = 设置（与 ShellTab.ordinal 及 native
     * TabBar 的下标一一对应）。由状态层下发，native 不回传 Kotlin（避免回环）。
     */
    public static native void setSelectedTab(long handle, int index);

    // ---- 快闪页桥接（全部在主线程调用；格式见 FlashPageView.cpp 顶部注释）----

    /**
     * 下发完整快闪 UI 状态（key=value 行协议：active / muted / loading / loadingMore / error / favorite /
     * download / recognizedVisible / recognizedText / paused / positionMs / durationMs / toast / toastId，
     * 以及按顺序重复的 item=id\tdurationSec\tvideoUrl\tthumbUrl\taccount）。
     */
    public static native void setFlashState(long handle, String payload);

    /** 下发某条目的缩略图 JPEG 字节（Kotlin 拉取成功后调用，native 解码进 ImageView）。 */
    public static native void setFlashThumbnail(long handle, int itemId, byte[] jpeg);

    /** 第四十六轮：输入法逐字符编辑时只更新搜索框文字，不重发整包状态、不重建搜索列表。 */
    public static native void setFlashSearchInput(long handle, String text);

    /**
     * 第七十二轮：UiUi TextInputView 的 Android IME 输入事件。
     * kind: 1 commitText / 2 setComposingText / 3 finishComposingText / 4 deleteBackward /
     * 5 deleteForward / 6 submit / 7 endEditing / 8 setSelection（arg0/arg1 为 UTF-16 选区）。
     */
    public static native void nativeTextInputEvent(long handle, int kind, String text, int arg0, int arg1);

    /**
     * 下发一帧视频画面：RGBA8888、alpha=255、自下而上（GL glReadPixels 的原始行序），
     * 长度必须为 width * height * 4；native 转成预乘 BGRA 顶行优先像素并刷新该条目 cell。
     */
    public static native void presentFlashFrame(long handle, int itemId, int width, int height, byte[] rgbaBottomUp);

    /** 第十八轮：ONE 播放器 RGBA 帧（自下而上）直送发现页。 */
    public static native void presentDiscoverFrame(long handle, int width, int height, byte[] rgbaBottomUp);

    /** 第十八轮：ONE 播放器进度/暂停态直推（不触发整页 payload 重算）。 */
    public static native void setDiscoverOneProgress(long handle, long positionMs, long durationMs, boolean paused);

    /** 第二十五轮续：实时网速 / 当前字幕文本 / 字幕轨道状态直推（不触发整页 payload 重算）。 */
    public static native void setDiscoverOneLive(long handle, long networkSpeedBps, String caption, String subtitleStatus, String tracksData, String statsData);

    /** 下发视频原始像素尺寸（MediaPlayer onPrepared / onVideoSizeChanged 上报）。 */
    public static native void setFlashVideoSize(long handle, int itemId, int width, int height);

    /**
     * 仅更新当前条播放进度/暂停态（4Hz 心跳直推）：不发整包状态、不触发 UiUi 根树重排，
     * 避免快闪播放时每 250ms 一次整页布局造成掉帧。
     */
    public static native void setFlashProgress(long handle, long positionMs, long durationMs, boolean paused);

    /** 下发发现页状态（selected / notice / gatePhase / gateStatus / gateUrl 行协议）。 */
    public static native void setDiscoverState(long handle, String payload);

    /** 第二十五轮：单张发现封面落盘后直推 native，按缓存路径替换占位图（不重建整页）。 */
    public static native void updateDiscoverCover(long handle, String path);

    /** 下发订阅页状态（notice / busy / gate* / hub.N.* / box.N.* 行协议）。 */
    public static native void setSubscriptionState(long handle, String payload);

    /** 第六十四轮：订阅页内置 Hub/BOX 播放器 RGBA 帧（自下而上）直送。 */
    public static native void presentSubscriptionFrame(long handle, int width, int height, byte[] rgbaBottomUp);

    /** 第六十四轮：订阅页内置 Hub/BOX 播放器进度/暂停态直推（不重建整页）。 */
    public static native void setSubscriptionPlayerProgress(long handle, long positionMs, long durationMs, boolean paused);

    /** 第三十七轮：单张订阅封面落盘后直推 native，按缓存路径替换占位图（不重建整页）。 */
    public static native void updateSubscriptionCover(long handle, String path);

    /** 首启「开启文件夹权限」UiUi Liquid 玻璃弹窗：payload 为 title/message/confirm/cancel 行协议。 */
    public static native void showStoragePermissionPrompt(long handle, String payload);

    /** 关闭首启权限弹窗（系统授权返回或用户已授权后调用）。 */
    public static native void hideStoragePermissionPrompt(long handle);

    /**
     * 下发识图/搜索图片（JPEG/PNG/WebP 原始字节）：key 为 "recognition:local"、"recognition:match"、
     * "search:jav:<idx>" 或 "search:ltx:<idx>"；bytes 为空数组表示移除该图片缓存。
     */
    public static native void presentFlashImage(long handle, String key, byte[] imageBytes);

    // ---- 设置页桥接（全部在主线程调用；格式见 SettingsPageView.h / SettingsUiState.toNativePayload）----

    /** 下发完整设置页状态（key=value 行协议）。 */
    public static native void setSettingsState(long handle, String payload);

    /** 仅更新更新 Sheet 的下载进度（0-100）：不重建整页，不重排液态玻璃视图。 */
    public static native void setSettingsProgress(long handle, int progress);

    public static native void updateEnvironment(
            long handle,
            double displayScale,
            boolean systemDarkMode,
            boolean rightToLeft,
            double safeTop,
            double safeLeft,
            double safeBottom,
            double safeRight,
            double displayCornerRadius
    );

    public static native void pointerEvent(
            long handle,
            int phase,
            int pointerId,
            int kind,
            double xPoints,
            double yPoints,
            double pressure,
            int buttonBits,
            int modifierBits,
            double eventTimeSeconds
    );

    public static native void hoverEvent(
            long handle,
            double xPoints,
            double yPoints,
            boolean exited,
            int modifierBits,
            double eventTimeSeconds
    );

    public static native void scrollWheelEvent(
            long handle,
            double xPoints,
            double yPoints,
            double deltaXPoints,
            double deltaYPoints,
            int modifierBits,
            double eventTimeSeconds
    );

    public static native void trimMemory(long handle);

    /** 返回 true 表示 UiUi 消费了返回键。 */
    public static native boolean handleBackPressed(long handle);
}