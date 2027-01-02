#pragma once

#include "MotionTokens.h"
#include "UiUi/Animation/SpringState.h"
#include "UiUi/Views/View/View.h"
#include <memory>

namespace momui {

// Glass reveal: content is clipped by a mask that expands from the top edge while the material
// surface fades in. It owns no extra glass backdrop, so it can be placed inside a card.
class GlassRevealView : public uiui::View {
    public:
    GlassRevealView();

    void setContentView(std::shared_ptr<uiui::View> content);
    void setRevealProgress(double progress);
    double revealProgress() const {
        return reveal_.value();
    }
    void setRevealed(bool revealed, bool animated = true);
    bool isRevealed() const {
        return revealed_;
    }

    void setOnRevealChanged(std::function<void(bool)> callback);

    protected:
    void layoutSubviews() override;
    bool advanceAnimations(double timestamp) override;

    private:
    void applyReveal();

    std::shared_ptr<uiui::View> clipView_;
    std::shared_ptr<uiui::View> contentView_;
    uiui::SpringState reveal_{0.0, motion::hoverY()};
    double lastTimestamp_ = 0.0;
    bool revealed_ = false;
    std::function<void(bool)> callback_;
};

} // namespace momui
