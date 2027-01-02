#include "DropletMorph.h"
#include <algorithm>
#include <cmath>

namespace momui {

DropletMorph::DropletMorph() {
    field_ = std::make_shared<ipr::SDFLayer>();
    sourceLobe_ = std::make_shared<ipr::SDFElementLayer>();
    targetLobe_ = std::make_shared<ipr::SDFElementLayer>();
    sourceLobe_->setOperation(ipr::SDFElementOperation::Union);
    targetLobe_->setOperation(ipr::SDFElementOperation::Union);
    field_->addSublayer(sourceLobe_);
    field_->addSublayer(targetLobe_);
    field_->setSmoothness(0.0);
}

void DropletMorph::setGeometry(ipr::Rect sourceFrame, ipr::Rect targetFrame, double cornerRadius) {
    sourceLobe_->setFrame(sourceFrame);
    targetLobe_->setFrame(targetFrame);
    const double radius = std::max(0.0, cornerRadius);
    sourceLobe_->setCornerRadius(radius);
    sourceLobe_->setCornerCurve(ipr::CornerCurve::Continuous);
    targetLobe_->setCornerRadius(radius);
    targetLobe_->setCornerCurve(ipr::CornerCurve::Continuous);
    apply();
}

void DropletMorph::setProgress(double progress) {
    progress_.snap(std::clamp(progress, 0.0, 1.0));
    apply();
}

void DropletMorph::setMerged(bool merged, bool animated) {
    progress_.setTarget(merged ? 1.0 : 0.0);
    if (!animated) {
        progress_.snap(merged ? 1.0 : 0.0);
    }
    apply();
}

void DropletMorph::advance(double deltaTime) {
    if (deltaTime <= 0.0 || !progress_.isRunning()) {
        return;
    }
    progress_.advance(deltaTime, uiui::SpringTolerance::precise());
    apply();
}

double DropletMorph::smoothness() const {
    return field_->smoothness();
}

void DropletMorph::apply() {
    const double p = std::clamp(progress_.value(), 0.0, 1.0);
    // Smooth union blend width in points. At p=0 lobes are distinct, at p=1 they fuse.
    field_->setSmoothness(34.0 * std::sin(p * 3.14159265358979323846));
    sourceLobe_->setOpacity(std::clamp(1.0 - p * 0.85, 0.0, 1.0));
    targetLobe_->setOpacity(1.0);
}

} // namespace momui
