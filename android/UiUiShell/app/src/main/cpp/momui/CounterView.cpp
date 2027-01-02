#include "GlassEnvironment.h"
#include "CounterView.h"
#include "GlassStyleKit.h"
#include <algorithm>
#include <cmath>
#include <iomanip>
#include <sstream>

namespace momui {

CounterView::CounterView(double value) : uiui::Control(), value_(value) {
    setClipsToBounds(false);
    minusButton_ = std::make_shared<uiui::Button>(uiui::ButtonType::Custom);
    plusButton_ = std::make_shared<uiui::Button>(uiui::ButtonType::Custom);
    auto configure = [](const std::shared_ptr<uiui::Button> &button, const std::string &title) {
        uiui::ButtonConfiguration config;
        config.title = title;
        config.style = uiui::ButtonConfiguration::Style::Gray;
        config.cornerRadius = 14.0;
        config.fontSize = 18.0;
        button->setConfiguration(config);
    };
    configure(minusButton_, "−");
    configure(plusButton_, "+");
    minusButton_->addAction([this](std::shared_ptr<uiui::Control>) { changeBy(-step_); }, uiui::ControlEvent::TouchUpInside);
    plusButton_->addAction([this](std::shared_ptr<uiui::Control>) { changeBy(step_); }, uiui::ControlEvent::TouchUpInside);
    addSubview(minusButton_);
    addSubview(plusButton_);

    valueLabel_ = makeLabel("", 17.0, uiui::FontWeight::Semibold, uiui::Color::label());
    valueLabel_->setTextAlignment(uiui::TextAlignment::Center);
    valueLabel_->setLineBreakMode(uiui::LineBreakMode::Clipping);
    addSubview(valueLabel_);

    outgoingLabel_ = makeLabel("", 17.0, uiui::FontWeight::Semibold, uiui::Color::secondaryLabel());
    outgoingLabel_->setTextAlignment(uiui::TextAlignment::Center);
    outgoingLabel_->setLineBreakMode(uiui::LineBreakMode::Clipping);
    outgoingLabel_->setAlpha(0.0);
    addSubview(outgoingLabel_);
    roll_.snap(value_);
    applyValueToLabels();
    updateButtons();
    addAction([this](std::shared_ptr<uiui::Control>) { changeBy(step_); }, uiui::ControlEvent::PrimaryActionTriggered);
}

void CounterView::setValue(double value, bool animated) {
    const double clamped = std::clamp(std::isfinite(value) ? value : value_, minimum_, maximum_);
    if (clamped == value_ && !rolling_) {
        return;
    }
    outgoingLabel_->setText(displayText());
    rollStart_ = roll_.value();
    value_ = clamped;
    rollTarget_ = value_;
    roll_.setTarget(rollTarget_);
    if (!animated || GlassEnvironment::shared().reduceMotion()) {
        roll_.snap(rollTarget_);
        rolling_ = false;
        outgoingLabel_->setAlpha(0.0);
    } else {
        rolling_ = true;
        lastTimestamp_ = 0.0;
        setNeedsAnimationUpdate();
    }
    applyValueToLabels();
    updateButtons();
    if (onValueChanged_) {
        onValueChanged_(value_);
    }
}

void CounterView::setRange(double minimum, double maximum) {
    minimum_ = std::min(minimum, maximum);
    maximum_ = std::max(minimum, maximum);
    setValue(value_, false);
    updateButtons();
}

void CounterView::setStep(double step) {
    step_ = std::abs(step) > 0.0 ? std::abs(step) : 1.0;
}

void CounterView::setFormatter(std::function<std::string(double)> formatter) {
    formatter_ = std::move(formatter);
    applyValueToLabels();
}

void CounterView::setDecimals(int decimals) {
    decimals_ = std::clamp(decimals, 0, 6);
    applyValueToLabels();
}

void CounterView::setUseGrouping(bool grouping) {
    grouping_ = grouping;
    applyValueToLabels();
}

void CounterView::setOnValueChanged(std::function<void(double)> callback) {
    onValueChanged_ = std::move(callback);
}

std::string CounterView::displayText() const {
    if (formatter_) {
        return formatter_(value_);
    }
    std::ostringstream stream;
    stream << std::fixed << std::setprecision(decimals_) << value_;
    std::string text = stream.str();
    if (grouping_) {
        const auto dot = text.find('.');
        const size_t end = dot == std::string::npos ? text.size() : dot;
        int count = 0;
        for (int i = static_cast<int>(end) - 1; i > 0; --i) {
            ++count;
            if (count % 3 == 0 && text[static_cast<size_t>(i - 1)] != '-') {
                text.insert(static_cast<size_t>(i), ",");
            }
        }
    }
    return text;
}

ipr::Size CounterView::sizeThatFits(ipr::Size availableSize) const {
    return {std::min(availableSize.width, 168.0), 44.0};
}

void CounterView::layoutSubviews() {
    const auto bounds = this->bounds();
    const double side = 44.0;
    minusButton_->setFrame({0.0, 0.0, side, bounds.size.height});
    plusButton_->setFrame({std::max(0.0, bounds.size.width - side), 0.0, side, bounds.size.height});
    const double labelWidth = std::max(0.0, bounds.size.width - side * 2.0 - 8.0);
    valueLabel_->setFrame({side + 4.0, 0.0, labelWidth, bounds.size.height});
    outgoingLabel_->setFrame({side + 4.0, 0.0, labelWidth, bounds.size.height});
}

bool CounterView::advanceAnimations(double timestamp) {
    if (!rolling_) {
        return false;
    }
    const double dt = lastTimestamp_ > 0.0 ? timestamp - lastTimestamp_ : 1.0 / 60.0;
    lastTimestamp_ = timestamp;
    if (dt > 0.0) {
        roll_.advance(dt, uiui::SpringTolerance::precise());
    }
    const double p = std::clamp((roll_.value() - rollStart_) / std::max(1e-9, rollTarget_ - rollStart_), 0.0, 1.0);
    valueLabel_->setText(displayText());
    valueLabel_->setAlpha(p);
    outgoingLabel_->setAlpha(1.0 - p);
    outgoingLabel_->setTransform(ipr::Transform3D::affine(ipr::AffineTransform{1.0, 0.0, 0.0, 1.0, 0.0, -10.0 * p}));
    valueLabel_->setTransform(ipr::Transform3D::affine(ipr::AffineTransform{1.0, 0.0, 0.0, 1.0, 0.0, 10.0 * (1.0 - p)}));
    if (!roll_.isRunning()) {
        rolling_ = false;
        outgoingLabel_->setAlpha(0.0);
        valueLabel_->setAlpha(1.0);
        valueLabel_->setTransform(ipr::Transform3D::affine(ipr::AffineTransform{1.0, 0.0, 0.0, 1.0, 0.0, 0.0}));
        return false;
    }
    return true;
}

void CounterView::changeBy(double delta) {
    setValue(value_ + delta, true);
}

void CounterView::applyValueToLabels() {
    valueLabel_->setText(displayText());
}

void CounterView::updateButtons() {
    minusButton_->setEnabled(value_ > minimum_ + 1e-9);
    plusButton_->setEnabled(value_ < maximum_ - 1e-9);
}

} // namespace momui
