#include "GlassEnvironment.h"
#include "GlassRevealView.h"
#include <algorithm>
#include <cmath>

namespace momui {

GlassRevealView::GlassRevealView() {
    setClipsToBounds(false);
    clipView_ = std::make_shared<uiui::View>();
    clipView_->setClipsToBounds(true);
    addSubview(clipView_);
}

void GlassRevealView::setContentView(std::shared_ptr<uiui::View> content) {
    if (contentView_) {
        contentView_->removeFromSuperview();
    }
    contentView_ = std::move(content);
    if (contentView_) {
        contentView_->setClipsToBounds(true);
        clipView_->addSubview(contentView_);
        reveal_.snap(0.0);
        applyReveal();
        setNeedsLayout();
    }
}

void GlassRevealView::setRevealProgress(double progress) {
    reveal_.snap(std::clamp(progress, 0.0, 1.0));
    revealed_ = reveal_.value() >= 0.999;
    applyReveal();
}

void GlassRevealView::setRevealed(bool revealed, bool animated) {
    if (revealed_ == revealed) {
        return;
    }
    revealed_ = revealed;
    const bool instant = !animated || GlassEnvironment::shared().reduceMotion();
    reveal_.setTarget(revealed_ ? 1.0 : 0.0);
    if (instant) {
        reveal_.snap(revealed_ ? 1.0 : 0.0);
        applyReveal();
    } else {
        lastTimestamp_ = 0.0;
        setNeedsAnimationUpdate();
    }
    if (callback_) {
        callback_(revealed_);
    }
}

void GlassRevealView::setOnRevealChanged(std::function<void(bool)> callback) {
    callback_ = std::move(callback);
}

void GlassRevealView::layoutSubviews() {
    const auto bounds = this->bounds();
    clipView_->setFrame({0.0, 0.0, bounds.size.width, bounds.size.height});
    if (contentView_) {
        contentView_->setFrame({0.0, 0.0, bounds.size.width, bounds.size.height});
    }
    applyReveal();
}

bool GlassRevealView::advanceAnimations(double timestamp) {
    const double dt = lastTimestamp_ > 0.0 ? timestamp - lastTimestamp_ : 1.0 / 60.0;
    lastTimestamp_ = timestamp;
    if (dt <= 0.0) {
        return reveal_.isRunning();
    }
    const bool running = reveal_.advance(dt, uiui::SpringTolerance::precise());
    applyReveal();
    return running;
}

void GlassRevealView::applyReveal() {
    const double p = std::clamp(reveal_.value(), 0.0, 1.0);
    const auto bounds = this->bounds();
    clipView_->setFrame({0.0, 0.0, bounds.size.width, bounds.size.height * p});
    if (contentView_) {
        contentView_->setFrame({0.0, 0.0, bounds.size.width, bounds.size.height});
        contentView_->setAlpha(0.35 + 0.65 * p);
    }
}

} // namespace momui
