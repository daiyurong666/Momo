//
//  Created by MOM on 2027/01/01.
//

#include "UiUi/Controllers/Presentation/PopoverPresentationController.h"
#include "UiUi/Animation/Spring.h"
#include "UiUi/Controllers/Transition/AnimatedTransitioning.h"
#include "UiUi/Controllers/Transition/TransitionContext.h"
#include "UiUi/Controllers/ViewController.h"
#include "UiUi/Views/Control/Control.h"
#include "UiUi/Views/VisualEffectView/VisualEffectView.h"
#include "Path/PathGeometry.h"
#include "Scene/ShapeLayer.h"

#include <algorithm>
#include <cmath>

namespace uiui {

namespace detail {

class PopoverArrowView final : public View {
    public:
    PopoverArrowView() {
        shape_ = std::make_shared<ipr::ShapeLayer>();
        shape_->setName("PopoverArrow");
        shape_->setFills(true);
        layer()->addSublayer(shape_);
        setUserInteractionEnabled(false);
        setClipsToBounds(false);
    }

    void setDirection(PopoverArrowDirection direction) {
        if (direction_ == direction) {
            return;
        }
        direction_ = direction;
        rebuild();
    }

    protected:
    void layoutSubviews() override {
        View::layoutSubviews();
        rebuild();
    }

    void traitCollectionDidChange(const TraitCollection &previous) override {
        View::traitCollectionDidChange(previous);
        applyColor();
    }

    private:
    void rebuild() {
        const auto size = bounds().size;
        const double w = size.width;
        const double h = size.height;
        if (w <= 0.0 || h <= 0.0) {
            shape_->setPath(std::nullopt);
            return;
        }
        ipr::path::Data path;
        switch (direction_) {
            case PopoverArrowDirection::Up:
                path.moveTo({w * 0.5, 0.0});
                path.lineTo({w, h});
                path.lineTo({0.0, h});
                break;
            case PopoverArrowDirection::Down:
                path.moveTo({0.0, 0.0});
                path.lineTo({w, 0.0});
                path.lineTo({w * 0.5, h});
                break;
            case PopoverArrowDirection::Left:
                path.moveTo({0.0, h * 0.5});
                path.lineTo({w, 0.0});
                path.lineTo({w, h});
                break;
            case PopoverArrowDirection::Right:
            default:
                path.moveTo({0.0, 0.0});
                path.lineTo({w, h * 0.5});
                path.lineTo({0.0, h});
                break;
        }
        path.close();
        shape_->setPath(std::move(path));
        applyColor();
    }

    void applyColor() {
        const auto color = Color::secondarySystemBackground().components(traitCollection());
        shape_->setFillColor(color);
    }

    std::shared_ptr<ipr::ShapeLayer> shape_;
    PopoverArrowDirection direction_ = PopoverArrowDirection::Down;
};

class PopoverTransitionAnimator final : public AnimatedTransitioning {
    public:
    PopoverTransitionAnimator(
        std::weak_ptr<PopoverPresentationController> controller,
        bool presenting
    ) : controller_(std::move(controller)), presenting_(presenting) {}

    double transitionDuration(const TransitionContext &) const override {
        return 0.28;
    }

    void animateTransition(const std::shared_ptr<TransitionContext> &context) override {
        auto controller = controller_.lock();
        auto presentedView = controller ? controller->presentedView() : nullptr;
        auto chrome = controller ? controller->chrome_ : nullptr;
        auto arrow = controller ? controller->arrowView_ : nullptr;
        auto overlay = controller ? controller->overlay_ : nullptr;
        const bool presenting = presenting_;
        const double duration = transitionDuration(*context);
        const Spring spring = Spring::fromResponse(0.3, 0.86);

        auto apply = [presentedView, chrome, arrow, overlay](double progress) {
            const double p = std::clamp(progress, 0.0, 1.0);
            if (presentedView) {
                const double scale = 0.96 + 0.04 * p;
                presentedView->setAlpha(p);
                presentedView->setTransform(ipr::Transform3D::affine(
                    ipr::AffineTransform{scale, 0.0, 0.0, scale, 0.0, 0.0}
                ));
            }
            if (chrome) {
                chrome->setAlpha(p);
            }
            if (arrow) {
                arrow->setAlpha(p);
            }
            if (overlay) {
                overlay->setAlpha(p);
            }
        };

        context->animate(duration, [presenting, spring, duration, apply](double fraction) {
            const double fractionClamped = std::clamp(fraction, 0.0, 1.0);
            const double forward = presenting ? fractionClamped : 1.0 - fractionClamped;
            const double progress = std::clamp(spring.value(1.0, forward * duration), 0.0, 1.0);
            apply(progress);
        });
    }

