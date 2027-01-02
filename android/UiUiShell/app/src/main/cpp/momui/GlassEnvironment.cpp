#include "GlassEnvironment.h"
#include <algorithm>
#include <cmath>

namespace momui {

GlassEnvironment &GlassEnvironment::shared() {
    static GlassEnvironment environment;
    return environment;
}

void GlassEnvironment::setOptics(GlassOptics optics) {
    {
        std::lock_guard<std::mutex> lock(mutex_);
        optics_ = optics;
        ++generation_;
    }
    notify();
}

GlassOptics GlassEnvironment::optics() const {
    std::lock_guard<std::mutex> lock(mutex_);
    return optics_;
}

void GlassEnvironment::setReduceMotion(bool reduce) {
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (reduceMotion_ == reduce) {
            return;
        }
        reduceMotion_ = reduce;
        ++generation_;
    }
    notify();
}

bool GlassEnvironment::reduceMotion() const {
    std::lock_guard<std::mutex> lock(mutex_);
    return reduceMotion_;
}

void GlassEnvironment::setReduceTransparency(bool reduce) {
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (reduceTransparency_ == reduce) {
            return;
        }
        reduceTransparency_ = reduce;
        ++generation_;
    }
    notify();
}

bool GlassEnvironment::reduceTransparency() const {
    std::lock_guard<std::mutex> lock(mutex_);
    return reduceTransparency_;
}

void GlassEnvironment::setScrollActive(bool active) {
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (scrollActive_ == active) {
            return;
        }
        scrollActive_ = active;
        ++generation_;
    }
    notify();
}

bool GlassEnvironment::scrollActive() const {
    std::lock_guard<std::mutex> lock(mutex_);
    return scrollActive_;
}

void GlassEnvironment::setAnimationActive(bool active) {
    {
        std::lock_guard<std::mutex> lock(mutex_);
        animationActive_ = active;
    }
}

bool GlassEnvironment::animationActive() const {
    std::lock_guard<std::mutex> lock(mutex_);
    return animationActive_;
}

bool GlassEnvironment::submitAmbientSample(double luminance, double saturation, double timestamp) {
    bool accepted = false;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        luminance_ = std::clamp(std::isfinite(luminance) ? luminance : 0.5, 0.0, 1.0);
        saturation_ = std::clamp(std::isfinite(saturation) ? saturation : 0.5, 0.0, 1.0);
        if (!scrollActive_ && !animationActive_ && std::isfinite(timestamp) &&
            (lastRecomputeTimestamp_ < 0.0 || timestamp - lastRecomputeTimestamp_ >= kMinimumRecomputeInterval)) {
            lastRecomputeTimestamp_ = timestamp;
            ++generation_;
            accepted = true;
        }
    }
    if (accepted) {
        notify();
    }
    return accepted;
}

GlassOptics GlassEnvironment::effectiveOptics() const {
    std::lock_guard<std::mutex> lock(mutex_);
    GlassOptics result = optics_;
    // Low-frequency luminance adaptation: brighter backdrops need slightly more rim and less blur
    // so the lens contour remains readable without changing the material family.
    const double lightBias = (luminance_ - 0.5) * 0.12;
    result.rimIntensity = std::clamp(result.rimIntensity + (lightBias > 0.0 ? lightBias : 0.0), 0.0, 0.8);
    result.topReflection = std::clamp(result.topReflection + (lightBias > 0.0 ? lightBias * 0.5 : 0.0), 0.0, 0.6);
    if (saturation_ < 0.2) {
        result.dispersion *= 0.5;
    }
    return result;
}

uint64_t GlassEnvironment::generation() const {
    std::lock_guard<std::mutex> lock(mutex_);
    return generation_;
}

double GlassEnvironment::cachedLuminance() const {
    std::lock_guard<std::mutex> lock(mutex_);
    return luminance_;
}

double GlassEnvironment::cachedSaturation() const {
    std::lock_guard<std::mutex> lock(mutex_);
    return saturation_;
}

void GlassEnvironment::addObserver(std::function<void()> observer) {
    if (!observer) {
        return;
    }
    std::lock_guard<std::mutex> lock(mutex_);
    observers_.push_back(std::move(observer));
}

void GlassEnvironment::notify() {
    std::vector<std::function<void()>> snapshot;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        snapshot = observers_;
    }
    for (auto &observer : snapshot) {
        if (observer) {
            observer();
        }
    }
}

} // namespace momui
