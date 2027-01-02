#pragma once

#include "GlassOptics.h"
#include <cstdint>
#include <functional>
#include <mutex>
#include <vector>

namespace momui {

// Low-frequency, shared material environment. Adaptive recomputation is time-quantized to 5 Hz
// and suspended while a scroll or animation is active.
class GlassEnvironment {
    public:
    static GlassEnvironment &shared();

    void setOptics(GlassOptics optics);
    GlassOptics optics() const;

    void setReduceMotion(bool reduce);
    bool reduceMotion() const;

    void setReduceTransparency(bool reduce);
    bool reduceTransparency() const;

    void setScrollActive(bool active);
    bool scrollActive() const;

    void setAnimationActive(bool active);
    bool animationActive() const;

    // Returns true when a new adaptive sample was accepted. Samples arriving faster than 0.2s,
    // during scroll, or while an animation is running only refresh the cached value.
    bool submitAmbientSample(double luminance, double saturation, double timestamp);

    GlassOptics effectiveOptics() const;
    uint64_t generation() const;
    double cachedLuminance() const;
    double cachedSaturation() const;

    void addObserver(std::function<void()> observer);
    void notify();

    static constexpr double kMinimumRecomputeInterval = 0.2;

    private:
    GlassEnvironment() = default;

    mutable std::mutex mutex_;
    GlassOptics optics_;
    bool reduceMotion_ = false;
    bool reduceTransparency_ = false;
    bool scrollActive_ = false;
    bool animationActive_ = false;
    double lastRecomputeTimestamp_ = -1.0;
    double luminance_ = 0.5;
    double saturation_ = 0.5;
    uint64_t generation_ = 0;
    std::vector<std::function<void()>> observers_;
};

} // namespace momui