    private:
    std::weak_ptr<PopoverPresentationController> controller_;
    bool presenting_ = true;
};

} // namespace detail

PopoverPresentationController::PopoverPresentationController(
    std::shared_ptr<ViewController> presented,
    std::shared_ptr<ViewController> presenting
) : PresentationController(std::move(presented), std::move(presenting), PresentationStyle::Popover) {}

void PopoverPresentationController::setSourceView(std::shared_ptr<View> sourceView) {
    sourceView_ = sourceView;
}

std::shared_ptr<View> PopoverPresentationController::sourceView() const {
    return sourceView_.lock();
}

void PopoverPresentationController::setSourceRect(ipr::Rect rect) {
    sourceRect_ = rect;
}

ipr::Rect PopoverPresentationController::sourceRect() const {
    if (sourceRect_) {
        return *sourceRect_;
    }
    if (auto view = sourceView_.lock()) {
        return view->bounds();
    }
    return {};
}

void PopoverPresentationController::setPermittedArrowDirections(PopoverArrowDirection directions) {
    if (static_cast<uint32_t>(directions) == 0) {
        directions = PopoverArrowDirection::Any;
    }
    permittedDirections_ = directions;
}

void PopoverPresentationController::setPreferredContentSize(ipr::Size size) {
    preferredContentSize_ = size;
}

void PopoverPresentationController::setCornerRadius(double radius) {
    cornerRadius_ = std::max(0.0, radius);
    if (chrome_) {
        chrome_->setContinuousCornerRadius(cornerRadius_);
    }
}

void PopoverPresentationController::setArrowSize(double width, double height) {
    arrowWidth_ = std::max(4.0, width);
    arrowHeight_ = std::max(2.0, height);
}

void PopoverPresentationController::setDismissOnOutsideTap(bool dismiss) {
    dismissOnOutsideTap_ = dismiss;
}

void PopoverPresentationController::setGlassStyle(GlassEffectStyle style) {
    glassStyle_ = style;
    if (chrome_) {
        chrome_->setEffect(GlassEffect::effectWithStyle(glassStyle_));
    }
}

PopoverPresentationController::ResolvedLayout PopoverPresentationController::resolveLayout() const {
    ResolvedLayout result;
    auto container = containerView();
    if (!container) {
        return result;
    }
    const auto containerBounds = container->bounds();
    const double W = containerBounds.size.width;
    const double H = containerBounds.size.height;
    if (W <= 0.0 || H <= 0.0) {
        return result;
    }

    // Source rect in container coordinates.
    ipr::Rect sourceInContainer{W * 0.5, H * 0.5, 0.0, 0.0};
    if (auto source = sourceView_.lock()) {
        const ipr::Rect local = sourceRect_ ? *sourceRect_ : source->bounds();
        const ipr::Point topLeft{local.origin.x, local.origin.y};
        const ipr::Point bottomRight{local.origin.x + local.size.width, local.origin.y + local.size.height};
        const auto p1 = source->convertPointToView(topLeft, container);
        const auto p2 = source->convertPointToView(bottomRight, container);
        if (p1 && p2) {
            sourceInContainer = {
                std::min(p1->x, p2->x),
                std::min(p1->y, p2->y),
                std::abs(p2->x - p1->x),
                std::abs(p2->y - p1->y)
            };
        }
    }

    ipr::Size preferred{};
    if (preferredContentSize_) {
        preferred = *preferredContentSize_;
    } else if (auto presented = presentedViewController()) {
        preferred = presented->preferredContentSize();
    }
    const double margin = 8.0;
    const double maxW = std::max(0.0, W - margin * 2.0);
    const double maxH = std::max(0.0, H - margin * 2.0);
    double panelW = preferred.width > 0.0 ? preferred.width : 280.0;
    double panelH = preferred.height > 0.0 ? preferred.height : 44.0;
    panelW = std::min(panelW, maxW);
    panelH = std::min(panelH, maxH);

    const double spaceAbove = sourceInContainer.origin.y;
    const double spaceBelow = H - (sourceInContainer.origin.y + sourceInContainer.size.height);
    const double spaceLeft = sourceInContainer.origin.x;
    const double spaceRight = W - (sourceInContainer.origin.x + sourceInContainer.size.width);

    const bool allowUp = popoverDirectionIncludes(permittedDirections_, PopoverArrowDirection::Up);
    const bool allowDown = popoverDirectionIncludes(permittedDirections_, PopoverArrowDirection::Down);
    const bool allowLeft = popoverDirectionIncludes(permittedDirections_, PopoverArrowDirection::Left);
    const bool allowRight = popoverDirectionIncludes(permittedDirections_, PopoverArrowDirection::Right);

    const double needW = panelW + arrowHeight_ + margin;
    const double needH = panelH + arrowHeight_ + margin;
    PopoverArrowDirection chosen = PopoverArrowDirection::Down;
    bool found = false;
    const PopoverArrowDirection order[] = {
        PopoverArrowDirection::Up,
        PopoverArrowDirection::Down,
        PopoverArrowDirection::Left,
        PopoverArrowDirection::Right
    };
    for (auto dir : order) {
        bool allowed = false;
        bool fits = false;
        switch (dir) {
            case PopoverArrowDirection::Up:
                allowed = allowUp;
                fits = spaceBelow >= needH;
                break;
            case PopoverArrowDirection::Down:
                allowed = allowDown;
                fits = spaceAbove >= needH;
                break;
            case PopoverArrowDirection::Left:
                allowed = allowLeft;
                fits = spaceRight >= needW;
                break;
            case PopoverArrowDirection::Right:
                allowed = allowRight;
                fits = spaceLeft >= needW;
                break;
            default:
                break;
        }
        if (allowed && fits) {
            chosen = dir;
            found = true;
            break;
        }
    }
    if (!found) {
        double bestScore = -1.0;
        for (auto dir : order) {
            double score = -1.0;
            switch (dir) {
                case PopoverArrowDirection::Up:
                    score = allowUp ? spaceBelow : -1.0;
                    break;
                case PopoverArrowDirection::Down:
                    score = allowDown ? spaceAbove : -1.0;
                    break;
                case PopoverArrowDirection::Left:
                    score = allowLeft ? spaceRight : -1.0;
                    break;
                case PopoverArrowDirection::Right:
                    score = allowRight ? spaceLeft : -1.0;
                    break;
                default:
                    break;
            }
            if (score > bestScore) {
                bestScore = score;
                chosen = dir;
            }
        }
    }

    const double sourceCenterX = sourceInContainer.origin.x + sourceInContainer.size.width * 0.5;
    const double sourceCenterY = sourceInContainer.origin.y + sourceInContainer.size.height * 0.5;
    double panelX = sourceCenterX - panelW * 0.5;
    double panelY = sourceCenterY - panelH * 0.5;
    switch (chosen) {
        case PopoverArrowDirection::Up:
            panelY = sourceInContainer.origin.y + sourceInContainer.size.height + arrowHeight_;
            break;
        case PopoverArrowDirection::Down:
            panelY = sourceInContainer.origin.y - arrowHeight_ - panelH;
            break;
        case PopoverArrowDirection::Left:
            panelX = sourceInContainer.origin.x + sourceInContainer.size.width + arrowHeight_;
            break;
        case PopoverArrowDirection::Right:
            panelX = sourceInContainer.origin.x - arrowHeight_ - panelW;
            break;
        default:
            break;
    }
    panelX = std::clamp(panelX, margin, std::max(margin, W - margin - panelW));
    panelY = std::clamp(panelY, margin, std::max(margin, H - margin - panelH));
    result.panel = {panelX, panelY, panelW, panelH};
    result.direction = chosen;

    const double cornerInset = std::min(cornerRadius_ + arrowWidth_ * 0.5 + 4.0, panelW * 0.5);
    const double verticalCornerInset = std::min(cornerRadius_ + arrowWidth_ * 0.5 + 4.0, panelH * 0.5);
    if (chosen == PopoverArrowDirection::Up || chosen == PopoverArrowDirection::Down) {
        const double arrowX = std::clamp(
            sourceCenterX,
            panelX + cornerInset,
            std::max(panelX + cornerInset, panelX + panelW - cornerInset)
        );
        const double y = chosen == PopoverArrowDirection::Up
            ? panelY - arrowHeight_
            : panelY + panelH;
        result.arrow = {arrowX - arrowWidth_ * 0.5, y, arrowWidth_, arrowHeight_};
    } else {
        const double arrowY = std::clamp(
            sourceCenterY,
            panelY + verticalCornerInset,
            std::max(panelY + verticalCornerInset, panelY + panelH - verticalCornerInset)
        );
        const double x = chosen == PopoverArrowDirection::Left
            ? panelX - arrowHeight_
            : panelX + panelW;
        result.arrow = {x, arrowY - arrowWidth_ * 0.5, arrowHeight_, arrowWidth_};
    }
    return result;
}

void PopoverPresentationController::applyLayout() {
    const auto container = containerView();
    if (!container) {
        return;
    }
    layout_ = resolveLayout();
    if (chrome_) {
        chrome_->setFrame(layout_.panel);
        chrome_->setContinuousCornerRadius(cornerRadius_);
    }
    if (arrowView_) {
        arrowView_->setFrame(layout_.arrow);
        arrowView_->setDirection(layout_.direction);
    }
    if (auto presented = presentedViewController()) {
        if (auto view = presented->view()) {
            view->setFrame(layout_.panel);
        }
    }
}

ipr::Rect PopoverPresentationController::frameOfPresentedViewInContainerView() const {
    if (containerView()) {
        const auto resolved = resolveLayout();
        if (resolved.panel.size.width > 0.0 && resolved.panel.size.height > 0.0) {
            return resolved.panel;
        }
    }
    return PresentationController::frameOfPresentedViewInContainerView();
}

void PopoverPresentationController::presentationTransitionWillBegin() {
    auto container = containerView();
    if (!container) {
        return;
    }
    const std::shared_ptr<ViewController> presentedController = presentedViewController();
    const std::weak_ptr<ViewController> weakPresented = presentedController;
    if (dismissOnOutsideTap_) {
        auto overlay = std::make_shared<Control>();
        overlay->setBackgroundColor(Color::clear());
        overlay->addAction([weakPresented](std::shared_ptr<Control>) {
            if (auto controller = weakPresented.lock()) {
                controller->dismiss(true);
            }
        }, ControlEvent::TouchUpInside);
        overlay_ = overlay;
        container->insertSubview(overlay_, 0);
    }
    auto chrome = std::make_shared<VisualEffectView>(GlassEffect::effectWithStyle(glassStyle_));
    chrome->setUserInteractionEnabled(false);
    chrome->setContinuousCornerRadius(cornerRadius_);
    chrome_ = chrome;
    container->insertSubview(chrome_, overlay_ ? 1 : 0);

    auto arrow = std::make_shared<detail::PopoverArrowView>();
    arrowView_ = arrow;
    container->insertSubview(arrow, overlay_ ? 2 : 1);

    applyLayout();
}

void PopoverPresentationController::presentationTransitionDidEnd(bool completed) {
    if (completed) {
        return;
    }
    if (auto container = containerView()) {
        if (overlay_) {
            overlay_->removeFromSuperview();
        }
        if (chrome_) {
            chrome_->removeFromSuperview();
        }
        if (arrowView_) {
            arrowView_->removeFromSuperview();
        }
    }
    overlay_.reset();
    chrome_.reset();
    arrowView_.reset();
}

void PopoverPresentationController::dismissalTransitionDidEnd(bool completed) {
    (void)completed;
    if (auto container = containerView()) {
        if (overlay_ && overlay_->superview() == container) {
            overlay_->removeFromSuperview();
        }
        if (chrome_ && chrome_->superview() == container) {
            chrome_->removeFromSuperview();
        }
        if (arrowView_ && arrowView_->superview() == container) {
            arrowView_->removeFromSuperview();
        }
    }
    overlay_.reset();
    chrome_.reset();
    arrowView_.reset();
}

void PopoverPresentationController::containerViewWillLayoutSubviews() {
    applyLayout();
}

std::shared_ptr<AnimatedTransitioning> PopoverPresentationController::preferredAnimationController(bool presenting) {
    return std::make_shared<detail::PopoverTransitionAnimator>(
        std::weak_ptr<PopoverPresentationController>(
            std::static_pointer_cast<PopoverPresentationController>(shared_from_this())
        ),
        presenting
    );
}

} // namespace uiui
