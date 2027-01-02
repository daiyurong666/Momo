//
//  Created by MOM on 2027/01/01.
//

#pragma once

#include "UiUi/Controllers/Presentation/PresentationController.h"
#include "UiUi/VisualEffects/GlassEffect.h"
#include <memory>
#include <optional>

namespace uiui {

class Control;
class VisualEffectView;

enum class PopoverArrowDirection : uint32_t {
    Up = 1 << 0,
    Down = 1 << 1,
    Left = 1 << 2,
    Right = 1 << 3,
    Any = Up | Down | Left | Right
};

constexpr PopoverArrowDirection operator|(PopoverArrowDirection a, PopoverArrowDirection b) {
    return static_cast<PopoverArrowDirection>(static_cast<uint32_t>(a) | static_cast<uint32_t>(b));
}

constexpr bool popoverDirectionIncludes(PopoverArrowDirection set, PopoverArrowDirection value) {
    return (static_cast<uint32_t>(set) & static_cast<uint32_t>(value)) != 0;
}

namespace detail {
class PopoverArrowView;
class PopoverTransitionAnimator;
}

// Anchored glass popover. Add it through `presented.setModalPresentationStyle(PresentationStyle::Popover)`
// and configure `presented.popoverPresentationController()` before calling present(). The chrome draws
// the glass panel and arrow; the presented view is laid out over the panel and should stay transparent.
class PopoverPresentationController final : public PresentationController {
    public:
    PopoverPresentationController(
        std::shared_ptr<ViewController> presented,
        std::shared_ptr<ViewController> presenting
    );

    void setSourceView(std::shared_ptr<View> sourceView);
    std::shared_ptr<View> sourceView() const;

    // Rect in sourceView's bounds coordinates. Defaults to sourceView's bounds.
    void setSourceRect(ipr::Rect rect);
    ipr::Rect sourceRect() const;

    void setPermittedArrowDirections(PopoverArrowDirection directions);
    PopoverArrowDirection permittedArrowDirections() const {
        return permittedDirections_;
    }

    // Overrides the presented controller's preferredContentSize when set.
    void setPreferredContentSize(ipr::Size size);

    void setCornerRadius(double radius);
    void setArrowSize(double width, double height);
    void setDismissOnOutsideTap(bool dismiss);
    void setGlassStyle(GlassEffectStyle style);

    ipr::Rect frameOfPresentedViewInContainerView() const override;

    std::shared_ptr<AnimatedTransitioning> preferredAnimationController(bool presenting) override;

    void presentationTransitionWillBegin() override;
    void presentationTransitionDidEnd(bool completed) override;
    void dismissalTransitionDidEnd(bool completed) override;
    void containerViewWillLayoutSubviews() override;

    private:
    friend class detail::PopoverTransitionAnimator;

    struct ResolvedLayout {
        ipr::Rect panel;
        ipr::Rect arrow;
        PopoverArrowDirection direction = PopoverArrowDirection::Down;
    };

    ResolvedLayout resolveLayout() const;
    void applyLayout();

    std::weak_ptr<View> sourceView_;
    std::optional<ipr::Rect> sourceRect_;
    PopoverArrowDirection permittedDirections_ = PopoverArrowDirection::Any;
    std::optional<ipr::Size> preferredContentSize_;
    double cornerRadius_ = 18.0;
    double arrowWidth_ = 14.0;
    double arrowHeight_ = 7.0;
    bool dismissOnOutsideTap_ = true;
    GlassEffectStyle glassStyle_ = GlassEffectStyle::Regular;

    std::shared_ptr<VisualEffectView> chrome_;
    std::shared_ptr<detail::PopoverArrowView> arrowView_;
    std::shared_ptr<Control> overlay_;
    ResolvedLayout layout_{};
};

} // namespace uiui
