#include "MOMDynamicBackground.h"
#include "momui/GlassRenderPolicy.h"

#include "UiUi/Animation/UpdateLink/UpdateLink.h"
#include "UiUi/Application/Window.h"
#include "UiUi/Application/WindowScene.h"
#include "UiUi/Colors/Color.h"
#include "Scene/GradientLayer.h"
#include "Scene/Transform3D.h"

#include <algorithm>
#include <cmath>

namespace {

constexpr double kPi = 3.14159265358979323846;

uint32_t pickColor(bool dark, uint32_t darkHex, uint32_t lightHex) {
    return dark ? darkHex : lightHex;
}

ipr::Color rgba(uint32_t hex, double alpha) {
    const float r = static_cast<float>((hex >> 16) & 0xFF) / 255.0f;
    const float g = static_cast<float>((hex >> 8) & 0xFF) / 255.0f;
    const float b = static_cast<float>(hex & 0xFF) / 255.0f;
    return ipr::Color{r, g, b, static_cast<float>(std::clamp(alpha, 0.0, 1.0))};
}

std::shared_ptr<ipr::GradientLayer> makeLayer() {
    auto layer = std::make_shared<ipr::GradientLayer>();
    layer->setAnchorPoint({0.5, 0.5});
    layer->setClipToBounds(false);
    return layer;
}

std::shared_ptr<ipr::GradientLayer> makeRadialLayer(const std::vector<ipr::Color> &colors,
                                                    const std::vector<double> &locations) {
    auto layer = makeLayer();
    layer->setType(ipr::GradientType::Radial);
    layer->setStartPoint({0.5, 0.5});
    layer->setEndPoint({1.0, 1.0});
    layer->setColors(colors);
    layer->setLocations(locations);
    return layer;
}

std::shared_ptr<ipr::GradientLayer> makeAxialLayer(const std::vector<ipr::Color> &colors,
                                                   const std::vector<double> &locations) {
    auto layer = makeLayer();
    layer->setType(ipr::GradientType::Axial);
    layer->setStartPoint({0.0, 0.0});
    layer->setEndPoint({0.0, 1.0});
    layer->setColors(colors);
    layer->setLocations(locations);
    return layer;
}

} // namespace

MOMDynamicBackground::MOMDynamicBackground() {
    setUserInteractionEnabled(false);
    setClipsToBounds(true);
    layer()->setBackgroundColor(ipr::Color{0, 0, 0, 0});
    dark_ = isDark();
    rebuildLayers();
}

bool MOMDynamicBackground::isDark() const {
    return traitCollection().userInterfaceStyle == uiui::UserInterfaceStyle::Dark;
}

void MOMDynamicBackground::setEnabled(bool enabled) {
    if (enabled_ == enabled) return;
    enabled_ = enabled;
    rebuildLayers();
    updateUpdateLink();
}

void MOMDynamicBackground::setStyle(int style) {
    const int clamped = std::max(0, std::min(2, style));
    if (style_ == clamped && enabled_) return;
    style_ = clamped;
    rebuildLayers();
}

void MOMDynamicBackground::setAnimating(bool animating) {
    if (animating_ == animating) return;
    animating_ = animating;
    updateUpdateLink();
}

void MOMDynamicBackground::clearLayers() {
    const auto children = layer()->sublayers();
    for (const auto &child : children) {
        if (child) child->removeFromSuperlayer();
    }
    baseLayer_.reset();
    ribbonLayers_.clear();
    curtainLayers_.clear();
    starLayers_.clear();
    blobs_.clear();
}

