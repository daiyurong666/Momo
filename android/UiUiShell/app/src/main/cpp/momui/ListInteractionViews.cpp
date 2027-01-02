#include "ListInteractionViews.h"

#include "GlassRecipeKit.h"
#include "UiUi/Gestures/PanGestureRecognizer/PanGestureRecognizer.h"
#include <algorithm>
#include <cmath>

namespace momui {

PullToRefreshView::PullToRefreshView() {
    setClipsToBounds(true);
    header_ = std::make_shared<uiui::View>();
    header_->setClipsToBounds(true);
    header_->setUserInteractionEnabled(false);
    addSubview(header_);

    spinner_ = std::make_shared<uiui::ActivityIndicatorView>();
    spinner_->setHidesWhenStopped(true);
    header_->addSubview(spinner_);
    label_ = makeLabel("下拉刷新", 13.0, uiui::FontWeight::Regular, uiui::Color::secondaryLabel());
    header_->addSubview(label_);
}

void PullToRefreshView::setContentView(std::shared_ptr<uiui::View> content) {
    if (content_ && content_->superview().get() == this) {
        content_->removeFromSuperview();
    }
    content_ = std::move(content);
    if (content_) {
        addSubview(content_);
    }
    setNeedsLayout();
}

void PullToRefreshView::setThreshold(double threshold) {
    threshold_ = std::max(24.0, threshold);
    if (refreshing_) {
        pullDistance_ = threshold_;
        setNeedsLayout();
    }
}

void PullToRefreshView::setMaxPull(double maxPull) {
    maxPull_ = std::max(threshold_ + 12.0, maxPull);
}

void PullToRefreshView::setOnRefresh(std::function<void()> callback) {
    onRefresh_ = std::move(callback);
}

void PullToRefreshView::beginRefreshing() {
    if (refreshing_) {
        return;
    }
    refreshing_ = true;
    dragging_ = false;
    pullDistance_ = threshold_;
    spinner_->startAnimating();
    updateHeaderState();
    setNeedsLayout();
    if (onRefresh_) {
        onRefresh_();
    }
}

void PullToRefreshView::endRefreshing() {
    if (!refreshing_) {
        return;
    }
    refreshing_ = false;
    dragging_ = false;
    pullDistance_ = 0.0;
    spinner_->stopAnimating();
    updateHeaderState();
    setNeedsLayout();
}

void PullToRefreshView::updateHeaderState() {
    if (refreshing_) {
        label_->setText("正在刷新…");
    } else if (pullDistance_ >= threshold_) {
        label_->setText("松开刷新");
    } else {
        label_->setText("下拉刷新");
    }
}

void PullToRefreshView::setPullDistance(double distance) {
    pullDistance_ = std::clamp(distance, 0.0, maxPull_ + 18.0);
    updateHeaderState();
    setNeedsLayout();
}

void PullToRefreshView::didMoveToWindow() {
    uiui::View::didMoveToWindow();
    installGestureIfNeeded();
}

void PullToRefreshView::installGestureIfNeeded() {
    if (gestureInstalled_) {
        return;
    }
    auto self = std::dynamic_pointer_cast<PullToRefreshView>(shared_from_this());
    if (!self) {
        return;
    }
    pan_ = std::make_shared<uiui::PanGestureRecognizer>();
    pan_->addTarget(self, &PullToRefreshView::handlePan);
    addGestureRecognizer(pan_);
    gestureInstalled_ = true;
}

void PullToRefreshView::handlePan(uiui::PanGestureRecognizer &recognizer) {
    auto self = std::static_pointer_cast<uiui::View>(shared_from_this());
    switch (recognizer.state()) {
        case uiui::GestureState::Began:
        case uiui::GestureState::Changed: {
            if (refreshing_) {
                break;
            }
            dragging_ = true;
            const auto translation = recognizer.translationInView(self);
            const double ty = translation ? translation->y : 0.0;
            if (ty <= 0.0) {
                setPullDistance(0.0);
            } else {
                double mapped = ty * 0.75;
                if (mapped > maxPull_) {
                    mapped = maxPull_ + (mapped - maxPull_) * 0.2;
                }
                setPullDistance(mapped);
            }
            break;
        }
        case uiui::GestureState::Ended:
        case uiui::GestureState::Cancelled:
        case uiui::GestureState::Failed: {
            if (refreshing_) {
                dragging_ = false;
                break;
            }
            dragging_ = false;
            if (recognizer.state() == uiui::GestureState::Ended && pullDistance_ >= threshold_) {
                beginRefreshing();
            } else {
                setPullDistance(0.0);
            }
            break;
        }
        default:
            break;
    }
}

ipr::Size PullToRefreshView::sizeThatFits(ipr::Size availableSize) const {
    double height = availableSize.height;
    if (content_) {
        height = content_->sizeThatFits(availableSize).height + pullDistance_;
    }
    return {availableSize.width, height};
}

void PullToRefreshView::layoutSubviews() {
    const auto bounds = this->bounds();
    const double width = bounds.size.width;
    const double height = bounds.size.height;
    const double headerHeight = pullDistance_;
    header_->setFrame({0.0, 0.0, width, headerHeight});
    const double spinnerSize = 20.0;
    spinner_->setFrame({14.0, std::max(0.0, (headerHeight - spinnerSize) * 0.5), spinnerSize, spinnerSize});
    label_->setFrame({14.0 + spinnerSize + 8.0, std::max(0.0, (headerHeight - 18.0) * 0.5),
                      std::max(0.0, width - 56.0), 18.0});
    if (content_) {
        content_->setFrame({0.0, headerHeight, width, std::max(0.0, height - headerHeight)});
    }
}

SwipeRowView::SwipeRowView() {
    setClipsToBounds(true);
    actionContainer_ = std::make_shared<uiui::View>();
    actionContainer_->setClipsToBounds(false);
    addSubview(actionContainer_);
}

void SwipeRowView::setContentView(std::shared_ptr<uiui::View> content) {
    if (content_ && content_->superview().get() == this) {
        content_->removeFromSuperview();
    }
    content_ = std::move(content);
    if (content_) {
        insertSubview(content_, 0);
    }
    setNeedsLayout();
}

void SwipeRowView::setActions(std::vector<SwipeAction> actions) {
    actions_ = std::move(actions);
    revealed_ = false;
    revealOffset_ = 0.0;
    rebuildActionButtons();
    setNeedsLayout();
}

void SwipeRowView::setActionWidth(double width) {
    actionWidth_ = std::max(44.0, width);
    layoutActionButtons();
    setNeedsLayout();
}

void SwipeRowView::setRevealed(bool revealed, bool animated) {
    (void)animated;
    const double total = actionTotalWidth();
    const double target = revealed && total > 0.0 ? total : 0.0;
    const bool changed = revealed_ != revealed;
    revealed_ = revealed && total > 0.0;
    setRevealOffset(target, false);
    if (changed && onRevealChanged_) {
        onRevealChanged_(revealed_);
    }
}

void SwipeRowView::setOnRevealChanged(std::function<void(bool)> callback) {
    onRevealChanged_ = std::move(callback);
}

void SwipeRowView::rebuildActionButtons() {
    for (auto &button : actionButtons_) {
        if (button && button->superview() == actionContainer_) {
            button->removeFromSuperview();
        }
    }
    actionButtons_.clear();
    for (size_t index = 0; index < actions_.size(); ++index) {
        auto action = actions_[index];
        auto button = std::make_shared<uiui::Button>(uiui::ButtonType::Custom);
        uiui::ButtonConfiguration config;
        config.style = uiui::ButtonConfiguration::Style::Plain;
        config.title = action.title;
        config.fontSize = 14.0;
        config.cornerRadius = 12.0;
        config.foregroundColor = action.destructive ? uiui::Color::white() : uiui::Color::label();
        config.backgroundColor = action.destructive ? uiui::Color::systemRed() : uiui::Color::systemGray5();
        config.contentInsets = {6.0, 4.0, 6.0, 4.0};
        button->setConfiguration(config);
        button->addAction([this, action](std::shared_ptr<uiui::Control>) {
            setRevealed(false, false);
            if (action.handler) {
                action.handler();
            }
        }, uiui::ControlEvent::TouchUpInside);
        actionButtons_.push_back(button);
        actionContainer_->addSubview(button);
    }
    layoutActionButtons();
}

void SwipeRowView::layoutActionButtons() {
    if (!actionContainer_) {
        return;
    }
    const double height = actionContainer_->bounds().size.height;
    for (size_t index = 0; index < actionButtons_.size(); ++index) {
        actionButtons_[index]->setFrame({actionWidth_ * static_cast<double>(index) + 2.0, 4.0,
                                         std::max(0.0, actionWidth_ - 4.0), std::max(0.0, height - 8.0)});
    }
}

void SwipeRowView::didMoveToWindow() {
    uiui::View::didMoveToWindow();
    installGestureIfNeeded();
}

void SwipeRowView::installGestureIfNeeded() {
    if (gestureInstalled_) {
        return;
    }
    auto self = std::dynamic_pointer_cast<SwipeRowView>(shared_from_this());
    if (!self) {
        return;
    }
    pan_ = std::make_shared<uiui::PanGestureRecognizer>();
    pan_->addTarget(self, &SwipeRowView::handlePan);
    addGestureRecognizer(pan_);
    gestureInstalled_ = true;
}

void SwipeRowView::handlePan(uiui::PanGestureRecognizer &recognizer) {
    auto self = std::static_pointer_cast<uiui::View>(shared_from_this());
    const double total = actionTotalWidth();
    switch (recognizer.state()) {
        case uiui::GestureState::Began: {
            dragging_ = true;
            dragStartOffset_ = revealOffset_;
            break;
        }
        case uiui::GestureState::Changed: {
            if (total <= 0.0) {
                break;
            }
            if (!dragging_) {
                dragging_ = true;
                dragStartOffset_ = revealOffset_;
            }
            const auto translation = recognizer.translationInView(self);
            const double tx = translation ? translation->x : 0.0;
            double target = dragStartOffset_ - tx;
            if (target < 0.0) {
                target *= 0.25;
            } else if (target > total) {
                target = total + (target - total) * 0.25;
            }
            setRevealOffset(target, false);
            break;
        }
        case uiui::GestureState::Ended:
        case uiui::GestureState::Cancelled:
        case uiui::GestureState::Failed: {
            dragging_ = false;
            if (total <= 0.0) {
                setRevealed(false, false);
                break;
            }
            double vx = 0.0;
            if (recognizer.state() == uiui::GestureState::Ended) {
                const auto velocity = recognizer.velocityInView(self);
                vx = velocity ? velocity->x : 0.0;
            }
            bool open = revealOffset_ > total * 0.5;
            if (recognizer.state() == uiui::GestureState::Ended) {
                if (vx < -500.0 && revealOffset_ > 8.0) {
                    open = true;
                } else if (vx > 500.0) {
                    open = false;
                }
            } else {
                open = revealed_;
            }
            setRevealed(open, false);
            break;
        }
        default:
            break;
    }
}

void SwipeRowView::setRevealOffset(double offset, bool notify) {
    const double total = actionTotalWidth();
    if (total <= 0.0) {
        revealOffset_ = 0.0;
    } else {
        revealOffset_ = std::clamp(offset, -10.0, total + 14.0);
    }
    if (notify) {
        const bool open = total > 0.0 && revealOffset_ > total * 0.5;
        if (open != revealed_) {
            revealed_ = open;
            if (onRevealChanged_) {
                onRevealChanged_(revealed_);
            }
        }
    }
    setNeedsLayout();
}

ipr::Size SwipeRowView::sizeThatFits(ipr::Size availableSize) const {
    if (content_) {
        return content_->sizeThatFits(availableSize);
    }
    return {availableSize.width, 56.0};
}

void SwipeRowView::layoutSubviews() {
    const auto bounds = this->bounds();
    const double width = bounds.size.width;
    const double height = bounds.size.height;
    const double total = actionTotalWidth();
    if (content_) {
        content_->setFrame({-revealOffset_, 0.0, width, height});
    }
    actionContainer_->setFrame({width - total + revealOffset_, 0.0, total, height});
    layoutActionButtons();
}

} // namespace momui
