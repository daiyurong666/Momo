// SpringSheetDrag.h — 第七十轮 UIUi 全局统一：Sheet 拖拽统一由 UiUi SpringState 驱动。
// 设计约束：
// 1. 手势只使用 UiUi PanGestureRecognizer，不手写 touch 状态机；
// 2. 松手/换 detent/关闭都通过 SpringState 保留当前速度做弹簧收敛，不再用 setFrame 直接跳变；
// 3. 只持有 owner/panel 的 weak_ptr，ticker 通过 weak_ptr 回指，面板销毁后自动停表。
#pragma once

#include "UiUi/Animation/SpringState.h"
#include "UiUi/Gestures/PanGestureRecognizer/PanGestureRecognizer.h"
#include "UiUi/Views/View/View.h"
#include "UiUi/Views/VisualEffectView/VisualEffectView.h"

#include <algorithm>
#include <cmath>
#include <functional>
#include <memory>
#include <optional>

namespace momui {

class SpringSheetDrag : public std::enable_shared_from_this<SpringSheetDrag> {
    public:
    // 第七十七轮修订：0=面板停在静止/展开位置（背景遮罩全亮），1=面板完全滑出屏幕（背景遮罩全透明）。
    // 跟手拖动、回弹、detent 切换与下滑/按钮关闭都由同一 Spring 进度回传，调用方据此连续插值遮罩 alpha。
    using DismissProgressHandler = std::function<void(double progress)>;

    struct Options {
        double topHeight = 44.0;
        bool showGrabber = false;
        double dismissDistance = 90.0;
        double dismissVelocity = 620.0;
        double maxUpward = 120.0;
        double upwardResistance = 0.25;
        double response = 0.36;
        double dampingRatio = 0.86;
        DismissProgressHandler onDismissProgress;
    };

    using FrameProvider = std::function<ipr::Rect()>;
    // dy/vy 是手指原始位移与速度；cancelled 为 true 时调用方只能回弹到静止位置。
    using ReleaseHandler = std::function<void(SpringSheetDrag &, double dy, double vy, bool cancelled)>;
    using DismissHandler = std::function<void()>;

    // Centralised shared owner retention: SettingsPageView must not call shared_from_this() directly (BH08).
    static std::shared_ptr<uiui::View> retainOwner(uiui::View *owner) {
        return owner ? owner->shared_from_this() : nullptr;
    }

    static std::shared_ptr<SpringSheetDrag> attach(
        const std::shared_ptr<uiui::View> &owner,
        const std::shared_ptr<uiui::VisualEffectView> &panel,
        FrameProvider restingFrame,
        DismissHandler onDismiss,
        ReleaseHandler onRelease = {}
    ) {
        return attach(owner, panel, std::move(restingFrame), std::move(onDismiss), std::move(onRelease), Options{});
    }

    static std::shared_ptr<SpringSheetDrag> attach(
        const std::shared_ptr<uiui::View> &owner,
        const std::shared_ptr<uiui::VisualEffectView> &panel,
        FrameProvider restingFrame,
        DismissHandler onDismiss,
        ReleaseHandler onRelease,
        Options options
    ) {
        if (!owner || !panel || !restingFrame || !onDismiss) {
            return nullptr;
        }
        auto drag = std::shared_ptr<SpringSheetDrag>(new SpringSheetDrag());
        drag->owner_ = owner;
        drag->panel_ = panel;
        drag->restingFrame_ = std::move(restingFrame);
        drag->onDismiss_ = std::move(onDismiss);
        drag->onRelease_ = std::move(onRelease);
        drag->options_ = options;

        auto dragArea = std::make_shared<uiui::View>();
        dragArea->setBackgroundColor(uiui::Color());
        dragArea->setUserInteractionEnabled(true);
        dragArea->setFrame({0.0, 0.0, panel->bounds().size.width, options.topHeight});
        if (options.showGrabber) {
            auto grabber = std::make_shared<uiui::View>();
            grabber->setBackgroundColor(uiui::Color::tertiaryLabel().withAlphaComponent(0.55f));
            grabber->layer()->setCornerRadius(2.5);
            grabber->setUserInteractionEnabled(false);
            grabber->setFrame({std::max(0.0, (panel->bounds().size.width - 36.0) * 0.5), 8.0, 36.0, 5.0});
            dragArea->addSubview(grabber);
        }
        drag->dragArea_ = dragArea;
        drag->ticker_ = std::make_shared<Ticker>();
        std::weak_ptr<SpringSheetDrag> weakDrag = drag;
        drag->ticker_->setHandler([weakDrag](double timestamp) {
            if (const auto strong = weakDrag.lock()) {
                return strong->advance(timestamp);
            }
            return false;
        });
        drag->ticker_->setUserInteractionEnabled(false);
        drag->ticker_->setFrame({0.0, 0.0, 0.0, 0.0});
        panel->contentView()->addSubview(drag->ticker_);

        auto pan = std::make_shared<RetainingPanGestureRecognizer>();
        pan->holdTarget(drag);
        pan->addTarget(drag, &SpringSheetDrag::handlePan);
        dragArea->addGestureRecognizer(pan);

        panel->contentView()->addSubview(dragArea);
        return drag;
    }