void MOMDynamicBackground::rebuildLayers() {
    clearLayers();
    if (!enabled_) {
        layer()->setBackgroundColor(ipr::Color{dark_ ? 0.059f : 0.972f, dark_ ? 0.055f : 0.969f,
                                               dark_ ? 0.090f : 0.988f, 1.0f});
        return;
    }
    layer()->setBackgroundColor(ipr::Color{0, 0, 0, 0});

    if (style_ == 0) {
        const uint32_t palette[4] = {pickColor(dark_, 0xB39DFF, 0xC4B5FD), pickColor(dark_, 0xFF9CF0, 0xF0ABFC),
                                     pickColor(dark_, 0x7FBFFF, 0x93C5FD), pickColor(dark_, 0x7DEEFF, 0xA5F3FC)};
        const double intensity = dark_ ? 0.68 : 0.80;
        baseLayer_ = makeAxialLayer({rgba(dark_ ? 0x0F0E17 : 0xF8F7FC, 1.0),
                                     rgba(dark_ ? 0x0F0E17 : 0xF8F7FC, 1.0)}, {0.0, 1.0});
        layer()->addSublayer(baseLayer_);
        static const double seeds[5][6] = {
            {0.16, 0.24, 0.4, 2.1, 1.15, 0.85},
            {0.78, 0.18, 2.4, 4.0, 0.85, 1.3},
            {0.42, 0.62, 4.1, 0.9, 1.3, 0.9},
            {0.86, 0.76, 1.2, 5.2, 0.7, 1.1},
            {0.24, 0.88, 5.0, 3.1, 1.1, 0.75},
        };
        for (int i = 0; i < 5; ++i) {
            Blob blob;
            const uint32_t hex = palette[i % 4];
            blob.layer = makeRadialLayer(
                {rgba(hex, intensity), rgba(hex, intensity * 0.45), rgba(hex, 0.0)},
                {0.0, 0.5, 1.0});
            blob.baseX = seeds[i][0];
            blob.baseY = seeds[i][1];
            blob.phase = seeds[i][2];
            blob.phase2 = seeds[i][3];
            blob.speedX = seeds[i][4];
            blob.speedY = seeds[i][5];
            blobs_.push_back(blob);
            layer()->addSublayer(blob.layer);
        }
    } else if (style_ == 1) {
        const uint32_t hues[6] = {pickColor(dark_, 0xB39DFF, 0x9B7CFF), pickColor(dark_, 0xFF9CF0, 0xF07BDD),
                                  pickColor(dark_, 0x7DEEFF, 0x58D2F0), pickColor(dark_, 0x7FBFFF, 0x6CA4F5),
                                  pickColor(dark_, 0x9CFFE0, 0x6FE0C2), pickColor(dark_, 0xFFE0A3, 0xF2C374)};
        baseLayer_ = makeLayer();
        baseLayer_->setType(ipr::GradientType::Axial);
        baseLayer_->setStartPoint({0.5, 0.0});
        baseLayer_->setEndPoint({0.5, 1.0});
        const uint32_t baseColors[4] = {pickColor(dark_, 0x120B2E, 0xFBF7FF), pickColor(dark_, 0x342078, 0xDED0FF),
                                        pickColor(dark_, 0x184A6A, 0xC0ECF7), pickColor(dark_, 0x1B1038, 0xF3E8FF)};
        baseLayer_->setColors({rgba(baseColors[0], 1.0), rgba(baseColors[1], 1.0),
                               rgba(baseColors[2], 1.0), rgba(baseColors[3], 1.0)});
        layer()->addSublayer(baseLayer_);
        for (int i = 0; i < 4; ++i) {
            std::vector<ipr::Color> colors;
            std::vector<double> locations;
            for (int s = 0; s < 6; ++s) {
                colors.push_back(rgba(hues[(s + i) % 6], (dark_ ? 0.58 : 0.46) * (1.0 - 0.28 * std::abs((s / 5.0) - 0.5) * 2.0)));
                locations.push_back(s / 5.0);
            }
            auto ribbon = makeRadialLayer(colors, locations);
            ribbon->setOpacity(dark_ ? 0.82 : 0.72);
            ribbonLayers_.push_back(ribbon);
            layer()->addSublayer(ribbon);
        }
    } else {
        const uint32_t bandColors[3] = {pickColor(dark_, 0x3DFFA8, 0x16B98C), pickColor(dark_, 0x22D3EE, 0x1499C7),
                                        pickColor(dark_, 0xA78BFA, 0x7460E0)};
        const double intensity = dark_ ? 1.1 : 0.62;
        baseLayer_ = makeAxialLayer({rgba(dark_ ? 0x040712 : 0xEFF8FF, 1.0),
                                     rgba(dark_ ? 0x0A1A28 : 0xDDEFF5, 1.0)}, {0.0, 1.0});
        layer()->addSublayer(baseLayer_);
        for (int band = 0; band < 3; ++band) {
            const uint32_t c0 = bandColors[band % 3];
            const uint32_t c1 = bandColors[(band + 1) % 3];
            auto curtain = makeAxialLayer(
                {rgba(c1, 0.0), rgba(c1, 0.26 * intensity), rgba(c0, 0.70 * intensity),
                 rgba(c0, 0.95 * intensity), rgba(c0, 0.0)},
                {0.0, 0.36, 0.70, 0.87, 1.0});
            curtainLayers_.push_back(curtain);
            layer()->addSublayer(curtain);
        }
        // 极光地平线反光。
        auto horizon = makeAxialLayer({rgba(bandColors[0], 0.0), rgba(bandColors[0], 0.18 * intensity)},
                                      {0.0, 1.0});
        ribbonLayers_.push_back(horizon);
        layer()->addSublayer(horizon);
        // 少量星点（深色模式）：复用径向渐变层，随动效轻微闪烁。
        if (dark_) {
            for (int i = 0; i < 12; ++i) {
                const double fx = std::fmod(0.37 + i * 0.619, 1.0);
                const double fy = 0.08 + std::fmod(i * 0.317, 1.0) * 0.62;
                auto star = makeRadialLayer({rgba(0xFFFFFF, 0.8), rgba(0xD6E4FF, 0.35), rgba(0xFFFFFF, 0.0)},
                                            {0.0, 0.45, 1.0});
                star->setOpacity(0.55);
                starLayers_.push_back(star);
                layer()->addSublayer(star);
                // 用 blob 记录星点归一化位置。
                Blob b;
                b.layer = star;
                b.baseX = fx;
                b.baseY = fy;
                b.phase = i * 0.9;
                blobs_.push_back(b);
            }
        }
    }
    layoutSubviews();
}

