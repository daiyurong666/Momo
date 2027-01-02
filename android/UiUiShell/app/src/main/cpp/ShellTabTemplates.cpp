// ShellTabTemplates.cpp — 底栏五个 tab 的 UiUi 官方 TabBar 模板（94×54 pt，3x 位图）。
//
// 与 KitGallery `TabBarDemoScene` 的 `tabContent()` 等价：
//  - 透明底、白色预乘 BGRA 覆盖率图（TabBar ContentView 只取模板 alpha 作为材质/透镜的遮罩）；
//  - 图标 24×24 pt 顶部居中（中心 y=20），标题 10 pt 位于 y=35；
//  - normal 标题 Medium，selected 标题 Semibold，另交 `selectedContent` 供 LiquidLens 放大回放。

#include "ShellTabTemplates.h"

#include "MOMDesignTokens.h"

#include "Path/Path.h"
#include "Scene/ImageContent.h"
#include "UiUi/Text/AttributedString/AttributedString.h"
#include "UiUi/Text/Font/Font.h"
#include "UiUi/Text/StringLayout/StringLayout.h"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <limits>
#include <map>
#include <memory>
#include <numbers>
#include <string>
#include <tuple>
#include <utility>
#include <vector>

namespace {

constexpr double kCellWidth = 94.0;
constexpr double kCellHeight = 54.0;
constexpr double kDisplayScale = 3.0;
constexpr int kCellPixelsWide = static_cast<int>(kCellWidth * kDisplayScale);
constexpr int kCellPixelsHigh = static_cast<int>(kCellHeight * kDisplayScale);
constexpr double kIconSide = 24.0;
constexpr double kIconTop = 8.0;
// 第六十一轮审查修复（D4）：底栏标题接入系统字体缩放，但在 94×54pt 固定模板内限幅 8.5–12pt，
// 同时把标题槽位扩大到 15pt（y=33..48）避免放大后被栅格裁剪。
constexpr double kTitleTop = 33.0;
constexpr double kTitleHeight = 15.0;

inline double tabTitlePointSize() {
    const double scaled = 10.0 * mom::design::userFontScale();
    return std::max(8.5, std::min(12.0, scaled));
}
constexpr double kDesignSide = 24.0;
constexpr int kIconSamples = 4;

// 媒体库：圆角相框 + 太阳圆孔 + 山形镂空。
ipr::Path makeMediaLibraryIcon() {
    ipr::Path path = ipr::Path::roundedRectangle({3.0, 5.0, 18.0, 14.0}, 3.0);
    path.appendPath(ipr::Path::ellipse({6.2, 7.6, 3.8, 3.8}));
    ipr::Path mountain;
    mountain.moveToPoint({5.8, 17.0});
    mountain.addLineToPoint({9.5, 11.6});
    mountain.addLineToPoint({12.3, 14.8});
    mountain.addLineToPoint({14.4, 12.4});
    mountain.addLineToPoint({18.2, 17.0});
    mountain.closeSubpath();
    path.appendPath(mountain);
    return path;
}

// 快闪：闪电多边形。
ipr::Path makeFlashIcon() {
    ipr::Path path;
    path.moveToPoint({13.4, 1.8});
    path.addLineToPoint({4.6, 13.6});
    path.addLineToPoint({10.3, 13.6});
    path.addLineToPoint({9.8, 22.2});
    path.addLineToPoint({19.4, 9.8});
    path.addLineToPoint({12.8, 9.8});
    path.closeSubpath();
    return path;
}

// 发现：指南针外环（大圆 − 内圆）+ 45° 指针菱形。
ipr::Path makeDiscoverIcon() {
    ipr::Path path = ipr::Path::ellipse({2.2, 2.2, 19.6, 19.6});
    path.appendPath(ipr::Path::ellipse({4.6, 4.6, 14.8, 14.8}));
    ipr::Path needle;
    needle.moveToPoint({16.88, 7.12});
    needle.addLineToPoint({13.2, 13.2});
    needle.addLineToPoint({7.12, 16.88});
    needle.addLineToPoint({10.8, 10.8});
    needle.closeSubpath();
    path.appendPath(needle);
    return path;
}

// 订阅：dot.radiowaves.left.and.right —— 中心实心圆点 + 左右各三道向外扩散的弧形波纹。
ipr::Path makeSubscriptionsIcon() {
    constexpr double centerX = 12.0;
    constexpr double centerY = 12.0;
    constexpr double halfAngle = 40.0 * std::numbers::pi / 180.0;
    constexpr int arcSegments = 12;
    const double radii[3] = {5.0, 8.0, 11.0};
    constexpr double halfThickness = 0.85;

    ipr::Path path;
    path.appendPath(ipr::Path::ellipse({centerX - 2.5, centerY - 2.5, 5.0, 5.0}));

    for (double radius : radii) {
        for (int side = 0; side < 2; ++side) {
            const double centerAngle = side == 0 ? 0.0 : std::numbers::pi;
            const double outerRadius = radius + halfThickness;
            const double innerRadius = radius - halfThickness;
            for (int i = 0; i <= arcSegments; ++i) {
                const double t = static_cast<double>(i) / arcSegments;
                const double angle = centerAngle - halfAngle + 2.0 * halfAngle * t;
                const ipr::path::Vec2 point{
                    centerX + outerRadius * std::cos(angle), centerY + outerRadius * std::sin(angle)};
                if (i == 0) {
                    path.moveToPoint(point);
                } else {
                    path.addLineToPoint(point);
                }
            }
            for (int i = arcSegments; i >= 0; --i) {
                const double t = static_cast<double>(i) / arcSegments;
                const double angle = centerAngle - halfAngle + 2.0 * halfAngle * t;
                path.addLineToPoint(
                    {centerX + innerRadius * std::cos(angle), centerY + innerRadius * std::sin(angle)});
            }
            path.closeSubpath();
        }
    }
    return path;
}

// 设置：8 齿齿轮 + 中心圆孔。
ipr::Path makeSettingsIcon() {
    constexpr double centerX = 12.0;
    constexpr double centerY = 12.0;
    constexpr double outerRadius = 9.3;
    constexpr double innerRadius = 7.0;
    constexpr int teeth = 8;
    constexpr double toothHalfAngle = 0.16;
    constexpr double valleyMargin = 0.10;
    const double step = 2.0 * std::numbers::pi / teeth;

    const auto pointAt = [&](double radius, double angle) -> ipr::path::Vec2 {
        return {centerX + radius * std::cos(angle), centerY + radius * std::sin(angle)};
    };

    ipr::Path path;
    bool started = false;
    for (int i = 0; i < teeth; ++i) {
        const double angle = step * i;
        const double outerAngles[3] = {angle - toothHalfAngle, angle, angle + toothHalfAngle};
        for (double value : outerAngles) {
            const auto point = pointAt(outerRadius, value);
            if (!started) {
                path.moveToPoint(point);
                started = true;
            } else {
                path.addLineToPoint(point);
            }
        }
        const double valleyStart = angle + toothHalfAngle + valleyMargin;
        const double valleyEnd = angle + step - toothHalfAngle - valleyMargin;
        const double valleyAngles[3] = {valleyStart, (valleyStart + valleyEnd) * 0.5, valleyEnd};
        for (double value : valleyAngles) {
            path.addLineToPoint(pointAt(innerRadius, value));
        }
    }
    path.closeSubpath();
    path.appendPath(ipr::Path::ellipse({centerX - 3.2, centerY - 3.2, 6.4, 6.4}));
    return path;
}

// 把 ipr::Path 展开成一组折线轮廓，填充规则为 even-odd。
std::vector<std::vector<ipr::path::Vec2>> flattenContours(const ipr::Path &path) {
    std::vector<std::vector<ipr::path::Vec2>> contours;
    ipr::path::FlattenPolicy policy;
    for (const auto &subpath : ipr::path::subpathsOf(path.data())) {
        std::vector<ipr::path::Vec2> points;
        points.reserve(1 + subpath.segments.size() * 8);
        points.push_back(subpath.start);
        for (const auto &cubic : subpath.segments) {
            ipr::path::flatten(cubic, policy, points);
        }
        if (points.size() >= 3) {
            contours.push_back(std::move(points));
        }
    }
    return contours;
}

bool insideContours(const std::vector<std::vector<ipr::path::Vec2>> &contours, double x, double y) {
    int crossings = 0;
    for (const auto &points : contours) {
        const size_t count = points.size();
        for (size_t i = 0; i < count; ++i) {
            const auto &a = points[i];
            const auto &b = points[(i + 1) % count];
            if ((a.y > y) != (b.y > y)) {
                const double intersectX = a.x + (y - a.y) * (b.x - a.x) / (b.y - a.y);
                if (x < intersectX) {
                    ++crossings;
                }
            }
        }
    }
    return (crossings % 2) != 0;
}

ipr::Path iconPathForKind(ShellTabKind kind) {
    switch (kind) {
        case ShellTabKind::MediaLibrary: return makeMediaLibraryIcon();
        case ShellTabKind::Flash: return makeFlashIcon();
        case ShellTabKind::Discover: return makeDiscoverIcon();
        case ShellTabKind::Subscriptions: return makeSubscriptionsIcon();
        case ShellTabKind::Settings: return makeSettingsIcon();
    }
    return makeMediaLibraryIcon();
}

// 24×24 pt 图标覆盖率（3x = 72×72，4×4 超采样，值域 0..255）。
std::vector<uint8_t> rasterizeIconCoverage(ShellTabKind kind) {
    constexpr int side = static_cast<int>(kIconSide * kDisplayScale);
    std::vector<uint8_t> coverage(static_cast<size_t>(side) * side, 0);
    const auto contours = flattenContours(iconPathForKind(kind));
    if (contours.empty()) {
        return coverage;
    }
    for (int py = 0; py < side; ++py) {
        for (int px = 0; px < side; ++px) {
            int hits = 0;
            for (int sy = 0; sy < kIconSamples; ++sy) {
                for (int sx = 0; sx < kIconSamples; ++sx) {
                    const double x =
                        (static_cast<double>(px) + (static_cast<double>(sx) + 0.5) / kIconSamples) / kDisplayScale;
                    const double y =
                        (static_cast<double>(py) + (static_cast<double>(sy) + 0.5) / kIconSamples) / kDisplayScale;
                    if (insideContours(contours, x, y)) {
                        ++hits;
                    }
                }
            }
            if (hits > 0) {
                coverage[static_cast<size_t>(py) * side + px] = static_cast<uint8_t>(
                    std::lround(255.0 * static_cast<double>(hits) / (kIconSamples * kIconSamples))
                );
            }
        }
    }
    return coverage;
}

void compositeAlpha(std::vector<uint8_t> &mask, int width, int height, int originX, int originY,
                    const std::vector<uint8_t> &source, int sourceWidth, int sourceHeight) {
    for (int y = 0; y < sourceHeight; ++y) {
        const int dstY = originY + y;
        if (dstY < 0 || dstY >= height) {
            continue;
        }
        for (int x = 0; x < sourceWidth; ++x) {
            const int dstX = originX + x;
            if (dstX < 0 || dstX >= width) {
                continue;
            }
            const uint8_t srcAlpha = source[static_cast<size_t>(y) * sourceWidth + x];
            if (srcAlpha == 0) {
                continue;
            }
            uint8_t &dstAlpha = mask[static_cast<size_t>(dstY) * width + dstX];
            const int out = static_cast<int>(srcAlpha) +
                static_cast<int>(std::lround(static_cast<double>(dstAlpha) * (255 - srcAlpha) / 255.0));
            dstAlpha = static_cast<uint8_t>(std::min(255, out));
        }
    }
}

// 用 UiUi StringLayout 栅格化 10pt 中文标题（3x → 282×36 像素），返回 alpha 覆盖率。
std::vector<uint8_t> rasterizeTitleCoverage(const char *title, bool selected, double fontSize, int &outWidth, int &outHeight) {
    outWidth = 0;
    outHeight = 0;
    uiui::ParagraphStyle paragraph;
    paragraph.alignment = uiui::TextAlignment::Center;
    uiui::TextAttributes attributes;
    attributes.font = uiui::Font::systemFont(fontSize, selected ? uiui::FontWeight::Semibold : uiui::FontWeight::Medium);
    attributes.foregroundColor = uiui::Color::white();
    attributes.paragraphStyle = paragraph;
    const uiui::AttributedString attributed(std::string(title), attributes);
    const auto layout = uiui::StringLayout::create(attributed, {}, {{kCellWidth, kTitleHeight}});
    if (!layout) {
        return {};
    }
    const auto image = layout->image({kCellWidth, kTitleHeight}, kDisplayScale);
    if (!image) {
        return {};
    }
    const auto &source = image->source();
    if (!source) {
        return {};
    }
    const auto pixelSize = source->pixelSize();
    const int pixelWidth = static_cast<int>(std::lround(pixelSize.width));
    const int pixelHeight = static_cast<int>(std::lround(pixelSize.height));
    if (pixelWidth <= 0 || pixelHeight <= 0 || pixelWidth > kCellPixelsWide || pixelHeight > kCellPixelsHigh) {
        return {};
    }
    std::vector<uint8_t> bgra;
    if (!source->rasterize(
            static_cast<size_t>(pixelWidth),
            static_cast<size_t>(pixelHeight),
            pixelSize,
            bgra
        ) ||
        bgra.size() != static_cast<size_t>(pixelWidth) * pixelHeight * 4) {
        return {};
    }
    std::vector<uint8_t> coverage(static_cast<size_t>(pixelWidth) * pixelHeight, 0);
    for (size_t i = 0; i < coverage.size(); ++i) {
        coverage[i] = bgra[i * 4 + 3];
    }
    outWidth = pixelWidth;
    outHeight = pixelHeight;
    return coverage;
}

// 透明底预乘 BGRA 的 282×162 模板图像源：与 KitGallery PixelSource 约定一致，
// 要求 contentSize == pixelSize()，只接受同尺寸或更大的目标画布。
class TemplateImageSource final : public ipr::ImageSource {
    public:
    TemplateImageSource(size_t width, size_t height, std::vector<uint8_t> pixels)
        : width_(width), height_(height), pixels_(std::move(pixels)) {}

