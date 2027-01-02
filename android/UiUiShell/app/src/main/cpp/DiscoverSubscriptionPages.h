// DiscoverSubscriptionPages.h — 发现页与订阅页的 UiUi 原生视图（MOM 0.12.1 DiscoverSection /
// SubscriptionSection(HubSection + BOXSection) 的第一阶段等价移植）。
//
// 两页都只做「呈现 + 手势 → 事件」：业务状态由 Kotlin ViewModel 经 JNI setDiscoverState /
// setSubscriptionState 单向下发；用户操作经 EventCallback 上报（module|id / moduleClose /
// import / gate / refresh / retry / select|hub|id / delete|hub|id ...）。
// 过门能力由 Kotlin GateWebSession（Hentai-Park 策略）承载，本页只显示状态卡与按钮。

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

class DiscoverPageView final : public uiui::View {
    public:
    using EventCallback = std::function<void(const std::string &)>;

    explicit DiscoverPageView(EventCallback onEvent);
    ~DiscoverPageView() override;

    // 必须且只需在 make_shared<DiscoverPageView>(...) 返回之后调用一次（同 FlashPageView）。
    void prepare();

    void setInsets(uiui::EdgeInsets insets);
    void applyState(const std::string &payload);
    void setScrollObserver(std::function<void(uiui::ScrollView &)> observer);
    bool handleBack();
    /** 第十八轮：ONE 播放器视频帧（RGBA 自下而上）与进度直推（不触发整页重建）。 */
    void presentOneFrame(int width, int height, const uint8_t *rgbaBottomUp, size_t size);
    void setOnePlaybackProgress(long long positionMs, long long durationMs, bool paused);
    /** 第二十五轮续：实时网速 / 字幕文本 / 字幕状态直推，仅刷新播放器浮层不重建查找页。 */
    void setOnePlayerLive(long long networkSpeedBps, const std::string &caption, const std::string &subtitleStatus, const std::string &tracksData, const std::string &statsData);
    /** 第二十五轮：单张封面落盘后直推，按缓存路径原地替换占位图。 */
    void updateCoverImage(const std::string &path);
    /** ONE 全屏播放器是否打开（壳层据此隐藏底栏，保证控件不被底栏遮挡）。 */
    bool isOnePlayerOpen() const;

    protected:
    void layoutSubviews() override;

    private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};

class SubscriptionPageView final : public uiui::View {
    public:
    using EventCallback = std::function<void(const std::string &)>;

    explicit SubscriptionPageView(EventCallback onEvent);
    ~SubscriptionPageView() override;

    void prepare();
    void setInsets(uiui::EdgeInsets insets);
    void applyState(const std::string &payload);
    void setScrollObserver(std::function<void(uiui::ScrollView &)> observer);
    /** 第三十七轮：订阅封面落盘后直推，按缓存路径异步解码并贴到占位图。 */
    void updateCoverImage(const std::string &path);
    /** 第六十四轮：订阅页内置 Hub/BOX 播放器 RGBA 帧直推与进度更新（不重建整页玻璃视图树）。 */
    void presentPlayerFrame(int width, int height, const uint8_t *rgbaBottomUp, size_t size);
    void setPlayerProgress(long long positionMs, long long durationMs, bool paused);
    bool isPlayerOpen() const;
    bool handleBack();

    protected:
    void layoutSubviews() override;

    private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};
