#include "GlassOptics.h"
#include <algorithm>

namespace momui {

namespace {
double finiteNonNegative(double value) {
    return std::isfinite(value) ? std::max(0.0, value) : 0.0;
}
} // namespace

GlassOptics GlassOptics::regular() {
    return GlassOptics{};
}

GlassOptics GlassOptics::clear() {
    GlassOptics optics;
    optics.refraction = 4.0;
    optics.bevelWidthRatio = 0.36;
    optics.blurCenter = 0.18;
    optics.blurEdge = 1.4;
    optics.rimIntensity = 0.08;
    optics.topReflection = 0.12;
    optics.innerShading = 0.04;
    optics.causticStrength = 0.03;
    return optics;
}

GlassOptics GlassOptics::pressed() {
    GlassOptics optics;
    optics.refraction = 37.0;
    optics.bevelWidthRatio = 0.62;
    optics.cornerRadius = 126.0;
    optics.dispersion = 0.12;
    optics.blurCenter = 0.35;
    optics.blurEdge = 2.2;
    optics.rimIntensity = 0.55;
    optics.topReflection = 0.3;
    optics.innerShading = 0.1;
    optics.causticStrength = 0.08;
    optics.shadowOpacity = 0.12;
    optics.shadowSoftness = 34.0;
    optics.shadowOffsetY = 22.0;
    return optics;
}

GlassOptics GlassOptics::pressedClear() {
    GlassOptics optics = pressed();
    optics.blurCenter = 0.2;
    optics.blurEdge = 1.8;
    optics.rimIntensity = 0.62;
    return optics;
}

GlassOptics GlassOptics::frosted() {
    GlassOptics optics;
    optics.refraction = 10.0;
    optics.bevelWidthRatio = 0.48;
    optics.blurCenter = 1.2;
    optics.blurEdge = 4.0;
    optics.rimIntensity = 0.12;
    optics.topReflection = 0.16;
    optics.shadowOpacity = 0.08;
    optics.shadowSoftness = 24.0;
    optics.shadowOffsetY = 12.0;
    return optics;
}

double GlassOptics::scaledRefraction(double dpr) const {
    return finiteNonNegative(refraction * finiteNonNegative(dpr));
}

double GlassOptics::scaledBevelWidth(double lensHeight, double dpr) const {
    return finiteNonNegative(lensHeight) * finiteNonNegative(bevelWidthRatio) * finiteNonNegative(dpr);
}

double GlassOptics::scaledShadowSoftness(double dpr) const {
    return finiteNonNegative(shadowSoftness * finiteNonNegative(dpr));
}

double GlassOptics::scaledShadowOffset(double dpr) const {
    return finiteNonNegative(shadowOffsetY * finiteNonNegative(dpr));
}

} // namespace momui
