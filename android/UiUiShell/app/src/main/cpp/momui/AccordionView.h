#pragma once

#include "GlassStyleKit.h"
#include "MotionTokens.h"
#include "UiUi/Animation/SpringState.h"
#include "UiUi/Views/Button/Button.h"
#include "UiUi/Views/View/View.h"
#include <functional>
#include <memory>
#include <string>

namespace momui {

// Expandable glass accordion item. Content height is measured by sizeThatFits and animated by a
// single SpringState; rapid toggles retarget the same spring without restarting from zero.
class AccordionView : public uiui::View {
    public:
    explicit AccordionView(std::string title = {});

    void setTitle(std::string title);
    void setSubtitle(std::string subtitle);
    void setContentView(std::shared_ptr<uiui::View> content);
    void setExpanded(bool expanded, bool animated = true);
    bool isExpanded() const {
        return expanded_;
    }
    void setCollapsible(bool collapsible);
    bool isCollapsible() const {
        return collapsible_;
    }
    void setCornerRadius(double radius);
    void setOnExpandedChanged(std::function<void(bool)> callback);
    double contentHeight() const {
        return contentHeight_;
    }

    ipr::Size sizeThatFits(ipr::Size availableSize) const override;

    protected:
    void layoutSubviews() override;
    bool advanceAnimations(double timestamp) override;

    private:
    void applyExpansion();
    void measureContent(double width);

    std::shared_ptr<uiui::VisualEffectView> glass_;
    std::shared_ptr<uiui::Button> headerButton_;
    std::shared_ptr<uiui::Label> chevron_;
    std::shared_ptr<uiui::View> clipView_;
    std::shared_ptr<uiui::View> contentView_;
    std::string title_;
    std::string subtitle_;
    bool expanded_ = false;
    bool collapsible_ = true;
    double cornerRadius_ = 18.0;
    double contentHeight_ = 0.0;
    double measuredWidth_ = -1.0;
    double lastTimestamp_ = 0.0;
    uiui::SpringState expansion_{0.0, motion::hoverY()};
    std::function<void(bool)> onExpandedChanged_;
};

} // namespace momui