void MOMDynamicBackground::layoutSubviews() {
    View::layoutSubviews();
    const auto bounds = layer()->bounds();
    if (baseLayer_) {
        baseLayer_->setBounds({0.0, 0.0, bounds.size.width, bounds.size.height});
        baseLayer_->setPosition({bounds.size.width * 0.5, bounds.size.height * 0.5});
    }
    applyAnimation(elapsed_);
}

void MOMDynamicBackground::applyAnimation(double time) {
    const auto bounds = layer()->bounds();
    const double width = std::max(1.0, bounds.size.width);
    const double height = std::max(1.0, bounds.size.height);
    const double longSide = std::max(width, height);
    if (!enabled_) return;

    if (style_ == 0) {
        constexpr double angularSpeed = 0.5;
        constexpr double pulseSpeed = 0.85;
        for (const auto &blob : blobs_) {
            if (!blob.layer) continue;
            const double phaseX = time * angularSpeed * blob.speedX + blob.phase;
            const double phaseY = time * angularSpeed * blob.speedY + blob.phase2;
            const double x = blob.baseX + std::sin(phaseX) * 0.35;
            const double y = blob.baseY + std::cos(phaseY) * 0.30;
            const double normalizedY = 1.0 - y;
            const double pulse = 0.8 + 0.2 * std::sin(time * pulseSpeed + blob.phase);
            const double diameter = std::max(2.0, 2.0 * 0.55 * pulse * longSide);
            blob.layer->setBounds({0.0, 0.0, diameter, diameter});
            blob.layer->setPosition({x * width, normalizedY * height});
        }
    } else if (style_ == 1) {
        if (baseLayer_) {
            const double angle = time * 0.11;
            const double dx = std::cos(angle) * 0.62;
            const double dy = std::sin(angle) * 0.62;
            baseLayer_->setStartPoint({0.5 + dx, 0.5 + dy});
            baseLayer_->setEndPoint({0.5 - dx, 0.5 - dy});
        }
        for (int i = 0; i < static_cast<int>(ribbonLayers_.size()); ++i) {
            const auto &layer = ribbonLayers_[static_cast<size_t>(i)];
            if (!layer) continue;
            const double index = i;
            const double baseY = height * (0.16 + index * 0.215);
            const double amplitude = height * (0.055 + 0.015 * std::sin(index * 1.7 + time * 0.33));
            const double thickness = height * (0.13 + 0.02 * std::sin(time * 0.27 + index));
            const double speed = 0.48 + 0.10 * index;
            const double phase = index * 1.63;
            const double wave = std::sin(0.5 * 5.6 + time * speed + phase) * amplitude
                + std::sin(0.5 * 2.4 - time * speed * 0.61 + phase * 1.4) * amplitude * 0.45;
            const double localThickness = thickness * (0.72 + 0.28 * std::sin(0.5 * 3.4 + time * 0.39 + phase));
            const double centerX = width * (0.5 + 0.08 * std::sin(time * 0.22 + index * 1.3));
            layer->setBounds({0.0, 0.0, width * 1.45, std::max(24.0, localThickness * 1.7)});
            layer->setPosition({centerX, baseY + wave});
            layer->setTransform(ipr::Transform3D::rotation(0.10 * std::sin(time * 0.27 + phase), 0, 0, 1));
        }
    } else {
        constexpr double flow = 0.6;
        constexpr double k = 10.0 * 0.0001 * 1000.0;
        const double t = time;
        for (int band = 0; band < static_cast<int>(curtainLayers_.size()); ++band) {
            const auto &layer = curtainLayers_[static_cast<size_t>(band)];
            if (!layer) continue;
            const double phase = band * 1.7 + 0.6;
            const double baseY = height * (0.70 - band * 0.075);
            const double bandHeight = 0.55 * height;
            const double amp = 0.09 * height;
            const double x = width * 0.5
                + std::sin(t * k * (0.6 + flow * 2.0) * 0.4 + phase) * width * 0.10;
            const double y = baseY - bandHeight * 0.45
                + std::sin(t * k * 0.9 + phase * 1.3) * amp * 0.35;
            layer->setBounds({0.0, 0.0, width * 1.18, bandHeight * 1.08});
            layer->setPosition({x, y});
            layer->setTransform(ipr::Transform3D::rotation(std::sin(t * k * 0.7 + phase) * 0.055, 0, 0, 1));
            layer->setOpacity(std::clamp(0.82 + 0.14 * std::sin(t * k * 1.3 + phase), 0.45, 1.0));
        }
        if (!ribbonLayers_.empty() && ribbonLayers_[0]) {
            ribbonLayers_[0]->setBounds({0.0, 0.0, width, height * 0.35});
            ribbonLayers_[0]->setPosition({width * 0.5, height * 0.825});
        }
        for (size_t i = 0; i < blobs_.size() && i < starLayers_.size(); ++i) {
            const auto &blob = blobs_[i];
            if (!blob.layer) continue;
            const double radius = std::max(1.2, 0.7 + 0.6 * (0.5 + 0.5 * std::sin(t * 1.4 + blob.phase)));
            blob.layer->setBounds({0.0, 0.0, radius * 6.0, radius * 6.0});
            blob.layer->setPosition({blob.baseX * width, blob.baseY * height});
            blob.layer->setOpacity(0.42 + 0.32 * (0.5 + 0.5 * std::sin(t * 0.9 + blob.phase)));
        }
    }
}

