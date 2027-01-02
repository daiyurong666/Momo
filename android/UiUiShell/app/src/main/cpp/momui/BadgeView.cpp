#include "GlassEnvironment.h"
#include "BadgeView.h"
#include <algorithm>
#include <cmath>

namespace momui {

BadgeView::BadgeView(Size size) : size_(size) {
    setClipsToBounds(false);
    glass_ = makeGlassSurface(uiui::GlassEffectStyle::Regular, size_ == Size::Small ? 11.0 : 14.0, false);
    addSubview(glass_);
    auto content = glass_->contentView();
    label_ = makeLabel("", size_ == Size::Small ? 11.0 : 12.0, uiui::FontWeight::Semibold, uiui::Color::label());
    label_->setTextAlignment(uiui::TextAlignment::Center);
    content->addSubview(label_);
    shimmer_ = std::make_shared<uiui::View>();
    shimmer_->setUserInteractionEnabled(false);
    shimmer_->setBackgroundColor(uiui::Color::withWhite(1.0, 0.35));
    shimmer_->setAlpha(0.0);
    content->addSubview(shimmer_);
}

void BadgeView::setText(const std::string &text) {
    text_ = text;
    label_->setText(text_);
    setNeedsLayout();
}

void BadgeView::setTone(uiui::Color tone) {
    tone_ = tone;
    label_->setTextColor(tone_);
    setNeedsLayout();
}

void BadgeView::setFlowText(bool flow) {
    if (flowText_ == flow) {
        return;
    }
    flowText_ = flow;
    if (!flowText_ || GlassEnvironment::shared().reduceMotion()) {
        shimmer_->setAlpha(0.0);
        phase_ = 0.0;
        return;
    }
    phase_ = 0.0;
    setNeedsAnimationUpdate();
}

ipr::Size BadgeView::sizeThatFits(ipr::Size availableSize) const {
    const auto textSize = label_->sizeThatFits(availableSize);
    const double height = size_ == Size::Small ? 22.0 : 28.0;
    const double hPadding = size_ == Size::Small ? 8.0 : 10.0;
    const double width = std::min(availableSize.width, textSize.width + hPadding * 2.0);
    return {width, height};
}

void BadgeView::layoutSubviews() {
    const auto bounds = this->bounds();
    glass_->setFrame({0.0, 0.0, bounds.size.width, bounds.size.height});
    auto content = glass_->contentView();
    const double inset = size_ == Size::Small ? 8.0 : 10.0;
    label_->setFrame({inset, 0.0, std::max(0.0, bounds.size.width - inset * 2.0), bounds.size.height});
    if (flowText_ && !GlassEnvironment::shared().reduceMotion()) {
        const double bandWidth = std::max(12.0, bounds.size.width * 0.28);
        const double x = -bandWidth + (bounds.size.width + bandWidth * 2.0) * phase_;
        shimmer_->setFrame({x, 0.0, bandWidth, bounds.size.height});
        shimmer_->setAlpha(0.55);
    } else {
        shimmer_->setAlpha(0.0);
    }
}

bool BadgeView::advanceAnimations(double timestamp) {
    if (!flowText_ || GlassEnvironment::shared().reduceMotion()) {
        return false;
    }
    // Timestamp-based sweep keeps speed stable across frame rates.
    static constexpr double kCycleSeconds = 1.8;
    phase_ = std::fmod(timestamp / kCycleSeconds, 1.0);
    if (phase_ < 0.0) {
        phase_ += 1.0;
    }
    setNeedsLayout();
    return true;
}

} // namespace momui
