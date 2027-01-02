#include "GlassEnvironment.h"
#include "SlideToConfirmView.h"
#include <algorithm>
#include <cmath>

namespace momui {

SlideToConfirmView::SlideToConfirmView(std::string title) : title_(std::move(title)) {
    setClipsToBounds(false);
    track_ = makeGlassSurface(uiui::GlassEffectStyle::Regular, 22.0, false);
    addSubview(track_);
    auto content = track_->contentView();

    fill_ = std::make_shared<uiui::View>();
    fill_->setBackgroundColor(uiui::Color::tintColor().withAlphaComponent(0.22f));
    fill_->setUserInteractionEnabled(false);
    content->addSubview(fill_);

    titleLabel_ = makeLabel(title_, 15.0, uiui::FontWeight::Semibold, uiui::Color::label());
    titleLabel_->setTextAlignment(uiui::TextAlignment::Center);
    content->addSubview(titleLabel_);

    thumb_ = makeGlassSurface(uiui::GlassEffectStyle::Regular, 18.0, true);
    content->addSubview(thumb_);
    thumbGlyph_ = makeLabel("→", 18.0, uiui::FontWeight::Semibold, uiui::Color::label());
    thumbGlyph_->setTextAlignment(uiui::TextAlignment::Center);
    thumb_->contentView()->addSubview(thumbGlyph_);
    setNeedsLayout();
}

void SlideToConfirmView::setTitle(std::string title) {
    title_ = std::move(title);
    if (state_ == State::Idle || state_ == State::Dragging) {
        titleLabel_->setText(title_);
    }
}

void SlideToConfirmView::setLoadingText(std::string text) {
    loadingText_ = std::move(text);
    if (state_ == State::Pending) {
        titleLabel_->setText(loadingText_);
    }
}

void SlideToConfirmView::setSuccessText(std::string text) {
    successText_ = std::move(text);
    if (state_ == State::Success) {
        titleLabel_->setText(successText_);
    }
}

void SlideToConfirmView::setErrorText(std::string text) {
    errorText_ = std::move(text);
    if (state_ == State::Error) {
        titleLabel_->setText(errorText_);
    }
}

void SlideToConfirmView::setThreshold(double threshold) {
    threshold_ = std::clamp(threshold, 0.1, 1.0);
}

void SlideToConfirmView::setOnConfirm(std::function<void(std::function<void(bool)>)> callback) {
    onConfirm_ = std::move(callback);
}

void SlideToConfirmView::setOnStateChanged(std::function<void(State)> callback) {
    onStateChanged_ = std::move(callback);
}

void SlideToConfirmView::setOnConfirmed(std::function<void()> callback) {
    onConfirmed_ = std::move(callback);
}

void SlideToConfirmView::complete(bool success) {
    if (state_ != State::Pending) {
        return;
    }
    progress_.setTarget(1.0);
    if (!success) {
        setState(State::Error);
        titleLabel_->setText(errorText_);
        return;
    }
    setState(State::Success);
    titleLabel_->setText(successText_);
    if (onConfirmed_) {
        onConfirmed_();
    }
}

void SlideToConfirmView::reset() {
    ++generation_;
    progress_.setTarget(0.0);
    if (GlassEnvironment::shared().reduceMotion()) {
        progress_.snap(0.0);
    }
    setState(State::Idle);
    titleLabel_->setText(title_);
    lastTimestamp_ = 0.0;
    setNeedsAnimationUpdate();
    setNeedsLayout();
}

ipr::Size SlideToConfirmView::sizeThatFits(ipr::Size availableSize) const {
    return {availableSize.width, 52.0};
}

bool SlideToConfirmView::beginTracking(const std::shared_ptr<uiui::Touch> &touch, const uiui::Event &) {
    if (state_ == State::Pending) {
        return false;
    }
    if (state_ == State::Success || state_ == State::Error) {
        reset();
    }
    auto self = std::static_pointer_cast<uiui::View>(shared_from_this());
    auto location = touch ? touch->locationInView(self) : std::nullopt;
    if (!location) {
        return false;
    }
    trackingStartX_ = location->x;
    setState(State::Dragging);
    return true;
}

bool SlideToConfirmView::continueTracking(const std::shared_ptr<uiui::Touch> &touch, const uiui::Event &) {
    if (state_ != State::Dragging) {
        return false;
    }
    auto self = std::static_pointer_cast<uiui::View>(shared_from_this());
    auto location = touch ? touch->locationInView(self) : std::nullopt;
    if (!location) {
        return false;
    }
    const double travel = std::max(1.0, bounds().size.width - 48.0);
    const double raw = (location->x - trackingStartX_) / travel;
    // Rubber band beyond the end: allow a visible overscroll then clamp physically.
    const double clamped = std::clamp(raw, 0.0, 1.0);
    progress_.snap(clamped);
    updateThumb();
    return true;
}

void SlideToConfirmView::endTracking(const std::shared_ptr<uiui::Touch> &, const uiui::Event &) {
    if (state_ != State::Dragging) {
        return;
    }
    if (progress_.value() >= threshold_) {
        progress_.setTarget(1.0);
        setState(State::Pending);
        titleLabel_->setText(loadingText_);
        const uint64_t generation = generation_;
        auto weakSelf = weak_from_this();
        if (onConfirm_) {
            onConfirm_([weakSelf, generation](bool success) {
                auto self = std::static_pointer_cast<SlideToConfirmView>(weakSelf.lock());
                if (self && self->generation_ == generation) {
                    self->complete(success);
                }
            });
        } else {
            complete(true);
        }
    } else {
        progress_.setTarget(0.0);
        setState(State::Idle);
        titleLabel_->setText(title_);
    }
    if (!GlassEnvironment::shared().reduceMotion()) {
        lastTimestamp_ = 0.0;
        setNeedsAnimationUpdate();
    } else {
        progress_.snap(progress_.target());
        updateThumb();
    }
}

void SlideToConfirmView::cancelTracking(const uiui::Event *event) {
    uiui::Control::cancelTracking(event);
    if (state_ == State::Dragging) {
        progress_.setTarget(0.0);
        setState(State::Idle);
        titleLabel_->setText(title_);
    }
}

void SlideToConfirmView::layoutSubviews() {
    const auto bounds = this->bounds();
    track_->setFrame(bounds);
    auto content = track_->contentView();
    fill_->setFrame({0.0, 0.0, bounds.size.width * std::clamp(progress_.value(), 0.0, 1.0), bounds.size.height});
    titleLabel_->setFrame({54.0, 0.0, std::max(0.0, bounds.size.width - 108.0), bounds.size.height});
    const double thumbSize = 44.0;
    thumb_->setContinuousCornerRadius(thumbSize * 0.5);
    thumbGlyph_->setFrame({0.0, 0.0, thumbSize, thumbSize});
    updateThumb();
}

void SlideToConfirmView::updateThumb() {
    const auto bounds = this->bounds();
    const double thumbSize = 44.0;
    const double x = 4.0 + std::max(0.0, bounds.size.width - thumbSize - 8.0) * std::clamp(progress_.value(), 0.0, 1.0);
    thumb_->setFrame({x, (bounds.size.height - thumbSize) * 0.5, thumbSize, thumbSize});
    const double fillWidth = x + thumbSize * 0.5;
    fill_->setFrame({0.0, 0.0, fillWidth, bounds.size.height});
    thumbGlyph_->setText(state_ == State::Pending ? "…" : (state_ == State::Success ? "✓" : (state_ == State::Error ? "!" : "→")));
}

bool SlideToConfirmView::advanceAnimations(double timestamp) {
    if (!progress_.isRunning()) {
        return false;
    }
    const double dt = lastTimestamp_ > 0.0 ? timestamp - lastTimestamp_ : 1.0 / 60.0;
    lastTimestamp_ = timestamp;
    if (dt > 0.0) {
        progress_.advance(dt, uiui::SpringTolerance::precise());
        updateThumb();
    }
    return progress_.isRunning();
}

void SlideToConfirmView::setState(State state) {
    if (state_ == state) {
        return;
    }
    state_ = state;
    if (onStateChanged_) {
        onStateChanged_(state_);
    }
}

void SlideToConfirmView::resetProgress() {
    progress_.snap(0.0);
    updateThumb();
}

} // namespace momui
