#pragma once

#include "UiUi/Gestures/PanGestureRecognizer/PanGestureRecognizer.h"
#include "UiUi/Views/View/View.h"

#include <algorithm>
#include <cmath>
#include <functional>
#include <memory>

namespace momui {

/** 左缘交互返回只负责手势仲裁与进度，页面几何和最终导航仍由业务状态机负责。 */
class InteractiveEdgeBackController final : public uiui::GestureRecognizerDelegate,
    public std::enable_shared_from_this<InteractiveEdgeBackController> {
public:
    struct Callbacks {
        std::function<bool()> canBegin;
        std::function<void(double)> update;
        std::function<void()> finish;
        std::function<void()> cancel;
    };

    static bool isEdgeOrigin(double x) { return x >= 0.0 && x <= 28.0; }
    static bool shouldFinish(double translationX, double velocityX, double width) {
        return translationX > std::max(72.0, width * 0.30) || velocityX > 750.0;
    }

    static std::shared_ptr<uiui::PanGestureRecognizer> attach(
        const std::shared_ptr<uiui::View> &owner,
        Callbacks callbacks
    ) {
        if (!owner) return nullptr;
        auto controller = std::shared_ptr<InteractiveEdgeBackController>(new InteractiveEdgeBackController());
        controller->owner_ = owner;
        controller->callbacks_ = std::move(callbacks);
        auto pan = std::make_shared<RetainingPanGestureRecognizer>();
        pan->holdTarget(controller);
        pan->addTarget(controller, &InteractiveEdgeBackController::handlePan);
        pan->setDelegate(controller);
        owner->addGestureRecognizer(pan);
        return pan;
    }

    void handlePan(uiui::PanGestureRecognizer &pan) {
        const auto owner = owner_.lock();
        if (!owner) return;
        const auto state = pan.state();
        if (state == uiui::GestureState::Began) {
            active_ = callbacks_.canBegin && callbacks_.canBegin();
            if (active_ && callbacks_.update) callbacks_.update(0.0);
            return;
        }
        if (!active_) return;
        const auto translation = pan.translationInView(owner);
        const auto velocity = pan.velocityInView(owner);
        const double dx = std::max(0.0, translation ? translation->x : 0.0);
        const double vx = velocity ? velocity->x : 0.0;
        const double width = std::max(1.0, owner->bounds().size.width);
        if (state == uiui::GestureState::Changed) {
            if (callbacks_.update) callbacks_.update(std::clamp(dx / width, 0.0, 1.0));
            return;
        }
        active_ = false;
        if (state == uiui::GestureState::Ended && shouldFinish(dx, vx, width)) {
            if (callbacks_.finish) callbacks_.finish();
        } else if (state == uiui::GestureState::Ended || state == uiui::GestureState::Cancelled ||
                   state == uiui::GestureState::Failed) {
            if (callbacks_.cancel) callbacks_.cancel();
        }
    }

    bool gestureRecognizerShouldBegin(const uiui::GestureRecognizer &recognizer) override {
        const auto owner = owner_.lock();
        if (!owner || !callbacks_.canBegin || !callbacks_.canBegin()) return false;
        const auto *pan = dynamic_cast<const uiui::PanGestureRecognizer *>(&recognizer);
        if (!pan) return false;
        const auto location = pan->locationInView(owner);
        const auto velocity = pan->velocityInView(owner);
        if (!location || !isEdgeOrigin(location->x)) return false;
        if (!velocity) return true;
        return velocity->x > 0.0 && std::abs(velocity->x) > std::abs(velocity->y) * 1.15;
    }

private:
    class RetainingPanGestureRecognizer final : public uiui::PanGestureRecognizer {
    public:
        void holdTarget(const std::shared_ptr<InteractiveEdgeBackController> &target) { target_ = target; }
    private:
        std::shared_ptr<InteractiveEdgeBackController> target_;
    };

    InteractiveEdgeBackController() = default;

    std::weak_ptr<uiui::View> owner_;
    Callbacks callbacks_;
    bool active_ = false;
};

} // namespace momui