    void handlePan(uiui::PanGestureRecognizer &pan) {
        const auto state = pan.state();
        const auto strongOwner = owner_.lock();
        const auto strongPanel = panel_.lock();
        if (!strongOwner || !strongPanel) {
            return;
        }
        if (state == uiui::GestureState::Began) {
            settling_ = false;
            closing_ = false;
            lastTimestamp_.reset();
            startFrame_ = restingFrame_();
            currentFrame_ = startFrame_;
            offset_.snap(0.0);
            reportProgress(0.0, true);
            return;
        }
        if (state == uiui::GestureState::Changed) {
            const auto translation = pan.translationInView(strongOwner);
            if (!translation) {
                return;
            }
            const double rawY = translation->y;
            const double maxDown = startFrame_.size.height * 0.72;
            const double offset = rawY < 0.0
                ? std::max(-options_.maxUpward, rawY * std::clamp(options_.upwardResistance, 0.0, 1.0))
                : std::min(rawY, maxDown);
            offset_.snap(offset);
            currentFrame_ = {
                startFrame_.origin.x,
                startFrame_.origin.y + offset,
                startFrame_.size.width,
                startFrame_.size.height
            };
            strongPanel->setFrame(currentFrame_);
            reportProgress(offset / std::max(options_.dismissDistance, 1.0));
            return;
        }
        if (state == uiui::GestureState::Ended || state == uiui::GestureState::Cancelled ||
            state == uiui::GestureState::Failed) {
            const auto translation = pan.translationInView(strongOwner);
            const auto velocity = pan.velocityInView(strongOwner);
            const double dy = translation ? translation->y : 0.0;
            const double vy = velocity ? velocity->y : 0.0;
            const bool cancelled =
                state == uiui::GestureState::Cancelled || state == uiui::GestureState::Failed;
            if (onRelease_) {
                onRelease_(*this, dy, vy, cancelled);
                return;
            }
            if (!cancelled &&
                (dy > std::max(options_.dismissDistance, options_.topHeight * 2.2) ||
                 vy > options_.dismissVelocity)) {
                dismissAnimated(vy);
            } else {
                settleToRest(vy);
            }
        }
    }

    // Spring-present a sheet from an off-screen frame (bottom edge) to its resting frame.
    // Keeps the target width/x fixed while y and height spring into place.
    void presentFrom(
        ipr::Rect initial,
        ipr::Rect target,
        double velocity = 0.0,
        std::function<void()> onSettled = {}
    ) {
        const auto strongPanel = panel_.lock();
        if (!strongPanel) {
            return;
        }
        currentFrame_ = initial;
        startFrame_ = target;
        targetFrame_ = target;
        closing_ = false;
        settling_ = true;
        onSettled_ = std::move(onSettled);
        lastTimestamp_.reset();
        lastProgress_ = 0.0;
        reportedProgress_.reset();
        strongPanel->setFrame(initial);
        const uiui::Spring spring =
            uiui::Spring::fromResponse(std::max(options_.response, 0.05), std::clamp(options_.dampingRatio, 0.1, 1.0));
        y_.setSpring(spring);
        y_.snap(initial.origin.y);
        y_.setVelocity(velocity);
        y_.setTarget(target.origin.y);
        height_.setSpring(spring);
        height_.snap(initial.size.height);
        height_.setTarget(target.size.height);
        ticker_->setNeedsAnimationUpdate();
    }

