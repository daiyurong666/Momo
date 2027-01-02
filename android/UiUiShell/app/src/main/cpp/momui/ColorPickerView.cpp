#include "ColorPickerView.h"

#include "GlassStyleKit.h"

#include "Scene/GradientLayer.h"
#include <algorithm>
#include <cmath>
#include <cstdio>

namespace momui {

namespace {

ipr::Color toIpr(uiui::Color color) {
    return color.components();
}

void rgbToHsv(float red, float green, float blue, double &hue, double &saturation, double &value) {
    const double r = std::clamp(static_cast<double>(red), 0.0, 1.0);
    const double g = std::clamp(static_cast<double>(green), 0.0, 1.0);
    const double b = std::clamp(static_cast<double>(blue), 0.0, 1.0);
    const double maximum = std::max({r, g, b});
    const double minimum = std::min({r, g, b});
    const double delta = maximum - minimum;
    value = maximum;
    saturation = maximum <= 1e-6 ? 0.0 : delta / maximum;
    if (delta <= 1e-6) {
        return;
    }
    if (maximum == r) {
        hue = 60.0 * std::fmod((g - b) / delta, 6.0);
    } else if (maximum == g) {
        hue = 60.0 * (((b - r) / delta) + 2.0);
    } else {
        hue = 60.0 * (((r - g) / delta) + 4.0);
    }
    if (hue < 0.0) {
        hue += 360.0;
    }
}

uiui::Color hsvToColor(double hue, double saturation, double value, float alpha = 1.0f) {
    double h = std::fmod(hue, 360.0);
    if (h < 0.0) {
        h += 360.0;
    }
    const double s = std::clamp(saturation, 0.0, 1.0);
    const double v = std::clamp(value, 0.0, 1.0);
    const double c = v * s;
    const double x = c * (1.0 - std::fabs(std::fmod(h / 60.0, 2.0) - 1.0));
    const double m = v - c;
    double r = 0.0;
    double g = 0.0;
    double b = 0.0;
    if (h < 60.0) {
        r = c; g = x;
    } else if (h < 120.0) {
        r = x; g = c;
    } else if (h < 180.0) {
        g = c; b = x;
    } else if (h < 240.0) {
        g = x; b = c;
    } else if (h < 300.0) {
        r = x; b = c;
    } else {
        r = c; b = x;
    }
    return uiui::Color(static_cast<float>(r + m), static_cast<float>(g + m),
                       static_cast<float>(b + m), alpha);
}

} // namespace

ColorPickerPad::ColorPickerPad() {
    setClipsToBounds(true);
    whiteGradient_ = std::make_shared<ipr::GradientLayer>();
    whiteGradient_->setType(ipr::GradientType::Axial);
    whiteGradient_->setStartPoint({0.0, 0.0});
    whiteGradient_->setEndPoint({1.0, 0.0});
    whiteGradient_->setColors({ipr::Color{1.0f, 1.0f, 1.0f, 1.0f}, ipr::Color{1.0f, 1.0f, 1.0f, 0.0f}});
    whiteGradient_->setLocations(std::vector<double>{0.0, 1.0});
    whiteGradient_->setAnchorPoint({0.0, 0.0});

    blackGradient_ = std::make_shared<ipr::GradientLayer>();
    blackGradient_->setType(ipr::GradientType::Axial);
    blackGradient_->setStartPoint({0.0, 0.0});
    blackGradient_->setEndPoint({0.0, 1.0});
    blackGradient_->setColors({ipr::Color{0.0f, 0.0f, 0.0f, 0.0f}, ipr::Color{0.0f, 0.0f, 0.0f, 1.0f}});
    blackGradient_->setLocations(std::vector<double>{0.0, 1.0});
    blackGradient_->setAnchorPoint({0.0, 0.0});

    if (layer()) {
        layer()->addSublayer(whiteGradient_);
        layer()->addSublayer(blackGradient_);
    }
    thumb_ = std::make_shared<uiui::View>();
    thumb_->setUserInteractionEnabled(false);
    thumb_->setBackgroundColor(uiui::Color::white());
    addSubview(thumb_);
    setHue(hue_);
}

void ColorPickerPad::setOnChanged(std::function<void(double, double, double)> callback) {
    onChanged_ = std::move(callback);
}

void ColorPickerPad::setHSV(double hue, double saturation, double value) {
    hue_ = std::fmod(hue, 360.0);
    if (hue_ < 0.0) {
        hue_ += 360.0;
    }
    saturation_ = std::clamp(saturation, 0.0, 1.0);
    value_ = std::clamp(value, 0.0, 1.0);
    setBackgroundColor(hsvToColor(hue_, 1.0, 1.0, 1.0f));
    updateThumb();
}

void ColorPickerPad::setHue(double hue) {
    double normalized = std::fmod(hue, 360.0);
    if (normalized < 0.0) {
        normalized += 360.0;
    }
    hue_ = normalized;
    setBackgroundColor(hsvToColor(hue_, 1.0, 1.0, 1.0f));
}

void ColorPickerPad::setSaturationValue(double saturation, double value) {
    saturation_ = std::clamp(saturation, 0.0, 1.0);
    value_ = std::clamp(value, 0.0, 1.0);
    updateThumb();
}

ipr::Size ColorPickerPad::sizeThatFits(ipr::Size availableSize) const {
    return availableSize;
}

void ColorPickerPad::layoutSubviews() {
    const auto bounds = this->bounds();
    const double width = bounds.size.width;
    const double height = bounds.size.height;
    if (whiteGradient_) {
        whiteGradient_->setBounds({0.0, 0.0, width, height});
        whiteGradient_->setPosition({0.0, 0.0});
    }
    if (blackGradient_) {
        blackGradient_->setBounds({0.0, 0.0, width, height});
        blackGradient_->setPosition({0.0, 0.0});
    }
    updateThumb();
}

void ColorPickerPad::updateThumb() {
    if (!thumb_) {
        return;
    }
    const auto bounds = this->bounds();
    const double width = std::max(1.0, bounds.size.width);
    const double height = std::max(1.0, bounds.size.height);
    const double size = 18.0;
    const double x = std::clamp(saturation_ * width - size * 0.5, 0.0, std::max(0.0, width - size));
    const double y = std::clamp((1.0 - value_) * height - size * 0.5, 0.0, std::max(0.0, height - size));
    thumb_->setFrame({x, y, size, size});
}

bool ColorPickerPad::beginTracking(const std::shared_ptr<uiui::Touch> &touch, const uiui::Event &) {
    auto self = std::static_pointer_cast<uiui::View>(shared_from_this());
    auto location = touch ? touch->locationInView(self) : std::nullopt;
    if (!location) {
        return false;
    }
    tracking_ = true;
    updateFromLocation(*location, true);
    return true;
}

bool ColorPickerPad::continueTracking(const std::shared_ptr<uiui::Touch> &touch, const uiui::Event &) {
    if (!tracking_) {
        return false;
    }
    auto self = std::static_pointer_cast<uiui::View>(shared_from_this());
    auto location = touch ? touch->locationInView(self) : std::nullopt;
    if (!location) {
        return false;
    }
    updateFromLocation(*location, true);
    return true;
}

void ColorPickerPad::endTracking(const std::shared_ptr<uiui::Touch> &touch, const uiui::Event &) {
    if (tracking_ && touch) {
        auto self = std::static_pointer_cast<uiui::View>(shared_from_this());
        auto location = touch->locationInView(self);
        if (location) {
            updateFromLocation(*location, true);
        }
    }
    tracking_ = false;
}

void ColorPickerPad::updateFromLocation(const ipr::Point &location, bool notify) {
    const auto bounds = this->bounds();
    const double width = std::max(1.0, bounds.size.width);
    const double height = std::max(1.0, bounds.size.height);
    saturation_ = std::clamp(location.x / width, 0.0, 1.0);
    value_ = 1.0 - std::clamp(location.y / height, 0.0, 1.0);
    updateThumb();
    if (notify) {
        notifyChanged();
    }
}

void ColorPickerPad::notifyChanged() {
    if (onChanged_) {
        onChanged_(hue_, saturation_, value_);
    }
}

ColorWellView::ColorWellView() : uiui::Button(uiui::ButtonType::Custom) {
    addAction([this](std::shared_ptr<uiui::Control>) {
        if (onOpenPicker_) {
            onOpenPicker_();
        }
    }, uiui::ControlEvent::TouchUpInside);
    applyColor();
}

void ColorWellView::setColor(uiui::Color color) {
    color_ = color;
    applyColor();
    if (onColorChanged_) {
        onColorChanged_(color_);
    }
}

void ColorWellView::setCornerRadius(double radius) {
    cornerRadius_ = std::max(0.0, radius);
    applyColor();
}

void ColorWellView::setOnOpenPicker(std::function<void()> callback) {
    onOpenPicker_ = std::move(callback);
}

void ColorWellView::setOnColorChanged(std::function<void(uiui::Color)> callback) {
    onColorChanged_ = std::move(callback);
}

void ColorWellView::applyColor() {
    uiui::ButtonConfiguration config;
    config.style = uiui::ButtonConfiguration::Style::Plain;
    config.backgroundColor = color_;
    config.cornerRadius = cornerRadius_;
    config.contentInsets = {0, 0, 0, 0};
    setConfiguration(config);
}

void ColorWellView::didMoveToWindow() {
    uiui::Button::didMoveToWindow();
    applyColor();
}

ColorPickerView::ColorPickerView() {
    pad_ = std::make_shared<ColorPickerPad>();
    pad_->setOnChanged([this](double hue, double saturation, double value) {
        hue_ = hue;
        saturation_ = saturation;
        brightness_ = value;
        applyHSV(true);
    });
    addSubview(pad_);

    preview_ = std::make_shared<uiui::View>();
    preview_->setUserInteractionEnabled(false);
    addSubview(preview_);

    hexLabel_ = makeLabel("#000000", 13.0, uiui::FontWeight::Medium, uiui::Color::secondaryLabel());
    addSubview(hexLabel_);

    hueSlider_ = std::make_shared<uiui::Slider>();
    hueSlider_->setMinimumValue(0.0f);
    hueSlider_->setMaximumValue(360.0f);
    hueSlider_->setValue(0.0f);
    hueSlider_->setMinimumTrackTintColor(uiui::Color::systemBlue());
    hueSlider_->addAction([this](std::shared_ptr<uiui::Control>) {
        if (updating_ || applyingColor_) {
            return;
        }
        hue_ = std::clamp(static_cast<double>(hueSlider_->value()), 0.0, 360.0);
        pad_->setHue(hue_);
        applyHSV(true);
    }, uiui::ControlEvent::ValueChanged);
    addSubview(hueSlider_);

    double h = 0.0, s = 1.0, v = 1.0;
    const ipr::Color c = toIpr(color_);
    rgbToHsv(c.red, c.green, c.blue, h, s, v);
    hue_ = h;
    saturation_ = s;
    brightness_ = v;
    pad_->setHSV(hue_, saturation_, brightness_);
    applyHSV(false);
}

void ColorPickerView::setOnColorChanged(std::function<void(uiui::Color)> callback) {
    onColorChanged_ = std::move(callback);
}

void ColorPickerView::setColor(uiui::Color color, bool notify) {
    color_ = color;
    const ipr::Color c = toIpr(color_);
    double h = hue_, s = 1.0, v = 1.0;
    rgbToHsv(c.red, c.green, c.blue, h, s, v);
    if (s > 1e-5 || v > 1e-5) {
        hue_ = h;
    }
    saturation_ = s;
    brightness_ = v;
    pad_->setHSV(hue_, saturation_, brightness_);
    applyingColor_ = true;
    hueSlider_->setValue(static_cast<float>(hue_));
    applyingColor_ = false;
    updateLabels();
    if (notify && onColorChanged_) {
        onColorChanged_(color_);
    }
}

void ColorPickerView::applyHSV(bool notify) {
    color_ = hsvToColor(hue_, saturation_, brightness_, toIpr(color_).alpha);
    updateLabels();
    if (notify && onColorChanged_) {
        onColorChanged_(color_);
    }
}

void ColorPickerView::updateLabels() {
    if (preview_) {
        preview_->setBackgroundColor(color_);
    }
    if (hexLabel_) {
        hexLabel_->setText(hexString());
    }
}

std::string ColorPickerView::hexString() const {
    const ipr::Color c = toIpr(color_);
    char buffer[16];
    std::snprintf(buffer, sizeof(buffer), "#%02X%02X%02X",
                  static_cast<int>(std::lround(std::clamp(static_cast<double>(c.red), 0.0, 1.0) * 255.0)),
                  static_cast<int>(std::lround(std::clamp(static_cast<double>(c.green), 0.0, 1.0) * 255.0)),
                  static_cast<int>(std::lround(std::clamp(static_cast<double>(c.blue), 0.0, 1.0) * 255.0)));
    return buffer;
}

ipr::Size ColorPickerView::sizeThatFits(ipr::Size availableSize) const {
    return {availableSize.width, 236.0};
}

void ColorPickerView::layoutSubviews() {
    const auto bounds = this->bounds();
    const double width = bounds.size.width;
    const double height = std::max(120.0, bounds.size.height);
    preview_->setFrame({0.0, 2.0, 36.0, 36.0});
    hexLabel_->setFrame({46.0, 8.0, std::max(0.0, width - 46.0), 24.0});
    const double padTop = 48.0;
    const double sliderHeight = 32.0;
    const double padHeight = std::max(60.0, height - padTop - sliderHeight - 10.0);
    pad_->setFrame({0.0, padTop, width, padHeight});
    hueSlider_->setFrame({0.0, padTop + padHeight + 6.0, width, sliderHeight});
}

} // namespace momui
