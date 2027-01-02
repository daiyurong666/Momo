#pragma once

#include "Scene/SDFElementLayer.h"
#include "Scene/SDFLayer.h"
#include "UiUi/Animation/SpringState.h"
#include "MotionTokens.h"
#include <memory>

namespace momui {

// Two-lobe droplet blend built on IPR's native SDF smooth-union. The arrow/drop lobe travels
// toward the body and never gets clipped because both elements live in the same SDF field.
class DropletMorph {
    public:
    DropletMorph();

    void setGeometry(ipr::Rect sourceFrame, ipr::Rect targetFrame, double cornerRadius);
    void setProgress(double progress);
    void setMerged(bool merged, bool animated = true);
    void advance(double deltaTime);
    bool isRunning() const {
        return progress_.isRunning();
    }
    double progress() const {
        return progress_.value();
    }
    double smoothness() const;

    std::shared_ptr<ipr::SDFLayer> layer() const {
        return field_;
    }

    private:
    void apply();

    std::shared_ptr<ipr::SDFLayer> field_;
    std::shared_ptr<ipr::SDFElementLayer> sourceLobe_;
    std::shared_ptr<ipr::SDFElementLayer> targetLobe_;
    uiui::SpringState progress_{0.0, motion::slide()};
};

} // namespace momui