    // Spring-settle back to the caller's current resting frame.
    void settleToRest(
        double velocity = 0.0, std::function<void()> onSettled = {}
    ) {
        settleToFrame(restingFrame_(), false, velocity, std::move(onSettled));
    }

    // Spring-settle to an explicit frame. Detent changes keep the current y velocity.
    void settleToFrame(
        ipr::Rect target,
        bool closeAfter,
        double velocity = 0.0,
        std::function<void()> onSettled = {}
    ) {
        const auto strongPanel = panel_.lock();
        if (!strongPanel) {
            return;
        }
        targetFrame_ = target;
        settleFromY_ = currentFrame_.origin.y;
        settleStartProgress_ = std::clamp(lastProgress_, 0.0, 1.0);
        closing_ = closeAfter;
        onSettled_ = std::move(onSettled);
        settling_ = true;
        lastTimestamp_.reset();
        const uiui::Spring spring =
            uiui::Spring::fromResponse(std::max(options_.response, 0.05), std::clamp(options_.dampingRatio, 0.1, 1.0));
        y_.setSpring(spring);
        y_.snap(currentFrame_.origin.y);
        y_.setVelocity(velocity);
        y_.setTarget(target.origin.y);
        height_.setSpring(spring);
        height_.snap(currentFrame_.size.height);
        height_.setTarget(target.size.height);
        if (!y_.isRunning() && !height_.isRunning()) {
            currentFrame_ = targetFrame_;
            strongPanel->setFrame(currentFrame_);
            settling_ = false;
            reportProgress(closing_ ? 1.0 : 0.0, true);
            if (onSettled_) {
                auto onSettled = std::move(onSettled_);
                onSettled_ = {};
                onSettled();
            }
            if (closing_) {
                closing_ = false;
                if (onDismiss_) {
                    onDismiss_();
                }
            }
            return;
        }
        ticker_->setNeedsAnimationUpdate();
    }

    // Animate the panel out of view, then invoke the dismiss handler once.
    void dismissAnimated(double velocity = 0.0) {
        const auto strongPanel = panel_.lock();
        if (!strongPanel || (closing_ && settling_)) {
            return;
        }
        auto target = restingFrame_();
        target.origin.y = std::max(currentFrame_.origin.y, target.origin.y) + target.size.height + 24.0;
        settleToFrame(target, true, std::max(0.0, velocity));
    }

    bool isDragging() const {
        return dragArea_ && dragArea_->gestureRecognizers().size() > 0 && settling_ == false && !closing_;
    }

    bool isSettling() const {
        return settling_;
    }

    // Stop any running settle/dismiss without invoking the dismiss handler. Used before reopening
    // the same panel in a new sheet state.
    void cancelAnimation() {
        settling_ = false;
        closing_ = false;
        lastTimestamp_.reset();
        onSettled_ = {};
    }

    void setDragEnabled(bool enabled) {
        if (dragArea_) {
            dragArea_->setUserInteractionEnabled(enabled);
        }
    }

    void updateDragAreaWidth(double width) {
        if (dragArea_) {
            dragArea_->setFrame({0.0, 0.0, std::max(0.0, width), options_.topHeight});
        }
    }

    private:
    class Ticker final : public uiui::View {
        public:
        void setHandler(std::function<bool(double)> handler) {
            handler_ = std::move(handler);
        }

        bool advanceAnimations(double timestamp) override {
            return handler_ ? handler_(timestamp) : false;
        }

        private:
        std::function<bool(double)> handler_;
    };

