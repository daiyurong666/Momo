//
//  Created by MOM on 2027/01/01.
//

#pragma once

#include "UiUi/Animation/Spring.h"
#include <numbers>

namespace momui::motion {

// Shared interaction motion tokens derived from the liquid-glass reference's physics constants
// and the UiUi sheet spring. All client code targets these factories instead of scattering raw
// response / damping literals.
inline constexpr double kPi = std::numbers::pi_v<double>;

inline constexpr double kPressResponse = 0.22;
inline constexpr double kPressZeta = 0.72;
inline constexpr double kPressOmega = 2.0 * kPi / kPressResponse;
inline constexpr double kHoverXOmega = 17.0;
inline constexpr double kHoverXZeta = 0.42;
inline constexpr double kHoverYOmega = 12.0;
inline constexpr double kHoverYZeta = 0.34;
inline constexpr double kSlideOmega = 14.0;
inline constexpr double kSlideZeta = 0.75;
inline constexpr double kDragOmega = 40.0;
inline constexpr double kDragZeta = 0.999;
inline constexpr double kRubberBandCoefficient = 0.55;

inline constexpr double kSheetResponse = 0.344; // 2 * pi * sqrt(3 / 1000)
inline constexpr double kSheetDamping = 1.0;
inline constexpr double kSheetFlickDamping = 0.8;

inline constexpr double kHoverXResponse = 2.0 * kPi / kHoverXOmega;
inline constexpr double kHoverYResponse = 2.0 * kPi / kHoverYOmega;
inline constexpr double kSlideResponse = 2.0 * kPi / kSlideOmega;
inline constexpr double kDragResponse = 2.0 * kPi / kDragOmega;

inline uiui::Spring fromOmega(double omega, double dampingRatio) {
    return uiui::Spring::fromResponse(2.0 * kPi / omega, dampingRatio);
}

inline uiui::Spring press() {
    return uiui::Spring::fromResponse(kPressResponse, kPressZeta);
}

inline uiui::Spring hoverX() {
    return uiui::Spring::fromResponse(kHoverXResponse, kHoverXZeta);
}

inline uiui::Spring hoverY() {
    return uiui::Spring::fromResponse(kHoverYResponse, kHoverYZeta);
}

inline uiui::Spring slide() {
    return uiui::Spring::fromResponse(kSlideResponse, kSlideZeta);
}

inline uiui::Spring drag() {
    return uiui::Spring::fromResponse(kDragResponse, kDragZeta);
}

inline uiui::Spring sheet() {
    return uiui::Spring::fromResponse(kSheetResponse, kSheetDamping);
}

inline uiui::Spring sheetFlick() {
    return uiui::Spring::fromResponse(kSheetResponse, kSheetFlickDamping);
}

} // namespace momui::motion
