//
//  Created by ktiays on 2026/9/22.
//  Copyright (c) 2026 ktiays. All rights reserved.
//

#include "Source/Views/Button/Internal/ContentTransition.h"
#include <algorithm>
#include <cmath>
#include "UiUi/Animation/Spring.h"

namespace uiui::detail::button {
namespace {
class TransitionPixels final : public ipr::ImageSource {
    public:
    TransitionPixels(ipr::Size size, std::vector<uint8_t> pixels) : size_(size), pixels_(std::move(pixels)) {}

    ipr::Size pixelSize() const override {
        return size_;
    }

    bool rasterize(size_t width, size_t height, ipr::Size, std::vector<uint8_t> &output) const override {
        const auto sourceWidth = static_cast<size_t>(size_.width);
        const auto sourceHeight = static_cast<size_t>(size_.height);
        if (width == 0 || height == 0 || width > 16384 || height > 16384 || width > 16777216 / height) {
            return false;
        }
        output.resize(width * height * 4);
        for (size_t y = 0; y < height; ++y) {
            for (size_t x = 0; x < width; ++x) {
                const size_t source =
                    ((y * sourceHeight / height) * sourceWidth + x * sourceWidth / width) * 4;
                std::copy_n(pixels_.data() + source, 4, output.data() + (y * width + x) * 4);
            }
        }
        return true;
    }

    private:
    ipr::Size size_;
    std::vector<uint8_t> pixels_;
};
} // namespace

void ContentTransition::begin(const std::shared_ptr<const Image> &from, std::shared_ptr<const Image> to) {
    clear();
    target_ = std::move(to);
    const auto reference = target_ ? target_ : from;
    if (!reference || from == target_) {
        return;
    }
    pixelSize_ = reference->pixelSize();
    scale_ = reference->scale();
    const size_t width = static_cast<size_t>(pixelSize_.width);
    const size_t height = static_cast<size_t>(pixelSize_.height);
    if (width == 0 || height == 0 || width > 16384 || height > 16384 || width > 16777216 / height) {
        return;
    }
    from_.assign(width * height * 4, 0);
    to_.assign(width * height * 4, 0);
    if ((from && !from->makeContent()->copyPixels(width, height, from_)) ||
        (target_ && !target_->makeContent()->copyPixels(width, height, to_))) {
        from_.clear();
        to_.clear();
    }
}

std::shared_ptr<const Image> ContentTransition::image(double progress) const {
    if (progress >= 1 || from_.empty()) {
        return target_;
    }
    progress = std::clamp(progress, 0.0, 1.0);
    std::vector<uint8_t> pixels(from_.size());
    for (size_t i = 0; i < pixels.size(); ++i) {
        pixels[i] = static_cast<uint8_t>(std::lround(std::lerp(double(from_[i]), double(to_[i]), progress)));
    }
    return Image::fromSource(std::make_shared<TransitionPixels>(pixelSize_, std::move(pixels)), scale_);
}

void ContentTransition::clear() {
    target_.reset();
    from_.clear();
    to_.clear();
}

double feedbackProgress(double fraction) {
    if (!std::isfinite(fraction)) {
        return 0.0;
    }
    fraction = std::clamp(fraction, 0.0, 1.0);
    if (fraction <= 0.0 || fraction >= 1.0) {
        return fraction;
    }
    // The feedback alpha follows the same critically damped spring used by the rest of UiUi.
    constexpr double duration = 0.47;
    const Spring spring = Spring::fromSettlingDuration(duration, 1.0, 0.001);
    return std::clamp(spring.value(1.0, fraction * duration), 0.0, 1.0);
}

} // namespace uiui::detail::button
