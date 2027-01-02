#pragma once

#include "MotionTokens.h"
#include "UiUi/Animation/SpringState.h"
#include "UiUi/Views/Button/Button.h"
#include "UiUi/Views/Control/Control.h"
#include "UiUi/Views/Label/Label.h"
#include <functional>
#include <memory>
#include <string>

namespace momui {

// Numeric counter with minus/plus controls and a rolling value transition. Rapid programmatic
// changes retarget the in-flight spring from its current value.
class CounterView : public uiui::Control {
    public:
    explicit CounterView(double value = 0.0);

    void setValue(double value, bool animated = true);
    double value() const {
        return value_;
    }
    void setRange(double minimum, double maximum);
    double minimum() const {
        return minimum_;
    }
    double maximum() const {
        return maximum_;
    }
    void setStep(double step);
    double step() const {
        return step_;
    }
    void setFormatter(std::function<std::string(double)> formatter);
    void setDecimals(int decimals);
    void setUseGrouping(bool grouping);
    void setOnValueChanged(std::function<void(double)> callback);
    std::string displayText() const;

    ipr::Size sizeThatFits(ipr::Size availableSize) const override;

    protected:
    void layoutSubviews() override;
    bool advanceAnimations(double timestamp) override;

    private:
    void changeBy(double delta);
    void applyValueToLabels();
    void updateButtons();

    std::shared_ptr<uiui::Button> minusButton_;
    std::shared_ptr<uiui::Button> plusButton_;
    std::shared_ptr<uiui::Label> valueLabel_;
    std::shared_ptr<uiui::Label> outgoingLabel_;
    double value_ = 0.0;
    double minimum_ = -1000000.0;
    double maximum_ = 1000000.0;
    double step_ = 1.0;
    int decimals_ = 0;
    bool grouping_ = false;
    double lastTimestamp_ = 0.0;
    double rollStart_ = 0.0;
    double rollTarget_ = 0.0;
    bool rolling_ = false;
    uiui::SpringState roll_{0.0, motion::hoverY()};
    std::function<std::string(double)> formatter_;
    std::function<void(double)> onValueChanged_;
};

} // namespace momui
