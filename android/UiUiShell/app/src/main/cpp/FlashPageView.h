// FlashPageView.h — 快闪页的 UiUi 页面视图（MOM 0.12.1 FlashSection 的等价移植）。
//
// 页面结构（自下而上）：
//   FlashPageView
//     ├─ scroll_：整屏竖向分页 ScrollView（一屏一条，分页吸附，隐藏指示条）
//     │    └─ FlashCellView × N：缩略图 + 视频帧 ImageView + 手势层 + 暂停中心玻璃圆片
//     │                           + 底部控件层（玻璃播放/暂停圆钮 + 玻璃进度面板：轨道/滑块/时间）
//     ├─ chrome_（穿透式覆盖层）：
//     │    ├─ 左上「刷新」玻璃胶囊按钮（横屏隐藏）
//     │    ├─ 右上动作栏：静音 / 收藏 / 下载 / 识图（四个 44pt 液态玻璃圆钮）
//     │    ├─ 顶部加载胶囊（翻页加载中）
//     │    ├─ 占位视图（正在加载 / 错误 + 重试 / 暂无内容）
//     │    ├─ 识图结果玻璃卡片（标题 + 关闭按钮 + 标签文本）
//     │    └─ Toast（黑底胶囊）
//     ├─ 转屏胶囊按钮（横屏视频在竖屏设备显示「横屏」，横屏设备显示「竖屏」）
//     └─ FlashRecognitionOverlay：0.12.1 识图半屏 Sheet / 搜索页 / 结果详情预览（纯 UiUi）
//
// 本视图只做「呈现 + 手势 → 事件」：所有业务状态由 Kotlin 侧 FlashViewModel 经
// UiUiNative.setFlashState(payload) 单向下发；本视图从不直接改业务状态，只通过 EventCallback
// 上报事件（active / refresh / mute / favorite / download / recognize / playPause / scrub* / seek /
// rotate / retry / recognizeClose）。视频解码同样在 Kotlin 侧（MediaPlayer + 离屏 EGL），解码后的
// RGBA 帧经 UiUiNative.presentFlashFrame 推到对应 cell 的 FrameImageSource。

#pragma once

#include "UiUi/Views/View/View.h"

#include <cstddef>
#include <cstdint>
#include <functional>
#include <memory>
#include <string>

namespace uiui {
class ScrollView;
} // namespace uiui

class FlashPageView final : public uiui::View {
    public:
    using EventCallback = std::function<void(const std::string &)>;

    // 构造只保存回调，不构建子视图：UiUi 的 View::addSubview 会在父视图上调用 shared_from_this()，
    // 而 libc++ 的 std::make_shared 在构造函数体内尚未启用 enable_shared_from_this（weak_this 为空，
    // 调用即抛 std::bad_weak_ptr → abort）。因此构建必须推迟到 make_shared 返回之后，由根控制器调用 prepare()。
    explicit FlashPageView(EventCallback onEvent);
    ~FlashPageView() override;

    // 构建全部子视图。必须且只需在 std::make_shared<FlashPageView>(...) 返回之后、加入父视图之前调用一次。
    void prepare();

    // 页面安全区（pt）：由 ShellRootViewController 在布局时下发（顶部避让状态栏，底部避让底栏）。
    void setInsets(uiui::EdgeInsets insets);

    // 下发完整 UI 状态（key=value 行协议，见 FlashPageView.cpp 顶部注释）。
    void applyState(const std::string &payload);

    // 只更新当前条进度/暂停态（不发整包状态、不触发根树重排，供 4Hz 心跳直推）。
    void setProgress(long long positionMs, long long durationMs, bool paused);

    // 第四十六轮：输入法逐字符编辑时只更新搜索框标签，不重发整包状态/不重建识图浮层。
    void setSearchInput(const std::string &text);

    // 系统返回键：优先关闭快闪覆盖层（详情 → 搜索 → 识图 Sheet），未消费返回 false。
    bool handleBack();

    // 缩略图 JPEG（Kotlin 侧拉取后经 JNI 下发）。
    void setThumbnail(int itemId, const uint8_t *bytes, size_t size);

    // 识图 / 搜图封面图片（key：recognition:local / recognition:match / search:jav:<i> / search:ltx:<i>）。
    void presentFlashImage(const std::string &key, const uint8_t *bytes, size_t size);

    // 视频帧：rgbaBottomUp 为 GL 读回顺序（自下而上、RGBA8888、alpha=255）。
    void presentFrame(int itemId, int width, int height, const uint8_t *rgbaBottomUp, size_t size);

    // 视频原始像素尺寸（MediaPlayer onPrepared 上报），用于竖屏「只缩不放」的居中布局。
    void setVideoSize(int itemId, int width, int height);

    // 页面滚动回调：ShellRootViewController 用来驱动 Safari 式底栏的自缩放。
    void setScrollObserver(std::function<void(uiui::ScrollView &)> observer);

    // 当前滚动容器（测试 / 根控制器取用）。
    std::shared_ptr<uiui::ScrollView> scrollView() const;

    // 当前屏（0-based）与条目数量，供状态核对与单测。
    int activeIndex() const;
    size_t itemCount() const;

    protected:
    void layoutSubviews() override;

    private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};