// FlashIcons.cpp — 快闪页 SF Symbols 风格图标的解析式绘制（24x24 单元框 → 72x72 模板像素）。

#include "FlashIcons.h"

#include "Path/Path.h"
#include "Scene/ImageContent.h"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <functional>
#include <initializer_list>
#include <limits>
#include <map>
#include <memory>
#include <utility>
#include <vector>

namespace flashui {

namespace {

constexpr double kPi = 3.14159265358979323846;
constexpr double kDesignSide = 24.0;
constexpr double kScale = 3.0;
constexpr int kCanvasPixels = 72;
constexpr int kSamples = 4;

double rad(double degrees) {
    return degrees * kPi / 180.0;
}

bool inCircle(double x, double y, double cx, double cy, double r) {
    const double dx = x - cx;
    const double dy = y - cy;
    return dx * dx + dy * dy <= r * r;
}

bool inCapsule(double x, double y, double ax, double ay, double bx, double by, double r) {
    const double abx = bx - ax;
    const double aby = by - ay;
    const double lengthSq = abx * abx + aby * aby;
    double t = 0.0;
    if (lengthSq > 1e-12) {
        t = std::clamp(((x - ax) * abx + (y - ay) * aby) / lengthSq, 0.0, 1.0);
    }
    const double px = ax + abx * t;
    const double py = ay + aby * t;
    const double dx = x - px;
    const double dy = y - py;
    return dx * dx + dy * dy <= r * r;
}

bool inRoundedRect(double x, double y, double rx, double ry, double w, double h, double r) {
    const double cx = rx + w * 0.5;
    const double cy = ry + h * 0.5;
    const double innerHalfW = std::max(0.0, w * 0.5 - r);
    const double innerHalfH = std::max(0.0, h * 0.5 - r);
    const double dx = std::max(std::abs(x - cx) - innerHalfW, 0.0);
    const double dy = std::max(std::abs(y - cy) - innerHalfH, 0.0);
    return dx * dx + dy * dy <= r * r;
}

bool inPolygon(double x, double y, std::initializer_list<ipr::path::Vec2> points) {
    int crossings = 0;
    const size_t count = points.size();
    const ipr::path::Vec2 *data = points.begin();
    for (size_t i = 0; i < count; ++i) {
        const auto &a = data[i];
        const auto &b = data[(i + 1) % count];
        if ((a.y > y) != (b.y > y)) {
            const double intersectX = a.x + (y - a.y) * (b.x - a.x) / (b.y - a.y);
            if (x < intersectX) {
                ++crossings;
            }
        }
    }
    return (crossings & 1) != 0;
}

bool angleWithin(double angle, double start, double end) {
    auto normalize = [](double value) {
        double v = std::fmod(value, 360.0);
        if (v < 0.0) {
            v += 360.0;
        }
        return v;
    };
    const double a = normalize(angle);
    const double s = normalize(start);
    const double e = normalize(end);
    if (s <= e) {
        return a >= s && a <= e;
    }
    return a >= s || a <= e;
}

bool inArc(double x, double y, double cx, double cy, double r, double halfWidth, double startDeg, double endDeg) {
    const double dx = x - cx;
    const double dy = y - cy;
    const double dist = std::hypot(dx, dy);
    if (std::abs(dist - r) <= halfWidth) {
        const double angle = std::atan2(dy, dx) * 180.0 / kPi;
        if (angleWithin(angle, startDeg, endDeg)) {
            return true;
        }
    }
    // 圆头端点
    const double sx = cx + r * std::cos(rad(startDeg));
    const double sy = cy + r * std::sin(rad(startDeg));
    const double ex = cx + r * std::cos(rad(endDeg));
    const double ey = cy + r * std::sin(rad(endDeg));
    return inCircle(x, y, sx, sy, halfWidth) || inCircle(x, y, ex, ey, halfWidth);
}

using Shape = std::function<bool(double, double)>;

Shape subtract(const Shape &outer, const Shape &inner) {
    return [outer, inner](double x, double y) { return outer(x, y) && !inner(x, y); };
}

Shape heartFillAt(double cx, double cy, double scale) {
    return [cx, cy, scale](double x, double y) {
        const double px = cx + (x - cx) / scale;
        const double py = cy + (y - cy) / scale;
        return inCircle(px, py, 7.7, 8.4, 4.35) || inCircle(px, py, 16.3,8.4, 4.35) ||
               inPolygon(px, py, {{3.3, 10.25}, {20.7, 10.25}, {12.0, 21.35}});
    };
}

Shape makeArrowDown() {
    return [](double x, double y) {
        return inCapsule(x, y, 12.0, 7.0, 12.0, 14.2, 1.05) ||
               inCapsule(x, y, 7.85, 11.45, 12.0, 15.7, 1.05) ||
               inCapsule(x, y, 16.15, 11.45, 12.0, 15.7, 1.05);
    };
}

Shape makeSpeakerBody() {
    return [](double x, double y) {
        return inRoundedRect(x, y, 2.6, 9.0, 4.9, 6.0, 1.3) ||
               inPolygon(x, y, {{6.9, 9.25}, {11.6, 4.8}, {11.6, 19.2}, {6.9, 14.75}});
    };
}

Shape makeIconShape(IconName name) {
    switch (name) {
        case IconName::Refresh: {
            const auto arc = [](double x, double y) { return inArc(x, y, 12.0, 12.0, 8.3, 1.12, 30.0, 330.0); };
            const auto arrowHead = [](double x, double y) {
                return inPolygon(x, y, {{20.9, 10.8}, {21.45, 6.5}, {16.9, 9.15}});
            };
            return [arc, arrowHead](double x, double y) { return arc(x, y) || arrowHead(x, y); };
        }
        case IconName::SpeakerSlashFill: {
            const auto speaker = makeSpeakerBody();
            return [speaker](double x, double y) {
                const bool gap = inCapsule(x, y, 3.4, 3.4, 20.6, 20.6, 1.9);
                const bool slash = inCapsule(x, y, 3.4, 3.4, 20.6, 20.6, 1.0);
                return slash || (speaker(x, y) && !gap);
            };
        }
        case IconName::SpeakerWave2Fill: {
            const auto speaker = makeSpeakerBody();
            return [speaker](double x, double y) {
                return speaker(x, y) || inArc(x, y, 11.8, 12.0, 4.0, 1.05, -46.0, 46.0) ||
                       inArc(x, y, 11.8, 12.0, 7.3, 1.05, -46.0, 46.0);
            };
        }
        case IconName::Heart:
            return subtract(heartFillAt(12.0, 11.7, 1.0), heartFillAt(12.0, 11.7, 0.70));
        case IconName::HeartFill:
            return heartFillAt(12.0, 11.7, 1.0);
        case IconName::ArrowDownCircle: {
            const auto ring = [](double x, double y) { return inCircle(x, y, 12, 12, 10.0) && !inCircle(x, y, 12, 12, 8.2); };
            const auto arrow = makeArrowDown();
            return [ring, arrow](double x, double y) { return ring(x, y) || arrow(x, y); };
        }
        case IconName::ArrowDownCircleDotted: {
            const auto arrow = makeArrowDown();
            return [arrow](double x, double y) {
                if (arrow(x, y)) {
                    return true;
                }
                for (int k = 0; k < 6; ++k) {
                    const double start = k * 60.0 + 7.0;
                    if (inArc(x, y, 12.0, 12.0, 9.1, 0.95, start, start + 26.0)) {
                        return true;
                    }
                }
                return false;
            };
        }
        case IconName::CheckmarkCircleFill: {
            const auto disk = [](double x, double y) { return inCircle(x, y, 12.0, 12.0, 10.0); };
            const auto check = [](double x, double y) {
                return inCapsule(x, y, 6.9, 12.3, 10.4, 15.8, 1.55) ||
                       inCapsule(x, y, 10.4, 15.8, 17.3, 8.2, 1.55);
            };
            return subtract(disk, check);
        }
        case IconName::ExclamationmarkCircle: {
            return [](double x, double y) {
                const bool ring = inCircle(x, y, 12, 12, 10.0) && !inCircle(x, y, 12, 12, 8.2);
                return ring || inCapsule(x, y, 12.0, 7.0, 12.0, 12.8, 1.0) || inCircle(x, y, 12.0, 16.4, 1.05);
            };
        }
        case IconName::Viewfinder: {
            return [](double x, double y) {
                const double r = 1.15;
                return inCapsule(x, y, 4.1, 10.2, 4.1, 4.1, r) || inCapsule(x, y, 4.1, 4.1, 10.2, 4.1, r) ||
                       inCapsule(x, y, 19.9, 10.2, 19.9, 4.1, r) || inCapsule(x, y, 19.9, 4.1, 13.8, 4.1, r) ||
                       inCapsule(x, y, 4.1, 13.8, 4.1, 19.9, r) || inCapsule(x, y, 4.1, 19.9, 10.2, 19.9, r) ||
                       inCapsule(x, y, 19.9, 13.8, 19.9, 19.9, r) || inCapsule(x, y, 19.9, 19.9, 13.8, 19.9, r);
            };
        }
        case IconName::PlayFill:
            return [](double x, double y) {
                return inPolygon(x, y, {{7.0, 4.6}, {19.6, 12.0}, {7.0, 19.4}}) ||
                       inCapsule(x, y, 7.4, 5.6, 7.4, 18.4, 0.85);
            };
        case IconName::PauseFill:
            return [](double x, double y) {
                return inRoundedRect(x, y, 6.0, 4.6, 4.3, 14.8, 1.4) ||
                       inRoundedRect(x, y, 13.7, 4.6, 4.3, 14.8, 1.4);
            };
        case IconName::XmarkCircleFill: {
            const auto disk = [](double x, double y) { return inCircle(x, y, 12.0, 12.0, 10.0); };
            const auto cross = [](double x, double y) {
                return inCapsule(x, y, 7.7, 7.7, 16.3, 16.3, 1.5) || inCapsule(x, y, 16.3, 7.7, 7.7, 16.3, 1.5);
            };
            return subtract(disk, cross);
        }
        case IconName::WifiExclamationmark: {
            return [](double x, double y) {
                const bool waves = inArc(x, y, 11.2, 20.2, 4.4, 1.0, 208.0, 332.0) ||
                                   inArc(x, y, 11.2, 20.2, 7.8, 1.0, 208.0, 332.0) ||
                                   inArc(x, y, 11.2, 20.2, 11.2, 1.0, 208.0, 332.0) || inCircle(x, y, 11.2, 19.4, 1.5);
                const bool mark = inCapsule(x, y, 19.6, 4.2, 19.6, 9.6, 1.15) || inCircle(x, y, 19.6, 12.7, 1.2);
                return waves || mark;
            };
        }
        case IconName::Landscape: {
            const auto outer = [](double x, double y) { return inRoundedRect(x, y, 2.6, 5.8, 18.8, 12.4, 3.2); };
            const auto inner = [](double x, double y) { return inRoundedRect(x, y, 4.85, 7.9, 14.3, 8.2, 1.4); };
            return subtract(outer, inner);
        }
        case IconName::Portrait: {
            const auto outer = [](double x, double y) { return inRoundedRect(x, y, 5.8, 2.6, 12.4, 18.8, 3.2); };
            const auto inner = [](double x, double y) { return inRoundedRect(x, y, 7.9, 4.85, 8.2, 14.3, 1.4); };
            return subtract(outer, inner);
        }
        case IconName::BoltFill:
            return [](double x, double y) {
                return inPolygon(
                    x, y,
                    {{13.4, 1.8}, {4.6, 13.6}, {10.3, 13.6}, {9.8, 22.2}, {19.4, 9.8}, {12.8, 9.8}}
                );
            };
        case IconName::Magnifyingglass:
            return [](double x, double y) {
                return inArc(x, y, 10.4, 10.4, 6.2, 1.6, 0.0, 360.0) ||
                       inCapsule(x, y, 15.2, 15.2, 20.4, 20.4, 1.55);
            };
        case IconName::Photo:
            return [](double x, double y) {
                const auto frame = [](double px, double py) {
                    return inRoundedRect(px, py, 2.8, 4.2, 18.4, 15.6, 3.0);
                };
                const auto inner = [](double px, double py) {
                    return inRoundedRect(px, py, 4.75, 6.15, 14.5, 11.7, 1.6);
                };
                const bool outline = frame(x, y) && !inner(x, y);
                const bool mountain = inPolygon(x, y, {{4.9, 17.6}, {9.2, 12.6}, {12.3, 16.2}, {14.8, 13.6}, {19.1, 17.6}});
                const bool sun = inCircle(x, y, 16.6, 9.1, 1.35);
                return outline || (mountain && inner(x, y)) || sun;
            };
        case IconName::Circle:
            return [](double x, double y) { return inArc(x, y, 12.0, 12.0, 7.8, 1.55, 0.0, 360.0); };
        case IconName::ArrowLeft:
            return [](double x, double y) {
                return inCapsule(x, y, 19.2, 12.0, 5.4, 12.0, 1.7) ||
                       inCapsule(x, y, 11.7, 5.7, 5.4, 12.0, 1.7) ||
                       inCapsule(x, y, 5.4, 12.0, 11.7, 18.3, 1.7);
            };
        case IconName::LockFill:
            return [](double x, double y) {
                const bool body = inRoundedRect(x, y, 5.2, 10.6, 13.6, 10.0, 2.6);
                const bool shackle = inArc(x, y, 12.0, 10.4, 4.2, 1.55, 180.0, 360.0) ||
                                     inCapsule(x, y, 7.8, 10.4, 7.8, 12.0, 1.55) ||
                                     inCapsule(x, y, 16.2, 10.4, 16.2, 12.0, 1.55);
                return body || shackle;
            };
        case IconName::PlayRectangle: {
            return [](double x, double y) {
                const bool frame = inRoundedRect(x, y, 2.6, 4.7, 18.8, 14.6, 3.2) &&
                                   !inRoundedRect(x, y, 4.6, 6.7, 14.8, 10.6, 1.6);
                const bool glyph = inPolygon(x, y, {{9.9, 8.9}, {15.3, 12.0}, {9.9, 15.1}});
                return frame || glyph;
            };
        }
        case IconName::SparkleMagnifyingglass:
            return [](double x, double y) {
                const bool lens = inArc(x, y, 10.2, 11.4, 6.0, 1.45, 0.0, 360.0) ||
                                  inCapsule(x, y, 14.7, 15.9, 20.2, 21.4, 1.45);
                const bool sparkle = inPolygon(
                    x, y,
                    {{18.4, 1.7}, {19.35, 4.25}, {21.9, 5.2}, {19.35, 6.15},
                     {18.4, 8.7}, {17.45, 6.15}, {14.9, 5.2}, {17.45, 4.25}}
                );
                return lens || sparkle;
            };
        case IconName::DocOnDoc: {
            return [](double x, double y) {
                const bool back = inRoundedRect(x, y, 8.0, 2.8, 12.0, 15.2, 2.3) &&
                                  !inRoundedRect(x, y, 9.85, 4.7, 8.3, 11.4, 1.0);
                const bool front = inRoundedRect(x, y, 4.0, 6.4, 12.0, 15.2, 2.3) &&
                                   !inRoundedRect(x, y, 5.85, 8.3, 8.3, 11.4, 1.0);
                return back || front;
            };
        }
        case IconName::Checkmark:
            return [](double x, double y) {
                return inCapsule(x, y, 6.4, 12.2, 10.2, 16.0, 1.75) ||
                       inCapsule(x, y, 10.2, 16.0, 17.6, 7.7, 1.75);
            };
        case IconName::ExclamationmarkTriangleFill: {
            const auto triangle = [](double px, double py) {
                return inPolygon(px, py, {{12.0, 2.3}, {22.2, 20.2}, {1.8, 20.2}});
            };
            return [triangle](double x, double y) {
                const bool cut = inCapsule(x, y, 12.0, 8.6, 12.0, 14.2, 1.25) || inCircle(x, y, 12.0, 17.2, 1.25);
                return triangle(x, y) && !cut;
            };
        }
    }
    return [](double, double) { return false; };
}

class IconImageSource final : public ipr::ImageSource {
    public:
    IconImageSource(size_t width, size_t height, std::vector<uint8_t> pixels)
        : width_(width), height_(height), pixels_(std::move(pixels)) {}

