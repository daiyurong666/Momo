#include "GlassPullStretch.h"
#include <algorithm>
#include <cmath>

namespace momui {

void GlassPullStretch::attach(std::shared_ptr<uiui::View> target) {
    target_ = target;
}

void GlassPullStretch::setPull(double dx, double dy) {
    if (!std::isfinite(dx)) {
        dx = 0.0;
    }
    if (!std::isfinite(dy)) {
        dy = 0.0;
    }
    const double rubber = kRubberBandCoefficient;
    const double limit = 160.0;
    const double nx = std::clamp(dx * rubber, -limit, limit);
    const double ny = std::clamp(dy * rubber, -limit, limit);
    x_.snap(nx);
    y_.snap(ny);
    apply();
}

void GlassPullStretch::release(double velocityX, double velocityY) {
    x_.setVelocity(velocityX);
    y_.setVelocity(velocityY);
    x_.setTarget(0.0);
    y_.setTarget(0.0);
}

void GlassPullStretch::reset() {
    x_.snap(0.0);
    y_.snap(0.0);
    apply();
}

void GlassPullStretch::advance(double deltaTime) {
    if (deltaTime <= 0.0 || !isRunning()) {
        return;
    }
    x_.advance(deltaTime, uiui::SpringTolerance::precise());
    y_.advance(deltaTime, uiui::SpringTolerance::precise());
    apply();
}

void GlassPullStretch::apply() {
    auto target = target_.lock();
    if (!target) {
        return;
    }
    const double px = x_.value();
    const double py = y_.value();
    const double sx = 1.0 + std::clamp(std::abs(px) / 600.0, 0.0, kMaxStretch);
    const double sy = 1.0 - std::clamp(std::abs(px) / 900.0, 0.0, kMaxStretch * 0.5);
    const double tx = 1.0 + std::clamp(std::abs(py) / 600.0, 0.0, kMaxStretch);
    const double ty = 1.0 - std::clamp(std::abs(py) / 900.0, 0.0, kMaxStretch * 0.5);
    target->setTransform(ipr::Transform3D::affine(ipr::AffineTransform{
        sx * tx, 0.0, 0.0, sy * ty, px, py
    }));
}

} // namespace momui
