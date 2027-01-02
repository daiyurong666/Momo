#include "SweepTransitionAnimator.h"
#include "GlassEnvironment.h"
#include "MotionTokens.h"
#include "UiUi/Animation/Spring.h"
#include <algorithm>
#include <cmath>

namespace momui {

void SweepTransitionAnimator::setDirection(SweepDirection direction) {
    direction_ = direction;
}

void SweepTransitionAnimator::setColors(std::vector<uiui::Color> colors) {
    colors_ = std::move(colors);
}

void SweepTransitionAnimator::setDuration(double seconds) {
    duration_ = std::max(0.05, seconds);
}

void SweepTransitionAnimator::setSweepBandFraction(double fraction) {
    bandFraction_ = std::clamp(fraction, 0.2, 1.4);
}

double SweepTransitionAnimator::transitionDuration(const uiui::TransitionContext &context) const {
    if (GlassEnvironment::shared().reduceMotion() || !context.isAnimated()) {
        return 0.0;
    }
    return duration_;
}

void SweepTransitionAnimator::animateTransition(const std::shared_ptr<uiui::TransitionContext> &context) {
    const bool dismissing = context->operation() == uiui::TransitionOperation::Dismiss;
    auto container = context->containerView();
    if (!container) {
        return;
    }
    const double duration = transitionDuration(*context);
    if (colors_.empty()) {
        colors_ = {
            uiui::Color::systemBlue(),
            uiui::Color::systemCyan(),
            uiui::Color::systemPurple(),
            uiui::Color::systemIndigo()
        };
    }
    if (!GlassEnvironment::shared().reduceMotion() && duration > 0.0) {
        auto band = std::make_shared<uiui::View>();
        band->setUserInteractionEnabled(false);
        band->setClipsToBounds(true);
        const auto bounds = container->bounds();
        const bool horizontal = direction_ == SweepDirection::LeftToRight || direction_ == SweepDirection::RightToTop;
        const double thickness = horizontal ? bounds.size.width : bounds.size.height;
        const double sweepLength = thickness * bandFraction_;
        for (size_t i = 0; i < colors_.size(); ++i) {
            auto strip = std::make_shared<uiui::View>();
            strip->setBackgroundColor(colors_[i]);
            strip->setUserInteractionEnabled(false);
            const double part = sweepLength / static_cast<double>(colors_.size());
            if (horizontal) {
                strip->setFrame({static_cast<double>(i) * part, 0.0, part + 1.0, bounds.size.height});
            } else {
                strip->setFrame({0.0, static_cast<double>(i) * part, bounds.size.width, part + 1.0});
            }
            band->addSubview(strip);
        }
        if (dismissing) {
            container->insertSubview(band, 0);
        } else {
            container->addSubview(band);
        }
        retainedBand_ = band;
        bandView_ = band;
    }
    const auto weakContext = std::weak_ptr<uiui::TransitionContext>(context);
    const auto weakSelf = weak_from_this();
    context->animate(duration, [weakSelf, weakContext, dismissing](double fraction) {
        auto self = weakSelf.lock();
        auto current = weakContext.lock();
        if (!self || !current) {
            return;
        }
        self->applyProgress(current, std::clamp(fraction, 0.0, 1.0), dismissing);
    });
}

void SweepTransitionAnimator::applyProgress(
    const std::shared_ptr<uiui::TransitionContext> &context,
    double progress,
    bool dismissing
) {
    if (!context) {
        return;
    }
    const auto fromView = context->viewForKey(uiui::TransitionKey::From);
    const auto toView = context->viewForKey(uiui::TransitionKey::To);
    const double clamped = std::clamp(progress, 0.0, 1.0);
    const double forward = dismissing ? 1.0 - clamped : clamped;
    const double eased = uiui::Spring::fromResponse(0.42, 0.9).value(1.0, forward * 0.42);
    const double p = std::clamp(eased, 0.0, 1.0);
    if (fromView) {
        fromView->setAlpha(dismissing ? 1.0 : 1.0 - p);
    }
    if (toView) {
        toView->setAlpha(dismissing ? 1.0 - p : p);
    }
    if (auto band = bandView_.lock()) {
        auto container = context->containerView();
        if (!container) {
            return;
        }
        const auto bounds = container->bounds();
        const bool horizontal = direction_ == SweepDirection::LeftToRight || direction_ == SweepDirection::RightToTop;
        const double thickness = horizontal ? bounds.size.width : bounds.size.height;
        const double sweepLength = thickness * bandFraction_;
        const double travel = thickness + sweepLength;
        double x = 0.0;
        double y = 0.0;
        if (horizontal) {
            x = -sweepLength + travel * p;
            band->setFrame({x, 0.0, sweepLength, bounds.size.height});
        } else {
            y = -sweepLength + travel * p;
            band->setFrame({0.0, y, bounds.size.width, sweepLength});
        }
        band->setAlpha(std::sin(p * 3.14159265358979323846) > 0.0 ? 1.0 : 0.0);
    }
}

void SweepTransitionAnimator::animationEnded(bool) {
    teardownBand();
}

void SweepTransitionAnimator::teardownBand() {
    if (retainedBand_) {
        retainedBand_->removeFromSuperview();
        retainedBand_.reset();
    }
}

void SweepTransitionAnimator::startInteractiveTransition(const std::shared_ptr<uiui::TransitionContext> &context) {
    interactiveContext_ = context;
    interactiveProgress_ = 0.0;
    if (context) {
        context->pauseInteractiveTransition();
    }
}

void SweepTransitionAnimator::updateInteractiveProgress(double progress) {
    interactiveProgress_ = std::clamp(progress, 0.0, 1.0);
    if (auto context = interactiveContext_.lock()) {
        context->updateInteractiveTransition(interactiveProgress_);
    }
}

void SweepTransitionAnimator::finishInteractive() {
    if (auto context = interactiveContext_.lock()) {
        context->finishInteractiveTransition();
    }
}

void SweepTransitionAnimator::cancelInteractive() {
    if (auto context = interactiveContext_.lock()) {
        context->cancelInteractiveTransition();
    }
}

} // namespace momui
