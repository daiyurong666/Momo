#include "GlassEnvironment.h"
#include "GlassTextSwap.h"
#include <cmath>

namespace momui {

GlassTextSwap::GlassTextSwap() {
    setClipsToBounds(true);
    setUserInteractionEnabled(false);
    currentLabel_ = makeLabel("", 17.0, uiui::FontWeight::Semibold);
    outgoingLabel_ = makeLabel("", 17.0, uiui::FontWeight::Semibold);
    outgoingLabel_->setAlpha(0.0);
    addSubview(currentLabel_);
    addSubview(outgoingLabel_);
}

void GlassTextSwap::setText(const std::string &text, bool animated) {
    if (text == text_) {
        return;
    }
    const bool canAnimate = animated && !GlassEnvironment::shared().reduceMotion() && window() != nullptr;
    if (!canAnimate) {
        text_ = text;
        currentLabel_->setText(text_);
        outgoingLabel_->setText("");
        outgoingLabel_->setAlpha(0.0);
        currentLabel_->setAlpha(1.0);
        progress_.snap(1.0);
        swapping_ = false;
        setNeedsLayout();
        return;
    }
    text_ = text;
    outgoingLabel_->setText(currentLabel_->text());
    outgoingLabel_->setAlpha(1.0);
    currentLabel_->setText(text_);
    currentLabel_->setAlpha(0.0);
    progress_.snap(0.0);
    progress_.setTarget(1.0);
    swapping_ = true;
    lastTimestamp_ = 0.0;
    applyProgress(0.0);
    setNeedsAnimationUpdate();
    setNeedsLayout();
}

void GlassTextSwap::setFont(uiui::Font font) {
    currentLabel_->setFont(font);
    outgoingLabel_->setFont(font);
    setNeedsLayout();
}

void GlassTextSwap::setTextColor(uiui::Color color) {
    currentLabel_->setTextColor(color);
    outgoingLabel_->setTextColor(color);
}

void GlassTextSwap::setTextAlignment(uiui::TextAlignment alignment) {
    currentLabel_->setTextAlignment(alignment);
    outgoingLabel_->setTextAlignment(alignment);
}

ipr::Size GlassTextSwap::sizeThatFits(ipr::Size availableSize) const {
    return currentLabel_->sizeThatFits(availableSize);
}

void GlassTextSwap::layoutSubviews() {
    const auto bounds = this->bounds();
    currentLabel_->setFrame({0.0, 0.0, bounds.size.width, bounds.size.height});
    outgoingLabel_->setFrame({0.0, 0.0, bounds.size.width, bounds.size.height});
}

bool GlassTextSwap::advanceAnimations(double timestamp) {
    if (!swapping_) {
        return false;
    }
    const double dt = lastTimestamp_ > 0.0 ? timestamp - lastTimestamp_ : 1.0 / 60.0;
    lastTimestamp_ = timestamp;
    if (dt > 0.0) {
        progress_.advance(dt, uiui::SpringTolerance::precise());
        applyProgress(progress_.value());
    }
    if (!progress_.isRunning()) {
        swapping_ = false;
        outgoingLabel_->setText("");
        outgoingLabel_->setAlpha(0.0);
        currentLabel_->setAlpha(1.0);
        return false;
    }
    return true;
}

void GlassTextSwap::applyProgress(double progress) {
    const double p = std::clamp(progress, 0.0, 1.0);
    currentLabel_->setAlpha(p);
    outgoingLabel_->setAlpha(1.0 - p);
    const double offset = (1.0 - p) * 8.0;
    currentLabel_->setTransform(ipr::Transform3D::affine(ipr::AffineTransform{1.0, 0.0, 0.0, 1.0, 0.0, offset}));
    outgoingLabel_->setTransform(ipr::Transform3D::affine(ipr::AffineTransform{1.0, 0.0, 0.0, 1.0, 0.0, -offset}));
}

} // namespace momui
