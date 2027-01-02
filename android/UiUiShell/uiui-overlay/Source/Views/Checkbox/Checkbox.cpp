//
//  Created by MOM on 2027/01/01.
//

#include "UiUi/Views/Checkbox/Checkbox.h"
#include "Path/PathGeometry.h"
#include "Path/PathStroke.h"
#include "Scene/ShapeLayer.h"

#include <algorithm>
#include <cmath>

namespace uiui {

namespace {

bool hasEvent(ControlEvent events, ControlEvent event) {
    return (static_cast<uint32_t>(events) & static_cast<uint32_t>(event)) != 0;
}

ipr::path::Data checkmarkPath(double width, double height) {
    ipr::path::Data path;
    path.moveTo({width * 0.25, height * 0.52});
    path.lineTo({width * 0.43, height * 0.69});
    path.lineTo({width * 0.76, height * 0.32});
    return path;
}

ipr::path::Data dashPath(double width, double height) {
    ipr::path::Data path;
    path.moveTo({width * 0.25, height * 0.5});
    path.lineTo({width * 0.75, height * 0.5});
    return path;
}

} // namespace

Checkbox::Checkbox() {
    setClipsToBounds(false);
    setUserInteractionEnabled(true);
    boxBorder_ = std::make_shared<View>();
    boxFill_ = std::make_shared<View>();
    titleLabel_ = std::make_shared<Label>();
    checkLayer_ = std::make_shared<ipr::ShapeLayer>();
    mixedLayer_ = std::make_shared<ipr::ShapeLayer>();

    boxBorder_->setUserInteractionEnabled(false);
    boxFill_->setUserInteractionEnabled(false);
    titleLabel_->setUserInteractionEnabled(false);

    boxBorder_->setBackgroundColor(Color::separator());
    boxFill_->setBackgroundColor(Color::clear());
    boxBorder_->addSubview(boxFill_);

    checkLayer_->setName("CheckboxCheckmark");
    checkLayer_->setFills(false);
    checkLayer_->setStrokeColor(ipr::Color{1.0f, 1.0f, 1.0f, 1.0f});
    mixedLayer_->setName("CheckboxMixed");
    mixedLayer_->setFills(false);
    mixedLayer_->setStrokeColor(ipr::Color{1.0f, 1.0f, 1.0f, 1.0f});
    boxFill_->layer()->addSublayer(checkLayer_);
    boxFill_->layer()->addSublayer(mixedLayer_);

    titleLabel_->setFont(Font::systemFont(16.0, FontWeight::Regular));
    titleLabel_->setTextColor(Color::label());
    titleLabel_->setNumberOfLines(1);
    titleLabel_->setLineBreakMode(LineBreakMode::TruncatingTail);

    addSubview(boxBorder_);
    addSubview(titleLabel_);

    applyColors();
    applyPresentedProgress();
}

Checkbox::~Checkbox() = default;

void Checkbox::setChecked(bool checked, bool animated) {
    if (checked_ == checked && !mixed_) {
        return;
    }
    checked_ = checked;
    mixed_ = false;
    applyColors();
    updateSpringTarget(animated);
}

void Checkbox::setMixed(bool mixed, bool animated) {
    const bool next = mixed && allowsMixedState_;
    if (mixed_ == next) {
        return;
    }
    if (next && checked_) {
        checked_ = false;
    }
    mixed_ = next;
    applyColors();
    updateSpringTarget(animated);
}

void Checkbox::setAllowsMixedState(bool allows) {
    if (allowsMixedState_ == allows) {
        return;
    }
    allowsMixedState_ = allows;
    if (!allows && mixed_) {
        mixed_ = false;
        applyColors();
        updateSpringTarget(false);
    }
}

void Checkbox::setBoxSize(double size) {
    if (!(size > 0.0) || !std::isfinite(size) || boxSize_ == size) {
        return;
    }
    boxSize_ = size;
    setNeedsLayout();
}

void Checkbox::setOnTintColor(std::optional<Color> color) {
    onTintColor_ = std::move(color);
    applyColors();
}

void Checkbox::setTitle(std::string title) {
    if (titleLabel_->text() == title) {
        return;
    }
    titleLabel_->setText(std::move(title));
    setNeedsLayout();
}

const std::string &Checkbox::title() const {
    return titleLabel_->text();
}

void Checkbox::setTitleFont(Font font) {
    titleLabel_->setFont(std::move(font));
    setNeedsLayout();
}

void Checkbox::setTitleColor(Color color) {
    titleLabel_->setTextColor(color);
}

ipr::Size Checkbox::sizeThatFits(ipr::Size availableSize) const {
    const bool hasTitle = !titleLabel_->text().empty();
    if (!hasTitle) {
        return {boxSize_, boxSize_};
    }
    const double height = std::max(44.0, boxSize_);
    ipr::Size titleSize = titleLabel_->sizeThatFits({std::max(0.0, availableSize.width - boxSize_ - 8.0), height});
    double width = boxSize_ + 8.0 + titleSize.width;
    if (availableSize.width > 0.0) {
        width = std::min(width, availableSize.width);
    }
    return {std::ceil(width), std::ceil(height)};
}

void Checkbox::layoutSubviews() {
    Control::layoutSubviews();
    const auto bounds = this->bounds();
    const double boxY = std::max(0.0, (bounds.size.height - boxSize_) * 0.5);
    boxBorder_->setFrame({0.0, boxY, boxSize_, boxSize_});
    boxBorder_->outermostLayer()->setCornerRadius(boxSize_ * 0.26);
    boxBorder_->setClipsToBounds(true);

    const double borderWidth = std::max(1.5, boxSize_ * 0.065);
    const double inner = std::max(1.0, boxSize_ - borderWidth * 2.0);
    boxFill_->setFrame({borderWidth, borderWidth, inner, inner});
    boxFill_->outermostLayer()->setCornerRadius(inner * 0.22);
    boxFill_->setClipsToBounds(true);

    const double strokeWidth = std::max(1.8, inner * 0.11);
    checkLayer_->setFrame({0.0, 0.0, inner, inner});
    checkLayer_->setPath(checkmarkPath(inner, inner));
    ipr::path::StrokeStyle stroke;
    stroke.width = strokeWidth;
    stroke.join = ipr::path::LineJoin::Round;
    stroke.cap = ipr::path::LineCap::Round;
    checkLayer_->setStroke(stroke);

    mixedLayer_->setFrame({0.0, 0.0, inner, inner});
    mixedLayer_->setPath(dashPath(inner, inner));
    ipr::path::StrokeStyle mixedStroke = stroke;
    mixedStroke.width = std::max(1.8, inner * 0.12);
    mixedLayer_->setStroke(mixedStroke);

    const bool hasTitle = !titleLabel_->text().empty();
    titleLabel_->setHidden(!hasTitle);
    if (hasTitle) {
        const double titleX = boxSize_ + 8.0;
        titleLabel_->setFrame({titleX, 0.0, std::max(0.0, bounds.size.width - titleX), bounds.size.height});
    }
}

void Checkbox::traitCollectionDidChange(const TraitCollection &previous) {
    Control::traitCollectionDidChange(previous);
    applyColors();
}

void Checkbox::tintColorDidChange() {
    Control::tintColorDidChange();
    applyColors();
}

void Checkbox::stateDidChange() {
    setAlpha(isEnabled() ? 1.0 : 0.45);
    if (existingPointerInteraction()) {
        invalidatePointerInteraction();
    }
}

void Checkbox::applyColors() {
    const auto traits = traitCollection();
    const ipr::Color accent = (onTintColor_ ? *onTintColor_ : tintColor()).components(traits);
    const bool active = checked_ || mixed_;
    boxBorder_->setBackgroundColor(active ? Color(accent)
                                          : Color::separator());
    boxFill_->setBackgroundColor(active ? Color(accent)
                                        : Color::clear());
    titleLabel_->setTextColor(Color::label());
    applyPresentedProgress();
}

void Checkbox::applyPresentedProgress() {
    const double progress = std::clamp(checkProgress_.value(), 0.0, 1.0);
    checkLayer_->setOpacity(mixed_ ? 0.0 : progress);
    mixedLayer_->setOpacity(mixed_ ? 1.0 : 0.0);
}

void Checkbox::updateSpringTarget(bool animated) {
    const double target = (checked_ && !mixed_) ? 1.0 : 0.0;
    if (!animated) {
        checkProgress_.snap(target);
        applyPresentedProgress();
        return;
    }
    checkProgress_.setTarget(target);
    lastAnimationTimestamp_ = 0.0;
    setNeedsAnimationUpdate();
}

bool Checkbox::advanceAnimations(double timestamp) {
    if (!std::isfinite(timestamp)) {
        return checkProgress_.isRunning();
    }
    if (!checkProgress_.isRunning()) {
        return false;
    }
    const double dt = lastAnimationTimestamp_ > 0.0 ? std::max(0.0, timestamp - lastAnimationTimestamp_) : 0.0;
    lastAnimationTimestamp_ = timestamp;
    const bool running = checkProgress_.advance(dt, SpringTolerance::precise());
    applyPresentedProgress();
    if (!running) {
        lastAnimationTimestamp_ = 0.0;
    }
    return running;
}

void Checkbox::sendActionsForEvents(ControlEvent events, const Event *event) {
    const bool toggled = isEnabled() && hasEvent(events, ControlEvent::TouchUpInside);
    if (toggled) {
        checked_ = !checked_;
        mixed_ = false;
        applyColors();
        updateSpringTarget(true);
    }
    Control::sendActionsForEvents(events, event);
    if (toggled) {
        Control::sendActionsForEvents(ControlEvent::ValueChanged, event);
    }
}

} // namespace uiui
