#pragma once

#include "UiUi/Colors/Color.h"
#include "UiUi/Events/Event.h"
#include "UiUi/Events/Touch.h"
#include "UiUi/Views/Button/Button.h"
#include "UiUi/Views/Control/Control.h"
#include "UiUi/Views/Label/Label.h"
#include "UiUi/Views/Slider/Slider.h"
#include "UiUi/Views/View/View.h"
#include <functional>
#include <memory>

namespace ipr {
class GradientLayer;
}

namespace momui {

// 饱和度/明度二维取色板：横向为白→透明，纵向为透明→黑，底色为当前色相。
// 使用 IPR GradientLayer 三层合成，不依赖位图资源。
class ColorPickerPad : public uiui::Control {
    public:
    ColorPickerPad();

    void setHSV(double hue, double saturation, double value);
    void setHue(double hue);
    void setSaturationValue(double saturation, double value);
    double hue() const {
        return hue_;
    }
    double saturation() const {
        return saturation_;
    }
    double value() const {
        return value_;
    }
    void setOnChanged(std::function<void(double, double, double)> callback);
    ipr::Size sizeThatFits(ipr::Size availableSize) const override;

    protected:
    bool beginTracking(const std::shared_ptr<uiui::Touch> &touch, const uiui::Event &event) override;
    bool continueTracking(const std::shared_ptr<uiui::Touch> &touch, const uiui::Event &event) override;
    void endTracking(const std::shared_ptr<uiui::Touch> &touch, const uiui::Event &event) override;
    void layoutSubviews() override;

    private:
    void updateFromLocation(const ipr::Point &location, bool notify);
    void updateThumb();
    void notifyChanged();

    std::shared_ptr<ipr::GradientLayer> whiteGradient_;
    std::shared_ptr<ipr::GradientLayer> blackGradient_;
    std::shared_ptr<uiui::View> thumb_;
    double hue_ = 0.0;
    double saturation_ = 1.0;
    double value_ = 1.0;
    bool tracking_ = false;
    std::function<void(double, double, double)> onChanged_;
};

// 颜色井：右上角/工具栏里的小色块，点击后由宿主弹出 ColorPickerView 或自定义面板。
class ColorWellView : public uiui::Button {
    public:
    ColorWellView();

    void setColor(uiui::Color color);
    uiui::Color color() const {
        return color_;
    }
    void setCornerRadius(double radius);
    void setOnOpenPicker(std::function<void()> callback);
    void setOnColorChanged(std::function<void(uiui::Color)> callback);

    protected:
    void didMoveToWindow() override;

    private:
    void applyColor();

    uiui::Color color_;
    double cornerRadius_ = 16.0;
    bool actionsInstalled_ = false;
    std::function<void()> onOpenPicker_;
    std::function<void(uiui::Color)> onColorChanged_;
};

// HSV 取色器：二维取色板 + 色相滑杆 + 预览色块 + 十六进制文本。
class ColorPickerView : public uiui::View {
    public:
    ColorPickerView();

    void setColor(uiui::Color color, bool notify = false);
    uiui::Color color() const {
        return color_;
    }
    double hue() const {
        return hue_;
    }
    double saturation() const {
        return saturation_;
    }
    double brightness() const {
        return brightness_;
    }
    std::string hexString() const;
    void setOnColorChanged(std::function<void(uiui::Color)> callback);

    ipr::Size sizeThatFits(ipr::Size availableSize) const override;

    protected:
    void layoutSubviews() override;

    private:
    void applyHSV(bool notify);
    void updateLabels();

    std::shared_ptr<ColorPickerPad> pad_;
    std::shared_ptr<uiui::Slider> hueSlider_;
    std::shared_ptr<uiui::View> preview_;
    std::shared_ptr<uiui::Label> hexLabel_;
    uiui::Color color_{0.04f, 0.52f, 1.0f, 1.0f};
    double hue_ = 0.0;
    double saturation_ = 1.0;
    double brightness_ = 1.0;
    bool updating_ = false;
    bool applyingColor_ = false;
    std::function<void(uiui::Color)> onColorChanged_;
};

} // namespace momui
