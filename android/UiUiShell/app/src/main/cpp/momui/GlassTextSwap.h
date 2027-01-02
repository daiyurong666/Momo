#pragma once

#include "GlassStyleKit.h"
#include "MotionTokens.h"
#include "UiUi/Animation/SpringState.h"
#include "UiUi/Views/View/View.h"
#include <memory>
#include <string>

namespace momui {

// Cross-fades an outgoing and incoming label when a glass caption changes. The outgoing label
// lifts and fades while the incoming label rises from below using the hoverY spring.
class GlassTextSwap : public uiui::View {
    public:
    GlassTextSwap();

    void setText(const std::string &text, bool animated = true);
    const std::string &text() const {
        return text_;
    }

    void setFont(uiui::Font font);
    void setTextColor(uiui::Color color);
    void setTextAlignment(uiui::TextAlignment alignment);
    ipr::Size sizeThatFits(ipr::Size availableSize) const override;

    protected:
    void layoutSubviews() override;
    bool advanceAnimations(double timestamp) override;

    private:
    void applyProgress(double progress);

    std::shared_ptr<uiui::Label> currentLabel_;
    std::shared_ptr<uiui::Label> outgoingLabel_;
    std::string text_;
    uiui::SpringState progress_{1.0, motion::hoverY()};
    double lastTimestamp_ = 0.0;
    bool swapping_ = false;
};

} // namespace momui