    ipr::Size pixelSize() const override {
        return {static_cast<double>(width_), static_cast<double>(height_)};
    }

    bool rasterize(size_t width, size_t height, ipr::Size contentSize, std::vector<uint8_t> &pixels) const override {
        if (!(contentSize.width > 0.0) || !(contentSize.height > 0.0) || width == 0 || height == 0 ||
            width > (std::numeric_limits<size_t>::max() / 4) / height) {
            return false;
        }
        pixels.assign(width * height * 4, 0);
        for (size_t y = 0; y < height; ++y) {
            const size_t sourceY = std::min<size_t>(
                height_ - 1, static_cast<size_t>((static_cast<double>(y) + 0.5) * height_ / height)
            );
            for (size_t x = 0; x < width; ++x) {
                const size_t sourceX = std::min<size_t>(
                    width_ - 1, static_cast<size_t>((static_cast<double>(x) + 0.5) * width_ / width)
                );
                std::memcpy(
                    pixels.data() + (y * width + x) * 4,
                    pixels_.data() + (sourceY * width_ + sourceX) * 4,
                    4
                );
            }
        }
        return true;
    }

    private:
    size_t width_;
    size_t height_;
    std::vector<uint8_t> pixels_;
};

std::shared_ptr<const uiui::Image> buildIcon(IconName name) {
    const Shape shape = makeIconShape(name);
    std::vector<uint8_t> pixels(static_cast<size_t>(kCanvasPixels) * kCanvasPixels * 4, 0);
    for (int py = 0; py < kCanvasPixels; ++py) {
        for (int px = 0; px < kCanvasPixels; ++px) {
            int hits = 0;
            for (int sy = 0; sy < kSamples; ++sy) {
                for (int sx = 0; sx < kSamples; ++sx) {
                    const double x =
                        (static_cast<double>(px) + (static_cast<double>(sx) + 0.5) / kSamples) / kScale;
                    const double y =
                        (static_cast<double>(py) + (static_cast<double>(sy) + 0.5) / kSamples) / kScale;
                    if (shape(x, y)) {
                        ++hits;
                    }
                }
            }
            if (hits == 0) {
                continue;
            }
            const auto alpha = static_cast<uint8_t>(
                std::lround(255.0 * static_cast<double>(hits) / (kSamples * kSamples))
            );
            const size_t offset = (static_cast<size_t>(py) * kCanvasPixels + px) * 4;
            // 预乘 BGRA 白色：RGB 与 A 均为覆盖率。AlwaysTemplate 渲染时由 tint 替换 RGB。
            pixels[offset + 0] = alpha;
            pixels[offset + 1] = alpha;
            pixels[offset + 2] = alpha;
            pixels[offset + 3] = alpha;
        }
    }
    auto source = std::make_shared<IconImageSource>(kCanvasPixels, kCanvasPixels, std::move(pixels));
    auto image = uiui::Image::fromSource(std::move(source), kScale);
    return image ? image->withRenderingMode(uiui::ImageRenderingMode::AlwaysTemplate) : nullptr;
}

} // namespace

std::shared_ptr<const uiui::Image> iconImage(IconName name) {
    static std::map<IconName, std::shared_ptr<const uiui::Image>> cache;
    const auto it = cache.find(name);
    if (it != cache.end()) {
        return it->second;
    }
    auto image = buildIcon(name);
    cache.emplace(name, image);
    return image;
}

} // namespace flashui