#pragma once

#include "UiUi/Views/ActivityIndicatorView/ActivityIndicatorView.h"
#include "UiUi/Views/Button/Button.h"
#include "UiUi/Views/Label/Label.h"
#include "UiUi/Views/View/View.h"
#include <functional>
#include <memory>
#include <string>
#include <vector>

namespace uiui {
class PanGestureRecognizer;
}

namespace momui {

// 第七十六轮：下拉刷新容器。使用 PanGestureRecognizer 跟踪下拉位移，橡胶带映射到 0..96，
// 超过阈值触发 onRefresh；endRefreshing 前保持头部高度与活动指示器动画。
class PullToRefreshView : public uiui::View {
    public:
    PullToRefreshView();

    void setContentView(std::shared_ptr<uiui::View> content);
    std::shared_ptr<uiui::View> contentView() const {
        return content_;
    }
    void setThreshold(double threshold);
    double threshold() const {
        return threshold_;
    }
    void setMaxPull(double maxPull);
    double maxPull() const {
        return maxPull_;
    }
    void setOnRefresh(std::function<void()> callback);
    bool isRefreshing() const {
        return refreshing_;
    }
    double pullDistance() const {
        return pullDistance_;
    }
    void beginRefreshing();
    void endRefreshing();

    ipr::Size sizeThatFits(ipr::Size availableSize) const override;

    protected:
    void layoutSubviews() override;
    void didMoveToWindow() override;
    void handlePan(uiui::PanGestureRecognizer &recognizer);

    private:
    void installGestureIfNeeded();
    void updateHeaderState();
    void setPullDistance(double distance);

    std::shared_ptr<uiui::View> header_;
    std::shared_ptr<uiui::ActivityIndicatorView> spinner_;
    std::shared_ptr<uiui::Label> label_;
    std::shared_ptr<uiui::View> content_;
    std::shared_ptr<uiui::PanGestureRecognizer> pan_;
    bool gestureInstalled_ = false;
    bool refreshing_ = false;
    bool dragging_ = false;
    double threshold_ = 64.0;
    double maxPull_ = 96.0;
    double pullDistance_ = 0.0;
    std::function<void()> onRefresh_;
};

struct SwipeAction {
    std::string title;
    bool destructive = false;
    std::function<void()> handler;
};

// 左滑操作行：内容在左、操作按钮在右，横向 Pan 手势揭示；超过半宽或快速左滑自动展开，
// 点击操作按钮后执行回调并自动收起。
class SwipeRowView : public uiui::View {
    public:
    SwipeRowView();

    void setContentView(std::shared_ptr<uiui::View> content);
    std::shared_ptr<uiui::View> contentView() const {
        return content_;
    }
    void setActions(std::vector<SwipeAction> actions);
    const std::vector<SwipeAction> &actions() const {
        return actions_;
    }
    void setActionWidth(double width);
    double actionWidth() const {
        return actionWidth_;
    }
    void setRevealed(bool revealed, bool animated = false);
    bool isRevealed() const {
        return revealed_;
    }
    double revealOffset() const {
        return revealOffset_;
    }
    void setOnRevealChanged(std::function<void(bool)> callback);

    ipr::Size sizeThatFits(ipr::Size availableSize) const override;

    protected:
    void layoutSubviews() override;
    void didMoveToWindow() override;
    void handlePan(uiui::PanGestureRecognizer &recognizer);

    private:
    void installGestureIfNeeded();
    void rebuildActionButtons();
    void setRevealOffset(double offset, bool notify);
    double actionTotalWidth() const {
        return actionWidth_ * static_cast<double>(actions_.size());
    }
    void layoutActionButtons();

    std::shared_ptr<uiui::View> content_;
    std::shared_ptr<uiui::View> actionContainer_;
    std::vector<std::shared_ptr<uiui::Button>> actionButtons_;
    std::vector<SwipeAction> actions_;
    std::shared_ptr<uiui::PanGestureRecognizer> pan_;
    bool gestureInstalled_ = false;
    bool dragging_ = false;
    bool revealed_ = false;
    double actionWidth_ = 76.0;
    double revealOffset_ = 0.0;
    double dragStartOffset_ = 0.0;
    std::function<void(bool)> onRevealChanged_;
};

} // namespace momui