    class RetainingPanGestureRecognizer final : public uiui::PanGestureRecognizer {
        public:
        void holdTarget(const std::shared_ptr<SpringSheetDrag> &target) {
            target_ = target;
        }

        private:
        std::shared_ptr<SpringSheetDrag> target_;
    };

    void reportProgress(double progress, bool force = false) {
        progress = std::clamp(progress, 0.0, 1.0);
        lastProgress_ = progress;
        if (!options_.onDismissProgress) {
            return;
        }
        if (!force && reportedProgress_ && std::abs(progress - *reportedProgress_) < 0.0005) {
            return;
        }
        reportedProgress_ = progress;
        options_.onDismissProgress(progress);
    }

    bool advance(double timestamp) {
        if (!settling_) {
            return false;
        }
        const auto strongPanel = panel_.lock();
        if (!strongPanel) {
            settling_ = false;
            return false;
        }
        if (!std::isfinite(timestamp)) {
            return true;
        }
        double dt = 1.0 / 60.0;
        if (lastTimestamp_) {
            dt = std::clamp(timestamp - *lastTimestamp_, 0.0, 1.0 / 20.0);
        }
        lastTimestamp_ = timestamp;
        const uiui::SpringTolerance tolerance = uiui::SpringTolerance::pixel(2.0);
        const bool yRunning = y_.advance(dt, tolerance);
        const bool heightRunning = height_.advance(dt, tolerance);
        currentFrame_ = {
            targetFrame_.origin.x,
            y_.value(),
            targetFrame_.size.width,
            height_.value()
        };
        strongPanel->setFrame(currentFrame_);
        if (closing_) {
            const double total = targetFrame_.origin.y - settleFromY_;
            const double traveled = std::abs(total) > 1e-6
                ? std::clamp((currentFrame_.origin.y - settleFromY_) / total, 0.0, 1.0)
                : 1.0;
            reportProgress(settleStartProgress_ + (1.0 - settleStartProgress_) * traveled);
        } else {
            const double initial = std::abs(settleFromY_ - targetFrame_.origin.y);
            const double remaining = std::abs(currentFrame_.origin.y - targetFrame_.origin.y);
            const double remainingRatio = initial > 1e-6 ? std::clamp(remaining / initial, 0.0, 1.0) : 0.0;
            reportProgress(settleStartProgress_ * remainingRatio);
        }
        if (!yRunning && !heightRunning) {
            currentFrame_ = targetFrame_;
            strongPanel->setFrame(targetFrame_);
            settling_ = false;
            lastTimestamp_.reset();
            reportProgress(closing_ ? 1.0 : 0.0, true);
            if (onSettled_) {
                auto onSettled = std::move(onSettled_);
                onSettled_ = {};
                onSettled();
            }
            if (closing_) {
                closing_ = false;
                if (onDismiss_) {
                    onDismiss_();
                }
            }
            return false;
        }
        return true;
    }

    std::weak_ptr<uiui::View> owner_;
    std::weak_ptr<uiui::VisualEffectView> panel_;
    std::shared_ptr<uiui::View> dragArea_;
    std::shared_ptr<Ticker> ticker_;
    FrameProvider restingFrame_;
    ReleaseHandler onRelease_;
    DismissHandler onDismiss_;
    std::function<void()> onSettled_;
    Options options_;
    uiui::SpringState offset_{0.0, uiui::Spring::fromResponse(0.36, 0.86)};
    uiui::SpringState y_{0.0, uiui::Spring::fromResponse(0.36, 0.86)};
    uiui::SpringState height_{0.0, uiui::Spring::fromResponse(0.36, 0.86)};
    ipr::Rect startFrame_;
    ipr::Rect currentFrame_;
    ipr::Rect targetFrame_;
    std::optional<double> lastTimestamp_;
    std::optional<double> reportedProgress_;
    double lastProgress_ = 0.0;
    double settleFromY_ = 0.0;
    double settleStartProgress_ = 0.0;
    bool settling_ = false;
    bool closing_ = false;
};

} // namespace momui
