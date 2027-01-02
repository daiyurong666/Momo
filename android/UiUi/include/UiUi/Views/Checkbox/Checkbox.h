//
//  Created by MOM on 2027/01/01.
//

#pragma once

#include "UiUi/Animation/SpringState.h"
#include "UiUi/Text/Font/Font.h"
#include "UiUi/Views/Control/Control.h"
#include "UiUi/Views/Label/Label.h"
#include <memory>
#include <optional>
#include <string>

namespace ipr {
class ShapeLayer;
}

namespace uiui {

// Three-state checkbox with optional label. The box is drawn without a nested backdrop so it can be
// placed inside glass cards and navigation bars as well as on plain backgrounds.
class Checkbox : public Control {
    public:
    Checkbox();

    ~Checkbox() override;

    bool isChecked() const {
        return checked_;
    }

    // When allowsMixedState is false, setting mixed clears it.
    bool isMixed() const {
        return mixed_;
    }

    bool allowsMixedState() const {
        return allowsMixedState_;
    }

    void setChecked(bool checked, bool animated = false);

    void setMixed(bool mixed, bool animated = false);

    void setAllowsMixedState(bool allows);

    // Box edge length; 24 by default.
    void setBoxSize(double size);

    double boxSize() const {
        return boxSize_;
    }

    const std::optional<Color> &onTintColor() const {
        return onTintColor_;
    }

    // Uses the effective tint color when unset.
    void setOnTintColor(std::optional<Color> color);

    void setTitle(std::string title);

    const std::string &title() const;

    void setTitleFont(Font font);

    void setTitleColor(Color color);

    ipr::Size sizeThatFits(ipr::Size availableSize) const override;

    ControlEvent controlEventsForActionTriggered() const override {
        return ControlEvent::ValueChanged;
    }

    protected:
    void layoutSubviews() override;

    void traitCollectionDidChange(const TraitCollection &previous) override;

    void tintColorDidChange() override;

    void stateDidChange() override;

    bool advanceAnimations(double timestamp) override;

    void sendActionsForEvents(ControlEvent events, const Event *event) override;

    private:
    void buildLayers();
    void applyColors();
    void applyPresentedProgress();
    void updateSpringTarget(bool animated);

    std::shared_ptr<View> boxBorder_;
    std::shared_ptr<View> boxFill_;
    std::shared_ptr<ipr::ShapeLayer> checkLayer_;
    std::shared_ptr<ipr::ShapeLayer> mixedLayer_;
    std::shared_ptr<Label> titleLabel_;

    bool checked_ = false;
    bool mixed_ = false;
    bool allowsMixedState_ = false;
    double boxSize_ = 24.0;
    std::optional<Color> onTintColor_;
    SpringState checkProgress_{0.0, Spring::fromResponse(0.28, 0.78)};
    double lastAnimationTimestamp_ = 0.0;
};

} // namespace uiui
