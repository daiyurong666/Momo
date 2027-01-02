// SettingsIcons.cpp — 设置页图标的解析式绘制（24x24 单元框 → 72x72 模板像素）。

#include "SettingsIcons.h"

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

namespace settingsui {

namespace {

constexpr double kPi = 3.14159265358979323846;
constexpr double kScale = 3.0;
constexpr int kCanvasPixels = 72;
constexpr int kSamples = 4;

double rad(double degrees) { return degrees * kPi / 180.0; }

bool inCircle(double x, double y, double cx, double cy, double r) {
    const double dx = x - cx;
    const double dy = y - cy;
    return dx * dx + dy * dy <= r * r;
}

bool inEllipse(double x, double y, double cx, double cy, double rx, double ry) {
    const double dx = (x - cx) / rx;
    const double dy = (y - cy) / ry;
    return dx * dx + dy * dy <= 1.0;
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
    return inCircle(x, y, px, py, r);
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
            if (x < intersectX) ++crossings;
        }
    }
    return (crossings & 1) != 0;
}

bool angleWithin(double angle, double start, double end) {
    auto normalize = [](double value) {
        double v = std::fmod(value, 360.0);
        if (v < 0.0) v += 360.0;
        return v;
    };
    const double a = normalize(angle), s = normalize(start), e = normalize(end);
    if (s <= e) return a >= s && a <= e;
    return a >= s || a <= e;
}

