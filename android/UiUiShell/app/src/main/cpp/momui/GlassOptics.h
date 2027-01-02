#pragma once

#include <cmath>

namespace momui {

struct GlassOptics {
    double refraction = 6.0;
    double bevelWidthRatio = 0.42;
    double cornerRadius = 26.0;
    double dispersion = 0.0;
    double blurCenter = 0.35;
    double blurEdge = 2.2;
    double rimIntensity = 0.04;
    double topReflection = 0.0;
    double innerShading = 0.0;
    double causticStrength = 0.0;
    double shadowOpacity = 0.0;
    double shadowSoftness = 0.0;
    double shadowOffsetY = 0.0;

    static GlassOptics regular();
    static GlassOptics clear();
    static GlassOptics pressed();
    static GlassOptics pressedClear();
    static GlassOptics frosted();

    double scaledRefraction(double dpr) const;
    double scaledBevelWidth(double lensHeight, double dpr) const;
    double scaledShadowSoftness(double dpr) const;
    double scaledShadowOffset(double dpr) const;
    bool usesDispersion() const {
        return dispersion > 0.0;
    }
};

} // namespace momui