void MOMDynamicBackground::traitCollectionDidChange(const uiui::TraitCollection &previous) {
    View::traitCollectionDidChange(previous);
    const bool nowDark = isDark();
    if (nowDark != dark_) {
        dark_ = nowDark;
        rebuildLayers();
    }
}

void MOMDynamicBackground::didMoveToWindow() {
    View::didMoveToWindow();
    updateUpdateLink();
}

void MOMDynamicBackground::updateUpdateLink() {
    const auto currentWindow = window();
    const auto scene = currentWindow ? currentWindow->windowScene() : nullptr;
    if (!enabled_ || !animating_ || !scene) {
        updateLink_.reset();
        linkedScene_.reset();
        return;
    }
    if (updateLink_ && linkedScene_.lock() == scene) return;
    std::weak_ptr<MOMDynamicBackground> weakSelf = std::static_pointer_cast<MOMDynamicBackground>(shared_from_this());
    updateLink_ = scene->createUpdateLink([weakSelf](const uiui::UpdateInfo &info) {
        const auto self = weakSelf.lock();
        if (!self) return;
        const double timestamp = info.timestamp > 0.0 ? info.timestamp : info.targetTimestamp;
        if (self->lastTimestamp_ > 0.0 && timestamp > self->lastTimestamp_) {
            self->elapsed_ += std::min(0.1, timestamp - self->lastTimestamp_);
        }
        self->lastTimestamp_ = timestamp;
        // 第七十五轮：滚动期间暂停动态背景重绘，不和玻璃背板捕获争用同一帧；滚动结束后自动恢复。
        if (!momui::GlassRenderScheduler::shared().shouldAnimateAmbientBackground()) {
            return;
        }
        // 第七十九轮：头部约定 30fps，但 UpdateLink 每帧（60/120/165Hz）回调都会改渐变层属性，
        // 导致整屏 damage 并让所有玻璃背板组每帧重捕获。这里做 30fps 时间门控，背景观感不变，
        // 玻璃背板重捕获频率直接减半（高刷屏降到 1/4 以下）。
        constexpr double kFrameInterval = 1.0 / 30.0;
        if (self->lastApplyTimestamp_ > 0.0 &&
            timestamp - self->lastApplyTimestamp_ < kFrameInterval - 0.002) {
            return;
        }
        // 第八十一轮：预算持续失败或慢帧时，动态背景由 30fps 自适应降到 12fps，把帧预算让给玻璃背板。
        const double adaptiveInterval = momui::GlassRenderScheduler::shared().ambientFrameIntervalSeconds();
        if (adaptiveInterval > kFrameInterval + 0.001 && self->lastApplyTimestamp_ > 0.0 &&
            timestamp - self->lastApplyTimestamp_ < adaptiveInterval - 0.002) {
            return;
        }
        self->lastApplyTimestamp_ = timestamp;
        self->applyAnimation(self->elapsed_);
    });
    linkedScene_ = scene;
}