bool inArc(double x, double y, double cx, double cy, double r, double halfWidth, double startDeg, double endDeg) {
    const double dx = x - cx, dy = y - cy;
    const double dist = std::hypot(dx, dy);
    if (std::abs(dist - r) <= halfWidth) {
        const double angle = std::atan2(dy, dx) * 180.0 / kPi;
        if (angleWithin(angle, startDeg, endDeg)) return true;
    }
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

Shape outlineRounded(double x0, double y0, double w, double h, double r, double t) {
    return [=](double x, double y) {
        return inRoundedRect(x, y, x0, y0, w, h, r) &&
               !inRoundedRect(x, y, x0 + t, y0 + t, w - t * 2, h - t * 2, std::max(0.5, r - t));
    };
}

Shape ring(double cx, double cy, double r, double t) {
    return [=](double x, double y) { return inCircle(x, y, cx, cy, r) && !inCircle(x, y, cx, cy, r - t); };
}

Shape downArrow(double cx, double top, double bottom, double head) {
    return [=](double x, double y) {
        return inCapsule(x, y, cx, top, cx, bottom, 1.05) ||
               inCapsule(x, y, cx - head, bottom - head * 0.9, cx, bottom, 1.05) ||
               inCapsule(x, y, cx + head, bottom - head * 0.9, cx, bottom, 1.05);
    };
}

Shape upArrow(double cx, double top, double bottom, double head) {
    return [=](double x, double y) {
        return inCapsule(x, y, cx, top, cx, bottom, 1.05) ||
               inCapsule(x, y, cx - head, top + head * 0.9, cx, top, 1.05) ||
               inCapsule(x, y, cx + head, top + head * 0.9, cx, top, 1.05);
    };
}

Shape star4(double cx, double cy, double r) {
    return [=](double x, double y) {
        const double ax = std::abs(x - cx);
        const double ay = std::abs(y - cy);
        return std::sqrt(ax) + std::sqrt(ay) <= std::sqrt(r);
    };
}

Shape makeIconShape(IconName name) {
    switch (name) {
        case IconName::Tray: {
            const auto outer = outlineRounded(3.0, 4.2, 18.0, 15.6, 4.2, 2.0);
            const auto slot = [](double x, double y) { return inCapsule(x, y, 7.4, 12.8, 16.6, 12.8, 1.0); };
            return [outer, slot](double x, double y) { return outer(x, y) || slot(x, y); };
        }
        case IconName::Folder: {
            return [](double x, double y) {
                return inPolygon(x, y, {{2.6, 6.6}, {9.4, 6.6}, {11.2, 8.6}, {21.4, 8.6}, {21.4, 19.2}, {2.6, 19.2}}) &&
                       !inPolygon(x, y, {{4.6, 8.4}, {11.0, 8.4}, {12.4, 10.4}, {19.4, 10.4}, {19.4, 17.2}, {4.6, 17.2}});
            };
        }
        case IconName::CloudDownload: {
            const auto cloud = [](double x, double y) {
                return inCircle(x, y, 8.0, 11.5, 4.4) || inCircle(x, y, 13.2, 9.6, 5.2) ||
                       inCircle(x, y, 17.3, 12.6, 3.8) || inRoundedRect(x, y, 5.6, 11.4, 14.8, 5.2, 2.6);
            };
            const auto arrow = downArrow(12.2, 9.0, 17.4, 2.5);
            return [cloud, arrow](double x, double y) { return cloud(x, y) && !arrow(x, y); };
        }
        case IconName::Captions: {
            const auto frame = outlineRounded(2.6, 5.0, 18.8, 14.0, 3.2, 1.9);
            return [frame](double x, double y) {
                return frame(x, y) || inCapsule(x, y, 6.4, 10.0, 10.8, 10.0, 1.0) ||
                       inCapsule(x, y, 13.2, 10.0, 17.6, 10.0, 1.0) ||
                       inCapsule(x, y, 6.4, 14.2, 14.8, 14.2, 1.0);
            };
        }
        case IconName::Play:
            return [](double x, double y) {
                return inPolygon(x, y, {{7.2, 4.8}, {19.2, 12.0}, {7.2, 19.2}}) ||
                       inCapsule(x, y, 7.6, 5.8, 7.6, 18.2, 0.9);
            };
        case IconName::Sparkles: {
            const auto a = star4(10.0, 12.4, 7.4);
            const auto b = star4(18.4, 6.2, 3.8);
            const auto c = star4(18.8, 17.0, 2.8);
            return [a, b, c](double x, double y) { return a(x, y) || b(x, y) || c(x, y); };
        }
        case IconName::Bolt: {
            const auto circle = ring(12.0, 12.0, 9.2, 1.45);
            const auto bolt = [](double x, double y) {
                return inPolygon(x, y, {{13.6, 4.0}, {7.2, 12.7}, {11.5, 12.7}, {10.3, 20.0}, {17.0, 10.9}, {12.7, 10.9}});
            };
            return [circle, bolt](double x, double y) { return circle(x, y) || bolt(x, y); };
        }
        case IconName::Share: {
            const auto box = outlineRounded(4.0, 9.4, 16.0, 10.4, 3.0, 1.7);
            return [box](double x, double y) {
                const bool bottomBox = box(x, y) && !(y < 10.4 && x > 8.0 && x < 16.0);
                const bool stem = inCapsule(x, y, 12.0, 13.5, 12.0, 4.6, 1.45);
                const bool head = inCapsule(x, y, 12.0, 3.8, 8.4, 7.1, 1.25) ||
                                  inCapsule(x, y, 12.0, 3.8, 15.6, 7.1, 1.25);
                return bottomBox || stem || head;
            };
        }
        case IconName::Clipboard: {
            const auto board = outlineRounded(5.0, 5.2, 14.0, 15.4, 3.2, 1.55);
            const auto tab = outlineRounded(8.4, 3.0, 7.2, 4.4, 1.7, 1.4);
            return [board, tab](double x, double y) { return board(x, y) || tab(x, y); };
        }
        case IconName::Key: {
            return [](double x, double y) {
                const bool bow = ring(7.8, 12.0, 4.4, 2.0)(x, y);
                const bool stem = inCapsule(x, y, 12.0, 12.0, 20.8, 12.0, 1.25);
                const bool teeth = inCapsule(x, y, 17.2, 12.0, 17.2, 15.4, 1.15) ||
                                   inCapsule(x, y, 20.4, 12.0, 20.4, 15.2, 1.15);
                return bow || stem || teeth;
            };
        }
        case IconName::Palette: {
            const auto disk = [](double x, double y) { return inCircle(x, y, 12.0, 12.0, 9.6); };
            const auto holes = [](double x, double y) {
                return inCircle(x, y, 8.2, 8.4, 2.0) || inCircle(x, y, 14.6, 7.8, 2.0) ||
                       inCircle(x, y, 17.1, 12.4, 1.9) || inCircle(x, y, 10.4, 13.4, 2.0);
            };
            return subtract(disk, holes);
        }
        case IconName::AppGrid: {
            return [](double x, double y) {
                return inRoundedRect(x, y, 3.4, 3.4, 7.0, 7.0, 2.0) ||
                       inRoundedRect(x, y, 13.6, 3.4, 7.0, 7.0, 2.0) ||
                       inRoundedRect(x, y, 3.4, 13.6, 7.0, 7.0, 2.0) ||
                       inRoundedRect(x, y, 13.6, 13.6, 7.0, 7.0, 2.0);
            };
        }
        case IconName::EyeSlash: {
            const auto eye = [](double x, double y) {
                const bool outline = inEllipse(x, y, 12.0, 12.0, 9.6, 5.8) && !inEllipse(x, y, 12.0, 12.0, 7.6, 4.0);
                const bool iris = ring(12.0, 12.0, 2.6, 1.6)(x, y);
                return outline || iris;
            };
            const auto slash = [](double x, double y) { return inCapsule(x, y, 4.0, 4.2, 20.0, 19.8, 1.15); };
            return [eye, slash](double x, double y) { return slash(x, y) || eye(x, y); };
        }
        case IconName::Box: {
            const auto outer = outlineRounded(3.2, 6.4, 17.6, 13.6, 3.2, 1.9);
            const auto lid = [](double x, double y) {
                return inCapsule(x, y, 4.4, 4.4, 19.6, 4.4, 1.3) ||
                       inCapsule(x, y, 8.8, 11.0, 15.2, 11.0, 1.0);
            };
            return [outer, lid](double x, double y) { return outer(x, y) || lid(x, y); };
        }
        case IconName::Chart: {
            return [](double x, double y) {
                return inRoundedRect(x, y, 4.4, 12.6, 3.4, 7.2, 1.0) ||
                       inRoundedRect(x, y, 10.2, 7.8, 3.4, 12.0, 1.0) ||
                       inRoundedRect(x, y, 16.0, 4.0, 3.4, 15.8, 1.0);
            };
        }
        case IconName::Wifi: {
            return [](double x, double y) {
                const bool a = inArc(x, y, 12.0, 19.6, 4.2, 1.0, 205.0, 335.0);
                const bool b = inArc(x, y, 12.0, 19.6, 7.6, 1.0, 205.0, 335.0);
                const bool c = inArc(x, y, 12.0, 19.6, 11.0, 1.0, 205.0, 335.0);
                const bool dot = inCircle(x, y, 12.0, 19.0, 1.55);
                return a || b || c || dot;
            };
        }
        case IconName::Archive: {
            const auto outer = outlineRounded(3.2, 7.0, 17.6, 12.8, 3.0, 1.9);
            const auto lid = [](double x, double y) {
                return inCapsule(x, y, 4.2, 4.4, 19.8, 4.4, 1.45) ||
                       inCapsule(x, y, 9.2, 11.6, 14.8, 11.6, 1.0);
            };
            return [outer, lid](double x, double y) { return outer(x, y) || lid(x, y); };
        }
        case IconName::Update:
        case IconName::Sync: {
            return [](double x, double y) {
                const bool a = inArc(x, y, 12.0, 12.0, 7.8, 1.1, 25.0, 160.0);
                const bool b = inArc(x, y, 12.0, 12.0, 7.8, 1.1, 205.0, 340.0);
                const bool h1 = inPolygon(x, y, {{19.2, 6.2}, {20.0, 11.2}, {15.2, 9.4}});
                const bool h2 = inPolygon(x, y, {{4.8, 17.8}, {4.0, 12.8}, {8.8, 14.6}});
                return a || b || h1 || h2;
            };
        }
        case IconName::DocText: {
            const auto outer = outlineRounded(4.4, 2.8, 15.2, 18.4, 2.8, 1.8);
            return [outer](double x, double y) {
                return outer(x, y) || inCapsule(x, y, 8.0, 8.2, 16.2, 8.2, 0.95) ||
                       inCapsule(x, y, 8.0, 12.0, 16.2, 12.0, 0.95) ||
                       inCapsule(x, y, 8.0, 15.8, 13.6, 15.8, 0.95);
            };
        }
        case IconName::Export: {
            const auto box = [](double x, double y) {
                return inCapsule(x, y, 4.8, 14.0, 4.8, 19.4, 1.2) ||
                       inCapsule(x, y, 19.2, 14.0, 19.2, 19.4, 1.2) ||
                       inCapsule(x, y, 4.8, 19.4, 19.2, 19.4, 1.2);
            };
            const auto arrow = upArrow(12.0, 4.6, 15.2, 3.2);
            return [box, arrow](double x, double y) { return box(x, y) || arrow(x, y); };
        }
        case IconName::ChevronLeft:
            return [](double x, double y) {
                return inCapsule(x, y, 15.0, 4.6, 7.8, 12.0, 1.55) ||
                       inCapsule(x, y, 7.8, 12.0, 15.0, 19.4, 1.55);
            };
        case IconName::ChevronRight:
            return [](double x, double y) {
                return inCapsule(x, y, 9.0, 4.6, 16.2, 12.0, 1.55) ||
                       inCapsule(x, y, 16.2, 12.0, 9.0, 19.4, 1.55);
            };
        case IconName::Xmark:
            return [](double x, double y) {
                return inCapsule(x, y, 6.0, 6.0, 18.0, 18.0, 1.55) ||
                       inCapsule(x, y, 18.0, 6.0, 6.0, 18.0, 1.55);
            };
        case IconName::Checkmark:
            return [](double x, double y) {
                return inCapsule(x, y, 4.8, 12.8, 9.8, 17.8, 1.65) ||
                       inCapsule(x, y, 9.8, 17.8, 19.2, 6.8, 1.65);
            };
        case IconName::Plus:
            return [](double x, double y) {
                return inCapsule(x, y, 12.0, 4.6, 12.0, 19.4, 1.55) ||
                       inCapsule(x, y, 4.6, 12.0, 19.4, 12.0, 1.55);
            };
        case IconName::Trash: {
            const auto can = outlineRounded(6.2, 7.6, 11.6, 13.2, 2.4, 1.8);
            return [can](double x, double y) {
                return can(x, y) || inCapsule(x, y, 4.4, 5.2, 19.6, 5.2, 1.3) ||
                       inCapsule(x, y, 9.6, 3.0, 14.4, 3.0, 1.2) ||
                       inCapsule(x, y, 10.0, 10.8, 10.0, 17.4, 0.85) ||
                       inCapsule(x, y, 14.0, 10.8, 14.0, 17.4, 0.85);
            };
        }
        case IconName::ArrowLeftRight:
            return [](double x, double y) {
                return inCapsule(x, y, 4.4, 12.0, 19.6, 12.0, 1.3) ||
                       inPolygon(x, y, {{4.2, 12.0}, {9.4, 8.2}, {9.4, 15.8}}) ||
                       inPolygon(x, y, {{19.8, 12.0}, {14.6, 8.2}, {14.6, 15.8}});
            };
        case IconName::Pip: {
            const auto outer = outlineRounded(2.8, 4.6, 18.4, 14.8, 3.2, 1.8);
            const auto inner = [](double x, double y) { return inRoundedRect(x, y, 12.2, 11.2, 6.8, 5.6, 1.6); };
            return [outer, inner](double x, double y) { return outer(x, y) || inner(x, y); };
        }
        case IconName::ForwardEnd:
            return [](double x, double y) {
                return inPolygon(x, y, {{4.2, 5.2}, {15.0, 12.0}, {4.2, 18.8}}) ||
                       inRoundedRect(x, y, 16.6, 5.0, 3.2, 14.0, 1.3);
            };
        case IconName::Person:
            return [](double x, double y) {
                const bool head = ring(12.0, 8.0, 3.5, 1.85)(x, y);
                const bool shoulders = inArc(x, y, 12.0, 21.4, 7.8, 1.95, 198.0, 342.0);
                return head || shoulders;
            };
        case IconName::Gear:
            return [](double x, double y) {
                const bool body = ring(12.0, 12.0, 7.0, 1.9)(x, y);
                if (body) return true;
                for (int i = 0; i < 8; ++i) {
                    const double angle = static_cast<double>(i) * kPi / 4.0;
                    const double ax = 12.0 + std::cos(angle) * 7.0;
                    const double ay = 12.0 + std::sin(angle) * 7.0;
                    const double bx = 12.0 + std::cos(angle) * 10.1;
                    const double by = 12.0 + std::sin(angle) * 10.1;
                    if (inCapsule(x, y, ax, ay, bx, by, 1.35)) return true;
                }
                return false;
            };
        case IconName::Speedometer:
            return [](double x, double y) {
                const bool arc = inArc(x, y, 12.0, 17.4, 9.4, 1.2, 200.0, 340.0);
                const bool needle = inCapsule(x, y, 12.0, 16.2, 16.2, 9.6, 1.15);
                const bool hub = inCircle(x, y, 12.0, 16.6, 1.8);
                return arc || needle || hub;
            };
        case IconName::Timer:
            return [](double x, double y) {
                const bool circle = ring(12.0, 13.0, 8.0, 1.8)(x, y);
                const bool crown = inCapsule(x, y, 9.8, 3.2, 14.2, 3.2, 1.2);
                const bool hands = inCapsule(x, y, 12.0, 8.2, 12.0, 13.2, 1.1) ||
                                   inCapsule(x, y, 12.0, 13.2, 15.6, 15.2, 1.1);
                return circle || crown || hands;
            };
        case IconName::Tv:
            return [](double x, double y) {
                const auto frame = outlineRounded(2.8, 5.0, 18.4, 12.8, 3.0, 1.8)(x, y);
                const bool stand = inCapsule(x, y, 8.6, 20.2, 15.4, 20.2, 1.15) ||
                                   inCapsule(x, y, 12.0, 17.8, 12.0, 20.2, 1.05);
                const bool bars = inCapsule(x, y, 8.2, 9.6, 8.2, 13.4, 1.05) ||
                                  inCapsule(x, y, 11.6, 8.0, 11.6, 13.4, 1.05) ||
                                  inCapsule(x, y, 15.2, 10.6, 15.2, 13.4, 1.05);
                return frame || stand || bars;
            };
        case IconName::Scope:
            return [](double x, double y) {
                return ring(12.0, 12.0, 7.6, 1.8)(x, y) ||
                       inCapsule(x, y, 12.0, 6.2, 12.0, 9.0, 1.05) ||
                       inCapsule(x, y, 12.0, 15.0, 12.0, 17.8, 1.05) ||
                       inCapsule(x, y, 6.2, 12.0, 9.0, 12.0, 1.05) ||
                       inCapsule(x, y, 15.0, 12.0, 17.8, 12.0, 1.05);
            };
        case IconName::Theater: {
            return [](double x, double y) {
                const auto maskA = [](double x, double y) {
                    return inCircle(x, y, 8.2, 12.0, 5.0) && !inCircle(x, y, 6.4, 11.0, 1.25) &&
                           !inCircle(x, y, 10.0, 11.0, 1.25);
                };
                const auto maskB = [](double x, double y) {
                    return inCircle(x, y, 15.8, 12.0, 5.0) && !inCircle(x, y, 14.0, 11.0, 1.25) &&
                           !inCircle(x, y, 17.6, 11.0, 1.25);
                };
                return maskA(x, y) || maskB(x, y);
            };
        }
        case IconName::Info:
            return [](double x, double y) {
                return ring(12.0, 12.0, 9.2, 1.8)(x, y) || inCircle(x, y, 12.0, 8.0, 1.2) ||
                       inCapsule(x, y, 12.0, 11.0, 12.0, 16.6, 1.1);
            };
        case IconName::Viewfinder:
        case IconName::Recognition: {
            return [](double x, double y) {
                const double r = 1.15;
                const bool corners = inCapsule(x, y, 4.1, 10.2, 4.1, 4.1, r) ||
                                     inCapsule(x, y, 4.1, 4.1, 10.2, 4.1, r) ||
                                     inCapsule(x, y, 19.9, 10.2, 19.9, 4.1, r) ||
                                     inCapsule(x, y, 19.9, 4.1, 13.8, 4.1, r) ||
                                     inCapsule(x, y, 4.1, 13.8, 4.1, 19.9, r) ||
                                     inCapsule(x, y, 4.1, 19.9, 10.2, 19.9, r) ||
                                     inCapsule(x, y, 19.9, 13.8, 19.9, 19.9, r) ||
                                     inCapsule(x, y, 19.9, 19.9, 13.8, 19.9, r);
                return corners || ring(12.0, 12.0, 2.6, 1.5)(x, y);
            };
        }
        case IconName::ArrowDownCircle:
        case IconName::Download:
            return [](double x, double y) {
                const bool ringPart = ring(12.0, 12.0, 9.4, 1.8)(x, y);
                const auto arrow = downArrow(12.0, 7.2, 14.8, 2.8);
                return ringPart || arrow(x, y);
            };
        case IconName::Duplicate: {
            const auto a = outlineRounded(4.0, 3.6, 12.8, 12.8, 2.8, 1.8);
            const auto b = outlineRounded(7.6, 7.2, 12.4, 12.8, 2.8, 1.8);
            return [a, b](double x, double y) { return a(x, y) || b(x, y); };
        }
        case IconName::Memory: {
            const auto chip = outlineRounded(5.0, 5.0, 14.0, 14.0, 3.0, 1.8);
            return [chip](double x, double y) {
                const bool pins = inCapsule(x, y, 8.0, 2.8, 8.0, 5.4, 1.0) ||
                                  inCapsule(x, y, 12.0, 2.8, 12.0, 5.4, 1.0) ||
                                  inCapsule(x, y, 16.0, 2.8, 16.0, 5.4, 1.0) ||
                                  inCapsule(x, y, 8.0, 18.6, 8.0, 21.2, 1.0) ||
                                  inCapsule(x, y, 12.0, 18.6, 12.0, 21.2, 1.0) ||
                                  inCapsule(x, y, 16.0, 18.6, 16.0, 21.2, 1.0) ||
                                  inCapsule(x, y, 2.8, 9.0, 5.4, 9.0, 1.0) ||
                                  inCapsule(x, y, 2.8, 14.0, 5.4, 14.0, 1.0) ||
                                  inCapsule(x, y, 18.6, 9.0, 21.2, 9.0, 1.0) ||
                                  inCapsule(x, y, 18.6, 14.0, 21.2, 14.0, 1.0);
                return chip(x, y) || pins;
            };
        }
        case IconName::Photo: {
            const auto frame = outlineRounded(3.0, 4.2, 18.0, 15.6, 3.2, 1.8);
            return [frame](double x, double y) {
                return frame(x, y) || inCircle(x, y, 8.4, 9.4, 1.8) ||
                       inPolygon(x, y, {{5.8, 17.2}, {10.8, 12.2}, {14.2, 15.4}, {16.4, 13.2}, {19.2, 16.8}});
            };
        }
        case IconName::Video: {
            const auto frame = outlineRounded(2.8, 5.6, 18.4, 12.8, 3.0, 1.8);
            const auto play = [](double x, double y) { return inPolygon(x, y, {{9.6, 8.8}, {15.4, 12.0}, {9.6, 15.2}}); };
            return [frame, play](double x, double y) { return frame(x, y) || play(x, y); };
        }
        case IconName::Scan: {
            const auto corners = [](double x, double y) {
                const double r = 1.15;
                return inCapsule(x, y, 4.1, 10.0, 4.1, 4.1, r) || inCapsule(x, y, 4.1, 4.1, 10.0, 4.1, r) ||
                       inCapsule(x, y, 20.0, 10.0, 20.0, 4.1, r) || inCapsule(x, y, 20.0, 4.1, 14.1, 4.1, r) ||
                       inCapsule(x, y, 4.1, 14.0, 4.1, 20.0, r) || inCapsule(x, y, 4.1, 20.0, 10.0, 20.0, r) ||
                       inCapsule(x, y, 20.0, 14.0, 20.0, 20.0, r) || inCapsule(x, y, 20.0, 20.0, 14.1, 20.0, r);
            };
            return [corners](double x, double y) {
                return corners(x, y) || inCapsule(x, y, 6.6, 12.0, 17.4, 12.0, 1.1);
            };
        }
        case IconName::Import: {
            const auto tray = [](double x, double y) {
                return inCapsule(x, y, 4.6, 13.4, 4.6, 19.4, 1.2) ||
                       inCapsule(x, y, 19.4, 13.4, 19.4, 19.4, 1.2) ||
                       inCapsule(x, y, 4.6, 19.4, 19.4, 19.4, 1.2);
            };
            const auto arrow = downArrow(12.0, 4.2, 14.6, 3.0);
            return [tray, arrow](double x, double y) { return tray(x, y) || arrow(x, y); };
        }
        case IconName::Unscraped:
            return makeIconShape(IconName::Tray);
        case IconName::LocalMedia: {
            const auto folder = makeIconShape(IconName::Folder);
            const auto play = [](double x, double y) { return inPolygon(x, y, {{9.6, 9.6}, {15.2, 12.6}, {9.6, 15.6}}); };
            return [folder, play](double x, double y) { return folder(x, y) || play(x, y); };
        }
        case IconName::Heart:
            return [](double x, double y) {
                return inCircle(x, y, 7.8, 9.0, 4.1) ||
                       inCircle(x, y, 16.2, 9.0, 4.1) ||
                       inPolygon(x, y, {{4.0, 11.2}, {20.0, 11.2}, {12.0, 21.0}});
            };
        case IconName::Empty:
            return outlineRounded(4.0, 4.0, 16.0, 16.0, 4.0, 1.8);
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
                std::memcpy(pixels.data() + (y * width + x) * 4,
                            pixels_.data() + (sourceY * width_ + sourceX) * 4, 4);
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
                    const double x = (static_cast<double>(px) + (static_cast<double>(sx) + 0.5) / kSamples) / kScale;
                    const double y = (static_cast<double>(py) + (static_cast<double>(sy) + 0.5) / kSamples) / kScale;
                    if (shape(x, y)) ++hits;
                }
            }
            if (hits == 0) continue;
            const auto alpha = static_cast<uint8_t>(std::lround(255.0 * hits / (kSamples * kSamples)));
            const size_t offset = (static_cast<size_t>(py) * kCanvasPixels + px) * 4;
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
    if (it != cache.end()) return it->second;
    auto image = buildIcon(name);
    cache.emplace(name, image);
    return image;
}

} // namespace settingsui