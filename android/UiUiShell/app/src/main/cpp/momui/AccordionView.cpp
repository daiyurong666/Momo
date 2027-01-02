#include "GlassEnvironment.h"
#include "AccordionView.h"
#include <algorithm>
#include <cmath>

namespace momui {

AccordionView::AccordionView(std::string title) : title_(std::move(title)) {
    setClipsToBounds(false);
    glass_ = makeGlassSurface(uiui::GlassEffectStyle::Regular, cornerRadius_, false);
    addSubview(glass_);
    auto content = glass_->contentView();

    headerButton_ = std::make_shared<uiui::Button>(uiui::ButtonType::Custom);
    uiui::ButtonConfiguration config;
    config.title = title_;
    config.style = uiui::ButtonConfiguration::Style::Plain;
    config.fontSize = 16.0;
    config.titleAlignment = uiui::ButtonTitleAlignment::Leading;
    config.foregroundColor = uiui::Color::label();
    headerButton_->setConfiguration(config);
    headerButton_->addAction([this](std::shared_ptr<uiui::Control>) {
        if (!collapsible_ && expanded_) {
            return;
        }
        setExpanded(!expanded_, true);
    }, uiui::ControlEvent::TouchUpInside);
    content->addSubview(headerButton_);

    chevron_ = makeLabel("⌄", 16.0, uiui::FontWeight::Semibold, uiui::Color::secondaryLabel());
    chevron_->setTextAlignment(uiui::TextAlignment::Center);
    content->addSubview(chevron_);

    clipView_ = std::make_shared<uiui::View>();
    clipView_->setClipsToBounds(true);
    content->addSubview(clipView_);
}

void AccordionView::setTitle(std::string title) {
    title_ = std::move(title);
    auto config = headerButton_->configuration().value_or(uiui::ButtonConfiguration{});
    config.title = title_;
    headerButton_->setConfiguration(config);
}

void AccordionView::setSubtitle(std::string subtitle) {
    subtitle_ = std::move(subtitle);
    auto config = headerButton_->configuration().value_or(uiui::ButtonConfiguration{});
    config.subtitle = subtitle_;
    headerButton_->setConfiguration(config);
}

void AccordionView::setContentView(std::shared_ptr<uiui::View> content) {
    if (contentView_) {
        contentView_->removeFromSuperview();
    }
    contentView_ = std::move(content);
    if (contentView_) {
        clipView_->addSubview(contentView_);
    }
    measuredWidth_ = -1.0;
    setNeedsLayout();
}

void AccordionView::setExpanded(bool expanded, bool animated) {
    if (!collapsible_ && !expanded) {
        return;
    }
    if (expanded_ == expanded) {
        return;
    }
    expanded_ = expanded;
    expansion_.setTarget(expanded_ ? 1.0 : 0.0);
    if (!animated || GlassEnvironment::shared().reduceMotion()) {
        expansion_.snap(expanded_ ? 1.0 : 0.0);
        applyExpansion();
    } else {
        lastTimestamp_ = 0.0;
        setNeedsAnimationUpdate();
    }
    setNeedsLayout();
    if (onExpandedChanged_) {
        onExpandedChanged_(expanded_);
    }
}

void AccordionView::setCollapsible(bool collapsible) {
    collapsible_ = collapsible;
}

void AccordionView::setCornerRadius(double radius) {
    cornerRadius_ = std::max(0.0, radius);
    glass_->setContinuousCornerRadius(cornerRadius_);
}

void AccordionView::setOnExpandedChanged(std::function<void(bool)> callback) {
    onExpandedChanged_ = std::move(callback);
}

ipr::Size AccordionView::sizeThatFits(ipr::Size availableSize) const {
    double height = 48.0;
    if (contentView_) {
        auto measured = contentView_->sizeThatFits({availableSize.width - 24.0, availableSize.height});
        height += measured.height * std::clamp(expansion_.value(), 0.0, 1.0);
    }
    return {availableSize.width, height};
}

void AccordionView::layoutSubviews() {
    const auto bounds = this->bounds();
    glass_->setFrame(bounds);
    auto content = glass_->contentView();
    headerButton_->setFrame({8.0, 0.0, std::max(0.0, bounds.size.width - 52.0), 48.0});
    chevron_->setFrame({bounds.size.width - 40.0, 0.0, 28.0, 48.0});
    measureContent(bounds.size.width);
    const double clipHeight = contentHeight_ * std::clamp(expansion_.value(), 0.0, 1.0);
    clipView_->setFrame({12.0, 48.0, std::max(0.0, bounds.size.width - 24.0), clipHeight});
    if (contentView_) {
        contentView_->setFrame({0.0, 0.0, std::max(0.0, bounds.size.width - 24.0), contentHeight_});
    }
    clipView_->setHidden(clipHeight <= 0.5);
    const double rotation = expanded_ ? 3.14159265358979323846 : 0.0;
    chevron_->setTransform(ipr::Transform3D::affine(ipr::AffineTransform{
        std::cos(rotation), std::sin(rotation), -std::sin(rotation), std::cos(rotation), 0.0, 0.0
    }));
}

bool AccordionView::advanceAnimations(double timestamp) {
    if (!expansion_.isRunning()) {
        return false;
    }
    const double dt = lastTimestamp_ > 0.0 ? timestamp - lastTimestamp_ : 1.0 / 60.0;
    lastTimestamp_ = timestamp;
    if (dt > 0.0) {
        expansion_.advance(dt, uiui::SpringTolerance::precise());
        applyExpansion();
    }
    return expansion_.isRunning();
}

void AccordionView::applyExpansion() {
    setNeedsLayout();
}

void AccordionView::measureContent(double width) {
    if (!contentView_ || width <= 0.0) {
        return;
    }
    if (std::abs(width - measuredWidth_) < 0.5 && contentHeight_ > 0.0) {
        return;
    }
    measuredWidth_ = width;
    contentHeight_ = contentView_->sizeThatFits({std::max(0.0, width - 24.0), 10000.0}).height;
}

} // namespace momui
