#pragma once

#include "GlassEnvironment.h"
#include "GlassStyleKit.h"
#include "UiUi/Animation/SpringState.h"
#include "MotionTokens.h"
#include "UiUi/Views/View/View.h"
#include <memory>
#include <string>

namespace momui {

// Compact glass badge with optional flow-text highlight sweeping across the label.
class BadgeView : public uiui::View {
    public:
    enum class Size { Small, Medium };

    explicit BadgeView(Size size = Size::Medium);

    void setText(const std::string &text);
    const std::string &text() const {
        return text_;
    }
    void setTone(uiui::Color tone);
    void setFlowText(bool flow);
    bool flowText() const {
        return flowText_;
    }
    Size size() const {
        return size_;
    }

    ipr::Size sizeThatFits(ipr::Size availableSize) const override;

    protected:
    void layoutSubviews() override;
    bool advanceAnimations(double timestamp) override;

    private:
    std::shared_ptr<uiui::VisualEffectView> glass_;
    std::shared_ptr<uiui::Label> label_;
    std::shared_ptr<uiui::View> shimmer_;
    std::string text_;
    Size size_;
    uiui::Color tone_ = uiui::Color::tintColor();
    bool flowText_ = false;
    double phase_ = 0.0;
};

} // namespace momui