    ipr::Size pixelSize() const override {
        return {static_cast<double>(width_), static_cast<double>(height_)};
    }

    bool rasterize(size_t width, size_t height, ipr::Size contentSize, std::vector<uint8_t> &pixels) const override {
        if (contentSize != pixelSize() || width < width_ || height < height_) {
            return false;
        }
        pixels.assign(width * height * 4, 0);
        for (size_t row = 0; row < height_; ++row) {
            std::memcpy(pixels.data() + row * width * 4, pixels_.data() + row * width_ * 4, width_ * 4);
        }
        return true;
    }

    private:
    size_t width_;
    size_t height_;
    std::vector<uint8_t> pixels_;
};

std::shared_ptr<ipr::LayerContent> buildTemplate(ShellTabKind kind, const char *title, bool selected, double titleFontSize) {
    std::vector<uint8_t> mask(static_cast<size_t>(kCellPixelsWide) * kCellPixelsHigh, 0);

    const auto iconCoverage = rasterizeIconCoverage(kind);
    const int iconSide = static_cast<int>(kIconSide * kDisplayScale);
    const int iconX = static_cast<int>(std::lround((kCellWidth - kIconSide) * 0.5 * kDisplayScale));
    const int iconY = static_cast<int>(std::lround(kIconTop * kDisplayScale));
    compositeAlpha(mask, kCellPixelsWide, kCellPixelsHigh, iconX, iconY, iconCoverage, iconSide, iconSide);

    int titleWidth = 0;
    int titleHeight = 0;
    const auto titleCoverage = rasterizeTitleCoverage(title, selected, titleFontSize, titleWidth, titleHeight);
    if (!titleCoverage.empty()) {
        const int titleX = (kCellPixelsWide - titleWidth) / 2;
        const int titleY = static_cast<int>(std::lround(kTitleTop * kDisplayScale));
        compositeAlpha(mask, kCellPixelsWide, kCellPixelsHigh, titleX, titleY, titleCoverage, titleWidth, titleHeight);
    }

    // 模板只提供 alpha 覆盖率：白色预乘 BGRA（RGB = A = coverage）。
    std::vector<uint8_t> pixels(static_cast<size_t>(kCellPixelsWide) * kCellPixelsHigh * 4, 0);
    for (size_t i = 0; i < mask.size(); ++i) {
        const uint8_t alpha = mask[i];
        pixels[i * 4 + 0] = alpha;
        pixels[i * 4 + 1] = alpha;
        pixels[i * 4 + 2] = alpha;
        pixels[i * 4 + 3] = alpha;
    }
    auto content = std::make_shared<ipr::ImageContent>(
        std::make_shared<TemplateImageSource>(
            static_cast<size_t>(kCellPixelsWide),
            static_cast<size_t>(kCellPixelsHigh),
            std::move(pixels)
        )
    );
    content->setScale(kDisplayScale);
    return content;
}

std::shared_ptr<ipr::LayerContent> templateFor(ShellTabKind kind, bool selected) {
    // 缓存键必须带限幅后的标题字号（百分之一 pt），系统字号变化时不会命中旧栅格。
    const double fontSize = tabTitlePointSize();
    const int fontKey = static_cast<int>(std::lround(fontSize * 100.0));
    static std::map<std::tuple<size_t, bool, int>, std::shared_ptr<ipr::LayerContent>> cache;
    const auto key = std::make_tuple(static_cast<size_t>(kind), selected, fontKey);
    const auto it = cache.find(key);
    if (it != cache.end()) {
        return it->second;
    }
    const auto descriptor = shellTabDescriptorAt(static_cast<size_t>(kind));
    auto content = buildTemplate(kind, descriptor.title, selected, fontSize);
    cache.emplace(key, content);
    return content;
}

} // namespace

const ShellTabDescriptor &shellTabDescriptorAt(size_t index) {
    static const ShellTabDescriptor descriptors[kShellTabCount] = {
        {ShellTabKind::MediaLibrary, "media_library", "媒体库"},
        {ShellTabKind::Flash, "flash", "快闪"},
        {ShellTabKind::Discover, "discover", "发现"},
        {ShellTabKind::Subscriptions, "subscriptions", "订阅"},
        {ShellTabKind::Settings, "settings", "设置"},
    };
    if (index >= kShellTabCount) {
        index = kShellTabCount - 1;
    }
    return descriptors[index];
}

std::vector<uiui::TabBarItem> shellTabBarItems(const std::vector<size_t> &tabIndices) {
    std::vector<uiui::TabBarItem> items;
    items.reserve(tabIndices.size());
    for (size_t index : tabIndices) {
        const auto &descriptor = shellTabDescriptorAt(index);
        uiui::TabBarItem item;
        item.identifier = descriptor.identifier;
        item.title = descriptor.title;
        item.content = templateFor(descriptor.kind, false);
        item.selectedContent = templateFor(descriptor.kind, true);
        item.enabled = true;
        items.push_back(std::move(item));
    }
    return items;
}