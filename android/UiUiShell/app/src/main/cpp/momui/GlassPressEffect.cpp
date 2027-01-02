#include "GlassPressEffect.h"
#include "GlassEnvironment.h"
#include <algorithm>

namespace momui {

void GlassPressEffect::attach(std::shared_ptr<uiui::View> target) {
    target_ = target;
}

void GlassPressEffect::setEnabled(bool enabled) {
    enabled_ = enabled;
    if (!enabled_) {
        reset();
    }
}

void GlassPressEffect::setPressed(bool pressed, double velocity) {
    if (!enabled_) {
        return;
    }
    pressed_ = pressed;
    if (GlassEnvironment::shared().reduceMotion()) {
        contactLight_.reset();
        scale_.snap(kRestScale);
        if (auto target = target_.lock()) {
            target->setTransform(ipr::Transform3D::identity);
            target->setAlpha(pressed_ ? 0.78 : 1.0);
        }
        return;
    }
    contactLight_.setActive(pressed_);
    scale_.setTarget(pressed_ ? kPressedScale : kRestScale);
    if (velocity != 0.0) {
        scale_.setVelocity(velocity);
    }
}

void GlassPressEffect::reset() {
    pressed_ = false;
    contactLight_.reset();
    scale_.snap(kRestScale);
    apply();
    if (auto target = target_.lock()) target->setAlpha(1.0);
}

void GlassPressEffect::advance(double deltaTime) {
    if (deltaTime <= 0.0) {
        return;
    }
    if (GlassEnvironment::shared().reduceMotion()) {
        contactLight_.reset();
        scale_.snap(kRestScale);
        if (auto target = target_.lock()) {
            target->setTransform(ipr::Transform3D::identity);
            target->setAlpha(pressed_ ? 0.78 : 1.0);
        }
        return;
    }
    contactLight_.advance(deltaTime);
    if (!scale_.isRunning()) {
        return;
    }
    scale_.advance(deltaTime, uiui::SpringTolerance::precise());
    apply();
}

void GlassPressEffect::apply() {
    if (auto target = target_.lock()) {
        const double value = scale_.value();
        target->setTransform(ipr::Transform3D::affine(ipr::AffineTransform{value, 0.0, 0.0, value, 0.0, 0.0}));
        const double progress = std::clamp((kRestScale - value) / (kRestScale - kPressedScale), 0.0, 1.0);
        target->setAlpha(1.0 - 0.22 * progress);
    }
}

} // namespace momui
