// DiscoverSubscriptionPages.cpp — 发现页（5 子模块完整页面流）+ 订阅页（Hub 广场/详情/来源运行时/BOX 详情）。
// 仅使用 UiUi 官方组件（View / Label / ImageView / ScrollView / VisualEffectView / GlassEffect）与本地图标。
// GatePhase 状态机（idle/loading/challenge/confirming/verifying/ready/failed）由 Kotlin GateWebSession 驱动，本页仅呈现。
#include "DiscoverSubscriptionPages.h"

#include <mutex>
#include <optional>

#include "AsyncImageDecoder.h"
#include "FlashIcons.h"
#include "SettingsIcons.h"
#include "MOMDesignTokens.h"
#include "MOMLayoutMetrics.h"
#include "SpringSheetDrag.h"
#include "momui/PageTransition.h"
#include "momui/InteractiveEdgeBackController.h"
#include "momui/PressFeedbackTapGestureRecognizer.h"
#include "momui/SearchBarView.h"
#include "momui/SheetPresentationKit.h"
#include "UiUiAndroidTextInputBridge.h"

#include "UiUi/Animation/ViewAnimation/ViewAnimation.h"
#include "UiUi/Colors/Color.h"
#include "UiUi/Events/EventDispatcher.h"
#include "UiUi/Events/Timer/Timer.h"
#include "UiUi/Gestures/PanGestureRecognizer/PanGestureRecognizer.h"
#include "UiUi/Gestures/PinchGestureRecognizer/PinchGestureRecognizer.h"
#include "UiUi/Gestures/LongPressGestureRecognizer/LongPressGestureRecognizer.h"
#include "UiUi/Gestures/TapGestureRecognizer/TapGestureRecognizer.h"
#include "UiUi/Images/Image.h"
#include "UiUi/Menus/Action/Action.h"
#include "UiUi/Menus/ContextMenuConfiguration/ContextMenuConfiguration.h"
#include "UiUi/Menus/ContextMenuInteraction/ContextMenuInteraction.h"
#include "UiUi/Menus/Menu/Menu.h"
#include "UiUi/Text/Font/Font.h"
#include "UiUi/Traits/TraitCollection.h"
#include "UiUi/Views/ActivityIndicatorView/ActivityIndicatorView.h"
#include "UiUi/Views/ImageView/ImageView.h"
#include "UiUi/Views/Label/Label.h"
#include "UiUi/Views/ScrollView/ScrollView.h"
#include "UiUi/Views/TextInput/TextInputView.h"
#include "UiUi/Views/View/View.h"
#include "UiUi/Views/VisualEffectView/VisualEffectView.h"
#include "UiUi/VisualEffects/GlassEffect.h"

#include <algorithm>
#include <array>
#include <chrono>
#include <charconv>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <functional>
#include <limits>
#include <map>
#include <memory>
#include <set>
#include <sstream>
#include <string>
#include <string_view>
#include <tuple>
#include <unordered_map>
#include <utility>
#include <vector>

namespace {

using settingsui::IconName;
using uiui::ActivityIndicatorView;
using uiui::ActivityIndicatorViewStyle;
using uiui::Color;
using uiui::Font;
using uiui::FontWeight;
using uiui::ImageView;
using uiui::Label;
using uiui::ScrollView;
using uiui::View;
using uiui::VisualEffectView;

constexpr double kCardRadius = 22.0;
constexpr double kBottomBarClearance = 114.0;

Color hexColor(uint32_t rgb, float alpha = 1.0f) {
    return Color(
        static_cast<float>((rgb >> 16) & 0xFF) / 255.0f,
        static_cast<float>((rgb >> 8) & 0xFF) / 255.0f,
        static_cast<float>(rgb & 0xFF) / 255.0f,
        alpha
    );
}

std::string oneClock(long long ms) {
    const long long total = ms > 0 ? ms / 1000LL : 0LL;
    const long long hours = total / 3600LL;
    const long long minutes = (total % 3600LL) / 60LL;
    const long long seconds = total % 60LL;
    char buffer[32];
    if (hours > 0) {
        std::snprintf(buffer, sizeof(buffer), "%02lld:%02lld:%02lld", hours, minutes, seconds);
    } else {
        std::snprintf(buffer, sizeof(buffer), "%02lld:%02lld", minutes, seconds);
    }
    return std::string(buffer);
}

std::string oneCountText(int value) {
    char buffer[40];
    if (value >= 100000000) {
        std::snprintf(buffer, sizeof(buffer), "%.1f亿", static_cast<double>(value) / 100000000.0);
    } else if (value >= 10000) {
        std::snprintf(buffer, sizeof(buffer), "%.1f万", static_cast<double>(value) / 10000.0);
    } else {
        std::snprintf(buffer, sizeof(buffer), "%d", value);
    }
    return std::string(buffer);
}

std::shared_ptr<Label> makeLabel(const std::string &text, double size, FontWeight weight, Color color, size_t lines = 1) {
    auto label = std::make_shared<Label>();
    label->setText(text);
    label->setFont(mom::design::iosSystemFont(size, weight));
    label->setTextColor(color);
    label->setNumberOfLines(lines);
    label->setAdjustsFontForContentSizeCategory(true);
    if (lines == 1) {
        label->setAdjustsFontSizeToFitWidth(true);
        label->setMinimumScaleFactor(0.80);
    }
    if (lines != 1) label->setLineBreakMode(uiui::LineBreakMode::WordWrapping);
    label->setUserInteractionEnabled(false);
    return label;
}

double measuredHeight(const std::shared_ptr<Label> &label, double width) {
    if (!label) return 0.0;
    const auto fit = label->sizeThatFits(ipr::Size{std::max(1.0, width), 2000.0});
    return std::max(fit.height, 1.0);
}

std::shared_ptr<ImageView> makeIconView(IconName name, double side, Color tint) {
    auto icon = std::make_shared<ImageView>(settingsui::iconImage(name));
    icon->setContentGravity(ipr::ContentGravity::ResizeAspect);
    icon->setTintColor(tint);
    icon->setFrame({0.0, 0.0, side, side});
    icon->setUserInteractionEnabled(false);
    return icon;
}

std::shared_ptr<VisualEffectView> makeGlassCard(
    double radius, bool interactive = false,
    uiui::GlassEffectStyle style = uiui::GlassEffectStyle::Regular,
    const std::optional<std::string> &backdropGroupPrefix = std::nullopt
) {
    auto effect = uiui::GlassEffect::effectWithStyle(style);
    effect->setInteractive(interactive);
    // 同一页面同风格玻璃卡共享 UiUi/IPR 的 backdrop group：同帧只捕获一次背板并合并滤镜前缀，
    // 每张卡仍使用完整 UiUi 液态玻璃材质，只减少 20+ 次全屏采样，不降级材质。
    std::optional<std::string> groupName;
    if (backdropGroupPrefix) {
        const char *suffix = style == uiui::GlassEffectStyle::Clear ? ".clear" : ".regular";
        groupName = *backdropGroupPrefix + suffix;
    }
    auto view = std::make_shared<VisualEffectView>(effect, groupName);
    view->setContinuousCornerRadius(radius);
    return view;
}

std::shared_ptr<VisualEffectView> makePageGlassCard(
    double radius, bool interactive = false,
    uiui::GlassEffectStyle style = uiui::GlassEffectStyle::Regular
) {
    // 第四十二轮：列表页卡片不再跨整页共享一个 backdrop group。整页 20-30 张卡片的并集会把
    // 组缓冲撑成整页内容大小的巨型纹理（实测 9 次捕获 43-60Mpx），每帧整块分配/采样反而把
    // GPU 拉满；恢复每张可见卡独立、贴合自身视口区域的 UiUi 原生液态玻璃捕获，材质不降级。
    // 第七十九轮：每张卡独立捕获时 20 张卡同帧 20 次背板拷贝 + 滤镜链（render.log bc=21/61Mpx、
    // 50fps）。改为只让「页面内容层」同风格卡片共用一个捕获组；IPR 已把组可见区裁剪在帧范围
    // 内（≤1 屏），所以组缓冲不再随滚动内容高度膨胀，同时保持 UiUi 原生液态玻璃材质不降级。
    // 历史实现：return makeGlassCard(radius, interactive, style);
    static const std::string pageSharedGroup = "mom.discover.shared";
    return makeGlassCard(radius, interactive, style, pageSharedGroup);
}

// 第八十一轮：玻璃卡内部的角标/标签/操作胶囊用实心语义填充层，不再嵌套第二个 VisualEffectView。
// 外层卡片保持 UiUi 官方液态玻璃材质；减少嵌套背板采样与 Adreno 嵌套玻璃花屏风险。
std::shared_ptr<View> makePageBadgeView(double radius, bool interactive = false) {
    auto view = std::make_shared<View>();
    view->setBackgroundColor(Color::secondarySystemFill());
    view->layer()->setCornerRadius(radius);
    view->layer()->setCornerCurve(ipr::CornerCurve::Continuous);
    view->setClipsToBounds(true);
    view->setUserInteractionEnabled(interactive);
    return view;
}

double zoomClockSeconds() {
    return std::chrono::duration<double>(
        std::chrono::steady_clock::now().time_since_epoch()
    ).count();
}

// 第五十轮：不再把播放器全部 15 个玻璃控件塞进同一个 backdrop group——控件分散在顶栏/底栏/字幕面板，
// 组并集会被撑成整屏 940×1469（21.89 Mpx）每帧重捕获，实测把播放器拖到 0.1~8 fps；改为每个控件独立紧贴自身区域捕获。
// 第五十五轮：材质只使用 UiUi 官方 GlassEffect（Regular/Clear），不再使用外部液态玻璃项目参数。


// 第十八轮：ONE 播放器帧图像源（与快闪 FrameImageSource 同一算法：GL 自下而上 RGBA → 顶行优先预乘 BGRA）。
class DiscoverFrameImageSource final : public ipr::ImageSource {
    public:
    void update(int width, int height, const uint8_t *rgbaBottomUp, size_t byteCount) {
        if (width <= 0 || height <= 0 || !rgbaBottomUp) return;
        const size_t w = static_cast<size_t>(width);
        const size_t h = static_cast<size_t>(height);
        if (w > (std::numeric_limits<size_t>::max() / 4) / h || byteCount < w * h * 4) return;
        std::lock_guard<std::mutex> lock(mutex_);
        if (pixels_.size() != w * h * 4) pixels_.assign(w * h * 4, 0);
        for (size_t y = 0; y < h; ++y) {
            const size_t sourceY = h - 1 - y;
            const uint8_t *src = rgbaBottomUp + (sourceY * w) * 4;
            uint8_t *dst = pixels_.data() + (y * w) * 4;
            for (size_t x = 0; x < w; ++x) {
                const uint8_t r = src[x * 4 + 0];
                const uint8_t g = src[x * 4 + 1];
                const uint8_t b = src[x * 4 + 2];
                const uint8_t a = src[x * 4 + 3];
                if (a == 255) {
                    dst[x * 4 + 0] = b;
                    dst[x * 4 + 1] = g;
                    dst[x * 4 + 2] = r;
                    dst[x * 4 + 3] = 255;
                } else {
                    dst[x * 4 + 0] = static_cast<uint8_t>((static_cast<unsigned>(b) * a + 127) / 255);
                    dst[x * 4 + 1] = static_cast<uint8_t>((static_cast<unsigned>(g) * a + 127) / 255);
                    dst[x * 4 + 2] = static_cast<uint8_t>((static_cast<unsigned>(r) * a + 127) / 255);
                    dst[x * 4 + 3] = a;
                }
            }
        }
        width_ = w;
        height_ = h;
        hasFrame_ = true;
    }

    bool hasFrame() const {
        std::lock_guard<std::mutex> lock(mutex_);
        return hasFrame_;
    }

    ipr::Size pixelSize() const override {
        std::lock_guard<std::mutex> lock(mutex_);
        return {static_cast<double>(width_), static_cast<double>(height_)};
    }

    bool rasterize(size_t width, size_t height, ipr::Size contentSize, std::vector<uint8_t> &pixels) const override {
        std::lock_guard<std::mutex> lock(mutex_);
        if (!hasFrame_ || width == 0 || height == 0 || width_ == 0 || height_ == 0 ||
            !(contentSize.width > 0.0) || !(contentSize.height > 0.0) ||
            width > (std::numeric_limits<size_t>::max() / 4) / height) {
            return false;
        }
        if (width == width_ && height == height_) {
            if (pixels.size() != pixels_.size()) pixels.resize(pixels_.size());
            std::memcpy(pixels.data(), pixels_.data(), pixels_.size());
            return true;
        }
        pixels.resize(width * height * 4);
        for (size_t y = 0; y < height; ++y) {
            const size_t sourceY = std::min<size_t>(height_ - 1, (y * height_) / height);
            const uint8_t *srcRow = pixels_.data() + sourceY * width_ * 4;
            uint8_t *dstRow = pixels.data() + y * width * 4;
            for (size_t x = 0; x < width; ++x) {
                const size_t sourceX = std::min<size_t>(width_ - 1, (x * width_) / width);
                std::memcpy(dstRow + x * 4, srcRow + sourceX * 4, 4);
            }
        }
        return true;
    }

    private:
    size_t width_ = 0;
    size_t height_ = 0;
    bool hasFrame_ = false;
    std::vector<uint8_t> pixels_;
    mutable std::mutex mutex_;
};

class OneProgressTarget {
    public:
    std::function<void(uiui::PanGestureRecognizer &)> onPan;
    std::function<void(uiui::TapGestureRecognizer &)> onTap;
    void handlePan(uiui::PanGestureRecognizer &pan) {
        if (onPan) onPan(pan);
    }
    void handleTap(uiui::TapGestureRecognizer &tap) {
        if (onTap) onTap(tap);
    }
};

class OnePlayerGestureTarget {
    public:
    std::function<void(uiui::PanGestureRecognizer &)> onPan;
    std::function<void(uiui::LongPressGestureRecognizer &)> onLongPress;
    std::function<void(uiui::PinchGestureRecognizer &)> onPinch;
    std::function<void()> onSingleTap;
    std::function<void()> onDoubleTap;
    void handlePan(uiui::PanGestureRecognizer &pan) { if (onPan) onPan(pan); }
    void handleLongPress(uiui::LongPressGestureRecognizer &press) { if (onLongPress) onLongPress(press); }
    void handlePinch(uiui::PinchGestureRecognizer &pinch) { if (onPinch) onPinch(pinch); }
    void handleSingleTap() { if (onSingleTap) onSingleTap(); }
    void handleDoubleTap() { if (onDoubleTap) onDoubleTap(); }
};

class TapTarget {
    public:
    std::function<void()> onTap;
    void fire() { if (onTap) onTap(); }
};

class RetainingTapGestureRecognizer final : public momui::PressFeedbackTapGestureRecognizer {
    public:
    RetainingTapGestureRecognizer() : momui::PressFeedbackTapGestureRecognizer() {}
    void holdTarget(const std::shared_ptr<TapTarget> &target) { target_ = target; }
    void setFeedback(double scale, double alpha, bool lightImpact) {
        scale_ = scale;
        alpha_ = alpha;
        lightImpact_ = lightImpact;
    }

    private:
    std::shared_ptr<TapTarget> target_;
    double scale_ = 0.96;
    double alpha_ = 0.78;
    bool lightImpact_ = false;
};

void attachTap(const std::shared_ptr<View> &view, std::function<void()> handler,
               double pressScale = 0.96, double pressAlpha = 0.78, bool lightImpact = false) {
    auto target = std::make_shared<TapTarget>();
    target->onTap = std::move(handler);
    auto tap = std::make_shared<RetainingTapGestureRecognizer>();
    tap->setFeedback(pressScale, pressAlpha, lightImpact);
    tap->holdTarget(target);
    tap->addTarget(target, &TapTarget::fire);
    view->addGestureRecognizer(tap);
}


// 第六十四轮：iOS Sheet 通用手势——顶部热区按住下拖跟手、松手回弹；下拖超过阈值或快速下扫关闭。
// 只捕获 weak_ptr，避免面板被移除后 dragArea -> lambda -> panel 形成循环引用。
std::shared_ptr<momui::SpringSheetDrag> attachSheetTopDrag(View *owner,
                        const std::shared_ptr<VisualEffectView> &panel,
                        double panelX, double panelY, double panelW, double panelH,
                        std::function<void()> onClose,
                        double topHeight = 44.0,
                        bool showGrabberVisible = false,
                        std::function<void(double)> onProgress = {}) {
    if (!owner || !panel || !onClose) return nullptr;
    momui::SpringSheetDrag::Options options;
    options.topHeight = topHeight;
    options.showGrabber = showGrabberVisible;
    options.dismissDistance = 90.0;
    options.dismissVelocity = 620.0;
    options.onDismissProgress = std::move(onProgress);
    const ipr::Rect resting{panelX, panelY, panelW, panelH};
    return momui::SpringSheetDrag::attach(
        owner->shared_from_this(),
        panel,
        [resting]() { return resting; },
        std::move(onClose),
        {},
        options
    );
}

// 手势回调同步触发 JNI → StateFlow → native applyState 时，推迟到下一轮事件循环重建，避免 UAF。
void deferOnOwner(View &owner, std::function<void()> action) {
    if (!action) return;
    const auto dispatcher = uiui::EventDispatcher::eventDispatcherForView(owner);
    if (!dispatcher) {
        action();
        return;
    }
    auto weakOwner = owner.weak_from_this();
    auto timer = uiui::Timer::create(0.001, false, [weakOwner, action = std::move(action)](uiui::Timer &) {
        if (weakOwner.lock()) action();
    });
    dispatcher->addTimer(timer);
}

// 订阅卡片长按菜单（对应 SwiftUI .contextMenu：Hub 分享 JSON / 删除订阅；BOX 删除订阅）。
class SubscriptionContextMenuDelegate final : public uiui::ContextMenuInteractionDelegate {
    public:
    explicit SubscriptionContextMenuDelegate(std::function<std::shared_ptr<uiui::Menu>()> builder)
        : builder_(std::move(builder)) {}

    std::shared_ptr<uiui::ContextMenuConfiguration>
    configurationForMenuAtLocation(uiui::ContextMenuInteraction &, ipr::Point) override {
        auto menu = builder_ ? builder_() : nullptr;
        if (!menu) return nullptr;
        return uiui::ContextMenuConfiguration::create(
            "subscription.card",
            [menu](const std::vector<std::shared_ptr<uiui::MenuElement>> &) { return menu; }
        );
    }

    private:
    std::function<std::shared_ptr<uiui::Menu>()> builder_;
};

void attachContextMenu(const std::shared_ptr<View> &view,
                       std::function<std::shared_ptr<uiui::Menu>()> builder,
                       std::vector<std::shared_ptr<void>> &retain) {
    auto delegate = std::make_shared<SubscriptionContextMenuDelegate>(std::move(builder));
    view->addInteraction(std::make_shared<uiui::ContextMenuInteraction>(delegate));
    retain.push_back(delegate);
}

// 状态 payload 每行 key=value；直接引用 payload 内存做 string_view 索引，避免为几千行逐条分配 std::string。
using PayloadValues = std::unordered_map<std::string_view, std::string_view>;

PayloadValues parseStatePayload(const std::string &payload) {
    PayloadValues values;
    values.reserve(payload.size() / 24 + 8);
    const char *data = payload.data();
    const size_t size = payload.size();
    size_t position = 0;
    while (position < size) {
        size_t lineEnd = payload.find('\n', position);
        if (lineEnd == std::string::npos) lineEnd = size;
        if (lineEnd > position) {
            const size_t eq = payload.find('=', position);
            if (eq != std::string::npos && eq < lineEnd) {
                values.insert_or_assign(
                    std::string_view(data + position, eq - position),
                    std::string_view(data + eq + 1, lineEnd - eq - 1)
                );
            }
        }
        position = lineEnd + 1;
    }
    return values;
}

std::string valueOf(const PayloadValues &values, std::string_view key, std::string fallback = "") {
    const auto it = values.find(key);
    return it == values.end() ? fallback : std::string(it->second);
}

bool flagOf(const PayloadValues &values, std::string_view key) {
    const auto it = values.find(key);
    return it != values.end() && it->second == "1";
}

int intOf(const PayloadValues &values, std::string_view key) {
    const auto it = values.find(key);
    if (it == values.end() || it->second.empty()) return 0;
    int result = 0;
    const auto parsed = std::from_chars(it->second.data(), it->second.data() + it->second.size(), result);
    return parsed.ec == std::errc() ? result : 0;
}

float floatOf(const PayloadValues &values, std::string_view key, float fallback) {
    const auto it = values.find(key);
    if (it == values.end() || it->second.empty()) return fallback;
    try {
        return std::stof(std::string(it->second));
    } catch (...) {
        return fallback;
    }
}


// 第四十六轮：从行协议中剥离只触发局部刷新的高频字段，生成"结构签名"。
// 结构签名不变时，applyState 只做对应控件的原地更新，不销毁重建整棵发现/订阅玻璃视图树。
std::string discoverStructuralSignature(const std::string &payload) {
    std::string signature;
    signature.reserve(payload.size());
    size_t position = 0;
    while (position < payload.size()) {
        size_t lineEnd = payload.find('\n', position);
        if (lineEnd == std::string::npos) lineEnd = payload.size();
        const size_t eq = payload.find('=', position);
        if (eq != std::string::npos && eq < lineEnd) {
            const std::string_view key(payload.data() + position, eq - position);
            const bool volatileKey = key == "query" || key == "theme" || key.rfind("onePlayer", 0) == 0 ||
                key.rfind("javSource", 0) == 0 || key == "javSelectedSource" || key == "javAutoDetecting";
            if (!volatileKey) {
                signature.append(payload, position, lineEnd - position);
                signature.push_back('\n');
            }
        }
        position = lineEnd + 1;
    }
    return signature;
}

std::string subscriptionStructuralSignature(const std::string &payload) {
    std::string signature;
    signature.reserve(payload.size());
    size_t position = 0;
    while (position < payload.size()) {
        size_t lineEnd = payload.find('\n', position);
        if (lineEnd == std::string::npos) lineEnd = payload.size();
        const size_t eq = payload.find('=', position);
        if (eq != std::string::npos && eq < lineEnd) {
            const std::string_view key(payload.data() + position, eq - position);
            if (key != "sourceQuery" && key != "theme" && key != "importUrl") {
                signature.append(payload, position, lineEnd - position);
                signature.push_back('\n');
            }
        }
        position = lineEnd + 1;
    }
    return signature;
}

IconName iconFromKey(const std::string &key) {
    if (key == "one" || key == "video") return IconName::Video;
    if (key == "huangguo" || key == "theater") return IconName::Theater;
    if (key == "jav" || key == "sparkles") return IconName::Sparkles;
    if (key == "ltx" || key == "ltxSelect" || key == "globe" || key == "bolt") return IconName::Bolt;
    if (key == "buygua" || key == "tray") return IconName::Tray;
    if (key == "share") return IconName::Share;
    if (key == "import") return IconName::Import;
    if (key == "refresh") return IconName::Sync;
    if (key == "box") return IconName::Box;
    if (key == "trash") return IconName::Trash;
    if (key == "key") return IconName::Key;
    if (key == "search") return IconName::Scope;
    if (key == "play") return IconName::Play;
    if (key == "download") return IconName::Download;
    return IconName::Info;
}

uint32_t accentForModule(const std::string &id) {
    if (id == "one") return 0x7C5CFF;
    if (id == "huangguo") return 0xF5A623;
    if (id == "jav") return 0xFF4F8B;
    if (id == "ltxSelect") return 0x8B5CF6;
    if (id == "ltx") return 0x1E90FF;
    if (id == "buygua") return 0x21C08B;
    return 0x6E7BC8;
}

std::string gatePhaseTitle(const std::string &phase) {
    if (phase == "loading") return "正在打开过门页面";
    if (phase == "challenge") return "正在自动完成 Cloudflare 验证";
    if (phase == "confirming") return "正在确认访问提示";
    if (phase == "verifying") return "正在校验过门会话";
    if (phase == "ready") return "过门会话已就绪";
    if (phase == "failed") return "过门失败，可点按重试";
    return "过门会话未开始";
}

uint32_t gateAccent(const std::string &phase) {
    if (phase == "ready") return 0x2EBD59;
    if (phase == "failed") return 0xFF453A;
    return 0x0A84FF;
}

class PageScrollDelegate final : public uiui::ScrollViewDelegate {
    public:
    explicit PageScrollDelegate(std::function<void(ScrollView &)> handler) : handler_(std::move(handler)) {}
    void scrollViewDidScroll(ScrollView &scrollView) override { if (handler_) handler_(scrollView); }

    private:
    std::function<void(ScrollView &)> handler_;
};

void clearChildren(const std::shared_ptr<View> &host) {
    if (!host) return;
    const auto children = host->subviews();
    for (const auto &child : children) {
        if (child) child->removeFromSuperview();
    }
}

std::shared_ptr<const uiui::Image> loadMarkImage(const std::string &path, bool templateTint, Color tint) {
    if (path.empty() || !std::filesystem::exists(path)) return nullptr;
    auto image = uiui::Image::fromFile(path, 1.0);
    if (!image) return nullptr;
    if (templateTint) {
        image = image->withRenderingMode(uiui::ImageRenderingMode::AlwaysTemplate);
        (void)tint;
    }
    return image;
}

} // namespace

// =============================================================================================
// DiscoverPageView
// =============================================================================================

struct DiscoverPageView::Impl {
    struct CategoryEntry { std::string id; std::string label; };
    struct ItemEntry {
        std::string id, title, subtitle, coverPath, coverUrl, tags, badge, pageUrl;
    };
    struct ResourceEntry { std::string label, kind; };
    struct TopicEntry { std::string slug, title, count, intro, coverPath; };
    struct JavVideoEntry { std::string id, title, code, coverPath, url, score, badge; };
    struct JavSourceEntry {
        std::string id, title, detail, message, qualities;
        bool loading = false, available = false, probingQuality = false, selected = false;
    };
    struct JavSectionEntry { std::string id, title, moreUrl; bool isRandom = false; std::vector<JavVideoEntry> videos; };
    struct JavRankingEntry { std::string slug, title, badge, coverPath, url; };
    struct JavActorEntry { std::string slug, name, score, specs, url; std::vector<JavVideoEntry> videos; };
    struct BlockEntry { std::string kind, value, alt, coverPath, url; };
    struct DetailEntry {
        bool present = false;
        std::string id, title, subtitle, meta, coverPath, coverUrl, synopsis, pageUrl, module;
        std::string dateText, actionMessage;
        bool liked = false;
        std::vector<std::string> tags;
        std::vector<BlockEntry> blocks;
        std::vector<ResourceEntry> resources;
    };

    // ── 第十八轮：ONE 详情 / 播放器状态 ────────────────────────────────────────────────
    struct OneLineEntry { std::string label; int latency = -1; };
    struct OneSeriesChapterEntry { std::string id, title, coverPath, day; int index = 0; };
    struct OneCollectionEntry { std::string id, title, coverPath, summary, author; };
    struct OneCommentEntry {
        std::string id, author, text, day, likes, replies, avatarPath;
        std::vector<std::string> images;
    };
    struct OneDetailEntry {
        bool present = false;
        std::string id, title, author, day, desc, coverPath, coverUrl, videoLength;
        std::string views, likes, collections, replies;
        bool liked = false;
        bool downloading = false;
        bool hasVideo = false;
        int mp4Count = 0;
        int hlsCount = 0;
        std::vector<std::string> tags;
        std::vector<OneLineEntry> lines;
        int lineIndex = -1;
        bool testingLines = false;
    };
    bool oneDetailLoading = false;
    std::string oneDetailError;
    std::string oneDetailMessage;
    OneDetailEntry oneDetail;
    std::string oneSeriesTitle;
    std::vector<OneSeriesChapterEntry> oneSeriesChapters;
    bool oneSeriesShowAll = false;
    std::string oneCollectionTitle;
    std::vector<OneCollectionEntry> oneCollectionItems;
    bool oneCollectionShowAll = false;
    // 第十九轮：ONE 详情内弹层（合集 / 剧集 / 评论）与评论逐条展开
    std::string oneSheetMode;
    std::shared_ptr<View> oneSheetOverlay;
    std::shared_ptr<View> oneSheetDim;
    std::shared_ptr<VisualEffectView> oneSheetPanel;
    std::shared_ptr<momui::SpringSheetDrag> oneSheetDrag;
    bool oneSheetPresented = false;
    bool oneSheetClosing = false;
    std::set<std::string> oneExpandedCommentIds;
    std::vector<OneCommentEntry> oneComments;
    bool oneCommentsExpanded = false;
    int oneCommentsPage = 0;
    bool oneCommentsHasMore = false;
    bool oneCommentsLoading = false;

    // ONE 单次播放器：常驻全屏 overlay，帧与进度原地刷新，不触发整页重建。
    bool onePlayerOpen = false;
    std::string onePlayerTitle;
    bool onePlayerLoading = false;
    bool onePlayerPaused = true;
    bool onePlayerMuted = false;
    std::string onePlayerError;
    long long onePlayerPositionMs = 0;
    long long onePlayerDurationMs = 0;
    int onePlayerLineIndex = -1;
    long long onePlayerResumeMs = 0;
    float onePlayerSpeed = 1.0f;
    float onePlayerHoldSpeedRate = 2.0f;
    int onePlayerAspectMode = 0; // 0=适应 ResizeAspect, 1=铺满 ResizeAspectFill, 2=拉伸 Resize
    bool onePlayerInfoVisible = false;
    bool onePlayerSubtitlePanelVisible = false;
    bool onePlayerCanSwitchLine = false;
    long long onePlayerNetworkSpeedBps = 0;
    std::string onePlayerCaptionText;
    std::string onePlayerSubtitleStatus = "当前：未选择字幕";
    int onePlayerFrameWidth = 0;
    int onePlayerFrameHeight = 0;
    std::shared_ptr<VisualEffectView> onePlayerSizeButton;
    std::shared_ptr<Label> onePlayerSizeLabel;
    std::shared_ptr<VisualEffectView> onePlayerInfoButton;
    std::shared_ptr<VisualEffectView> onePlayerEpisodesButton;
    std::shared_ptr<VisualEffectView> onePlayerSubtitleButton;
    std::shared_ptr<VisualEffectView> onePlayerSwitchLineButton;
    std::shared_ptr<VisualEffectView> onePlayerSubtitlePanel;
    std::shared_ptr<Label> onePlayerSubtitleStatusLabel;
    std::shared_ptr<Label> onePlayerInfoLabel;
    std::shared_ptr<Label> onePlayerCaptionLabel;
    std::shared_ptr<Label> onePlayerNetworkLabel;
    std::shared_ptr<View> onePlayerOverlay;
    bool playerScrollDetached = false;
    std::shared_ptr<ImageView> onePlayerVideo;
    std::shared_ptr<DiscoverFrameImageSource> onePlayerSource;
    bool onePlayerHasFrame = false;
    std::shared_ptr<Label> onePlayerTitleLabel;
    std::shared_ptr<Label> onePlayerLoadingLabel;
    std::shared_ptr<Label> onePlayerErrorLabel;
    std::shared_ptr<Label> onePlayerCurrentLabel;
    std::shared_ptr<Label> onePlayerDurationLabel;
    std::shared_ptr<VisualEffectView> onePlayerRetryButton;
    std::shared_ptr<VisualEffectView> onePlayerPlayButton;
    std::shared_ptr<ImageView> onePlayerPlayIcon;
    std::shared_ptr<VisualEffectView> onePlayerMuteButton;
    std::shared_ptr<ImageView> onePlayerMuteIcon;
    std::shared_ptr<VisualEffectView> onePlayerSpeedButton;
    std::shared_ptr<Label> onePlayerSpeedLabel;
    std::shared_ptr<VisualEffectView> onePlayerPanel;
    std::shared_ptr<View> onePlayerGestureView;
    std::shared_ptr<OnePlayerGestureTarget> onePlayerGestureTarget;
    std::shared_ptr<Label> onePlayerGestureHint;
    int onePlayerGestureMode = 0; // 0 undecided, 1 seek, 2 brightness, 3 volume
    double onePlayerGestureStartX = 0.0, onePlayerGestureStartY = 0.0;
    long long onePlayerGestureStartMs = 0;
    std::shared_ptr<VisualEffectView> onePlayerPipButton;
    std::shared_ptr<VisualEffectView> onePlayerRotateButton;
    std::shared_ptr<View> onePlayerProgressTouch;
    std::shared_ptr<View> onePlayerTrackBg;
    std::shared_ptr<View> onePlayerTrackFill;
    std::shared_ptr<View> onePlayerKnob;
    std::shared_ptr<OneProgressTarget> onePlayerProgressTarget;
    double onePlayerTrackWidth = 0.0;
    bool onePlayerScrubbing = false;
    long long onePlayerScrubMs = 0;
    bool onePlayerControlsBuilt = false;
    // 第二十六轮：WMPlayer 控制层显隐/自动隐藏、双击播放、横屏捏合缩放、下拉退出、字幕轨道列与播放信息。
    std::shared_ptr<VisualEffectView> onePlayerBackButton;
    std::shared_ptr<VisualEffectView> onePlayerResetZoomButton;
    std::shared_ptr<Label> onePlayerResetZoomLabel;
    bool onePlayerControlsVisible = true;
    bool onePlayerHoldingSpeed = false;
    bool onePlayerPinching = false;
    bool onePlayerGestureLandscape = false;
    double onePlayerZoomScale = 1.0;
    double onePlayerPinchStartScale = 1.0;
    std::shared_ptr<uiui::Timer> onePlayerHideTimer;
    std::shared_ptr<uiui::Timer> onePlayerHudTimer;
    std::vector<std::shared_ptr<VisualEffectView>> onePlayerSubtitleTrackRows;
    std::vector<std::shared_ptr<Label>> onePlayerSubtitleTrackLabels;
    std::vector<std::shared_ptr<VisualEffectView>> onePlayerSubtitleActionRows;
    std::vector<long long> onePlayerSubtitleActionFrames; // reserved
    std::string onePlayerTracksData;
    std::string onePlayerStatsData;

    View *owner = nullptr;
    std::function<void(const std::string &)> emit;
    std::function<void(ScrollView &)> scrollObserver;
    std::shared_ptr<ScrollView> scroll;
    std::shared_ptr<View> content;
    std::shared_ptr<PageScrollDelegate> scrollDelegate;
    bool built = false;
    bool rebuildPending = false;
    double contentHeight = 0.0;
    std::string lastPayload;
    std::string lastStructuralSignature;
    // 第七十七轮：所有页面搜索框统一为 momui::SearchBarView（与 SearchFieldView 同源玻璃胶囊）。
    std::weak_ptr<momui::SearchBarView> searchBarView;

    void rememberSearchBarView(const std::shared_ptr<momui::SearchBarView> &bar) {
        searchBarView = bar;
    }

    void updateSearchFieldOnly() {
        if (auto bar = searchBarView.lock()) {
            bar->setText(query);
        }
    }

    std::shared_ptr<momui::SearchBarView> makeSearchBar(
        double width, const std::string &placeholder,
        std::function<void()> onBegin, std::function<void()> onClear,
        const std::string &text = ""
    ) {
        auto bar = std::make_shared<momui::SearchBarView>();
        bar->setFrame({mom::layout::margin(), 0.0, width, 44.0});
        bar->setPlaceholder(placeholder);
        bar->setText(text);
        bar->setOnActivate(std::move(onBegin));
        bar->setOnClear(std::move(onClear));
        return bar;
    }

    uiui::EdgeInsets insets;
    std::string stage = "list";
    std::string selectedId;
    std::string notice;
    std::string gatePhase = "idle";
    std::string gateStatus;
    std::string gateUrl;
    std::string moduleTitle;
    std::string moduleSubtitle;
    std::string moduleIcon;
    std::string moduleGateHost;
    std::string selectedCategoryId;
    std::string query;
    std::string error;
    std::string totalLabel;
    std::string syncSummary;
    std::string coverDir;
    std::string markDir;
    std::string theme = "system";
    std::vector<std::pair<std::string, std::weak_ptr<ImageView>>> themeMarkViews;
    bool syncing = false;
    bool loading = false;
    bool loadingMore = false;
    bool refreshing = false;
    bool hasMore = false;
    int page = 1;
    std::vector<CategoryEntry> categories;
    std::vector<ItemEntry> items;
    std::string detailLoadingText = "";
    std::string detailError;
    DetailEntry detail;
    struct CoverReceiver {
        std::weak_ptr<ImageView> imageView;
        std::weak_ptr<View> placeholder;
        int maxDim = 640;
    };
    std::map<std::string, std::vector<CoverReceiver>> coverReceivers;
    std::map<std::string, std::vector<int>> coverRequestedDims;
    std::shared_ptr<uiui::Timer> coverDrainTimer;
    std::shared_ptr<uiui::Timer> coverLayoutCoalesceTimer;
    uint64_t lastCoverSequence = 0;
    std::unordered_set<std::string> pendingCoverLayoutPaths;
    bool coverLayoutRefreshPending = false;
    double gateCardHeight = 116.0;
    bool ltxMenuOpen = false;
    std::shared_ptr<View> ltxMenuOverlay;
    std::shared_ptr<View> ltxMenuDim;
    std::shared_ptr<VisualEffectView> ltxMenuPanel;
    struct FilterMenuRow { std::string label; std::string action; bool selected = false; };
    bool filterMenuOpen = false;
    std::string filterMenuTitle;
    std::vector<FilterMenuRow> filterMenuRows;
    std::shared_ptr<ScrollView> filterMenuScroll;
    std::shared_ptr<View> filterMenuOverlay;
    std::shared_ptr<View> filterMenuDim;
    std::shared_ptr<VisualEffectView> filterMenuPanel;
    std::string oneDate;
    std::vector<std::pair<std::string, std::string>> oneDateOptions;
    std::string oneMonth;
    std::string oneDay;
    std::string oneZone;
    struct OneTagEntry { std::string key; std::string label; int count = 0; };
    std::string oneTag;
    std::vector<OneTagEntry> oneTags;
    int oneContentCount = 0;
    std::string oneAccountMode;
    std::string closedOnePanelMode;
    std::string oneAccountTitle = "游客";
    std::string oneAccountSubtitle = "未连接";
    bool oneAccountIsGuest = true;
    bool oneAccountBusy = false;
    std::string oneAccountMessage;
    std::string oneLoginMobile;
    int oneLoginPasswordLength = 0;
    bool oneHlsPlayback = true;
    bool oneShowStartupDuration = false;
    bool oneFastStart = false;
    bool onePanelOpen = false;
    std::shared_ptr<View> onePanelOverlay;
    std::shared_ptr<View> onePanelDim;
    std::shared_ptr<VisualEffectView> onePanelPanel;
    std::vector<std::pair<std::string, std::string>> oneMonthOptions;
    std::vector<std::pair<std::string, std::string>> oneMonthDays;
    std::vector<std::string> huangguoLines;
    int huangguoLineIndex = 0;
    std::string huangguoLineSummary;
    std::string huangguoLineMessage;
    bool huangguoLineBusy = false;
    std::vector<int> huangguoLineLatencies;
    std::vector<std::string> huangguoDeadLines;
    bool huangguoEpisodesExpanded = false;
    bool huangguoSynopsisExpanded = false;
    bool huangguoTopicsOpen = false;
    bool huangguoTopicsLoading = false;
    std::string huangguoTopicsError;
    std::string huangguoTopicSlug;
    std::string huangguoTopicTitle;
    bool huangguoAscending = true;
    bool huangguoAutoNext = true;
    std::vector<TopicEntry> huangguoTopics;
    bool javHomeLoading = false;
    std::string javHomeError;
    long long javShuffleSeed = 0;
    bool javSourcePanelOpen = false;
    bool javAutoDetecting = false;
    std::string javSelectedSource = "javplaypro";
    std::vector<JavSourceEntry> javSources;
    std::string javSubpageUrl;
    std::string javSubpageTitle;
    std::vector<JavSectionEntry> javSections;
    std::vector<JavRankingEntry> javRankings;
    std::vector<JavActorEntry> javActors;
    bool ltx115LoggedIn = false;
    bool ltxPikPakLoggedIn = false;
    bool ltxCloudRunning = false;
    std::string ltxCloudStage, ltxCloudError, ltxCloudKind;
    int ltxCloudPercent = 0;
    long long ltxCloudElapsedMs = 0;
    std::string ltxAccountMode, ltxAccountMessage, ltx115Nickname, ltxCookieDraftMasked, ltxPikPakUserCode, ltxPikPakVerifyUrl;
    bool ltxAccountBusy = false;
    bool ltxAccountOpen = false;
    long long ltxPikPakExpiresIn = 0;
    std::string ltxAccountSignature;
    std::shared_ptr<View> ltxAccountOverlay;
    std::shared_ptr<View> ltxAccountDim;
    std::shared_ptr<VisualEffectView> ltxAccountPanel;
    std::string lastDetailId;
    bool detailTitleExpanded = false;
    double itemCardHeight = 0.0;
    double lastWidth = 390.0;
    double lastHeight = 800.0;
    double lastContentWidth = 0.0;
    double lastContentOffsetX = 0.0;
    std::string lastRenderedStage;
    std::shared_ptr<uiui::PanGestureRecognizer> edgeBackPan;
    std::optional<momui::PageZoomAnchor> zoomPendingSource;
    double zoomPendingTimestamp = -1.0;
    std::unordered_map<std::string, momui::PageZoomAnchor> zoomStageAnchors;
    std::unordered_map<std::string, ipr::Point> stageScrollOffsets;
    // 第五十轮：通用列表卡片窗口化槽位。所有发现模块的列表/JAV 首页分区共用同一套视口挂载机制，
    // 离屏卡片的玻璃/文字/封面子树不创建，从根源上压住 4380 层与 22 Mpx 背板风暴。
    struct CardWindowSlot {
        std::shared_ptr<View> host;
        double top = 0.0;
        double height = 0.0;
        std::function<std::shared_ptr<View>()> build;
        std::shared_ptr<View> card;
        long long cacheStamp = 0;
        bool mounted = false;
    };
    std::vector<CardWindowSlot> cardSlots;
    bool cardWindowSyncPending = false;
    long long cardCacheClock = 0;
    size_t cardCacheCount = 0;
    static constexpr size_t kMaxCachedCards = 16;

    // 第五十一轮：关闭态浮层从 owner 摘离，不再以 hidden 子树常驻场景树。
    // 隐藏节点仍会被 IPR SceneSnapshot 计入 layers；发现页播放器/面板整棵子树常驻时，
    // 任意列表挂载都会触发上百层无效重算。显示时按需挂回，player 始终位于最上层。
    void showOverlay(const std::shared_ptr<View> &overlay, bool topmost = false) {
        if (!overlay || !owner) return;
        if (overlay->superview().get() != owner) {
            if (!topmost && onePlayerOverlay && overlay.get() != onePlayerOverlay.get() &&
                onePlayerOverlay->superview().get() == owner) {
                const auto &siblings = owner->subviews();
                size_t playerIndex = siblings.size();
                for (size_t i = 0; i < siblings.size(); ++i) {
                    if (siblings[i].get() == onePlayerOverlay.get()) {
                        playerIndex = i;
                        break;
                    }
                }
                if (playerIndex < siblings.size()) {
                    owner->insertSubview(overlay, playerIndex);
                } else {
                    owner->addSubview(overlay);
                }
            } else {
                owner->addSubview(overlay);
            }
        }
        overlay->setHidden(false);
    }

    void hideOverlay(const std::shared_ptr<View> &overlay) {
        if (!overlay) return;
        overlay->setHidden(true);
        if (overlay->superview().get() == owner) {
            overlay->removeFromSuperview();
        }
    }

    void build() {
        if (built) return;
        built = true;
        owner->setBackgroundColor(Color::clear());
        scroll = std::make_shared<ScrollView>();
        scroll->setBackgroundColor(Color::clear());
        scroll->setContentInsetAdjustmentBehavior(uiui::ScrollViewContentInsetAdjustmentBehavior::Never);
        scroll->setAlwaysBounceVertical(true);
        scroll->setShowsVerticalScrollIndicator(true);
        content = std::make_shared<View>();
        content->setBackgroundColor(Color::clear());
        scroll->addSubview(content);
        scrollDelegate = std::make_shared<PageScrollDelegate>([this](ScrollView &sv) {
            if (scrollObserver) scrollObserver(sv);
            scheduleCardWindowSync();
        });
        scroll->setDelegate(scrollDelegate);
        owner->addSubview(scroll);
        ltxMenuOverlay = std::make_shared<View>();
        ltxMenuOverlay->setBackgroundColor(Color::clear());
        ltxMenuOverlay->setHidden(true);
        ltxMenuDim = std::make_shared<View>();
        ltxMenuDim->setBackgroundColor(Color(0.0f, 0.0f, 0.0f, 0.12f));
        ltxMenuOverlay->addSubview(ltxMenuDim);
        attachTap(ltxMenuDim, [this]() { closeLtxMenu(); });
        filterMenuOverlay = std::make_shared<View>();
        filterMenuOverlay->setBackgroundColor(Color::clear());
        filterMenuOverlay->setHidden(true);
        filterMenuDim = std::make_shared<View>();
        filterMenuDim->setBackgroundColor(Color(0.0f, 0.0f, 0.0f, 0.12f));
        filterMenuOverlay->addSubview(filterMenuDim);
        attachTap(filterMenuDim, [this]() { closeFilterMenu(); });
        onePanelOverlay = std::make_shared<View>();
        onePanelOverlay->setBackgroundColor(Color::clear());
        onePanelOverlay->setHidden(true);
        onePanelDim = std::make_shared<View>();
        onePanelDim->setBackgroundColor(Color(0.0f, 0.0f, 0.0f, 0.22f));
        onePanelOverlay->addSubview(onePanelDim);
        attachTap(onePanelDim, [this]() {
            if (oneAccountBusy) return;
            closedOnePanelMode = oneAccountMode;
            deferOnOwner(*owner, [this]() { if (emit) emit("onePanelClose"); });
        });
        ltxAccountOverlay = std::make_shared<View>();
        ltxAccountOverlay->setBackgroundColor(Color::clear());
        ltxAccountOverlay->setHidden(true);
        ltxAccountDim = std::make_shared<View>();
        ltxAccountDim->setBackgroundColor(Color(0.0f, 0.0f, 0.0f, 0.26f));
        ltxAccountOverlay->addSubview(ltxAccountDim);
        attachTap(ltxAccountDim, [this]() {
            if (ltxAccountBusy) return;
            deferOnOwner(*owner, [this]() { if (emit) emit("ltxAccountClose"); });
        });
        oneSheetOverlay = std::make_shared<View>();
        oneSheetOverlay->setBackgroundColor(Color::clear());
        oneSheetOverlay->setHidden(true);
        oneSheetDim = std::make_shared<View>();
        oneSheetDim->setBackgroundColor(Color(0.0f, 0.0f, 0.0f, 0.28f));
        oneSheetOverlay->addSubview(oneSheetDim);
        attachTap(oneSheetDim, [this]() {
            deferOnOwner(*owner, [this]() { requestCloseOneSheet(); });
        });
        buildOnePlayerOverlay();
        rebuildContent();
    }

    // ── 第十八轮：ONE 播放器常驻全屏覆盖层（帧/进度原地更新，控件持久可见） ──────────────────────
    std::string onePlayerAspectLabel() const {
        if (onePlayerAspectMode == 1) return "铺满";
        if (onePlayerAspectMode == 2) return "拉伸";
        return "适应";
    }

    ipr::ContentGravity onePlayerAspectGravity() const {
        if (onePlayerAspectMode == 1) return ipr::ContentGravity::ResizeAspectFill;
        if (onePlayerAspectMode == 2) return ipr::ContentGravity::Resize;
        return ipr::ContentGravity::ResizeAspect;
    }

    // 第二十六轮：控制层显隐 / 自动隐藏（对齐 MOMPlayerView 默认 3 秒，仅播放就绪且播放中计时）。
    void cancelOnePlayerHide() {
        if (onePlayerHideTimer) {
            onePlayerHideTimer->invalidate();
            onePlayerHideTimer.reset();
        }
    }

    void applyOnePlayerControlsVisibility() {
        if (!onePlayerOverlay) return;
        const bool show = onePlayerControlsVisible;
        if (onePlayerBackButton) onePlayerBackButton->setHidden(!show);
        if (onePlayerTitleLabel) onePlayerTitleLabel->setHidden(!show);
        if (onePlayerMuteButton) onePlayerMuteButton->setHidden(!show);
        if (onePlayerPipButton) onePlayerPipButton->setHidden(!show);
        if (onePlayerRotateButton) onePlayerRotateButton->setHidden(!show);
        if (onePlayerSpeedButton) onePlayerSpeedButton->setHidden(!show);
        if (onePlayerPanel) onePlayerPanel->setHidden(!show);
        if (onePlayerSubtitleButton) onePlayerSubtitleButton->setHidden(!show);
        if (onePlayerInfoLabel) onePlayerInfoLabel->setHidden(!show || !onePlayerInfoVisible);
        if (onePlayerSubtitlePanel) onePlayerSubtitlePanel->setHidden(!show || !onePlayerSubtitlePanelVisible);
        if (onePlayerResetZoomButton) {
            onePlayerResetZoomButton->setHidden(!(onePlayerZoomScale > 1.02 && onePlayerGestureLandscape));
        }
    }

    void applyOnePlayerZoom() {
        if (onePlayerVideo) {
            ipr::Transform3D t;
            t.m11 = onePlayerZoomScale;
            t.m22 = onePlayerZoomScale;
            onePlayerVideo->setTransform(t);
        }
        if (onePlayerResetZoomButton) {
            onePlayerResetZoomButton->setHidden(!(onePlayerZoomScale > 1.02 && onePlayerGestureLandscape));
        }
    }

    void scheduleOnePlayerHide() {
        cancelOnePlayerHide();
        if (!onePlayerOpen || !onePlayerControlsVisible || onePlayerPaused || onePlayerLoading ||
            !onePlayerError.empty() || onePlayerScrubbing || onePlayerPinching || onePlayerHoldingSpeed ||
            onePlayerGestureMode != 0 || onePlayerSubtitlePanelVisible || !owner) {
            return;
        }
        auto dispatcher = uiui::EventDispatcher::eventDispatcherForView(*owner);
        if (!dispatcher) return;
        auto weakOwner = owner->weak_from_this();
        auto timer = uiui::Timer::create(3.0, false, [this, weakOwner](uiui::Timer &) {
            if (weakOwner.expired()) return;
            if (!onePlayerOpen || onePlayerPaused || onePlayerLoading || !onePlayerError.empty() ||
                onePlayerScrubbing || onePlayerPinching || onePlayerHoldingSpeed || onePlayerGestureMode != 0 ||
                onePlayerSubtitlePanelVisible) {
                return;
            }
            onePlayerControlsVisible = false;
            hideOnePlayerHud();
            applyOnePlayerControlsVisibility();
        });
        onePlayerHideTimer = timer;
        dispatcher->addTimer(timer);
    }

    void wakeOnePlayerControls() {
        onePlayerControlsVisible = true;
        applyOnePlayerControlsVisibility();
        scheduleOnePlayerHide();
    }

    void showOnePlayerHud(const std::string &text) {
        if (!onePlayerGestureHint) return;
        if (onePlayerHudTimer) {
            onePlayerHudTimer->invalidate();
            onePlayerHudTimer.reset();
        }
        onePlayerGestureHint->setText(text);
        onePlayerGestureHint->setHidden(false);
    }

    void hideOnePlayerHud() {
        if (onePlayerHudTimer) {
            onePlayerHudTimer->invalidate();
            onePlayerHudTimer.reset();
        }
        if (onePlayerGestureHint) onePlayerGestureHint->setHidden(true);
    }

    void hideOnePlayerHudAfterDelay() {
        if (onePlayerHudTimer) {
            onePlayerHudTimer->invalidate();
            onePlayerHudTimer.reset();
        }
        if (!owner || !onePlayerGestureHint) return;
        auto dispatcher = uiui::EventDispatcher::eventDispatcherForView(*owner);
        if (!dispatcher) {
            onePlayerGestureHint->setHidden(true);
            return;
        }
        auto weakOwner = owner->weak_from_this();
        auto timer = uiui::Timer::create(0.65, false, [this, weakOwner](uiui::Timer &) {
            if (weakOwner.expired()) return;
            if (onePlayerGestureMode == 0 && !onePlayerPinching && !onePlayerHoldingSpeed && onePlayerGestureHint) {
                onePlayerGestureHint->setHidden(true);
            }
        });
        onePlayerHudTimer = timer;
        dispatcher->addTimer(timer);
    }

    void handleOnePlayerSingleTap() {
        if (!onePlayerOpen) return;
        onePlayerControlsVisible = !onePlayerControlsVisible;
        if (!onePlayerControlsVisible) {
            onePlayerSubtitlePanelVisible = false;
            hideOnePlayerHud();
            cancelOnePlayerHide();
            applyOnePlayerControlsVisibility();
        } else {
            applyOnePlayerControlsVisibility();
            scheduleOnePlayerHide();
        }
    }

    void attachPlayerTap(const std::shared_ptr<View> &view, std::function<void()> handler) {
        attachTap(view, [this, view, handler = std::move(handler)]() {
            if (onePlayerOpen) {
                onePlayerControlsVisible = true;
                applyOnePlayerControlsVisibility();
            }
            if (handler) handler();
            scheduleOnePlayerHide();
        });
    }

    std::vector<std::pair<bool, std::string>> parseOnePlayerTracks() const {
        std::vector<std::pair<bool, std::string>> tracks;
        std::stringstream stream(onePlayerTracksData);
        std::string line;
        while (std::getline(stream, line)) {
            if (line.empty()) continue;
            bool selected = line.front() == '*';
            std::string title = selected ? line.substr(1) : line;
            if (!title.empty()) tracks.emplace_back(selected, title);
        }
        return tracks;
    }

    void buildOnePlayerOverlay() {
        if (onePlayerControlsBuilt) return;
        onePlayerControlsBuilt = true;
        onePlayerOverlay = std::make_shared<View>();
        onePlayerOverlay->setBackgroundColor(Color(0.0f, 0.0f, 0.0f, 1.0f));
        onePlayerOverlay->setClipsToBounds(true);
        onePlayerOverlay->setHidden(true);

        onePlayerSource = std::make_shared<DiscoverFrameImageSource>();
        onePlayerVideo = std::make_shared<ImageView>(uiui::Image::fromSource(onePlayerSource, 1.0));
        onePlayerVideo->setContentGravity(ipr::ContentGravity::ResizeAspect);
        onePlayerVideo->setBackgroundColor(Color(0.0f, 0.0f, 0.0f, 1.0f));
        onePlayerVideo->setUserInteractionEnabled(false);
        onePlayerVideo->setHidden(true);
        onePlayerOverlay->addSubview(onePlayerVideo);

        auto videoTap = std::make_shared<View>();
        videoTap->setBackgroundColor(Color());
        videoTap->setUserInteractionEnabled(true);
        onePlayerGestureView = videoTap;
        onePlayerGestureTarget = std::make_shared<OnePlayerGestureTarget>();
        onePlayerGestureTarget->onSingleTap = [this]() { handleOnePlayerSingleTap(); };
        onePlayerGestureTarget->onDoubleTap = [this]() {
            if (!onePlayerOpen) return;
            wakeOnePlayerControls();
            if (emit) emit("onePlayerToggle");
        };
        onePlayerGestureTarget->onPan = [this](uiui::PanGestureRecognizer &pan) {
            if (!onePlayerOpen || onePlayerDurationMs <= 0) return;
            const auto loc = pan.locationInView(onePlayerOverlay);
            const double w = std::max(1.0, onePlayerOverlay->bounds().size.width);
            const double h = std::max(1.0, onePlayerOverlay->bounds().size.height);
            switch (pan.state()) {
                case uiui::GestureState::Began:
                    onePlayerGestureMode = 0;
                    onePlayerGestureLandscape = w > h;
                    cancelOnePlayerHide();
                    if (loc) { onePlayerGestureStartX = loc->x; onePlayerGestureStartY = loc->y; }
                    onePlayerGestureStartMs = onePlayerPositionMs;
                    break;
                case uiui::GestureState::Changed: {
                    if (!loc) break;
                    const double dx = loc->x - onePlayerGestureStartX;
                    const double dy = loc->y - onePlayerGestureStartY;
                    if (onePlayerGestureMode == 0 && std::hypot(dx, dy) > 12.0) {
                        if (std::fabs(dx) >= std::fabs(dy) * 1.2) {
                            onePlayerGestureMode = 1;
                        } else if (onePlayerGestureLandscape) {
                            if (onePlayerGestureStartX < w / 3.0) onePlayerGestureMode = 2;
                            else if (onePlayerGestureStartX > w * 2.0 / 3.0) onePlayerGestureMode = 3;
                            else if (dy > 0) onePlayerGestureMode = 4;
                        } else if (dy > 0) {
                            onePlayerGestureMode = 4;
                        }
                    }
                    if (onePlayerGestureMode == 1) {
                        const double deltaMs = dx / w * 90000.0;
                        onePlayerScrubbing = true;
                        onePlayerScrubMs = std::clamp<long long>(onePlayerGestureStartMs + static_cast<long long>(deltaMs), 0LL, onePlayerDurationMs);
                        applyOnePlayerProgressInternal(onePlayerScrubMs, onePlayerDurationMs);
                        showOnePlayerHud("快进 / 快退 " + oneClock(onePlayerScrubMs));
                    } else if (onePlayerGestureMode == 2 || onePlayerGestureMode == 3) {
                        const int delta = static_cast<int>(std::llround(-dy / h * 100.0));
                        showOnePlayerHud(std::string(onePlayerGestureMode == 2 ? "亮度 " : "音量 ") + (delta >= 0 ? "+" : "") + std::to_string(delta) + "%");
                    } else if (onePlayerGestureMode == 4) {
                        showOnePlayerHud(dy > 60.0 ? "松手退出播放" : "下拉退出播放");
                    }
                    break;
                }
                case uiui::GestureState::Ended: {
                    const double dx = loc ? loc->x - onePlayerGestureStartX : 0.0;
                    const double dy = loc ? loc->y - onePlayerGestureStartY : 0.0;
                    if (onePlayerGestureMode == 1) {
                        const int permille = static_cast<int>(std::llround(static_cast<double>(onePlayerScrubMs) / static_cast<double>(std::max(1LL, onePlayerDurationMs)) * 1000.0));
                        onePlayerPositionMs = onePlayerScrubMs;
                        onePlayerScrubbing = false;
                        if (emit) emit("onePlayerSeek|" + std::to_string(std::clamp(permille, 0, 1000)));
                    } else if (onePlayerGestureMode == 2 || onePlayerGestureMode == 3) {
                        const int delta = static_cast<int>(std::llround(-dy / h * 100.0));
                        if (std::abs(delta) >= 4 && emit) {
                            emit(std::string(onePlayerGestureMode == 2 ? "onePlayerBrightnessDelta|" : "onePlayerVolumeDelta|") + std::to_string(delta));
                        }
                    } else if (onePlayerGestureMode == 4) {
                        onePlayerGestureMode = 0;
                        onePlayerScrubbing = false;
                        if (dy > 120.0 && dy > std::fabs(dx) * 1.2 && emit) {
                            emit("onePlayerClose");
                        } else {
                            applyOnePlayerProgressInternal(onePlayerPositionMs, onePlayerDurationMs);
                            hideOnePlayerHudAfterDelay();
                            scheduleOnePlayerHide();
                        }
                        break;
                    }
                    onePlayerGestureMode = 0;
                    onePlayerScrubbing = false;
                    hideOnePlayerHudAfterDelay();
                    scheduleOnePlayerHide();
                    break;
                }
                case uiui::GestureState::Cancelled:
                case uiui::GestureState::Failed:
                    onePlayerGestureMode = 0;
                    onePlayerScrubbing = false;
                    applyOnePlayerProgressInternal(onePlayerPositionMs, onePlayerDurationMs);
                    hideOnePlayerHudAfterDelay();
                    scheduleOnePlayerHide();
                    break;
                default: break;
            }
        };
        onePlayerGestureTarget->onPinch = [this](uiui::PinchGestureRecognizer &pinch) {
            if (!onePlayerOpen) return;
            const double w = std::max(1.0, onePlayerOverlay->bounds().size.width);
            const double h = std::max(1.0, onePlayerOverlay->bounds().size.height);
            const auto state = pinch.state();
            if (state == uiui::GestureState::Began) {
                if (w <= h) return; // 仅横屏允许双指缩放（对齐 MOMPlayerView）
                onePlayerGestureLandscape = true;
                onePlayerPinching = true;
                onePlayerPinchStartScale = onePlayerZoomScale;
                cancelOnePlayerHide();
                showOnePlayerHud("双指缩放画面");
            } else if (state == uiui::GestureState::Changed) {
                if (!onePlayerPinching) return;
                const double next = std::clamp(onePlayerPinchStartScale * std::max(0.01, pinch.scale()), 1.0, 3.0);
                onePlayerZoomScale = next;
                applyOnePlayerZoom();
                showOnePlayerHud("画面缩放 " + std::to_string(static_cast<int>(std::llround(next * 100.0))) + "%");
            } else if (state == uiui::GestureState::Ended || state == uiui::GestureState::Cancelled || state == uiui::GestureState::Failed) {
                if (!onePlayerPinching) return;
                onePlayerPinching = false;
                if (onePlayerZoomScale < 1.02) onePlayerZoomScale = 1.0;
                applyOnePlayerZoom();
                hideOnePlayerHudAfterDelay();
                scheduleOnePlayerHide();
            }
        };
        onePlayerGestureTarget->onLongPress = [this](uiui::LongPressGestureRecognizer &press) {
            if (!onePlayerOpen) return;
            const auto state = press.state();
            if (state == uiui::GestureState::Began) {
                if (onePlayerHoldSpeedRate <= 0.0f) {
                    showOnePlayerHud("长按倍速已关闭");
                    return;
                }
                onePlayerHoldingSpeed = true;
                cancelOnePlayerHide();
                char rateLabel[32];
                std::snprintf(rateLabel, sizeof(rateLabel), "%.1fx 长按倍速播放中", onePlayerHoldSpeedRate);
                showOnePlayerHud(rateLabel);
                if (emit) emit("onePlayerLongPress|1");
            } else if (state == uiui::GestureState::Ended || state == uiui::GestureState::Cancelled || state == uiui::GestureState::Failed) {
                onePlayerHoldingSpeed = false;
                if (emit) emit("onePlayerLongPress|0");
                hideOnePlayerHudAfterDelay();
                scheduleOnePlayerHide();
            }
        };
        auto singleTap = std::make_shared<uiui::TapGestureRecognizer>(1);
        singleTap->addTarget(onePlayerGestureTarget, &OnePlayerGestureTarget::handleSingleTap);
        auto doubleTap = std::make_shared<uiui::TapGestureRecognizer>(2);
        doubleTap->addTarget(onePlayerGestureTarget, &OnePlayerGestureTarget::handleDoubleTap);
        singleTap->requireFailureOf(doubleTap);
        videoTap->addGestureRecognizer(singleTap);
        videoTap->addGestureRecognizer(doubleTap);
        auto playerPan = std::make_shared<uiui::PanGestureRecognizer>();
        playerPan->setMaximumNumberOfTouches(1);
        playerPan->setHysteresis(10.0);
        playerPan->addTarget(onePlayerGestureTarget, &OnePlayerGestureTarget::handlePan);
        videoTap->addGestureRecognizer(playerPan);
        auto playerPinch = std::make_shared<uiui::PinchGestureRecognizer>();
        playerPinch->addTarget(onePlayerGestureTarget, &OnePlayerGestureTarget::handlePinch);
        videoTap->addGestureRecognizer(playerPinch);
        auto playerLongPress = std::make_shared<uiui::LongPressGestureRecognizer>(0.35);
        playerLongPress->setAllowableMovement(18.0);
        playerLongPress->addTarget(onePlayerGestureTarget, &OnePlayerGestureTarget::handleLongPress);
        videoTap->addGestureRecognizer(playerLongPress);
        onePlayerOverlay->addSubview(videoTap);

        const double circle = 40.0;
        auto back = makeGlassCard(circle * 0.5, true);
        onePlayerBackButton = back;
        back->contentView()->addSubview(makeIconView(IconName::ChevronLeft, 18.0, Color::label()));
        back->contentView()->subviews().back()->setFrame({11.0, 11.0, 18.0, 18.0});
        attachPlayerTap(back, [this]() { if (emit) emit("onePlayerClose"); });
        onePlayerOverlay->addSubview(back);

        // 第二十六轮：横屏双指放大后显示「恢复」玻璃按钮（对齐 MOMPlayerView 88×44 玻璃按钮）。
        onePlayerResetZoomButton = makeGlassCard(18.0, true);
        onePlayerResetZoomLabel = makeLabel("恢复", 13.0, FontWeight::Semibold, Color::white(), 1);
        onePlayerResetZoomLabel->setTextAlignment(uiui::TextAlignment::Center);
        onePlayerResetZoomLabel->setFrame({0.0, 8.0, 88.0, 20.0});
        onePlayerResetZoomButton->contentView()->addSubview(onePlayerResetZoomLabel);
        attachPlayerTap(onePlayerResetZoomButton, [this]() {
            onePlayerZoomScale = 1.0;
            applyOnePlayerZoom();
            showOnePlayerHud("已恢复原始比例");
            hideOnePlayerHudAfterDelay();
        });
        onePlayerResetZoomButton->setHidden(true);
        onePlayerOverlay->addSubview(onePlayerResetZoomButton);

        onePlayerTitleLabel = makeLabel("", 15.0, FontWeight::Semibold, Color::white(), 1);
        onePlayerOverlay->addSubview(onePlayerTitleLabel);

        onePlayerMuteButton = makeGlassCard(circle * 0.5, true);
        onePlayerMuteIcon = std::make_shared<ImageView>(flashui::iconImage(flashui::IconName::SpeakerSlashFill));
        onePlayerMuteIcon->setContentGravity(ipr::ContentGravity::ResizeAspect);
        onePlayerMuteIcon->setTintColor(Color::white());
        onePlayerMuteIcon->setUserInteractionEnabled(false);
        onePlayerMuteIcon->setFrame({11.0, 11.0, 18.0, 18.0});
        onePlayerMuteButton->contentView()->addSubview(onePlayerMuteIcon);
        attachPlayerTap(onePlayerMuteButton, [this]() { if (emit) emit("onePlayerMute"); });
        onePlayerOverlay->addSubview(onePlayerMuteButton);

        onePlayerPipButton = makeGlassCard(circle * 0.5, true);
        auto pipIcon = makeIconView(IconName::Pip, 18.0, Color::white());
        pipIcon->setFrame({11.0, 11.0, 18.0, 18.0});
        onePlayerPipButton->contentView()->addSubview(pipIcon);
        attachPlayerTap(onePlayerPipButton, [this]() { if (emit) emit("onePlayerPip"); });
        onePlayerOverlay->addSubview(onePlayerPipButton);

        onePlayerRotateButton = makeGlassCard(circle * 0.5, true);
        auto rotateIcon = makeIconView(IconName::Tv, 18.0, Color::white());
        rotateIcon->setFrame({11.0, 11.0, 18.0, 18.0});
        onePlayerRotateButton->contentView()->addSubview(rotateIcon);
        attachPlayerTap(onePlayerRotateButton, [this]() { if (emit) emit("onePlayerRotate"); });
        onePlayerOverlay->addSubview(onePlayerRotateButton);

        onePlayerSpeedButton = makeGlassCard(16.0, true);
        onePlayerSpeedLabel = makeLabel("1x", 12.0, FontWeight::Semibold, Color::white(), 1);
        onePlayerSpeedLabel->setTextAlignment(uiui::TextAlignment::Center);
        onePlayerSpeedLabel->setFrame({0.0, 7.0, 54.0, 18.0});
        onePlayerSpeedLabel->setUserInteractionEnabled(false);
        onePlayerSpeedButton->contentView()->addSubview(onePlayerSpeedLabel);
        attachPlayerTap(onePlayerSpeedButton, [this]() {
            static const float speeds[] = {0.75f, 1.0f, 1.25f, 1.5f, 2.0f};
            float next = speeds[0];
            for (int i = 0; i < 5; ++i) {
                if (std::fabs(onePlayerSpeed - speeds[i]) < 0.03f) {
                    next = speeds[(i + 1) % 5];
                    break;
                }
            }
            std::ostringstream out;
            out.setf(std::ios::fixed);
            out.precision(2);
            out << next;
            if (emit) emit("onePlayerSpeed|" + out.str());
        });
        onePlayerOverlay->addSubview(onePlayerSpeedButton);

        // 第二十五轮：补齐 MOMPlayerView 的画面尺寸 / 视频信息 / 选集入口（全部挂底部控制面板第二行）。
        onePlayerSizeButton = makeGlassCard(15.0, true);
        onePlayerSizeLabel = makeLabel("适应", 12.0, FontWeight::Semibold, Color::white(), 1);
        onePlayerSizeLabel->setTextAlignment(uiui::TextAlignment::Center);
        onePlayerSizeLabel->setFrame({0.0, 6.0, 72.0, 18.0});
        onePlayerSizeLabel->setUserInteractionEnabled(false);
        onePlayerSizeButton->contentView()->addSubview(onePlayerSizeLabel);
        attachPlayerTap(onePlayerSizeButton, [this]() {
            onePlayerAspectMode = (onePlayerAspectMode + 1) % 3;
            if (onePlayerVideo) onePlayerVideo->setContentGravity(onePlayerAspectGravity());
            if (onePlayerSizeLabel) onePlayerSizeLabel->setText(onePlayerAspectLabel());
            syncOnePlayerOverlay();
        });

        onePlayerInfoButton = makeGlassCard(15.0, true);
        auto infoLabel = makeLabel("信息", 12.0, FontWeight::Semibold, Color::white(), 1);
        infoLabel->setTextAlignment(uiui::TextAlignment::Center);
        infoLabel->setFrame({0.0, 6.0, 72.0, 18.0});
        infoLabel->setUserInteractionEnabled(false);
        onePlayerInfoButton->contentView()->addSubview(infoLabel);
        attachPlayerTap(onePlayerInfoButton, [this]() {
            onePlayerInfoVisible = !onePlayerInfoVisible;
            syncOnePlayerOverlay();
        });

        onePlayerEpisodesButton = makeGlassCard(15.0, true);
        auto episodesLabel = makeLabel("选集", 12.0, FontWeight::Semibold, Color::white(), 1);
        episodesLabel->setTextAlignment(uiui::TextAlignment::Center);
        episodesLabel->setFrame({0.0, 6.0, 72.0, 18.0});
        episodesLabel->setUserInteractionEnabled(false);
        onePlayerEpisodesButton->contentView()->addSubview(episodesLabel);
        attachPlayerTap(onePlayerEpisodesButton, [this]() { if (emit) emit("onePlayerEpisodes"); });

        // 第二十五轮续：字幕入口 + 字幕菜单（搜索/导入/切轨/延后/提前/归零/关闭，对齐 MOMPlayerView）。
        onePlayerSubtitleButton = makeGlassCard(15.0, true);
        auto subtitleLabel = makeLabel("字幕", 12.0, FontWeight::Semibold, Color::white(), 1);
        subtitleLabel->setTextAlignment(uiui::TextAlignment::Center);
        subtitleLabel->setFrame({0.0, 6.0, 66.0, 18.0});
        subtitleLabel->setUserInteractionEnabled(false);
        onePlayerSubtitleButton->contentView()->addSubview(subtitleLabel);
        attachPlayerTap(onePlayerSubtitleButton, [this]() {
            onePlayerSubtitlePanelVisible = !onePlayerSubtitlePanelVisible;
            syncOnePlayerOverlay();
        });
        onePlayerOverlay->addSubview(onePlayerSubtitleButton);

        onePlayerSubtitlePanel = makeGlassCard(20.0, true);
        onePlayerSubtitlePanel->setHidden(true);
        auto subTitle = makeLabel("字幕", 14.0, FontWeight::Semibold, Color::white(), 1);
        subTitle->setFrame({16.0, 12.0, 52.0, 22.0});
        onePlayerSubtitlePanel->contentView()->addSubview(subTitle);
        onePlayerSubtitleStatusLabel = makeLabel("当前：未选择字幕", 11.0, FontWeight::Medium, Color::white(), 2);
        onePlayerSubtitleStatusLabel->setTextAlignment(uiui::TextAlignment::Left);
        onePlayerSubtitleStatusLabel->setLineBreakMode(uiui::LineBreakMode::WordWrapping);
        onePlayerSubtitleStatusLabel->setFrame({70.0, 8.0, 174.0, 34.0});
        onePlayerSubtitlePanel->contentView()->addSubview(onePlayerSubtitleStatusLabel);
        // 第二十六轮：逐条列出字幕轨道（当前轨道带 ✓），最多 12 条；动作行对齐 MOMPlayerView 菜单。
        for (int i = 0; i < 12; ++i) {
            auto row = makeGlassCard(10.0, true);
            row->setHidden(true);
            auto rowLabel = makeLabel("", 12.0, FontWeight::Semibold, Color::white(), 1);
            rowLabel->setTextAlignment(uiui::TextAlignment::Left);
            rowLabel->setFrame({12.0, 6.0, 212.0, 18.0});
            rowLabel->setUserInteractionEnabled(false);
            row->contentView()->addSubview(rowLabel);
            attachPlayerTap(row, [this, i]() {
                onePlayerSubtitlePanelVisible = false;
                applyOnePlayerControlsVisibility();
                if (emit) emit("onePlayerSubtitleSelect|" + std::to_string(i));
                scheduleOnePlayerHide();
            });
            onePlayerSubtitlePanel->contentView()->addSubview(row);
            onePlayerSubtitleTrackRows.push_back(row);
            onePlayerSubtitleTrackLabels.push_back(rowLabel);
        }
        const std::string subtitleActions[7] = {
            "搜索字幕", "导入本地字幕…", "字幕延后 +0.5 秒", "字幕提前 -0.5 秒",
            "字幕偏移归零", "关闭字幕", "取消"
        };
        for (int i = 0; i < 7; ++i) {
            auto row = makeGlassCard(10.0, true);
            auto rowLabel = makeLabel(subtitleActions[i], 12.0, FontWeight::Semibold, Color::white(), 1);
            rowLabel->setTextAlignment(uiui::TextAlignment::Center);
            rowLabel->setFrame({0.0, 6.0, 228.0, 18.0});
            rowLabel->setUserInteractionEnabled(false);
            row->contentView()->addSubview(rowLabel);
            attachPlayerTap(row, [this, i]() {
                onePlayerSubtitlePanelVisible = false;
                applyOnePlayerControlsVisibility();
                if (i == 0) { if (emit) emit("onePlayerSubtitleSearch"); }
                else if (i == 1) { if (emit) emit("onePlayerSubtitleImport"); }
                else if (i == 2) { if (emit) emit("onePlayerSubtitleOffset|0.5"); }
                else if (i == 3) { if (emit) emit("onePlayerSubtitleOffset|-0.5"); }
                else if (i == 4) { if (emit) emit("onePlayerSubtitleReset"); }
                else if (i == 5) { if (emit) emit("onePlayerSubtitleOff"); }
                syncOnePlayerOverlay();
                scheduleOnePlayerHide();
            });
            onePlayerSubtitlePanel->contentView()->addSubview(row);
            onePlayerSubtitleActionRows.push_back(row);
        }
        onePlayerOverlay->addSubview(onePlayerSubtitlePanel);

        onePlayerInfoLabel = makeLabel("", 12.0, FontWeight::Medium, Color::white(), 14);
        onePlayerInfoLabel->setTextAlignment(uiui::TextAlignment::Center);
        onePlayerInfoLabel->setBackgroundColor(Color(0.0f, 0.0f, 0.0f, 0.62f));
        onePlayerInfoLabel->layer()->setCornerRadius(14.0);
        onePlayerInfoLabel->setClipsToBounds(true);
        onePlayerInfoLabel->setHidden(true);
        onePlayerOverlay->addSubview(onePlayerInfoLabel);

        onePlayerCaptionLabel = makeLabel("", 14.0, FontWeight::Semibold, Color::white(), 3);
        onePlayerCaptionLabel->setTextAlignment(uiui::TextAlignment::Center);
        onePlayerCaptionLabel->setLineBreakMode(uiui::LineBreakMode::WordWrapping);
        onePlayerCaptionLabel->setBackgroundColor(Color(0.0f, 0.0f, 0.0f, 0.58f));
        onePlayerCaptionLabel->layer()->setCornerRadius(8.0);
        onePlayerCaptionLabel->setClipsToBounds(true);
        onePlayerCaptionLabel->setHidden(true);
        onePlayerOverlay->addSubview(onePlayerCaptionLabel);

        onePlayerLoadingLabel = makeLabel("正在准备播放…", 14.0, FontWeight::Medium, Color::white(), 1);
        onePlayerLoadingLabel->setTextAlignment(uiui::TextAlignment::Center);
        onePlayerOverlay->addSubview(onePlayerLoadingLabel);

        onePlayerErrorLabel = makeLabel("", 14.0, FontWeight::Medium, Color(1.0f, 0.42f, 0.42f, 1.0f), 4);
        onePlayerErrorLabel->setTextAlignment(uiui::TextAlignment::Center);
        onePlayerOverlay->addSubview(onePlayerErrorLabel);

        onePlayerGestureHint = makeLabel("", 14.0, FontWeight::Semibold, Color::white(), 1);
        onePlayerGestureHint->setTextAlignment(uiui::TextAlignment::Center);
        onePlayerGestureHint->setBackgroundColor(Color(0.0f, 0.0f, 0.0f, 0.55f));
        onePlayerGestureHint->layer()->setCornerRadius(16.0);
        onePlayerGestureHint->setClipsToBounds(true);
        onePlayerGestureHint->setHidden(true);
        onePlayerOverlay->addSubview(onePlayerGestureHint);

        onePlayerRetryButton = makeGlassCard(20.0, true);
        auto retryLabel = makeLabel("重试", 14.0, FontWeight::Semibold, Color::white(), 1);
        retryLabel->setFrame({44.0, 10.0, 60.0, 20.0});
        retryLabel->setTextAlignment(uiui::TextAlignment::Center);
        onePlayerRetryButton->contentView()->addSubview(retryLabel);
        attachPlayerTap(onePlayerRetryButton, [this]() { if (emit) emit("onePlayerRetry"); });
        onePlayerOverlay->addSubview(onePlayerRetryButton);

        onePlayerSwitchLineButton = makeGlassCard(20.0, true);
        auto switchLabel = makeLabel("切换线路", 14.0, FontWeight::Semibold, Color::white(), 1);
        switchLabel->setFrame({0.0, 10.0, 116.0, 20.0});
        switchLabel->setTextAlignment(uiui::TextAlignment::Center);
        onePlayerSwitchLineButton->contentView()->addSubview(switchLabel);
        attachPlayerTap(onePlayerSwitchLineButton, [this]() { if (emit) emit("onePlayerSwitchLine"); });
        onePlayerSwitchLineButton->setHidden(true);
        onePlayerOverlay->addSubview(onePlayerSwitchLineButton);

        onePlayerPanel = makeGlassCard(22.0, true);
        onePlayerOverlay->addSubview(onePlayerPanel);
        onePlayerPlayButton = makeGlassCard(22.0, true);
        onePlayerPlayIcon = std::make_shared<ImageView>(flashui::iconImage(flashui::IconName::PlayFill));
        onePlayerPlayIcon->setContentGravity(ipr::ContentGravity::ResizeAspect);
        onePlayerPlayIcon->setTintColor(Color::white());
        onePlayerPlayIcon->setUserInteractionEnabled(false);
        onePlayerPlayIcon->setFrame({13.0, 13.0, 18.0, 18.0});
        onePlayerPlayButton->contentView()->addSubview(onePlayerPlayIcon);
        attachPlayerTap(onePlayerPlayButton, [this]() { if (emit) emit("onePlayerToggle"); });
        onePlayerPanel->contentView()->addSubview(onePlayerPlayButton);

        onePlayerCurrentLabel = makeLabel("00:00", 12.0, FontWeight::Medium, Color::white(), 1);
        onePlayerCurrentLabel->setTextAlignment(uiui::TextAlignment::Center);
        onePlayerDurationLabel = makeLabel("00:00", 12.0, FontWeight::Medium, Color::white(), 1);
        onePlayerDurationLabel->setTextAlignment(uiui::TextAlignment::Right);
        onePlayerNetworkLabel = makeLabel("--", 11.0, FontWeight::Medium, Color::white(), 1);
        onePlayerNetworkLabel->setTextAlignment(uiui::TextAlignment::Left);
        onePlayerPanel->contentView()->addSubview(onePlayerCurrentLabel);
        onePlayerPanel->contentView()->addSubview(onePlayerDurationLabel);
        onePlayerPanel->contentView()->addSubview(onePlayerNetworkLabel);

        onePlayerProgressTouch = std::make_shared<View>();
        onePlayerProgressTouch->setBackgroundColor(Color());
        onePlayerPanel->contentView()->addSubview(onePlayerProgressTouch);
        onePlayerTrackBg = std::make_shared<View>();
        onePlayerTrackBg->setBackgroundColor(Color::white().withAlphaComponent(0.26f));
        onePlayerTrackBg->layer()->setCornerRadius(2.5);
        onePlayerTrackBg->setClipsToBounds(true);
        onePlayerTrackBg->setUserInteractionEnabled(false);
        onePlayerProgressTouch->addSubview(onePlayerTrackBg);
        onePlayerTrackFill = std::make_shared<View>();
        onePlayerTrackFill->setBackgroundColor(Color::white());
        onePlayerTrackFill->layer()->setCornerRadius(2.5);
        onePlayerTrackFill->setClipsToBounds(true);
        onePlayerTrackFill->setUserInteractionEnabled(false);
        onePlayerProgressTouch->addSubview(onePlayerTrackFill);
        onePlayerKnob = std::make_shared<View>();
        onePlayerKnob->setBackgroundColor(Color::white());
        onePlayerKnob->layer()->setCornerRadius(6.0);
        onePlayerKnob->setClipsToBounds(true);
        onePlayerKnob->setUserInteractionEnabled(false);
        onePlayerProgressTouch->addSubview(onePlayerKnob);

        onePlayerProgressTarget = std::make_shared<OneProgressTarget>();
        onePlayerProgressTarget->onTap = [this](uiui::TapGestureRecognizer &tap) {
            if (!onePlayerOpen || onePlayerDurationMs <= 0 || onePlayerTrackWidth <= 0.0) return;
            const auto location = tap.locationInView(onePlayerProgressTouch);
            if (!location) return;
            const double ratio = std::clamp(location->x / onePlayerTrackWidth, 0.0, 1.0);
            const int permille = static_cast<int>(std::llround(ratio * 1000.0));
            onePlayerPositionMs = static_cast<long long>(ratio * static_cast<double>(onePlayerDurationMs));
            applyOnePlayerProgressInternal(onePlayerPositionMs, onePlayerDurationMs);
            if (emit) emit("onePlayerSeek|" + std::to_string(permille));
            wakeOnePlayerControls();
        };
        onePlayerProgressTarget->onPan = [this](uiui::PanGestureRecognizer &pan) {
            switch (pan.state()) {
                case uiui::GestureState::Began:
                case uiui::GestureState::Changed: {
                    if (onePlayerDurationMs <= 0 || onePlayerTrackWidth <= 0.0) break;
                    const auto location = pan.locationInView(onePlayerProgressTouch);
                    if (!location) break;
                    cancelOnePlayerHide();
                    onePlayerScrubbing = true;
                    const double ratio = std::clamp(location->x / onePlayerTrackWidth, 0.0, 1.0);
                    onePlayerScrubMs = static_cast<long long>(ratio * static_cast<double>(onePlayerDurationMs));
                    applyOnePlayerProgressInternal(onePlayerScrubMs, onePlayerDurationMs);
                    break;
                }
                case uiui::GestureState::Ended: {
                    if (!onePlayerScrubbing || onePlayerDurationMs <= 0) break;
                    const int permille = static_cast<int>(std::llround(
                        static_cast<double>(onePlayerScrubMs) / static_cast<double>(onePlayerDurationMs) * 1000.0
                    ));
                    onePlayerScrubbing = false;
                    onePlayerPositionMs = onePlayerScrubMs;
                    if (emit) emit("onePlayerSeek|" + std::to_string(std::clamp(permille, 0, 1000)));
                    scheduleOnePlayerHide();
                    break;
                }
                case uiui::GestureState::Cancelled:
                case uiui::GestureState::Failed:
                    onePlayerScrubbing = false;
                    applyOnePlayerProgressInternal(onePlayerPositionMs, onePlayerDurationMs);
                    scheduleOnePlayerHide();
                    break;
                default:
                    break;
            }
        };
        auto progressTap = std::make_shared<uiui::TapGestureRecognizer>(1);
        progressTap->addTarget(onePlayerProgressTarget, &OneProgressTarget::handleTap);
        onePlayerProgressTouch->addGestureRecognizer(progressTap);
        auto progressPan = std::make_shared<uiui::PanGestureRecognizer>();
        progressPan->setMaximumNumberOfTouches(1);
        progressPan->setHysteresis(0.0);
        progressPan->addTarget(onePlayerProgressTarget, &OneProgressTarget::handlePan);
        onePlayerProgressTouch->addGestureRecognizer(progressPan);
    }

    void applyOnePlayerProgressInternal(long long positionMs, long long durationMs) {
        if (!onePlayerCurrentLabel || !onePlayerDurationLabel) return;
        const long long duration = std::max(0LL, durationMs);
        const long long position = std::clamp(positionMs, 0LL, duration > 0 ? duration : positionMs);
        onePlayerCurrentLabel->setText(oneClock(position));
        onePlayerDurationLabel->setText(oneClock(duration));
        const double ratio = duration > 0 ? std::clamp(static_cast<double>(position) / static_cast<double>(duration), 0.0, 1.0) : 0.0;
        const double trackW = std::max(1.0, onePlayerTrackWidth);
        const double fillW = static_cast<double>(trackW) * ratio;
        if (onePlayerTrackFill) onePlayerTrackFill->setFrame({0.0, 13.5, fillW, 5.0});
        if (onePlayerKnob) onePlayerKnob->setFrame({std::max(0.0, fillW - 6.0), 10.0, 12.0, 12.0});
    }

    void syncOnePlayerOverlay() {
        if (!onePlayerControlsBuilt || !onePlayerOverlay) return;
        if (!onePlayerOpen) {
            onePlayerOverlay->setHidden(true);
            onePlayerOverlay->setUserInteractionEnabled(false);
            // 第五十一轮：关闭态播放器整棵控件子树（15+ UiUi 玻璃按钮/字幕面板/底部控制条）
            // 从 owner 摘离，不再作为 hidden 层常驻场景树；打开时再挂回最上层。
            if (owner && onePlayerOverlay->superview().get() == owner) {
                onePlayerOverlay->removeFromSuperview();
            }
            if (scroll && owner && playerScrollDetached) {
                owner->insertSubview(scroll, 0);
                playerScrollDetached = false;
            }
            onePlayerScrubbing = false;
            onePlayerSubtitlePanelVisible = false;
            return;
        }
        showOverlay(onePlayerOverlay, true);
        onePlayerOverlay->setUserInteractionEnabled(true);
        if (scroll && owner && !playerScrollDetached && scroll->superview()) {
            // 播放器全覆盖时把底层发现页整棵树摘离，避免隐藏页面 1000~4000 层继续参与每帧场景分析。
            scroll->removeFromSuperview();
            playerScrollDetached = true;
        }
        const double w = lastWidth > 0 ? lastWidth : 390.0;
        const double h = lastHeight > 0 ? lastHeight : 800.0;
        const double top = insets.top;
        const double bottom = insets.bottom;
        const bool wasPlayerLandscape = onePlayerGestureLandscape;
        onePlayerGestureLandscape = w > h;
        if (wasPlayerLandscape && !onePlayerGestureLandscape && onePlayerZoomScale > 1.0) {
            onePlayerZoomScale = 1.0; // 旋转回竖屏时恢复原始比例
        }
        onePlayerOverlay->setFrame({0.0, 0.0, w, h});
        // 视频画面占满顶栏与底部控件之间的区域，默认 ResizeAspect 居中（可切换填充）。
        const double videoTop = top + 56.0;
        const double videoBottom = h - bottom - 154.0;
        onePlayerVideo->setFrame({0.0, videoTop, w, std::max(120.0, videoBottom - videoTop)});
        onePlayerVideo->setHidden(!onePlayerHasFrame);
        // 顶栏 / 视频点击切换层
        if (onePlayerOverlay->subviews().size() > 1) {
            onePlayerOverlay->subviews()[1]->setFrame({0.0, videoTop, w, std::max(120.0, videoBottom - videoTop)});
        }
        onePlayerOverlay->subviews()[2]->setFrame({16.0, top + 8.0, 40.0, 40.0});
        onePlayerTitleLabel->setText(onePlayerTitle);
        onePlayerMuteButton->setFrame({w - 56.0, top + 8.0, 40.0, 40.0});
        onePlayerPipButton->setFrame({w - 56.0 - 48.0, top + 8.0, 40.0, 40.0});
        onePlayerRotateButton->setFrame({w - 56.0 - 96.0, top + 8.0, 40.0, 40.0});
        onePlayerSpeedButton->setFrame({w - 56.0 - 96.0 - 10.0 - 54.0, top + 12.0, 54.0, 32.0});
        onePlayerTitleLabel->setFrame({66.0, top + 16.0, std::max(48.0, w - 66.0 - 56.0 - 96.0 - 10.0 - 54.0 - 8.0), 24.0});
        onePlayerGestureHint->setFrame({(w - 220.0) / 2.0, (videoTop + videoBottom) / 2.0 - 18.0, 220.0, 36.0});
        std::string speedText;
        {
            char buf[16];
            std::snprintf(buf, sizeof(buf), "%.2f", onePlayerSpeed);
            speedText = buf;
            while (!speedText.empty() && speedText.back() == '0') speedText.pop_back();
            if (!speedText.empty() && speedText.back() == '.') speedText.pop_back();
            speedText += "x";
        }
        onePlayerSpeedLabel->setText(speedText);
        onePlayerMuteIcon->setImage(flashui::iconImage(
            onePlayerMuted ? flashui::IconName::SpeakerSlashFill : flashui::IconName::SpeakerWave2Fill
        ));

        onePlayerLoadingLabel->setHidden(!onePlayerLoading || !onePlayerError.empty());
        onePlayerLoadingLabel->setFrame({24.0, h / 2.0 - 12.0, w - 48.0, 24.0});
        const bool hasError = !onePlayerError.empty();
        onePlayerErrorLabel->setHidden(!hasError);
        onePlayerErrorLabel->setText(onePlayerError);
        onePlayerErrorLabel->setFrame({28.0, h / 2.0 - 54.0, w - 56.0, 76.0});
        const bool showSwitch = hasError && onePlayerCanSwitchLine;
        onePlayerRetryButton->setHidden(!hasError);
        if (showSwitch) {
            onePlayerRetryButton->setFrame({(w - 244.0) / 2.0, h / 2.0 + 34.0, 116.0, 40.0});
            onePlayerSwitchLineButton->setHidden(false);
            onePlayerSwitchLineButton->setFrame({(w - 244.0) / 2.0 + 128.0, h / 2.0 + 34.0, 116.0, 40.0});
        } else {
            onePlayerRetryButton->setFrame({(w - 120.0) / 2.0, h / 2.0 + 34.0, 120.0, 40.0});
            onePlayerSwitchLineButton->setHidden(true);
        }

        onePlayerPlayButton->setFrame({14.0, 24.0, 44.0, 44.0});
        onePlayerPlayIcon->setImage(flashui::iconImage(
            onePlayerPaused ? flashui::IconName::PlayFill : flashui::IconName::PauseFill
        ));
        onePlayerCurrentLabel->setFrame({64.0, 36.0, 52.0, 18.0});
        onePlayerDurationLabel->setFrame({w - 32.0 - 16.0 - 60.0, 36.0, 52.0, 18.0});
        const double panelX = 16.0;
        const double panelW = std::max(200.0, w - 32.0);
        const double panelH = 128.0;
        const double panelY = h - bottom - 14.0 - panelH;
        onePlayerPanel->setFrame({panelX, panelY, panelW, panelH});
        const double touchX = 120.0;
        const double touchW = std::max(60.0, panelW - touchX - 70.0);
        onePlayerProgressTouch->setFrame({touchX, 30.0, touchW, 32.0});
        onePlayerTrackWidth = touchW;
        onePlayerTrackBg->setFrame({0.0, 13.5, touchW, 5.0});
        onePlayerDurationLabel->setFrame({panelW - 70.0, 36.0, 54.0, 18.0});
        std::string networkText;
        {
            char netBuf[32];
            if (onePlayerNetworkSpeedBps < 0) {
                networkText = "--";
            } else if (onePlayerNetworkSpeedBps >= 1024LL * 1024LL) {
                std::snprintf(netBuf, sizeof(netBuf), "%.1f MB/s", static_cast<double>(onePlayerNetworkSpeedBps) / 1048576.0);
                networkText = netBuf;
            } else if (onePlayerNetworkSpeedBps >= 1024LL) {
                std::snprintf(netBuf, sizeof(netBuf), "%.1f KB/s", static_cast<double>(onePlayerNetworkSpeedBps) / 1024.0);
                networkText = netBuf;
            } else {
                std::snprintf(netBuf, sizeof(netBuf), "%lld B/s", onePlayerNetworkSpeedBps);
                networkText = netBuf;
            }
        }
        onePlayerNetworkLabel->setText(networkText);
        // 网速单独放在进度条下方一行，不再盖在进度条/拖动热区上（原 y=36 与进度轨道重叠）。
        onePlayerNetworkLabel->setFrame({touchX, 63.0, std::min(touchW, 128.0), 16.0});
        const double rowY = 85.0;
        const double btnW = std::clamp((panelW - 32.0 - 24.0) / 4.0, 60.0, 72.0);
        const double btnGap = 8.0;
        const double btnStart = 16.0;
        if (onePlayerSizeButton) onePlayerSizeButton->setFrame({btnStart, rowY, btnW, 30.0});
        if (onePlayerInfoButton) onePlayerInfoButton->setFrame({btnStart + (btnW + btnGap), rowY, btnW, 30.0});
        if (onePlayerEpisodesButton) onePlayerEpisodesButton->setFrame({btnStart + 2.0 * (btnW + btnGap), rowY, btnW, 30.0});
        if (onePlayerSubtitleButton) onePlayerSubtitleButton->setFrame({btnStart + 3.0 * (btnW + btnGap), rowY, btnW, 30.0});
        if (onePlayerSizeLabel) {
            onePlayerSizeLabel->setText(onePlayerAspectLabel());
            onePlayerSizeLabel->setFrame({0.0, 6.0, btnW, 18.0});
        }
        if (onePlayerInfoVisible) {
            std::string infoText;
            double infoLines = 1.0;
            if (!onePlayerStatsData.empty()) {
                std::istringstream statsStream(onePlayerStatsData);
                std::string line;
                while (std::getline(statsStream, line)) {
                    if (line.empty()) continue;
                    const auto tab = line.find('\t');
                    std::string rendered = tab == std::string::npos
                        ? line : line.substr(0, tab) + "：" + line.substr(tab + 1);
                    if (!infoText.empty()) infoText += "\n";
                    infoText += rendered;
                    infoLines += 1.0;
                }
            }
            if (infoText.empty()) {
                std::string frameText = (onePlayerFrameWidth > 0 && onePlayerFrameHeight > 0)
                    ? (std::to_string(onePlayerFrameWidth) + "x" + std::to_string(onePlayerFrameHeight)) : "-";
                char speedBuf[16];
                std::snprintf(speedBuf, sizeof(speedBuf), "%.2fx", onePlayerSpeed);
                infoText = onePlayerTitle + "\n时长 " + oneClock(onePlayerDurationMs) + "  ·  倍速 " + speedBuf +
                    "  ·  画面 " + frameText + " (" + onePlayerAspectLabel() + ")";
                infoLines = 2.0;
            }
            onePlayerInfoLabel->setText(infoText);
            onePlayerInfoLabel->setFrame({
                20.0, videoTop + 54.0, std::max(140.0, w - 40.0),
                std::min(280.0, 18.0 + infoLines * 21.0)
            });
        }
        if (onePlayerResetZoomButton) {
            onePlayerResetZoomButton->setFrame({(w - 88.0) / 2.0, videoBottom - 50.0, 88.0, 36.0});
        }
        const auto tracks = parseOnePlayerTracks();
        const int trackCount = std::min<int>(
            static_cast<int>(tracks.size()), static_cast<int>(onePlayerSubtitleTrackRows.size())
        );
        for (int i = 0; i < static_cast<int>(onePlayerSubtitleTrackRows.size()); ++i) {
            auto &row = onePlayerSubtitleTrackRows[static_cast<size_t>(i)];
            auto &label = onePlayerSubtitleTrackLabels[static_cast<size_t>(i)];
            const bool visible = i < trackCount;
            row->setHidden(!visible);
            if (!visible) continue;
            row->setFrame({12.0, 44.0 + i * 32.0, 236.0, 30.0});
            label->setText((tracks[static_cast<size_t>(i)].first ? "✓ " : "") + tracks[static_cast<size_t>(i)].second);
            label->setFrame({10.0, 6.0, 216.0, 18.0});
        }
        const double actionStart = 46.0 + trackCount * 32.0 + (trackCount > 0 ? 6.0 : 0.0);
        for (int i = 0; i < static_cast<int>(onePlayerSubtitleActionRows.size()); ++i) {
            onePlayerSubtitleActionRows[static_cast<size_t>(i)]->setFrame({
                12.0, actionStart + i * 34.0, 236.0, 30.0
            });
        }
        const double subPanelH = actionStart + onePlayerSubtitleActionRows.size() * 34.0 + 10.0;
        double subPanelY = panelY - 10.0 - subPanelH;
        if (subPanelY < top + 52.0) subPanelY = top + 52.0;
        onePlayerSubtitlePanel->setFrame({(w - 260.0) / 2.0, subPanelY, 260.0, subPanelH});
        onePlayerSubtitleStatusLabel->setText(onePlayerSubtitleStatus.empty() ? "当前：未选择字幕" : onePlayerSubtitleStatus);
        const bool hasCaption = !onePlayerCaptionText.empty();
        onePlayerCaptionLabel->setHidden(!hasCaption);
        if (hasCaption) {
            onePlayerCaptionLabel->setText(onePlayerCaptionText);
            onePlayerCaptionLabel->setFrame({16.0, videoBottom - 64.0, std::max(80.0, w - 32.0), 48.0});
        }
        applyOnePlayerProgressInternal(
            onePlayerScrubbing ? onePlayerScrubMs : onePlayerPositionMs, onePlayerDurationMs
        );
        applyOnePlayerZoom();
        applyOnePlayerControlsVisibility();
    }

    void applyState(const std::string &payload) {
        const bool changed = payload != lastPayload;
        if (!changed) return;
        lastPayload = payload;
        const std::string structuralSignature = discoverStructuralSignature(payload);
        const bool structureChanged = structuralSignature != lastStructuralSignature;
        lastStructuralSignature = structuralSignature;
        const auto values = parseStatePayload(payload);
        stage = valueOf(values, "stage", "list");
        const std::string nextSelected = valueOf(values, "selected");
        if (nextSelected != selectedId) closeFilterMenu();
        selectedId = nextSelected;
        notice = valueOf(values, "notice");
        gatePhase = valueOf(values, "gatePhase", "idle");
        gateStatus = valueOf(values, "gateStatus");
        gateUrl = valueOf(values, "gateUrl");
        moduleTitle = valueOf(values, "moduleTitle");
        moduleSubtitle = valueOf(values, "moduleSubtitle");
        moduleIcon = valueOf(values, "moduleIcon");
        moduleGateHost = valueOf(values, "moduleGateHost");
        loading = flagOf(values, "loading");
        loadingMore = flagOf(values, "loadingMore");
        refreshing = flagOf(values, "refreshing");
        error = valueOf(values, "error");
        query = valueOf(values, "query");
        totalLabel = valueOf(values, "totalLabel");
        syncSummary = valueOf(values, "syncSummary");
        syncing = flagOf(values, "syncing");
        hasMore = flagOf(values, "hasMore");
        page = intOf(values, "page");
        coverDir = valueOf(values, "coverDir");
        markDir = valueOf(values, "markDir");
        const std::string previousTheme = theme;
        theme = valueOf(values, "theme", "system");
        selectedCategoryId = valueOf(values, "selectedCategory");
        oneDate = valueOf(values, "oneDate");
        oneDateOptions.clear();
        const int oneDateOptionCount = intOf(values, "oneDateOptionCount");
        for (int i = 0; i < oneDateOptionCount; ++i) {
            const std::string prefix = "oneDateOption." + std::to_string(i) + ".";
            oneDateOptions.emplace_back(valueOf(values, prefix + "date"), valueOf(values, prefix + "label"));
        }
        oneMonth = valueOf(values, "oneMonth");
        oneDay = valueOf(values, "oneDay");
        oneZone = valueOf(values, "oneZone");
        oneTag = valueOf(values, "oneTag");
        oneContentCount = intOf(values, "oneContentCount");
        oneTags.clear();
        const int oneTagCount = intOf(values, "oneTagCount");
        for (int i = 0; i < oneTagCount; ++i) {
            const std::string prefix = "oneTag." + std::to_string(i) + ".";
            OneTagEntry entry;
            entry.key = valueOf(values, prefix + "key");
            entry.label = valueOf(values, prefix + "label");
            entry.count = intOf(values, prefix + "count");
            if (!entry.label.empty()) oneTags.push_back(std::move(entry));
        }
        const std::string previousPanelMode = oneAccountMode;
        oneAccountMode = valueOf(values, "oneAccountMode");
        if (oneAccountMode != previousPanelMode) {
            if (oneAccountMode.empty() || oneAccountMode != closedOnePanelMode) closedOnePanelMode.clear();
        }
        oneAccountTitle = valueOf(values, "oneAccountTitle", "游客");
        oneAccountSubtitle = valueOf(values, "oneAccountSubtitle", "未连接");
        oneAccountIsGuest = valueOf(values, "oneAccountIsGuest", "1") != "0";
        oneAccountBusy = valueOf(values, "oneAccountBusy", "0") == "1";
        oneAccountMessage = valueOf(values, "oneAccountMessage");
        oneLoginMobile = valueOf(values, "oneLoginMobile");
        oneLoginPasswordLength = intOf(values, "oneLoginPasswordLength");
        oneHlsPlayback = valueOf(values, "oneHlsPlayback", "1") != "0";
        oneShowStartupDuration = valueOf(values, "oneShowStartupDuration", "0") == "1";
        oneFastStart = valueOf(values, "oneFastStart", "0") == "1";
        oneMonthOptions.clear();
        const int oneMonthOptionCount = intOf(values, "oneMonthOptionCount");
        for (int i = 0; i < oneMonthOptionCount; ++i) {
            const std::string prefix = "oneMonthOption." + std::to_string(i) + ".";
            oneMonthOptions.emplace_back(valueOf(values, prefix + "key"), valueOf(values, prefix + "label"));
        }
        oneMonthDays.clear();
        const int oneMonthDayCount = intOf(values, "oneMonthDayCount");
        for (int i = 0; i < oneMonthDayCount; ++i) {
            const std::string prefix = "oneMonthDay." + std::to_string(i) + ".";
            oneMonthDays.emplace_back(valueOf(values, prefix + "key"), valueOf(values, prefix + "label"));
        }
        huangguoLines.clear();
        huangguoLineLatencies.clear();
        const int huangguoLineCount = intOf(values, "huangguoLineCount");
        for (int i = 0; i < huangguoLineCount; ++i) {
            huangguoLines.push_back(valueOf(values, "huangguoLine." + std::to_string(i)));
            const std::string latencyKey = "huangguoLine." + std::to_string(i) + ".latency";
            huangguoLineLatencies.push_back(values.find(latencyKey) == values.end() ? -1 : intOf(values, latencyKey));
        }
        huangguoLineIndex = intOf(values, "huangguoLineIndex");
        huangguoLineSummary = valueOf(values, "huangguoLineSummary");
        huangguoLineMessage = valueOf(values, "huangguoLineMessage");
        huangguoLineBusy = flagOf(values, "huangguoLineBusy");
        huangguoDeadLines.clear();
        const int huangguoDeadLineCount = intOf(values, "huangguoDeadLineCount");
        for (int i = 0; i < huangguoDeadLineCount; ++i) {
            const std::string line = valueOf(values, "huangguoDeadLine." + std::to_string(i));
            if (!line.empty()) huangguoDeadLines.push_back(line);
        }
        huangguoTopicsOpen = flagOf(values, "huangguoTopicsOpen");
        huangguoTopicsLoading = flagOf(values, "huangguoTopicsLoading");
        huangguoTopicsError = valueOf(values, "huangguoTopicsError");
        huangguoTopicSlug = valueOf(values, "huangguoTopicSlug");
        huangguoTopicTitle = valueOf(values, "huangguoTopicTitle");
        huangguoAscending = valueOf(values, "huangguoAscending", "1") != "0";
        huangguoAutoNext = valueOf(values, "huangguoAutoNext", "1") != "0";
        huangguoTopics.clear();
        const int huangguoTopicCount = intOf(values, "huangguoTopicCount");
        for (int i = 0; i < huangguoTopicCount; ++i) {
            TopicEntry topic;
            const std::string prefix = "huangguoTopic." + std::to_string(i) + ".";
            topic.slug = valueOf(values, prefix + "slug");
            topic.title = valueOf(values, prefix + "title");
            topic.count = valueOf(values, prefix + "count");
            topic.intro = valueOf(values, prefix + "intro");
            topic.coverPath = valueOf(values, prefix + "cover");
            if (!topic.slug.empty()) huangguoTopics.push_back(std::move(topic));
        }
        ltx115LoggedIn = flagOf(values, "ltx115LoggedIn");
        ltxPikPakLoggedIn = flagOf(values, "ltxPikPakLoggedIn");
        ltxCloudRunning = flagOf(values, "ltxCloudRunning");
        ltxCloudStage = valueOf(values, "ltxCloudStage");
        ltxCloudPercent = intOf(values, "ltxCloudPercent");
        ltxCloudElapsedMs = std::strtoll(valueOf(values, "ltxCloudElapsedMs", "0").c_str(), nullptr, 10);
        ltxCloudError = valueOf(values, "ltxCloudError");
        ltxCloudKind = valueOf(values, "ltxCloudKind");
        ltxAccountMode = valueOf(values, "ltxAccountMode");
        ltxAccountBusy = flagOf(values, "ltxAccountBusy");
        ltxAccountMessage = valueOf(values, "ltxAccountMessage");
        ltx115Nickname = valueOf(values, "ltx115Nickname");
        ltxCookieDraftMasked = valueOf(values, "ltxCookieDraftMasked");
        ltxPikPakUserCode = valueOf(values, "ltxPikPakUserCode");
        ltxPikPakVerifyUrl = valueOf(values, "ltxPikPakVerifyUrl");
        ltxPikPakExpiresIn = std::strtoll(valueOf(values, "ltxPikPakExpiresIn", "0").c_str(), nullptr, 10);
        javHomeLoading = flagOf(values, "javHomeLoading");
        javHomeError = valueOf(values, "javHomeError");
        javShuffleSeed = std::strtoll(valueOf(values, "javShuffleSeed", "0").c_str(), nullptr, 10);
        javSourcePanelOpen = flagOf(values, "javSourcePanelOpen");
        javAutoDetecting = flagOf(values, "javAutoDetecting");
        javSelectedSource = valueOf(values, "javSelectedSource", "javplaypro");
        javSources.clear();
        const int javSourceCount = intOf(values, "javSourceCount");
        for (int i = 0; i < javSourceCount; ++i) {
            const std::string prefix = "javSource." + std::to_string(i) + ".";
            JavSourceEntry source;
            source.id = valueOf(values, prefix + "id");
            source.title = valueOf(values, prefix + "title");
            source.detail = valueOf(values, prefix + "detail");
            source.loading = flagOf(values, prefix + "loading");
            source.available = flagOf(values, prefix + "available");
            source.message = valueOf(values, prefix + "message");
            source.qualities = valueOf(values, prefix + "qualities");
            source.probingQuality = flagOf(values, prefix + "probingQuality");
            source.selected = flagOf(values, prefix + "selected");
            if (!source.id.empty()) javSources.push_back(std::move(source));
        }
        javSubpageUrl = valueOf(values, "javSubpageUrl");
        javSubpageTitle = valueOf(values, "javSubpageTitle");
        javRankings.clear();
        const int javRankingCount = intOf(values, "javRankingCount");
        for (int i = 0; i < javRankingCount; ++i) {
            JavRankingEntry entry;
            const std::string prefix = "javRanking." + std::to_string(i) + ".";
            entry.slug = valueOf(values, prefix + "slug");
            entry.title = valueOf(values, prefix + "title");
            entry.badge = valueOf(values, prefix + "badge");
            entry.coverPath = valueOf(values, prefix + "cover");
            entry.url = valueOf(values, prefix + "url");
            if (!entry.slug.empty()) javRankings.push_back(std::move(entry));
        }
        javActors.clear();
        const int javActorCount = intOf(values, "javActorCount");
        for (int i = 0; i < javActorCount; ++i) {
            JavActorEntry actor;
            const std::string prefix = "javActor." + std::to_string(i) + ".";
            actor.slug = valueOf(values, prefix + "slug");
            actor.name = valueOf(values, prefix + "name");
            actor.score = valueOf(values, prefix + "score");
            actor.specs = valueOf(values, prefix + "specs");
            actor.url = valueOf(values, prefix + "url");
            const int vc = intOf(values, prefix + "videoCount");
            for (int j = 0; j < vc; ++j) {
                const std::string vp = prefix + "video." + std::to_string(j) + ".";
                JavVideoEntry video;
                video.id = valueOf(values, vp + "id");
                video.title = valueOf(values, vp + "title");
                video.code = valueOf(values, vp + "code");
                video.coverPath = valueOf(values, vp + "cover");
                video.url = valueOf(values, vp + "url");
                if (!video.title.empty() || !video.coverPath.empty()) actor.videos.push_back(std::move(video));
            }
            if (!actor.slug.empty()) javActors.push_back(std::move(actor));
        }
        javSections.clear();
        const int javSectionCount = intOf(values, "javSectionCount");
        for (int i = 0; i < javSectionCount; ++i) {
            JavSectionEntry section;
            const std::string prefix = "javSection." + std::to_string(i) + ".";
            section.id = valueOf(values, prefix + "id");
            section.title = valueOf(values, prefix + "title");
            section.moreUrl = valueOf(values, prefix + "more");
            section.isRandom = flagOf(values, prefix + "random");
            const int vc = intOf(values, prefix + "videoCount");
            for (int j = 0; j < vc; ++j) {
                const std::string vp = prefix + "video." + std::to_string(j) + ".";
                JavVideoEntry video;
                video.id = valueOf(values, vp + "id");
                video.title = valueOf(values, vp + "title");
                video.code = valueOf(values, vp + "code");
                video.coverPath = valueOf(values, vp + "cover");
                video.url = valueOf(values, vp + "url");
                video.score = valueOf(values, vp + "score");
                video.badge = valueOf(values, vp + "badge");
                if (!video.title.empty() || !video.coverPath.empty()) section.videos.push_back(std::move(video));
            }
            if (!section.id.empty()) javSections.push_back(std::move(section));
        }
        categories.clear();
        const int categoryCount = intOf(values, "categoryCount");
        for (int i = 0; i < categoryCount; ++i) {
            const std::string prefix = "category." + std::to_string(i) + ".";
            categories.push_back({valueOf(values, prefix + "id"), valueOf(values, prefix + "label")});
        }
        items.clear();
        const int itemCount = intOf(values, "itemCount");
        for (int i = 0; i < itemCount; ++i) {
            const std::string prefix = "item." + std::to_string(i) + ".";
            ItemEntry entry;
            entry.id = valueOf(values, prefix + "id");
            entry.title = valueOf(values, prefix + "title");
            entry.subtitle = valueOf(values, prefix + "subtitle");
            entry.coverPath = valueOf(values, prefix + "cover");
            entry.coverUrl = valueOf(values, prefix + "coverUrl");
            entry.tags = valueOf(values, prefix + "tags");
            entry.badge = valueOf(values, prefix + "badge");
            entry.pageUrl = valueOf(values, prefix + "pageUrl");
            if (!entry.id.empty() || !entry.title.empty()) items.push_back(std::move(entry));
        }
        detailLoadingText = flagOf(values, "detailLoading") ? "正在加载详情…" : "";
        detailError = valueOf(values, "detailError");
        detail = DetailEntry();
        if (flagOf(values, "detailCount")) {
            detail.present = true;
            detail.id = valueOf(values, "detail.id");
            detail.title = valueOf(values, "detail.title");
            detail.subtitle = valueOf(values, "detail.subtitle");
            detail.meta = valueOf(values, "detail.meta");
            detail.coverPath = valueOf(values, "detail.cover");
            detail.coverUrl = valueOf(values, "detail.coverUrl");
            detail.synopsis = valueOf(values, "detail.synopsis");
            detail.pageUrl = valueOf(values, "detail.pageUrl");
            detail.module = valueOf(values, "detail.module");
            detail.liked = flagOf(values, "detail.liked");
            detail.dateText = valueOf(values, "detail.date");
            detail.actionMessage = valueOf(values, "detail.actionMessage");
            const int detailTagCount = intOf(values, "detailTagCount");
            for (int i = 0; i < detailTagCount; ++i) {
                const std::string tag = valueOf(values, "detailTag." + std::to_string(i));
                if (!tag.empty()) detail.tags.push_back(tag);
            }
            const int detailBlockCount = intOf(values, "detailBlockCount");
            for (int i = 0; i < detailBlockCount; ++i) {
                const std::string prefix = "detailBlock." + std::to_string(i) + ".";
                BlockEntry block;
                block.kind = valueOf(values, prefix + "kind");
                block.value = valueOf(values, prefix + "value");
                block.alt = valueOf(values, prefix + "alt");
                block.coverPath = valueOf(values, prefix + "cover");
                block.url = valueOf(values, prefix + "url");
                if (!block.kind.empty()) detail.blocks.push_back(std::move(block));
            }
            if (detail.id != lastDetailId) {
                lastDetailId = detail.id;
                detailTitleExpanded = false;
                huangguoEpisodesExpanded = false;
                huangguoSynopsisExpanded = false;
            }
            const int resourceCount = intOf(values, "resourceCount");
            for (int i = 0; i < resourceCount; ++i) {
                const std::string prefix = "resource." + std::to_string(i) + ".";
                detail.resources.push_back({valueOf(values, prefix + "label"), valueOf(values, prefix + "kind")});
            }
        }
        // ── 第十八轮：ONE 详情 / 播放器 payload 解析 ─────────────────────────────────────
        const bool wasPlayerOpen = onePlayerOpen;
        const bool wasPlayerLoading = onePlayerLoading;
        oneDetailLoading = flagOf(values, "oneDetailLoading");
        oneDetailError = valueOf(values, "oneDetailError");
        oneDetailMessage = valueOf(values, "oneDetailMessage");
        const std::string previousOneDetailId = oneDetail.id;
        oneDetail = OneDetailEntry();
        if (flagOf(values, "oneDetailCount")) {
            oneDetail.present = true;
            oneDetail.id = valueOf(values, "oneDetail.id");
            oneDetail.title = valueOf(values, "oneDetail.title");
            oneDetail.author = valueOf(values, "oneDetail.author");
            oneDetail.day = valueOf(values, "oneDetail.day");
            oneDetail.desc = valueOf(values, "oneDetail.desc");
            oneDetail.coverPath = valueOf(values, "oneDetail.cover");
            oneDetail.coverUrl = valueOf(values, "oneDetail.coverUrl");
            oneDetail.videoLength = valueOf(values, "oneDetail.videoLength");
            oneDetail.views = valueOf(values, "oneDetail.views", "0");
            oneDetail.likes = valueOf(values, "oneDetail.likes", "0");
            oneDetail.collections = valueOf(values, "oneDetail.collections", "0");
            oneDetail.replies = valueOf(values, "oneDetail.replies", "0");
            oneDetail.liked = flagOf(values, "oneDetail.liked");
            oneDetail.downloading = flagOf(values, "oneDetail.downloading");
            oneDetail.hasVideo = flagOf(values, "oneDetail.hasVideo");
            oneDetail.mp4Count = intOf(values, "oneDetail.mp4Count");
            oneDetail.hlsCount = intOf(values, "oneDetail.hlsCount");
            const int tagCount = intOf(values, "oneDetail.tagCount");
            for (int i = 0; i < tagCount; ++i) {
                const std::string tag = valueOf(values, "oneDetail.tag." + std::to_string(i));
                if (!tag.empty()) oneDetail.tags.push_back(tag);
            }
            const int lineCount = intOf(values, "oneDetail.lineCount");
            for (int i = 0; i < lineCount; ++i) {
                OneLineEntry line;
                line.label = valueOf(values, "oneDetail.line." + std::to_string(i) + ".label");
                line.latency = intOf(values, "oneDetail.line." + std::to_string(i) + ".latency");
                oneDetail.lines.push_back(std::move(line));
            }
            const std::string lineIndexText = valueOf(values, "oneDetail.lineIndex");
            oneDetail.lineIndex = lineIndexText.empty() ? -1 : intOf(values, "oneDetail.lineIndex");
            oneDetail.testingLines = flagOf(values, "oneDetail.testingLines");
            if (oneDetail.id != previousOneDetailId) {
                oneCollectionShowAll = false;
                oneSeriesShowAll = false;
                oneExpandedCommentIds.clear();
                oneSheetMode.clear();
            }
        }
        oneSeriesTitle = valueOf(values, "oneSeries.title");
        oneSeriesChapters.clear();
        const int seriesCount = intOf(values, "oneSeriesCount");
        for (int i = 0; i < seriesCount; ++i) {
            OneSeriesChapterEntry chapter;
            const std::string prefix = "oneSeries.chapter." + std::to_string(i) + ".";
            chapter.id = valueOf(values, prefix + "id");
            chapter.index = intOf(values, prefix + "index");
            chapter.title = valueOf(values, prefix + "title");
            chapter.coverPath = valueOf(values, prefix + "cover");
            chapter.day = valueOf(values, prefix + "day");
            if (!chapter.id.empty()) oneSeriesChapters.push_back(std::move(chapter));
        }
        oneCollectionTitle = valueOf(values, "oneCollection.title");
        oneCollectionItems.clear();
        const int collectionCount = intOf(values, "oneCollection.count");
        for (int i = 0; i < collectionCount; ++i) {
            OneCollectionEntry item;
            const std::string prefix = "oneCollection.item." + std::to_string(i) + ".";
            item.id = valueOf(values, prefix + "id");
            item.title = valueOf(values, prefix + "title");
            item.coverPath = valueOf(values, prefix + "cover");
            item.summary = valueOf(values, prefix + "summary");
            item.author = valueOf(values, prefix + "author");
            if (!item.id.empty()) oneCollectionItems.push_back(std::move(item));
        }
        oneComments.clear();
        const int commentCount = intOf(values, "oneCommentCount");
        for (int i = 0; i < commentCount; ++i) {
            OneCommentEntry comment;
            const std::string prefix = "oneComment." + std::to_string(i) + ".";
            comment.id = valueOf(values, prefix + "id");
            comment.author = valueOf(values, prefix + "author");
            comment.text = valueOf(values, prefix + "text");
            comment.day = valueOf(values, prefix + "day");
            comment.likes = valueOf(values, prefix + "likes", "0");
            comment.replies = valueOf(values, prefix + "replies", "0");
            comment.avatarPath = valueOf(values, prefix + "avatar");
            const int imageCount = intOf(values, prefix + "imgCount");
            for (int j = 0; j < imageCount; ++j) {
                const std::string path = valueOf(values, prefix + "img." + std::to_string(j));
                if (!path.empty()) comment.images.push_back(path);
            }
            if (!comment.id.empty()) oneComments.push_back(std::move(comment));
        }
        oneCommentsExpanded = flagOf(values, "oneCommentsExpanded");
        oneCommentsPage = intOf(values, "oneCommentsPage");
        oneCommentsHasMore = flagOf(values, "oneCommentsHasMore");
        oneCommentsLoading = flagOf(values, "oneCommentsLoading");

        if (javSourcePanelOpen && stage == "detail" && selectedId == "jav") oneSheetMode = "javSources";
        // 关闭时保留 javSources 类型，让 rebuildOneSheet 的 shouldShow=false 分支真正执行下滑关闭。
        if (huangguoTopicsOpen && stage == "module" && selectedId == "huangguo") oneSheetMode = "huangguoTopics";
        else if (oneSheetMode == "huangguoTopics") oneSheetMode.clear();
        if (!(oneSheetMode == "oneCalendar" && stage == "module" && selectedId == "one")) {
            if (oneSheetMode == "oneCalendar") oneSheetMode.clear();
        }
        onePlayerOpen = flagOf(values, "onePlayerOpen");
        if (onePlayerOpen) oneSheetMode.clear();
        const std::string previousOnePlayerTitle = onePlayerTitle;
        onePlayerTitle = valueOf(values, "onePlayerTitle");
        onePlayerLoading = flagOf(values, "onePlayerLoading");
        onePlayerPaused = flagOf(values, "onePlayerPaused");
        onePlayerMuted = flagOf(values, "onePlayerMuted");
        onePlayerError = valueOf(values, "onePlayerError");
        onePlayerPositionMs = std::strtoll(valueOf(values, "onePlayerPositionMs", "0").c_str(), nullptr, 10);
        onePlayerDurationMs = std::strtoll(valueOf(values, "onePlayerDurationMs", "0").c_str(), nullptr, 10);
        const std::string playerLineText = valueOf(values, "onePlayerLineIndex");
        onePlayerLineIndex = playerLineText.empty() ? -1 : intOf(values, "onePlayerLineIndex");
        onePlayerResumeMs = std::strtoll(valueOf(values, "onePlayerResumeMs", "0").c_str(), nullptr, 10);
        onePlayerSpeed = floatOf(values, "onePlayerSpeed", 1.0f);
        onePlayerHoldSpeedRate = floatOf(values, "onePlayerHoldSpeedRate", 2.0f);
        onePlayerCanSwitchLine = flagOf(values, "onePlayerCanSwitchLine");
        // 仅首次打开或切换播放条目时清空旧帧；同一条目内 loading 状态变化保留上一帧，避免起播/缓冲时黑屏闪烁。
        if (onePlayerOpen && (!wasPlayerOpen || previousOnePlayerTitle != onePlayerTitle)) {
            onePlayerHasFrame = false;
            onePlayerScrubbing = false;
            onePlayerSubtitlePanelVisible = false;
            onePlayerInfoVisible = false;
            onePlayerCaptionText.clear();
            onePlayerNetworkSpeedBps = 0;
            onePlayerSubtitleStatus = "当前：未选择字幕";
            onePlayerTracksData.clear();
            onePlayerStatsData.clear();
            onePlayerControlsVisible = true;
            onePlayerHoldingSpeed = false;
            onePlayerPinching = false;
            onePlayerGestureMode = 0;
            onePlayerZoomScale = 1.0;
            onePlayerPinchStartScale = 1.0;
            cancelOnePlayerHide();
            hideOnePlayerHud();
            if (onePlayerVideo) onePlayerVideo->setHidden(true);
        }
        if (!onePlayerOpen && wasPlayerOpen) {
            onePlayerHasFrame = false;
            onePlayerScrubbing = false;
            onePlayerSubtitlePanelVisible = false;
            onePlayerInfoVisible = false;
            onePlayerCaptionText.clear();
            onePlayerControlsVisible = true;
            onePlayerHoldingSpeed = false;
            onePlayerPinching = false;
            onePlayerGestureMode = 0;
            onePlayerZoomScale = 1.0;
            cancelOnePlayerHide();
            hideOnePlayerHud();
        }
        const bool discoverPlayerFullscreen = onePlayerOpen;
        if (discoverPlayerFullscreen != wasPlayerOpen && owner) {
            // 同步通知根视图重新布局：ShellRoot 会据此隐藏/恢复底栏（全屏播放时不让底栏压住进度条）。
            auto parent = owner->superview();
            while (parent) {
                parent->setNeedsLayout();
                parent = parent->superview();
            }
            owner->setNeedsLayout();
        }

        if (stage != "module" || selectedId != "ltx") closeLtxMenu();
        if (stage != "module") closeFilterMenu();
        if (stage != "module" || selectedId != "one" || oneAccountMode.empty()) closeOnePanel();
        if (onePlayerOpen) {
            closeFilterMenu();
            closeOnePanel();
            closeLtxMenu();
        }
        syncOnePlayerOverlay();
        syncLtxAccountOverlay();
        if (onePlayerOpen) {
            if (onePlayerPaused || onePlayerLoading || !onePlayerError.empty()) cancelOnePlayerHide();
            else scheduleOnePlayerHide();
        } else {
            cancelOnePlayerHide();
        }
        if (!structureChanged && (oneSheetMode == "javSources" || javSourcePanelOpen)) rebuildOneSheet();
        if (structureChanged) {
            if (changed) scheduleRebuild();
        } else {
            // 第四十六轮：ONE 播放器进度/暂停/倍速/字幕/统计与搜索框文字只做局部更新，不重建整页。
            if (theme != previousTheme) restyleThemeMarks();
            updateSearchFieldOnly();
            syncOnePlayerOverlay();
            syncLtxAccountOverlay();
        }
    }

    void restyleThemeMarks() {
        if (!owner || markDir.empty()) return;
        const bool dark = owner->traitCollection().userInterfaceStyle == uiui::UserInterfaceStyle::Dark;
        for (auto it = themeMarkViews.begin(); it != themeMarkViews.end();) {
            auto imageView = it->second.lock();
            if (!imageView) {
                it = themeMarkViews.erase(it);
                continue;
            }
            const std::string fileName = it->first == "jav"
                ? (dark ? "JavMark.png" : "JavMarkLight.png")
                : (dark ? "BuyGuaMark.png" : "BuyGuaMarkLight.png");
            if (auto image = loadMarkImage(markDir + "/" + fileName, false, Color::label())) {
                imageView->setImage(image);
            }
            ++it;
        }
    }

    void scheduleRebuild() {
        if (rebuildPending) return;
        rebuildPending = true;
        Impl *self = this;
        deferOnOwner(*owner, [self]() {
            self->rebuildPending = false;
            self->rebuildContent();
        });
    }

    // 封面异步解码：主线程只查 LRU/登记占位；后台线程读盘+降采样解码；Timer 单次轮询把结果贴回 ImageView。
    // 这样列表首屏与批量封面落盘不再在主线程同步解码整张原图（原逻辑每张 1242x2208 约 11MB RGBA）。
    std::shared_ptr<const uiui::Image> cachedImage(const std::string &path, int maxPixelDimension = 640) {
        if (path.empty() || coverDir.empty()) return nullptr;
        auto &decoder = mom::AsyncImageDecoder::shared();
        const std::string key = decoder.keyFor(path, maxPixelDimension);
        if (auto image = decoder.cached(key)) return image;
        requestCoverImage(path, maxPixelDimension);
        return nullptr;
    }

    void requestCoverImage(const std::string &path, int maxPixelDimension) {
        if (path.empty() || coverDir.empty()) return;
        const int dim = mom::AsyncImageDecoder::normalizeDimension(maxPixelDimension);
        auto &dims = coverRequestedDims[path];
        if (std::find(dims.begin(), dims.end(), dim) == dims.end()) dims.push_back(dim);
        mom::AsyncImageDecoder::shared().request(path, dim);
        scheduleCoverDrain();
    }

    void scheduleCoverDrain() {
        if (!owner || coverDrainTimer) return;
        Impl *self = this;
        std::weak_ptr<View> weakOwner = owner->weak_from_this();
        auto timer = uiui::Timer::create(0.016, false, [self, weakOwner](uiui::Timer &) {
            if (weakOwner.expired()) return;
            self->coverDrainTimer.reset();
            self->drainDecodedCovers();
        });
        auto dispatcher = uiui::EventDispatcher::eventDispatcherForView(*owner);
        if (!dispatcher) return;
        coverDrainTimer = timer;
        dispatcher->addTimer(timer);
    }

    void scheduleCoverLayoutRefresh() {
        if (!owner || coverLayoutRefreshPending) return;
        Impl *self = this;
        std::weak_ptr<View> weakOwner = owner->weak_from_this();
        auto timer = uiui::Timer::create(0.12, false, [self, weakOwner](uiui::Timer &) {
            if (weakOwner.expired()) return;
            self->coverLayoutCoalesceTimer.reset();
            self->coverLayoutRefreshPending = false;
            const bool detailStage = self->stage == "detail" || self->stage == "sourceDetail";
            const bool playerVisible = self->selectedId == "one" && self->onePlayerOpen;
            if (!detailStage || playerVisible) return;
            // 全部待布局封面解码完成且手指已离开屏幕后再整页重排，避免滚动中触发 5000+ 层全量重建掉帧。
            if (!self->pendingCoverLayoutPaths.empty()) return;
            if (self->scroll && (self->scroll->isDragging() || self->scroll->isDecelerating())) {
                self->scheduleCoverLayoutRefresh();
                return;
            }
            self->rebuildContent();
        });
        if (auto dispatcher = uiui::EventDispatcher::eventDispatcherForView(*owner)) {
            coverLayoutRefreshPending = true;
            coverLayoutCoalesceTimer = timer;
            dispatcher->addTimer(timer);
        }
    }

    void drainDecodedCovers() {
        auto completed = mom::AsyncImageDecoder::shared().drain(lastCoverSequence);
        bool layoutAffected = false;
        for (const auto &entry : completed) {
            const std::string path = mom::AsyncImageDecoder::pathFromKey(entry.key);
            const size_t split = entry.key.rfind('\n');
            int dim = 640;
            if (split != std::string::npos) {
                try { dim = std::stoi(entry.key.substr(split + 1)); } catch (...) { dim = 640; }
            }
            if (entry.succeeded && !entry.image) {
                // trimMemory 可能已释放完成记录和 LRU 中的像素；重新入队而不是把成功记录误判为解码失败。
                requestCoverImage(path, dim);
                continue;
            }
            if (!entry.image) {
                // 解码失败也要移除待布局项，否则 pending 永不收敛，详情页会一直停在占位布局。
                if (stage == "detail" || stage == "sourceDetail") pendingCoverLayoutPaths.erase(path);
                continue;
            }
            auto it = coverReceivers.find(path);
            if (it != coverReceivers.end()) {
                std::vector<CoverReceiver> remaining;
                remaining.reserve(it->second.size());
                for (auto &receiver : it->second) {
                    auto imageView = receiver.imageView.lock();
                    if (!imageView || receiver.maxDim != dim) {
                        if (!receiver.imageView.expired()) remaining.push_back(std::move(receiver));
                        continue;
                    }
                    imageView->setImage(entry.image);
                    imageView->setHidden(false);
                    if (auto placeholder = receiver.placeholder.lock()) placeholder->setHidden(true);
                }
                if (remaining.empty()) coverReceivers.erase(it);
                else it->second = std::move(remaining);
            }
            if ((stage == "detail" || stage == "sourceDetail") && pendingCoverLayoutPaths.erase(path) > 0) {
                layoutAffected = true;
            }
        }
        // 详情页/买瓜正文按封面真实比例排版：等全部待布局封面完成后再合并一次重建，且避让滚动惯性。
        const bool playerVisible = selectedId == "one" && onePlayerOpen;
        if (layoutAffected && pendingCoverLayoutPaths.empty() && owner && !playerVisible) {
            scheduleCoverLayoutRefresh();
        }
        if (mom::AsyncImageDecoder::shared().hasOutstanding()) scheduleCoverDrain();
    }

    std::shared_ptr<View> makeCoverView(
        const std::string &coverPath, uint32_t accent, double width, double height, IconName fallback,
        int maxPixelDimension = 640, double cornerRadius = 14.0
    ) {
        const auto holder = std::make_shared<View>();
        holder->setFrame({0.0, 0.0, width, height});
        holder->setBackgroundColor(hexColor(accent, 0.16f));
        holder->layer()->setCornerRadius(mom::layout::radius(cornerRadius));
        holder->layer()->setCornerCurve(ipr::CornerCurve::Continuous);
        holder->setClipsToBounds(true);
        holder->setUserInteractionEnabled(false);
        const int dim = mom::AsyncImageDecoder::normalizeDimension(maxPixelDimension);
        const auto image = cachedImage(coverPath, dim);
        auto imageView = std::make_shared<ImageView>(image);
        imageView->setFrame({0.0, 0.0, width, height});
        imageView->setContentGravity(ipr::ContentGravity::ResizeAspectFill);
        imageView->setClipsToBounds(true);
        imageView->setUserInteractionEnabled(false);
        imageView->setHidden(image == nullptr);
        holder->addSubview(imageView);
        std::shared_ptr<View> placeholder;
        if (!image) {
            const double side = std::min(width, height) * 0.36;
            auto icon = makeIconView(fallback, side, hexColor(accent, 0.9f));
            icon->setFrame({(width - side) / 2.0, (height - side) / 2.0, side, side});
            holder->addSubview(icon);
            placeholder = icon;
        }
        if (!coverPath.empty() && !image) {
            if (stage == "detail" || stage == "sourceDetail") pendingCoverLayoutPaths.insert(coverPath);
            auto &receivers = coverReceivers[coverPath];
            if (receivers.size() > 96) receivers.erase(receivers.begin(), receivers.begin() + 48);
            receivers.push_back({imageView, placeholder, dim});
        }
        return holder;
    }

    /** 第二十五轮：单张封面落盘后直推；第三十七轮改为后台解码，不再在主线程同步解码。 */
    void updateCoverImage(const std::string &path) {
        if (path.empty() || coverDir.empty() || !std::filesystem::exists(path)) return;
        auto &decoder = mom::AsyncImageDecoder::shared();
        decoder.clearFailedForPath(path);
        auto requested = coverRequestedDims.find(path);
        if (requested != coverRequestedDims.end() && !requested->second.empty()) {
            for (const int dim : requested->second) {
                decoder.request(path, dim);
                scheduleCoverDrain();
            }
        } else {
            decoder.request(path, 640);
            scheduleCoverDrain();
        }
        // 若内存命中则立即贴图；未命中时后台解码完成后由 drainDecodedCovers 贴图。
        const auto receivers = coverReceivers.find(path);
        if (receivers == coverReceivers.end()) return;
        for (const auto &receiver : receivers->second) {
            const std::string key = decoder.keyFor(path, receiver.maxDim);
            const auto image = decoder.cached(key);
            if (!image) continue;
            if (auto imageView = receiver.imageView.lock()) {
                imageView->setImage(image);
                imageView->setHidden(false);
            }
            if (auto placeholder = receiver.placeholder.lock()) placeholder->setHidden(true);
        }
    }

    std::shared_ptr<VisualEffectView> makePillButton(const std::string &title, IconName icon, double width, double height, std::function<void()> onTap, bool selected = false, bool overlay = false) {
        const double pillRadius = std::min(height / 2.0, mom::layout::radius(20.0));
        // 页面内联胶囊与卡片共享同一个 UiUi 背板捕获组；弹层内胶囊保持独立捕获避免采到未压暗的页面背板。
        auto button = overlay ? makeGlassCard(pillRadius, true) : makePageGlassCard(pillRadius, true);
        const uint32_t accent = selected ? 0x0A84FF : 0x6E7BC8;
        // 第六十二轮：按钮文字与图标恢复默认前景（Color::label 自适应深浅模式），仅选中态图标保留强调色。
        auto label = makeLabel(title, 13.0, selected ? FontWeight::Semibold : FontWeight::Medium,
                               Color::label(), 1);
        label->setFrame({34.0, (height - 18.0) / 2.0, std::max(10.0, width - 46.0), 18.0});
        button->contentView()->addSubview(label);
        auto iconView = makeIconView(icon, 15.0, selected ? mom::design::adaptiveAccent(accent) : Color::label());
        iconView->setFrame({12.0, (height - 15.0) / 2.0, 15.0, 15.0});
        button->contentView()->addSubview(iconView);
        if (onTap) attachTap(button, std::move(onTap));
        return button;
    }

    std::shared_ptr<VisualEffectView> makeBackButton() {
        auto button = makePageGlassCard(20.0, true);
        button->contentView()->addSubview(makeIconView(IconName::ChevronLeft, 17.0, Color::label()));
        button->contentView()->subviews().back()->setFrame({9.0, 9.0, 17.0, 17.0});
        attachTap(button, [this]() {
            if (emit) emit("back");
        });
        return button;
    }

    void addHeader(double &y, double width, const std::string &titleText, const std::string &subtitleText, bool showRefresh) {
        // 第六十一轮审查修复：width 为内容区可用宽度（已扣左右边距），所有坐标从内容局部 0 起：
        // 可用区右边界 rightEdge = margin + width；标题/副标题止于刷新按钮左侧，不再越界或重叠。
        const double margin = mom::layout::margin();
        const double usableRight = margin + width;
        const double navSide = mom::layout::controlHeight(36.0);
        const double navIcon = std::min(navSide - 14.0, mom::layout::visual(17.0));
        const auto back = makeBackButton();
        back->setFrame({margin, y, navSide, navSide});
        back->contentView()->subviews().back()->setFrame({(navSide - navIcon) / 2.0, (navSide - navIcon) / 2.0, navIcon, navIcon});
        content->addSubview(back);
        const double titleX = margin + navSide + 10.0;
        const double refreshReserve = showRefresh ? (navSide + 10.0) : 0.0;
        const double titleH = mom::design::scaledLineHeight(20.0);
        const double subH = mom::design::scaledLineHeight(11.0);
        const double stackH = titleH + subH;
        const double textY = y + std::max(0.0, (navSide - stackH) * 0.5);
        const double textWidth = std::max(80.0, usableRight - refreshReserve - titleX);
        auto title = makeLabel(titleText, 20.0, FontWeight::Bold, Color::label(), 1);
        title->setFrame({titleX, textY, textWidth, titleH});
        content->addSubview(title);
        auto sub = makeLabel(subtitleText, 11.0, FontWeight::Regular, Color::secondaryLabel(), 1);
        sub->setFrame({titleX, textY + titleH, textWidth, subH});
        content->addSubview(sub);
        if (showRefresh) {
            auto refresh = makePageGlassCard(20.0, true);
            const double refreshIcon = std::min(navSide - 18.0, mom::layout::visual(16.0));
            refresh->contentView()->addSubview(makeIconView(IconName::Sync, refreshIcon, Color::label()));
            refresh->contentView()->subviews().back()->setFrame({(navSide - refreshIcon) / 2.0, (navSide - refreshIcon) / 2.0, refreshIcon, refreshIcon});
            refresh->setFrame({usableRight - navSide, y, navSide, navSide});
            attachTap(refresh, [this]() { if (emit) emit("refresh"); });
            content->addSubview(refresh);
        }
        y += std::max(navSide, stackH) + 12.0;
    }

    void addInfoCard(double &y, double width, const std::string &text, uint32_t accent = 0x6E7BC8) {
        if (text.empty()) return;
        const double textW = width - 32.0;
        auto label = makeLabel(text, 13.0, FontWeight::Regular, Color::secondaryLabel(), 0);
        const double textH = std::min(measuredHeight(label, textW), 220.0);
        const double h = textH + 24.0;
        const auto card = makePageGlassCard(18.0, false);
        label->setFrame({16.0, 12.0, textW, textH});
        card->contentView()->addSubview(label);
        card->setFrame({mom::layout::margin(), y, width, h});
        content->addSubview(card);
        y += h + 12.0;
        (void)accent;
    }

    // 官方 UiUi 加载指示器：网络慢/过门等待时持续驱动帧，页面不会看起来卡死。
    void addLoadingCard(double &y, double width, const std::string &text) {
        if (text.empty()) return;
        const double textW = std::max(80.0, width - 62.0);
        auto label = makeLabel(text, 13.0, FontWeight::Regular, Color::secondaryLabel(), 0);
        const double textH = std::min(measuredHeight(label, textW), 180.0);
        const double h = std::max(52.0, textH + 24.0);
        const auto card = makePageGlassCard(18.0, false);
        auto spinner = std::make_shared<ActivityIndicatorView>(ActivityIndicatorViewStyle::Medium);
        spinner->setFrame({16.0, (h - 20.0) / 2.0, 20.0, 20.0});
        spinner->setColor(hexColor(0x0A84FF));
        spinner->startAnimating();
        card->contentView()->addSubview(spinner);
        label->setFrame({48.0, (h - textH) / 2.0, textW, textH});
        card->contentView()->addSubview(label);
        card->setFrame({mom::layout::margin(), y, width, h});
        content->addSubview(card);
        y += h + 12.0;
    }

    std::shared_ptr<VisualEffectView> buildGateCard(double width) {
        const double textWidth = width - 96.0;
        const auto statusLabel = makeLabel(gateStatus.empty() ? "点按可重新发起过门验证" : gateStatus, 12.0,
                                           FontWeight::Regular, Color::secondaryLabel(), 0);
        const double statusH = std::min(measuredHeight(statusLabel, textWidth), 54.0);
        const double cardH = 62.0 + statusH;
        gateCardHeight = cardH;
        const auto card = makePageGlassCard(kCardRadius, true);
        const uint32_t accent = gateAccent(gatePhase);
        const auto tile = std::make_shared<View>();
        tile->setBackgroundColor(hexColor(accent, 0.18f));
        tile->layer()->setCornerRadius(12.0);
        tile->layer()->setCornerCurve(ipr::CornerCurve::Continuous);
        tile->setFrame({14.0, 14.0, 36.0, 36.0});
        tile->setUserInteractionEnabled(false);
        tile->addSubview(makeIconView(IconName::Key, 19.0, mom::design::adaptiveAccent(accent)));
        tile->subviews().back()->setFrame({8.5, 8.5, 19.0, 19.0});
        card->contentView()->addSubview(tile);
        auto title = makeLabel("LTX 过门会话", 15.0, FontWeight::Semibold, Color::label(), 1);
        title->setFrame({62.0, 13.0, textWidth, 20.0});
        card->contentView()->addSubview(title);
        auto phase = makeLabel(gatePhaseTitle(gatePhase), 12.0, FontWeight::Medium, Color::label(), 1);
        phase->setFrame({62.0, 33.0, textWidth, 17.0});
        card->contentView()->addSubview(phase);
        statusLabel->setFrame({16.0, 58.0, textWidth + 28.0, statusH});
        card->contentView()->addSubview(statusLabel);
        attachTap(card, [this]() { if (emit) emit("gate"); });
        return card;
    }

    std::shared_ptr<View> makeModuleMark(const std::string &id, double side) {
        auto holder = std::make_shared<View>();
        holder->setFrame({0.0, 0.0, side, side});
        holder->setClipsToBounds(true);
        holder->setUserInteractionEnabled(false);
        const bool dark = owner && owner->traitCollection().userInterfaceStyle == uiui::UserInterfaceStyle::Dark;
        // 对齐 Swift ModuleIconSlot(opticalScale:)：把不同墨迹覆盖率的 512×512 透明画布光学拉平，不改变宽高比。
        double opticalScale = 1.0;
        std::string fileName;
        bool templateTint = false;
        if (id == "one") {
            fileName = "OneMark.png";
            templateTint = true;
            opticalScale = 1.12;
        } else if (id == "huangguo") {
            fileName = "HuangguoMark.png";
            templateTint = true;
            opticalScale = 0.82;
        } else if (id == "jav") {
            fileName = dark ? "JavMark.png" : "JavMarkLight.png";
            opticalScale = 1.02;
        } else if (id == "ltx" || id == "ltxSelect") {
            opticalScale = 0.95;
        } else if (id == "buygua") {
            fileName = dark ? "BuyGuaMark.png" : "BuyGuaMarkLight.png";
            opticalScale = 0.65;
        }
        const double scaledSide = side * opticalScale;
        const double inset = (side - scaledSide) / 2.0;
        if (!fileName.empty() && !markDir.empty()) {
            const std::string path = markDir + "/" + fileName;
            if (const auto image = loadMarkImage(path, templateTint, Color::label())) {
                auto imageView = std::make_shared<ImageView>(image);
                imageView->setFrame({inset, inset, scaledSide, scaledSide});
                imageView->setContentGravity(ipr::ContentGravity::ResizeAspect);
                if (templateTint) imageView->setTintColor(Color::label());
                imageView->setUserInteractionEnabled(false);
                holder->addSubview(imageView);
                if (id == "jav" || id == "buygua") themeMarkViews.emplace_back(id, imageView);
                return holder;
            }
        }
        const double baseGlyph = (id == "ltx" || id == "ltxSelect") ? 30.0 : 22.0;
        const double glyph = baseGlyph * opticalScale;
        auto icon = makeIconView(iconFromKey(id), glyph, Color::label());
        icon->setFrame({(side - glyph) / 2.0, (side - glyph) / 2.0, glyph, glyph});
        holder->addSubview(icon);
        return holder;
    }

    std::shared_ptr<VisualEffectView> buildModuleCard(const std::string &id, const std::string &titleText,
                                                       const std::string &subtitleText, bool selected, double width) {
        // Swift: HStack(spacing: 16) 内容 frame(minHeight: 64) + padding(16) → 卡片最小高度 96。
        const double cardH = 96.0;
        const auto card = makePageGlassCard(kCardRadius, true);
        card->setFrame({mom::layout::margin(), 0.0, width, cardH});
        const auto mark = makeModuleMark(id, 48.0);
        mark->setFrame({16.0, (cardH - 48.0) / 2.0, 48.0, 48.0});
        card->contentView()->addSubview(mark);
        const double textX = 80.0;
        const double textW = width - textX - 38.0;
        auto label = makeLabel(titleText, 17.0, FontWeight::Semibold, Color::label(), 1);
        label->setFrame({textX, 25.0, textW, 22.0});
        card->contentView()->addSubview(label);
        auto sub = makeLabel(subtitleText, 15.0, FontWeight::Regular, Color::secondaryLabel(), 1);
        sub->setFrame({textX, 51.0, textW, 20.0});
        card->contentView()->addSubview(sub);
        auto chevron = makeIconView(IconName::ChevronRight, 15.0, Color::tertiaryLabel());
        chevron->setFrame({width - 30.0, (cardH - 15.0) / 2.0, 15.0, 15.0});
        card->contentView()->addSubview(chevron);
        (void)selected;
        attachCardTap(card, [this, id]() { if (emit) emit("module|" + id); });
        return card;
    }

    std::shared_ptr<VisualEffectView> buildItemCard(const ItemEntry &item, int index, double width, uint32_t accent) {
        const double cardH = 108.0;
        const auto card = makePageGlassCard(20.0, true);
        card->setFrame({mom::layout::margin(), 0.0, width, cardH});
        const auto cover = makeCoverView(item.coverPath, accent, 64.0, 84.0, IconName::Video);
        cover->setFrame({12.0, 12.0, 64.0, 84.0});
        card->contentView()->addSubview(cover);
        const double textX = 88.0;
        const double textW = width - textX - 26.0 - (item.badge.empty() ? 0.0 : 12.0);
        auto title = makeLabel(item.title, 15.0, FontWeight::Semibold, Color::label(), 2);
        const double titleH = std::min(measuredHeight(title, textW), 40.0);
        title->setFrame({textX, 12.0, textW, titleH});
        card->contentView()->addSubview(title);
        double cursorY = 12.0 + titleH + 4.0;
        if (!item.subtitle.empty()) {
            auto sub = makeLabel(item.subtitle, 11.5, FontWeight::Regular, Color::secondaryLabel(), 1);
            sub->setFrame({textX, cursorY, textW, 16.0});
            card->contentView()->addSubview(sub);
            cursorY += 19.0;
        }
        if (!item.tags.empty() && cursorY < 84.0) {
            auto tags = makeLabel(item.tags, 11.0, FontWeight::Medium, Color::label(), 1);
            tags->setFrame({textX, std::min(cursorY, 84.0), textW, 15.0});
            card->contentView()->addSubview(tags);
        }
        if (!item.badge.empty()) {
            auto badge = makeLabel(item.badge, 10.0, FontWeight::Semibold, Color::label(), 1);
            const double badgeW = std::min(58.0, 14.0 + static_cast<double>(item.badge.size()) * 8.0);
            const auto pill = makePageBadgeView(11.0, false);
            pill->setFrame({width - badgeW - 12.0, 12.0, badgeW, 22.0});
            badge->setFrame({10.0, 3.5, badgeW - 14.0, 15.0});
            pill->addSubview(badge);
            card->contentView()->addSubview(pill);
        }
        attachCardTap(card, [this, index]() { if (emit) emit("card|" + std::to_string(index)); });
        return card;
    }

    // ── 通用筛选菜单（对齐 Swift 液态玻璃 Menu / Picker 弹层） ─────────────────────────────
    void closeFilterMenu() {
        filterMenuOpen = false;
        if (filterMenuPanel) { filterMenuPanel->removeFromSuperview(); filterMenuPanel.reset(); }
        hideOverlay(filterMenuOverlay);
    }

    void openFilterMenu(const std::string &title, std::vector<FilterMenuRow> rows) {
        filterMenuTitle = title;
        filterMenuRows = std::move(rows);
        filterMenuOpen = true;
        showOverlay(filterMenuOverlay);
        rebuildFilterMenu();
    }

    void rebuildFilterMenu() {
        if (!filterMenuOpen || !filterMenuOverlay) return;
        if (filterMenuPanel) { filterMenuPanel->removeFromSuperview(); filterMenuPanel.reset(); }
        showOverlay(filterMenuOverlay);
        filterMenuScroll.reset();
        filterMenuOverlay->setFrame({0.0, 0.0, lastWidth, lastHeight});
        if (filterMenuDim) filterMenuDim->setFrame({0.0, 0.0, lastWidth, lastHeight});
        const double menuW = std::min(lastWidth - 32.0, 264.0);
        const double rowH = 44.0;
        const double height = std::min(lastHeight - insets.top - 80.0, 34.0 + rowH * static_cast<double>(filterMenuRows.size()) + 8.0);
        const double x = std::max(16.0, lastWidth - 16.0 - menuW);
        double y = insets.top + 52.0;
        if (y + height > lastHeight - 24.0) y = std::max(insets.top + 12.0, lastHeight - height - 24.0);
        auto panel = makeGlassCard(18.0, true);
        filterMenuPanel = panel;
        panel->setFrame({x, y, menuW, height});
        auto title = makeLabel(filterMenuTitle.empty() ? "筛选" : filterMenuTitle, 12.0, FontWeight::Semibold, Color::secondaryLabel(), 1);
        title->setFrame({16.0, 9.0, menuW - 32.0, 18.0});
        panel->contentView()->addSubview(title);
        // 第二十一轮修正：线路/更多操作超过一屏时此前会被直接截断；改为菜单内 ScrollView，所有行都能滚动到。
        auto scrollView = std::make_shared<ScrollView>();
        filterMenuScroll = scrollView;
        scrollView->setBackgroundColor(Color::clear());
        scrollView->setContentInsetAdjustmentBehavior(uiui::ScrollViewContentInsetAdjustmentBehavior::Never);
        scrollView->setAlwaysBounceVertical(false);
        scrollView->setShowsVerticalScrollIndicator(false);
        scrollView->setFrame({0.0, 30.0, menuW, std::max(1.0, height - 32.0)});
        auto menuContent = std::make_shared<View>();
        menuContent->setBackgroundColor(Color());
        double cy = 0.0;
        for (int i = 0; i < static_cast<int>(filterMenuRows.size()); ++i) {
            const auto &spec = filterMenuRows[static_cast<size_t>(i)];
            auto row = std::make_shared<View>();
            row->setBackgroundColor(spec.selected ? Color::label().withAlphaComponent(0.08f) : Color());
            row->layer()->setCornerRadius(11.0);
            row->layer()->setCornerCurve(ipr::CornerCurve::Continuous);
            row->setFrame({8.0, cy, menuW - 16.0, rowH - 4.0});
            auto text = makeLabel(spec.label, 14.0, spec.selected ? FontWeight::Semibold : FontWeight::Regular, Color::label(), 1);
            text->setFrame({12.0, 9.0, menuW - 62.0, 20.0});
            row->addSubview(text);
            if (spec.selected) {
                auto check = makeIconView(IconName::Checkmark, 15.0, Color::systemBlue());
                check->setFrame({menuW - 44.0, 10.5, 15.0, 15.0});
                row->addSubview(check);
            }
            const std::string action = spec.action;
            attachTap(row, [this, action]() {
                deferOnOwner(*owner, [this, action]() {
                    closeFilterMenu();
                    if (emit) emit(action);
                });
            });
            menuContent->addSubview(row);
            cy += rowH;
        }
        menuContent->setFrame({0.0, 0.0, menuW, std::max(1.0, cy + 8.0)});
        scrollView->addSubview(menuContent);
        scrollView->setContentSize({menuW, std::max(1.0, cy + 8.0)});
        panel->contentView()->addSubview(scrollView);
        filterMenuOverlay->addSubview(panel);
    }

    std::string categoryLabel(const std::string &id) const {
        for (const auto &category : categories) if (category.id == id) return category.label;
        return id.empty() ? "全部" : id;
    }

    std::vector<FilterMenuRow> categoryMenuRows() const {
        std::vector<FilterMenuRow> rows;
        for (int i = 0; i < static_cast<int>(categories.size()); ++i) {
            const auto &category = categories[static_cast<size_t>(i)];
            // 黄果排行分类由「排行」菜单专管，不再污染普通「分类」菜单。
            if (selectedId == "huangguo" && category.id.rfind("rank_", 0) == 0) continue;
            rows.push_back({category.label,
                            "category|" + std::to_string(i),
                            category.id == selectedCategoryId});
        }
        return rows;
    }

    void addDiscoverSearchBar(double &y, double usable, const std::string &placeholder, double width = -1.0) {
        const double barW = width > 0.0 ? width : usable;
        auto searchBar = makeSearchBar(
            barW, placeholder,
            [this]() { if (emit) emit("searchBegin"); },
            [this]() { if (emit) emit("searchClear"); },
            query
        );
        searchBar->setFrame({mom::layout::margin(), y, barW, 44.0});
        rememberSearchBarView(searchBar);
        content->addSubview(searchBar);
        y += 44.0 + 10.0;
    }

    void addDiscoverModuleNotices(double &y, double usable) {
        if (!notice.empty()) addInfoCard(y, usable, notice);
        if (!moduleGateHost.empty() && gatePhase != "ready") {
            const auto card = buildGateCard(usable);
            card->setFrame({mom::layout::margin(), y, usable, gateCardHeight});
            content->addSubview(card);
            y += gateCardHeight + 12.0;
        }
        if (!totalLabel.empty()) {
            auto summary = makeLabel(totalLabel, 11.5, FontWeight::Medium, Color::secondaryLabel(), 1);
            summary->setFrame({mom::layout::margin() + 4.0, y, usable - 8.0, 16.0});
            content->addSubview(summary);
            y += 22.0;
        }
    }

    void addDiscoverLoadState(double &y, double usable, const std::string &loadingText) {
        if (loading && items.empty()) addLoadingCard(y, usable, loadingText);
        if (!error.empty()) {
            addInfoCard(y, usable, error);
            const auto retry = makePillButton("重试", IconName::Sync, 120.0, 40.0, [this]() { if (emit) emit("retry"); });
            retry->setFrame({mom::layout::margin(), y, 120.0, 40.0});
            content->addSubview(retry);
            y += 40.0 + 12.0;
        }
    }

    void addDiscoverPager(double &y, double usable, const std::string &endText) {
        if (hasMore) {
            const auto more = makePillButton(loadingMore ? "加载中…" : "加载更多", IconName::ArrowDownCircle, 160.0, 42.0,
                                             [this]() { if (emit) emit("more"); });
            const double buttonW = std::min(usable, 180.0);
            more->setFrame({mom::layout::margin() + (usable - buttonW) / 2.0, y, buttonW, 42.0});
            content->addSubview(more);
            y += 42.0 + 12.0;
        } else if (!items.empty() && !loadingMore) {
            auto end = makeLabel(endText, 11.5, FontWeight::Regular, Color::tertiaryLabel(), 1);
            end->setFrame({mom::layout::margin(), y, usable, 18.0});
            content->addSubview(end);
            y += 18.0 + 10.0;
        }
    }

    // ── ONE 视频时间线（对齐 OneViews：LazyVGrid adaptive 300–420pt + 封面始终 16:9） ────────────
    double oneCardHeightFor(const ItemEntry &item, double cardW) const {
        const double pad = 10.0;
        const double coverW = std::max(80.0, cardW - pad * 2.0);
        const double coverH = coverW * 9.0 / 16.0;
        const double subH = item.subtitle.empty() ? 0.0 : 18.0;
        const double tagH = item.tags.empty() ? 0.0 : 18.0;
        return pad + coverH + 10.0 + 44.0 + 4.0 + subH + tagH + pad;
    }

    std::shared_ptr<VisualEffectView> buildOneVideoCard(const ItemEntry &item, int index, double cardW, uint32_t accent) {
        const double pad = 10.0;
        const double coverW = std::max(80.0, cardW - pad * 2.0);
        const double coverH = coverW * 9.0 / 16.0;
        const double titleH = 44.0;
        const double subH = item.subtitle.empty() ? 0.0 : 18.0;
        const double tagH = item.tags.empty() ? 0.0 : 18.0;
        const double cardH = pad + coverH + 10.0 + titleH + 4.0 + subH + tagH + pad;
        itemCardHeight = cardH;
        const auto card = makePageGlassCard(22.0, true);
        card->setFrame({0.0, 0.0, cardW, cardH});
        const auto cover = makeCoverView(item.coverPath, accent, coverW, coverH, IconName::Video);
        cover->setFrame({pad, pad, coverW, coverH});
        card->contentView()->addSubview(cover);
        if (!item.badge.empty()) {
            const double badgeW = std::min(74.0, 16.0 + static_cast<double>(item.badge.size()) * 8.0);
            const auto pill = makePageBadgeView(11.0, false);
            pill->setFrame({pad + coverW - badgeW - 8.0, pad + 8.0, badgeW, 22.0});
            auto badge = makeLabel(item.badge, 10.5, FontWeight::Semibold, Color::label(), 1);
            badge->setFrame({9.0, 3.5, badgeW - 12.0, 15.0});
            pill->addSubview(badge);
            card->contentView()->addSubview(pill);
        }
        double cy = pad + coverH + 10.0;
        auto title = makeLabel(item.title, 17.0, FontWeight::Semibold, Color::label(), 2);
        title->setFrame({pad, cy, coverW, titleH});
        card->contentView()->addSubview(title);
        cy += titleH + 4.0;
        if (!item.subtitle.empty()) {
            auto sub = makeLabel(item.subtitle, 12.0, FontWeight::Regular, Color::secondaryLabel(), 1);
            sub->setFrame({pad, cy, coverW, 17.0});
            card->contentView()->addSubview(sub);
            cy += subH;
        }
        if (!item.tags.empty()) {
            auto tags = makeLabel(item.tags, 11.5, FontWeight::Medium, Color::label(), 1);
            tags->setFrame({pad, cy, coverW, 17.0});
            card->contentView()->addSubview(tags);
        }
        attachCardTap(card, [this, index]() { if (emit) emit("card|" + std::to_string(index)); });
        return card;
    }

    // ── ONE 账号 / 登录 / 起播速度弹层（对齐 OneViews 的 OneAccountSheetHost + OneLoginSheet + OnePlaybackSettings） ──
    std::vector<FilterMenuRow> oneCategoryMenuRows() const {
        std::vector<FilterMenuRow> rows;
        rows.push_back({"全部分类 · " + std::to_string(oneContentCount), "oneTag|all", oneTag.empty()});
        for (const auto &tag : oneTags) {
            rows.push_back({tag.label + " · " + std::to_string(tag.count), "oneTag|" + tag.label, tag.label == oneTag});
        }
        return rows;
    }

    void closeOnePanel() {
        onePanelOpen = false;
        if (onePanelPanel) { onePanelPanel->removeFromSuperview(); onePanelPanel.reset(); }
        hideOverlay(onePanelOverlay);
    }

    void emitOnePanelAction(const std::string &action) {
        deferOnOwner(*owner, [this, action]() {
            if (emit) emit(action);
        });
    }

    std::shared_ptr<View> makeOneToggle(bool on, uint32_t accent) const {
        auto track = std::make_shared<View>();
        track->setFrame({0.0, 0.0, 46.0, 28.0});
        track->setBackgroundColor(on ? mom::design::adaptiveAccent(accent) : Color(0.5f, 0.5f, 0.5f, 0.28f));
        track->layer()->setCornerRadius(14.0);
        track->setClipsToBounds(true);
        auto knob = std::make_shared<View>();
        knob->setBackgroundColor(Color::white());
        knob->setFrame({on ? 20.0 : 2.0, 2.0, 24.0, 24.0});
        knob->layer()->setCornerRadius(12.0);
        track->addSubview(knob);
        return track;
    }

    void requestCloseOneSheet() {
        const bool javSheet = oneSheetMode == "javSources";
        if (javSheet) javSourcePanelOpen = false;
        closeOneSheet();
        if (javSheet && emit) emit("javSourceClose");
    }

    void closeOneSheet() {
        oneSheetMode.clear();
        if (oneSheetPanel && oneSheetPresented && oneSheetDrag && !oneSheetClosing) {
            oneSheetClosing = true;
            oneSheetPresented = false;
            // 第七十七轮修订：遮罩由 SpringSheetDrag 进度回传随面板下滑连续淡出。
            oneSheetDrag->dismissAnimated(0.0);
            return;
        }
        if (oneSheetPanel) { oneSheetPanel->removeFromSuperview(); oneSheetPanel.reset(); }
        hideOverlay(oneSheetOverlay);
        oneSheetPresented = false;
        oneSheetClosing = false;
        oneSheetDrag.reset();
    }

    /** 评论行：头像 + 作者/日期/回复 + 两行截断正文与「展开全文/收起」+ 3 图 + 点赞；返回本行结束 y。 */
    double buildOneCommentRow(View &parent, const OneCommentEntry &comment, double x, double y,
                              double width, const std::function<void()> &afterToggle) {
        const uint32_t accent = 0x7C5CFF;
        auto avatar = makeCoverView(comment.avatarPath, accent, 36.0, 36.0, IconName::Person);
        avatar->layer()->setCornerRadius(18.0);
        avatar->setFrame({x, y, 36.0, 36.0});
        parent.addSubview(avatar);
        const double contentX = x + 46.0;
        const double contentW = std::max(100.0, width - 46.0);
        double cy = y;
        std::string metaText = comment.author;
        if (metaText.empty()) metaText = "匿名用户";
        if (!comment.day.empty()) metaText += " · " + comment.day;
        if (!comment.replies.empty() && comment.replies != "0") metaText += " · " + comment.replies + " 回复";
        auto meta = makeLabel(metaText, 12.0, FontWeight::Semibold, Color::label(), 1);
        meta->setFrame({contentX, cy, contentW, 18.0});
        parent.addSubview(meta);
        cy += 22.0;
        if (!comment.text.empty()) {
            const bool expanded = oneExpandedCommentIds.count(comment.id) > 0;
            auto fullProbe = makeLabel(comment.text, 13.0, FontWeight::Regular, Color::secondaryLabel(), 0);
            const double fullH = measuredHeight(fullProbe, contentW);
            auto twoProbe = makeLabel(comment.text, 13.0, FontWeight::Regular, Color::secondaryLabel(), 2);
            const double twoH = measuredHeight(twoProbe, contentW);
            const bool canExpand = fullH > twoH + 1.0;
            auto textLabel = makeLabel(comment.text, 13.0, FontWeight::Regular, Color::secondaryLabel(),
                                       expanded ? 0 : 2);
            const double textH = expanded ? fullH : std::min(fullH, twoH);
            textLabel->setFrame({contentX, cy, contentW, textH});
            parent.addSubview(textLabel);
            cy += textH + 4.0;
            if (canExpand) {
                auto toggle = makeLabel(expanded ? "收起" : "展开全文", 11.5, FontWeight::Semibold, Color::label(), 1);
                toggle->setFrame({contentX, cy, 72.0, 18.0});
                toggle->setUserInteractionEnabled(true);
                const std::string cid = comment.id;
                attachTap(toggle, [this, cid, afterToggle]() {
                    deferOnOwner(*owner, [this, cid, afterToggle]() {
                        if (oneExpandedCommentIds.count(cid) > 0) oneExpandedCommentIds.erase(cid);
                        else oneExpandedCommentIds.insert(cid);
                        if (afterToggle) afterToggle();
                    });
                });
                parent.addSubview(toggle);
                cy += 22.0;
            }
        }
        if (!comment.images.empty()) {
            const int imageCount = std::min(3, static_cast<int>(comment.images.size()));
            const double side = std::min(92.0, (contentW - 12.0) / 3.0);
            for (int j = 0; j < imageCount; ++j) {
                auto image = makeCoverView(comment.images[static_cast<size_t>(j)], accent, side, side, IconName::Photo);
                image->setFrame({contentX + j * (side + 6.0), cy, side, side});
                parent.addSubview(image);
            }
            cy += side + 6.0;
        }
        if (!comment.likes.empty() && comment.likes != "0") {
            auto likes = makeLabel("♥ " + comment.likes, 10.5, FontWeight::Regular, Color::tertiaryLabel(), 1);
            likes->setFrame({contentX, cy, contentW, 15.0});
            parent.addSubview(likes);
            cy += 18.0;
        }
        cy += 4.0;
        auto separator = std::make_shared<View>();
        separator->setBackgroundColor(Color::label().withAlphaComponent(0.10f));
        separator->setFrame({x, cy, width, 1.0});
        separator->setUserInteractionEnabled(false);
        parent.addSubview(separator);
        return cy + 10.0;
    }

    /** 复用一个玻璃底部弹层承载合集 / 剧集 / 评论（对齐 Swift OneCollectionSheet / OneSeriesSheet / OneCommentsSheet）。 */
    void rebuildOneSheet() {
        if (!oneSheetOverlay) return;
        const bool hgTopicsSheet = oneSheetMode == "huangguoTopics" && stage == "module" && selectedId == "huangguo";
        const bool oneCalendarSheet = oneSheetMode == "oneCalendar" && stage == "module" && selectedId == "one";
        const bool javSourceSheet = oneSheetMode == "javSources" && stage == "detail" && selectedId == "jav" && javSourcePanelOpen;
        const bool shouldShow = javSourceSheet || !(oneSheetMode.empty() || (!hgTopicsSheet && !oneCalendarSheet &&
            (stage != "detail" || selectedId != "one" || !oneDetail.present)));
        if (!shouldShow) {
            if (oneSheetPanel && oneSheetPresented && oneSheetDrag && !oneSheetClosing) {
                // 第七十七轮：关闭走下滑弹簧，动画完成后再拆面板，不再瞬间 setHidden。
                oneSheetClosing = true;
                oneSheetPresented = false;
                oneSheetDrag->dismissAnimated(0.0);
                return;
            }
            if (!oneSheetClosing) {
                if (oneSheetPanel) { oneSheetPanel->removeFromSuperview(); oneSheetPanel.reset(); }
                hideOverlay(oneSheetOverlay);
                oneSheetPresented = false;
                oneSheetDrag.reset();
            }
            return;
        }
        const bool animatePresentation = !oneSheetPresented && !oneSheetClosing;
        oneSheetClosing = false;
        if (oneSheetPanel) { oneSheetPanel->removeFromSuperview(); oneSheetPanel.reset(); }
        const double fullW = lastWidth > 1.0 ? lastWidth : 390.0;
        const double fullH = lastHeight > 1.0 ? lastHeight : 800.0;
        showOverlay(oneSheetOverlay);
        oneSheetOverlay->setFrame({0.0, 0.0, fullW, fullH});
        if (oneSheetDim) {
            oneSheetDim->setFrame({0.0, 0.0, fullW, fullH});
            oneSheetDim->setAlpha(animatePresentation ? 0.0f : 1.0f);
        }

        const uint32_t accent = 0x7C5CFF;
        const double maxH = std::max(300.0, fullH - insets.top - 24.0);
        const double panelH = std::min(std::max(fullH * (javSourceSheet ? 0.82 : 0.72), 380.0), maxH - 10.0);
        const auto geometry = momui::adaptiveSheetGeometry(
            fullW, fullH, insets.top, insets.bottom, insets.left, insets.right, 420.0, panelH);
        const ipr::Rect oneResting = geometry.frame;
        const double panelW = oneResting.size.width;
        const double panelH2 = oneResting.size.height;
        auto panel = makeGlassCard(geometry.cornerRadius, true);
        panel->setCornerRadius(geometry.cornerRadius, true, geometry.cornerMask);
        oneSheetPanel = panel;
        const ipr::Rect initialFrame{oneResting.origin.x, fullH + 6.0, panelW, panelH2};
        panel->setFrame(animatePresentation ? initialFrame : oneResting);
        auto panelContent = panel->contentView();

        // 第七十轮：统一走 momui::SpringSheetDrag，UiUi SpringState 负责跟手/回弹/下滑关闭。
        momui::SpringSheetDrag::Options sheetOptions;
        sheetOptions.topHeight = 44.0;
        sheetOptions.showGrabber = true;
        sheetOptions.dismissDistance = 110.0;
        sheetOptions.dismissVelocity = 620.0;
        sheetOptions.onDismissProgress = [this](double progress) {
            if (oneSheetDim) {
                oneSheetDim->setAlpha(static_cast<float>(std::max(0.0, 1.0 - std::clamp(progress, 0.0, 1.0))));
            }
        };
        const bool attachedJavSourceSheet = javSourceSheet;
        oneSheetDrag = momui::SpringSheetDrag::attach(
            owner->shared_from_this(),
            panel,
            [oneResting]() { return oneResting; },
            [this, attachedJavSourceSheet]() {
                // 手动下滑与按钮关闭都在面板完全滑出后清理；不再二次调用 closeOneSheet 触发重复下滑。
                if (owner) deferOnOwner(*owner, [this, attachedJavSourceSheet]() {
                    if (oneSheetPanel) { oneSheetPanel->removeFromSuperview(); oneSheetPanel.reset(); }
                    hideOverlay(oneSheetOverlay);
                    oneSheetClosing = false;
                    oneSheetPresented = false;
                    oneSheetDrag.reset();
                    if (attachedJavSourceSheet) {
                        javSourcePanelOpen = false;
                        if (oneSheetMode == "javSources") oneSheetMode.clear();
                        if (emit) emit("javSourceClose");
                    }
                });
            },
            {},
            sheetOptions
        );

        std::string titleText = "合集";
        if (oneSheetMode == "javSources") titleText = "播放线路";
        else if (oneSheetMode == "oneCalendar") titleText = "日历";
        else if (oneSheetMode == "huangguoTopics") titleText = "专题 · " + std::to_string(huangguoTopics.size());
        else if (oneSheetMode == "series") titleText = "剧集";
        else if (oneSheetMode == "comments") {
            titleText = "评论 " + (oneDetail.replies.empty() ? std::to_string(oneComments.size()) : oneDetail.replies);
        }
        auto title = makeLabel(titleText, 18.0, FontWeight::Bold, Color::label(), 1);
        title->setFrame({20.0, 16.0, panelW - 100.0, 24.0});
        panelContent->addSubview(title);
        auto doneButton = makeGlassCard(15.0, true);
        doneButton->setFrame({panelW - 70.0, 12.0, 56.0, 32.0});
        auto doneLabel = makeLabel("完成", 12.5, FontWeight::Semibold, Color::label(), 1);
        doneLabel->setFrame({0.0, 7.0, 56.0, 18.0});
        doneLabel->setTextAlignment(uiui::TextAlignment::Center);
        doneButton->contentView()->addSubview(doneLabel);
        attachTap(doneButton, [this]() {
            deferOnOwner(*owner, [this]() { requestCloseOneSheet(); });
        });
        panelContent->addSubview(doneButton);

        const double scrollX = 10.0;
        const double scrollY = 54.0;
        const double scrollW = panelW - 20.0;
        const double scrollH = std::max(120.0, panelH2 - scrollY - 10.0);
        auto sheetScroll = std::make_shared<ScrollView>();
        sheetScroll->setFrame({scrollX, scrollY, scrollW, scrollH});
        sheetScroll->setBackgroundColor(Color::clear());
        sheetScroll->setContentInsetAdjustmentBehavior(uiui::ScrollViewContentInsetAdjustmentBehavior::Never);
        sheetScroll->setAlwaysBounceVertical(true);
        sheetScroll->setShowsVerticalScrollIndicator(true);
        auto sheetContent = std::make_shared<View>();
        sheetContent->setBackgroundColor(Color::clear());
        sheetScroll->addSubview(sheetContent);
        double sy = 8.0;
        const double rowX = 10.0;
        const double rowW = std::max(120.0, scrollW - 20.0);

        if (oneSheetMode == "oneCalendar") {
            // Swift OneCalendarSheet 等价：全部日期 + 月份网格 + 当前月按日网格；选中后关闭并切归档。
            auto sectionTitle = [this, &sheetContent, rowX, rowW, &sy](const std::string &text) {
                auto label = makeLabel(text, 12.5, FontWeight::Semibold, Color::secondaryLabel(), 1);
                label->setFrame({rowX + 4.0, sy, rowW - 8.0, 18.0});
                sheetContent->addSubview(label);
                sy += 24.0;
            };
            const auto allButton = makePillButton("全部日期 · 不限月份", IconName::Timer, rowW, 40.0, [this]() {
                deferOnOwner(*owner, [this]() {
                    closeOneSheet();
                    if (emit) emit("oneDate|all");
                });
            }, oneMonth.empty(), true);
            allButton->setFrame({rowX, sy, rowW, 40.0});
            sheetContent->addSubview(allButton);
            sy += 40.0 + 12.0;
            sectionTitle("按月份");
            const double mgap = 8.0;
            const double mW = (rowW - mgap) / 2.0;
            for (int i = 0; i < static_cast<int>(oneMonthOptions.size()); ++i) {
                const auto &option = oneMonthOptions[static_cast<size_t>(i)];
                const auto monthButton = makePillButton(option.second, IconName::Timer, mW, 38.0, [this, key = option.first]() {
                    deferOnOwner(*owner, [this, key]() {
                        closeOneSheet();
                        if (emit) emit("oneMonth|" + key);
                    });
                }, option.first == oneMonth, true);
                const int col = i % 2;
                const int row = i / 2;
                monthButton->setFrame({rowX + static_cast<double>(col) * (mW + mgap), sy + static_cast<double>(row) * 44.0, mW, 38.0});
                sheetContent->addSubview(monthButton);
            }
            const int monthRows = (static_cast<int>(oneMonthOptions.size()) + 1) / 2;
            sy += static_cast<double>(monthRows) * 44.0 + 10.0;
            sectionTitle(oneMonth.empty() ? "按日（先选择月份）" : "按日 · " + oneMonth);
            if (oneMonthDays.empty()) {
                auto emptyLabel = makeLabel("选择月份后可筛选具体日期", 12.0, FontWeight::Regular, Color::tertiaryLabel(), 1);
                emptyLabel->setFrame({rowX + 4.0, sy, rowW - 8.0, 18.0});
                sheetContent->addSubview(emptyLabel);
                sy += 28.0;
            } else {
                const double dgap = 6.0;
                const double dW = (rowW - dgap * 3.0) / 4.0;
                const auto monthAll = makePillButton("整月", IconName::Timer, dW * 4.0 + dgap * 3.0, 38.0, [this]() {
                    deferOnOwner(*owner, [this]() {
                        closeOneSheet();
                        if (emit) emit("oneDay|all");
                    });
                }, oneDay.empty(), true);
                monthAll->setFrame({rowX, sy, dW * 4.0 + dgap * 3.0, 38.0});
                sheetContent->addSubview(monthAll);
                sy += 44.0;
                for (int i = 0; i < static_cast<int>(oneMonthDays.size()); ++i) {
                    const auto &option = oneMonthDays[static_cast<size_t>(i)];
                    const std::string dayText = option.first.size() >= 2 ? option.first.substr(option.first.size() - 2) : option.first;
                    const bool selected = option.first == oneDay;
                    const auto dayButton = makeGlassCard(14.0, selected);
                    auto dayLabel = makeLabel(dayText, 13.0, selected ? FontWeight::Semibold : FontWeight::Regular,
                                              Color::label(), 1);
                    dayLabel->setTextAlignment(uiui::TextAlignment::Center);
                    dayLabel->setFrame({0.0, (38.0 - 18.0) / 2.0, dW, 18.0});
                    dayButton->contentView()->addSubview(dayLabel);
                    attachTap(dayButton, [this, key = option.first]() {
                        deferOnOwner(*owner, [this, key]() {
                            closeOneSheet();
                            if (emit) emit("oneDay|" + key);
                        });
                    });
                    const int col = i % 4;
                    const int row = i / 4;
                    dayButton->setFrame({rowX + static_cast<double>(col) * (dW + dgap), sy + static_cast<double>(row) * 44.0, dW, 38.0});
                    sheetContent->addSubview(dayButton);
                }
                const int dayRows = (static_cast<int>(oneMonthDays.size()) + 3) / 4;
                sy += static_cast<double>(dayRows) * 44.0 + 6.0;
            }
        } else if (oneSheetMode == "huangguoTopics") {
            if (huangguoTopicsLoading && huangguoTopics.empty()) {
                auto info = makeLabel("正在加载专题…", 13.0, FontWeight::Regular, Color::secondaryLabel(), 1);
                info->setFrame({12.0, sy, rowW - 24.0, 20.0});
                sheetContent->addSubview(info);
                sy += 28.0;
            } else if (!huangguoTopicsError.empty() && huangguoTopics.empty()) {
                auto info = makeLabel(huangguoTopicsError, 13.0, FontWeight::Regular, Color::secondaryLabel(), 2);
                info->setFrame({12.0, sy, rowW - 24.0, 40.0});
                sheetContent->addSubview(info);
                sy += 48.0;
            } else if (huangguoTopics.empty()) {
                auto info = makeLabel("暂无专题", 13.0, FontWeight::Regular, Color::secondaryLabel(), 1);
                info->setFrame({12.0, sy, rowW - 24.0, 20.0});
                sheetContent->addSubview(info);
                sy += 28.0;
            }
            for (int i = 0; i < static_cast<int>(huangguoTopics.size()); ++i) {
                const auto &topic = huangguoTopics[static_cast<size_t>(i)];
                const auto row = std::make_shared<View>();
                row->setBackgroundColor(Color::label().withAlphaComponent(0.06f));
                row->layer()->setCornerRadius(16.0);
                row->layer()->setCornerCurve(ipr::CornerCurve::Continuous);
                row->setClipsToBounds(true);
                const double rowH = 96.0;
                row->setFrame({rowX, sy, rowW, rowH});
                auto cover = makeCoverView(topic.coverPath, 0xC13CFF, 76.0, 76.0, IconName::Theater);
                cover->setFrame({10.0, 10.0, 76.0, 76.0});
                row->addSubview(cover);
                const double tx = 98.0;
                const double tw = std::max(80.0, rowW - tx - 32.0);
                auto t = makeLabel(topic.title, 14.0, FontWeight::Semibold, Color::label(), 1);
                t->setFrame({tx, 9.0, tw, 20.0});
                row->addSubview(t);
                auto intro = makeLabel(topic.intro.empty() ? " " : topic.intro, 11.5, FontWeight::Regular, Color::secondaryLabel(), 2);
                intro->setFrame({tx, 31.0, tw, 34.0});
                row->addSubview(intro);
                auto count = makeLabel(topic.count, 11.5, FontWeight::Semibold, Color::label(), 1);
                count->setFrame({tx, 69.0, tw, 17.0});
                row->addSubview(count);
                auto chevron = makeIconView(IconName::ChevronRight, 12.0, Color::tertiaryLabel());
                chevron->setFrame({rowW - 22.0, 42.0, 12.0, 12.0});
                row->addSubview(chevron);
                const int topicIndex = i;
                attachTap(row, [this, topicIndex]() {
                    deferOnOwner(*owner, [this, topicIndex]() {
                        closeOneSheet();
                        if (emit) emit("huangguoTopic|" + std::to_string(topicIndex));
                    });
                });
                sheetContent->addSubview(row);
                sy += rowH + 8.0;
            }
            sy += 6.0;
        } else if (oneSheetMode == "javSources") {
            if (javSources.empty()) {
                auto info = makeLabel(javAutoDetecting ? "正在探测四源可用性…" : "暂无可显示的播放线路",
                                      13.0, FontWeight::Regular, Color::secondaryLabel(), 2);
                info->setFrame({rowX + 8.0, sy + 16.0, rowW - 16.0, 42.0});
                sheetContent->addSubview(info);
                sy += 72.0;
            }
            for (const auto &source : javSources) {
                const double rowH = source.available ? 124.0 : 104.0;
                const auto row = std::make_shared<View>();
                row->setBackgroundColor(Color::label().withAlphaComponent(source.selected ? 0.11f : 0.055f));
                row->layer()->setCornerRadius(16.0);
                row->layer()->setCornerCurve(ipr::CornerCurve::Continuous);
                row->setFrame({rowX, sy, rowW, rowH});
                auto title = makeLabel(source.title, 15.0, FontWeight::Semibold, Color::label(), 1);
                title->setFrame({14.0, 10.0, rowW - 54.0, 20.0});
                row->addSubview(title);
                auto detailLabel = makeLabel(source.detail, 11.5, FontWeight::Regular, Color::secondaryLabel(), 2);
                detailLabel->setFrame({14.0, 33.0, rowW - 28.0, 30.0});
                row->addSubview(detailLabel);
                const Color stateColor = source.available ? Color::systemGreen() :
                    (source.loading ? Color::systemOrange() : Color::systemRed());
                auto stateLabel = makeLabel(source.message, 12.0, FontWeight::Medium, stateColor, 2);
                stateLabel->setFrame({14.0, 66.0, rowW - 28.0, 32.0});
                row->addSubview(stateLabel);
                if (source.available) {
                    const std::string qualities = source.qualities.empty() ?
                        (source.probingQuality ? "探测中…" : "未知") : source.qualities;
                    auto quality = makeLabel("清晰度 · " + qualities, 12.5, FontWeight::Semibold, Color::label(), 1);
                    quality->setFrame({14.0, 101.0, rowW - 28.0, 18.0});
                    row->addSubview(quality);
                }
                if (source.selected) {
                    auto check = makeIconView(IconName::Checkmark, 16.0, Color::systemBlue());
                    check->setFrame({rowW - 32.0, 12.0, 16.0, 16.0});
                    row->addSubview(check);
                }
                if (source.available) {
                    const std::string sourceId = source.id;
                    attachTap(row, [this, sourceId]() {
                        deferOnOwner(*owner, [this, sourceId]() {
                            requestCloseOneSheet();
                            if (emit) emit("javSource|" + sourceId);
                        });
                    });
                } else {
                    row->setAlpha(0.72f);
                }
                sheetContent->addSubview(row);
                sy += rowH + 10.0;
            }
            sy += 6.0;
        } else if (oneSheetMode == "collection") {
            auto addCollectionRow = [this, &sheetContent, rowX, rowW, &sy](const std::string &id,
                    const std::string &rowTitle, const std::string &coverPath, const std::string &summary,
                    const std::string &author, int collectionIndex) {
                const auto row = std::make_shared<View>();
                row->setBackgroundColor(Color::label().withAlphaComponent(0.06f));
                row->layer()->setCornerRadius(14.0);
                row->layer()->setCornerCurve(ipr::CornerCurve::Continuous);
                row->setClipsToBounds(true);
                row->setFrame({rowX, sy, rowW, 79.0});
                auto cover = makeCoverView(coverPath, 0x7C5CFF, 112.0, 63.0, IconName::Photo);
                cover->setFrame({8.0, 8.0, 112.0, 63.0});
                row->addSubview(cover);
                auto t = makeLabel(rowTitle, 13.0, FontWeight::Semibold, Color::label(), 2);
                t->setFrame({128.0, 9.0, std::max(60.0, rowW - 128.0 - 24.0), 36.0});
                row->addSubview(t);
                const std::string subText = author.empty() ? summary : author;
                auto sub = makeLabel(subText, 11.0, FontWeight::Regular, Color::secondaryLabel(), 1);
                sub->setFrame({128.0, 47.0, std::max(60.0, rowW - 128.0 - 24.0), 16.0});
                row->addSubview(sub);
                auto chevron = makeIconView(IconName::ChevronRight, 12.0, Color::tertiaryLabel());
                chevron->setFrame({rowW - 18.0, 10.0, 12.0, 12.0});
                row->addSubview(chevron);
                const std::string itemId = id;
                attachTap(row, [this, collectionIndex, itemId]() {
                    deferOnOwner(*owner, [this, collectionIndex, itemId]() {
                        const bool same = oneDetail.id == itemId;
                        closeOneSheet();
                        if (collectionIndex >= 0 && !same && emit) {
                            emit("oneDetailCollection|" + std::to_string(collectionIndex));
                        }
                    });
                });
                sheetContent->addSubview(row);
                sy += 79.0 + 8.0;
            };
            addCollectionRow(oneDetail.id, oneDetail.title, oneDetail.coverPath, oneDetail.desc,
                             oneDetail.author, -1);
            for (int i = 0; i < static_cast<int>(oneCollectionItems.size()); ++i) {
                const auto &item = oneCollectionItems[static_cast<size_t>(i)];
                addCollectionRow(item.id, item.title, item.coverPath, item.summary, item.author, i);
            }
        } else if (oneSheetMode == "series") {
            if (!oneSeriesTitle.empty()) {
                auto seriesTitle = makeLabel(oneSeriesTitle, 16.5, FontWeight::Semibold, Color::label(), 2);
                const double sh = std::min(measuredHeight(seriesTitle, rowW), 46.0);
                seriesTitle->setFrame({rowX, sy, rowW, sh});
                sheetContent->addSubview(seriesTitle);
                sy += sh + 10.0;
            }
            for (int i = 0; i < static_cast<int>(oneSeriesChapters.size()); ++i) {
                const auto &chapter = oneSeriesChapters[static_cast<size_t>(i)];
                const auto row = std::make_shared<View>();
                row->setBackgroundColor(Color::clear());
                row->setFrame({rowX, sy, rowW, 46.0});
                const int number = chapter.index > 0 ? chapter.index : i + 1;
                auto num = makeLabel(std::to_string(number), 12.0, FontWeight::Semibold, Color::label(), 1);
                num->setFrame({4.0, 13.0, 30.0, 18.0});
                num->setTextAlignment(uiui::TextAlignment::Center);
                row->addSubview(num);
                auto chapterTitle = makeLabel(chapter.title, 13.0, FontWeight::Regular, Color::label(), 2);
                chapterTitle->setFrame({44.0, 4.0, std::max(60.0, rowW - 54.0), 38.0});
                row->addSubview(chapterTitle);
                attachTap(row, [this, i]() {
                    deferOnOwner(*owner, [this, i]() {
                        closeOneSheet();
                        if (emit) emit("oneDetailChapter|" + std::to_string(i));
                    });
                });
                sheetContent->addSubview(row);
                auto sep = std::make_shared<View>();
                sep->setBackgroundColor(Color::label().withAlphaComponent(0.08f));
                sep->setFrame({rowX + 4.0, sy + 45.0, rowW - 8.0, 1.0});
                sep->setUserInteractionEnabled(false);
                sheetContent->addSubview(sep);
                sy += 46.0;
            }
        } else if (oneSheetMode == "comments") {
            auto refreshSheet = [this]() { rebuildOneSheet(); };
            if (oneComments.empty()) {
                auto empty = makeLabel(oneCommentsLoading ? "正在加载评论…" : "还没有可见评论",
                                       13.0, FontWeight::Regular, Color::secondaryLabel(), 2);
                empty->setFrame({rowX, sy + 20.0, rowW, 40.0});
                empty->setTextAlignment(uiui::TextAlignment::Center);
                sheetContent->addSubview(empty);
                sy += 80.0;
            } else {
                for (int i = 0; i < static_cast<int>(oneComments.size()); ++i) {
                    sy = buildOneCommentRow(*sheetContent, oneComments[static_cast<size_t>(i)],
                                            rowX, sy, rowW, refreshSheet);
                }
            }
            if (oneCommentsLoading && !oneComments.empty()) {
                auto loadingMore = makeLabel("正在加载更多评论…", 12.0, FontWeight::Medium,
                                             Color::secondaryLabel(), 1);
                loadingMore->setFrame({rowX, sy, rowW, 18.0});
                loadingMore->setTextAlignment(uiui::TextAlignment::Center);
                sheetContent->addSubview(loadingMore);
                sy += 26.0;
            } else if (oneCommentsHasMore) {
                auto more = makePillButton("加载更多评论", IconName::Download, 180.0, 38.0,
                                           [this]() { if (emit) emit("oneDetailCommentsMore"); }, false, true);
                more->setFrame({rowX + (rowW - 180.0) / 2.0, sy + 4.0, 180.0, 38.0});
                sheetContent->addSubview(more);
                sy += 50.0;
            }
        }
        sy += 10.0;
        sheetContent->setFrame({0.0, 0.0, scrollW, sy});
        sheetScroll->setContentSize({scrollW, sy});
        panelContent->addSubview(sheetScroll);
        oneSheetOverlay->addSubview(panel);
        oneSheetPresented = true;
        if (animatePresentation && oneSheetDrag) {
            oneSheetDrag->presentFrom(initialFrame, oneResting);
            if (oneSheetDim) {
                std::weak_ptr<View> weakDim = oneSheetDim;
                uiui::View::animateSpring(
                    0.34, 0.04, 0.0, 0.0, uiui::AnimationOptions(1, false, false, false, true),
                    [weakDim]() { if (const auto dim = weakDim.lock()) dim->setAlpha(1.0); });
            }
        }
    }


    void emitLtxAccountAction(const std::string &action) {
        if (!owner) return;
        deferOnOwner(*owner, [this, action]() { if (emit) emit(action); });
    }

    void syncLtxAccountOverlay() {
        if (!ltxAccountOverlay || !ltxAccountPanel) {
            if (!ltxAccountOverlay) return;
        }
        const bool shouldShow = !ltxAccountMode.empty() && stage == "detail" &&
            (selectedId == "ltx" || selectedId == "jav") && !onePlayerOpen;
        if (!shouldShow) {
            hideOverlay(ltxAccountOverlay);
            if (ltxAccountPanel) { ltxAccountPanel->removeFromSuperview(); ltxAccountPanel.reset(); }
            ltxAccountOpen = false;
            ltxAccountSignature.clear();
            return;
        }
        const std::string signature = ltxAccountMode + "|" + (ltxAccountBusy ? "1" : "0") + "|" + ltxAccountMessage + "|" +
            ltx115Nickname + "|" + ltxCookieDraftMasked + "|" + ltxPikPakUserCode + "|" + ltxPikPakVerifyUrl + "|" +
            std::to_string(ltxPikPakExpiresIn / 5) + "|" + (ltx115LoggedIn ? "1" : "0") + "|" + (ltxPikPakLoggedIn ? "1" : "0");
        if (ltxAccountOpen && signature == ltxAccountSignature) return;
        ltxAccountSignature = signature;
        rebuildLtxAccountPanel();
    }

    std::shared_ptr<VisualEffectView> makeAccountButton(const std::string &title, const std::string &action, double width, bool primary, uint32_t accent) {
        const auto button = makeGlassCard(18.0, !ltxAccountBusy);
        button->setFrame({20.0, 0.0, width, 44.0});
        if (primary) button->setBackgroundColor(hexColor(accent, 0.20f));
        auto label = makeLabel(title, 14.5, FontWeight::Semibold, Color::label(), 1);
        label->setTextAlignment(uiui::TextAlignment::Center);
        label->setFrame({0.0, 12.0, width, 20.0});
        button->contentView()->addSubview(label);
        if (!ltxAccountBusy) {
            attachTap(button, [this, action]() { emitLtxAccountAction(action); });
        }
        return button;
    }

    void rebuildLtxAccountPanel() {
        if (!ltxAccountOverlay) return;
        if (ltxAccountPanel) { ltxAccountPanel->removeFromSuperview(); ltxAccountPanel.reset(); }
        ltxAccountOpen = true;
        const double fullW = lastWidth > 1.0 ? lastWidth : 390.0;
        const double fullH = lastHeight > 1.0 ? lastHeight : 800.0;
        showOverlay(ltxAccountOverlay);
        ltxAccountOverlay->setFrame({0.0, 0.0, fullW, fullH});
        if (ltxAccountDim) ltxAccountDim->setFrame({0.0, 0.0, fullW, fullH});
        const bool is115 = ltxAccountMode == "115";
        const bool loggedIn = is115 ? ltx115LoggedIn : ltxPikPakLoggedIn;
        const uint32_t accent = is115 ? 0x1E90FF : 0xFF7A45;
        const double panelW = std::min(fullW - 28.0, 348.0);
        double contentH = 0.0;
        if (is115) contentH = loggedIn ? 320.0 : (ltxCookieDraftMasked.empty() ? 286.0 : 320.0);
        else contentH = (loggedIn || ltxPikPakUserCode.empty()) ? 270.0 : 458.0;
        const double panelH = std::min(contentH, fullH - insets.top - 28.0);
        const double panelX = (fullW - panelW) / 2.0;
        const double panelY = std::max(insets.top + 12.0, (fullH - panelH) / 2.0 - 20.0);
        auto panel = makeGlassCard(24.0, true);
        ltxAccountPanel = panel;
        panel->setFrame({panelX, panelY, panelW, panelH});
        attachSheetTopDrag(owner, panel, panelX, panelY, panelW, panelH, [this]() {
            if (ltxAccountBusy) return;
            deferOnOwner(*owner, [this]() { if (emit) emit("ltxAccountClose"); });
        }, 40.0, false, [this](double progress) {
            if (ltxAccountDim) {
                ltxAccountDim->setAlpha(static_cast<float>(std::max(0.0, 1.0 - std::clamp(progress, 0.0, 1.0))));
            }
        });
        auto pc = panel->contentView();
        const double w = panelW - 40.0;

        auto title = makeLabel(is115 ? "115 云播账号" : "PikPak 秒播账号", 18.0, FontWeight::Bold, Color::label(), 1);
        title->setFrame({20.0, 16.0, w - 40.0, 24.0});
        pc->addSubview(title);
        auto closeButton = makeGlassCard(15.0, true);
        closeButton->setFrame({panelW - 46.0, 13.0, 30.0, 30.0});
        auto closeIcon = makeIconView(IconName::Xmark, 12.0, Color::label());
        closeIcon->setFrame({9.0, 9.0, 12.0, 12.0});
        closeButton->contentView()->addSubview(closeIcon);
        if (!ltxAccountBusy) {
            attachTap(closeButton, [this]() { emitLtxAccountAction("ltxAccountClose"); });
        }
        pc->addSubview(closeButton);

        double cursor = 54.0;
        auto addInfo = [&](const std::string &text, double height, Color color, double size) {
            auto box = makeGlassCard(16.0, false);
            box->setFrame({20.0, cursor, w, height});
            auto label = makeLabel(text, size, FontWeight::Medium, color, 0);
            label->setFrame({14.0, 10.0, w - 28.0, height - 18.0});
            box->contentView()->addSubview(label);
            pc->addSubview(box);
            cursor += height + 8.0;
        };
        auto addButton = [&](const std::string &text, const std::string &action, bool primary) {
            auto button = makeAccountButton(text, action, w, primary, accent);
            button->setFrame({20.0, cursor, w, 44.0});
            pc->addSubview(button);
            cursor += 44.0 + 8.0;
        };

        if (is115) {
            if (loggedIn) {
                addInfo("已登录：" + (ltx115Nickname.empty() ? std::string("115 账号") : ltx115Nickname) +
                        "\n115 云播会优先秒传，未命中时自动提交云端下载并在就绪后起播。", 78.0, mom::design::adaptiveAccent(accent), 12.5);
                addButton("切换 / 重新登录 115 账号", "ltxAccountEdit|115", true);
                addButton("退出 115 登录", "ltxAccountLogout|115", false);
                if (!ltxAccountMessage.empty()) {
                    auto msg = makeLabel(ltxAccountMessage, 12.0, FontWeight::Medium, Color::secondaryLabel(), 2);
                    msg->setFrame({20.0, cursor, w, 34.0});
                    pc->addSubview(msg);
                }
            } else {
                addInfo("浏览器登录 115 后，复制请求头里的整段 Cookie（至少包含 UID、CID、SEID）并粘贴到下方。Cookie 只保存在本机。",
                        92.0, Color::secondaryLabel(), 12.0);
                auto field = makeGlassCard(14.0, !ltxAccountBusy);
                field->setFrame({20.0, cursor, w, 54.0});
                auto label = makeLabel("115 Cookie", 12.0, FontWeight::Medium, Color::label(), 1);
                label->setFrame({14.0, 8.0, w - 70.0, 16.0});
                field->contentView()->addSubview(label);
                auto value = makeLabel(ltxCookieDraftMasked.empty() ? "点按粘贴整段 Cookie" : ltxCookieDraftMasked,
                                       12.5, FontWeight::Regular, ltxCookieDraftMasked.empty() ? Color::placeholderText() : Color::label(), 1);
                value->setFrame({14.0, 26.0, w - 42.0, 18.0});
                field->contentView()->addSubview(value);
                auto chevron = makeIconView(IconName::ChevronRight, 12.0, Color::tertiaryLabel());
                chevron->setFrame({w - 26.0, 21.0, 12.0, 12.0});
                field->contentView()->addSubview(chevron);
                if (!ltxAccountBusy) attachTap(field, [this]() { emitLtxAccountAction("ltxAccountEdit|115"); });
                pc->addSubview(field);
                cursor += 54.0 + 8.0;
                if (!ltxAccountMessage.empty()) {
                    auto msg = makeLabel(ltxAccountMessage, 12.0, FontWeight::Medium,
                                         ltxAccountMessage.find("失败") != std::string::npos ? Color::systemRed() : Color::secondaryLabel(), 2);
                    msg->setFrame({20.0, cursor, w, 38.0});
                    pc->addSubview(msg);
                    cursor += 40.0;
                }
                if (!ltxCookieDraftMasked.empty()) {
                    addButton(ltxAccountBusy ? "验证中…" : "验证并登录", "ltxAccountSubmit|115", true);
                }
            }
        } else {
            if (loggedIn) {
                addInfo("PikPak 已登录\nPikPak 秒播会优先秒传磁力，未命中时创建离线任务并自动选择原画 / 转码直链。", 78.0, mom::design::adaptiveAccent(accent), 12.5);
                addButton("退出 PikPak 登录", "ltxAccountLogout|pikpak", false);
                if (!ltxAccountMessage.empty()) {
                    auto msg = makeLabel(ltxAccountMessage, 12.0, FontWeight::Medium, Color::secondaryLabel(), 2);
                    msg->setFrame({20.0, cursor, w, 34.0});
                    pc->addSubview(msg);
                }
            } else if (ltxPikPakUserCode.empty()) {
                addInfo("使用 PikPak 设备授权登录：生成授权码后在浏览器打开授权页并确认，登录状态会保存在本机。", 78.0, Color::secondaryLabel(), 12.5);
                addButton(ltxAccountBusy ? "正在生成授权码…" : "生成 PikPak 授权码", "ltxPikPakAuth", true);
                if (!ltxAccountMessage.empty()) {
                    auto msg = makeLabel(ltxAccountMessage, 12.5, FontWeight::Medium,
                                         ltxAccountMessage.find("失败") != std::string::npos ? Color::systemRed() : Color::secondaryLabel(), 2);
                    msg->setFrame({20.0, cursor, w, 42.0});
                    pc->addSubview(msg);
                }
            } else {
                auto codeBox = makeGlassCard(16.0, false);
                codeBox->setFrame({20.0, cursor, w, 96.0});
                auto codeHint = makeLabel("在浏览器或 PikPak App 输入此授权码", 12.0, FontWeight::Medium, Color::secondaryLabel(), 1);
                codeHint->setTextAlignment(uiui::TextAlignment::Center);
                codeHint->setFrame({10.0, 10.0, w - 20.0, 16.0});
                codeBox->contentView()->addSubview(codeHint);
                auto code = makeLabel(ltxPikPakUserCode, 26.0, FontWeight::Bold, Color::label(), 1);
                code->setTextAlignment(uiui::TextAlignment::Center);
                code->setFrame({10.0, 32.0, w - 20.0, 34.0});
                codeBox->contentView()->addSubview(code);
                const long long secs = std::max(0LL, ltxPikPakExpiresIn);
                auto expire = makeLabel("有效期剩余 " + std::to_string(secs / 60) + " 分 " + std::to_string(secs % 60) + " 秒", 11.0, FontWeight::Regular, Color::tertiaryLabel(), 1);
                expire->setTextAlignment(uiui::TextAlignment::Center);
                expire->setFrame({10.0, 68.0, w - 20.0, 16.0});
                codeBox->contentView()->addSubview(expire);
                pc->addSubview(codeBox);
                cursor += 96.0 + 8.0;
                addButton("打开 PikPak 授权页", "ltxPikPakOpen", true);
                addButton(ltxAccountBusy ? "确认授权中…" : "我已完成授权，立即确认", "ltxPikPakPoll", true);
                addButton("重新生成授权码", "ltxPikPakAuth", false);
                if (!ltxAccountMessage.empty()) {
                    auto msg = makeLabel(ltxAccountMessage, 12.0, FontWeight::Medium,
                                         ltxAccountMessage.find("失败") != std::string::npos ? Color::systemRed() : Color::secondaryLabel(), 2);
                    msg->setFrame({20.0, cursor, w, 38.0});
                    pc->addSubview(msg);
                }
            }
        }
        ltxAccountOverlay->addSubview(panel);
    }

    void rebuildOnePanel() {
        if (!onePanelOverlay) return;
        if (oneAccountMode.empty() || oneAccountMode == closedOnePanelMode ||
            stage != "module" || selectedId != "one") {
            closeOnePanel();
            return;
        }
        onePanelOpen = true;
        if (onePanelPanel) { onePanelPanel->removeFromSuperview(); onePanelPanel.reset(); }
        const double fullW = lastWidth > 1.0 ? lastWidth : 390.0;
        const double fullH = lastHeight > 1.0 ? lastHeight : 800.0;
        showOverlay(onePanelOverlay);
        onePanelOverlay->setFrame({0.0, 0.0, fullW, fullH});
        if (onePanelDim) onePanelDim->setFrame({0.0, 0.0, fullW, fullH});

        const double panelW = std::min(fullW - 28.0, 344.0);
        const uint32_t accent = accentForModule(selectedId);
        const std::string titleText = oneAccountMode == "speed" ? "起播速度" :
            (oneAccountMode == "login" ? "登录账号" : "账号");

        double panelH = 290.0;
        if (oneAccountMode == "speed") panelH = 56.0 + 58.0 * 3.0 + 58.0;
        else if (oneAccountMode == "login") panelH = 70.0 + 58.0 * 3.0 + 2.0 + 38.0 + 46.0 + 10.0 + 28.0 + 16.0;
        else panelH = 56.0 + 76.0 + 58.0 * 2.0 + 50.0 + 12.0;
        panelH = std::min(panelH, fullH - insets.top - 32.0);
        const double panelX = (fullW - panelW) / 2.0;
        const double panelY = std::max(insets.top + 16.0, (fullH - panelH) / 2.0);

        auto panel = makeGlassCard(24.0, true);
        onePanelPanel = panel;
        panel->setFrame({panelX, panelY, panelW, panelH});
        attachSheetTopDrag(owner, panel, panelX, panelY, panelW, panelH, [this]() {
            if (oneAccountBusy) return;
            closedOnePanelMode = oneAccountMode;
            deferOnOwner(*owner, [this]() { if (emit) emit("onePanelClose"); });
        }, 40.0, false, [this](double progress) {
            if (onePanelDim) {
                onePanelDim->setAlpha(static_cast<float>(std::max(0.0, 1.0 - std::clamp(progress, 0.0, 1.0))));
            }
        });
        auto panelContent = panel->contentView();

        auto title = makeLabel(titleText, 18.0, FontWeight::Bold, Color::label(), 1);
        title->setFrame({20.0, 16.0, panelW - 80.0, 24.0});
        panelContent->addSubview(title);
        auto closeButton = makeGlassCard(15.0, true);
        closeButton->setFrame({panelW - 46.0, 13.0, 30.0, 30.0});
        auto closeIcon = makeIconView(IconName::Xmark, 12.0, Color::label());
        closeIcon->setFrame({9.0, 9.0, 12.0, 12.0});
        closeButton->contentView()->addSubview(closeIcon);
        attachTap(closeButton, [this]() {
            if (oneAccountBusy) return;
            closedOnePanelMode = oneAccountMode;
            emitOnePanelAction("onePanelClose");
        });
        panelContent->addSubview(closeButton);

        if (oneAccountMode == "speed") {
            struct SpeedRow { const char *title; const char *sub; const char *key; bool on; };
            const std::array<SpeedRow, 3> rows = {{
                {"HLS 播放（起播更快）", "使用 m3u8 分片流，起播更快、拖动响应更好", "hls", oneHlsPlayback},
                {"显示起播耗时", "在画面上显示从点击到出画的毫秒数", "showStartup", oneShowStartupDuration},
                {"快速起播（实验）", "先以低码率出画，网络稳定后自动切回高清", "fastStart", oneFastStart},
            }};
            double cursor = 56.0;
            for (const auto &spec : rows) {
                auto row = std::make_shared<View>();
                row->setBackgroundColor(Color());
                row->setFrame({0.0, cursor, panelW, 58.0});
                auto label = makeLabel(spec.title, 14.5, FontWeight::Semibold, Color::label(), 1);
                label->setFrame({20.0, 7.0, panelW - 94.0, 20.0});
                row->addSubview(label);
                auto sub = makeLabel(spec.sub, 11.0, FontWeight::Regular, Color::secondaryLabel(), 2);
                sub->setFrame({20.0, 27.0, panelW - 94.0, 28.0});
                row->addSubview(sub);
                auto toggle = makeOneToggle(spec.on, accent);
                toggle->setFrame({panelW - 20.0 - 46.0, 15.0, 46.0, 28.0});
                row->addSubview(toggle);
                const std::string speedKey(spec.key);
                std::string action = "oneSpeedToggle|fastStart";
                if (speedKey == "hls") {
                    action = "oneSpeedToggle|hls";
                } else if (speedKey == "showStartup") {
                    action = "oneSpeedToggle|showStartup";
                }
                attachTap(row, [this, action]() { emitOnePanelAction(action); });
                panelContent->addSubview(row);
                cursor += 58.0;
            }
            auto footer = makeLabel("三项偏好会立即保存在本机并作用于 ONE 播放器；关闭 HLS 后优先使用直连播放地址。",
                                    11.0, FontWeight::Regular, Color::tertiaryLabel(), 3);
            footer->setFrame({20.0, cursor + 2.0, panelW - 40.0, 52.0});
            panelContent->addSubview(footer);
        } else if (oneAccountMode == "account") {
            double cursor = 56.0;
            auto card = makeGlassCard(16.0, false);
            card->setFrame({16.0, cursor, panelW - 32.0, 64.0});
            auto avatar = makeIconView(IconName::Person, 26.0, mom::design::adaptiveAccent(accent));
            avatar->setFrame({17.0, 19.0, 26.0, 26.0});
            card->contentView()->addSubview(avatar);
            auto name = makeLabel(oneAccountTitle.empty() ? "游客" : oneAccountTitle, 15.0, FontWeight::Semibold, Color::label(), 1);
            name->setFrame({56.0, 12.0, panelW - 88.0, 20.0});
            card->contentView()->addSubview(name);
            auto status = makeLabel(oneAccountSubtitle.empty() ? "未连接" : oneAccountSubtitle, 11.5, FontWeight::Regular, Color::secondaryLabel(), 1);
            status->setFrame({56.0, 34.0, panelW - 88.0, 16.0});
            card->contentView()->addSubview(status);
            panelContent->addSubview(card);
            cursor += 76.0;
            struct AccountRow { const char *title; const char *sub; IconName icon; const char *action; };
            std::vector<AccountRow> rows;
            if (oneAccountIsGuest) {
                rows.push_back({"换一个新游客", "重新生成游客身份并清空本地归档与专区缓存", IconName::Sync, "oneAccountSwitchGuest"});
                rows.push_back({"登录自己的账号", "使用手机号与密码登录 ONE", IconName::Person, "onePanelOpen|login"});
            } else {
                rows.push_back({"退出登录", "退出后恢复游客身份并刷新时间线", IconName::Person, "oneAccountLogout"});
                rows.push_back({"换一个新游客", "重新生成游客身份并清空本地归档与专区缓存", IconName::Sync, "oneAccountSwitchGuest"});
            }
            for (const auto &spec : rows) {
                auto row = std::make_shared<View>();
                row->setBackgroundColor(Color());
                row->setFrame({0.0, cursor, panelW, 58.0});
                auto icon = makeIconView(spec.icon, 18.0, mom::design::adaptiveAccent(accent));
                icon->setFrame({20.0, 12.0, 18.0, 18.0});
                row->addSubview(icon);
                auto label = makeLabel(spec.title, 14.5, FontWeight::Semibold, Color::label(), 1);
                label->setFrame({50.0, 7.0, panelW - 80.0, 20.0});
                row->addSubview(label);
                auto sub = makeLabel(spec.sub, 11.0, FontWeight::Regular, Color::secondaryLabel(), 2);
                sub->setFrame({50.0, 27.0, panelW - 70.0, 26.0});
                row->addSubview(sub);
                auto chevron = makeIconView(IconName::ChevronRight, 13.0, Color::tertiaryLabel());
                chevron->setFrame({panelW - 30.0, 21.0, 13.0, 13.0});
                row->addSubview(chevron);
                const std::string action = spec.action;
                if (!oneAccountBusy) {
                    attachTap(row, [this, action]() {
                        if (action == "onePanelOpen|login") {
                            emitOnePanelAction("onePanelOpen|login");
                        } else {
                            emitOnePanelAction(action);
                        }
                    });
                }
                panelContent->addSubview(row);
                cursor += 58.0;
            }
            if (!oneAccountMessage.empty()) {
                auto message = makeLabel(oneAccountMessage, 12.0, FontWeight::Medium, Color::secondaryLabel(), 2);
                message->setFrame({20.0, cursor + 8.0, panelW - 40.0, 36.0});
                panelContent->addSubview(message);
            }
        } else {
            auto subtitle = makeLabel("登录成功后回到账号面板，并重新加载时间线。", 11.5, FontWeight::Regular, Color::secondaryLabel(), 1);
            subtitle->setFrame({20.0, 44.0, panelW - 40.0, 16.0});
            panelContent->addSubview(subtitle);
            double cursor = 70.0;
            const double fieldW = panelW - 40.0;
            const double fieldH = 50.0;
            struct FieldSpec {
                std::string label;
                std::string value;
                bool placeholder = false;
                std::string action;
            };
            std::string mask;
            for (int i = 0; i < std::min(oneLoginPasswordLength, 24); ++i) mask += "•";
            const std::vector<FieldSpec> fields = {
                {"区号", "+86", false, ""},
                {"手机号", oneLoginMobile.empty() ? "请输入 11 位手机号" : oneLoginMobile, oneLoginMobile.empty(), oneAccountBusy ? "" : "oneAccountEdit|mobile"},
                {"密码", oneLoginPasswordLength > 0 ? mask : "请输入密码", oneLoginPasswordLength == 0, oneAccountBusy ? "" : "oneAccountEdit|password"},
            };
            for (const auto &spec : fields) {
                auto row = makeGlassCard(14.0, !spec.action.empty());
                row->setFrame({20.0, cursor, fieldW, fieldH});
                auto label = makeLabel(spec.label, 13.0, FontWeight::Medium, Color::label(), 1);
                label->setFrame({16.0, 16.0, 60.0, 18.0});
                row->contentView()->addSubview(label);
                auto value = makeLabel(spec.value, 14.5, FontWeight::Regular,
                                        spec.placeholder ? Color::placeholderText() : Color::label(), 1);
                value->setFrame({78.0, 15.0, fieldW - 112.0, 20.0});
                row->contentView()->addSubview(value);
                if (!spec.action.empty()) {
                    auto chevron = makeIconView(IconName::ChevronRight, 12.0, Color::tertiaryLabel());
                    chevron->setFrame({fieldW - 26.0, 19.0, 12.0, 12.0});
                    row->contentView()->addSubview(chevron);
                    const std::string action = spec.action;
                    attachTap(row, [this, action]() { emitOnePanelAction(action); });
                }
                panelContent->addSubview(row);
                cursor += fieldH + 8.0;
            }
            cursor += 2.0;
            auto message = makeLabel(oneAccountMessage.empty() ? " " : oneAccountMessage, 12.0, FontWeight::Medium, oneAccountBusy ? Color::label() : Color::secondaryLabel(), 2);
            message->setFrame({20.0, cursor, panelW - 40.0, 34.0});
            panelContent->addSubview(message);
            cursor += 38.0;
            const bool canSubmit = !oneAccountBusy && !oneLoginMobile.empty() && oneLoginPasswordLength > 0;
            auto loginButton = makeGlassCard(18.0, canSubmit);
            loginButton->setFrame({20.0, cursor, panelW - 40.0, 46.0});
            auto loginText = makeLabel(oneAccountBusy ? std::string("登录中…") : std::string("登录"), 15.0, FontWeight::Semibold, Color::label(), 1);
            loginText->setTextAlignment(uiui::TextAlignment::Center);
            loginText->setFrame({0.0, 12.0, panelW - 40.0, 22.0});
            loginButton->contentView()->addSubview(loginText);
            if (canSubmit) {
                attachTap(loginButton, [this]() { emitOnePanelAction("oneAccountLogin"); });
            }
            panelContent->addSubview(loginButton);
            cursor += 46.0 + 10.0;
            auto backRow = std::make_shared<View>();
            backRow->setBackgroundColor(Color());
            backRow->setFrame({20.0, cursor, panelW - 40.0, 28.0});
            auto backText = makeLabel("返回账号", 12.5, FontWeight::Medium, Color::label(), 1);
            backText->setTextAlignment(uiui::TextAlignment::Center);
            backText->setFrame({0.0, 4.0, panelW - 40.0, 18.0});
            backRow->addSubview(backText);
            if (!oneAccountBusy) {
                attachTap(backRow, [this]() { emitOnePanelAction("onePanelOpen|account"); });
            }
            panelContent->addSubview(backRow);
        }
        onePanelOverlay->addSubview(panel);
    }

    // ── ONE 专区（对齐 OneZonesView：adaptive 150–240pt，默认 3:4 封面比例随列宽缩放） ──────────
    double oneZoneCardHeightFor(double cardW) const {
        const double coverW = std::max(40.0, cardW - 12.0);
        return 6.0 + coverW * 4.0 / 3.0 + 7.0 + 36.0 + 3.0 + 16.0 + 6.0;
    }

    std::shared_ptr<VisualEffectView> buildOneZoneCard(const ItemEntry &item, int index, double cardW, uint32_t accent) {
        constexpr double pad = 6.0;
        const double coverW = std::max(40.0, cardW - pad * 2.0);
        const double coverH = coverW * 4.0 / 3.0;
        const double cardH = pad + coverH + 7.0 + 36.0 + 3.0 + 16.0 + pad;
        itemCardHeight = cardH;
        const auto card = makePageGlassCard(16.0, true);
        card->setFrame({0.0, 0.0, cardW, cardH});
        const auto cover = makeCoverView(item.coverPath, accent, coverW, coverH, IconName::Video);
        cover->setFrame({pad, pad, coverW, coverH});
        card->contentView()->addSubview(cover);
        auto title = makeLabel(item.title, 13.0, FontWeight::Semibold, Color::label(), 2);
        title->setFrame({pad, pad + coverH + 7.0, coverW, 36.0});
        card->contentView()->addSubview(title);
        const std::string subText = item.subtitle.empty() ? (item.badge.empty() ? " " : item.badge) : item.subtitle;
        auto sub = makeLabel(subText, 10.5, FontWeight::Regular, Color::secondaryLabel(), 1);
        sub->setFrame({pad, pad + coverH + 7.0 + 36.0 + 3.0, coverW, 15.0});
        card->contentView()->addSubview(sub);
        attachCardTap(card, [this, index]() { if (emit) emit("card|" + std::to_string(index)); });
        return card;
    }

    void rebuildOneZone(double width, double usable, double &y) {
        addHeader(y, usable, "ONE · " + oneZone + "专区", "专区归集 · 关键词匹配", true);
        const uint32_t accent = accentForModule(selectedId);
        const double gap = 8.0;
        const double buttonW = (usable - gap * 2.0) / 3.0;
        const auto backButton = makePillButton("时间线", IconName::ChevronLeft, buttonW, 38.0, [this]() {
            if (emit) emit("oneZone|all");
        }, false);
        backButton->setFrame({mom::layout::margin(), y, buttonW, 38.0});
        content->addSubview(backButton);
        const auto ltxButton = makePillButton("LTX专区", IconName::Bolt, buttonW, 38.0, [this]() {
            if (emit) emit("oneZone|ltx");
        }, oneZone == "LTX");
        ltxButton->setFrame({mom::layout::margin() + buttonW + gap, y, buttonW, 38.0});
        content->addSubview(ltxButton);
        const auto fc2Button = makePillButton("FC2专区", IconName::Sparkles, buttonW, 38.0, [this]() {
            if (emit) emit("oneZone|fc2");
        }, oneZone == "FC2");
        fc2Button->setFrame({mom::layout::margin() + (buttonW + gap) * 2.0, y, buttonW, 38.0});
        content->addSubview(fc2Button);
        y += 38.0 + 10.0;
        addDiscoverModuleNotices(y, usable);
        addDiscoverLoadState(y, usable, "正在归集 " + oneZone + "专区…");
        if (!loading && error.empty() && items.empty()) {
            addInfoCard(y, usable, "暂无 " + oneZone + " 相关内容");
        }
        // iOS OneZonesView: GridItem(.adaptive(minimum: 150, maximum: 240), spacing: 8)，默认 3:4。
        const double cardGap = 10.0;
        const int zoneColumns = std::max(1, static_cast<int>(std::floor((usable + cardGap) / (150.0 + cardGap))));
        const double cardW = std::min(240.0, std::max(84.0, (usable - cardGap * (zoneColumns - 1)) / zoneColumns));
        const double zoneCardH = oneZoneCardHeightFor(cardW);
        double rowTop = y;
        for (int rowStart = 0; rowStart < static_cast<int>(items.size()); rowStart += zoneColumns) {
            for (int column = 0; column < zoneColumns && rowStart + column < static_cast<int>(items.size()); ++column) {
                const int index = rowStart + column;
                const ItemEntry item = items[static_cast<size_t>(index)];
                addWindowedCard(mom::layout::margin() + column * (cardW + cardGap), rowTop, cardW, zoneCardH,
                    [this, item, index, cardW, accent]() {
                        return buildOneZoneCard(item, index, cardW, accent);
                    });
            }
            rowTop += zoneCardH + cardGap;
        }
        y = rowTop;
        addDiscoverPager(y, usable, "共 " + std::to_string(items.size()) + " 条");
    }

    void rebuildOneModule(double width, double usable, double &y) {
        if (selectedId == "one" && !oneZone.empty()) {
            rebuildOneZone(width, usable, y);
            return;
        }
        addHeader(y, usable, moduleTitle.empty() ? "视频时间线" : moduleTitle, moduleSubtitle.empty() ? "ONE 模块 · 全部日期" : moduleSubtitle, true);
        const uint32_t accent = accentForModule(selectedId);
        const std::string catLabel = oneTag.empty() ? "分类" : oneTag;
        const std::string shortMonth = oneMonth.size() >= 7 ? oneMonth.substr(2, 2) + "/" + oneMonth.substr(5, 2) : "全部";
        const std::string shortDay = oneDay.size() >= 10 ? oneDay.substr(5, 2) + "-" + oneDay.substr(8, 2) : "整月";
        // 对齐 Swift OneViews 顶部筛选栏：HStack(spacing: 5)，左右 16，上 8 / 下 12，minHeight 44。
        // 顺序：专区（无玻璃底、accent 色）→ 分类(40 高玻璃胶囊) → 日历(40 高玻璃胶囊) → 账号双图标玻璃胶囊(38×38×2)。
        y += 8.0;
        const double barX = 16.0;
        const double barW = std::max(200.0, width - barX * 2.0);
        const double gap = 5.0;
        const double zoneW = 52.0;
        const double capsuleW = 80.0;
        const double flexW = std::max(62.0, (barW - zoneW - capsuleW - gap * 3.0) / 2.0);
        const double chipH = 40.0;
        const auto zoneButton = std::make_shared<View>();
        zoneButton->setBackgroundColor(Color());
        zoneButton->setFrame({barX, y, zoneW, 44.0});
        auto zoneIcon = makeIconView(IconName::Bolt, 13.0, mom::design::adaptiveAccent(accent));
        zoneIcon->setFrame({5.0, 15.5, 13.0, 13.0});
        zoneButton->addSubview(zoneIcon);
        auto zoneLabel = makeLabel("专区", 13.0, FontWeight::Bold, Color::label(), 1);
        zoneLabel->setFrame({21.0, 12.5, 31.0, 18.0});
        zoneButton->addSubview(zoneLabel);
        attachTap(zoneButton, [this]() {
            std::vector<FilterMenuRow> rows;
            rows.push_back({"LTX专区", "oneZone|ltx", false});
            rows.push_back({"FC2专区", "oneZone|fc2", false});
            openFilterMenu("ONE 专区", std::move(rows));
        });
        content->addSubview(zoneButton);
        const double categoryX = barX + zoneW + gap;
        const auto categoryButton = makePillButton(catLabel, IconName::Sparkles, flexW, chipH, [this]() {
            openFilterMenu("选择分类", oneCategoryMenuRows());
        }, false);
        categoryButton->setFrame({categoryX, y, flexW, chipH});
        content->addSubview(categoryButton);
        const double dateX = categoryX + flexW + gap;
        const auto dateButton = makePillButton("日历 · " + shortMonth, IconName::Timer, flexW, chipH, [this]() {
            oneSheetMode = "oneCalendar";
            scheduleRebuild();
        }, false);
        dateButton->setFrame({dateX, y, flexW, chipH});
        content->addSubview(dateButton);
        // 账号胶囊：起播速度 + 账号（Swift accountCapsule：两枚 38×38 命中区，图标 17/18 semibold）。
        const double capsuleX = dateX + flexW + gap;
        const auto capsule = makePageGlassCard(20.0, true);
        capsule->setFrame({capsuleX, y + 1.0, capsuleW, chipH - 2.0});
        auto speedHit = std::make_shared<View>();
        speedHit->setBackgroundColor(Color());
        speedHit->setFrame({2.0, 1.0, 38.0, 36.0});
        auto speedIcon = makeIconView(IconName::Gear, 17.0, Color::label());
        speedIcon->setFrame({(38.0 - 17.0) / 2.0, (36.0 - 17.0) / 2.0, 17.0, 17.0});
        speedHit->addSubview(speedIcon);
        attachTap(speedHit, [this]() {
            deferOnOwner(*owner, [this]() { if (emit) emit("onePanelOpen|speed"); });
        });
        capsule->contentView()->addSubview(speedHit);
        auto accountHit = std::make_shared<View>();
        accountHit->setBackgroundColor(Color());
        accountHit->setFrame({40.0, 1.0, 38.0, 36.0});
        auto accountIcon = makeIconView(IconName::Person, 18.0, Color::label());
        accountIcon->setFrame({(38.0 - 18.0) / 2.0, (36.0 - 18.0) / 2.0, 18.0, 18.0});
        accountHit->addSubview(accountIcon);
        if (!oneAccountIsGuest) {
            auto dot = std::make_shared<View>();
            dot->setBackgroundColor(mom::design::adaptiveAccent(accent));
            dot->setFrame({38.0 - 12.0, 4.0, 6.0, 6.0});
            dot->layer()->setCornerRadius(3.0);
            dot->setClipsToBounds(true);
            accountHit->addSubview(dot);
        }
        attachTap(accountHit, [this]() {
            deferOnOwner(*owner, [this]() { if (emit) emit("onePanelOpen|account"); });
        });
        capsule->contentView()->addSubview(accountHit);
        content->addSubview(capsule);
        (void)shortDay;
        // Swift 主页面不再有「按日」第二行（按日筛选收进日历 sheet），底部 12。
        y += 44.0 + 12.0;
        addDiscoverSearchBar(y, usable, "搜索「视频时间线」…");
        addDiscoverModuleNotices(y, usable);
        addDiscoverLoadState(y, usable, "正在加载「视频时间线」…");
        // iOS OneViews.waterfall: GridItem(.adaptive(minimum: 300, maximum: 420), spacing: 8)。
        // 按可用宽度计算列数，每列取 300–420pt；封面 16:9 随列宽等比缩放，不再把平板/横屏拉成一张巨卡。
        const double oneGap = 8.0;
        const double oneMinW = 300.0;
        const double oneMaxW = 420.0;
        const int oneColumns = std::max(1, static_cast<int>(std::floor((usable + oneGap) / (oneMinW + oneGap))));
        const double oneColW = std::min(oneMaxW, std::max(120.0, (usable - oneGap * (oneColumns - 1)) / oneColumns));
        for (int rowStart = 0; rowStart < static_cast<int>(items.size()); rowStart += oneColumns) {
            double rowH = 0.0;
            for (int col = 0; col < oneColumns && rowStart + col < static_cast<int>(items.size()); ++col) {
                rowH = std::max(rowH, oneCardHeightFor(items[static_cast<size_t>(rowStart + col)], oneColW));
            }
            for (int col = 0; col < oneColumns && rowStart + col < static_cast<int>(items.size()); ++col) {
                const int index = rowStart + col;
                const ItemEntry item = items[static_cast<size_t>(index)];
                addWindowedCard(mom::layout::margin() + col * (oneColW + oneGap), y, oneColW, rowH,
                    [this, item, index, oneColW, accent]() {
                        return buildOneVideoCard(item, index, oneColW, accent);
                    });
            }
            y += rowH + 12.0;
        }
        addDiscoverPager(y, usable, "已加载全部");
    }

    // ── 黄果短剧（对齐 HuangguoSectionView：分类/排行/专题/线路操作栏 + 三列海报网格） ──────────
    std::shared_ptr<VisualEffectView> buildPosterCard(const ItemEntry &item, int index, double cardW, uint32_t accent, bool showRank) {
        const double pad = 6.0;
        const double coverW = cardW - pad * 2.0;
        const double coverH = coverW * 4.0 / 3.0;
        const double titleH = 36.0;
        const double subH = 16.0;
        const double cardH = pad + coverH + 7.0 + titleH + 3.0 + subH + pad;
        itemCardHeight = cardH;
        const auto card = makePageGlassCard(16.0, true);
        card->setFrame({0.0, 0.0, cardW, cardH});
        const auto cover = makeCoverView(item.coverPath, accent, coverW, coverH, IconName::Video);
        cover->setFrame({pad, pad, coverW, coverH});
        card->contentView()->addSubview(cover);
        if (showRank) {
            const auto badge = makePageBadgeView(10.0, false);
            badge->setFrame({pad + 5.0, pad + 5.0, 26.0, 22.0});
            auto rankLabel = makeLabel(std::to_string(index + 1), 11.0, FontWeight::Bold, Color::label(), 1);
            rankLabel->setTextAlignment(uiui::TextAlignment::Center);
            rankLabel->setFrame({0.0, 3.0, 26.0, 16.0});
            badge->addSubview(rankLabel);
            card->contentView()->addSubview(badge);
        }
        double cy = pad + coverH + 7.0;
        auto title = makeLabel(item.title, 13.0, FontWeight::Semibold, Color::label(), 2);
        title->setFrame({pad, cy, coverW, titleH});
        card->contentView()->addSubview(title);
        cy += titleH + 3.0;
        auto sub = makeLabel(item.subtitle.empty() ? (item.badge.empty() ? " " : item.badge) : item.subtitle,
                             10.5, FontWeight::Regular, Color::secondaryLabel(), 1);
        sub->setFrame({pad, cy, coverW, 15.0});
        card->contentView()->addSubview(sub);
        attachCardTap(card, [this, index]() { if (emit) emit("card|" + std::to_string(index)); });
        return card;
    }

    void rebuildHuangguoModule(double width, double usable, double &y) {
        addHeader(y, usable, moduleTitle.empty() ? "黄果短剧" : moduleTitle,
                  moduleSubtitle.empty() ? "分类 · 排行 · 专题 · 线路" : moduleSubtitle, true);
        const uint32_t accent = accentForModule(selectedId);
        // 对齐 Swift HuangguoSectionView.actionBar：左右 16、上下 8、间距 8；
        // 前三个等宽凝胶胶囊（高 36），第四个固定 36×36 仅天线图标（无障碍「线路与测速」）。
        y += 8.0;
        const double gap = 8.0;
        const double barX = 16.0;
        const double innerW = std::max(160.0, width - barX * 2.0);
        const double buttonW = (innerW - 36.0 - gap * 3.0) / 3.0;
        const double buttonH = 36.0;
        struct Rail { const char *title; IconName icon; std::function<void()> onTap; };
        std::vector<Rail> rails;
        rails.push_back({"分类", IconName::Sparkles, [this]() { openFilterMenu("分类", categoryMenuRows()); }});
        rails.push_back({"排行", IconName::Chart, [this]() {
            std::vector<FilterMenuRow> rows;
            for (int i = 0; i < static_cast<int>(categories.size()); ++i) {
                const auto &category = categories[static_cast<size_t>(i)];
                if (category.id.rfind("rank_", 0) != 0) continue;
                rows.push_back({category.label, "categoryById|" + category.id, category.id == selectedCategoryId});
            }
            if (rows.empty()) {
                // 兼容旧状态：即便分类列表暂未下发，也直接给出上游三种榜单入口。
                rows.push_back({"热播榜", "categoryById|rank_hot", selectedCategoryId == "rank_hot"});
                rows.push_back({"推荐榜", "categoryById|rank_recommend", selectedCategoryId == "rank_recommend"});
                rows.push_back({"潜力榜", "categoryById|rank_potential", selectedCategoryId == "rank_potential"});
            }
            openFilterMenu("排行", std::move(rows));
        }});
        rails.push_back({"专题", IconName::Theater, [this]() { if (emit) emit("huangguoTopicsOpen"); }});
        for (int i = 0; i < static_cast<int>(rails.size()); ++i) {
            const auto button = makePillButton(rails[static_cast<size_t>(i)].title, rails[static_cast<size_t>(i)].icon, buttonW, buttonH,
                                               rails[static_cast<size_t>(i)].onTap, false);
            button->setFrame({barX + (buttonW + gap) * static_cast<double>(i), y, buttonW, buttonH});
            content->addSubview(button);
        }
        const auto linesButton = makePageGlassCard(18.0, true);
        linesButton->setFrame({barX + (buttonW + gap) * 3.0, y, 36.0, 36.0});
        auto linesIcon = makeIconView(IconName::Wifi, 14.0, Color::label());
        linesIcon->setFrame({(36.0 - 14.0) / 2.0, (36.0 - 14.0) / 2.0, 14.0, 14.0});
        linesButton->contentView()->addSubview(linesIcon);
        attachTap(linesButton, [this]() {
            std::vector<FilterMenuRow> rows;
            if (huangguoLines.empty()) rows.push_back({"暂无可用线路", "noop", false});
            for (int i = 0; i < static_cast<int>(huangguoLines.size()); ++i) {
                std::string label = huangguoLines[static_cast<size_t>(i)];
                const int latency = i < static_cast<int>(huangguoLineLatencies.size()) ? huangguoLineLatencies[static_cast<size_t>(i)] : -1;
                if (latency > 0) label += " · " + std::to_string(latency) + "ms";
                if (i == huangguoLineIndex) label += "（当前）";
                rows.push_back({label, "huangguoLine|" + std::to_string(i), i == huangguoLineIndex});
            }
            if (huangguoLineBusy) {
                rows.push_back({huangguoLineMessage.empty() ? "正在处理线路…" : huangguoLineMessage, "noop", false});
            } else {
                // 对齐上游 HGLinePanel：下载页候选、并发测速、自动选最快、恢复自动、自定义、发布页核对、失效检测/删除。
                rows.push_back({"自动选择最快线路", "huangguoLineAuto", false});
                rows.push_back({"测速检测候选线路", "huangguoLineProbe", false});
                rows.push_back({"从发布页刷新候选", "huangguoLineRefresh", false});
                rows.push_back({"核对发布页新增线路", "huangguoLinePublishCheck", false});
                rows.push_back({"恢复自动线路", "huangguoLineReset", false});
                rows.push_back({"输入自定义线路…", "huangguoLineCustom", false});
                rows.push_back({"检测失效线路", "huangguoLineProbeDead", false});
                if (!huangguoDeadLines.empty()) {
                    rows.push_back({"删除失效线路（" + std::to_string(huangguoDeadLines.size()) + " 条）", "huangguoLineRemoveDead", false});
                }
            }
            std::string title = "线路 · 测速与切换";
            if (!huangguoLineSummary.empty()) title += " · " + huangguoLineSummary;
            openFilterMenu(title, std::move(rows));
        });
        content->addSubview(linesButton);
        y += 36.0 + 8.0;
        if (!huangguoLineMessage.empty() || !huangguoLineSummary.empty()) {
            const std::string lineStatus = !huangguoLineMessage.empty()
                ? huangguoLineMessage
                : ("发布页线路核对：" + huangguoLineSummary);
            auto status = makeLabel(lineStatus, 11.5, FontWeight::Medium, Color::secondaryLabel(), 1);
            status->setFrame({mom::layout::margin(), y, usable, 16.0});
            content->addSubview(status);
            y += 20.0;
        }
        addDiscoverSearchBar(y, usable, "搜索「黄果短剧」…");
        if (!huangguoTopicSlug.empty()) {
            const auto back = makePillButton("返回全部", IconName::ChevronLeft, 112.0, 36.0,
                                             [this]() { if (emit) emit("huangguoTopicClose"); }, false);
            back->setFrame({mom::layout::margin(), y, 112.0, 36.0});
            content->addSubview(back);
            auto topicTitle = makeLabel("专题 · " + (huangguoTopicTitle.empty() ? huangguoTopicSlug : huangguoTopicTitle),
                                        14.0, FontWeight::Semibold, Color::label(), 1);
            topicTitle->setFrame({mom::layout::margin() + 122.0, y + 8.0, std::max(80.0, usable - 126.0), 20.0});
            content->addSubview(topicTitle);
            y += 36.0 + 10.0;
        }
        addDiscoverModuleNotices(y, usable);
        addDiscoverLoadState(y, usable, "正在加载「黄果短剧」…");
        const double cardGap = 10.0;
        const double cardW = std::max(84.0, (usable - cardGap * 2.0) / 3.0);
        const double cardH = 6.0 + (cardW - 12.0) * 4.0 / 3.0 + 7.0 + 36.0 + 3.0 + 16.0 + 6.0;
        const bool ranking = selectedCategoryId.rfind("rank_", 0) == 0;
        for (int rowStart = 0; rowStart < static_cast<int>(items.size()); rowStart += 3) {
            for (int col = 0; col < 3 && rowStart + col < static_cast<int>(items.size()); ++col) {
                const int index = rowStart + col;
                const ItemEntry item = items[static_cast<size_t>(index)];
                const bool showRank = ranking;
                addWindowedCard(mom::layout::margin() + (cardW + cardGap) * static_cast<double>(col), y, cardW, cardH,
                    [this, item, index, cardW, accent, showRank]() {
                        return buildPosterCard(item, index, cardW, accent, showRank);
                    });
            }
            y += cardH + cardGap;
        }
        addDiscoverPager(y, usable, "已加载全部");
    }

    // ── JAV（对齐 JavRankingHomeView：六宫格入口 + 双列 16:9 视频卡） ───────────────────────────
    std::shared_ptr<VisualEffectView> buildWideCard(const ItemEntry &item, int index, double cardW, uint32_t accent) {
        const double pad = 7.0;
        const double coverW = cardW - pad * 2.0;
        const double coverH = coverW * 9.0 / 16.0;
        const double titleH = 36.0;
        const double subH = 16.0;
        const double tagsH = 16.0;
        const double cardH = pad + coverH + 7.0 + titleH + 3.0 + subH + 2.0 + tagsH + pad;
        itemCardHeight = cardH;
        const auto card = makePageGlassCard(16.0, true);
        card->setFrame({0.0, 0.0, cardW, cardH});
        const auto cover = makeCoverView(item.coverPath, accent, coverW, coverH, IconName::Video);
        cover->setFrame({pad, pad, coverW, coverH});
        card->contentView()->addSubview(cover);
        double cy = pad + coverH + 7.0;
        auto title = makeLabel(item.title, 13.0, FontWeight::Semibold, Color::label(), 2);
        title->setFrame({pad, cy, coverW, titleH});
        card->contentView()->addSubview(title);
        cy += titleH + 3.0;
        auto sub = makeLabel(item.subtitle.empty() ? " " : item.subtitle, 10.5, FontWeight::Regular, Color::secondaryLabel(), 1);
        sub->setFrame({pad, cy, coverW, 15.0});
        card->contentView()->addSubview(sub);
        cy += subH + 2.0;
        auto tags = makeLabel(item.tags.empty() ? (item.badge.empty() ? " " : item.badge) : item.tags, 10.5, FontWeight::Medium, Color::label(), 1);
        tags->setFrame({pad, cy, coverW, 15.0});
        card->contentView()->addSubview(tags);
        attachCardTap(card, [this, index]() { if (emit) emit("card|" + std::to_string(index)); });
        return card;
    }

    std::shared_ptr<VisualEffectView> buildJavHomeCard(const JavVideoEntry &video, double cardW, uint32_t accent) {
        const double pad = 7.0;
        const double coverW = cardW - pad * 2.0;
        const double coverH = coverW * 9.0 / 16.0;
        const double cardH = pad + coverH + 7.0 + 38.0 + 3.0 + 16.0 + 2.0 + 16.0 + pad;
        const auto card = makePageGlassCard(16.0, true);
        card->setFrame({0.0, 0.0, cardW, cardH});
        const auto cover = makeCoverView(video.coverPath, accent, coverW, coverH, IconName::Video);
        cover->setFrame({pad, pad, coverW, coverH});
        card->contentView()->addSubview(cover);
        if (!video.badge.empty()) {
            const auto pill = makePageBadgeView(9.0, false);
            pill->setFrame({pad + 6.0, pad + 6.0, std::min(54.0, 14.0 + static_cast<double>(video.badge.size()) * 7.0), 20.0});
            auto badge = makeLabel(video.badge, 9.5, FontWeight::Semibold, Color::label(), 1);
            badge->setFrame({6.0, 3.0, 44.0, 14.0});
            pill->addSubview(badge);
            card->contentView()->addSubview(pill);
        }
        double cy = pad + coverH + 7.0;
        auto title = makeLabel(video.title, 12.5, FontWeight::Semibold, Color::label(), 2);
        title->setFrame({pad, cy, coverW, 38.0});
        card->contentView()->addSubview(title);
        cy += 38.0 + 3.0;
        const std::string subText = video.code.empty() ? "JavRanking" : video.code;
        auto sub = makeLabel(subText, 10.5, FontWeight::Regular, Color::secondaryLabel(), 1);
        sub->setFrame({pad, cy, coverW, 15.0});
        card->contentView()->addSubview(sub);
        cy += 16.0 + 2.0;
        auto score = makeLabel(video.score.empty() ? (video.badge.empty() ? " " : video.badge) : "评分 " + video.score,
                               10.5, FontWeight::Medium, Color::label(), 1);
        score->setFrame({pad, cy, coverW, 15.0});
        card->contentView()->addSubview(score);
        const std::string url = video.url;
        const std::string titleText = video.title;
        attachCardTap(card, [this, url, titleText]() {
            if (url.empty()) return;
            deferOnOwner(*owner, [this, url, titleText]() {
                if (emit) emit("javOpen|" + titleText + "|" + url);
            });
        });
        return card;
    }

    void rebuildJavHomeSections(double &y, double usable, uint32_t accent) {
        const double gap = 10.0;
        const double cardW = std::max(120.0, (usable - gap) / 2.0);
        const double cardH = 7.0 + (cardW - 14.0) * 9.0 / 16.0 + 7.0 + 38.0 + 3.0 + 16.0 + 2.0 + 16.0 + 7.0;
        auto addSectionHeader = [this, &y, usable, accent](const std::string &title, const std::string &buttonText,
                                                            const std::string &action) {
            // 对齐 JavRankingSectionHeader：标题 19 bold；「更多」为纯 accent 文本 13.5 semibold + chevron.right 11；
            // 随机区「换一批」为玻璃胶囊（refresh 13 + 文本 13.5 semibold，padding h10/v6）。
            auto header = makeLabel(title, 19.0, FontWeight::Bold, Color::label(), 1);
            header->setFrame({mom::layout::margin() + 2.0, y + 6.0, usable - 118.0, 26.0});
            content->addSubview(header);
            if (!buttonText.empty() && !action.empty()) {
                const bool pill = buttonText == "换一批";
                if (pill) {
                    const double ph = 30.0;
                    const double pw = std::min(104.0, 44.0 + static_cast<double>(buttonText.size()) * 13.5 + 10.0);
                    const auto shuffle = makePageGlassCard(15.0, true);
                    shuffle->setFrame({mom::layout::margin() + usable - pw, y + 4.0, pw, ph});
                    auto icon = makeIconView(IconName::Sync, 13.0, mom::design::adaptiveAccent(accent));
                    icon->setFrame({10.0, (ph - 13.0) / 2.0, 13.0, 13.0});
                    shuffle->contentView()->addSubview(icon);
                    auto label = makeLabel(buttonText, 13.5, FontWeight::Semibold, Color::label(), 1);
                    label->setFrame({27.0, (ph - 18.0) / 2.0, pw - 33.0, 18.0});
                    shuffle->contentView()->addSubview(label);
                    attachTap(shuffle, [this, action]() { if (emit) emit(action); });
                    content->addSubview(shuffle);
                } else {
                    const double linkW = 78.0;
                    const auto more = std::make_shared<View>();
                    more->setBackgroundColor(Color());
                    more->setFrame({mom::layout::margin() + usable - linkW, y, linkW, 44.0});
                    auto label = makeLabel(buttonText, 13.5, FontWeight::Semibold, Color::label(), 1);
                    label->setFrame({0.0, 13.0, linkW - 20.0, 18.0});
                    label->setTextAlignment(uiui::TextAlignment::Right);
                    more->addSubview(label);
                    auto chevron = makeIconView(IconName::ChevronRight, 11.0, mom::design::adaptiveAccent(accent));
                    chevron->setFrame({linkW - 15.0, 16.5, 11.0, 11.0});
                    more->addSubview(chevron);
                    const std::string act = action;
                    attachTap(more, [this, act]() { if (emit) emit(act); });
                    content->addSubview(more);
                }
            }
            y += 38.0;
        };

        if (javHomeLoading && javSections.empty()) addLoadingCard(y, usable, "正在加载 JAV 首页分区…");
        if (!javHomeError.empty() && javSections.empty()) addInfoCard(y, usable, javHomeError);

        // 固定顺序优先：榜单入口（home-browse-rankings）与女优战力榜（home-most-awarded-actors）由 Kotlin 解析到独立字段。
        if (!javRankings.empty()) {
            addSectionHeader("榜单入口", "", "");
            const double rowW = cardW;
            const double rowH = 74.0;
            for (int i = 0; i < static_cast<int>(javRankings.size()); i += 2) {
                for (int col = 0; col < 2 && i + col < static_cast<int>(javRankings.size()); ++col) {
                    const auto &link = javRankings[static_cast<size_t>(i + col)];
                    const auto row = makePageGlassCard(15.0, true);
                    row->setFrame({mom::layout::margin() + (rowW + gap) * static_cast<double>(col), y, rowW, rowH});
                    auto cover = makeCoverView(link.coverPath, accent, 52.0, 58.0, IconName::Chart);
                    cover->setFrame({8.0, 8.0, 52.0, 58.0});
                    row->contentView()->addSubview(cover);
                    auto title = makeLabel(link.title.empty() ? link.slug : link.title, 12.5, FontWeight::Semibold, Color::label(), 2);
                    title->setFrame({68.0, 10.0, rowW - 88.0, 34.0});
                    row->contentView()->addSubview(title);
                    auto badge = makeLabel(link.badge.empty() ? "查看榜单" : link.badge, 10.5, FontWeight::Medium, Color::label(), 1);
                    badge->setFrame({68.0, 47.0, rowW - 88.0, 15.0});
                    row->contentView()->addSubview(badge);
                    auto chevron = makeIconView(IconName::ChevronRight, 11.0, Color::tertiaryLabel());
                    chevron->setFrame({rowW - 18.0, 31.0, 11.0, 11.0});
                    row->contentView()->addSubview(chevron);
                    const std::string url = link.url;
                    const std::string titleText = link.title.empty() ? link.slug : link.title;
                    attachTap(row, [this, url, titleText]() {
                        if (url.empty()) return;
                        deferOnOwner(*owner, [this, url, titleText]() { if (emit) emit("javOpen|" + titleText + "|" + url); });
                    });
                    content->addSubview(row);
                }
                y += rowH + gap;
            }
            y += 6.0;
        }

        if (!javActors.empty()) {
            addSectionHeader("女优战力榜", "", "");
            const double actorH = 142.0;
            for (int i = 0; i < static_cast<int>(javActors.size()); i += 2) {
                for (int col = 0; col < 2 && i + col < static_cast<int>(javActors.size()); ++col) {
                    const auto &actor = javActors[static_cast<size_t>(i + col)];
                    const auto card = makePageGlassCard(16.0, true);
                    card->setFrame({mom::layout::margin() + (cardW + gap) * static_cast<double>(col), y, cardW, actorH});
                    auto name = makeLabel(actor.name, 13.5, FontWeight::Semibold, Color::label(), 1);
                    name->setFrame({10.0, 9.0, cardW - 76.0, 20.0});
                    card->contentView()->addSubview(name);
                    if (!actor.score.empty()) {
                        auto score = makeLabel("战力 " + actor.score, 10.5, FontWeight::Semibold, Color::label(), 1);
                        score->setFrame({cardW - 74.0, 10.0, 64.0, 16.0});
                        score->setTextAlignment(uiui::TextAlignment::Right);
                        card->contentView()->addSubview(score);
                    }
                    auto specs = makeLabel(actor.specs.empty() ? "女优战力榜" : actor.specs, 10.0, FontWeight::Regular, Color::secondaryLabel(), 1);
                    specs->setFrame({10.0, 31.0, cardW - 20.0, 15.0});
                    card->contentView()->addSubview(specs);
                    const int count = static_cast<int>(std::min<size_t>(actor.videos.size(), 4));
                    const double vgap = 5.0;
                    const double vw = (cardW - 20.0 - vgap * 3.0) / 4.0;
                    const double vh = std::min(56.0, vw * 4.0 / 3.0);
                    for (int vi = 0; vi < count; ++vi) {
                        const auto &video = actor.videos[static_cast<size_t>(vi)];
                        auto cover = makeCoverView(video.coverPath, accent, vw, vh, IconName::Video);
                        cover->setFrame({10.0 + (vw + vgap) * static_cast<double>(vi), 53.0, vw, vh});
                        card->contentView()->addSubview(cover);
                    }
                    const std::string url = actor.url;
                    const std::string titleText = actor.name;
                    attachCardTap(card, [this, url, titleText]() {
                        if (url.empty()) return;
                        deferOnOwner(*owner, [this, url, titleText]() { if (emit) emit("javOpen|" + titleText + "|" + url); });
                    });
                    content->addSubview(card);
                }
                y += actorH + gap;
            }
            y += 6.0;
        }

        for (const auto &section : javSections) {
            std::string buttonText;
            std::string action;
            if (section.isRandom) {
                buttonText = "换一批";
                action = "javShuffle";
            } else if (!section.moreUrl.empty()) {
                buttonText = "更多";
                action = "javOpen|" + section.title + "|" + section.moreUrl;
            }
            addSectionHeader(section.title.empty() ? "推荐" : section.title, buttonText, action);
            if (section.videos.empty()) {
                addInfoCard(y, usable, "该分区暂时没有视频");
                continue;
            }
            for (int rowStart = 0; rowStart < static_cast<int>(section.videos.size()); rowStart += 2) {
                for (int col = 0; col < 2 && rowStart + col < static_cast<int>(section.videos.size()); ++col) {
                    const JavVideoEntry video = section.videos[static_cast<size_t>(rowStart + col)];
                    addWindowedCard(mom::layout::margin() + (cardW + gap) * static_cast<double>(col), y, cardW, cardH,
                        [this, video, cardW, accent]() {
                            return buildJavHomeCard(video, cardW, accent);
                        });
                }
                y += cardH + gap;
            }
            y += 8.0;
        }
    }

    void rebuildJavModule(double width, double usable, double &y) {
        addHeader(y, usable, moduleTitle.empty() ? "JAV" : moduleTitle,
                  moduleSubtitle.empty() ? "JavRanking · JavPlayPro · JavDay · Jable" : moduleSubtitle, true);
        const uint32_t accent = accentForModule(selectedId);
        const bool onHome = selectedCategoryId == "home" && javSubpageUrl.empty();
        if (onHome) {
            struct Quick { const char *title; const char *id; IconName icon; };
            const std::vector<Quick> quick = {
                {"全部榜单", "rankings", IconName::Chart},
                {"精选专栏", "curated", IconName::Sparkles},
                {"神作榜", "awarded", IconName::Theater},
                {"女优榜", "actors", IconName::LocalMedia},
                {"4K专区", "4k", IconName::Tv},
                {"片商榜", "makers", IconName::Box},
            };
            const double gap = 8.0;
            const double cellW = (usable - gap * 3.0) / 4.0;
            const double cellH = 58.0;
            for (int i = 0; i < static_cast<int>(quick.size()); ++i) {
                const int col = i % 4;
                const int row = i / 4;
                const auto cell = makePageGlassCard(14.0, true);
                cell->setFrame({mom::layout::margin() + (cellW + gap) * static_cast<double>(col), y + (cellH + gap) * static_cast<double>(row), cellW, cellH});
                // 第六十二轮：快捷入口放大图标（视觉档 22pt）、缩小文字（10pt 紧凑字号），图标+文字整体垂直居中。
                const double iconSide = mom::layout::visual(22.0);
                const double labelH = 14.0;
                const double stackTop = std::max(4.0, (cellH - (iconSide + 4.0 + labelH)) * 0.5);
                auto icon = makeIconView(quick[static_cast<size_t>(i)].icon, iconSide, mom::design::adaptiveAccent(accent));
                icon->setFrame({(cellW - iconSide) * 0.5, stackTop, iconSide, iconSide});
                cell->contentView()->addSubview(icon);
                auto label = makeLabel(quick[static_cast<size_t>(i)].title, 10.0, FontWeight::Semibold, Color::label(), 1);
                label->setFont(mom::design::compactSystemFont(10.0, FontWeight::Semibold));
                label->setTextAlignment(uiui::TextAlignment::Center);
                label->setFrame({4.0, stackTop + iconSide + 4.0, cellW - 8.0, labelH});
                cell->contentView()->addSubview(label);
                const std::string action = std::string("categoryById|") + quick[static_cast<size_t>(i)].id;
                attachTap(cell, [this, action]() { if (emit) emit(action); });
                content->addSubview(cell);
            }
            y += (cellH + gap) * 2.0 + 2.0;
        } else if (!javSubpageUrl.empty()) {
            const double backW = 112.0;
            const auto backHome = makePillButton("返回首页", IconName::ChevronLeft, backW, 36.0,
                                                 [this]() { if (emit) emit("javBackHome"); }, false);
            backHome->setFrame({mom::layout::margin(), y, backW, 36.0});
            content->addSubview(backHome);
            auto pageTitle = makeLabel(javSubpageTitle.empty() ? "JAV 榜单" : javSubpageTitle, 14.0, FontWeight::Semibold, Color::label(), 1);
            pageTitle->setFrame({mom::layout::margin() + 122.0, y + 8.0, std::max(80.0, usable - 126.0), 20.0});
            content->addSubview(pageTitle);
            y += 36.0 + 10.0;
        } else {
            const double backW = 108.0;
            const auto backHome = makePillButton("返回首页", IconName::ChevronLeft, backW, 36.0,
                                                 [this]() { if (emit) emit("categoryById|home"); }, false);
            backHome->setFrame({mom::layout::margin(), y, backW, 36.0});
            content->addSubview(backHome);
            const double chipW = std::min(usable - backW - 8.0, 64.0 + static_cast<double>(categoryLabel(selectedCategoryId).size()) * 13.0);
            const auto menuChip = makePillButton("分类 · " + categoryLabel(selectedCategoryId), IconName::Sparkles, chipW, 36.0, [this]() {
                openFilterMenu("选择分类", categoryMenuRows());
            }, false);
            menuChip->setFrame({mom::layout::margin() + backW + 8.0, y, chipW, 36.0});
            content->addSubview(menuChip);
            y += 36.0 + 10.0;
        }
        addDiscoverSearchBar(y, usable, "搜索「JAV」…");
        addDiscoverModuleNotices(y, usable);
        if (onHome && !javSections.empty()) {
            rebuildJavHomeSections(y, usable, accent);
            return;
        }
        addDiscoverLoadState(y, usable, "正在加载 JavRanking…");
        if (onHome && (javHomeLoading || !javHomeError.empty())) {
            if (javHomeLoading) addInfoCard(y, usable, "正在加载 JAV 首页分区…");
            if (!javHomeError.empty()) addInfoCard(y, usable, javHomeError);
        }
        const double gap = 10.0;
        const double cardW = std::max(120.0, (usable - gap) / 2.0);
        const double cardH = 7.0 + (cardW - 14.0) * 9.0 / 16.0 + 7.0 + 36.0 + 3.0 + 16.0 + 2.0 + 16.0 + 7.0;
        for (int rowStart = 0; rowStart < static_cast<int>(items.size()); rowStart += 2) {
            for (int col = 0; col < 2 && rowStart + col < static_cast<int>(items.size()); ++col) {
                const int index = rowStart + col;
                const ItemEntry item = items[static_cast<size_t>(index)];
                addWindowedCard(mom::layout::margin() + (cardW + gap) * static_cast<double>(col), y, cardW, cardH,
                    [this, item, index, cardW, accent]() {
                        return buildWideCard(item, index, cardW, accent);
                    });
            }
            y += cardH + gap;
        }
        addDiscoverPager(y, usable, "已加载全部");
    }

    // ── 买瓜（对齐 BuyGuaSection：分类胶囊筛选栏 + 双列 3:2 图文卡） ────────────────────────────
    std::shared_ptr<VisualEffectView> buildBuyGuaCard(const ItemEntry &item, int index, double cardW, uint32_t accent) {
        const double pad = 8.0;
        const double coverW = cardW - pad * 2.0;
        const double coverH = coverW * 2.0 / 3.0;
        const double titleH = 38.0;
        const double subH = 16.0;
        const double tagH = 16.0;
        const double cardH = pad + coverH + 8.0 + titleH + 4.0 + subH + 2.0 + tagH + pad;
        itemCardHeight = cardH;
        const auto card = makePageGlassCard(18.0, true);
        card->setFrame({0.0, 0.0, cardW, cardH});
        const auto cover = makeCoverView(item.coverPath, accent, coverW, coverH, IconName::Photo);
        cover->setFrame({pad, pad, coverW, coverH});
        card->contentView()->addSubview(cover);
        if (!item.badge.empty()) {
            const auto pill = makePageBadgeView(10.0, false);
            pill->setFrame({pad + 6.0, pad + 6.0, std::min(64.0, 16.0 + static_cast<double>(item.badge.size()) * 8.0), 21.0});
            auto badge = makeLabel(item.badge, 10.0, FontWeight::Semibold, Color::label(), 1);
            badge->setFrame({8.0, 3.0, 52.0, 15.0});
            pill->addSubview(badge);
            card->contentView()->addSubview(pill);
        }
        double cy = pad + coverH + 8.0;
        auto title = makeLabel(item.title, 14.0, FontWeight::Semibold, Color::label(), 2);
        title->setFrame({pad, cy, coverW, titleH});
        card->contentView()->addSubview(title);
        cy += titleH + 4.0;
        auto sub = makeLabel(item.subtitle.empty() ? " " : item.subtitle, 11.0, FontWeight::Regular, Color::secondaryLabel(), 1);
        sub->setFrame({pad, cy, coverW, 15.0});
        card->contentView()->addSubview(sub);
        cy += subH + 2.0;
        auto tags = makeLabel(item.tags.empty() ? " " : item.tags, 10.5, FontWeight::Medium, Color::label(), 1);
        tags->setFrame({pad, cy, coverW, 15.0});
        card->contentView()->addSubview(tags);
        attachCardTap(card, [this, index]() { if (emit) emit("card|" + std::to_string(index)); });
        return card;
    }

    void rebuildBuyGuaModule(double width, double usable, double &y) {
        addHeader(y, usable, moduleTitle.empty() ? "买瓜" : moduleTitle,
                  moduleSubtitle.empty() ? "51吃瓜 · 图文 · 视频" : moduleSubtitle, false);
        const uint32_t accent = accentForModule(selectedId);
        // 对齐 Swift BuyGuaSection.filterArea：左右 20，整组水平居中；分类胶囊(36 高、15 semibold) + 8 + 44×44 刷新命中区(内层 36×36 玻璃圆)。
        const double touch = 44.0;
        const double chipH = 36.0;
        const std::string label = "分类 · " + categoryLabel(selectedCategoryId);
        const double textW = static_cast<double>(label.size()) * 15.0;
        const double chipW = std::min(usable - touch - 8.0, 58.0 + textW);
        const double groupW = chipW + 8.0 + touch;
        const double groupX = mom::layout::margin() + std::max(0.0, (usable - groupW) / 2.0);
        const auto chip = makePageGlassCard(18.0, true);
        chip->setFrame({groupX, y + (touch - chipH) / 2.0, chipW, chipH});
        auto filterIcon = makeIconView(IconName::Sparkles, 14.0, Color::label());
        filterIcon->setFrame({13.0, (chipH - 14.0) / 2.0, 14.0, 14.0});
        chip->contentView()->addSubview(filterIcon);
        auto chipLabel = makeLabel(label + " ⌄", 15.0, FontWeight::Semibold, Color::label(), 1);
        chipLabel->setFrame({33.0, (chipH - 20.0) / 2.0, chipW - 41.0, 20.0});
        chip->contentView()->addSubview(chipLabel);
        attachTap(chip, [this]() {
            openFilterMenu("选择分类", categoryMenuRows());
        });
        content->addSubview(chip);
        const double refreshX = groupX + chipW + 8.0;
        const auto refreshHit = std::make_shared<View>();
        refreshHit->setBackgroundColor(Color());
        refreshHit->setFrame({refreshX, y, touch, touch});
        const auto refreshCircle = makePageGlassCard(18.0, true);
        refreshCircle->setFrame({(touch - 36.0) / 2.0, (touch - 36.0) / 2.0, 36.0, 36.0});
        auto refreshIcon = makeIconView(IconName::Sync, 14.0, Color::label());
        refreshIcon->setFrame({(36.0 - 14.0) / 2.0, (36.0 - 14.0) / 2.0, 14.0, 14.0});
        refreshCircle->contentView()->addSubview(refreshIcon);
        refreshHit->addSubview(refreshCircle);
        attachTap(refreshHit, [this]() { if (emit) emit("refresh"); });
        content->addSubview(refreshHit);
        y += touch + 8.0;
        addDiscoverSearchBar(y, usable, "搜索「买瓜」…");
        addDiscoverModuleNotices(y, usable);
        addDiscoverLoadState(y, usable, "正在加载「买瓜」…");
        const double gap = 10.0;
        const double cardW = std::max(120.0, (usable - gap) / 2.0);
        const double cardH = 8.0 + (cardW - 16.0) * 2.0 / 3.0 + 8.0 + 38.0 + 4.0 + 16.0 + 2.0 + 16.0 + 8.0;
        for (int rowStart = 0; rowStart < static_cast<int>(items.size()); rowStart += 2) {
            for (int col = 0; col < 2 && rowStart + col < static_cast<int>(items.size()); ++col) {
                const int index = rowStart + col;
                const ItemEntry item = items[static_cast<size_t>(index)];
                addWindowedCard(mom::layout::margin() + (cardW + gap) * static_cast<double>(col), y, cardW, cardH,
                    [this, item, index, cardW, accent]() {
                        return buildBuyGuaCard(item, index, cardW, accent);
                    });
            }
            y += cardH + gap;
        }
        addDiscoverPager(y, usable, "已加载全部");
    }

    // ── LTX 专区（对齐 LTXSection.swift：双列网格卡片 + 右上「…」更多菜单） ─────────────────────
    void closeLtxMenu() {
        ltxMenuOpen = false;
        if (ltxMenuPanel) { ltxMenuPanel->removeFromSuperview(); ltxMenuPanel.reset(); }
        hideOverlay(ltxMenuOverlay);
    }

    void openLtxMenu() {
        ltxMenuOpen = true;
        showOverlay(ltxMenuOverlay);
        rebuildLtxMenu();
    }

    void rebuildLtxMenu() {
        if (!ltxMenuOpen || !ltxMenuOverlay) return;
        if (ltxMenuPanel) { ltxMenuPanel->removeFromSuperview(); ltxMenuPanel.reset(); }
        showOverlay(ltxMenuOverlay);
        ltxMenuOverlay->setFrame({0.0, 0.0, lastWidth, lastHeight});
        if (ltxMenuDim) ltxMenuDim->setFrame({0.0, 0.0, lastWidth, lastHeight});
        const double menuW = std::min(lastWidth - 32.0, 236.0);
        const double rowH = 48.0;
        const double titleH = 34.0;
        const double height = titleH + rowH * 4.0 + 8.0;
        const double x = std::max(16.0, lastWidth - 16.0 - menuW);
        const double y = insets.top + 48.0;
        auto panel = makePageGlassCard(18.0, true);
        ltxMenuPanel = panel;
        panel->setFrame({x, y, menuW, height});
        auto title = makeLabel("LTX 专区", 12.0, FontWeight::Semibold, Color::secondaryLabel(), 1);
        title->setFrame({16.0, 9.0, menuW - 32.0, 18.0});
        panel->contentView()->addSubview(title);
        struct RowSpec { const char *title; const char *action; IconName icon; };
        const std::vector<RowSpec> rows = {
            {"过门", "gate", IconName::Key},
            {"刷新", "refresh", IconName::Sync},
            {"刷新封面列表", "ltxCoverRefresh", IconName::Photo},
            {"导出", "ltxExport", IconName::Share},
        };
        double cy = 4.0 + titleH;
        for (const auto &spec : rows) {
            auto row = std::make_shared<View>();
            row->setBackgroundColor(Color());
            row->setFrame({0.0, cy, menuW, rowH});
            auto icon = makeIconView(spec.icon, 17.0, Color::label());
            icon->setFrame({16.0, (rowH - 17.0) / 2.0, 17.0, 17.0});
            row->addSubview(icon);
            auto text = makeLabel(spec.title, 15.0, FontWeight::Regular, Color::label(), 1);
            text->setFrame({44.0, (rowH - 20.0) / 2.0, menuW - 60.0, 20.0});
            row->addSubview(text);
            const std::string action = spec.action;
            attachTap(row, [this, action]() {
                deferOnOwner(*owner, [this, action]() {
                    closeLtxMenu();
                    if (emit) emit(action);
                });
            });
            panel->contentView()->addSubview(row);
            cy += rowH;
        }
        ltxMenuOverlay->addSubview(panel);
    }

    std::shared_ptr<VisualEffectView> buildLtxCard(const ItemEntry &item, int index, double cardW, double cardH, uint32_t accent) {
        const auto card = makePageGlassCard(18.0, true);
        card->setFrame({0.0, 0.0, cardW, cardH});
        const double coverH = cardW / 1.5; // LTXSection: fixedAspectRatio 3:2
        const double pad = 8.0;
        const double coverW = cardW - pad * 2.0;
        const auto cover = makeCoverView(item.coverPath, accent, coverW, coverH, IconName::Video);
        cover->setFrame({pad, pad, coverW, coverH});
        card->contentView()->addSubview(cover);
        if (!item.badge.empty()) {
            // 4K 徽标：封面右上角（size >= 4_900_000_000）
            const double badgeW = 14.0 + static_cast<double>(item.badge.size()) * 8.0;
            const double badgeH = 20.0;
            const auto badge = makePageBadgeView(10.0, false);
            badge->setFrame({pad + coverW - badgeW - 6.0, pad + 6.0, badgeW, badgeH});
            auto badgeText = makeLabel(item.badge, 10.5, FontWeight::Bold, Color::label(), 1);
            badgeText->setFrame({7.0, 3.0, badgeW - 10.0, 14.0});
            badge->addSubview(badgeText);
            card->contentView()->addSubview(badge);
        }
        double cy = pad + coverH + 8.0;
        if (!item.tags.empty()) {
            auto tags = makeLabel(item.tags, 10.5, FontWeight::Medium, Color::label(), 1);
            tags->setFrame({pad, cy, coverW, 16.0});
            card->contentView()->addSubview(tags);
        }
        cy += 20.0;
        auto title = makeLabel(item.title, 13.0, FontWeight::Semibold, Color::label(), 2);
        title->setFrame({pad, cy, coverW, 38.0});
        card->contentView()->addSubview(title);
        auto sub = makeLabel(item.subtitle, 11.0, FontWeight::Regular, Color::secondaryLabel(), 1);
        sub->setFrame({pad, cardH - 24.0, coverW, 16.0});
        card->contentView()->addSubview(sub);
        attachCardTap(card, [this, index]() { if (emit) emit("card|" + std::to_string(index)); });
        return card;
    }

    void addLtxHeader(double &y, double width, double usable) {
        // 第六十一轮审查修复：LTX 专区头部对齐内容可用区，返回/更多按钮 >=44pt，标题与副标题按系统字号算高。
        const double margin = mom::layout::margin();
        const double usableRight = margin + usable;
        const double navSide = mom::layout::controlHeight(36.0);
        const double moreSide = mom::layout::controlHeight(40.0);
        const double navIcon = std::min(navSide - 14.0, mom::layout::visual(17.0));
        const auto back = makeBackButton();
        back->setFrame({margin, y, navSide, navSide});
        back->contentView()->subviews().back()->setFrame({(navSide - navIcon) * 0.5, (navSide - navIcon) * 0.5, navIcon, navIcon});
        content->addSubview(back);
        const double titleX = margin + navSide + 10.0;
        const double moreX = usableRight - moreSide;
        const double textRight = moreX - 8.0;
        const double titleH = mom::design::scaledLineHeight(28.0);
        const double subH = mom::design::scaledLineHeight(11.5);
        const double countH = mom::design::scaledLineHeight(14.5);
        const double titleW = std::max(80.0, std::min(mom::layout::visual(136.0), std::max(80.0, textRight - titleX) * 0.62));
        const double titleTop = y + std::max(0.0, (navSide - titleH - subH) * 0.5);
        auto title = makeLabel("LTX专区", 28.0, FontWeight::Bold, Color::label(), 1);
        title->setFrame({titleX, titleTop, titleW, titleH});
        content->addSubview(title);
        if (!totalLabel.empty()) {
            const double countX = titleX + titleW + 8.0;
            const double countW = std::max(0.0, textRight - countX);
            if (countW >= 40.0) {
                auto count = makeLabel(totalLabel, 14.5, FontWeight::Semibold, Color::secondaryLabel(), 1);
                count->setFrame({countX, titleTop + (titleH - countH) * 0.5, countW, countH});
                content->addSubview(count);
            }
        }
        auto sub = makeLabel("每次进入自动检查最新目录", 11.5, FontWeight::Regular, Color::secondaryLabel(), 1);
        sub->setFrame({titleX, titleTop + titleH, std::max(80.0, textRight - titleX), subH});
        content->addSubview(sub);
        const auto more = makePageGlassCard(20.0, true);
        more->setFrame({moreX, y, moreSide, moreSide});
        auto dots = makeLabel("•••", 16.0, FontWeight::Bold, Color::label(), 1);
        dots->setTextAlignment(uiui::TextAlignment::Center);
        dots->setFrame({0.0, (moreSide - 20.0) * 0.5, moreSide, 20.0});
        more->contentView()->addSubview(dots);
        attachTap(more, [this]() { if (ltxMenuOpen) closeLtxMenu(); else openLtxMenu(); });
        content->addSubview(more);
        y += std::max({navSide, titleH + subH}) + 10.0;
    }

    void addWindowedCard(double x, double top, double width, double height,
                         std::function<std::shared_ptr<View>()> build) {
        auto host = std::make_shared<View>();
        host->setBackgroundColor(Color());
        host->setFrame({x, top, width, height});
        content->addSubview(host);
        CardWindowSlot slot;
        slot.host = std::move(host);
        slot.top = top;
        slot.height = height;
        slot.build = std::move(build);
        cardSlots.push_back(std::move(slot));
    }

    void mountCardSlot(CardWindowSlot &slot) {
        if (slot.mounted || !slot.host) return;
        if (!slot.card && slot.build) {
            slot.card = slot.build();
            if (!slot.card) return;
            ++cardCacheCount;
        }
        if (!slot.card) return;
        const auto hostFrame = slot.host->bounds();
        slot.card->setFrame({0.0, 0.0, hostFrame.size.width, hostFrame.size.height});
        slot.host->addSubview(slot.card);
        slot.mounted = true;
        slot.cacheStamp = ++cardCacheClock;
    }

    void unmountCardSlot(CardWindowSlot &slot) {
        if (!slot.mounted) return;
        // 第五十一轮：只摘离不销毁，保留已构建卡片供回滚复用；同时把常驻缓存限制在 16 张，
        // 防止长列表滑到底后把 60 张封面/文字视图长期留在内存。
        if (slot.card && slot.host && slot.card->superview().get() == slot.host.get()) {
            slot.card->removeFromSuperview();
        }
        slot.mounted = false;
        slot.cacheStamp = ++cardCacheClock;
        while (cardCacheCount > kMaxCachedCards) {
            CardWindowSlot *oldest = nullptr;
            for (auto &other : cardSlots) {
                if (&other == &slot || other.mounted || !other.card) continue;
                if (!oldest || other.cacheStamp < oldest->cacheStamp) oldest = &other;
            }
            if (!oldest) break;
            oldest->card.reset();
            --cardCacheCount;
        }
    }

    // 视口上下各 0.10 屏内才真实挂载卡片；空槽位只用 1 个透明 View 维持滚动高度。
    // 第五十一轮把过大的 0.35 屏预挂载余量收紧：日志中 LTX 一次滚动静止窗口 18~19 个玻璃背板
    // 捕获（31~43Mpx），其中约一半卡片仍在视口外却参与每帧背板捕获/滤镜；收紧后只保留约半行余量。
    void syncCardWindow() {
        if (!scroll || !built || stage != "module" || cardSlots.empty()) return;
        const double viewport = std::max(320.0, scroll->bounds().size.height);
        const double maxOffset = std::max(0.0, contentHeight - viewport);
        const double offset = std::max(0.0, std::min(scroll->contentOffset().y, maxOffset));
        const double margin = viewport * 0.10;
        const double low = offset - margin;
        const double high = offset + viewport + margin;
        for (auto &slot : cardSlots) {
            const bool want = slot.top + slot.height >= low && slot.top <= high;
            if (want && !slot.mounted) {
                mountCardSlot(slot);
            } else if (!want && slot.mounted) {
                unmountCardSlot(slot);
            }
        }
        // 挂载/摘离直接挂到已有 frame 的 host 上，不再排队额外 owner layout，避免每次窗口变化
        // 多一次整页 UI_UPDATE_LAYOUT（日志中 upd=17.9ms 与 lrc=2 叠加）。
    }

    void scheduleCardWindowSync() {
        if (cardWindowSyncPending || !owner) return;
        if (stage != "module" || cardSlots.empty()) return;
        cardWindowSyncPending = true;
        deferOnOwner(*owner, [this]() {
            cardWindowSyncPending = false;
            syncCardWindow();
        });
    }

    void rebuildLtxModule(double width, double usable, double &y) {
        addLtxHeader(y, width, usable);
        const uint32_t accent = accentForModule(selectedId);
        // 第六十六轮：按用户要求移除 LTX 专区头部过门提示与过门会话两张卡片；
        // 过门入口仍保留在右上「…」菜单与错误态「手动过门」按钮中。
        // 搜索栏
        auto searchBar = makeSearchBar(
            usable, "搜索「LTX专区」…",
            [this]() { if (emit) emit("searchBegin"); },
            [this]() { if (emit) emit("searchClear"); },
            query
        );
        searchBar->setFrame({mom::layout::margin(), y, usable, 44.0});
        rememberSearchBarView(searchBar);
        content->addSubview(searchBar);
        y += 44.0 + 10.0;
        const std::string status = refreshing ? "正在刷新…" : (syncing ? "正在检查更新…" : syncSummary);
        if (!status.empty()) {
            auto statusLabel = makeLabel(status, 11.0, FontWeight::Regular, Color::systemBlue(), 2);
            const double statusH = std::min(measuredHeight(statusLabel, usable - 8.0), 32.0);
            statusLabel->setFrame({mom::layout::margin() + 4.0, y, usable - 8.0, statusH});
            content->addSubview(statusLabel);
            y += statusH + 8.0;
        }
        if (loading && items.empty()) addLoadingCard(y, usable, "正在加载 LTX 专区…");
        if (!error.empty()) {
            addInfoCard(y, usable, error);
            // 对齐 Swift LTX 错误态：并排「重试」(primary) +「手动过门」(secondary)。
            const double bw = moduleGateHost.empty() ? 140.0 : std::min(148.0, (usable - 8.0) / 2.0);
            const auto retry = makePillButton("重试", IconName::Sync, bw, 40.0, [this]() { if (emit) emit("retry"); });
            retry->setFrame({mom::layout::margin(), y, bw, 40.0});
            content->addSubview(retry);
            if (!moduleGateHost.empty()) {
                const auto gateButton = makePillButton("手动过门", IconName::Key, bw, 40.0, [this]() { if (emit) emit("gate"); });
                gateButton->setFrame({mom::layout::margin() + bw + 8.0, y, bw, 40.0});
                content->addSubview(gateButton);
            }
            y += 40.0 + 12.0;
        }
        constexpr double kGap = 12.0;
        const double cardW = std::max(120.0, (usable - kGap) / 2.0);
        const double coverH = cardW / 1.5;
        const double cardH = 8.0 + coverH + 8.0 + 20.0 + 38.0 + 26.0;
        for (int rowStart = 0; rowStart < static_cast<int>(items.size()); rowStart += 2) {
            for (int col = 0; col < 2 && rowStart + col < static_cast<int>(items.size()); ++col) {
                const int index = rowStart + col;
                const ItemEntry item = items[static_cast<size_t>(index)];
                addWindowedCard(mom::layout::margin() + col * (cardW + kGap), y, cardW, cardH,
                    [this, item, index, cardW, cardH, accent]() {
                        return buildLtxCard(item, index, cardW, cardH, accent);
                    });
            }
            y += cardH + kGap;
        }
        if (hasMore) {
            const auto more = makePillButton(loadingMore ? "加载中…" : "加载更多", IconName::ArrowDownCircle, 160.0, 42.0,
                                             [this]() { if (emit) emit("more"); });
            const double buttonW = std::min(usable, 180.0);
            more->setFrame({mom::layout::margin() + (usable - buttonW) / 2.0, y, buttonW, 42.0});
            content->addSubview(more);
            y += 42.0 + 12.0;
        } else if (!items.empty() && !loadingMore) {
            auto end = makeLabel(query.empty() ? "已加载全部" : "搜索仅显示前 200 条", 11.5, FontWeight::Regular, Color::tertiaryLabel(), 1);
            end->setFrame({mom::layout::margin(), y, usable, 18.0});
            content->addSubview(end);
            y += 18.0 + 10.0;
        }
    }

    void rebuildList(double width, double usable, double &y) {
        auto title = makeLabel("发现", 34.0, FontWeight::Bold, Color::label(), 1);
        const double titleH = mom::design::scaledLineHeight(34.0);
        title->setFrame({mom::layout::margin(), y, usable, titleH});
        content->addSubview(title);
        y += titleH + 12.0;
        if (!notice.empty()) addInfoCard(y, usable, notice);
        const std::vector<std::tuple<std::string, std::string, std::string>> modules = {
            {"one", "视频时间线", "ONE 模块 · 全部分类"},
            {"huangguo", "黄果短剧", "分类 · 排行 · 专题 · 线路"},
            {"jav", "JAV", "JavRanking · JavPlayPro · JavDay · Jable"},
            {"ltxSelect", "LTX精选", "javcosmos · 日/周/销量榜 · 磁力 / ed2k · 源站 HLS"},
            {"ltx", "LTX专区", "ltxlib · 磁力 / ed2k · PikPak 秒播"},
            {"buygua", "买瓜", "51吃瓜 · 图文 · 视频"},
        };
        for (const auto &module : modules) {
            const auto card = buildModuleCard(std::get<0>(module), std::get<1>(module), std::get<2>(module),
                                              std::get<0>(module) == selectedId, usable);
            card->setFrame({mom::layout::margin(), y, usable, 96.0});
            content->addSubview(card);
            y += 96.0 + 16.0;
        }
    }

    // ── LTX精选（对齐 iOS MOMLTXSelect：五榜 + 源站详情 + 源站 HLS 秒播） ─────────────────────
    std::shared_ptr<VisualEffectView> buildLtxSelectCard(const ItemEntry &item, int index, double cardW, uint32_t accent) {
        constexpr double pad = 8.0;
        const double coverW = std::max(40.0, cardW - pad * 2.0);
        const double coverH = coverW * 2.0 / 3.0;
        const double tagH = item.tags.empty() ? 0.0 : 16.0;
        const double titleH = 36.0;
        const double subH = item.subtitle.empty() ? 0.0 : 15.0;
        const double cardH = pad + coverH + 7.0 + tagH + 3.0 + titleH + (subH > 0.0 ? 3.0 + subH : 0.0) + pad;
        itemCardHeight = cardH;
        const auto card = makePageGlassCard(16.0, true);
        card->setFrame({0.0, 0.0, cardW, cardH});
        const auto cover = makeCoverView(item.coverPath, accent, coverW, coverH, IconName::Bolt);
        cover->setFrame({pad, pad, coverW, coverH});
        card->contentView()->addSubview(cover);
        const std::string rankText = !item.badge.empty() ? item.badge : ("#" + std::to_string(index + 1));
        const double badgeW = std::min(54.0, 16.0 + static_cast<double>(rankText.size()) * 8.0);
        const auto badge = makePageBadgeView(10.0, false);
        badge->setFrame({pad + 6.0, pad + 6.0, badgeW, 22.0});
        auto rankLabel = makeLabel(rankText, 10.5, FontWeight::Bold, Color::label(), 1);
        rankLabel->setTextAlignment(uiui::TextAlignment::Center);
        rankLabel->setFrame({0.0, 3.0, badgeW, 16.0});
        badge->addSubview(rankLabel);
        card->contentView()->addSubview(badge);
        double cy = pad + coverH + 7.0;
        if (!item.tags.empty()) {
            auto tags = makeLabel(item.tags, 10.5, FontWeight::Semibold, Color::label(), 1);
            tags->setFrame({pad, cy, coverW, 15.0});
            card->contentView()->addSubview(tags);
            cy += tagH + 3.0;
        }
        auto title = makeLabel(item.title, 12.5, FontWeight::Semibold, Color::label(), 2);
        title->setFrame({pad, cy, coverW, titleH});
        card->contentView()->addSubview(title);
        cy += titleH + 3.0;
        if (!item.subtitle.empty()) {
            auto sub = makeLabel(item.subtitle, 10.5, FontWeight::Regular, Color::secondaryLabel(), 1);
            sub->setFrame({pad, cy, coverW, 15.0});
            card->contentView()->addSubview(sub);
        }
        attachCardTap(card, [this, index]() { if (emit) emit("card|" + std::to_string(index)); });
        return card;
    }

    void rebuildLtxSelectModule(double width, double usable, double &y) {
        addHeader(y, usable, moduleTitle.empty() ? "LTX精选" : moduleTitle,
                  moduleSubtitle.empty() ? "javcosmos · 源站详情与源站 HLS 秒播" : moduleSubtitle, true);
        const uint32_t accent = accentForModule("ltxSelect");
        if (!notice.empty()) addInfoCard(y, usable, notice);
        addDiscoverSearchBar(y, usable, "搜索「LTX精选」番号 / 标题 / 演员…");

        // 互斥分类：3 列网格（最近加入 / 评分最高 / 日热度榜 / 周热度榜 / 销量榜）。
        if (!categories.empty()) {
            const double gap = 8.0;
            const double chipW = std::max(64.0, (usable - gap * 2.0) / 3.0);
            const double chipH = 36.0;
            for (int i = 0; i < static_cast<int>(categories.size()); ++i) {
                const auto &category = categories[static_cast<size_t>(i)];
                const int column = i % 3;
                const int row = i / 3;
                const bool selected = category.id == selectedCategoryId;
                const auto chip = makePillButton(category.label, IconName::Sparkles, chipW, chipH,
                                                 [this, i]() { if (emit) emit("category|" + std::to_string(i)); },
                                                 selected);
                chip->setFrame({mom::layout::margin() + column * (chipW + gap), y + row * (chipH + gap), chipW, chipH});
                content->addSubview(chip);
            }
            const int rows = (static_cast<int>(categories.size()) + 2) / 3;
            y += rows * (chipH + gap) + 4.0;
        }
        if (!totalLabel.empty()) {
            auto summary = makeLabel(totalLabel, 11.5, FontWeight::Medium, Color::secondaryLabel(), 1);
            summary->setFrame({mom::layout::margin() + 4.0, y, usable - 8.0, 16.0});
            content->addSubview(summary);
            y += 22.0;
        }
        if (loading && items.empty()) {
            addLoadingCard(y, usable, "正在加载「" + (moduleTitle.empty() ? "LTX精选" : moduleTitle) + "」…");
        }
        if (!error.empty()) {
            addInfoCard(y, usable, error);
            const auto retry = makePillButton("重试", IconName::Sync, 120.0, 40.0, [this]() { if (emit) emit("retry"); });
            retry->setFrame({mom::layout::margin(), y, 120.0, 40.0});
            content->addSubview(retry);
            y += 40.0 + 12.0;
        }
        if (!loading && error.empty() && items.empty()) {
            addInfoCard(y, usable, "当前分类暂无作品；可切换其它榜单或点右上角刷新。");
        }
        if (!items.empty()) {
            const double gap = 10.0;
            const double cardW = std::max(120.0, (usable - gap) / 2.0);
            const double coverW = cardW - 16.0;
            const double coverH = coverW * 2.0 / 3.0;
            const double cardH = 8.0 + coverH + 7.0 + 16.0 + 3.0 + 36.0 + 3.0 + 15.0 + 8.0;
            double rowTop = y;
            for (int i = 0; i < static_cast<int>(items.size()); ++i) {
                const int column = i % 2;
                const ItemEntry item = items[static_cast<size_t>(i)];
                addWindowedCard(mom::layout::margin() + column * (cardW + gap), rowTop, cardW, cardH,
                    [this, item, i, cardW, accent]() {
                        return buildLtxSelectCard(item, i, cardW, accent);
                    });
                if (column == 1 || i == static_cast<int>(items.size()) - 1) rowTop += cardH + gap;
            }
            y = rowTop;
        }
        if (!items.empty() && !hasMore && !loadingMore) {
            auto end = makeLabel("已加载全部 " + std::to_string(items.size()) + " 部", 11.5,
                                 FontWeight::Regular, Color::tertiaryLabel(), 1);
            end->setFrame({mom::layout::margin(), y, usable, 18.0});
            content->addSubview(end);
            y += 18.0 + 10.0;
        }
    }

    void rebuildModule(double width, double usable, double &y) {
        if (selectedId == "ltxSelect") { rebuildLtxSelectModule(width, usable, y); return; }
        if (selectedId == "ltx") { rebuildLtxModule(width, usable, y); return; }
        if (selectedId == "one") { rebuildOneModule(width, usable, y); return; }
        if (selectedId == "huangguo") { rebuildHuangguoModule(width, usable, y); return; }
        if (selectedId == "jav") { rebuildJavModule(width, usable, y); return; }
        if (selectedId == "buygua") { rebuildBuyGuaModule(width, usable, y); return; }
        addHeader(y, usable, moduleTitle.empty() ? "发现" : moduleTitle, moduleSubtitle, true);
        const uint32_t accent = accentForModule(selectedId);
        if (!notice.empty()) addInfoCard(y, usable, notice);
        if (!moduleGateHost.empty() && gatePhase != "ready") {
            const auto card = buildGateCard(usable);
            card->setFrame({mom::layout::margin(), y, usable, gateCardHeight});
            content->addSubview(card);
            y += gateCardHeight + 12.0;
        }
        // 第七十七轮：统一走 momui::SearchBarView 液态玻璃搜索栏（实时原地更新文本）。
        const std::string searchPlaceholder = "搜索「" + (moduleTitle.empty() ? "内容" : moduleTitle) + "」…";
        auto searchBar = makeSearchBar(
            usable, searchPlaceholder,
            [this]() { if (emit) emit("searchBegin"); },
            [this]() { if (emit) emit("searchClear"); },
            query
        );
        searchBar->setFrame({mom::layout::margin(), y, usable, 44.0});
        rememberSearchBarView(searchBar);
        content->addSubview(searchBar);
        y += 44.0 + 10.0;
        // 分类胶囊：自动换行。
        if (!categories.empty()) {
            double cursorX = mom::layout::margin();
            double cursorY = y;
            const double chipH = 34.0;
            for (int i = 0; i < static_cast<int>(categories.size()); ++i) {
                const auto &category = categories[static_cast<size_t>(i)];
                const double chipW = std::min(usable, 34.0 + static_cast<double>(category.label.size()) * 14.0);
                if (cursorX + chipW > mom::layout::margin() + usable + 1.0) {
                    cursorX = mom::layout::margin();
                    cursorY += chipH + 8.0;
                }
                const auto chip = makePillButton(category.label, IconName::Sparkles, chipW, chipH,
                                                 [this, i]() { if (emit) emit("category|" + std::to_string(i)); },
                                                 category.id == selectedCategoryId);
                chip->setFrame({cursorX, cursorY, chipW, chipH});
                content->addSubview(chip);
                cursorX += chipW + 8.0;
            }
            y = cursorY + chipH + 12.0;
        }
        if (!totalLabel.empty()) {
            auto summary = makeLabel(totalLabel, 11.5, FontWeight::Medium, Color::secondaryLabel(), 1);
            summary->setFrame({mom::layout::margin() + 4.0, y, usable - 8.0, 16.0});
            content->addSubview(summary);
            y += 22.0;
        }
        if (!syncSummary.empty()) {
            auto syncLabel = makeLabel(syncSummary, 11.0, FontWeight::Regular, Color::systemBlue(), 2);
            const double syncH = std::min(measuredHeight(syncLabel, usable - 8.0), 34.0);
            syncLabel->setFrame({mom::layout::margin() + 4.0, y, usable - 8.0, syncH});
            content->addSubview(syncLabel);
            y += syncH + 8.0;
        }
        if (loading && items.empty()) {
            addLoadingCard(y, usable, "正在加载「" + moduleTitle + "」…");
        }
        if (!error.empty()) {
            addInfoCard(y, usable, error);
            const auto retry = makePillButton("重试", IconName::Sync, 120.0, 40.0, [this]() { if (emit) emit("retry"); });
            retry->setFrame({mom::layout::margin(), y, 120.0, 40.0});
            content->addSubview(retry);
            y += 40.0 + 12.0;
        }
        for (int i = 0; i < static_cast<int>(items.size()); ++i) {
            const ItemEntry item = items[static_cast<size_t>(i)];
            addWindowedCard(mom::layout::margin(), y, usable, 108.0,
                [this, item, i, usable, accent]() {
                    return buildItemCard(item, i, usable, accent);
                });
            y += 108.0 + 10.0;
        }
        if (hasMore) {
            const auto more = makePillButton(loadingMore ? "加载中…" : "加载更多", IconName::ArrowDownCircle, 160.0, 42.0,
                                             [this]() { if (emit) emit("more"); });
            const double buttonW = std::min(usable, 180.0);
            more->setFrame({mom::layout::margin() + (usable - buttonW) / 2.0, y, buttonW, 42.0});
            content->addSubview(more);
            y += 42.0 + 12.0;
        } else if (!items.empty() && !loadingMore) {
            auto end = makeLabel("已加载全部", 11.5, FontWeight::Regular, Color::tertiaryLabel(), 1);
            end->setFrame({mom::layout::margin(), y, usable, 18.0});
            content->addSubview(end);
            y += 18.0 + 10.0;
        }
    }

    void openOneLineMenu() {
        std::vector<FilterMenuRow> rows;
        const bool autoSelected = oneDetail.lineIndex < 0;
        rows.push_back({"自动选择线路", "oneDetailAutoLine", autoSelected});
        for (int i = 0; i < static_cast<int>(oneDetail.lines.size()); ++i) {
            const auto &line = oneDetail.lines[static_cast<size_t>(i)];
            std::string label = "线路 " + std::to_string(i + 1) + " · " + line.label;
            if (line.latency >= 0) label += " · " + std::to_string(line.latency) + " ms";
            rows.push_back({label, "oneDetailLine|" + std::to_string(i), oneDetail.lineIndex == i});
        }
        openFilterMenu("选择线路", std::move(rows));
    }

    std::shared_ptr<VisualEffectView> makeIconGlassButton(flashui::IconName icon, double side,
                                                          std::function<void()> onTap, Color tint = Color::label()) {
        auto button = makePageGlassCard(side * 0.5, true);
        auto iconView = std::make_shared<ImageView>(flashui::iconImage(icon));
        iconView->setContentGravity(ipr::ContentGravity::ResizeAspect);
        iconView->setTintColor(tint);
        iconView->setUserInteractionEnabled(false);
        const double glyph = std::min(20.0, side * 0.46);
        iconView->setFrame({(side - glyph) / 2.0, (side - glyph) / 2.0, glyph, glyph});
        button->contentView()->addSubview(iconView);
        if (onTap) attachTap(button, std::move(onTap));
        return button;
    }

    void rebuildOneDetail(double width, double usable, double &y) {
        (void)width;
        addHeader(y, usable, "ONE 详情", "发现 / ONE", true);
        if (!oneDetailError.empty() && !oneDetail.present) {
            addInfoCard(y, usable, oneDetailError);
            auto retry = makePillButton("重新加载", IconName::Sync, 160.0, 40.0, [this]() { if (emit) emit("retry"); });
            retry->setFrame({mom::layout::margin() + std::max(0.0, (usable - 160.0) / 2.0), y, 160.0, 40.0});
            content->addSubview(retry);
            y += 52.0;
            return;
        }
        if (oneDetailLoading && !oneDetail.present) {
            addInfoCard(y, usable, "正在加载 ONE 详情…");
            return;
        }
        if (!oneDetail.present) {
            addInfoCard(y, usable, "尚未加载详情");
            return;
        }
        const uint32_t accent = 0x6E7BC8;
        // 线路与测速胶囊放详情右上角（Swift topUtilityRow，112pt 宽双段玻璃胶囊）
        {
            const double lineW = 112.0;
            const auto lineCard = makePageGlassCard(24.0, true);
            lineCard->setFrame({mom::layout::margin() + usable - lineW, y, lineW, 48.0});
            const double halfCard = lineW / 2.0;
            auto lineIcon = makeIconView(oneDetail.testingLines ? IconName::Timer : IconName::ArrowLeftRight,
                                         16.0, Color::label());
            lineIcon->setFrame({(halfCard - 16.0) / 2.0, 16.0, 16.0, 16.0});
            lineCard->contentView()->addSubview(lineIcon);
            auto speedIcon = makeIconView(IconName::Speedometer, 16.0,
                                          oneDetail.testingLines ? mom::design::adaptiveAccent(accent) : Color::label());
            speedIcon->setFrame({halfCard + (halfCard - 16.0) / 2.0, 16.0, 16.0, 16.0});
            lineCard->contentView()->addSubview(speedIcon);
            auto divider = std::make_shared<View>();
            divider->setBackgroundColor(Color::label().withAlphaComponent(0.16f));
            divider->setFrame({halfCard, 14.0, 1.0, 20.0});
            divider->setUserInteractionEnabled(false);
            lineCard->contentView()->addSubview(divider);
            auto lineHit = std::make_shared<View>();
            lineHit->setBackgroundColor(Color());
            lineHit->setFrame({0.0, 0.0, halfCard, 48.0});
            attachTap(lineHit, [this]() { deferOnOwner(*owner, [this]() { openOneLineMenu(); }); });
            lineCard->contentView()->addSubview(lineHit);
            auto speedHit = std::make_shared<View>();
            speedHit->setBackgroundColor(Color());
            speedHit->setFrame({halfCard, 0.0, halfCard, 48.0});
            if (!oneDetail.testingLines && !oneDetail.lines.empty()) {
                attachTap(speedHit, [this]() { if (emit) emit("oneDetailTestLines"); });
            }
            lineCard->contentView()->addSubview(speedHit);
            content->addSubview(lineCard);
            y += 48.0 + 10.0;
        }
        // 16:9 封面 + 时长角标
        const double coverW = usable;
        const double coverH = coverW * 9.0 / 16.0;
        const auto cover = makeCoverView(oneDetail.coverPath, accent, coverW, coverH, IconName::Video);
        cover->setFrame({mom::layout::margin(), y, coverW, coverH});
        content->addSubview(cover);
        if (!oneDetail.videoLength.empty()) {
            auto badge = makePageGlassCard(11.0, false);
            const double badgeW = std::max(54.0, 18.0 + static_cast<double>(oneDetail.videoLength.size()) * 7.5);
            badge->setFrame({mom::layout::margin() + coverW - badgeW - 10.0, y + coverH - 34.0, badgeW, 24.0});
            auto badgeLabel = makeLabel(oneDetail.videoLength, 11.5, FontWeight::Semibold, Color::white(), 1);
            badgeLabel->setFrame({0.0, 3.5, badgeW, 17.0});
            badgeLabel->setTextAlignment(uiui::TextAlignment::Center);
            badge->contentView()->addSubview(badgeLabel);
            content->addSubview(badge);
        }
        y += coverH + 12.0;

        auto title = makeLabel(oneDetail.title, 20.0, FontWeight::Bold, Color::label(), 4);
        const double titleH = std::min(measuredHeight(title, usable - 8.0), 108.0);
        title->setFrame({mom::layout::margin() + 4.0, y, usable - 8.0, titleH});
        content->addSubview(title);
        y += titleH + 6.0;

        std::string metaText;
        if (!oneDetail.day.empty()) metaText = oneDetail.day;
        if (!oneDetail.author.empty()) metaText += (metaText.empty() ? "" : " · ") + oneDetail.author;
        if (!metaText.empty()) {
            auto meta = makeLabel(metaText, 12.5, FontWeight::Medium, Color::secondaryLabel(), 2);
            const double metaH = std::min(measuredHeight(meta, usable - 8.0), 40.0);
            meta->setFrame({mom::layout::margin() + 4.0, y, usable - 8.0, metaH});
            content->addSubview(meta);
            y += metaH + 4.0;
        }
        const std::string statsText = "观看 " + oneDetail.views + " · 喜欢 " + oneDetail.likes +
            " · 收藏 " + oneDetail.collections + " · 评论 " + oneDetail.replies;
        auto stats = makeLabel(statsText, 12.0, FontWeight::Regular, Color::secondaryLabel(), 1);
        stats->setFrame({mom::layout::margin() + 4.0, y, usable - 8.0, 18.0});
        content->addSubview(stats);
        y += 18.0 + 10.0;

        if (!oneDetail.desc.empty()) {
            const double textW = usable - 32.0;
            auto header = makeLabel("简介", 14.0, FontWeight::Bold, Color::label(), 1);
            header->setFrame({16.0, 13.0, textW, 19.0});
            auto body = makeLabel(oneDetail.desc, 13.0, FontWeight::Regular, Color::secondaryLabel(), 0);
            const double bodyH = std::min(measuredHeight(body, textW), 320.0);
            const double cardH = 42.0 + bodyH + 14.0;
            const auto card = makePageGlassCard(20.0, false);
            card->contentView()->addSubview(header);
            body->setFrame({16.0, 40.0, textW, bodyH});
            card->contentView()->addSubview(body);
            card->setFrame({mom::layout::margin(), y, usable, cardH});
            content->addSubview(card);
            y += cardH + 12.0;
        }

        // 播放按钮（2/3） + 喜欢 / 下载（1/3，各一个液态玻璃圆角钮）
        const double gap = 8.0;
        const double playW = (usable - gap) * 2.0 / 3.0;
        const double groupW = usable - gap - playW;
        const double halfW = groupW / 2.0;
        std::string playTitle = "播放";
        IconName playIcon = IconName::Play;
        if (onePlayerOpen) {
            playTitle = "播放中";
            playIcon = IconName::Bolt;
        } else if (onePlayerResumeMs > 1000) {
            const long long secs = onePlayerResumeMs / 1000;
            char clock[32];
            std::snprintf(clock, sizeof(clock), "%02lld:%02lld:%02lld",
                          secs / 3600, (secs % 3600) / 60, secs % 60);
            playTitle = std::string("继续播放 ") + clock;
            playIcon = IconName::Timer;
        } else if (!oneDetail.hasVideo) {
            playTitle = "无视频";
            playIcon = IconName::Play;
        }
        auto playButton = makePillButton(playTitle, playIcon, playW, 48.0,
                                         [this]() { if (emit) emit("oneDetailPlay"); });
        playButton->setFrame({mom::layout::margin(), y, playW, 48.0});
        content->addSubview(playButton);

        // 喜欢 / 下载合并为同一液态玻璃胶囊（Swift likeDownloadGroup：中线分隔、两半各自响应）
        const auto likeDownload = makePageGlassCard(24.0, true);
        likeDownload->setFrame({mom::layout::margin() + playW + gap, y, groupW, 48.0});
        auto likeContent = likeDownload->contentView();
        const Color heartTint = oneDetail.liked ? hexColor(0xFF453A) : Color::label();
        auto heartIcon = std::make_shared<ImageView>(flashui::iconImage(
            oneDetail.liked ? flashui::IconName::HeartFill : flashui::IconName::Heart));
        heartIcon->setContentGravity(ipr::ContentGravity::ResizeAspect);
        heartIcon->setTintColor(heartTint);
        heartIcon->setUserInteractionEnabled(false);
        heartIcon->setFrame({(halfW - 19.0) / 2.0, 14.0, 19.0, 19.0});
        likeContent->addSubview(heartIcon);
        const bool downloadDisabled = oneDetail.mp4Count <= 0 || oneDetail.downloading;
        auto downloadIcon = std::make_shared<ImageView>(flashui::iconImage(flashui::IconName::ArrowDownCircle));
        downloadIcon->setContentGravity(ipr::ContentGravity::ResizeAspect);
        downloadIcon->setTintColor(Color::label());
        downloadIcon->setUserInteractionEnabled(false);
        downloadIcon->setFrame({halfW + (halfW - 19.0) / 2.0, 14.0, 19.0, 19.0});
        likeContent->addSubview(downloadIcon);
        auto divider = std::make_shared<View>();
        divider->setBackgroundColor(Color::label().withAlphaComponent(0.18f));
        divider->setFrame({halfW, 14.0, 1.0, 20.0});
        divider->setUserInteractionEnabled(false);
        likeContent->addSubview(divider);
        auto likeHit = std::make_shared<View>();
        likeHit->setBackgroundColor(Color());
        likeHit->setFrame({0.0, 0.0, halfW, 48.0});
        attachTap(likeHit, [this]() { if (emit) emit("oneDetailLike"); });
        likeContent->addSubview(likeHit);
        auto downloadHit = std::make_shared<View>();
        downloadHit->setBackgroundColor(Color());
        downloadHit->setFrame({halfW, 0.0, halfW, 48.0});
        if (!downloadDisabled) {
            attachTap(downloadHit, [this]() { if (emit) emit("oneDetailDownload"); });
        } else {
            downloadHit->setUserInteractionEnabled(false);
        }
        likeContent->addSubview(downloadHit);
        // 第六十二轮：下载图标保持默认前景色，不再用低透明度压暗（是否可点仍由 downloadHit 控制）。
        (void)downloadDisabled;
        content->addSubview(likeDownload);
        y += 48.0 + 10.0;

        if (!oneDetailMessage.empty()) {
            auto message = makeLabel(oneDetailMessage, 12.0, FontWeight::Medium, Color::label(), 2);
            const double messageH = std::min(measuredHeight(message, usable - 8.0), 40.0);
            message->setFrame({mom::layout::margin() + 4.0, y, usable - 8.0, messageH});
            content->addSubview(message);
            y += messageH + 8.0;
        }

        // 标签：对齐 Swift tagRows（最多前 8 个、最多两行，超出直接截断）
        if (!oneDetail.tags.empty()) {
            const double innerW = usable - 24.0;
            double cursorX = 0.0;
            double cursorY = 12.0;
            int rowCount = 1;
            struct ChipSpec { std::string text; double width; double x; double y; };
            std::vector<ChipSpec> chips;
            const size_t tagLimit = std::min<size_t>(8, oneDetail.tags.size());
            for (size_t ti = 0; ti < tagLimit; ++ti) {
                const auto &tag = oneDetail.tags[ti];
                auto probe = makeLabel(tag, 12.0, FontWeight::Medium, Color::label(), 1);
                const double textW = probe->sizeThatFits(ipr::Size{innerW - 24.0, 24.0}).width;
                const double chipW = std::min(innerW, std::max(46.0, textW + 26.0));
                if (cursorX > 0.0 && cursorX + chipW > innerW) {
                    if (rowCount >= 2) break;
                    rowCount++;
                    cursorX = 0.0;
                    cursorY += 36.0;
                }
                chips.push_back({tag, chipW, cursorX, cursorY});
                cursorX += chipW + 8.0;
            }
            const double cardH = cursorY + 30.0 + 12.0;
            const auto tagCard = makePageGlassCard(18.0, false);
            for (const auto &chip : chips) {
                auto pill = makePageBadgeView(15.0, false);
                pill->setFrame({12.0 + chip.x, chip.y, chip.width, 30.0});
                auto label = makeLabel(chip.text, 12.0, FontWeight::Medium, Color::label(), 1);
                label->setFrame({8.0, 6.0, chip.width - 16.0, 18.0});
                label->setTextAlignment(uiui::TextAlignment::Center);
                pill->addSubview(label);
                tagCard->contentView()->addSubview(pill);
            }
            tagCard->setFrame({mom::layout::margin(), y, usable, cardH});
            content->addSubview(tagCard);
            y += cardH + 12.0;
        }

        // 剧集：对齐 Swift seriesBlock（「全部」打开 OneSeriesSheet；横向 116×78 缩略图前 12 话）
        if (!oneSeriesChapters.empty()) {
            const int totalChapters = static_cast<int>(oneSeriesChapters.size());
            auto header = makeLabel("剧集", 15.0, FontWeight::Bold, Color::label(), 1);
            header->setFrame({mom::layout::margin(), y + 1.0, 44.0, 20.0});
            content->addSubview(header);
            auto countLabel = makeLabel(std::to_string(totalChapters) + " 话", 12.0, FontWeight::Regular,
                                        Color::secondaryLabel(), 1);
            countLabel->setFrame({mom::layout::margin() + 46.0, y + 3.0, 84.0, 18.0});
            content->addSubview(countLabel);
            auto allButton = makePageGlassCard(14.0, true);
            allButton->setFrame({mom::layout::margin() + usable - 70.0, y - 3.0, 70.0, 28.0});
            auto allLabel = makeLabel("全部", 12.0, FontWeight::Semibold, Color::label(), 1);
            allLabel->setFrame({0.0, 5.0, 70.0, 18.0});
            allLabel->setTextAlignment(uiui::TextAlignment::Center);
            allButton->contentView()->addSubview(allLabel);
            attachTap(allButton, [this]() {
                deferOnOwner(*owner, [this]() {
                    oneSheetMode = "series";
                    rebuildOneSheet();
                });
            });
            content->addSubview(allButton);
            y += 32.0;
            const int count = std::min(12, totalChapters);
            const double itemW = 116.0;
            const double gap = 10.0;
            const double railH = 98.0;
            const double totalW = count > 0 ? count * itemW + (count - 1) * gap + 4.0 : usable;
            auto rail = std::make_shared<ScrollView>();
            rail->setFrame({mom::layout::margin(), y, usable, railH});
            rail->setBackgroundColor(Color::clear());
            rail->setShowsVerticalScrollIndicator(false);
            rail->setShowsHorizontalScrollIndicator(false);
            rail->setAlwaysBounceHorizontal(true);
            rail->setClipsToBounds(true);
            auto railContent = std::make_shared<View>();
            railContent->setBackgroundColor(Color::clear());
            railContent->setFrame({0.0, 0.0, std::max(totalW, usable + 1.0), railH});
            for (int i = 0; i < count; ++i) {
                const auto &chapter = oneSeriesChapters[static_cast<size_t>(i)];
                const double cx = i * (itemW + gap);
                auto thumb = makeCoverView(chapter.coverPath, accent, itemW, 78.0, IconName::Video);
                thumb->setFrame({cx, 0.0, itemW, 78.0});
                thumb->setUserInteractionEnabled(true);
                attachTap(thumb, [this, i]() { if (emit) emit("oneDetailChapter|" + std::to_string(i)); });
                railContent->addSubview(thumb);
                const int number = chapter.index > 0 ? chapter.index : i + 1;
                auto cap = makeLabel("第 " + std::to_string(number) + " 话", 11.0, FontWeight::Regular,
                                     Color::label(), 1);
                cap->setFrame({cx, 82.0, itemW, 16.0});
                cap->setTextAlignment(uiui::TextAlignment::Center);
                cap->setUserInteractionEnabled(true);
                attachTap(cap, [this, i]() { if (emit) emit("oneDetailChapter|" + std::to_string(i)); });
                railContent->addSubview(cap);
            }
            rail->addSubview(railContent);
            rail->setContentSize({std::max(totalW, usable + 1.0), railH});
            content->addSubview(rail);
            y += railH + 12.0;
        }

        // 合集：对齐 Swift collectionBlock（「全部」打开 OneCollectionSheet；列表行式卡片前 6 条 + 「还有 N 部」）
        if (!oneCollectionItems.empty()) {
            const int totalItems = static_cast<int>(oneCollectionItems.size());
            auto header = makeLabel("合集", 15.0, FontWeight::Bold, Color::label(), 1);
            header->setFrame({mom::layout::margin(), y + 4.0, 44.0, 20.0});
            content->addSubview(header);
            auto countLabel = makeLabel(std::to_string(totalItems + 1) + " 部", 12.0, FontWeight::Regular,
                                        Color::secondaryLabel(), 1);
            countLabel->setFrame({mom::layout::margin() + 46.0, y + 6.0, 84.0, 18.0});
            content->addSubview(countLabel);
            auto allButton = makePageGlassCard(14.0, true);
            allButton->setFrame({mom::layout::margin() + usable - 70.0, y, 70.0, 28.0});
            auto allLabel = makeLabel("全部", 12.0, FontWeight::Semibold, Color::label(), 1);
            allLabel->setFrame({0.0, 5.0, 70.0, 18.0});
            allLabel->setTextAlignment(uiui::TextAlignment::Center);
            allButton->contentView()->addSubview(allLabel);
            attachTap(allButton, [this]() {
                deferOnOwner(*owner, [this]() {
                    oneSheetMode = "collection";
                    rebuildOneSheet();
                });
            });
            content->addSubview(allButton);
            y += 34.0;
            if (!oneCollectionTitle.empty()) {
                auto collectionName = makeLabel(oneCollectionTitle, 13.5, FontWeight::Semibold, Color::label(), 2);
                const double nameH = std::min(measuredHeight(collectionName, usable - 8.0), 40.0);
                collectionName->setFrame({mom::layout::margin() + 2.0, y, usable - 4.0, nameH});
                content->addSubview(collectionName);
                y += nameH + 8.0;
            }
            const int count = std::min(6, totalItems);
            const double coverW = std::min(128.0, std::max(96.0, usable * 0.36));
            const double rowH = 80.0;
            for (int i = 0; i < count; ++i) {
                const auto &item = oneCollectionItems[static_cast<size_t>(i)];
                const auto row = std::make_shared<View>();
                row->setBackgroundColor(Color::label().withAlphaComponent(0.06f));
                row->layer()->setCornerRadius(14.0);
                row->layer()->setCornerCurve(ipr::CornerCurve::Continuous);
                row->setClipsToBounds(true);
                auto coverView = makeCoverView(item.coverPath, accent, coverW, 72.0, IconName::Photo);
                coverView->setFrame({4.0, 4.0, coverW, 72.0});
                row->addSubview(coverView);
                const double textX = coverW + 12.0;
                const double textW = std::max(80.0, usable - textX - 20.0);
                auto titleLabel = makeLabel(item.title, 13.0, FontWeight::Semibold, Color::label(), 2);
                titleLabel->setFrame({textX, 4.0, textW, 36.0});
                row->addSubview(titleLabel);
                if (!item.summary.empty()) {
                    auto summaryLabel = makeLabel(item.summary, 11.5, FontWeight::Regular, Color::secondaryLabel(), 2);
                    summaryLabel->setFrame({textX, 40.0, textW, 30.0});
                    row->addSubview(summaryLabel);
                }
                auto chevron = makeIconView(IconName::ChevronRight, 12.0, Color::tertiaryLabel());
                chevron->setFrame({usable - 14.0, 8.0, 12.0, 12.0});
                row->addSubview(chevron);
                row->setFrame({mom::layout::margin(), y, usable, 76.0});
                attachTap(row, [this, i]() { if (emit) emit("oneDetailCollection|" + std::to_string(i)); });
                content->addSubview(row);
                y += rowH;
            }
            if (totalItems > 6) {
                auto remain = makeLabel("还有 " + std::to_string(totalItems - 6) + " 部", 11.5,
                                        FontWeight::Regular, Color::secondaryLabel(), 1);
                remain->setFrame({mom::layout::margin() + 2.0, y, usable - 4.0, 16.0});
                content->addSubview(remain);
                y += 20.0;
            }
            y += 6.0;
        }

        // 评论预览：对齐 Swift commentsPreview（玻璃卡片 + 前 4 条 + 「全部」打开 OneCommentsSheet）
        {
            const auto card = makePageGlassCard(20.0, false);
            auto cardContent = card->contentView();
            const double innerW = usable - 32.0;
            auto commentHeader = makeLabel("评论", 15.0, FontWeight::Bold, Color::label(), 1);
            commentHeader->setFrame({16.0, 17.0, 44.0, 20.0});
            cardContent->addSubview(commentHeader);
            auto countLabel = makeLabel(oneDetail.replies.empty() ? std::to_string(oneComments.size()) : oneDetail.replies,
                                        12.0, FontWeight::Regular, Color::secondaryLabel(), 1);
            countLabel->setFrame({62.0, 19.0, 80.0, 18.0});
            cardContent->addSubview(countLabel);
            auto allButton = makePageGlassCard(14.0, true);
            allButton->setFrame({usable - 16.0 - 60.0, 12.0, 60.0, 28.0});
            auto allLabel = makeLabel("全部", 12.0, FontWeight::Semibold, Color::label(), 1);
            allLabel->setFrame({0.0, 5.0, 60.0, 18.0});
            allLabel->setTextAlignment(uiui::TextAlignment::Center);
            allButton->contentView()->addSubview(allLabel);
            attachTap(allButton, [this]() {
                deferOnOwner(*owner, [this]() {
                    oneSheetMode = "comments";
                    rebuildOneSheet();
                });
            });
            cardContent->addSubview(allButton);
            double cy = 54.0;
            if (oneCommentsLoading && oneComments.empty()) {
                auto loadingLabel = makeLabel("正在加载评论…", 12.5, FontWeight::Medium, Color::secondaryLabel(), 1);
                loadingLabel->setFrame({16.0, cy, innerW, 18.0});
                cardContent->addSubview(loadingLabel);
                cy += 28.0;
            } else if (oneComments.empty()) {
                auto emptyLabel = makeLabel("还没有可见评论", 12.5, FontWeight::Regular, Color::secondaryLabel(), 1);
                emptyLabel->setFrame({16.0, cy, innerW, 18.0});
                cardContent->addSubview(emptyLabel);
                cy += 28.0;
            } else {
                const int limit = std::min(4, static_cast<int>(oneComments.size()));
                auto refreshPreview = [this]() { scheduleRebuild(); };
                for (int i = 0; i < limit; ++i) {
                    cy = buildOneCommentRow(*cardContent, oneComments[static_cast<size_t>(i)],
                                            16.0, cy, innerW, refreshPreview);
                }
            }
            const double cardH = cy + 10.0;
            card->setFrame({mom::layout::margin(), y, usable, cardH});
            content->addSubview(card);
            y += cardH;
        }
        y += 4.0;
    }

    // ── 第二十一轮：黄果短剧详情（对齐 HuangguoDetailView.swift）────────────────────────────
    static size_t utf8Chars(const std::string &text) {
        size_t count = 0;
        for (unsigned char c : text) if ((c & 0xC0) != 0x80) ++count;
        return count;
    }

    void rebuildHuangguoDetail(double width, double usable, double &y) {
        addHeader(y, usable, detail.title.empty() ? "黄果短剧" : detail.title, "黄果短剧 · 详情", false);
        if (detailError.empty() && !detail.present && detailLoadingText.empty()) {
            addInfoCard(y, usable, "尚未加载详情");
            return;
        }
        if (!detail.present) {
            if (!detailLoadingText.empty()) addInfoCard(y, usable, detailLoadingText);
            else if (!detailError.empty()) addInfoCard(y, usable, detailError);
            return;
        }
        const uint32_t accent = 0xC70A3C;
        const double contentX = mom::layout::margin();
        const double innerW = usable;

        // Hero：244×366 居中圆角 26 连续圆角封面，下方居中标题（2 行）+ 评分/集数/状态/日期 meta 行。
        const double heroW = 244.0;
        const double heroH = 366.0;
        y += 20.0;
        const auto hero = makeCoverView(detail.coverPath, accent, heroW, heroH, IconName::Video, 768);
        hero->layer()->setCornerRadius(26.0);
        hero->layer()->setCornerCurve(ipr::CornerCurve::Continuous);
        hero->setFrame({contentX + (innerW - heroW) / 2.0, y, heroW, heroH});
        content->addSubview(hero);
        y += heroH + 12.0;

        auto title = makeLabel(detail.title, 22.0, FontWeight::Semibold, Color::label(), 2);
        title->setTextAlignment(uiui::TextAlignment::Center);
        const double titleH = std::min(measuredHeight(title, innerW), 62.0);
        title->setFrame({contentX, y, innerW, titleH});
        content->addSubview(title);
        y += titleH + 6.0;
        std::string metaText = detail.meta;
        if (metaText.empty() && !detail.subtitle.empty()) metaText = detail.subtitle;
        if (!metaText.empty()) {
            auto meta = makeLabel(metaText, 12.0, FontWeight::Regular, Color::secondaryLabel(), 1);
            meta->setTextAlignment(uiui::TextAlignment::Center);
            meta->setFrame({contentX, y, innerW, 16.0});
            content->addSubview(meta);
            y += 16.0;
        }
        y += 12.0;

        // 播放行：强调色玻璃胶囊（高 54，左侧播放图标 +「播放」/「第 N 集」）+ 喜欢圆钮 48 + 齿轮圆钮 48。
        const double gap = 8.0;
        const double circle = 48.0;
        const double playW = std::max(100.0, innerW - circle * 2.0 - gap * 2.0);
        const auto playButton = makePageGlassCard(27.0, true);
        playButton->setBackgroundColor(mom::design::accentControl(accent));
        playButton->setFrame({contentX, y, playW, 54.0});
        auto playIcon = makeIconView(IconName::Play, 15.0, Color::white());
        playIcon->setFrame({16.0, (54.0 - 15.0) / 2.0, 15.0, 15.0});
        playButton->contentView()->addSubview(playIcon);
        auto playTitle = makeLabel("播放", 15.0, FontWeight::Semibold, Color::white(), 1);
        playTitle->setFrame({16.0 + 15.0 + 8.0, 8.0, playW - 48.0, 19.0});
        playButton->contentView()->addSubview(playTitle);
        const std::string firstEpisodeLabel = !detail.resources.empty() && !detail.resources.front().label.empty()
            ? detail.resources.front().label : "第 1 集";
        auto playSub = makeLabel(firstEpisodeLabel, 10.5, FontWeight::Medium, Color::white(), 1);
        playSub->setFrame({16.0 + 15.0 + 8.0, 27.0, playW - 48.0, 14.0});
        playButton->contentView()->addSubview(playSub);
        attachTap(playButton, [this]() { if (emit) emit("detailPlay"); });
        content->addSubview(playButton);

        const auto likeButton = makePageGlassCard(24.0, true);
        likeButton->setFrame({contentX + playW + gap, y + 3.0, circle, circle});
        auto likeIcon = makeIconView(IconName::Heart, 18.0, detail.liked ? hexColor(0xFA114F) : Color::label());
        likeIcon->setFrame({(circle - 18.0) / 2.0, (circle - 18.0) / 2.0, 18.0, 18.0});
        likeButton->contentView()->addSubview(likeIcon);
        attachTap(likeButton, [this]() { if (emit) emit("detailLike"); });
        content->addSubview(likeButton);

        const auto gearButton = makePageGlassCard(24.0, true);
        gearButton->setFrame({contentX + playW + gap + circle + gap, y + 3.0, circle, circle});
        auto gearIcon = makeIconView(IconName::Gear, 18.0, Color::label());
        gearIcon->setFrame({(circle - 18.0) / 2.0, (circle - 18.0) / 2.0, 18.0, 18.0});
        gearButton->contentView()->addSubview(gearIcon);
        attachTap(gearButton, [this]() {
            openFilterMenu("选集与自动下一集", {
                {huangguoAscending ? "选集 正序" : "选集 倒序", "huangguoEpisodeOrder", false},
                {huangguoAutoNext ? "自动下一集 开" : "自动下一集 关", "huangguoAutoNextToggle", huangguoAutoNext},
            });
        });
        content->addSubview(gearButton);
        y += 54.0 + 8.0;

        if (!huangguoLineMessage.empty()) {
            auto status = makeLabel(huangguoLineMessage, 11.0, FontWeight::Regular, Color::secondaryLabel(), 2);
            const double statusH = std::min(measuredHeight(status, innerW), 36.0);
            status->setFrame({contentX, y, innerW, statusH});
            content->addSubview(status);
            y += statusH + 6.0;
        }

        // 标签换行（caption 12 medium，胶囊高 26、横向内边距 9、间距 6）。
        if (!detail.tags.empty()) {
            double tx = 0.0;
            double ty = 0.0;
            for (const auto &tag : detail.tags) {
                auto probe = makeLabel(tag, 12.0, FontWeight::Medium, Color::label(), 1);
                const double rawW = probe->sizeThatFits(ipr::Size{1200.0, 100.0}).width;
                const double tagW = std::min(innerW, std::ceil(rawW) + 18.0);
                if (tx > 0.0 && tx + tagW > innerW) {
                    tx = 0.0;
                    ty += 26.0 + 6.0;
                }
                const auto chip = std::make_shared<View>();
                chip->setBackgroundColor(Color::label().withAlphaComponent(0.075f));
                chip->layer()->setCornerRadius(13.0);
                chip->layer()->setCornerCurve(ipr::CornerCurve::Continuous);
                chip->setClipsToBounds(true);
                chip->setFrame({contentX + tx, y + ty, tagW, 26.0});
                auto chipLabel = makeLabel(tag, 12.0, FontWeight::Medium, Color::label(), 1);
                chipLabel->setFrame({9.0, 4.0, std::max(8.0, tagW - 18.0), 18.0});
                chip->addSubview(chipLabel);
                content->addSubview(chip);
                tx += tagW + 6.0;
            }
            y += ty + 26.0 + 10.0;
        }

        // 简介：先判断 loading / error / 正文，3 行折叠，超过 60 字显示「展开 / 收起」。
        if (!detailLoadingText.empty()) {
            auto loading = makeLabel("正在加载详情…", 13.0, FontWeight::Regular, Color::secondaryLabel(), 1);
            loading->setFrame({contentX, y, innerW, 18.0});
            content->addSubview(loading);
            y += 18.0 + 10.0;
        } else if (!detailError.empty()) {
            auto err = makeLabel(detailError, 13.0, FontWeight::Regular, Color::secondaryLabel(), 3);
            const double errH = std::min(measuredHeight(err, innerW), 56.0);
            err->setFrame({contentX, y, innerW, errH});
            content->addSubview(err);
            y += errH + 2.0;
            auto retry = makeLabel("重试", 15.0, FontWeight::Medium, Color::label(), 1);
            retry->setFrame({contentX, y, innerW, 20.0});
            retry->setUserInteractionEnabled(true);
            attachTap(retry, [this]() { if (emit) emit("detailRefresh"); });
            content->addSubview(retry);
            y += 20.0 + 10.0;
        } else if (!detail.synopsis.empty()) {
            const bool canExpand = utf8Chars(detail.synopsis) > 60;
            const bool expanded = huangguoSynopsisExpanded || !canExpand;
            auto body = makeLabel(detail.synopsis, 15.0, FontWeight::Regular, Color::secondaryLabel(), expanded ? 0 : 3);
            const double bodyH = std::min(measuredHeight(body, innerW), expanded ? 1800.0 : 72.0);
            body->setFrame({contentX, y, innerW, bodyH});
            content->addSubview(body);
            y += bodyH + 4.0;
            if (canExpand) {
                auto toggle = makeLabel(huangguoSynopsisExpanded ? "收起" : "展开", 12.0, FontWeight::Medium, Color::label(), 1);
                toggle->setFrame({contentX, y, innerW, 16.0});
                toggle->setUserInteractionEnabled(true);
                attachTap(toggle, [this]() {
                    deferOnOwner(*owner, [this]() {
                        huangguoSynopsisExpanded = !huangguoSynopsisExpanded;
                        rebuildContent();
                    });
                });
                content->addSubview(toggle);
                y += 16.0 + 2.0;
            }
            y += 10.0;
        }

        // 选集玻璃卡：4 列网格，每格高 38 圆角 10，默认最多 12 集（3 行），超出后展开全部；点击直接播放。
        const int totalEpisodes = static_cast<int>(detail.resources.size());
        const int visibleCount = huangguoEpisodesExpanded ? totalEpisodes : std::min(totalEpisodes, 12);
        const bool hasMore = totalEpisodes > 12;
        const double cardPad = 12.0;
        const double gridW = innerW - cardPad * 2.0;
        const double cellGap = 8.0;
        const double cellW = (gridW - cellGap * 3.0) / 4.0;
        const double cellH = 38.0;
        double cardH = cardPad;
        const double headerY = cardPad;
        double gy = cardPad + 22.0 + 8.0;
        double gridH = 0.0;
        if (totalEpisodes == 0) {
            gridH = 24.0;
            cardH += 22.0 + 8.0 + gridH + cardPad;
        } else {
            const int rows = (visibleCount + 3) / 4;
            gridH = static_cast<double>(rows) * cellH + static_cast<double>(std::max(0, rows - 1)) * cellGap;
            cardH += 22.0 + 8.0 + gridH + (hasMore ? 8.0 + 36.0 : 0.0) + cardPad;
        }
        const auto section = makePageGlassCard(22.0, false);
        section->setFrame({contentX, y, innerW, cardH});
        auto sectionTitle = makeLabel(totalEpisodes > 1 ? ("选集 · 共" + std::to_string(totalEpisodes) + "集") : "选集",
                                      17.0, FontWeight::Semibold, Color::label(), 1);
        sectionTitle->setFrame({cardPad, headerY, gridW - 110.0, 22.0});
        section->contentView()->addSubview(sectionTitle);
        if (hasMore) {
            auto hint = makeLabel(huangguoEpisodesExpanded ? "已展开全部" : "最多显示 3 行", 12.0, FontWeight::Regular, Color::secondaryLabel(), 1);
            hint->setTextAlignment(uiui::TextAlignment::Right);
            hint->setFrame({cardPad, headerY + 2.0, gridW, 18.0});
            section->contentView()->addSubview(hint);
        }
        if (totalEpisodes == 0) {
            auto empty = makeLabel("该剧集暂未返回分集", 13.0, FontWeight::Regular, Color::secondaryLabel(), 1);
            empty->setFrame({cardPad, gy + 2.0, gridW, 18.0});
            section->contentView()->addSubview(empty);
        } else {
            for (int i = 0; i < visibleCount; ++i) {
                const int row = i / 4;
                const int col = i % 4;
                const bool selected = i == 0; // 对齐 HGDetailStore：selectedEpisode 初始为 orderedEpisodes.first。
                const auto cell = std::make_shared<View>();
                cell->setBackgroundColor(selected ? mom::design::accentControl(accent) : Color::label().withAlphaComponent(0.055f));
                cell->layer()->setCornerRadius(10.0);
                cell->layer()->setCornerCurve(ipr::CornerCurve::Continuous);
                cell->setClipsToBounds(true);
                cell->setFrame({cardPad + (cellW + cellGap) * static_cast<double>(col), gy + (cellH + cellGap) * static_cast<double>(row), cellW, cellH});
                const std::string labelText = detail.resources[static_cast<size_t>(i)].label.empty()
                    ? ("第 " + std::to_string(i + 1) + " 集") : detail.resources[static_cast<size_t>(i)].label;
                auto epLabel = makeLabel(labelText, 13.0, FontWeight::Semibold, selected ? Color::white() : Color::label(), 1);
                epLabel->setTextAlignment(uiui::TextAlignment::Center);
                epLabel->setFrame({2.0, 9.0, cellW - 4.0, 20.0});
                cell->addSubview(epLabel);
                const int index = i;
                attachTap(cell, [this, index]() { if (emit) emit("resource|" + std::to_string(index)); });
                section->contentView()->addSubview(cell);
            }
            if (hasMore) {
                const double expandY = gy + gridH + 8.0;
                const std::string expandText = huangguoEpisodesExpanded ? "收起" : ("展开全部 " + std::to_string(totalEpisodes) + " 集");
                auto expand = makeLabel(expandText, 15.0, FontWeight::Medium, Color::label(), 1);
                expand->setTextAlignment(uiui::TextAlignment::Center);
                expand->setFrame({cardPad, expandY + 8.0, gridW, 20.0});
                expand->setUserInteractionEnabled(true);
                attachTap(expand, [this]() {
                    deferOnOwner(*owner, [this]() {
                        huangguoEpisodesExpanded = !huangguoEpisodesExpanded;
                        rebuildContent();
                    });
                });
                section->contentView()->addSubview(expand);
            }
        }
        content->addSubview(section);
        y += cardH + 12.0;
    }

    // ── 第二十一轮：51吃瓜 / 买瓜详情（对齐 BuyGuaDetailView.swift 文章卡）──────────────────────
    void rebuildBuyGuaDetail(double width, double usable, double &y) {
        addHeader(y, usable, "买瓜", "发现 / 51吃瓜", false);
        const double contentX = mom::layout::margin();
        const uint32_t accent = 0xC70A3C;
        // 导航栏右侧分享按钮（square.and.arrow.up），36×36 玻璃圆钮。
        const auto shareButton = makePageGlassCard(20.0, true);
        shareButton->setFrame({contentX + usable - 36.0, y - 50.0, 36.0, 36.0});
        auto shareIcon = makeIconView(IconName::Share, 16.0, Color::label());
        shareIcon->setFrame({10.0, 10.0, 16.0, 16.0});
        shareButton->contentView()->addSubview(shareIcon);
        attachTap(shareButton, [this]() { if (emit) emit("detailShare"); });
        content->addSubview(shareButton);

        auto addCenteredCardText = [&](const std::string &text) {
            const auto card = makePageGlassCard(22.0, false);
            const double innerW = usable - 32.0;
            auto label = makeLabel(text, 15.0, FontWeight::Regular, Color::secondaryLabel(), 0);
            label->setTextAlignment(uiui::TextAlignment::Center);
            const double lh = std::min(measuredHeight(label, innerW), 220.0);
            const double cardH = std::max(96.0, lh + 40.0);
            card->setFrame({contentX, y, usable, cardH});
            label->setFrame({16.0, (cardH - lh) / 2.0, innerW, lh});
            card->contentView()->addSubview(label);
            content->addSubview(card);
            y += cardH + 12.0;
        };

        if (detail.blocks.empty() && !detailError.empty()) {
            const auto card = makePageGlassCard(22.0, false);
            const double innerW = usable - 32.0;
            auto title = makeLabel("正文加载失败", 17.0, FontWeight::Semibold, Color::label(), 1);
            title->setTextAlignment(uiui::TextAlignment::Center);
            auto msg = makeLabel(detailError, 13.0, FontWeight::Regular, Color::secondaryLabel(), 4);
            msg->setTextAlignment(uiui::TextAlignment::Center);
            const double msgH = std::min(measuredHeight(msg, innerW), 80.0);
            const double cardH = 24.0 + 22.0 + 8.0 + msgH + 12.0 + 22.0 + 20.0;
            card->setFrame({contentX, y, usable, cardH});
            title->setFrame({16.0, 20.0, innerW, 22.0});
            card->contentView()->addSubview(title);
            msg->setFrame({16.0, 48.0, innerW, msgH});
            card->contentView()->addSubview(msg);
            auto retry = makeLabel("重试", 15.0, FontWeight::Medium, Color::label(), 1);
            retry->setTextAlignment(uiui::TextAlignment::Center);
            retry->setFrame({16.0, 48.0 + msgH + 12.0, innerW, 22.0});
            retry->setUserInteractionEnabled(true);
            attachTap(retry, [this]() { if (emit) emit("detailRefresh"); });
            card->contentView()->addSubview(retry);
            content->addSubview(card);
            y += cardH + 12.0;
            return;
        }
        if (!detail.present || (detail.blocks.empty() && !detailLoadingText.empty() && detail.resources.empty())) {
            addCenteredCardText(detailLoadingText.empty() ? "正在加载正文…" : detailLoadingText);
            return;
        }

        // 文章玻璃卡：radius 22 / padding 16；标题 → meta → 视频操作行 → 正文块顺序渲染。
        const double cardPad = 16.0;
        const double innerW = usable - cardPad * 2.0;
        const double spacing = 16.0;
        double cy = cardPad;
        // 预计算所有内容的总高度，先放内容到临时数组记录布局。
        struct PendingNode { std::shared_ptr<View> view; double x, y, w, h; };
        std::vector<PendingNode> nodes;
        auto pushLabel = [&](const std::string &text, double size, FontWeight weight, Color color, size_t lines, double maxH) {
            auto label = makeLabel(text, size, weight, color, lines);
            const double h = std::min(measuredHeight(label, innerW), maxH);
            nodes.push_back({label, cardPad, cy, innerW, h});
            cy += h;
        };

        // 标题：title3 bold（20），左对齐，无限行高。
        pushLabel(detail.title.empty() ? "买瓜" : detail.title, 20.0, FontWeight::Bold, Color::label(), 0, 360.0);
        cy += spacing;

        // meta 行：胶囊「买瓜」（12 semibold，accent 14% 背景）+ 日期（caption2 11 secondary）。
        {
            auto tagProbe = makeLabel("买瓜", 12.0, FontWeight::Semibold, Color::label(), 1);
            const double tagTextW = std::ceil(tagProbe->sizeThatFits(ipr::Size{300.0, 100.0}).width);
            const double tagW = tagTextW + 18.0;
            const double tagH = 23.0;
            const auto tag = std::make_shared<View>();
            tag->setBackgroundColor(hexColor(0xC70A3C, 0.14f));
            tag->layer()->setCornerRadius(tagH / 2.0);
            tag->setClipsToBounds(true);
            tag->setFrame({cardPad, cy, tagW, tagH});
            auto tagLabel = makeLabel("买瓜", 12.0, FontWeight::Semibold, Color::label(), 1);
            tagLabel->setFrame({9.0, 3.0, tagTextW + 2.0, 17.0});
            tag->addSubview(tagLabel);
            nodes.push_back({tag, cardPad, cy, tagW, tagH});
            if (!detail.dateText.empty()) {
                auto dateLabel = makeLabel(detail.dateText, 11.0, FontWeight::Regular, Color::secondaryLabel(), 1);
                dateLabel->setFrame({cardPad + tagW + 8.0, cy + 4.0, std::max(20.0, innerW - tagW - 8.0), 15.0});
                nodes.push_back({dateLabel, cardPad + tagW + 8.0, cy + 4.0, std::max(20.0, innerW - tagW - 8.0), 15.0});
            }
            cy += tagH + spacing;
        }

        // 视频操作行：高 48；左侧「播放视频」实心强调胶囊 + 右侧 48×48 玻璃下载圆钮。
        int videoIndex = -1;
        for (int i = 0; i < static_cast<int>(detail.resources.size()); ++i) {
            if (detail.resources[static_cast<size_t>(i)].kind == "video") { videoIndex = i; break; }
        }
        if (videoIndex >= 0) {
            const double rowH = 48.0;
            const double gap = 12.0;
            const double btnD = 48.0;
            const double pillW = std::max(80.0, innerW - btnD - gap);
            const auto playPill = std::make_shared<View>();
            playPill->setBackgroundColor(mom::design::adaptiveAccent(accent));
            playPill->layer()->setCornerRadius(rowH / 2.0);
            playPill->setClipsToBounds(true);
            playPill->setFrame({cardPad, cy, pillW, rowH});
            auto playIcon = makeIconView(IconName::Play, 14.0, Color::white());
            playIcon->setFrame({16.0, (rowH - 14.0) / 2.0, 14.0, 14.0});
            playPill->addSubview(playIcon);
            auto playText = makeLabel("播放视频", 15.0, FontWeight::Semibold, Color::white(), 1);
            playText->setFrame({16.0 + 14.0 + 8.0, (rowH - 20.0) / 2.0, pillW - 46.0, 20.0});
            playPill->addSubview(playText);
            attachTap(playPill, [this]() { if (emit) emit("detailPlay"); });
            nodes.push_back({playPill, cardPad, cy, pillW, rowH});

            const auto download = makePageGlassCard(24.0, true);
            download->setFrame({cardPad + pillW + gap, cy, btnD, btnD});
            auto downIcon = makeIconView(IconName::Download, 18.0, Color::label());
            downIcon->setFrame({(btnD - 18.0) / 2.0, (btnD - 18.0) / 2.0, 18.0, 18.0});
            download->contentView()->addSubview(downIcon);
            attachTap(download, [this]() { if (emit) emit("detailDownload"); });
            nodes.push_back({download, cardPad + pillW + gap, cy, btnD, btnD});
            cy += rowH + spacing;
        }

        // 正文块：过滤 .video，仅渲染 .text / .image；图片块按原比例自适应，圆角 16。
        bool hasVisibleBlock = false;
        for (const auto &block : detail.blocks) {
            if (block.kind == "video") continue;
            if (block.kind == "text") {
                const std::string text = block.value.empty() ? block.alt : block.value;
                if (text.empty()) continue;
                hasVisibleBlock = true;
                auto label = makeLabel(text, 17.0, FontWeight::Regular, Color::label(), 0);
                const double h = std::min(measuredHeight(label, innerW), 2400.0);
                nodes.push_back({label, cardPad, cy, innerW, h});
                cy += h + spacing;
            } else if (block.kind == "link" && !block.url.empty()) {
                const std::string text = block.value.empty() ? block.alt : block.value;
                if (text.empty()) continue;
                hasVisibleBlock = true;
                auto label = makeLabel(text, 17.0, FontWeight::Medium, Color::systemBlue(), 0);
                label->setUserInteractionEnabled(true);
                const std::string href = block.url;
                attachTap(label, [this, href]() {
                    if (emit) emit("openLink|" + href);
                });
                const double h = std::min(measuredHeight(label, innerW), 2400.0);
                nodes.push_back({label, cardPad, cy, innerW, h});
                cy += h + spacing;
            } else if (block.kind == "image") {
                hasVisibleBlock = true;
                double aspect = 16.0 / 9.0;
                const auto img = cachedImage(block.coverPath, 1280);
                if (!img && !block.coverPath.empty()) pendingCoverLayoutPaths.insert(block.coverPath);
                if (img) {
                    const auto sz = img->size();
                    if (sz.width > 1.0 && sz.height > 1.0) aspect = sz.width / sz.height;
                }
                double imageH = innerW / std::max(0.2, aspect);
                imageH = std::max(80.0, std::min(imageH, 640.0));
                const auto cover = makeCoverView(block.coverPath, accent, innerW, imageH, IconName::Photo, 1280);
                cover->layer()->setCornerRadius(16.0);
                cover->layer()->setCornerCurve(ipr::CornerCurve::Continuous);
                cover->setFrame({cardPad, cy, innerW, imageH});
                nodes.push_back({cover, cardPad, cy, innerW, imageH});
                cy += imageH + spacing;
            }
        }
        if (!hasVisibleBlock && videoIndex < 0 && detailLoadingText.empty()) {
            auto empty = makeLabel("这条内容没有正文", 13.0, FontWeight::Regular, Color::secondaryLabel(), 1);
            nodes.push_back({empty, cardPad, cy, innerW, 18.0});
            cy += 18.0 + spacing;
        }
        if (cy > cardPad) cy -= spacing; // 去掉最后一个块之后的 spacing。
        const double cardH = cy + cardPad;
        const auto card = makePageGlassCard(22.0, false);
        card->setFrame({contentX, y, usable, cardH});
        for (auto &node : nodes) {
            node.view->setFrame({node.x, node.y, node.w, node.h});
            card->contentView()->addSubview(node.view);
        }
        content->addSubview(card);
        y += cardH + 12.0;

        // 底部状态 / Toast 胶囊（黑底 74% + 白字）。
        if (!detail.actionMessage.empty()) {
            auto label = makeLabel(detail.actionMessage, 13.0, FontWeight::Medium, Color::white(), 2);
            label->setTextAlignment(uiui::TextAlignment::Center);
            const double maxTextW = std::min(usable - 32.0, 320.0);
            const double textH = std::min(measuredHeight(label, maxTextW), 40.0);
            const double chipW = std::min(usable, maxTextW + 32.0);
            const double chipH = textH + 16.0;
            const auto chip = std::make_shared<View>();
            chip->setBackgroundColor(hexColor(0x000000, 0.74f));
            chip->layer()->setCornerRadius(chipH / 2.0);
            chip->layer()->setCornerCurve(ipr::CornerCurve::Continuous);
            chip->setClipsToBounds(true);
            chip->setFrame({contentX + (usable - chipW) / 2.0, y, chipW, chipH});
            label->setFrame({16.0, 8.0, chipW - 32.0, textH});
            chip->addSubview(label);
            content->addSubview(chip);
            y += chipH + 12.0;
        }
    }

    void rebuildDetail(double width, double usable, double &y) {
        if (selectedId == "one") {
            rebuildOneDetail(width, usable, y);
            return;
        }
        if (selectedId == "huangguo") {
            rebuildHuangguoDetail(width, usable, y);
            return;
        }
        if (selectedId == "buygua") {
            rebuildBuyGuaDetail(width, usable, y);
            return;
        }
        addHeader(y, usable, selectedId == "ltx" ? "LTX 详情" : (selectedId == "ltxSelect" ? "LTX精选详情" : "详情"),
                  moduleTitle.empty() ? "" : "发现 / " + moduleTitle, true);
        if (detailError.empty() && !detail.present && detailLoadingText.empty()) {
            addInfoCard(y, usable, "尚未加载详情");
            return;
        }
        if (!detailError.empty()) addInfoCard(y, usable, detailError);
        if (!detailLoadingText.empty() && !detail.present) {
            addInfoCard(y, usable, detailLoadingText);
            return;
        }
        if (!detail.present) return;
        const uint32_t accent = accentForModule(selectedId);
        const bool ltx = selectedId == "ltx";
        const bool ltxSelect = selectedId == "ltxSelect";
        const bool jav = selectedId == "jav";

        // 对齐 iOS 0.13.0：LTXDetailView 封面 = 屏宽 − 12×2、圆角 Radius.hero 26、原图比例缺省 3:4；
        // JavDetailView（JAV / LTX精选）封面 = 屏宽 − 20×2、圆角 Radius.card 22、缺省 800:539（全宽铺满）。
        double coverW = usable;
        double coverH = usable * 539.0 / 800.0;
        double coverRadius = 22.0;
        if (ltx) {
            coverW = std::min(usable + 16.0, width - 24.0);
            coverH = coverW * 4.0 / 3.0;
            coverRadius = 26.0;
        }
        const double coverX = (width - coverW) * 0.5;
        const auto cover = makeCoverView(detail.coverPath, accent, coverW, coverH,
                                         ltx ? IconName::Photo : IconName::Video, 1280, coverRadius);
        cover->setFrame({coverX, y, coverW, coverH});
        content->addSubview(cover);
        y += coverH + 12.0;

        // 拆分 meta（" · " 分隔）供 hero 标签行与来源说明复用。
        auto splitMeta = [](const std::string &text) {
            std::vector<std::string> parts;
            std::string cur;
            for (size_t i = 0; i < text.size();) {
                if (i + 2 < text.size() && text.compare(i, 3, " · ") == 0) {
                    if (!cur.empty()) parts.push_back(cur);
                    cur.clear(); i += 3;
                } else { cur.push_back(text[i]); ++i; }
            }
            if (!cur.empty()) parts.push_back(cur);
            return parts;
        };
        const auto metaParts = splitMeta(detail.meta);
        if (ltx) {
            // LTX 详情标题：两行折叠 + 展开全文（LTXExpandableTitle）。
            auto fullTitle = makeLabel(detail.title, 20.0, FontWeight::Semibold, Color::label(), 0);
            const double fullH = std::min(measuredHeight(fullTitle, usable - 8.0), 360.0);
            const double titleH = detailTitleExpanded ? fullH : std::min(fullH, 56.0);
            auto title = makeLabel(detail.title, 20.0, FontWeight::Semibold, Color::label(), detailTitleExpanded ? 0 : 2);
            title->setFrame({mom::layout::margin(), y, usable, titleH});
            title->setUserInteractionEnabled(true);
            content->addSubview(title);
            attachTap(title, [this]() {
                deferOnOwner(*owner, [this]() {
                    detailTitleExpanded = !detailTitleExpanded;
                    rebuildContent();
                });
            });
            y += titleH + 4.0;
            if (fullH > 58.0) {
                auto toggle = makeLabel(detailTitleExpanded ? "收起" : "展开全文", 12.0, FontWeight::Semibold, Color::label(), 1);
                toggle->setFrame({mom::layout::margin(), y, usable, 17.0});
                toggle->setUserInteractionEnabled(true);
                content->addSubview(toggle);
                attachTap(toggle, [this]() {
                    deferOnOwner(*owner, [this]() {
                        detailTitleExpanded = !detailTitleExpanded;
                        rebuildContent();
                    });
                });
                y += 20.0;
            } else {
                y += 4.0;
            }
        } else {
            // JavDetailView（JAV / LTX精选）：heroTagRow 番号 / 发行日期 / 评分胶囊。
            std::string code = detail.subtitle;
            const std::string javPrefix = "JAV · ";
            if (code.rfind(javPrefix, 0) == 0) code = code.substr(javPrefix.size());
            if (ltxSelect && code.empty() && !metaParts.empty()) code = metaParts.front();
            std::string score;
            for (const auto &part : metaParts) {
                if (part.rfind("评分", 0) == 0 || part.rfind("★", 0) == 0) { score = part; break; }
            }
            const std::string date = detail.dateText.empty() ? "" : detail.dateText.substr(0, std::min<size_t>(10, detail.dateText.size()));
            struct HeroTag { std::string text; bool bold; bool accentBg; };
            std::vector<HeroTag> tags;
            if (!code.empty()) tags.push_back({code, true, false});
            if (!date.empty()) tags.push_back({date, false, false});
            if (!score.empty()) tags.push_back({score, true, true});
            if (!tags.empty()) {
                double tagX = mom::layout::margin();
                for (const auto &tag : tags) {
                    const double tagW = std::min(usable, std::max(34.0, 16.0 + static_cast<double>(tag.text.size()) * 7.4));
                    if (tagX + tagW > mom::layout::margin() + usable + 1.0) break;
                    auto pill = std::make_shared<View>();
                    pill->setFrame({tagX, y, tagW, 24.0});
                    pill->setBackgroundColor(tag.accentBg ? mom::design::adaptiveAccent(accent, 0.16f)
                                                          : Color::label().withAlphaComponent(tag.bold ? 0.08f : 0.07f));
                    pill->layer()->setCornerRadius(12.0);
                    pill->layer()->setCornerCurve(ipr::CornerCurve::Continuous);
                    pill->setClipsToBounds(true);
                    auto tagLabel = makeLabel(tag.text, 12.0, tag.bold ? FontWeight::Bold : FontWeight::Medium,
                                              tag.bold ? Color::label() : mom::design::secondaryText(), 1);
                    tagLabel->setTextAlignment(uiui::TextAlignment::Center);
                    tagLabel->setFrame({0.0, 3.5, tagW, 17.0});
                    pill->addSubview(tagLabel);
                    content->addSubview(pill);
                    tagX += tagW + 6.0;
                }
                y += 24.0 + 8.0;
            }
            // titleBlock：title3 semibold 20。
            auto title = makeLabel(detail.title, 20.0, FontWeight::Semibold, Color::label(), 0);
            const double titleH = std::min(measuredHeight(title, usable), 220.0);
            title->setFrame({mom::layout::margin(), y, usable, titleH});
            content->addSubview(title);
            y += titleH + 8.0;
            // 来源胶囊 + 副标题（caption semibold / caption secondary）。
            const std::string sourceName = ltxSelect ? "javcosmos LTX" : "JavRanking";
            const double sourceW = std::min(usable, std::max(40.0, 16.0 + static_cast<double>(sourceName.size()) * 6.8));
            const auto sourcePill = std::make_shared<View>();
            sourcePill->setFrame({mom::layout::margin(), y, sourceW, 24.0});
            sourcePill->setBackgroundColor(mom::design::adaptiveAccent(accent, 0.14f));
            sourcePill->layer()->setCornerRadius(12.0);
            sourcePill->layer()->setCornerCurve(ipr::CornerCurve::Continuous);
            sourcePill->setClipsToBounds(true);
            auto sourceLabel = makeLabel(sourceName, 12.0, FontWeight::Semibold, mom::design::accentText(), 1);
            sourceLabel->setTextAlignment(uiui::TextAlignment::Center);
            sourceLabel->setFrame({0.0, 3.5, sourceW, 17.0});
            sourcePill->addSubview(sourceLabel);
            content->addSubview(sourcePill);
            auto sourceSub = makeLabel(ltxSelect ? "源站详情 · 磁力 / ed2k · 源站 HLS 秒播" : "正片 · 内置线路自动优选",
                                       12.0, FontWeight::Regular, Color::secondaryLabel(), 1);
            const double subX = mom::layout::margin() + sourceW + 8.0;
            if (subX < mom::layout::margin() + usable - 20.0) {
                sourceSub->setFrame({subX, y + 3.5, std::max(20.0, mom::layout::margin() + usable - subX), 17.0});
                content->addSubview(sourceSub);
            }
            y += 24.0 + 16.0;
            // actionRow：56pt 强调玻璃主播放按钮 + 50pt 圆形玻璃按钮（喜欢 / 线路 / 磁力·链接）。
            // 第六十一轮：按分档表缩放并保持 >=44pt 触控目标，同行伸缩。
            const double rowH = mom::layout::controlHeight(56.0);
            const double circle = mom::layout::controlHeight(50.0);
            const double gap = mom::layout::visual(8.0);
            const int circleCount = ltxSelect ? 2 : 3;
            const double playW = std::max(120.0, usable - gap * static_cast<double>(circleCount) - circle * static_cast<double>(circleCount));
            const auto playButton = makePageGlassCard(rowH * 0.5, true);
            playButton->setFrame({mom::layout::margin(), y, playW, rowH});
            auto playTint = std::make_shared<View>();
            playTint->setFrame({0.0, 0.0, playW, rowH});
            playTint->setBackgroundColor(mom::design::accentControl(accent));
            playTint->layer()->setCornerRadius(rowH * 0.5);
            playTint->layer()->setCornerCurve(ipr::CornerCurve::Continuous);
            playTint->setClipsToBounds(true);
            playButton->contentView()->addSubview(playTint);
            const double playIconSide = mom::layout::visual(15.0);
            const double playTextX = mom::layout::visual(16.0) + playIconSide + mom::layout::visual(8.0);
            auto playIcon = makeIconView(IconName::Play, playIconSide, Color::white());
            playIcon->setFrame({mom::layout::visual(16.0), (rowH - playIconSide) * 0.5, playIconSide, playIconSide});
            playButton->contentView()->addSubview(playIcon);
            auto playTitle = makeLabel("播放正片", 17.0, FontWeight::Semibold, Color::white(), 1);
            playTitle->setFrame({playTextX, rowH * 0.14, std::max(40.0, playW - playTextX - 12.0), 23.0});
            playButton->contentView()->addSubview(playTitle);
            auto playSub = makeLabel(ltxSelect ? "源站详情 · 源站 HLS 秒播" : "正片 · 内置线路自动优选",
                                     11.0, FontWeight::Medium, Color::white(), 1);
            playSub->setFrame({playTextX, rowH * 0.54, std::max(40.0, playW - playTextX - 12.0), 16.0});
            playButton->contentView()->addSubview(playSub);
            attachTap(playButton, [this]() { if (emit) emit("detailPlay"); });
            content->addSubview(playButton);
            double circleX = mom::layout::margin() + playW + gap;
            auto addCircle = [this, &circleX, &y, accent, gap, circle](IconName icon, const std::string &caption,
                                                                      Color iconColor, const std::string &event,
                                                                      int badgeCount) {
                const auto button = makePageGlassCard(circle * 0.5, true);
                button->setFrame({circleX, y, circle, circle});
                const double circleIcon = std::min(16.0, circle * 0.32);
                auto iv = makeIconView(icon, circleIcon, iconColor);
                iv->setFrame({(circle - circleIcon) * 0.5, circle * 0.14, circleIcon, circleIcon});
                button->contentView()->addSubview(iv);
                auto cap = makeLabel(caption, 11.0, FontWeight::Semibold, Color::label(), 1);
                cap->setTextAlignment(uiui::TextAlignment::Center);
                cap->setFrame({0.0, circle * 0.56, circle, 14.0});
                button->contentView()->addSubview(cap);
                if (badgeCount > 0) {
                    const std::string badgeText = std::to_string(badgeCount);
                    const double badgeW = std::max(15.0, 10.0 + static_cast<double>(badgeText.size()) * 7.0);
                    auto badge = std::make_shared<View>();
                    badge->setFrame({circle - 16.0, 3.0, badgeW, 15.0});
                    badge->setBackgroundColor(mom::design::accentControl(accent));
                    badge->layer()->setCornerRadius(7.5);
                    badge->setClipsToBounds(true);
                    auto bl = makeLabel(badgeText, 11.0, FontWeight::Bold, Color::white(), 1);
                    bl->setTextAlignment(uiui::TextAlignment::Center);
                    bl->setFrame({0.0, 1.0, badgeW, 13.0});
                    badge->addSubview(bl);
                    button->contentView()->addSubview(badge);
                }
                attachTap(button, [this, event]() { if (emit) emit(event); });
                content->addSubview(button);
                circleX += circle + gap;
            };
            addCircle(IconName::Heart, detail.liked ? "已喜欢" : "喜欢",
                      detail.liked ? Color::systemRed() : Color::label(), "detailLike", 0);
            if (jav) addCircle(IconName::DocText, "线路", Color::label(), "detailSource", 0);
            int linkCount = 0;
            for (const auto &res : detail.resources) {
                if (res.kind == "magnet" || res.kind == "ed2k" || res.kind == "pikpak") ++linkCount;
            }
            addCircle(IconName::Duplicate, ltxSelect ? "链接" : "磁力", Color::label(), "detailMagnet", linkCount);
            y += rowH + 12.0;
        }
        if (ltx || jav) {
            // JAV / LTX 独立 115 云播与 PikPak 秒播；均不参与内置四源选择。
            auto addCloudButton = [this, &y, usable](bool is115) {
                const bool loggedIn = is115 ? ltx115LoggedIn : ltxPikPakLoggedIn;
                const bool running = ltxCloudRunning && ((ltxCloudKind == "115") == is115);
                const uint32_t color = is115 ? 0x1E90FF : 0xFF7A45;
                const double buttonH = running ? 74.0 : 54.0;
                const auto button = makePageGlassCard(24.0, true);
                button->setFrame({mom::layout::margin(), y, usable, buttonH});
                if (running) button->setBackgroundColor(hexColor(color, 0.18f));
                auto icon = makeIconView(is115 ? IconName::CloudDownload : IconName::Bolt, 22.0, mom::design::adaptiveAccent(color));
                icon->setFrame({18.0, 16.0, 22.0, 22.0});
                button->contentView()->addSubview(icon);
                auto title = makeLabel(is115 ? "115 云播" : "PikPak 秒播", 15.0, FontWeight::Semibold, Color::label(), 1);
                title->setFrame({50.0, 9.0, usable - 90.0, 20.0});
                button->contentView()->addSubview(title);
                const std::string sub = running
                    ? (ltxCloudStage.empty() ? "正在解析…" : ltxCloudStage)
                    : (loggedIn ? (is115 ? "自动提交磁力 / ed2k 到 115 云下载并起播" : "使用 PikPak 解析磁力或 ed2k 并秒播")
                                : (is115 ? "未登录115网盘，请先登录" : "未登录PIKPAK网盘，请先登录"));
                auto subtitle = makeLabel(sub, 11.5, FontWeight::Regular, Color::label(), 1);
                subtitle->setFrame({50.0, 29.0, usable - 110.0, 16.0});
                button->contentView()->addSubview(subtitle);
                if (running) {
                    const double trackW = usable - 100.0;
                    auto track = std::make_shared<View>();
                    track->setBackgroundColor(Color::label().withAlphaComponent(0.14f));
                    track->setFrame({50.0, 55.0, trackW, 4.0});
                    track->layer()->setCornerRadius(2.0);
                    button->contentView()->addSubview(track);
                    auto fill = std::make_shared<View>();
                    fill->setBackgroundColor(mom::design::adaptiveAccent(color));
                    const double pct = std::max(0, std::min(100, ltxCloudPercent)) / 100.0;
                    fill->setFrame({0.0, 0.0, std::max(2.0, trackW * pct), 4.0});
                    fill->layer()->setCornerRadius(2.0);
                    track->addSubview(fill);
                    auto metric = makeLabel(std::to_string(std::max(0, std::min(100, ltxCloudPercent))) + "% · " +
                                            std::to_string(ltxCloudElapsedMs) + " ms", 10.5, FontWeight::Medium,
                                            Color::secondaryLabel(), 1);
                    metric->setTextAlignment(uiui::TextAlignment::Right);
                    metric->setFrame({50.0, 58.0, usable - 70.0, 14.0});
                    button->contentView()->addSubview(metric);
                } else {
                    auto arrow = makeIconView(IconName::ChevronRight, 13.0, Color::label());
                    arrow->setFrame({usable - 26.0, 21.0, 13.0, 13.0});
                    button->contentView()->addSubview(arrow);
                }
                const std::string action = is115 ? "ltxCloud|115" : "ltxCloud|pikpak";
                attachTap(button, [this, action]() {
                    deferOnOwner(*owner, [this, action]() { if (emit) emit(action); });
                });
                content->addSubview(button);
                y += buttonH + 6.0;
                if (!loggedIn) {
                    auto loginNotice = makeLabel(is115 ? "未登录115网盘，请先登录" : "未登录PIKPAK网盘，请先登录",
                                                 11.5, FontWeight::Medium, Color::systemRed(), 1);
                    loginNotice->setFrame({mom::layout::margin() + 8.0, y, usable - 16.0, 16.0});
                    content->addSubview(loginNotice);
                    y += 20.0;
                } else {
                    y += 4.0;
                }
            };
            addCloudButton(true);
            addCloudButton(false);
            if (ltx || jav) {
                const double gap = 8.0;
                const double accountW = (usable - gap) / 2.0;
                const auto acc115 = makePillButton(ltx115LoggedIn ? "115 账号 · 已登录" : "115 账号 · 未登录", IconName::Person,
                                                   accountW, 38.0, [this]() { if (emit) emit("ltxCloudLogin|115"); }, false);
                acc115->setFrame({mom::layout::margin(), y, accountW, 38.0});
                content->addSubview(acc115);
                const auto accPik = makePillButton(ltxPikPakLoggedIn ? "PikPak · 已登录" : "PikPak · 未登录", IconName::Person,
                                                   accountW, 38.0, [this]() { if (emit) emit("ltxCloudLogin|pikpak"); }, false);
                accPik->setFrame({mom::layout::margin() + accountW + gap, y, accountW, 38.0});
                content->addSubview(accPik);
                y += 38.0 + 8.0;
            }
            if (!ltxCloudError.empty()) {
                addInfoCard(y, usable, "115 / PikPak 云播：" + ltxCloudError);
            }
            if (ltx) {
                const double actionGap = 8.0;
                const double actionW = (usable - actionGap) / 2.0;
                const auto refresh = makePillButton("刷新磁力 / ed2k 链接", IconName::Sync, actionW, 40.0,
                                 [this]() { if (emit) emit("detailRefresh"); }, false);
                refresh->setFrame({mom::layout::margin(), y, actionW, 40.0});
                content->addSubview(refresh);
                const bool verified = gatePhase == "ready";
                const auto manualGate = makePillButton(verified ? "重新过门" : "手动过门", IconName::Key, actionW, 40.0,
                                                       [this]() { if (emit) emit("ltxManualGate"); }, false);
                manualGate->setFrame({mom::layout::margin() + actionW + actionGap, y, actionW, 40.0});
                content->addSubview(manualGate);
                y += 40.0 + 12.0;
            }
        }
        if (!detail.synopsis.empty()) {
            const double textW = usable - 32.0;
            auto header = makeLabel("简介", 14.0, FontWeight::Bold, Color::label(), 1);
            header->setFrame({16.0, 13.0, textW, 19.0});
            auto body = makeLabel(detail.synopsis, 13.0, FontWeight::Regular, Color::secondaryLabel(), 0);
            const double bodyH = std::min(measuredHeight(body, textW), 380.0);
            const double cardH = 42.0 + bodyH + 14.0;
            const auto card = makePageGlassCard(20.0, false);
            card->contentView()->addSubview(header);
            body->setFrame({16.0, 40.0, textW, bodyH});
            card->contentView()->addSubview(body);
            card->setFrame({mom::layout::margin(), y, usable, cardH});
            content->addSubview(card);
            y += cardH + 12.0;
        }
        if (!detail.resources.empty()) {
            const bool ltxSelectDetail = selectedId == "ltxSelect";
            const std::string headerText = (ltx ? "磁力 / ed2k 链接（" : (ltxSelectDetail ? "播放与磁力 / ed2k（" : (selectedId == "huangguo" ? "分集（" : "资源 / 分集（"))) +
                std::to_string(detail.resources.size()) + "）";
            auto header = makeLabel(headerText, 16.0, FontWeight::Bold, Color::label(), 1);
            header->setFrame({mom::layout::margin() + 4.0, y, usable - 8.0, 21.0});
            content->addSubview(header);
            y += 27.0;
            if (ltx) {
                auto hint = makeLabel("点按整行复制磁力 / ed2k 链接", 11.0, FontWeight::Regular, Color::tertiaryLabel(), 1);
                hint->setFrame({mom::layout::margin() + 4.0, y, usable - 8.0, 15.0});
                content->addSubview(hint);
                y += 20.0;
            } else if (ltxSelectDetail) {
                auto hint = makeLabel("播放走 javcosmos 源站 HLS 秒播；磁力 / ed2k 点按整行复制", 11.0,
                                      FontWeight::Regular, Color::tertiaryLabel(), 1);
                hint->setFrame({mom::layout::margin() + 4.0, y, usable - 8.0, 15.0});
                content->addSubview(hint);
                y += 20.0;
            }
            for (int i = 0; i < static_cast<int>(detail.resources.size()); ++i) {
                const auto &resource = detail.resources[static_cast<size_t>(i)];
                const double rowH = 52.0;
                const auto row = makePageGlassCard(18.0, true);
                row->setFrame({mom::layout::margin(), y, usable, rowH});
                const bool copyable = resource.kind == "magnet" || resource.kind == "ed2k";
                const bool playable = resource.kind == "video" || resource.kind == "episode";
                const bool browsable = resource.kind == "web";
                const IconName icon = resource.kind == "image" ? IconName::Photo :
                    (playable ? IconName::Play :
                     (copyable ? IconName::Duplicate : IconName::DocText));
                auto iconView = makeIconView(icon, 17.0, mom::design::adaptiveAccent(accent));
                iconView->setFrame({14.0, 17.5, 17.0, 17.0});
                row->contentView()->addSubview(iconView);
                auto rowLabel = makeLabel(resource.label.empty() ? (copyable ? "磁力 / ed2k 链接" : "资源") : resource.label,
                                          13.0, FontWeight::Medium, Color::label(), 1);
                rowLabel->setFrame({40.0, 17.0, usable - 108.0, 18.0});
                row->contentView()->addSubview(rowLabel);
                const auto pill = makePageBadgeView(12.0, false);
                pill->setFrame({usable - 66.0, 13.0, 52.0, 26.0});
                const std::string actionText = copyable ? "复制" : (playable ? "播放" : (browsable ? "浏览器" : "查看"));
                auto action = makeLabel(actionText, 11.0, FontWeight::Semibold, Color::label(), 1);
                action->setTextAlignment(uiui::TextAlignment::Center);
                action->setFrame({0.0, 4.5, 52.0, 16.0});
                pill->addSubview(action);
                row->contentView()->addSubview(pill);
                const int index = i;
                attachTap(row, [this, index]() { if (emit) emit("resource|" + std::to_string(index)); });
                content->addSubview(row);
                y += rowH + 8.0;
            }
        } else {
            addInfoCard(y, usable, ltx ? "该条目暂无可用链接；点按上方「刷新磁力 / ed2k 链接」补链。" : "该条目暂无可用资源链接；可返回重试。");
        }
    }

    void rememberZoomSource(const std::shared_ptr<View> &source) {
        if (!source || !owner) return;
        const auto ownerPtr = owner->shared_from_this();
        const auto container = ownerPtr->superview();
        ipr::Rect rect{};
        if (!container || !momui::pageRectOfViewInContainer(source, container, rect)) return;
        zoomPendingSource = momui::PageZoomAnchor{
            rect, source->layer() ? source->layer()->cornerRadius() : 0.0,
        };
        zoomPendingTimestamp = zoomClockSeconds();
    }

    std::optional<momui::PageZoomAnchor> consumeZoomPending() {
        if (!zoomPendingSource) return std::nullopt;
        const bool fresh = zoomPendingTimestamp > 0.0 && (zoomClockSeconds() - zoomPendingTimestamp) <= 2.0;
        std::optional<momui::PageZoomAnchor> result = fresh ? zoomPendingSource : std::nullopt;
        zoomPendingSource.reset();
        zoomPendingTimestamp = -1.0;
        return result;
    }

    void attachCardTap(const std::shared_ptr<View> &view, std::function<void()> handler) {
        std::weak_ptr<View> weakView = view;
        const bool strongFeedback = selectedId == "jav" || selectedId == "huangguo";
        attachTap(view, [this, weakView, handler = std::move(handler)]() {
            if (const auto v = weakView.lock()) {
                rememberZoomSource(v);
            }
            if (handler) handler();
        }, strongFeedback ? 0.93 : 0.96, strongFeedback ? 0.76 : 0.78, strongFeedback);
    }

    std::optional<momui::PageZoomAnchor> edgeBackAnchor() {
        if (!owner) return std::nullopt;
        const auto it = zoomStageAnchors.find(stage);
        if (it == zoomStageAnchors.end()) return std::nullopt;
        const auto page = owner->shared_from_this();
        const auto origin = page->convertPointFromSuperview(it->second.rect.origin);
        if (!origin) return std::nullopt;
        return momui::PageZoomAnchor{
            ipr::Rect{origin->x, origin->y, it->second.rect.size.width, it->second.rect.size.height},
            it->second.sourceCornerRadius,
        };
    }

    void installInteractiveEdgeBack() {
        if (edgeBackPan || !owner) return;
        const auto page = owner->shared_from_this();
        momui::InteractiveEdgeBackController::Callbacks callbacks;
        callbacks.canBegin = [this]() {
            return stage != "list" && !onePlayerOpen && !oneSheetPresented && !onePanelOpen && !ltxAccountOpen;
        };
        callbacks.update = [this, page](double progress) {
            if (!scroll) return;
            momui::updatePageZoomInteraction(scroll, page, edgeBackAnchor().value_or(momui::PageZoomAnchor{}), progress);
        };
        callbacks.finish = [this]() { if (emit) emit("back"); };
        callbacks.cancel = [this]() { momui::cancelPageZoomInteraction(scroll); };
        edgeBackPan = momui::InteractiveEdgeBackController::attach(page, std::move(callbacks));
    }

    void rebuildContent() {
        coverLayoutCoalesceTimer.reset();
        coverLayoutRefreshPending = false;
        coverReceivers.clear();
        pendingCoverLayoutPaths.clear();
        cardSlots.clear();
        cardWindowSyncPending = false;
        cardCacheClock = 0;
        cardCacheCount = 0;
        if (!built || !content) return;
        installInteractiveEdgeBack();
        const bool stageTransition = !lastRenderedStage.empty() && lastRenderedStage != stage;
        const bool stageTransitionForward = (lastRenderedStage == "list" || lastRenderedStage == "module") &&
                                            (stage == "module" || stage == "detail");
        std::optional<momui::PageZoomAnchor> returnZoomAnchor;
        std::shared_ptr<ScrollView> outgoingScroll;
        if (stageTransition && stageTransitionForward && scroll) {
            stageScrollOffsets[lastRenderedStage] = scroll->contentOffset();
        }
        if (stageTransition && !stageTransitionForward) {
            if (const auto it = zoomStageAnchors.find(lastRenderedStage); it != zoomStageAnchors.end()) {
                returnZoomAnchor = it->second;
                zoomStageAnchors.erase(it);
            }
        }
        if (returnZoomAnchor && scroll && owner) {
            // 返回 zoom 必须保留旧详情作为退出层；旧实现先 clearChildren，再缩放新列表，方向和对象都不对。
            outgoingScroll = scroll;
            outgoingScroll->setUserInteractionEnabled(false);
            scroll = std::make_shared<ScrollView>();
            scroll->setBackgroundColor(Color::clear());
            scroll->setContentInsetAdjustmentBehavior(uiui::ScrollViewContentInsetAdjustmentBehavior::Never);
            scroll->setAlwaysBounceVertical(true);
            scroll->setShowsVerticalScrollIndicator(true);
            scroll->setFrame({0.0, 0.0, owner->bounds().size.width, owner->bounds().size.height});
            content = std::make_shared<View>();
            content->setBackgroundColor(Color::clear());
            scroll->addSubview(content);
            scroll->setDelegate(scrollDelegate);
            owner->insertSubview(scroll, 0);
        }
        rebuildPending = false;
        themeMarkViews.clear();
        clearChildren(content);
        double windowW = owner->bounds().size.width;
        if (!(windowW > 0.0)) windowW = 390.0;
        double windowH = owner->bounds().size.height;
        if (!(windowH > 0.0)) windowH = 844.0;
        const auto metrics = mom::layout::metricsForCurrent(windowW, windowH);
        mom::layout::setActive(metrics);
        const double width = metrics.contentWidth;
        const double contentX = metrics.contentOffsetX();
        const double usable = metrics.usableWidth();
        lastContentWidth = width;
        lastContentOffsetX = contentX;
        double y = insets.top + 14.0;
        if (stage == "module") rebuildModule(width, usable, y);
        else if (stage == "detail") rebuildDetail(width, usable, y);
        else rebuildList(width, usable, y);
        y += 12.0;
        contentHeight = std::max(y + kBottomBarClearance + insets.bottom, windowH + 1.0);
        momui::resetPageTransition(content);
        content->setFrame({contentX, 0.0, width, contentHeight});
        scroll->setContentSize({windowW, contentHeight});
        if (outgoingScroll) {
            if (const auto it = stageScrollOffsets.find(stage); it != stageScrollOffsets.end()) {
                scroll->setContentOffset(it->second, false);
            }
        }
        if (!lastRenderedStage.empty() && lastRenderedStage != stage) {
            const bool forward = stageTransitionForward;
            std::optional<momui::PageZoomAnchor> zoomAnchor;
            if (forward) {
                zoomAnchor = consumeZoomPending();
                if (zoomAnchor) zoomStageAnchors[stage] = *zoomAnchor;
            } else {
                zoomAnchor = returnZoomAnchor;
            }
            const auto page = owner ? owner->shared_from_this() : nullptr;
            const auto container = page ? page->superview() : nullptr;
            if (forward && zoomAnchor && page && container) {
                // 整页视图从卡片矩形原位展开（content 本身可能是多屏高的滚动内容，直接缩放会偏离视口）。
                momui::resetPageTransition(page);
                momui::animatePageInFromSource(page, container, zoomAnchor->rect, 0.0, {}, zoomAnchor->sourceCornerRadius);
            } else if (!forward && zoomAnchor && outgoingScroll && page) {
                momui::resetPageTransition(page);
                // 锚点记录于 owner 的父视图坐标；退出层是 owner 的直接子视图，先换算到 owner 局部坐标。
                const auto origin = page->convertPointFromSuperview(zoomAnchor->rect.origin);
                if (origin) {
                    const ipr::Rect localAnchor{origin->x, origin->y, zoomAnchor->rect.size.width, zoomAnchor->rect.size.height};
                    momui::animatePageIn(content, 0.0);
                    momui::animatePageOutToSource(outgoingScroll, page, localAnchor, [outgoingScroll](bool) {
                        // 退出层绝不会重新成为当前层；完成或取消都可移除，避免快速操作留下透明拦截层。
                        outgoingScroll->setHidden(true);
                        outgoingScroll->removeFromSuperview();
                        outgoingScroll->setUserInteractionEnabled(true);
                    }, zoomAnchor->sourceCornerRadius);
                } else {
                    outgoingScroll->removeFromSuperview();
                    momui::animatePageIn(content, 0.0);
                }
            } else {
                if (outgoingScroll) outgoingScroll->removeFromSuperview();
                momui::animatePageIn(content, 0.0);
            }
        }
        lastRenderedStage = stage;
        if (stage == "module") syncCardWindow();
        rebuildOnePanel();
        rebuildOneSheet();
        syncLtxAccountOverlay();
        syncOnePlayerOverlay();
        owner->setNeedsLayout();
    }

    void layout() {
        if (!built || !owner) return;
        const auto size = owner->bounds().size;
        if (!(size.width > 0.0) || !(size.height > 0.0)) return;
        scroll->setFrame({0.0, 0.0, size.width, size.height});
        lastWidth = size.width; lastHeight = size.height;
        if (stage == "module") syncCardWindow();
        if (ltxMenuOpen) rebuildLtxMenu();
        if (filterMenuOpen) rebuildFilterMenu();
        if (onePanelOpen || !oneAccountMode.empty()) rebuildOnePanel();
        if (!ltxAccountMode.empty()) { ltxAccountSignature.clear(); syncLtxAccountOverlay(); }
        const auto metrics = mom::layout::metricsForCurrent(size.width, size.height);
        if (std::abs(lastContentWidth - metrics.contentWidth) > 0.5 ||
            std::abs(lastContentOffsetX - metrics.contentOffsetX()) > 0.5) rebuildContent();
        syncOnePlayerOverlay();
    }

    bool isOnePlayerOpen() const { return onePlayerOpen; }
};

DiscoverPageView::DiscoverPageView(EventCallback onEvent) : impl_(std::make_unique<Impl>()) {
    impl_->owner = this;
    impl_->emit = std::move(onEvent);
}

DiscoverPageView::~DiscoverPageView() = default;

void DiscoverPageView::prepare() {
    impl_->build();
}

void DiscoverPageView::setInsets(uiui::EdgeInsets insets) {
    const auto current = impl_->insets;
    if (std::abs(current.top - insets.top) < 0.01 && std::abs(current.left - insets.left) < 0.01 &&
        std::abs(current.bottom - insets.bottom) < 0.01 && std::abs(current.right - insets.right) < 0.01) {
        return;
    }
    impl_->insets = insets;
    if (impl_->built) impl_->rebuildContent();
}

void DiscoverPageView::applyState(const std::string &payload) {
    impl_->applyState(payload);
}

void DiscoverPageView::setScrollObserver(std::function<void(uiui::ScrollView &)> observer) {
    impl_->scrollObserver = std::move(observer);
}

void DiscoverPageView::presentOneFrame(int width, int height, const uint8_t *rgbaBottomUp, size_t size) {
    if (!impl_ || !impl_->onePlayerControlsBuilt || !impl_->onePlayerOpen || !rgbaBottomUp ||
        width <= 0 || height <= 0 || !impl_->onePlayerSource || !impl_->onePlayerVideo) {
        return;
    }
    impl_->onePlayerFrameWidth = width;
    impl_->onePlayerFrameHeight = height;
    impl_->onePlayerSource->update(width, height, rgbaBottomUp, size);
    if (!impl_->onePlayerSource->hasFrame()) return;
    impl_->onePlayerVideo->setImage(uiui::Image::fromSource(impl_->onePlayerSource, 1.0));
    impl_->onePlayerVideo->setHidden(false);
    impl_->onePlayerHasFrame = true;
}

bool DiscoverPageView::isOnePlayerOpen() const {
    return impl_ && impl_->isOnePlayerOpen();
}

void DiscoverPageView::updateCoverImage(const std::string &path) {
    if (!impl_ || path.empty()) return;
    impl_->updateCoverImage(path);
}

void DiscoverPageView::setOnePlaybackProgress(long long positionMs, long long durationMs, bool paused) {
    if (!impl_ || !impl_->onePlayerControlsBuilt || !impl_->onePlayerOpen || impl_->onePlayerScrubbing) return;
    impl_->onePlayerPositionMs = std::max(0LL, positionMs);
    if (durationMs > 0) impl_->onePlayerDurationMs = durationMs;
    const bool wasPaused = impl_->onePlayerPaused;
    impl_->onePlayerPaused = paused;
    if (paused != wasPaused) {
        if (paused) impl_->cancelOnePlayerHide();
        else impl_->scheduleOnePlayerHide();
    }
    impl_->applyOnePlayerProgressInternal(impl_->onePlayerPositionMs, impl_->onePlayerDurationMs);
    if (impl_->onePlayerPlayIcon) {
        impl_->onePlayerPlayIcon->setImage(flashui::iconImage(
            paused ? flashui::IconName::PlayFill : flashui::IconName::PauseFill
        ));
    }
}

void DiscoverPageView::setOnePlayerLive(
    long long networkSpeedBps, const std::string &caption, const std::string &subtitleStatus,
    const std::string &tracksData, const std::string &statsData
) {
    if (!impl_ || !impl_->onePlayerControlsBuilt || !impl_->onePlayerOpen) return;
    impl_->onePlayerNetworkSpeedBps = networkSpeedBps;
    if (impl_->onePlayerCaptionText != caption) impl_->onePlayerCaptionText = caption;
    if (impl_->onePlayerSubtitleStatus != subtitleStatus) impl_->onePlayerSubtitleStatus = subtitleStatus;
    if (impl_->onePlayerTracksData != tracksData) impl_->onePlayerTracksData = tracksData;
    if (impl_->onePlayerStatsData != statsData) impl_->onePlayerStatsData = statsData;
    impl_->syncOnePlayerOverlay();
}

bool DiscoverPageView::handleBack() {
    if (impl_->onePlayerOpen) {
        if (impl_->emit) impl_->emit("onePlayerClose");
        return true;
    }
    if (impl_->ltxAccountOpen) {
        if (!impl_->ltxAccountBusy) {
            if (impl_->emit) impl_->emit("ltxAccountClose");
        }
        return true;
    }
    if (impl_->onePanelOpen || !impl_->oneAccountMode.empty()) {
        if (!impl_->oneAccountBusy) {
            impl_->closedOnePanelMode = impl_->oneAccountMode;
            if (impl_->emit) impl_->emit("onePanelClose");
        }
        return true;
    }
    if (impl_->ltxMenuOpen) {
        impl_->closeLtxMenu();
        return true;
    }
    if (impl_->stage == "detail") {
        if (impl_->emit) impl_->emit("detailClose");
        return true;
    }
    if (impl_->stage == "module" || !impl_->selectedId.empty()) {
        if (impl_->emit) impl_->emit("moduleClose");
        return true;
    }
    return false;
}

void DiscoverPageView::layoutSubviews() {
    View::layoutSubviews();
    if (impl_) impl_->layout();
}

// =============================================================================================
// SubscriptionPageView
// =============================================================================================

struct SubscriptionPageView::Impl {
    struct SubscriptionItem {
        std::string id, kind, name, version, summary, meta, detail, formatLabel, author, fileName;
        int tagCount = 0;
        std::vector<std::string> tags;
        bool selected = false;
    };
    struct CatalogEntry {
        std::string name, author, version, summary, tags;
        bool installed = false;
    };
    struct ChannelEntry { std::string id, label; };
    struct SourceEntry { std::string name, url; };
    struct SourceItem {
        std::string id, title, subtitle, badge, tags, coverPath;
    };
    struct RelatedEntry {
        std::string id, title, subtitle, badge, coverPath;
    };
    struct WindowSlot {
        double top = 0.0;
        double height = 0.0;
        std::shared_ptr<View> host;
        std::function<std::shared_ptr<View>()> build;
        std::shared_ptr<View> card;
        bool mounted = false;
        long long stamp = 0;
    };

    View *owner = nullptr;
    std::function<void(const std::string &)> emit;
    std::function<void(ScrollView &)> scrollObserver;
    std::shared_ptr<ScrollView> scroll;
    std::shared_ptr<View> content;
    std::shared_ptr<PageScrollDelegate> scrollDelegate;
    bool built = false;
    bool rebuildPending = false;
    std::string lastPayload;
    std::string lastStructuralSignature;
    std::weak_ptr<momui::SearchBarView> sourceSearchBarView;
    double lastContentWidth = 0.0;
    double lastContentOffsetX = 0.0;
    std::string lastRenderedStage;
    std::shared_ptr<uiui::PanGestureRecognizer> edgeBackPan;
    std::optional<momui::PageZoomAnchor> zoomPendingSource;
    double zoomPendingTimestamp = -1.0;
    std::unordered_map<std::string, momui::PageZoomAnchor> zoomStageAnchors;
    std::unordered_map<std::string, ipr::Point> stageScrollOffsets;
    std::vector<WindowSlot> windowSlots;
    bool windowSyncPending = false;
    long long windowStamp = 0;
    int windowCacheCount = 0;
    double windowContentHeight = 0.0;
    double windowViewportHeight = 844.0;
    int catalogFilter = 0;
    bool recordSynopsisExpanded = false;
    bool channelMenuRecordMode = false;
    uiui::EdgeInsets insets;

    void updateSourceSearchOnly() {
        if (auto bar = sourceSearchBarView.lock()) {
            bar->setText(sourceQuery);
        }
    }

    void updateImportOverlayOnly() {
        auto input = importInput.lock();
        if (input && input->text() != importUrl) {
            input->setText(importUrl);
        }
        const bool canImport = !importUrl.empty() && !importBusy;
        const uint32_t accent = 0x7C5CFF;
        if (auto button = importActionButton.lock()) {
            button->setBackgroundColor(canImport ? mom::design::accentControl(accent)
                                                 : mom::design::adaptiveAccent(accent, 0.10f));
        }
        if (auto label = importActionLabel.lock()) {
            label->setTextColor(canImport ? Color::white() : Color::label());
        }
        if (auto icon = importActionIcon.lock()) {
            icon->setTintColor(canImport ? Color::white() : Color::label());
        }
    }

    std::string stage = "list";
    std::string notice;
    std::string selectedId;
    std::string gatePhase = "idle";
    std::string gateStatus;
    std::string gateUrl;
    std::string theme = "system";
    bool busy = false;
    bool importOpen = false;
    std::string importUrl;
    std::string importError;
    bool importBusy = false;
    std::string pendingDeleteKind;
    std::string pendingDeleteId;
    std::string pendingDeleteName;
    std::vector<std::shared_ptr<void>> menuDelegates;
    std::shared_ptr<View> importOverlay;
    std::shared_ptr<View> importPanel;
    std::shared_ptr<View> importDim;
    std::shared_ptr<momui::SpringSheetDrag> importDrag;
    std::weak_ptr<uiui::TextInputView> importInput;
    bool importPresented = false;
    std::shared_ptr<View> cookiePanelDim;
    std::shared_ptr<momui::SpringSheetDrag> cookiePanelDrag;
    bool cookiePanelPresented = false;
    std::weak_ptr<View> importActionButton;
    std::weak_ptr<Label> importActionLabel;
    std::weak_ptr<ImageView> importActionIcon;
    std::shared_ptr<View> deleteOverlay;
    std::shared_ptr<View> deletePanel;
    std::shared_ptr<View> cookiePanelOverlay;
    bool overlayPending = false;
    double lastOverlayW = 0.0;
    double lastOverlayH = 0.0;
    // 第六十四轮：订阅页内置播放器（Hub / BOX 共用，对齐 iOS HubPlayerView 播放层）。
    bool playerOpen = false;
    bool playerPaused = false;
    bool playerLoading = false;
    std::string playerTitle, playerSubtitle, playerError;
    bool playerControlsBuilt = false;
    bool playerHasFrame = false;
    bool playerScrubbing = false;
    long long playerPositionMs = 0;
    long long playerDurationMs = 0;
    long long playerScrubMs = 0;
    double playerTrackWidth = 0.0;
    double playerFrameWidth = 0.0;
    double playerFrameHeight = 0.0;
    std::shared_ptr<View> playerOverlay;
    std::shared_ptr<ImageView> playerVideo;
    std::shared_ptr<View> playerVideoTouch;
    std::shared_ptr<DiscoverFrameImageSource> playerSource;
    std::shared_ptr<VisualEffectView> playerBackButton;
    std::shared_ptr<ImageView> playerBackIcon;
    std::shared_ptr<Label> playerTitleLabel;
    std::shared_ptr<Label> playerSubtitleLabel;
    std::shared_ptr<VisualEffectView> playerCenterPlayButton;
    std::shared_ptr<ImageView> playerCenterPlayIcon;
    std::shared_ptr<Label> playerLoadingLabel;
    std::shared_ptr<Label> playerErrorLabel;
    std::shared_ptr<VisualEffectView> playerRetryButton;
    std::shared_ptr<VisualEffectView> playerBottomPanel;
    std::shared_ptr<Label> playerCurrentLabel;
    std::shared_ptr<Label> playerDurationLabel;
    std::shared_ptr<View> playerProgressTouch;
    std::shared_ptr<View> playerTrackBg;
    std::shared_ptr<View> playerTrackFill;
    std::shared_ptr<View> playerKnob;
    std::shared_ptr<OneProgressTarget> playerProgressTarget;
    std::vector<SubscriptionItem> hubItems;
    std::vector<SubscriptionItem> boxItems;
    bool catalogLoading = false;
    std::string catalogError;
    std::string catalogAccount;
    std::string catalogNickname;
    bool catalogChannelFrozen = false;
    bool catalogChannelChecked = false;
    bool catalogAuthBusy = false;
    std::string catalogAuthMessage;
    std::vector<CatalogEntry> catalogEntries;
    std::string detailKind;
    std::string detailTitle, detailMeta, detailSummary, detailSynopsis;
    std::vector<std::string> detailTags;
    std::vector<std::string> detailChannels;
    std::vector<SourceEntry> detailSources;
    std::string detailRecordWireId;
    bool sourceLoading = false;
    bool sourceLoadingMore = false;
    bool sourceChannelFallback = false;
    bool channelMenuOpen = false;
    bool channelMenuFilterMode = false;
    bool channelMenuDetailMode = false;
    bool sourceSynopsisExpanded = false;
    int boxFilterSelectedCount = 0;
    struct BoxFilterOption { std::string label; std::string value; bool selected = false; };
    struct BoxFilterDef { std::string key; std::string label; std::string selected; std::vector<BoxFilterOption> options; };
    std::vector<BoxFilterDef> boxFilters;
    std::shared_ptr<View> channelMenuOverlay;
    std::shared_ptr<View> channelMenuDim;
    std::shared_ptr<VisualEffectView> channelMenuPanel;
    std::string sourceRecordWireId;
    bool sourceDetailLiked = false;
    std::string sourceDetailCate, sourceDetailAuthor, sourceDetailCreatedAt, sourceDetailRating;
    std::vector<std::string> sourceDetailTags;
    std::vector<std::string> sourceDetailImages;
    std::vector<std::string> sourceDetailEpisodeShort;
    std::vector<int> sourceDetailEpisodeNumbers;
    std::vector<std::string> sourceDetailSeasonTitles;
    std::vector<int> sourceDetailSeasonSelected;
    std::vector<std::string> sourceDetailVideos;
    std::vector<RelatedEntry> sourceDetailRelated;
    int sourceDetailActiveEpisode = 0;
    std::string sourceDetailResumeText;
    bool cookiePanelOpen = false;
    int cookieCount = 0;
    std::string cookieOrigins, cookieMessage;
    std::vector<std::string> cookieDomains;
    int sourceDetailVisibleLimit = 20;
    std::string lastSourceDetailId;
    std::string sourceError;
    std::string sourceTitle, sourceSubtitle, sourceQuery, sourceSelectedChannel, sourceTotalLabel;
    std::vector<ChannelEntry> sourceChannels;
    std::vector<SourceItem> sourceItems;
    bool sourceHasMore = false;
    bool sourceDetailLoading = false;
    bool sourceDetailPlaying = false;
    std::string sourceDetailError, sourceDetailMessage;
    bool sourceDetailPresent = false;
    std::string sourceDetailId, sourceDetailTitle, sourceDetailKind, sourceDetailMeta, sourceDetailCover, sourceDetailDescription;
    std::vector<std::string> sourceDetailEpisodes;
    struct CoverReceiver {
        std::weak_ptr<ImageView> imageView;
        std::weak_ptr<View> placeholder;
        int maxDim = 640;
    };
    std::map<std::string, std::vector<CoverReceiver>> coverReceivers;
    std::map<std::string, std::vector<int>> coverRequestedDims;
    std::shared_ptr<uiui::Timer> coverDrainTimer;
    uint64_t lastCoverSequence = 0;
    std::unordered_set<std::string> pendingCoverLayoutPaths;
    std::shared_ptr<uiui::Timer> coverLayoutCoalesceTimer;
    bool coverLayoutRefreshPending = false;
    double cardHeight = 0.0;
    double infoHeight = 0.0;
    double emptyHeight = 0.0;

    void build() {
        if (built) return;
        built = true;
        owner->setBackgroundColor(Color::clear());
        scroll = std::make_shared<ScrollView>();
        scroll->setBackgroundColor(Color::clear());
        scroll->setContentInsetAdjustmentBehavior(uiui::ScrollViewContentInsetAdjustmentBehavior::Never);
        scroll->setAlwaysBounceVertical(true);
        scroll->setShowsVerticalScrollIndicator(true);
        content = std::make_shared<View>();
        content->setBackgroundColor(Color::clear());
        scroll->addSubview(content);
        scrollDelegate = std::make_shared<PageScrollDelegate>([this](ScrollView &sv) {
            if (scrollObserver) scrollObserver(sv);
            scheduleWindowSync();
        });
        scroll->setDelegate(scrollDelegate);
        owner->addSubview(scroll);
        channelMenuOverlay = std::make_shared<View>();
        channelMenuOverlay->setBackgroundColor(Color::clear());
        channelMenuOverlay->setHidden(true);
        channelMenuDim = std::make_shared<View>();
        channelMenuDim->setBackgroundColor(Color(0.0f, 0.0f, 0.0f, 0.12f));
        channelMenuOverlay->addSubview(channelMenuDim);
        attachTap(channelMenuDim, [this]() { closeChannelMenu(); });
        owner->addSubview(channelMenuOverlay);
        buildPlayerOverlay();
        rebuildContent();
    }

    void applyState(const std::string &payload) {
        const bool changed = payload != lastPayload;
        if (!changed) return;
        lastPayload = payload;
        const std::string structuralSignature = subscriptionStructuralSignature(payload);
        const bool structureChanged = structuralSignature != lastStructuralSignature;
        lastStructuralSignature = structuralSignature;
        const auto values = parseStatePayload(payload);
        const std::string previousStage = stage;
        stage = valueOf(values, "stage", "list");
        if (stage != previousStage) {
            catalogFilter = 0;
            recordSynopsisExpanded = false;
            channelMenuRecordMode = false;
        }
        notice = valueOf(values, "notice");
        selectedId = valueOf(values, "selected");
        gatePhase = valueOf(values, "gatePhase", "idle");
        gateStatus = valueOf(values, "gateStatus");
        gateUrl = valueOf(values, "gateUrl");
        busy = flagOf(values, "busy");
        importOpen = flagOf(values, "importOpen");
        importUrl = valueOf(values, "importUrl", "");
        importError = valueOf(values, "importError", "");
        importBusy = flagOf(values, "importBusy");
        theme = valueOf(values, "theme", "system");
        hubItems.clear();
        const int hubCount = intOf(values, "hubCount");
        for (int i = 0; i < hubCount; ++i) {
            const std::string prefix = "hub." + std::to_string(i) + ".";
            SubscriptionItem item;
            item.id = valueOf(values, prefix + "id");
            item.kind = "hub";
            item.name = valueOf(values, prefix + "name");
            item.version = valueOf(values, prefix + "version");
            item.summary = valueOf(values, prefix + "summary");
            item.meta = valueOf(values, prefix + "meta");
            item.detail = valueOf(values, prefix + "sources");
            item.formatLabel = valueOf(values, prefix + "format", "JSON");
            item.author = valueOf(values, prefix + "author");
            item.fileName = valueOf(values, prefix + "fileName");
            item.tagCount = intOf(values, prefix + "tagCount");
            item.selected = flagOf(values, prefix + "selected");
            if (!item.id.empty()) hubItems.push_back(std::move(item));
        }
        boxItems.clear();
        const int boxCount = intOf(values, "boxCount");
        for (int i = 0; i < boxCount; ++i) {
            const std::string prefix = "box." + std::to_string(i) + ".";
            SubscriptionItem item;
            item.id = valueOf(values, prefix + "id");
            item.kind = "box";
            item.name = valueOf(values, prefix + "name");
            item.version = valueOf(values, prefix + "version");
            item.summary = valueOf(values, prefix + "summary");
            item.meta = valueOf(values, prefix + "meta");
            item.detail = valueOf(values, prefix + "detail");
            item.formatLabel = valueOf(values, prefix + "format", "BOX");
            item.selected = flagOf(values, prefix + "selected");
            if (!item.id.empty()) boxItems.push_back(std::move(item));
        }
        catalogLoading = flagOf(values, "catalogLoading");
        catalogError = valueOf(values, "catalogError");
        catalogAccount = valueOf(values, "catalogAccount");
        catalogNickname = valueOf(values, "catalogNickname");
        catalogChannelFrozen = flagOf(values, "catalogChannelFrozen");
        catalogChannelChecked = flagOf(values, "catalogChannelChecked");
        catalogAuthBusy = flagOf(values, "catalogAuthBusy");
        catalogAuthMessage = valueOf(values, "catalogAuthMessage");
        catalogEntries.clear();
        const int catalogCount = intOf(values, "catalogCount");
        for (int i = 0; i < catalogCount; ++i) {
            const std::string prefix = "catalog." + std::to_string(i) + ".";
            CatalogEntry entry;
            entry.name = valueOf(values, prefix + "name");
            entry.author = valueOf(values, prefix + "author");
            entry.version = valueOf(values, prefix + "version");
            entry.summary = valueOf(values, prefix + "summary");
            entry.tags = valueOf(values, prefix + "tags");
            entry.installed = flagOf(values, prefix + "installed");
            catalogEntries.push_back(std::move(entry));
        }
        detailKind = valueOf(values, "detailKind");
        detailTitle = valueOf(values, "detailTitle");
        detailMeta = valueOf(values, "detailMeta");
        detailSummary = valueOf(values, "detailSummary");
        detailSynopsis = valueOf(values, "detailSynopsis");
        detailTags.clear();
        const int detailTagCount = intOf(values, "detailTagCount");
        for (int i = 0; i < detailTagCount; ++i) detailTags.push_back(valueOf(values, "detailTag." + std::to_string(i)));
        detailChannels.clear();
        const int detailChannelCount = intOf(values, "detailChannelCount");
        for (int i = 0; i < detailChannelCount; ++i) detailChannels.push_back(valueOf(values, "detailChannel." + std::to_string(i)));
        detailSources.clear();
        const int detailSourceCount = intOf(values, "detailSourceCount");
        for (int i = 0; i < detailSourceCount; ++i) {
            const std::string prefix = "detailSource." + std::to_string(i) + ".";
            detailSources.push_back({valueOf(values, prefix + "name"), valueOf(values, prefix + "url")});
        }
        detailRecordWireId = selectedId;
        sourceLoading = flagOf(values, "sourceLoading");
        sourceLoadingMore = flagOf(values, "sourceLoadingMore");
        sourceError = valueOf(values, "sourceError");
        sourceTitle = valueOf(values, "sourceTitle");
        sourceSubtitle = valueOf(values, "sourceSubtitle");
        sourceQuery = valueOf(values, "sourceQuery");
        sourceSelectedChannel = valueOf(values, "sourceSelectedChannel");
        sourceTotalLabel = valueOf(values, "sourceTotalLabel");
        sourceChannelFallback = flagOf(values, "sourceChannelFallback");
        if (stage != "source" || selectedId != sourceRecordWireId) {
            sourceRecordWireId = selectedId;
            channelMenuOpen = false;
            channelMenuFilterMode = false;
            channelMenuDetailMode = false;
            if (channelMenuPanel) { channelMenuPanel->removeFromSuperview(); channelMenuPanel.reset(); }
            if (channelMenuOverlay) channelMenuOverlay->setHidden(true);
        }
        sourceChannels.clear();
        const int sourceChannelCount = intOf(values, "sourceChannelCount");
        for (int i = 0; i < sourceChannelCount; ++i) {
            const std::string prefix = "sourceChannel." + std::to_string(i) + ".";
            sourceChannels.push_back({valueOf(values, prefix + "id"), valueOf(values, prefix + "label")});
        }
        boxFilters.clear();
        boxFilterSelectedCount = intOf(values, "boxFilterSelectedCount");
        const int boxFilterCount = intOf(values, "boxFilterCount");
        for (int i = 0; i < boxFilterCount; ++i) {
            const std::string prefix = "boxFilter." + std::to_string(i) + ".";
            BoxFilterDef def;
            def.key = valueOf(values, prefix + "key");
            def.label = valueOf(values, prefix + "label");
            def.selected = valueOf(values, prefix + "selected");
            const int optionCount = intOf(values, prefix + "optionCount");
            for (int j = 0; j < optionCount; ++j) {
                BoxFilterOption option;
                option.label = valueOf(values, prefix + "option." + std::to_string(j) + ".label");
                option.value = valueOf(values, prefix + "option." + std::to_string(j) + ".value");
                option.selected = flagOf(values, prefix + "option." + std::to_string(j) + ".selected");
                if (!option.value.empty()) def.options.push_back(std::move(option));
            }
            if (!def.key.empty() && !def.options.empty()) boxFilters.push_back(std::move(def));
        }
        sourceItems.clear();
        const int sourceItemCount = intOf(values, "sourceItemCount");
        for (int i = 0; i < sourceItemCount; ++i) {
            const std::string prefix = "sourceItem." + std::to_string(i) + ".";
            SourceItem item;
            item.id = valueOf(values, prefix + "id");
            item.title = valueOf(values, prefix + "title");
            item.subtitle = valueOf(values, prefix + "subtitle");
            item.badge = valueOf(values, prefix + "badge");
            item.tags = valueOf(values, prefix + "tags");
            item.coverPath = valueOf(values, prefix + "cover");
            if (!item.id.empty() || !item.title.empty()) sourceItems.push_back(std::move(item));
        }
        sourceHasMore = flagOf(values, "sourceHasMore");
        sourceDetailLoading = flagOf(values, "sourceDetailLoading");
        sourceDetailPlaying = flagOf(values, "sourceDetailPlaying");
        sourceDetailLiked = flagOf(values, "sourceDetailLiked");
        sourceDetailError = valueOf(values, "sourceDetailError");
        sourceDetailMessage = valueOf(values, "sourceDetailMessage");
        sourceDetailPresent = flagOf(values, "sourceDetailCount");
        sourceDetailId = valueOf(values, "sourceDetail.id");
        sourceDetailTitle = valueOf(values, "sourceDetail.title");
        sourceDetailKind = valueOf(values, "sourceDetail.kind");
        sourceDetailMeta = valueOf(values, "sourceDetail.meta");
        sourceDetailCover = valueOf(values, "sourceDetail.cover");
        sourceDetailDescription = valueOf(values, "sourceDetail.description");
        sourceDetailCate = valueOf(values, "sourceDetail.cate");
        sourceDetailAuthor = valueOf(values, "sourceDetail.author");
        sourceDetailCreatedAt = valueOf(values, "sourceDetail.createdAt");
        sourceDetailRating = valueOf(values, "sourceDetail.rating");
        sourceDetailMeta = valueOf(values, "sourceDetail.meta");
        if (sourceDetailId != lastSourceDetailId) {
            lastSourceDetailId = sourceDetailId;
            sourceDetailVisibleLimit = 20;
            sourceSynopsisExpanded = false;
        }
        sourceDetailTags.clear();
        const int sourceDetailTagCount = intOf(values, "sourceDetail.tagCount");
        for (int i = 0; i < sourceDetailTagCount; ++i) sourceDetailTags.push_back(valueOf(values, "sourceDetail.tag." + std::to_string(i)));
        sourceDetailImages.clear();
        const int sourceDetailImageCount = intOf(values, "sourceDetail.imageCount");
        for (int i = 0; i < sourceDetailImageCount; ++i) {
            sourceDetailImages.push_back(valueOf(values, "sourceDetail.image." + std::to_string(i)));
        }
        sourceDetailEpisodes.clear();
        sourceDetailEpisodeShort.clear();
        sourceDetailEpisodeNumbers.clear();
        const int episodeCount = intOf(values, "sourceDetail.episodeCount");
        for (int i = 0; i < episodeCount; ++i) {
            sourceDetailEpisodes.push_back(valueOf(values, "sourceDetail.episode." + std::to_string(i)));
            sourceDetailEpisodeShort.push_back(valueOf(values, "sourceDetail.episodeShort." + std::to_string(i)));
            sourceDetailEpisodeNumbers.push_back(intOf(values, "sourceDetail.episodeNumber." + std::to_string(i)));
        }
        sourceDetailActiveEpisode = intOf(values, "sourceDetailActiveEpisode");
        sourceDetailResumeText = valueOf(values, "sourceDetailResumeText");
        sourceDetailSeasonTitles.clear();
        sourceDetailSeasonSelected.clear();
        const int seasonCount = intOf(values, "sourceDetail.seasonCount");
        for (int i = 0; i < seasonCount; ++i) {
            const std::string prefix = "sourceDetail.season." + std::to_string(i) + ".";
            const std::string seasonTitle = valueOf(values, prefix + "title");
            if (seasonTitle.empty()) continue;
            sourceDetailSeasonTitles.push_back(seasonTitle);
            sourceDetailSeasonSelected.push_back(intOf(values, prefix + "selected"));
        }
        sourceDetailVideos.clear();
        const int sourceVideoCount = intOf(values, "sourceDetail.videoCount");
        for (int i = 0; i < sourceVideoCount; ++i) sourceDetailVideos.push_back(valueOf(values, "sourceDetail.video." + std::to_string(i)));
        sourceDetailRelated.clear();
        const int relatedCount = intOf(values, "sourceDetail.relatedCount");
        for (int i = 0; i < relatedCount; ++i) {
            RelatedEntry related;
            const std::string prefix = "sourceDetail.related." + std::to_string(i) + ".";
            related.id = valueOf(values, prefix + "id");
            related.title = valueOf(values, prefix + "title");
            related.subtitle = valueOf(values, prefix + "subtitle");
            related.badge = valueOf(values, prefix + "badge");
            related.coverPath = valueOf(values, prefix + "cover");
            if (!related.title.empty()) sourceDetailRelated.push_back(std::move(related));
        }
        cookiePanelOpen = flagOf(values, "cookiePanelOpen");
        {
            const bool wasOpen = playerOpen;
            playerOpen = flagOf(values, "playerOpen");
            playerTitle = valueOf(values, "playerTitle");
            playerSubtitle = valueOf(values, "playerSubtitle");
            playerPaused = flagOf(values, "playerPaused");
            playerLoading = flagOf(values, "playerLoading");
            playerError = valueOf(values, "playerError");
            if (wasOpen != playerOpen) {
                if (!playerOpen) playerHasFrame = false;
                playerScrubbing = false;
            }
        }
        cookieCount = intOf(values, "cookieCount");
        cookieOrigins = valueOf(values, "cookieOrigins");
        cookieMessage = valueOf(values, "cookieMessage");
        cookieDomains.clear();
        const int cookieDomainCount = intOf(values, "cookieDomainCount");
        for (int i = 0; i < cookieDomainCount; ++i) cookieDomains.push_back(valueOf(values, "cookieDomain." + std::to_string(i)));
        syncPlayerOverlay();
        if (structureChanged) {
            overlayPending = true;
            if (changed) scheduleRebuild();
        } else {
            // 第四十六轮：来源搜索逐字符输入只更新搜索栏标签/清除按钮，不重建整个来源页玻璃视图树。
            updateSourceSearchOnly();
            // 第七十二轮：订阅地址逐字符输入由 TextInputView 原地持有，不重建整个订阅导入弹层。
            updateImportOverlayOnly();
        }
    }

    void scheduleRebuild() {
        if (rebuildPending) return;
        rebuildPending = true;
        Impl *self = this;
        deferOnOwner(*owner, [self]() {
            self->rebuildPending = false;
            self->rebuildContent();
            self->rebuildOverlays();
        });
    }

    // 第三十七轮：订阅页封面同样走异步降采样解码 + LRU，主线程只贴图/登记占位。
    std::shared_ptr<const uiui::Image> cachedImage(const std::string &path, int maxPixelDimension = 640) {
        if (path.empty()) return nullptr;
        auto &decoder = mom::AsyncImageDecoder::shared();
        const std::string key = decoder.keyFor(path, maxPixelDimension);
        if (auto image = decoder.cached(key)) return image;
        requestCoverImage(path, maxPixelDimension);
        return nullptr;
    }

    void requestCoverImage(const std::string &path, int maxPixelDimension) {
        if (path.empty()) return;
        const int dim = mom::AsyncImageDecoder::normalizeDimension(maxPixelDimension);
        auto &dims = coverRequestedDims[path];
        if (std::find(dims.begin(), dims.end(), dim) == dims.end()) dims.push_back(dim);
        mom::AsyncImageDecoder::shared().request(path, dim, true);
        scheduleCoverDrain();
    }

    void scheduleCoverDrain() {
        if (!owner || coverDrainTimer) return;
        Impl *self = this;
        std::weak_ptr<View> weakOwner = owner->weak_from_this();
        auto timer = uiui::Timer::create(0.016, false, [self, weakOwner](uiui::Timer &) {
            if (weakOwner.expired()) return;
            self->coverDrainTimer.reset();
            self->drainDecodedCovers();
        });
        auto dispatcher = uiui::EventDispatcher::eventDispatcherForView(*owner);
        if (!dispatcher) return;
        coverDrainTimer = timer;
        dispatcher->addTimer(timer);
    }

    void scheduleCoverLayoutRefresh() {
        if (!owner || coverLayoutRefreshPending) return;
        Impl *self = this;
        std::weak_ptr<View> weakOwner = owner->weak_from_this();
        auto timer = uiui::Timer::create(0.12, false, [self, weakOwner](uiui::Timer &) {
            if (weakOwner.expired()) return;
            self->coverLayoutCoalesceTimer.reset();
            self->coverLayoutRefreshPending = false;
            const bool refreshStage = self->stage == "source" || self->stage == "sourceDetail" || self->stage == "detail";
            if (!refreshStage) return;
            if (!self->pendingCoverLayoutPaths.empty()) return;
            if (self->scroll && (self->scroll->isDragging() || self->scroll->isDecelerating())) {
                self->scheduleCoverLayoutRefresh();
                return;
            }
            self->rebuildContent();
        });
        if (auto dispatcher = uiui::EventDispatcher::eventDispatcherForView(*owner)) {
            coverLayoutRefreshPending = true;
            coverLayoutCoalesceTimer = timer;
            dispatcher->addTimer(timer);
        }
    }

    void drainDecodedCovers() {
        auto completed = mom::AsyncImageDecoder::shared().drain(lastCoverSequence);
        bool layoutAffected = false;
        for (const auto &entry : completed) {
            const std::string path = mom::AsyncImageDecoder::pathFromKey(entry.key);
            const size_t split = entry.key.rfind('\n');
            int dim = 640;
            if (split != std::string::npos) {
                try { dim = std::stoi(entry.key.substr(split + 1)); } catch (...) { dim = 640; }
            }
            if (entry.succeeded && !entry.image) {
                requestCoverImage(path, dim);
                continue;
            }
            if (!entry.image) {
                if (stage == "source" || stage == "sourceDetail" || stage == "detail") pendingCoverLayoutPaths.erase(path);
                continue;
            }
            auto it = coverReceivers.find(path);
            if (it != coverReceivers.end()) {
                std::vector<CoverReceiver> remaining;
                remaining.reserve(it->second.size());
                for (auto &receiver : it->second) {
                    auto imageView = receiver.imageView.lock();
                    if (!imageView || receiver.maxDim != dim) {
                        if (!receiver.imageView.expired()) remaining.push_back(std::move(receiver));
                        continue;
                    }
                    imageView->setImage(entry.image);
                    imageView->setHidden(false);
                    if (auto placeholder = receiver.placeholder.lock()) placeholder->setHidden(true);
                }
                if (remaining.empty()) coverReceivers.erase(it);
                else it->second = std::move(remaining);
            }
            if ((stage == "source" || stage == "sourceDetail" || stage == "detail") &&
                pendingCoverLayoutPaths.erase(path) > 0) {
                layoutAffected = true;
            }
        }
        // 瀑布流/详情按真实封面比例重排：等全部待布局封面完成后再合并一次重建，且避让滚动惯性。
        if (layoutAffected && pendingCoverLayoutPaths.empty() && owner) {
            scheduleCoverLayoutRefresh();
        }
        if (mom::AsyncImageDecoder::shared().hasOutstanding()) scheduleCoverDrain();
    }

    void updateCoverImage(const std::string &path) {
        if (path.empty()) return;
        auto &decoder = mom::AsyncImageDecoder::shared();
        decoder.clearFailedForPath(path);
        auto requested = coverRequestedDims.find(path);
        if (requested != coverRequestedDims.end() && !requested->second.empty()) {
            for (const int dim : requested->second) {
                decoder.request(path, dim);
                scheduleCoverDrain();
            }
        } else {
            decoder.request(path, 640);
            scheduleCoverDrain();
        }
        const auto receivers = coverReceivers.find(path);
        if (receivers == coverReceivers.end()) return;
        for (const auto &receiver : receivers->second) {
            const auto image = decoder.cached(decoder.keyFor(path, receiver.maxDim));
            if (!image) continue;
            if (auto imageView = receiver.imageView.lock()) {
                imageView->setImage(image);
                imageView->setHidden(false);
            }
            if (auto placeholder = receiver.placeholder.lock()) placeholder->setHidden(true);
        }
    }

    std::shared_ptr<View> makeCoverView(
        const std::string &coverPath, uint32_t accent, double width, double height, IconName fallback,
        int maxPixelDimension = 640
    ) {
        const auto holder = std::make_shared<View>();
        holder->setFrame({0.0, 0.0, width, height});
        holder->setBackgroundColor(hexColor(accent, 0.16f));
        holder->layer()->setCornerRadius(14.0);
        holder->layer()->setCornerCurve(ipr::CornerCurve::Continuous);
        holder->setClipsToBounds(true);
        holder->setUserInteractionEnabled(false);
        const int dim = mom::AsyncImageDecoder::normalizeDimension(maxPixelDimension);
        const auto image = cachedImage(coverPath, dim);
        auto imageView = std::make_shared<ImageView>(image);
        imageView->setFrame({0.0, 0.0, width, height});
        imageView->setContentGravity(ipr::ContentGravity::ResizeAspectFill);
        imageView->setClipsToBounds(true);
        imageView->setUserInteractionEnabled(false);
        imageView->setHidden(image == nullptr);
        holder->addSubview(imageView);
        std::shared_ptr<View> placeholder;
        if (!image) {
            const double side = std::min(width, height) * 0.34;
            auto icon = makeIconView(fallback, side, hexColor(accent, 0.9f));
            icon->setFrame({(width - side) / 2.0, (height - side) / 2.0, side, side});
            holder->addSubview(icon);
            placeholder = icon;
        }
        if (!coverPath.empty() && !image) {
            if (stage == "detail" || stage == "sourceDetail" || stage == "source") pendingCoverLayoutPaths.insert(coverPath);
            auto &receivers = coverReceivers[coverPath];
            if (receivers.size() > 96) receivers.erase(receivers.begin(), receivers.begin() + 48);
            receivers.push_back({imageView, placeholder, dim});
        }
        return holder;
    }

    std::shared_ptr<VisualEffectView> makeGlassButton(const std::string &title, IconName icon, double width) {
        const auto button = makePageGlassCard(23.0, true);
        auto label = makeLabel(title, 15.0, FontWeight::Semibold, Color::label(), 1);
        const double iconSide = 15.0;
        const double spacing = 7.0;
        const double textW = std::max(20.0, std::min(label->sizeThatFits({width - 24.0, 22.0}).width, width - 24.0 - iconSide - spacing));
        label->setFrame({0.0, 0.0, textW, 22.0});
        const double totalW = iconSide + spacing + textW;
        const double startX = std::max(8.0, (width - totalW) / 2.0);
        auto iconView = makeIconView(icon, iconSide, Color::label());
        iconView->setFrame({startX, (44.0 - iconSide) / 2.0, iconSide, iconSide});
        button->contentView()->addSubview(iconView);
        label->setFrame({startX + iconSide + spacing, 11.0, textW, 22.0});
        button->contentView()->addSubview(label);
        return button;
    }

    std::shared_ptr<VisualEffectView> makeActionPill(const std::string &title, IconName icon, double width, double height,
                                                     std::function<void()> onTap, uint32_t accent = 0x7C5CFF, bool tinted = false) {
        const auto button = makePageGlassCard(height / 2.0, true);
        if (tinted) button->setBackgroundColor(hexColor(accent, 0.20f));
        auto label = makeLabel(title, 14.0, FontWeight::Semibold, Color::label(), 1);
        const double iconSide = 16.0;
        const double spacing = 7.0;
        const double textW = std::min(label->sizeThatFits({width - 20.0, 20.0}).width, std::max(20.0, width - 20.0 - iconSide - spacing));
        label->setFrame({0.0, 0.0, textW, 20.0});
        const double totalW = iconSide + spacing + textW;
        const double startX = std::max(8.0, (width - totalW) / 2.0);
        auto iconView = makeIconView(icon, iconSide, tinted ? mom::design::adaptiveAccent(accent) : Color::label());
        iconView->setFrame({startX, (height - iconSide) / 2.0, iconSide, iconSide});
        button->contentView()->addSubview(iconView);
        label->setFrame({startX + iconSide + spacing, (height - 20.0) / 2.0, textW, 20.0});
        button->contentView()->addSubview(label);
        attachTap(button, [onTap = std::move(onTap)]() { if (onTap) onTap(); });
        return button;
    }

    void closeChannelMenu() {
        channelMenuOpen = false;
        channelMenuFilterMode = false;
        channelMenuDetailMode = false;
        channelMenuRecordMode = false;
        if (channelMenuPanel) { channelMenuPanel->removeFromSuperview(); channelMenuPanel.reset(); }
        if (channelMenuOverlay) channelMenuOverlay->setHidden(true);
    }

    void rebuildChannelMenu() {
        if (!channelMenuOpen || !channelMenuOverlay || !owner) return;
        if (channelMenuPanel) { channelMenuPanel->removeFromSuperview(); channelMenuPanel.reset(); }
        const auto size = owner->bounds().size;
        const double w = size.width > 0.0 ? size.width : 390.0;
        const double h = size.height > 0.0 ? size.height : 844.0;
        channelMenuOverlay->setFrame({0.0, 0.0, w, h});
        if (channelMenuDim) channelMenuDim->setFrame({0.0, 0.0, w, h});
        struct Row { std::string label; int index; std::string action; bool selected; };
        std::vector<Row> rows;
        if (channelMenuRecordMode) {
            if (detailKind != "box" && !detailKind.empty() && !detailRecordWireId.empty()) {
                rows.push_back({"分享 JSON", -1, "share|" + detailKind + "|" + detailRecordWireId, false});
            }
            rows.push_back({"重新加载订阅", -1, "refresh", false});
            if (!detailKind.empty() && !detailRecordWireId.empty()) {
                rows.push_back({"删除此订阅", -1, "delete|" + detailKind + "|" + detailRecordWireId, false});
            }
        } else if (channelMenuDetailMode) {
            rows.push_back({sourceDetailLiked ? "取消喜欢" : "喜欢", -1, "sourceDetailLike", sourceDetailLiked});
            rows.push_back({"重新加载详情", -1, "sourceDetailRetry", false});
            if (detailKind != "box") {
                rows.push_back({"站点验证与 Cookie" + (cookieCount > 0 ? " · " + std::to_string(cookieCount) + " 条" : ""),
                                -1, "hubCookiePanelOpen", false});
            }
        } else if (channelMenuFilterMode) {
            rows.push_back({"清除全部筛选", -1, "boxFilterClear", boxFilterSelectedCount == 0});
            for (const auto &filter : boxFilters) {
                for (const auto &option : filter.options) {
                    const std::string label = filter.label + "：" + option.label;
                    std::string action = "boxFilter|" + filter.key + "|" + (option.selected ? std::string() : option.value);
                    rows.push_back({label, -1, std::move(action), option.selected});
                }
            }
        } else {
            rows.push_back({"首页", -1, "", sourceSelectedChannel.empty()});
            for (int i = 0; i < static_cast<int>(sourceChannels.size()); ++i) {
                rows.push_back({sourceChannels[static_cast<size_t>(i)].label, i, "",
                                sourceChannels[static_cast<size_t>(i)].id == sourceSelectedChannel});
            }
        }
        const double menuW = std::min(w - 32.0, 278.0);
        const double rowH = 42.0;
        const double titleH = 34.0;
        const double maxHeight = std::max(160.0, h - insets.top - 112.0);
        const double contentH = std::max(rowH, rowH * static_cast<double>(rows.size()));
        const double height = std::min(maxHeight, titleH + contentH + 10.0);
        const double x = std::max(16.0, w - 16.0 - menuW);
        double y = insets.top + 104.0;
        if (y + height > h - 24.0) y = std::max(insets.top + 12.0, h - height - 24.0);
        const auto panel = makeGlassCard(18.0, true);
        channelMenuPanel = panel;
        panel->setFrame({x, y, menuW, height});
        const std::string menuTitle = channelMenuRecordMode
            ? "订阅操作"
            : (channelMenuDetailMode
                ? "详情操作"
                : (channelMenuFilterMode
                    ? (boxFilterSelectedCount > 0 ? "BOX 筛选（已选 " + std::to_string(boxFilterSelectedCount) + " 项）" : "BOX 筛选")
                    : (sourceChannelFallback ? "选择频道（自动回退）" : "选择频道")));
        auto title = makeLabel(menuTitle, 12.0, FontWeight::Semibold, Color::secondaryLabel(), 1);
        title->setFrame({16.0, 9.0, menuW - 32.0, 18.0});
        panel->contentView()->addSubview(title);

        const double listW = menuW - 16.0;
        auto scroll = std::make_shared<ScrollView>();
        scroll->setFrame({8.0, titleH, listW, height - titleH - 4.0});
        scroll->setBackgroundColor(Color::clear());
        scroll->setShowsVerticalScrollIndicator(false);
        scroll->setShowsHorizontalScrollIndicator(false);
        scroll->setClipsToBounds(true);
        auto listContent = std::make_shared<View>();
        listContent->setBackgroundColor(Color::clear());
        listContent->setFrame({0.0, 0.0, listW, contentH + 4.0});
        for (int i = 0; i < static_cast<int>(rows.size()); ++i) {
            const auto &rowSpec = rows[static_cast<size_t>(i)];
            auto row = std::make_shared<View>();
            row->setBackgroundColor(rowSpec.selected ? Color::label().withAlphaComponent(0.08f) : Color());
            row->layer()->setCornerRadius(11.0);
            row->layer()->setCornerCurve(ipr::CornerCurve::Continuous);
            row->setFrame({0.0, static_cast<double>(i) * rowH, listW, rowH - 4.0});
            auto text = makeLabel(rowSpec.label, 13.5, rowSpec.selected ? FontWeight::Semibold : FontWeight::Regular, Color::label(), 1);
            text->setFrame({12.0, 9.0, listW - 48.0, 20.0});
            row->addSubview(text);
            if (rowSpec.selected) {
                auto check = makeIconView(IconName::Checkmark, 15.0, mom::design::adaptiveAccent(0x7C5CFF));
                check->setFrame({listW - 31.0, 10.5, 15.0, 15.0});
                row->addSubview(check);
            }
            const int index = rowSpec.index;
            const std::string action = rowSpec.action;
            attachTap(row, [this, index, action]() {
                deferOnOwner(*owner, [this, index, action]() {
                    closeChannelMenu();
                    if (emit) {
                        if (!action.empty()) emit(action);
                        else emit("sourceChannel|" + std::to_string(index));
                    }
                });
            });
            listContent->addSubview(row);
        }
        scroll->addSubview(listContent);
        scroll->setContentSize({listW, contentH + 4.0});
        panel->contentView()->addSubview(scroll);
        channelMenuOverlay->addSubview(panel);
    }

    void rebuildPostTags(double &y, double usable) {
        if (sourceDetailTags.empty()) return;
        const double gap = 8.0;
        double cx = mom::layout::margin();
        double cy = y;
        for (const auto &tag : sourceDetailTags) {
            const double chipW = std::min(usable, 24.0 + static_cast<double>(tag.size()) * 13.0);
            if (cx > mom::layout::margin() && cx + chipW > mom::layout::margin() + usable + 0.5) {
                cx = mom::layout::margin();
                cy += 32.0 + gap;
            }
            const auto chip = makePageGlassCard(15.0, true);
            chip->setFrame({cx, cy, chipW, 32.0});
            auto label = makeLabel(tag, 12.0, FontWeight::Medium, Color::secondaryLabel(), 1);
            label->setFrame({12.0, 7.0, chipW - 24.0, 18.0});
            chip->contentView()->addSubview(label);
            content->addSubview(chip);
            cx += chipW + gap;
        }
        y = cy + 32.0 + 12.0;
    }

    std::shared_ptr<VisualEffectView> makeHeaderBack(double y) {
        auto button = makePageGlassCard(20.0, true);
        button->contentView()->addSubview(makeIconView(IconName::ChevronLeft, 17.0, Color::label()));
        button->contentView()->subviews().back()->setFrame({9.0, 9.0, 17.0, 17.0});
        attachTap(button, [this]() {
            if (emit) emit(stage == "catalog" ? "catalogBack" : (stage == "detail" ? "detailClose" : (stage == "sourceDetail" ? "sourceBack" : "sourceBack")));
        });
        button->setFrame({mom::layout::margin(), y, 36.0, 36.0});
        return button;
    }

    void addSubHeader(double &y, double width, const std::string &titleText, const std::string &subtitleText, const std::string &refreshEvent) {
        content->addSubview(makeHeaderBack(y));
        auto title = makeLabel(titleText, 20.0, FontWeight::Bold, Color::label(), 1);
        title->setFrame({mom::layout::margin() + 46.0, y - 1.0, std::max(80.0, width - 140.0), 25.0});
        content->addSubview(title);
        auto sub = makeLabel(subtitleText, 11.0, FontWeight::Regular, Color::secondaryLabel(), 1);
        sub->setFrame({mom::layout::margin() + 46.0, y + 20.0, std::max(80.0, width - 130.0), 15.0});
        content->addSubview(sub);
        if (!refreshEvent.empty()) {
            // 对齐 Swift 各发现页顶部刷新按钮：36×36 液态玻璃图标按钮（addHeader / 子页头部统一）。
            auto refresh = makePageGlassCard(20.0, true);
            refresh->contentView()->addSubview(makeIconView(IconName::Sync, 16.0, Color::label()));
            refresh->contentView()->subviews().back()->setFrame({10.0, 10.0, 16.0, 16.0});
            refresh->setFrame({width - 40.0, y, 36.0, 36.0});
            attachTap(refresh, [this, refreshEvent]() { if (emit) emit(refreshEvent); });
            content->addSubview(refresh);
        }
        y += 50.0;
    }

    std::shared_ptr<VisualEffectView> makeInfoCard(const std::string &text, double width) {
        const double textW = width - 32.0;
        auto label = makeLabel(text, 13.0, FontWeight::Regular, Color::secondaryLabel(), 0);
        infoHeight = std::min(measuredHeight(label, textW), 190.0) + 24.0;
        const auto card = makePageGlassCard(18.0, false);
        label->setFrame({16.0, 12.0, textW, infoHeight - 24.0});
        card->contentView()->addSubview(label);
        return card;
    }

    std::shared_ptr<VisualEffectView> buildGateCard(double width) {
        const double textW = width - 100.0;
        auto statusLabel = makeLabel(gateStatus.empty() ? "点按可发起过门验证" : gateStatus, 12.0,
                                     FontWeight::Regular, Color::secondaryLabel(), 0);
        const double statusH = std::min(measuredHeight(statusLabel, textW), 54.0);
        cardHeight = 62.0 + statusH;
        const auto card = makePageGlassCard(kCardRadius, true);
        const uint32_t accent = gateAccent(gatePhase);
        const auto tile = std::make_shared<View>();
        tile->setBackgroundColor(hexColor(accent, 0.18f));
        tile->layer()->setCornerRadius(12.0);
        tile->layer()->setCornerCurve(ipr::CornerCurve::Continuous);
        tile->setFrame({14.0, 14.0, 36.0, 36.0});
        tile->setUserInteractionEnabled(false);
        tile->addSubview(makeIconView(IconName::Key, 19.0, mom::design::adaptiveAccent(accent)));
        tile->subviews().back()->setFrame({8.5, 8.5, 19.0, 19.0});
        card->contentView()->addSubview(tile);
        auto title = makeLabel("LTX 过门会话（Hentai-Park 策略）", 15.0, FontWeight::Semibold, Color::label(), 1);
        title->setFrame({62.0, 13.0, textW + 8.0, 20.0});
        card->contentView()->addSubview(title);
        auto phase = makeLabel(gatePhaseTitle(gatePhase), 12.0, FontWeight::Medium, Color::label(), 1);
        phase->setFrame({62.0, 33.0, textW + 8.0, 17.0});
        card->contentView()->addSubview(phase);
        statusLabel->setFrame({16.0, 58.0, textW + 28.0, statusH});
        card->contentView()->addSubview(statusLabel);
        attachTap(card, [this]() { if (emit) emit("gate"); });
        return card;
    }

    std::shared_ptr<VisualEffectView> buildEmptyCard(double width) {
        const double textW = width - 36.0;
        auto title = makeLabel("还没有订阅", 17.0, FontWeight::Semibold, Color::label(), 1);
        auto body = makeLabel(
            "点按「导入订阅」选择 Hub JSON 订阅包或 BOX（WeBox）来源合集；点按「订阅广场」获取 Hub 广场订阅。\n"
            "Hub 与 BOX 使用独立存储、独立解析与独立运行时，导入时先识别 BOX 格式再回退 Hub JSON。",
            13.0, FontWeight::Regular, Color::secondaryLabel(), 0
        );
        const double bodyH = measuredHeight(body, textW);
        emptyHeight = 54.0 + bodyH + 16.0;
        const auto card = makePageGlassCard(kCardRadius, false);
        title->setFrame({18.0, 16.0, textW, 22.0});
        card->contentView()->addSubview(title);
        body->setFrame({18.0, 46.0, textW, bodyH});
        card->contentView()->addSubview(body);
        return card;
    }

    std::shared_ptr<View> makeBadge(const std::string &text, double fontSize, Color textColor, Color backgroundColor) {
        auto label = makeLabel(text, fontSize, FontWeight::Semibold, textColor, 1);
        const double textW = label->sizeThatFits({240.0, 20.0}).width;
        const double badgeW = std::max(28.0, textW + 14.0);
        auto badge = std::make_shared<View>();
        badge->setBackgroundColor(backgroundColor);
        badge->layer()->setCornerRadius(10.0);
        badge->layer()->setCornerCurve(ipr::CornerCurve::Continuous);
        badge->setFrame({0.0, 0.0, badgeW, 20.0});
        badge->setUserInteractionEnabled(false);
        label->setFrame({7.0, 2.0, badgeW - 14.0, 16.0});
        badge->addSubview(label);
        return badge;
    }

    void addSectionHeader(const std::string &title, int count, const std::string &badgeText, double &y, double width) {
        auto titleLabel = makeLabel(title, 20.0, FontWeight::Semibold, Color::label(), 1);
        static const Color countColor = Color::dynamic([](const uiui::TraitCollection &traits) {
            return traits.userInterfaceStyle == uiui::UserInterfaceStyle::Dark
                ? hexColor(0x8AB4FF) : hexColor(0x2563EB);
        });
        auto countLabel = makeLabel(std::to_string(count), 15.0, FontWeight::Semibold, countColor, 1);
        const double titleW = titleLabel->sizeThatFits({260.0, 28.0}).width;
        const double countW = countLabel->sizeThatFits({80.0, 24.0}).width;
        titleLabel->setFrame({mom::layout::margin() + 2.0, y, std::min(titleW + 6.0, width - 120.0), 26.0});
        content->addSubview(titleLabel);
        countLabel->setFrame({mom::layout::margin() + 8.0 + titleW, y + 4.0, countW + 8.0, 20.0});
        content->addSubview(countLabel);
        if (!badgeText.empty()) {
            auto badge = makeBadge(badgeText, 11.0, Color::secondaryLabel(), Color::label().withAlphaComponent(0.06f));
            const double badgeW = badge->bounds().size.width;
            badge->setFrame({width - mom::layout::margin() - badgeW + 2.0, y + 3.0, badgeW, 20.0});
            content->addSubview(badge);
        }
        y += 34.0;
    }

    // ── 第六十九轮：订阅页 / 订阅广场 / 订阅详情统一黄果海报风格，并把长列表改为视口窗口挂载 ─────
    static double posterCardHeight(double cardW) {
        const double coverW = cardW - 12.0;
        const double coverH = coverW * 4.0 / 3.0;
        return 6.0 + coverH + 7.0 + 36.0 + 3.0 + 16.0 + 6.0;
    }

    void addWindowedCard(double x, double top, double width, double height,
                         std::function<std::shared_ptr<View>()> build) {
        auto host = std::make_shared<View>();
        host->setBackgroundColor(Color());
        host->setFrame({x, top, width, height});
        content->addSubview(host);
        WindowSlot slot;
        slot.host = std::move(host);
        slot.top = top;
        slot.height = height;
        slot.build = std::move(build);
        windowSlots.push_back(std::move(slot));
    }

    void mountWindowSlot(WindowSlot &slot) {
        if (slot.mounted || !slot.host) return;
        if (!slot.card && slot.build) {
            slot.card = slot.build();
            if (!slot.card) return;
            ++windowCacheCount;
        }
        if (!slot.card) return;
        const auto hostFrame = slot.host->bounds();
        slot.card->setFrame({0.0, 0.0, hostFrame.size.width, hostFrame.size.height});
        slot.host->addSubview(slot.card);
        slot.mounted = true;
        slot.stamp = ++windowStamp;
    }

    void unmountWindowSlot(WindowSlot &slot) {
        if (!slot.mounted) return;
        if (slot.card && slot.host && slot.card->superview().get() == slot.host.get()) {
            slot.card->removeFromSuperview();
        }
        slot.mounted = false;
        slot.stamp = ++windowStamp;
        while (windowCacheCount > 24) {
            WindowSlot *oldest = nullptr;
            for (auto &other : windowSlots) {
                if (&other == &slot || other.mounted || !other.card) continue;
                if (!oldest || other.stamp < oldest->stamp) oldest = &other;
            }
            if (!oldest) break;
            oldest->card.reset();
            --windowCacheCount;
        }
    }

    // 源广场/来源订阅封面流只真实挂载视口上下 0.45 屏内的玻璃海报卡；空槽位仅用透明占位 View 撑滚动高度。
    // 这样源广场不再一次性创建几十张“整卡玻璃 + 嵌套导入玻璃胶囊”，来源页长列表滑动也不再持续捕获屏外玻璃。
    void syncWindow() {
        if (!scroll || windowSlots.empty()) return;
        double viewport = scroll->bounds().size.height;
        if (!(viewport > 10.0)) viewport = windowViewportHeight > 10.0 ? windowViewportHeight : 844.0;
        const double maxOffset = std::max(0.0, windowContentHeight - viewport);
        const double offset = std::max(0.0, std::min(scroll->contentOffset().y, maxOffset));
        const double margin = viewport * 0.45;
        const double low = offset - margin;
        const double high = offset + viewport + margin;
        for (auto &slot : windowSlots) {
            const bool want = slot.top + slot.height >= low && slot.top <= high;
            if (want && !slot.mounted) mountWindowSlot(slot);
            else if (!want && slot.mounted) unmountWindowSlot(slot);
        }
    }

    void scheduleWindowSync() {
        if (windowSyncPending || windowSlots.empty() || !owner) return;
        windowSyncPending = true;
        deferOnOwner(*owner, [this]() {
            windowSyncPending = false;
            syncWindow();
        });
    }

    std::shared_ptr<VisualEffectView> buildSubscriptionCard(const SubscriptionItem &item, double cardW) {
        const bool isBox = item.kind == "box";
        const uint32_t accent = isBox ? 0x2563EB : 0x7C5CFF;
        const double pad = 6.0;
        const double coverW = cardW - pad * 2.0;
        const double coverH = coverW * 4.0 / 3.0;
        const double cardH = posterCardHeight(cardW);
        const auto card = makePageGlassCard(16.0, true);
        card->setFrame({0.0, 0.0, cardW, cardH});
        const auto cover = makeCoverView("", accent, coverW, coverH, isBox ? IconName::Box : IconName::DocText);
        cover->setFrame({pad, pad, coverW, coverH});
        card->contentView()->addSubview(cover);
        auto formatBadge = makeBadge(isBox ? (item.formatLabel.empty() ? "BOX" : item.formatLabel)
                                           : (item.formatLabel.empty() ? "JSON" : item.formatLabel),
                                     10.0, Color::white(), hexColor(accent, 0.92f));
        formatBadge->setFrame({pad + 6.0, pad + 6.0, formatBadge->bounds().size.width, 20.0});
        card->contentView()->addSubview(formatBadge);
        if (!item.version.empty()) {
            auto versionBadge = makeBadge("v" + item.version, 10.0, Color::white(), hexColor(0x000000, 0.46f));
            const double vw = versionBadge->bounds().size.width;
            versionBadge->setFrame({pad + coverW - 6.0 - vw, pad + coverH - 6.0 - 20.0, vw, 20.0});
            card->contentView()->addSubview(versionBadge);
        }
        double cy = pad + coverH + 7.0;
        auto title = makeLabel(item.name.empty() ? "未命名订阅" : item.name, 13.0, FontWeight::Semibold, Color::label(), 2);
        title->setFrame({pad, cy, coverW, 36.0});
        card->contentView()->addSubview(title);
        cy += 36.0 + 3.0;
        std::string subText;
        if (isBox) {
            subText = !item.summary.empty() ? item.summary : item.meta;
        } else {
            subText = item.version.empty() ? item.author : ("v" + item.version + (item.author.empty() ? "" : " · " + item.author));
        }
        if (subText.empty()) subText = " ";
        auto sub = makeLabel(subText, 10.5, FontWeight::Regular, Color::secondaryLabel(), 1);
        sub->setFrame({pad, cy, coverW, 15.0});
        card->contentView()->addSubview(sub);
        attachCardTap(card, [this, kind = item.kind, id = item.id]() {
            if (emit) emit("select|" + kind + "|" + id);
        });
        const std::string kind = item.kind;
        const std::string id = item.id;
        const std::string itemName = item.name;
        const bool hub = !isBox;
        attachContextMenu(card, [this, kind, id, itemName, hub]() -> std::shared_ptr<uiui::Menu> {
            std::vector<std::shared_ptr<uiui::MenuElement>> actions;
            if (hub) {
                auto share = uiui::Action::create("分享 JSON", settingsui::iconImage(IconName::Share), "",
                                                  [this, kind, id](uiui::Action &) {
                                                      if (emit) emit("share|" + kind + "|" + id);
                                                  });
                actions.push_back(share);
            }
            auto del = uiui::Action::create("删除订阅", settingsui::iconImage(IconName::Trash), "",
                                            [this, kind, id, itemName](uiui::Action &) {
                                                pendingDeleteKind = kind;
                                                pendingDeleteId = id;
                                                pendingDeleteName = itemName;
                                                overlayPending = true;
                                                scheduleRebuild();
                                            });
            del->setAttributes(uiui::MenuElementAttributes::Destructive);
            actions.push_back(del);
            return uiui::Menu::create(actions);
        }, menuDelegates);
        return card;
    }

    void buildSubscriptionSection(const std::string &title, int count, const std::string &badgeText,
                                  const std::vector<SubscriptionItem> &items, double usable, double &y) {
        addSectionHeader(title, count, badgeText, y, usable);
        const double gap = 10.0;
        const double cardW = std::max(84.0, (usable - gap * 2.0) / 3.0);
        const double cardH = posterCardHeight(cardW);
        for (int rowStart = 0; rowStart < static_cast<int>(items.size()); rowStart += 3) {
            for (int col = 0; col < 3 && rowStart + col < static_cast<int>(items.size()); ++col) {
                const int index = rowStart + col;
                const auto item = items[static_cast<size_t>(index)];
                addWindowedCard(mom::layout::margin() + (cardW + gap) * static_cast<double>(col), y, cardW, cardH,
                                [this, item, cardW]() { return buildSubscriptionCard(item, cardW); });
            }
            y += cardH + gap;
        }
        y += 6.0;
    }

    void rebuildList(double width, double usable, double &y) {
        auto title = makeLabel("订阅", 34.0, FontWeight::Bold, Color::label(), 1);
        const double titleH = mom::design::scaledLineHeight(34.0);
        title->setFrame({mom::layout::margin(), y, usable, titleH});
        content->addSubview(title);
        y += titleH + 6.0;
        // 顶部动作：订阅广场 / 导入订阅（NativeLiquidGlassButtonStyle(.regular)）——按内容宽度左对齐，不拉伸整行等分。
        const double gap = 10.0;
        const double buttonW = std::min((usable - gap) / 2.0, 122.0);
        const double buttonH = 44.0;
        const std::vector<std::pair<std::string, IconName>> actions = {
            {"订阅广场", IconName::Scope},
            {"导入订阅", IconName::Plus},
        };
        const std::vector<std::string> events = {"catalog", "import"};
        for (size_t i = 0; i < actions.size(); ++i) {
            const auto button = makeGlassButton(actions[i].first, actions[i].second, buttonW);
            button->setFrame({mom::layout::margin() + (buttonW + gap) * static_cast<double>(i), y, buttonW, buttonH});
            const std::string action = events[i];
            attachTap(button, [this, action]() { if (emit) emit(action); });
            content->addSubview(button);
        }
        y += buttonH + 16.0;
        if (busy) {
            const auto loading = makeInfoCard("正在读取并识别订阅包（先识别 BOX，再回退 Hub JSON）…", usable);
            loading->setFrame({mom::layout::margin(), y, usable, infoHeight});
            content->addSubview(loading);
            y += infoHeight + 12.0;
        }
        if (!notice.empty()) {
            const auto noticeCard = makeInfoCard(notice, usable);
            noticeCard->setFrame({mom::layout::margin(), y, usable, infoHeight});
            content->addSubview(noticeCard);
            y += infoHeight + 12.0;
        }
        if (hubItems.empty() && boxItems.empty()) {
            if (!busy) {
                const auto empty = buildEmptyCard(usable);
                empty->setFrame({mom::layout::margin(), y, usable, emptyHeight});
                content->addSubview(empty);
                y += emptyHeight + 12.0;
            }
            return;
        }
        if (!hubItems.empty()) {
            buildSubscriptionSection("Hub 订阅", static_cast<int>(hubItems.size()), "hub · JSON", hubItems, usable, y);
        }
        if (!boxItems.empty()) {
            buildSubscriptionSection("BOX 订阅", static_cast<int>(boxItems.size()), "WeBox · JS", boxItems, usable, y);
        }
    }

    std::shared_ptr<View> makeCatalogFilterChip(const std::string &title, bool selected, double &outWidth) {
        auto probe = makeLabel(title, 12.5, selected ? FontWeight::Semibold : FontWeight::Medium, Color::label(), 1);
        const double rawW = probe->sizeThatFits(ipr::Size{260.0, 18.0}).width;
        outWidth = std::min(220.0, std::max(62.0, std::ceil(rawW) + 26.0));
        auto chip = std::make_shared<View>();
        chip->setBackgroundColor(selected ? mom::design::accentControl(0x7C5CFF) : Color::label().withAlphaComponent(0.075f));
        chip->layer()->setCornerRadius(18.0);
        chip->layer()->setCornerCurve(ipr::CornerCurve::Continuous);
        chip->setClipsToBounds(true);
        chip->setFrame({0.0, 0.0, outWidth, 36.0});
        auto label = makeLabel(title, 12.5, selected ? FontWeight::Semibold : FontWeight::Medium,
                               selected ? Color::white() : Color::label(), 1);
        label->setTextAlignment(uiui::TextAlignment::Center);
        label->setFrame({8.0, 9.0, outWidth - 16.0, 18.0});
        chip->addSubview(label);
        return chip;
    }

    std::shared_ptr<VisualEffectView> buildCatalogPosterCard(const CatalogEntry &entry, int index, double cardW) {
        const uint32_t accent = entry.installed ? 0x2EBD59 : 0x7C5CFF;
        const double pad = 6.0;
        const double coverW = cardW - pad * 2.0;
        const double coverH = coverW * 4.0 / 3.0;
        const double cardH = posterCardHeight(cardW);
        const auto card = makePageGlassCard(16.0, true);
        card->setFrame({0.0, 0.0, cardW, cardH});
        const auto cover = makeCoverView("", accent, coverW, coverH, IconName::DocText);
        cover->setFrame({pad, pad, coverW, coverH});
        card->contentView()->addSubview(cover);
        auto versionBadge = makeBadge(entry.version.empty() ? "Hub" : ("v" + entry.version), 10.0, Color::white(),
                                      hexColor(0x000000, 0.46f));
        versionBadge->setFrame({pad + 6.0, pad + 6.0, versionBadge->bounds().size.width, 20.0});
        card->contentView()->addSubview(versionBadge);
        auto actionBadge = makeBadge(entry.installed ? "已安装" : "导入", 10.0, Color::white(), hexColor(accent, 0.92f));
        const double aw = actionBadge->bounds().size.width;
        actionBadge->setFrame({pad + coverW - 6.0 - aw, pad + coverH - 6.0 - 20.0, aw, 20.0});
        card->contentView()->addSubview(actionBadge);
        double cy = pad + coverH + 7.0;
        auto title = makeLabel(entry.name.empty() ? "未命名订阅" : entry.name, 13.0, FontWeight::Semibold, Color::label(), 2);
        title->setFrame({pad, cy, coverW, 36.0});
        card->contentView()->addSubview(title);
        cy += 36.0 + 3.0;
        std::string subText = entry.author.empty() ? entry.tags : (entry.author + (entry.version.empty() ? "" : " · v" + entry.version));
        if (subText.empty()) subText = "Hub JSON";
        auto sub = makeLabel(subText, 10.5, FontWeight::Regular, Color::secondaryLabel(), 1);
        sub->setFrame({pad, cy, coverW, 15.0});
        card->contentView()->addSubview(sub);
        attachCardTap(card, [this, index, installed = entry.installed]() {
            if (!installed && emit) emit("catalogImport|" + std::to_string(index));
        });
        return card;
    }

    void rebuildCatalog(double width, double usable, double &y) {
        std::string catalogLabel = catalogAccount;
        if (!catalogNickname.empty() && catalogNickname != catalogAccount) {
            catalogLabel = catalogAccount.empty() ? catalogNickname : (catalogNickname + "（" + catalogAccount + "）");
        }
        addSubHeader(
            y,
            usable,
            "订阅广场",
            catalogLabel.empty() ? std::string("Hub 广场 · 作者 key 已登录") : ("Hub 广场 · 账号 " + catalogLabel),
            "catalogRefresh"
        );
        auto hint = makeLabel("从 hub.zxsos.codes 同步 Hub JSON 订阅包，点按封面下载并导入。", 12.0, FontWeight::Regular, Color::secondaryLabel(), 0);
        const double hintH = std::min(measuredHeight(hint, usable), 36.0);
        hint->setFrame({mom::layout::margin() + 2.0, y, usable - 4.0, hintH});
        content->addSubview(hint);
        y += hintH + 12.0;
        if (!notice.empty()) {
            const auto card = makeInfoCard(notice, usable);
            card->setFrame({mom::layout::margin(), y, usable, infoHeight});
            content->addSubview(card);
            y += infoHeight + 12.0;
        }
        if (catalogLoading) {
            const auto card = makeInfoCard("正在同步 Hub 订阅广场…", usable);
            card->setFrame({mom::layout::margin(), y, usable, infoHeight});
            content->addSubview(card);
            y += infoHeight + 12.0;
        }
        if (!catalogError.empty()) {
            const auto card = makeInfoCard(catalogError, usable);
            card->setFrame({mom::layout::margin(), y, usable, infoHeight});
            content->addSubview(card);
            y += infoHeight + 12.0;
            const auto retry = makeGlassButton("重新同步", IconName::Sync, 140.0);
            retry->setFrame({mom::layout::margin(), y, 140.0, 44.0});
            attachTap(retry, [this]() { if (emit) emit("catalogRefresh"); });
            content->addSubview(retry);
            y += 44.0 + 12.0;
        }
        if (catalogChannelChecked || catalogAuthBusy || !catalogAuthMessage.empty()) {
            const std::string authText = !catalogAuthMessage.empty()
                ? catalogAuthMessage
                : (catalogChannelFrozen
                    ? std::string("频道未关注：请先关注官方频道 @HGhubX，再点「刷新认证状态」恢复下载权限")
                    : std::string("已确认关注官方频道 @HGhubX，账号下载权限正常"));
            const auto card = makeInfoCard(authText, usable);
            card->setFrame({mom::layout::margin(), y, usable, infoHeight});
            content->addSubview(card);
            y += infoHeight + 12.0;
            if (catalogChannelFrozen && !catalogAuthBusy) {
                const auto refreshAuth = makeGlassButton("刷新认证状态", IconName::Sync, 176.0);
                refreshAuth->setFrame({mom::layout::margin(), y, 176.0, 44.0});
                attachTap(refreshAuth, [this]() { if (emit) emit("catalogChannelRefresh"); });
                content->addSubview(refreshAuth);
                y += 44.0 + 12.0;
            }
        }
        int installedCount = 0;
        for (const auto &entry : catalogEntries) {
            if (entry.installed) ++installedCount;
        }
        const int totalCount = static_cast<int>(catalogEntries.size());
        if (totalCount > 0) {
            struct FilterSpec { std::string label; int value; };
            const std::vector<FilterSpec> filters = {
                {"全部 " + std::to_string(totalCount), 0},
                {"未安装 " + std::to_string(totalCount - installedCount), 2},
                {"已安装 " + std::to_string(installedCount), 1},
            };
            double fx = mom::layout::margin();
            double fy = y;
            const double chipGap = 8.0;
            for (const auto &spec : filters) {
                double chipW = 0.0;
                auto chip = makeCatalogFilterChip(spec.label, catalogFilter == spec.value, chipW);
                if (fx > mom::layout::margin() && fx + chipW > mom::layout::margin() + usable + 0.5) {
                    fx = mom::layout::margin();
                    fy += 36.0 + chipGap;
                }
                chip->setFrame({fx, fy, chipW, 36.0});
                const int filterValue = spec.value;
                attachTap(chip, [this, filterValue]() {
                    deferOnOwner(*owner, [this, filterValue]() {
                        if (catalogFilter == filterValue) return;
                        catalogFilter = filterValue;
                        rebuildContent();
                    });
                });
                content->addSubview(chip);
                fx += chipW + chipGap;
            }
            y = fy + 36.0 + 12.0;
        }
        std::vector<int> visibleIndices;
        visibleIndices.reserve(catalogEntries.size());
        for (int i = 0; i < totalCount; ++i) {
            const bool installed = catalogEntries[static_cast<size_t>(i)].installed;
            if (catalogFilter == 1 && !installed) continue;
            if (catalogFilter == 2 && installed) continue;
            visibleIndices.push_back(i);
        }
        const double gap = 10.0;
        const double cardW = std::max(84.0, (usable - gap * 2.0) / 3.0);
        const double cardH = posterCardHeight(cardW);
        const int visibleCount = static_cast<int>(visibleIndices.size());
        for (int rowStart = 0; rowStart < visibleCount; rowStart += 3) {
            for (int col = 0; col < 3 && rowStart + col < visibleCount; ++col) {
                const int index = visibleIndices[static_cast<size_t>(rowStart + col)];
                const auto entry = catalogEntries[static_cast<size_t>(index)];
                addWindowedCard(mom::layout::margin() + (cardW + gap) * static_cast<double>(col), y, cardW, cardH,
                                [this, entry, index, cardW]() { return buildCatalogPosterCard(entry, index, cardW); });
            }
            y += cardH + gap;
        }
        if (!catalogLoading && catalogError.empty()) {
            if (totalCount == 0) {
                const auto empty = makeInfoCard("订阅广场暂无可显示条目。", usable);
                empty->setFrame({mom::layout::margin(), y, usable, infoHeight});
                content->addSubview(empty);
                y += infoHeight + 12.0;
            } else if (visibleCount == 0) {
                const auto empty = makeInfoCard("当前分类下暂无订阅源。", usable);
                empty->setFrame({mom::layout::margin(), y, usable, infoHeight});
                content->addSubview(empty);
                y += infoHeight + 12.0;
            }
        }
    }

    void rebuildDetail(double width, double usable, double &y) {
        addSubHeader(y, usable, detailTitle.empty() ? "订阅详情" : detailTitle, detailMeta, "");
        const bool isBox = detailKind == "box";
        const uint32_t accent = isBox ? 0x2563EB : 0x7C5CFF;
        const double contentX = mom::layout::margin();
        const double heroW = 244.0;
        const double heroH = 366.0;
        y += 6.0;
        const auto hero = makeCoverView("", accent, heroW, heroH, isBox ? IconName::Box : IconName::DocText, 768);
        hero->layer()->setCornerRadius(26.0);
        hero->layer()->setCornerCurve(ipr::CornerCurve::Continuous);
        const double heroX = contentX + (usable - heroW) / 2.0;
        hero->setFrame({heroX, y, heroW, heroH});
        content->addSubview(hero);
        auto typeBadge = makeBadge(isBox ? "BOX · WeBox" : "Hub · JSON", 11.0, Color::white(), hexColor(0x000000, 0.5f));
        typeBadge->setFrame({heroX + 14.0, y + 14.0, typeBadge->bounds().size.width, 20.0});
        content->addSubview(typeBadge);
        y += heroH + 14.0;

        auto title = makeLabel(detailTitle.empty() ? "订阅详情" : detailTitle, 22.0, FontWeight::Semibold, Color::label(), 2);
        title->setTextAlignment(uiui::TextAlignment::Center);
        const double titleH = std::min(measuredHeight(title, usable), 62.0);
        title->setFrame({contentX, y, usable, titleH});
        content->addSubview(title);
        y += titleH + 6.0;
        if (!detailMeta.empty()) {
            auto meta = makeLabel(detailMeta, 12.0, FontWeight::Regular, Color::secondaryLabel(), 1);
            meta->setTextAlignment(uiui::TextAlignment::Center);
            meta->setFrame({contentX, y, usable, 16.0});
            content->addSubview(meta);
            y += 16.0;
        }
        y += 8.0;

        if (!detailTags.empty()) {
            double tx = 0.0;
            double ty = 0.0;
            for (const auto &tag : detailTags) {
                auto probe = makeLabel(tag, 12.0, FontWeight::Medium, Color::label(), 1);
                const double rawW = probe->sizeThatFits(ipr::Size{1200.0, 100.0}).width;
                const double tagW = std::min(usable, std::ceil(rawW) + 18.0);
                if (tx > 0.0 && tx + tagW > usable) {
                    tx = 0.0;
                    ty += 26.0 + 6.0;
                }
                const auto chip = std::make_shared<View>();
                chip->setBackgroundColor(Color::label().withAlphaComponent(0.075f));
                chip->layer()->setCornerRadius(13.0);
                chip->layer()->setCornerCurve(ipr::CornerCurve::Continuous);
                chip->setClipsToBounds(true);
                chip->setFrame({contentX + tx, y + ty, tagW, 26.0});
                auto chipLabel = makeLabel(tag, 12.0, FontWeight::Medium, Color::label(), 1);
                chipLabel->setFrame({9.0, 4.0, std::max(8.0, tagW - 18.0), 18.0});
                chip->addSubview(chipLabel);
                content->addSubview(chip);
                tx += tagW + 6.0;
            }
            y += ty + 26.0 + 10.0;
        }

        std::string description = detailSummary;
        if (!detailSynopsis.empty()) {
            if (!description.empty()) description += "\n\n";
            description += detailSynopsis;
        }
        if (!description.empty()) {
            auto utf8Count = [](const std::string &text) {
                size_t count = 0;
                for (unsigned char c : text) if ((c & 0xC0) != 0x80) ++count;
                return count;
            };
            const bool canExpand = utf8Count(description) > 60;
            const bool expanded = recordSynopsisExpanded || !canExpand;
            auto body = makeLabel(description, 15.0, FontWeight::Regular, Color::secondaryLabel(), expanded ? 0 : 3);
            const double bodyH = std::min(measuredHeight(body, usable), expanded ? 1800.0 : 72.0);
            body->setFrame({contentX, y, usable, bodyH});
            content->addSubview(body);
            y += bodyH + 4.0;
            if (canExpand) {
                auto toggle = makeLabel(recordSynopsisExpanded ? "收起" : "展开", 12.0, FontWeight::Medium, Color::label(), 1);
                toggle->setFrame({contentX, y, usable, 16.0});
                toggle->setUserInteractionEnabled(true);
                attachTap(toggle, [this]() {
                    deferOnOwner(*owner, [this]() {
                        recordSynopsisExpanded = !recordSynopsisExpanded;
                        rebuildContent();
                    });
                });
                content->addSubview(toggle);
                y += 16.0 + 2.0;
            }
            y += 10.0;
        }

        const double gap = 8.0;
        const double circle = 48.0;
        const bool hasShare = !isBox;
        const double circlesW = (hasShare ? 2.0 : 1.0) * circle + gap + (hasShare ? gap : 0.0);
        const double playW = std::max(100.0, usable - circlesW);
        const auto playButton = makePageGlassCard(27.0, true);
        playButton->setBackgroundColor(mom::design::accentControl(accent));
        playButton->setFrame({contentX, y, playW, 54.0});
        auto playIcon = makeIconView(IconName::Play, 15.0, Color::white());
        playIcon->setFrame({16.0, (54.0 - 15.0) / 2.0, 15.0, 15.0});
        playButton->contentView()->addSubview(playIcon);
        auto playTitleLabel = makeLabel(isBox ? "进入来源内容" : "浏览来源内容", 15.0, FontWeight::Semibold, Color::white(), 1);
        playTitleLabel->setFrame({39.0, 8.0, playW - 48.0, 19.0});
        playButton->contentView()->addSubview(playTitleLabel);
        auto playSub = makeLabel(isBox ? "BOX WeBox 运行时" : "Hub 来源列表与分类", 10.5, FontWeight::Medium, Color::white(), 1);
        playSub->setFrame({39.0, 27.0, playW - 48.0, 14.0});
        playButton->contentView()->addSubview(playSub);
        attachTap(playButton, [this]() { if (emit) emit("sourceOpen|0"); });
        content->addSubview(playButton);

        double bx = contentX + playW + gap;
        if (hasShare) {
            const auto shareButton = makePageGlassCard(24.0, true);
            shareButton->setFrame({bx, y + 3.0, circle, circle});
            auto shareIcon = makeIconView(IconName::Share, 18.0, Color::label());
            shareIcon->setFrame({(circle - 18.0) / 2.0, (circle - 18.0) / 2.0, 18.0, 18.0});
            shareButton->contentView()->addSubview(shareIcon);
            attachTap(shareButton, [this]() {
                if (!detailKind.empty() && !detailRecordWireId.empty() && emit) {
                    emit("share|" + detailKind + "|" + detailRecordWireId);
                }
            });
            content->addSubview(shareButton);
            bx += circle + gap;
        }
        const auto gearButton = makePageGlassCard(24.0, true);
        gearButton->setFrame({bx, y + 3.0, circle, circle});
        auto gearIcon = makeIconView(IconName::Gear, 18.0, Color::label());
        gearIcon->setFrame({(circle - 18.0) / 2.0, (circle - 18.0) / 2.0, 18.0, 18.0});
        gearButton->contentView()->addSubview(gearIcon);
        attachTap(gearButton, [this]() {
            channelMenuRecordMode = true;
            channelMenuDetailMode = false;
            channelMenuFilterMode = false;
            channelMenuOpen = true;
            if (channelMenuOverlay) channelMenuOverlay->setHidden(false);
            rebuildChannelMenu();
        });
        content->addSubview(gearButton);
        y += 54.0 + 10.0;

        if (!detailChannels.empty()) {
            auto header = makeLabel("频道（" + std::to_string(detailChannels.size()) + "）", 15.0, FontWeight::Bold, Color::label(), 1);
            header->setFrame({contentX + 4.0, y, usable - 8.0, 20.0});
            content->addSubview(header);
            y += 28.0;
            double cx = 0.0;
            double cy = 0.0;
            for (const auto &channel : detailChannels) {
                auto probe = makeLabel(channel, 12.5, FontWeight::Medium, Color::label(), 1);
                const double rawW = probe->sizeThatFits(ipr::Size{1200.0, 100.0}).width;
                const double chipW = std::min(usable, std::ceil(rawW) + 22.0);
                if (cx > 0.0 && cx + chipW > usable) {
                    cx = 0.0;
                    cy += 32.0 + 6.0;
                }
                const auto chip = std::make_shared<View>();
                chip->setBackgroundColor(Color::label().withAlphaComponent(0.06f));
                chip->layer()->setCornerRadius(14.0);
                chip->layer()->setCornerCurve(ipr::CornerCurve::Continuous);
                chip->setClipsToBounds(true);
                chip->setFrame({contentX + cx, y + cy, chipW, 32.0});
                auto label = makeLabel(channel, 12.5, FontWeight::Medium, Color::label(), 1);
                label->setFrame({11.0, 7.0, std::max(8.0, chipW - 22.0), 18.0});
                chip->addSubview(label);
                content->addSubview(chip);
                cx += chipW + 6.0;
            }
            y += cy + 32.0 + 12.0;
        }

        if (!detailSources.empty()) {
            const int sourceTotal = static_cast<int>(detailSources.size());
            auto header = makeLabel("来源（" + std::to_string(sourceTotal) + "）", 15.0, FontWeight::Bold, Color::label(), 1);
            header->setFrame({contentX + 4.0, y, usable - 8.0, 20.0});
            content->addSubview(header);
            y += 28.0;
            const double cardPad = 12.0;
            const double rowH = 54.0;
            const double rowGap = 6.0;
            const double cardH = cardPad + 22.0 + 8.0 + sourceTotal * rowH + std::max(0, sourceTotal - 1) * rowGap + cardPad;
            const auto card = makePageGlassCard(22.0, false);
            card->setFrame({contentX, y, usable, cardH});
            auto sectionTitle = makeLabel("来源入口", 15.0, FontWeight::Semibold, Color::label(), 1);
            sectionTitle->setFrame({cardPad, cardPad, usable - cardPad * 2.0, 20.0});
            card->contentView()->addSubview(sectionTitle);
            double ry = cardPad + 22.0 + 8.0;
            for (int i = 0; i < sourceTotal; ++i) {
                const auto &source = detailSources[static_cast<size_t>(i)];
                const auto row = std::make_shared<View>();
                row->setBackgroundColor(Color::label().withAlphaComponent(0.055f));
                row->layer()->setCornerRadius(12.0);
                row->layer()->setCornerCurve(ipr::CornerCurve::Continuous);
                row->setClipsToBounds(true);
                row->setFrame({cardPad, ry, usable - cardPad * 2.0, rowH});
                auto name = makeLabel(source.name, 13.0, FontWeight::Semibold, Color::label(), 1);
                name->setFrame({12.0, 8.0, usable - cardPad * 2.0 - 46.0, 18.0});
                row->addSubview(name);
                auto url = makeLabel(source.url, 11.0, FontWeight::Regular, Color::secondaryLabel(), 1);
                url->setFrame({12.0, 28.0, usable - cardPad * 2.0 - 42.0, 15.0});
                row->addSubview(url);
                auto chevron = makeIconView(IconName::ChevronRight, 14.0, Color::tertiaryLabel());
                chevron->setFrame({usable - cardPad * 2.0 - 26.0, 20.0, 14.0, 14.0});
                row->addSubview(chevron);
                const int index = i;
                attachTap(row, [this, index]() { if (emit) emit("sourceOpen|" + std::to_string(index)); });
                card->contentView()->addSubview(row);
                ry += rowH + rowGap;
            }
            content->addSubview(card);
            y += cardH + 12.0;
        }
        if (isBox) {
            auto note = makeLabel("BOX 使用独立 WeBox JS 运行时与独立存储，不进入 Hub 运行时。", 11.5, FontWeight::Regular, Color::tertiaryLabel(), 0);
            const double noteH = measuredHeight(note, usable - 8.0);
            note->setFrame({contentX + 4.0, y, usable - 8.0, noteH});
            content->addSubview(note);
            y += noteH + 8.0;
        }
    }

    // ── 订阅来源页（第六十七轮：参考黄果短剧的三列海报网格 + 直接可见的玻璃分类按钮） ─────────
    std::shared_ptr<VisualEffectView> buildSourcePosterCard(const SourceItem &item, int index, double cardW) {
        const double pad = 6.0;
        const double coverW = cardW - pad * 2.0;
        const double coverH = coverW * 4.0 / 3.0;
        const double titleH = 36.0;
        const double subH = 16.0;
        const double cardH = pad + coverH + 7.0 + titleH + 3.0 + subH + pad;
        const auto card = makePageGlassCard(16.0, true);
        card->setFrame({0.0, 0.0, cardW, cardH});
        const auto cover = makeCoverView(item.coverPath, 0x7C5CFF, coverW, coverH, IconName::Video);
        cover->setFrame({pad, pad, coverW, coverH});
        card->contentView()->addSubview(cover);
        double cy = pad + coverH + 7.0;
        auto title = makeLabel(item.title, 13.0, FontWeight::Semibold, Color::label(), 2);
        title->setFrame({pad, cy, coverW, titleH});
        card->contentView()->addSubview(title);
        cy += titleH + 3.0;
        std::string subText = !item.tags.empty() ? item.tags : (!item.subtitle.empty() ? item.subtitle : item.badge);
        auto sub = makeLabel(subText.empty() ? " " : subText, 10.5, FontWeight::Regular, Color::secondaryLabel(), 1);
        sub->setFrame({pad, cy, coverW, 15.0});
        card->contentView()->addSubview(sub);
        attachCardTap(card, [this, index]() { if (emit) emit("sourceItem|" + std::to_string(index)); });
        return card;
    }

    std::shared_ptr<View> makeSourceCategoryChip(const std::string &title, IconName icon, bool selected,
                                                   uint32_t accent, std::function<void()> onTap) {
        auto probe = makeLabel(title, 13.0, selected ? FontWeight::Semibold : FontWeight::Medium, Color::label(), 1);
        const double rawW = probe->sizeThatFits(ipr::Size{260.0, 18.0}).width;
        const double chipW = std::min(260.0, std::max(66.0, std::ceil(rawW) + 42.0));
        const auto chip = std::make_shared<View>();
        chip->setBackgroundColor(selected ? mom::design::accentControl(accent) : Color::label().withAlphaComponent(0.075f));
        chip->layer()->setCornerRadius(18.0);
        chip->layer()->setCornerCurve(ipr::CornerCurve::Continuous);
        chip->setClipsToBounds(true);
        auto label = makeLabel(title, 13.0, selected ? FontWeight::Semibold : FontWeight::Medium,
                               selected ? Color::white() : Color::label(), 1);
        label->setFrame({34.0, 9.0, chipW - 44.0, 18.0});
        chip->addSubview(label);
        auto iconView = makeIconView(icon, 14.0, selected ? Color::white() : Color::label());
        iconView->setFrame({12.0, 11.0, 14.0, 14.0});
        chip->addSubview(iconView);
        attachTap(chip, [onTap = std::move(onTap)]() { if (onTap) onTap(); });
        return chip;
    }

    void addSourceCategoryButtons(double &y, double usable) {
        const uint32_t accent = 0x7C5CFF;
        struct ChipSpec { std::string label; bool selected; std::function<void()> onTap; };
        std::vector<ChipSpec> specs;
        if (detailKind == "box") {
            // BOX：直接铺开第一组分类筛选（全部 + 各选项），完全对齐黄果分类按钮的可见形态；
            // 其余筛选器收进「筛选」胶囊菜单，既有 BOX 多组筛选能力不丢失。
            if (!boxFilters.empty()) {
                const auto &primary = boxFilters.front();
                specs.push_back({"全部", primary.selected.empty(), [this, key = primary.key]() {
                    if (emit) emit("boxFilter|" + key + "|");
                }});
                for (const auto &option : primary.options) {
                    specs.push_back({option.label, option.selected, [this, key = primary.key, value = option.value]() {
                        if (emit) emit("boxFilter|" + key + "|" + value);
                    }});
                }
            }
        } else {
            specs.push_back({"首页", sourceSelectedChannel.empty(), [this]() {
                if (emit) emit("sourceChannel|-1");
            }});
            for (int i = 0; i < static_cast<int>(sourceChannels.size()); ++i) {
                const auto &channel = sourceChannels[static_cast<size_t>(i)];
                specs.push_back({channel.label, channel.id == sourceSelectedChannel, [this, i]() {
                    if (emit) emit("sourceChannel|" + std::to_string(i));
                }});
            }
        }
        if (detailKind == "box" && boxFilters.size() > 1) {
            specs.push_back({boxFilterSelectedCount > 0 ? "筛选 · " + std::to_string(boxFilterSelectedCount) : std::string("筛选"), false,
                             [this]() {
                                 channelMenuFilterMode = true;
                                 channelMenuDetailMode = false;
                                 channelMenuOpen = true;
                                 if (channelMenuOverlay) channelMenuOverlay->setHidden(false);
                                 rebuildChannelMenu();
                             }});
        }
        if (specs.empty()) return;
        const double gap = 8.0;
        double totalW = 10.0;
        std::vector<std::shared_ptr<View>> chips;
        std::vector<double> widths;
        chips.reserve(specs.size());
        widths.reserve(specs.size());
        for (const auto &spec : specs) {
            auto chip = makeSourceCategoryChip(spec.label, IconName::Sparkles, spec.selected, accent, spec.onTap);
            auto probe = makeLabel(spec.label, 13.0, FontWeight::Semibold, Color::label(), 1);
            const double chipW = std::min(260.0, std::max(66.0, std::ceil(probe->sizeThatFits(ipr::Size{260.0, 16.0}).width) + 42.0));
            widths.push_back(chipW);
            totalW += chipW + gap;
            chips.push_back(chip);
        }
        const double rowH = 36.0;
        if (totalW <= usable + 0.5) {
            double x = mom::layout::margin();
            for (int i = 0; i < static_cast<int>(chips.size()); ++i) {
                chips[static_cast<size_t>(i)]->setFrame({x, y, widths[static_cast<size_t>(i)], rowH});
                content->addSubview(chips[static_cast<size_t>(i)]);
                x += widths[static_cast<size_t>(i)] + gap;
            }
        } else {
            auto rail = std::make_shared<ScrollView>();
            rail->setFrame({mom::layout::margin(), y, usable, rowH});
            rail->setBackgroundColor(Color::clear());
            rail->setShowsVerticalScrollIndicator(false);
            rail->setShowsHorizontalScrollIndicator(false);
            rail->setAlwaysBounceHorizontal(true);
            rail->setClipsToBounds(true);
            auto railContent = std::make_shared<View>();
            railContent->setBackgroundColor(Color::clear());
            railContent->setFrame({0.0, 0.0, totalW, rowH});
            double x = 0.0;
            for (int i = 0; i < static_cast<int>(chips.size()); ++i) {
                chips[static_cast<size_t>(i)]->setFrame({x, 0.0, widths[static_cast<size_t>(i)], rowH});
                railContent->addSubview(chips[static_cast<size_t>(i)]);
                x += widths[static_cast<size_t>(i)] + gap;
            }
            rail->addSubview(railContent);
            rail->setContentSize({totalW, rowH});
            content->addSubview(rail);
        }
        y += rowH + 10.0;
    }

    void rebuildSource(double width, double usable, double &y) {
        addSubHeader(y, usable, sourceTitle.empty() ? "来源" : sourceTitle, sourceSubtitle, "sourceRefresh");
        // 第七十七轮：来源搜索栏统一为 momui::SearchBarView 液态玻璃胶囊。
        auto searchBar = std::make_shared<momui::SearchBarView>();
        searchBar->setFrame({mom::layout::margin(), y, usable, 44.0});
        searchBar->setPlaceholder("搜索来源内容…");
        searchBar->setText(sourceQuery);
        searchBar->setOnActivate([this]() { if (emit) emit("sourceSearchBegin"); });
        searchBar->setOnClear([this]() { if (emit) emit("sourceSearchClear"); });
        sourceSearchBarView = searchBar;
        content->addSubview(searchBar);
        y += 44.0 + 10.0;

        addSourceCategoryButtons(y, usable);

        if (!sourceTotalLabel.empty()) {
            auto summary = makeLabel(sourceTotalLabel, 11.0, FontWeight::Medium, Color::secondaryLabel(), 1);
            summary->setFrame({mom::layout::margin() + 4.0, y, usable - 8.0, 16.0});
            content->addSubview(summary);
            y += 20.0;
        }
        if (sourceChannelFallback) {
            auto hint = makeLabel("该 Hub 未声明频道，已自动回退为 最新 / 热门 / 推荐", 10.5, FontWeight::Regular, Color::tertiaryLabel(), 1);
            hint->setFrame({mom::layout::margin() + 4.0, y, usable - 8.0, 15.0});
            content->addSubview(hint);
            y += 20.0;
        }
        if (sourceLoading && sourceItems.empty()) {
            const auto card = makeInfoCard("正在执行订阅源脚本并加载内容…", usable);
            card->setFrame({mom::layout::margin(), y, usable, infoHeight});
            content->addSubview(card);
            y += infoHeight + 12.0;
        }
        if (!sourceError.empty()) {
            const auto card = makeInfoCard(sourceError, usable);
            card->setFrame({mom::layout::margin(), y, usable, infoHeight});
            content->addSubview(card);
            y += infoHeight + 12.0;
            const auto retry = makeGlassButton("重试", IconName::Sync, 120.0);
            retry->setFrame({mom::layout::margin(), y, 120.0, 42.0});
            attachTap(retry, [this]() { if (emit) emit("sourceRetry"); });
            content->addSubview(retry);
            y += 42.0 + 12.0;
        }
        if (!sourceLoading && sourceError.empty() && sourceItems.empty()) {
            const auto card = makeInfoCard("当前频道暂无内容，可切换分类或点按右上角刷新。", usable);
            card->setFrame({mom::layout::margin(), y, usable, infoHeight});
            content->addSubview(card);
            y += infoHeight + 12.0;
        }

        // 三列海报网格（对齐黄果短剧 HuangguoSectionView：4:3 封面 + 两行标题 + 单行副标题）
        const double gap = 10.0;
        const double cardW = std::max(84.0, (usable - gap * 2.0) / 3.0);
        const double coverH = (cardW - 12.0) * 4.0 / 3.0;
        const double cardH = 6.0 + coverH + 7.0 + 36.0 + 3.0 + 16.0 + 6.0;
        for (int rowStart = 0; rowStart < static_cast<int>(sourceItems.size()); rowStart += 3) {
            for (int col = 0; col < 3 && rowStart + col < static_cast<int>(sourceItems.size()); ++col) {
                const int index = rowStart + col;
                const auto item = sourceItems[static_cast<size_t>(index)];
                addWindowedCard(mom::layout::margin() + (cardW + gap) * static_cast<double>(col), y, cardW, cardH,
                                [this, item, index, cardW]() { return buildSourcePosterCard(item, index, cardW); });
            }
            y += cardH + gap;
        }
        if (sourceHasMore) {
            const double moreW = std::min(usable, 180.0);
            const auto more = makeActionPill(sourceLoadingMore ? "加载中…" : "加载更多", IconName::ArrowDownCircle,
                                             moreW, 42.0, [this]() { if (emit) emit("sourceMore"); });
            more->setFrame({mom::layout::margin() + (usable - moreW) / 2.0, y, moreW, 42.0});
            content->addSubview(more);
            y += 42.0 + 12.0;
        } else if (!sourceItems.empty()) {
            auto end = makeLabel("已加载全部", 11.5, FontWeight::Regular, Color::tertiaryLabel(), 1);
            end->setFrame({mom::layout::margin(), y, usable, 16.0});
            content->addSubview(end);
            y += 22.0;
        }
    }

    // ── 订阅内容详情（第六十七轮：参考黄果详情：居中 244×366 Hero + 强调色播放胶囊 + 心形/齿轮 + 标签流 + 3 行折叠简介 + 选集玻璃卡） ──
    void rebuildSourceDetail(double width, double usable, double &y) {
        addSubHeader(y, usable, "内容详情",
                     sourceDetailKind == "post" ? "Hub 图文详情" : (detailKind == "box" ? "BOX 内容详情" : "Hub 来源详情"), "");
        if (sourceDetailError.empty() && !sourceDetailPresent && !sourceDetailLoading) {
            const auto card = makeInfoCard("尚未加载详情", usable);
            card->setFrame({mom::layout::margin(), y, usable, infoHeight});
            content->addSubview(card);
            y += infoHeight + 12.0;
            return;
        }
        if (sourceDetailLoading && !sourceDetailPresent) {
            const auto card = makeInfoCard("正在加载内容详情…", usable);
            card->setFrame({mom::layout::margin(), y, usable, infoHeight});
            content->addSubview(card);
            y += infoHeight + 12.0;
            return;
        }
        if (!sourceDetailPresent) {
            if (!sourceDetailError.empty()) {
                const auto card = makeInfoCard(sourceDetailError, usable);
                card->setFrame({mom::layout::margin(), y, usable, infoHeight});
                content->addSubview(card);
                y += infoHeight + 12.0;
            }
            const auto retry = makeGlassButton("重试", IconName::Sync, 120.0);
            retry->setFrame({mom::layout::margin(), y, 120.0, 42.0});
            attachTap(retry, [this]() { if (emit) emit("sourceDetailRetry"); });
            content->addSubview(retry);
            y += 42.0 + 12.0;
            return;
        }

        auto utf8CharCount = [](const std::string &text) {
            size_t count = 0;
            for (unsigned char c : text) if ((c & 0xC0) != 0x80) ++count;
            return count;
        };
        const uint32_t accent = 0x7C5CFF;
        const double contentX = mom::layout::margin();
        const bool hasEpisodes = !sourceDetailEpisodes.empty();

        // Hero：244×366 居中连续圆角 26 封面（与黄果详情同款）。
        const double heroW = 244.0;
        const double heroH = 366.0;
        y += 6.0;
        const auto hero = makeCoverView(sourceDetailCover, accent, heroW, heroH, IconName::Video, 768);
        hero->layer()->setCornerRadius(26.0);
        hero->layer()->setCornerCurve(ipr::CornerCurve::Continuous);
        hero->setFrame({contentX + (usable - heroW) / 2.0, y, heroW, heroH});
        content->addSubview(hero);
        y += heroH + 12.0;

        auto title = makeLabel(sourceDetailTitle.empty() ? "内容详情" : sourceDetailTitle, 22.0, FontWeight::Semibold, Color::label(), 2);
        title->setTextAlignment(uiui::TextAlignment::Center);
        const double titleH = std::min(measuredHeight(title, usable), 62.0);
        title->setFrame({contentX, y, usable, titleH});
        content->addSubview(title);
        y += titleH + 6.0;
        if (!sourceDetailMeta.empty()) {
            auto meta = makeLabel(sourceDetailMeta, 12.0, FontWeight::Regular, Color::secondaryLabel(), 1);
            meta->setTextAlignment(uiui::TextAlignment::Center);
            meta->setFrame({contentX, y, usable, 16.0});
            content->addSubview(meta);
            y += 16.0;
        }
        y += 10.0;

        int resumeIndex = -1;
        if (sourceDetailActiveEpisode > 0) {
            for (int i = 0; i < static_cast<int>(sourceDetailEpisodeNumbers.size()); ++i) {
                if (sourceDetailEpisodeNumbers[static_cast<size_t>(i)] == sourceDetailActiveEpisode) { resumeIndex = i; break; }
            }
        }
        const std::string playTitle = sourceDetailPlaying ? "正在解析播放地址…"
            : (resumeIndex >= 0 ? "继续第 " + std::to_string(sourceDetailActiveEpisode) + " 集"
                : (hasEpisodes ? "播放第 1 集" : "解析播放地址"));
        const std::string playSubText = hasEpisodes
            ? ("共 " + std::to_string(sourceDetailEpisodes.size()) + " 集")
            : (detailKind == "box" ? "BOX 内置播放器" : "Hub 内置播放器");

        // 播放行：强调色玻璃胶囊（高 54，左侧播放图标 + 播放/继续）+ 喜欢圆钮 48 + 齿轮圆钮 48（对齐黄果详情）。
        const double gap = 8.0;
        const double circle = 48.0;
        const double playW = std::max(100.0, usable - circle * 2.0 - gap * 2.0);
        const auto playButton = makePageGlassCard(27.0, true);
        playButton->setBackgroundColor(mom::design::accentControl(accent));
        playButton->setFrame({contentX, y, playW, 54.0});
        auto playIcon = makeIconView(IconName::Play, 15.0, Color::white());
        playIcon->setFrame({16.0, (54.0 - 15.0) / 2.0, 15.0, 15.0});
        playButton->contentView()->addSubview(playIcon);
        auto playTitleLabel = makeLabel(playTitle, 15.0, FontWeight::Semibold, Color::white(), 1);
        playTitleLabel->setFrame({16.0 + 15.0 + 8.0, 8.0, playW - 48.0, 19.0});
        playButton->contentView()->addSubview(playTitleLabel);
        auto playSub = makeLabel(playSubText, 10.5, FontWeight::Medium, Color::white(), 1);
        playSub->setFrame({16.0 + 15.0 + 8.0, 27.0, playW - 48.0, 14.0});
        playButton->contentView()->addSubview(playSub);
        attachTap(playButton, [this, resumeIndex]() {
            if (emit) emit("sourceEpisode|" + std::to_string(resumeIndex >= 0 ? resumeIndex : 0));
        });
        content->addSubview(playButton);

        const auto likeButton = makePageGlassCard(24.0, true);
        likeButton->setFrame({contentX + playW + gap, y + 3.0, circle, circle});
        auto likeIcon = makeIconView(IconName::Heart, 18.0, sourceDetailLiked ? hexColor(0xFA114F) : Color::label());
        likeIcon->setFrame({(circle - 18.0) / 2.0, (circle - 18.0) / 2.0, 18.0, 18.0});
        likeButton->contentView()->addSubview(likeIcon);
        attachTap(likeButton, [this]() { if (emit) emit("sourceDetailLike"); });
        content->addSubview(likeButton);

        const auto gearButton = makePageGlassCard(24.0, true);
        gearButton->setFrame({contentX + playW + gap + circle + gap, y + 3.0, circle, circle});
        auto gearIcon = makeIconView(IconName::Gear, 18.0, Color::label());
        gearIcon->setFrame({(circle - 18.0) / 2.0, (circle - 18.0) / 2.0, 18.0, 18.0});
        gearButton->contentView()->addSubview(gearIcon);
        attachTap(gearButton, [this]() {
            channelMenuDetailMode = true;
            channelMenuFilterMode = false;
            channelMenuOpen = true;
            if (channelMenuOverlay) channelMenuOverlay->setHidden(false);
            rebuildChannelMenu();
        });
        content->addSubview(gearButton);
        y += 54.0 + 8.0;

        if (!sourceDetailResumeText.empty()) {
            auto resume = makeLabel(sourceDetailResumeText, 11.5, FontWeight::Medium, mom::design::adaptiveAccent(accent), 1);
            resume->setTextAlignment(uiui::TextAlignment::Center);
            resume->setFrame({contentX, y, usable, 17.0});
            content->addSubview(resume);
            y += 17.0 + 8.0;
        }

        // Hub 站点验证与 Cookie：保留在播放行下方（BOX 无 Cookie 时自动隐藏，也可从齿轮菜单打开）。
        if (detailKind != "box" || cookieCount > 0) {
            const std::string cookieLabel = "站点验证与 Cookie" + (cookieCount > 0 ? " · " + std::to_string(cookieCount) + " 条" : "");
            const double pillW = std::min(usable, 236.0);
            const auto cookiePill = makeActionPill(cookieLabel, IconName::LocalMedia, pillW, 36.0,
                                                   [this]() { if (emit) emit("hubCookiePanelOpen"); }, 0x30B0C7, false);
            cookiePill->setFrame({contentX, y, pillW, 36.0});
            content->addSubview(cookiePill);
            y += 36.0 + 10.0;
        }

        if (!sourceDetailError.empty()) {
            const auto card = makeInfoCard(sourceDetailError, usable);
            card->setFrame({contentX, y, usable, infoHeight});
            content->addSubview(card);
            y += infoHeight + 12.0;
        }
        if (!sourceDetailMessage.empty()) {
            const auto card = makeInfoCard(sourceDetailMessage, usable);
            card->setFrame({contentX, y, usable, infoHeight});
            content->addSubview(card);
            y += infoHeight + 12.0;
        }

        // 标签换行（与黄果详情一致：caption 12 medium，胶囊高 26、横向内边距 9、间距 6）。
        if (!sourceDetailTags.empty()) {
            double tx = 0.0;
            double ty = 0.0;
            for (const auto &tag : sourceDetailTags) {
                auto probe = makeLabel(tag, 12.0, FontWeight::Medium, Color::label(), 1);
                const double rawW = probe->sizeThatFits(ipr::Size{1200.0, 100.0}).width;
                const double tagW = std::min(usable, std::ceil(rawW) + 18.0);
                if (tx > 0.0 && tx + tagW > usable) {
                    tx = 0.0;
                    ty += 26.0 + 6.0;
                }
                const auto chip = std::make_shared<View>();
                chip->setBackgroundColor(Color::label().withAlphaComponent(0.075f));
                chip->layer()->setCornerRadius(13.0);
                chip->layer()->setCornerCurve(ipr::CornerCurve::Continuous);
                chip->setClipsToBounds(true);
                chip->setFrame({contentX + tx, y + ty, tagW, 26.0});
                auto chipLabel = makeLabel(tag, 12.0, FontWeight::Medium, Color::label(), 1);
                chipLabel->setFrame({9.0, 4.0, std::max(8.0, tagW - 18.0), 18.0});
                chip->addSubview(chipLabel);
                content->addSubview(chip);
                tx += tagW + 6.0;
            }
            y += ty + 26.0 + 10.0;
        }

        // 简介：3 行折叠，超过 60 字显示「展开 / 收起」（对齐黄果详情）。
        if (sourceDetailLoading) {
            auto loadingLabel = makeLabel("正在加载详情…", 13.0, FontWeight::Regular, Color::secondaryLabel(), 1);
            loadingLabel->setFrame({contentX, y, usable, 18.0});
            content->addSubview(loadingLabel);
            y += 18.0 + 10.0;
        } else if (!sourceDetailDescription.empty()) {
            const bool canExpand = utf8CharCount(sourceDetailDescription) > 60;
            const bool expanded = sourceSynopsisExpanded || !canExpand;
            auto body = makeLabel(sourceDetailDescription, 15.0, FontWeight::Regular, Color::secondaryLabel(), expanded ? 0 : 3);
            const double bodyH = std::min(measuredHeight(body, usable), expanded ? 1800.0 : 72.0);
            body->setFrame({contentX, y, usable, bodyH});
            content->addSubview(body);
            y += bodyH + 4.0;
            if (canExpand) {
                auto toggle = makeLabel(sourceSynopsisExpanded ? "收起" : "展开", 12.0, FontWeight::Medium, Color::label(), 1);
                toggle->setFrame({contentX, y, usable, 16.0});
                toggle->setUserInteractionEnabled(true);
                attachTap(toggle, [this]() {
                    deferOnOwner(*owner, [this]() {
                        sourceSynopsisExpanded = !sourceSynopsisExpanded;
                        rebuildContent();
                    });
                });
                content->addSubview(toggle);
                y += 16.0 + 2.0;
            }
            y += 10.0;
        }

        // 图文正文媒体区（对齐 HubPostDetailView.mediaSection：正文后按顺序全宽展示图片，scaledToFit）
        for (int i = 0; i < static_cast<int>(sourceDetailImages.size()); ++i) {
            const std::string &path = sourceDetailImages[static_cast<size_t>(i)];
            double imageH = 180.0;
            std::shared_ptr<const uiui::Image> loaded;
            if (!path.empty()) {
                loaded = cachedImage(path, 1280);
                if (!loaded) pendingCoverLayoutPaths.insert(path);
                if (loaded) {
                    const auto size = loaded->size();
                    if (size.width > 0.5 && size.height > 0.5) {
                        const double ratio = std::max(0.3, std::min(3.0, static_cast<double>(size.height) / static_cast<double>(size.width)));
                        imageH = std::min(usable * ratio, 620.0);
                    }
                }
            }
            const auto holder = std::make_shared<View>();
            holder->setFrame({contentX, y, usable, imageH});
            holder->setBackgroundColor(hexColor(0x7C5CFF, 0.08f));
            holder->layer()->setCornerRadius(14.0);
            holder->layer()->setCornerCurve(ipr::CornerCurve::Continuous);
            holder->setClipsToBounds(true);
            holder->setUserInteractionEnabled(false);
            if (loaded) {
                auto imageView = std::make_shared<ImageView>(loaded);
                imageView->setFrame({0.0, 0.0, usable, imageH});
                imageView->setContentGravity(ipr::ContentGravity::ResizeAspect);
                imageView->setClipsToBounds(true);
                imageView->setUserInteractionEnabled(false);
                holder->addSubview(imageView);
            } else {
                const double side = std::min(48.0, imageH * 0.4);
                auto iconView = makeIconView(IconName::Photo, side, Color::tertiaryLabel());
                iconView->setFrame({(usable - side) / 2.0, (imageH - side) / 2.0, side, side});
                holder->addSubview(iconView);
            }
            content->addSubview(holder);
            y += imageH + 10.0;
        }

        // 图文正文内嵌视频（对齐 HubPostDetailView.videoSection）
        for (int i = 0; i < static_cast<int>(sourceDetailVideos.size()); ++i) {
            const auto card = makePageGlassCard(18.0, true);
            const double cardW = usable;
            const double coverW = cardW - 24.0;
            const double coverH = std::min(coverW * 9.0 / 16.0, 220.0);
            const double cardH = coverH + 48.0;
            card->setFrame({contentX, y, cardW, cardH});
            const auto cover = makeCoverView("", 0x7C5CFF, coverW, coverH, IconName::Video);
            cover->setFrame({12.0, 12.0, coverW, coverH});
            card->contentView()->addSubview(cover);
            auto playIcon = makeIconView(IconName::Play, 30.0, Color(1.0f, 1.0f, 1.0f, 0.95f));
            playIcon->setFrame({(coverW - 30.0) / 2.0, 12.0 + (coverH - 30.0) / 2.0, 30.0, 30.0});
            card->contentView()->addSubview(playIcon);
            auto videoLabel = makeLabel("内嵌视频 " + std::to_string(i + 1) + " · 点按播放", 13.0, FontWeight::Semibold, Color::label(), 1);
            videoLabel->setFrame({14.0, 12.0 + coverH + 9.0, coverW, 20.0});
            card->contentView()->addSubview(videoLabel);
            const int videoIndex = i;
            attachCardTap(card, [this, videoIndex]() { if (emit) emit("sourceDetailVideo|" + std::to_string(videoIndex)); });
            content->addSubview(card);
            y += cardH + 10.0;
        }

        // 对齐 HubDetailView.displaySeasons：多季内容在选集上方显示季切换胶囊（横向自动换行，选中强调色）。
        if (sourceDetailSeasonTitles.size() > 1) {
            const double chipGap = 8.0;
            double chipX = contentX;
            double chipY = y;
            double rowHeight = 32.0;
            for (int i = 0; i < static_cast<int>(sourceDetailSeasonTitles.size()); ++i) {
                const auto &seasonTitle = sourceDetailSeasonTitles[static_cast<size_t>(i)];
                const bool selected = i < static_cast<int>(sourceDetailSeasonSelected.size()) &&
                    sourceDetailSeasonSelected[static_cast<size_t>(i)] != 0;
                auto probe = makeLabel(seasonTitle, 12.0, FontWeight::Semibold, Color::label(), 1);
                const double probeW = probe->sizeThatFits(ipr::Size{320.0, 18.0}).width;
                const double chipW = std::min(usable, std::max(76.0, probeW + 24.0));
                if (chipX > contentX + 0.5 && chipX + chipW > contentX + usable) {
                    chipX = contentX;
                    chipY += rowHeight + chipGap;
                }
                const auto chip = makePageGlassCard(16.0, true);
                chip->setBackgroundColor(selected ? mom::design::accentControl(0x7C5CFF) : Color::clear());
                chip->setFrame({chipX, chipY, chipW, rowHeight});
                auto seasonLabel = makeLabel(seasonTitle, 12.0, FontWeight::Semibold, selected ? Color::white() : Color::label(), 1);
                seasonLabel->setTextAlignment(uiui::TextAlignment::Center);
                seasonLabel->setFrame({8.0, 7.5, chipW - 16.0, 17.0});
                chip->contentView()->addSubview(seasonLabel);
                const int seasonIndex = i;
                attachTap(chip, [this, seasonIndex]() {
                    if (emit) emit("sourceSeason|" + std::to_string(seasonIndex));
                });
                content->addSubview(chip);
                chipX += chipW + chipGap;
            }
            y = chipY + rowHeight + 12.0;
        }

        // 选集玻璃卡（对齐黄果详情：4 列网格、格子高 38 圆角 10、选中强调色；超过已加载数量时底部「加载更多」）。
        if (hasEpisodes) {
            const int totalEpisodes = static_cast<int>(sourceDetailEpisodes.size());
            const int visibleCount = std::min(totalEpisodes, std::max(1, sourceDetailVisibleLimit));
            const bool hasMore = totalEpisodes > visibleCount;
            const double cardPad = 12.0;
            const double gridW = usable - cardPad * 2.0;
            const double cellGap = 8.0;
            const double cellW = (gridW - cellGap * 3.0) / 4.0;
            const double cellH = 38.0;
            const int rows = (visibleCount + 3) / 4;
            const double gridH = static_cast<double>(rows) * cellH + static_cast<double>(std::max(0, rows - 1)) * cellGap;
            const double cardH = cardPad + 22.0 + 8.0 + gridH + (hasMore ? 8.0 + 36.0 : 0.0) + cardPad;
            const auto section = makePageGlassCard(22.0, false);
            section->setFrame({contentX, y, usable, cardH});
            auto sectionTitle = makeLabel("选集 · 共" + std::to_string(totalEpisodes) + "集",
                                          17.0, FontWeight::Semibold, Color::label(), 1);
            sectionTitle->setFrame({cardPad, cardPad, gridW - 110.0, 22.0});
            section->contentView()->addSubview(sectionTitle);
            if (hasMore) {
                auto hint = makeLabel("已显示 " + std::to_string(visibleCount) + " 集", 12.0, FontWeight::Regular, Color::secondaryLabel(), 1);
                hint->setTextAlignment(uiui::TextAlignment::Right);
                hint->setFrame({cardPad, cardPad + 2.0, gridW, 18.0});
                section->contentView()->addSubview(hint);
            }
            const double gy = cardPad + 22.0 + 8.0;
            for (int i = 0; i < visibleCount; ++i) {
                const int row = i / 4;
                const int col = i % 4;
                const bool activeEpisode = i < static_cast<int>(sourceDetailEpisodeNumbers.size()) &&
                    sourceDetailEpisodeNumbers[static_cast<size_t>(i)] == sourceDetailActiveEpisode;
                const bool selected = activeEpisode || (sourceDetailActiveEpisode <= 0 && i == 0);
                const auto cell = std::make_shared<View>();
                cell->setBackgroundColor(selected ? mom::design::accentControl(accent) : Color::label().withAlphaComponent(0.055f));
                cell->layer()->setCornerRadius(10.0);
                cell->layer()->setCornerCurve(ipr::CornerCurve::Continuous);
                cell->setClipsToBounds(true);
                cell->setFrame({cardPad + (cellW + cellGap) * static_cast<double>(col),
                                gy + (cellH + cellGap) * static_cast<double>(row), cellW, cellH});
                const std::string shortLabel = i < static_cast<int>(sourceDetailEpisodeShort.size()) && !sourceDetailEpisodeShort[static_cast<size_t>(i)].empty()
                    ? sourceDetailEpisodeShort[static_cast<size_t>(i)]
                    : (i < static_cast<int>(sourceDetailEpisodeNumbers.size()) && sourceDetailEpisodeNumbers[static_cast<size_t>(i)] > 0
                        ? "第 " + std::to_string(sourceDetailEpisodeNumbers[static_cast<size_t>(i)]) + " 集"
                        : sourceDetailEpisodes[static_cast<size_t>(i)]);
                auto epLabel = makeLabel(shortLabel, 13.0, FontWeight::Semibold, selected ? Color::white() : Color::label(), 1);
                epLabel->setTextAlignment(uiui::TextAlignment::Center);
                epLabel->setFrame({2.0, 9.0, cellW - 4.0, 20.0});
                cell->addSubview(epLabel);
                const int index = i;
                attachTap(cell, [this, index]() { if (emit) emit("sourceEpisode|" + std::to_string(index)); });
                section->contentView()->addSubview(cell);
            }
            if (hasMore) {
                const int remaining = totalEpisodes - visibleCount;
                auto expand = makeLabel("加载更多（还有 " + std::to_string(remaining) + " 集）", 15.0, FontWeight::Medium, Color::label(), 1);
                expand->setTextAlignment(uiui::TextAlignment::Center);
                expand->setFrame({cardPad, gy + gridH + 8.0 + 8.0, gridW, 20.0});
                expand->setUserInteractionEnabled(true);
                attachTap(expand, [this]() {
                    deferOnOwner(*owner, [this]() {
                        sourceDetailVisibleLimit += 20;
                        rebuildContent();
                    });
                });
                section->contentView()->addSubview(expand);
            }
            content->addSubview(section);
            y += cardH + 12.0;
        } else {
            const auto card = makeInfoCard("该内容没有分集列表，点按上方播放按钮尝试解析线路。", usable);
            card->setFrame({contentX, y, usable, infoHeight});
            content->addSubview(card);
            y += infoHeight + 12.0;
        }

        // 相关推荐横滑：优先使用 runtime.call("related") 的真实接口结果，失败时回退来源列表其余条目。
        std::vector<int> relatedIndices;
        if (sourceDetailRelated.empty()) {
            for (int i = 0; i < static_cast<int>(sourceItems.size()) && relatedIndices.size() < 8; ++i) {
                if (sourceItems[static_cast<size_t>(i)].id != sourceDetailId) relatedIndices.push_back(i);
            }
        }
        if (!sourceDetailRelated.empty() || !relatedIndices.empty()) {
            auto header = makeLabel("相关推荐", 15.0, FontWeight::Bold, Color::label(), 1);
            header->setFrame({contentX + 4.0, y, usable - 8.0, 20.0});
            content->addSubview(header);
            y += 28.0;
            const double relGap = 10.0;
            const double itemW = 142.0;
            const double coverW = itemW - 14.0;
            const double coverH = coverW * 9.0 / 16.0;
            const double itemH = 7.0 + coverH + 7.0 + 34.0 + 7.0;
            const int relatedTotal = sourceDetailRelated.empty() ? static_cast<int>(relatedIndices.size()) : static_cast<int>(sourceDetailRelated.size());
            const double totalW = static_cast<double>(relatedTotal) * (itemW + relGap) - relGap + 8.0;
            auto rail = std::make_shared<ScrollView>();
            rail->setFrame({contentX, y, usable, itemH});
            rail->setBackgroundColor(Color::clear());
            rail->setShowsVerticalScrollIndicator(false);
            rail->setShowsHorizontalScrollIndicator(false);
            rail->setAlwaysBounceHorizontal(true);
            rail->setClipsToBounds(true);
            auto railContent = std::make_shared<View>();
            railContent->setBackgroundColor(Color::clear());
            railContent->setFrame({0.0, 0.0, std::max(totalW, usable + 1.0), itemH});
            for (int position = 0; position < relatedTotal; ++position) {
                std::string titleText, coverPath;
                std::function<void()> onTap;
                if (!sourceDetailRelated.empty()) {
                    const auto &item = sourceDetailRelated[static_cast<size_t>(position)];
                    titleText = item.title;
                    coverPath = item.coverPath;
                    onTap = [this, position]() { if (emit) emit("sourceDetailRelated|" + std::to_string(position)); };
                } else {
                    const int sourceIndex = relatedIndices[static_cast<size_t>(position)];
                    const auto &item = sourceItems[static_cast<size_t>(sourceIndex)];
                    titleText = item.title;
                    coverPath = item.coverPath;
                    onTap = [this, sourceIndex]() { if (emit) emit("sourceItem|" + std::to_string(sourceIndex)); };
                }
                const auto card = makePageGlassCard(16.0, true);
                const double cardX = static_cast<double>(position) * (itemW + relGap);
                card->setFrame({cardX, 0.0, itemW, itemH});
                const auto cover = makeCoverView(coverPath, 0x7C5CFF, coverW, coverH, IconName::Video);
                cover->setFrame({7.0, 7.0, coverW, coverH});
                card->contentView()->addSubview(cover);
                auto itemTitle = makeLabel(titleText, 12.5, FontWeight::Semibold, Color::label(), 2);
                itemTitle->setFrame({7.0, 7.0 + coverH + 7.0, coverW, 34.0});
                card->contentView()->addSubview(itemTitle);
                attachCardTap(card, onTap);
                railContent->addSubview(card);
            }
            rail->addSubview(railContent);
            rail->setContentSize({std::max(totalW, usable + 1.0), itemH});
            content->addSubview(rail);
            y += itemH + 14.0;
        }
    }

    void ensureOverlays() {
        if (!owner) return;
        if (!importOverlay) {
            importOverlay = std::make_shared<View>();
            importOverlay->setBackgroundColor(Color::clear());
            importOverlay->setHidden(true);
            importOverlay->setUserInteractionEnabled(true);
            owner->addSubview(importOverlay);
        }
        if (!deleteOverlay) {
            deleteOverlay = std::make_shared<View>();
            deleteOverlay->setBackgroundColor(Color(0.0f, 0.0f, 0.0f, 0.34f));
            deleteOverlay->setHidden(true);
            deleteOverlay->setUserInteractionEnabled(true);
            owner->addSubview(deleteOverlay);
        }
        if (!cookiePanelOverlay) {
            cookiePanelOverlay = std::make_shared<View>();
            cookiePanelOverlay->setBackgroundColor(Color::clear());
            cookiePanelOverlay->setHidden(true);
            cookiePanelOverlay->setUserInteractionEnabled(true);
            owner->addSubview(cookiePanelOverlay);
        }
    }

    void rebuildOverlays() {
        overlayPending = false;
        ensureOverlays();
        // 第七十二轮：导入弹层重建/关闭前先解绑输入法桥，避免旧 TextInputView 在析构后仍收到 IME 事件。
        if (importOpen || importInput.lock()) {
            uiui::AndroidTextInputBridge::shared()->detach();
        }
        const auto size = owner->bounds().size;
        const double w = size.width > 0.0 ? size.width : 390.0;
        const double h = size.height > 0.0 ? size.height : 844.0;
        lastOverlayW = w;
        lastOverlayH = h;
        importOverlay->setFrame({0.0, 0.0, w, h});
        deleteOverlay->setFrame({0.0, 0.0, w, h});
        cookiePanelOverlay->setFrame({0.0, 0.0, w, h});
        importDrag.reset();
        importDim.reset();
        cookiePanelDrag.reset();
        cookiePanelDim.reset();
        clearChildren(importOverlay);
        clearChildren(deleteOverlay);
        clearChildren(cookiePanelOverlay);
        importOverlay->setHidden(!importOpen);
        deleteOverlay->setHidden(pendingDeleteId.empty());
        cookiePanelOverlay->setHidden(!cookiePanelOpen);
        if (!importOpen) importPresented = false;
        if (!cookiePanelOpen) cookiePanelPresented = false;
        if (importOpen) buildImportOverlay(w, h);
        if (!pendingDeleteId.empty()) buildDeleteOverlay(w, h);
        if (cookiePanelOpen) buildCookieOverlay(w, h);
        owner->setNeedsLayout();
    }

    void dismissImportAnimated() {
        if (importBusy) return;
        if (importDrag) {
            importDrag->dismissAnimated(0.0);
            return;
        }
        if (emit) emit("importClose");
    }

    void dismissCookiePanelAnimated() {
        if (cookiePanelDrag) {
            cookiePanelDrag->dismissAnimated(0.0);
            return;
        }
        if (emit) emit("hubCookiePanelClose");
    }

    void buildImportOverlay(double w, double h) {
        importDim = std::make_shared<View>();
        importDim->setBackgroundColor(Color(0.0f, 0.0f, 0.0f, 0.34f));
        importDim->setFrame({0.0, 0.0, w, h});
        importDim->setAlpha(importPresented ? 1.0f : 0.0f);
        auto dim = importDim;
        attachTap(dim, [this]() { dismissImportAnimated(); });
        importOverlay->addSubview(dim);

        const uint32_t accent = 0x7C5CFF;
        const double textW = momui::adaptiveSheetGeometry(
            w, h, insets.top, insets.bottom, insets.left, insets.right, 430.0, 520.0,
            std::max(insets.bottom, 16.0)).frame.size.width - 40.0;
        double errorH = 0.0;
        std::shared_ptr<Label> errorLabel;
        if (!importError.empty()) {
            errorLabel = makeLabel(importError, 12.0, FontWeight::Regular, Color::systemRed(), 2);
            errorH = std::min(std::max(measuredHeight(errorLabel, textW - 34.0), 17.0), 40.0) + 12.0;
        }
        // HubImportView：导航栏标题 + 关闭；订阅地址输入 + 粘贴 + 主导入按钮；订阅文件行；底部错误卡。
        const double hintH = 18.0;
        const double contentBottom = 16.0 + 44.0 + 22.0 + 8.0 + 44.0 + 10.0 + 46.0 + 16.0 + 22.0 + 8.0 + 52.0 + 6.0 + hintH + (errorH > 0.0 ? errorH + 12.0 : 0.0) + 14.0;
        const double panelH = contentBottom;
        const auto geo = momui::adaptiveSheetGeometry(w, h, insets.top, insets.bottom, insets.left, insets.right, 430.0, panelH, std::max(insets.bottom, 16.0));
        const ipr::Rect resting = geo.frame;
        const double panelW = resting.size.width;
        const double panelX = resting.origin.x;
        const double panelY = resting.origin.y;
        const auto panel = makeGlassCard(geo.cornerRadius, true);
        panel->setCornerRadius(geo.cornerRadius, true, geo.cornerMask);
        const ipr::Rect initialFrame{resting.origin.x, h + 6.0, resting.size.width, resting.size.height};
        const bool animateImportPresentation = !importPresented;
        panel->setFrame(animateImportPresentation ? initialFrame : resting);
        importOverlay->addSubview(panel);
        importPanel = panel;
        importDrag = attachSheetTopDrag(owner, panel, panelX, panelY, panelW, resting.size.height, [this]() {
            if (!importBusy && emit) emit("importClose");
        }, 44.0, true, [this](double progress) {
            if (importDim) {
                importDim->setAlpha(static_cast<float>(std::max(0.0, 1.0 - std::clamp(progress, 0.0, 1.0))));
            }
        });
        if (animateImportPresentation && importDrag) {
            importPresented = true;
            importDrag->presentFrom(initialFrame, resting);
            if (importDim) {
                std::weak_ptr<View> weakDim = importDim;
                uiui::View::animateSpring(
                    0.34, 0.04, 0.0, 0.0, uiui::AnimationOptions(1, false, false, false, true),
                    [weakDim]() { if (const auto dim = weakDim.lock()) dim->setAlpha(1.0); });
            }
            if (owner) owner->setNeedsLayout();
        }

        auto title = makeLabel("导入订阅", 17.0, FontWeight::Semibold, Color::label(), 1);
        title->setTextAlignment(uiui::TextAlignment::Center);
        title->setFrame({64.0, 22.0, panelW - 128.0, 24.0});
        panel->contentView()->addSubview(title);
        const auto close = makeGlassCard(16.0, true);
        close->setFrame({panelW - 74.0, 16.0, 58.0, 34.0});
        auto closeLabel = makeLabel("关闭", 14.0, FontWeight::Semibold, Color::label(), 1);
        closeLabel->setTextAlignment(uiui::TextAlignment::Center);
        closeLabel->setFrame({0.0, 7.0, 58.0, 20.0});
        close->contentView()->addSubview(closeLabel);
        attachTap(close, [this]() { dismissImportAnimated(); });
        panel->contentView()->addSubview(close);

        double y = 16.0 + 44.0;
        auto linkTitle = makeLabel("订阅地址", 15.0, FontWeight::Semibold, Color::label(), 1);
        linkTitle->setFrame({20.0, y, textW, 20.0});
        panel->contentView()->addSubview(linkTitle);
        y += 22.0 + 8.0;
        const double pasteW = 44.0;
        const double fieldW = textW - pasteW - 8.0;
        // 第七十二轮：订阅地址输入改用 UiUi TextInputView，经 AndroidTextInputBridge 接系统输入法。
        auto input = std::make_shared<uiui::TextInputView>();
        input->setFrame({20.0, y, fieldW, 44.0});
        input->setPlaceholder("输入订阅地址");
        input->setShowsClearButton(true);
        input->setReturnKeyType(uiui::TextInputReturnKey::Go);
        input->setText(importUrl);
        input->setOnTextChanged([this](const std::string &text) {
            importUrl = text;
            if (emit) emit("importInput|" + text);
        });
        input->setOnSubmit([this](const std::string &text) {
            importUrl = text;
            if (auto typed = importInput.lock()) typed->endEditing();
            if (emit) emit("importSubmit|" + text);
        });
        panel->contentView()->addSubview(input);
        importInput = input;
        uiui::AndroidTextInputBridge::shared()->attach(input);
        const bool hasUrl = !importUrl.empty();

        const auto paste = std::make_shared<View>();
        paste->setBackgroundColor(hexColor(accent, 0.12f));
        paste->layer()->setCornerRadius(12.0);
        paste->layer()->setCornerCurve(ipr::CornerCurve::Continuous);
        paste->setClipsToBounds(true);
        paste->setFrame({20.0 + fieldW + 8.0, y, pasteW, 44.0});
        paste->addSubview(makeIconView(IconName::Clipboard, 21.0, mom::design::adaptiveAccent(accent)));
        paste->subviews().back()->setFrame({11.5, 11.5, 21.0, 21.0});
        attachTap(paste, [this]() { if (!importBusy && emit) emit("importPaste"); });
        panel->contentView()->addSubview(paste);
        y += 44.0 + 10.0;

        const bool canImport = hasUrl && !importBusy;
        const auto importButton = makeGlassCard(23.0, true);
        importButton->setBackgroundColor(canImport ? mom::design::accentControl(accent) : mom::design::adaptiveAccent(accent, 0.10f));
        importButton->setFrame({20.0, y, textW, 46.0});
        const std::string importTitle = importBusy ? "正在导入…" : "导入";
        auto importLabel = makeLabel(importTitle, 15.0, FontWeight::Semibold,
                                     canImport ? Color::white() : Color::label(), 1);
        const double importTextW = importLabel->sizeThatFits({textW - 48.0, 20.0}).width;
        const double groupW = 16.0 + 7.0 + importTextW;
        const double groupX = (textW - groupW) / 2.0;
        auto importIcon = makeIconView(IconName::Download, 16.0, canImport ? Color::white() : Color::label());
        importIcon->setFrame({groupX, 15.0, 16.0, 16.0});
        importButton->contentView()->addSubview(importIcon);
        importLabel->setFrame({groupX + 23.0, 12.0, importTextW + 4.0, 22.0});
        importButton->contentView()->addSubview(importLabel);
        importActionButton = importButton;
        importActionLabel = importLabel;
        importActionIcon = importIcon;
        if (!importBusy) {
            attachTap(importButton, [this]() {
                if (auto typed = importInput.lock()) typed->endEditing();
                if (emit) emit("importSubmit|" + importUrl);
            });
        }
        panel->contentView()->addSubview(importButton);
        y += 46.0 + 16.0;

        auto fileTitle = makeLabel("订阅文件", 15.0, FontWeight::Semibold, Color::label(), 1);
        fileTitle->setFrame({20.0, y, textW, 20.0});
        panel->contentView()->addSubview(fileTitle);
        y += 22.0 + 8.0;
        const double fileH = 52.0;
        const auto fileRow = std::make_shared<View>();
        fileRow->setBackgroundColor(Color::label().withAlphaComponent(0.06f));
        fileRow->layer()->setCornerRadius(16.0);
        fileRow->layer()->setCornerCurve(ipr::CornerCurve::Continuous);
        fileRow->setFrame({20.0, y, textW, fileH});
        fileRow->setClipsToBounds(true);
        fileRow->addSubview(makeIconView(IconName::Plus, 21.0, mom::design::adaptiveAccent(accent)));
        fileRow->subviews().back()->setFrame({14.0, 15.5, 21.0, 21.0});
        auto fileLabel = makeLabel("选择文件", 15.0, FontWeight::Semibold, Color::label(), 1);
        fileLabel->setFrame({45.0, 16.0, textW - 82.0, 20.0});
        fileRow->addSubview(fileLabel);
        auto fileChevron = makeIconView(IconName::ChevronRight, 14.0, Color::tertiaryLabel());
        fileChevron->setFrame({textW - 28.0, 19.0, 14.0, 14.0});
        fileRow->addSubview(fileChevron);
        attachTap(fileRow, [this]() {
            if (!importBusy && emit) emit("importFile");
        });
        panel->contentView()->addSubview(fileRow);
        y += fileH + 6.0;
        auto fileHint = makeLabel("仅支持 .json、.enc、.js 订阅文件；上限 3 MB", 11.0,
                                  FontWeight::Regular, Color::tertiaryLabel(), 1);
        fileHint->setFrame({22.0, y, textW - 4.0, 16.0});
        panel->contentView()->addSubview(fileHint);
        y += hintH;

        if (!importError.empty()) {
            y += 12.0;
            auto errorBg = std::make_shared<View>();
            errorBg->setBackgroundColor(Color::systemRed().withAlphaComponent(0.10f));
            errorBg->layer()->setCornerRadius(12.0);
            errorBg->layer()->setCornerCurve(ipr::CornerCurve::Continuous);
            errorBg->setFrame({20.0, y, textW, errorH});
            auto warn = makeIconView(IconName::Info, 15.0, Color::systemRed());
            warn->setFrame({10.0, 10.0, 15.0, 15.0});
            errorBg->addSubview(warn);
            errorLabel->setFrame({32.0, 6.0, textW - 42.0, errorH - 12.0});
            errorBg->addSubview(errorLabel);
            panel->contentView()->addSubview(errorBg);
        }
    }

    /** 站点验证与 Cookie 面板：显示授权 origins、已存域名与导入/清空/手动验证入口。 */
    void buildCookieOverlay(double w, double h) {
        const uint32_t accent = 0x30B0C7;
        cookiePanelDim = std::make_shared<View>();
        cookiePanelDim->setBackgroundColor(Color(0.0f, 0.0f, 0.0f, 0.28f));
        cookiePanelDim->setFrame({0.0, 0.0, w, h});
        cookiePanelDim->setAlpha(cookiePanelPresented ? 1.0f : 0.0f);
        auto dim = cookiePanelDim;
        attachTap(dim, [this]() { dismissCookiePanelAnimated(); });
        cookiePanelOverlay->addSubview(dim);

        double textW = std::max(200.0, std::min(std::max(320.0, w - 50.0), 420.0) - 40.0);
        std::vector<std::string> infoLines;
        infoLines.push_back(cookieOrigins.empty() ? "授权域名：未声明" : "授权域名：" + cookieOrigins);
        infoLines.push_back("已保存 Cookie：" + std::to_string(cookieCount) + " 条");
        if (!cookieDomains.empty()) {
            std::string joined;
            for (size_t i = 0; i < cookieDomains.size() && i < 4; ++i) {
                if (!joined.empty()) joined += "、";
                joined += cookieDomains[i];
            }
            if (cookieDomains.size() > 4) joined += " 等 " + std::to_string(cookieDomains.size()) + " 个域名";
            infoLines.push_back("Cookie 域名：" + joined);
        }
        if (!cookieMessage.empty()) infoLines.push_back(cookieMessage);
        double bodyH = 0.0;
        std::vector<std::shared_ptr<Label>> labels;
        for (const auto &line : infoLines) {
            auto label = makeLabel(line, 12.5, FontWeight::Regular, Color::secondaryLabel(), 2);
            const double lh = std::min(measuredHeight(label, textW), 36.0);
            labels.push_back(label);
            bodyH += lh + 6.0;
        }
        const double panelH = 16.0 + 40.0 + 10.0 + bodyH + 50.0 + 10.0 + 40.0 + 8.0 + 40.0 + 16.0;
        const auto geo = momui::adaptiveSheetGeometry(w, h, insets.top, insets.bottom, insets.left, insets.right, 420.0, panelH, std::max(insets.bottom, 16.0));
        const ipr::Rect resting = geo.frame;
        const double panelW = resting.size.width;
        textW = panelW - 40.0;
        const auto panel = makeGlassCard(geo.cornerRadius, true);
        panel->setCornerRadius(geo.cornerRadius, true, geo.cornerMask);
        const ipr::Rect initialFrame{resting.origin.x, h + 6.0, resting.size.width, resting.size.height};
        const bool animateCookiePresentation = !cookiePanelPresented;
        panel->setFrame(animateCookiePresentation ? initialFrame : resting);
        cookiePanelOverlay->addSubview(panel);
        cookiePanelDrag = attachSheetTopDrag(owner, panel, resting.origin.x, resting.origin.y, panelW, resting.size.height, [this]() {
            if (emit) emit("hubCookiePanelClose");
        }, 44.0, true, [this](double progress) {
            if (cookiePanelDim) {
                cookiePanelDim->setAlpha(static_cast<float>(std::max(0.0, 1.0 - std::clamp(progress, 0.0, 1.0))));
            }
        });
        if (animateCookiePresentation && cookiePanelDrag) {
            cookiePanelPresented = true;
            cookiePanelDrag->presentFrom(initialFrame, resting);
            if (cookiePanelDim) {
                std::weak_ptr<View> weakDim = cookiePanelDim;
                uiui::View::animateSpring(
                    0.34, 0.04, 0.0, 0.0, uiui::AnimationOptions(1, false, false, false, true),
                    [weakDim]() { if (const auto dim = weakDim.lock()) dim->setAlpha(1.0); });
            }
        }

        auto title = makeLabel("站点验证与 Cookie", 17.0, FontWeight::Semibold, Color::label(), 1);
        title->setFrame({20.0, 16.0, panelW - 100.0, 24.0});
        panel->contentView()->addSubview(title);
        const auto close = makeGlassCard(16.0, true);
        close->setFrame({panelW - 74.0, 12.0, 58.0, 32.0});
        auto closeLabel = makeLabel("关闭", 12.5, FontWeight::Semibold, Color::label(), 1);
        closeLabel->setTextAlignment(uiui::TextAlignment::Center);
        closeLabel->setFrame({0.0, 6.0, 58.0, 20.0});
        close->contentView()->addSubview(closeLabel);
        attachTap(close, [this]() { dismissCookiePanelAnimated(); });
        panel->contentView()->addSubview(close);

        double cy = 16.0 + 40.0;
        for (size_t i = 0; i < labels.size(); ++i) {
            const double lh = std::min(measuredHeight(labels[i], textW), 36.0);
            labels[i]->setFrame({20.0, cy, textW, lh});
            panel->contentView()->addSubview(labels[i]);
            cy += lh + 6.0;
        }
        cy += 4.0;
        const auto verify = makeActionPill("打开站点验证并保存 Cookie", IconName::LocalMedia, textW, 44.0,
                                           [this]() { if (emit) emit("hubSiteVerify"); }, accent, true);
        verify->setFrame({20.0, cy, textW, 44.0});
        panel->contentView()->addSubview(verify);
        cy += 44.0 + 10.0;
        const double halfW = (textW - 8.0) / 2.0;
        const auto importButton = makeActionPill("导入 Cookie", IconName::Clipboard, halfW, 40.0,
                                                 [this]() { if (emit) emit("hubCookieImport"); }, accent, false);
        importButton->setFrame({20.0, cy, halfW, 40.0});
        panel->contentView()->addSubview(importButton);
        const auto clearButton = makeActionPill("清空 Cookie", IconName::Trash, halfW, 40.0,
                                                [this]() { if (emit) emit("hubCookieClear"); }, 0xFF4D6D, false);
        clearButton->setFrame({20.0 + halfW + 8.0, cy, halfW, 40.0});
        panel->contentView()->addSubview(clearButton);
    }

    void buildDeleteOverlay(double w, double h) {
        auto cancelPending = [this]() {
            pendingDeleteKind.clear();
            pendingDeleteId.clear();
            pendingDeleteName.clear();
            overlayPending = true;
            scheduleRebuild();
        };
        auto dim = std::make_shared<View>();
        dim->setFrame({0.0, 0.0, w, h});
        attachTap(dim, cancelPending);
        deleteOverlay->addSubview(dim);

        const bool isBox = pendingDeleteKind == "box";
        const double panelW = std::min(w - 56.0, 320.0);
        const double textW = panelW - 40.0;
        auto message = makeLabel(isBox ? "只删除本机 BOX 订阅与已安装脚本，不会影响订阅源本身。"
                                       : "只删除本机 hub 订阅包，不会影响源本身。",
                                 13.0, FontWeight::Regular, Color::secondaryLabel(), 0);
        const double bodyH = std::min(measuredHeight(message, textW), 54.0);
        const double panelH = 118.0 + bodyH;
        const double x = (w - panelW) / 2.0;
        const double y = (h - panelH) / 2.0;
        const auto panel = makeGlassCard(26.0, true);
        panel->setFrame({x, y, panelW, panelH});
        deleteOverlay->addSubview(panel);
        deletePanel = panel;

        auto title = makeLabel("删除「" + pendingDeleteName + "」？", 17.0, FontWeight::Semibold, Color::label(), 2);
        title->setFrame({20.0, 18.0, textW, 42.0});
        panel->contentView()->addSubview(title);
        message->setFrame({20.0, 60.0, textW, bodyH});
        panel->contentView()->addSubview(message);

        const double buttonY = panelH - 60.0;
        const double gap = 10.0;
        const double buttonW = (textW - gap) / 2.0;
        const auto cancel = makeGlassCard(17.0, true);
        cancel->setFrame({20.0, buttonY, buttonW, 42.0});
        auto cancelLabel = makeLabel("取消", 14.0, FontWeight::Semibold, Color::label(), 1);
        cancelLabel->setFrame({0.0, 11.0, buttonW, 20.0});
        cancel->contentView()->addSubview(cancelLabel);
        attachTap(cancel, cancelPending);
        panel->contentView()->addSubview(cancel);

        const auto confirm = makeGlassCard(17.0, true);
        confirm->setBackgroundColor(Color::systemRed().withAlphaComponent(0.14f));
        confirm->setFrame({20.0 + buttonW + gap, buttonY, buttonW, 42.0});
        auto confirmLabel = makeLabel("删除", 14.0, FontWeight::Semibold, Color::systemRed(), 1);
        confirmLabel->setFrame({0.0, 11.0, buttonW, 20.0});
        confirm->contentView()->addSubview(confirmLabel);
        attachTap(confirm, [this, kind = pendingDeleteKind, id = pendingDeleteId]() {
            pendingDeleteId.clear();
            pendingDeleteName.clear();
            overlayPending = true;
            scheduleRebuild();
            if (emit) emit("deleteConfirm|" + kind + "|" + id);
        });
        panel->contentView()->addSubview(confirm);
    }

    // ================================================================================
    // 第六十四轮：订阅页内置 Hub/BOX 播放器（UiUi 液态玻璃控件 + 现有 GL RGBA 帧通路）
    // ================================================================================

    void buildPlayerOverlay() {
        if (playerControlsBuilt || !owner) return;
        playerControlsBuilt = true;
        playerOverlay = std::make_shared<View>();
        playerOverlay->setBackgroundColor(Color(0.03f, 0.03f, 0.04f, 1.0f));
        playerOverlay->setHidden(true);
        playerOverlay->setUserInteractionEnabled(true);
        owner->addSubview(playerOverlay);

        playerSource = std::make_shared<DiscoverFrameImageSource>();
        playerVideo = std::make_shared<ImageView>(uiui::Image::fromSource(playerSource, 1.0));
        playerVideo->setContentGravity(ipr::ContentGravity::ResizeAspect);
        playerVideo->setBackgroundColor(Color(0.0f, 0.0f, 0.0f, 1.0f));
        playerVideo->setUserInteractionEnabled(false);
        playerVideo->setHidden(true);
        playerOverlay->addSubview(playerVideo);

        playerVideoTouch = std::make_shared<View>();
        playerVideoTouch->setBackgroundColor(Color());
        playerVideoTouch->setUserInteractionEnabled(true);
        attachTap(playerVideoTouch, [this]() {
            if (!playerOpen) return;
            if (!playerError.empty()) {
                if (emit) emit("playerRetry");
            } else {
                if (emit) emit("playerTogglePause");
            }
        });
        playerOverlay->addSubview(playerVideoTouch);

        playerBackButton = makeGlassCard(20.0, true);
        playerBackIcon = std::make_shared<ImageView>(flashui::iconImage(flashui::IconName::ArrowLeft));
        playerBackIcon->setContentGravity(ipr::ContentGravity::ResizeAspect);
        playerBackIcon->setTintColor(Color::white());
        playerBackIcon->setUserInteractionEnabled(false);
        playerBackIcon->setFrame({12.0, 12.0, 16.0, 16.0});
        playerBackButton->contentView()->addSubview(playerBackIcon);
        attachTap(playerBackButton, [this]() {
            if (emit) emit("playerClose");
        });
        playerOverlay->addSubview(playerBackButton);

        playerTitleLabel = makeLabel("", 15.0, FontWeight::Semibold, Color::white(), 1);
        playerTitleLabel->setFrame({0.0, 0.0, 100.0, 22.0});
        playerOverlay->addSubview(playerTitleLabel);
        playerSubtitleLabel = makeLabel("", 11.0, FontWeight::Regular, Color::white().withAlphaComponent(0.78f), 1);
        playerSubtitleLabel->setFrame({0.0, 0.0, 100.0, 16.0});
        playerOverlay->addSubview(playerSubtitleLabel);

        playerCenterPlayButton = makeGlassCard(32.0, true);
        playerCenterPlayIcon = std::make_shared<ImageView>(flashui::iconImage(flashui::IconName::PauseFill));
        playerCenterPlayIcon->setContentGravity(ipr::ContentGravity::ResizeAspect);
        playerCenterPlayIcon->setTintColor(Color::white());
        playerCenterPlayIcon->setUserInteractionEnabled(false);
        playerCenterPlayIcon->setFrame({19.0, 19.0, 26.0, 26.0});
        playerCenterPlayButton->contentView()->addSubview(playerCenterPlayIcon);
        attachTap(playerCenterPlayButton, [this]() {
            if (!playerOpen) return;
            if (!playerError.empty()) {
                if (emit) emit("playerRetry");
            } else {
                if (emit) emit("playerTogglePause");
            }
        });
        playerOverlay->addSubview(playerCenterPlayButton);

        playerLoadingLabel = makeLabel("正在加载…", 13.0, FontWeight::Medium, Color::white(), 2);
        playerLoadingLabel->setTextAlignment(uiui::TextAlignment::Center);
        playerLoadingLabel->setFrame({24.0, 0.0, 100.0, 22.0});
        playerOverlay->addSubview(playerLoadingLabel);

        playerErrorLabel = makeLabel("", 13.0, FontWeight::Medium, Color::white(), 3);
        playerErrorLabel->setTextAlignment(uiui::TextAlignment::Center);
        playerErrorLabel->setFrame({28.0, 0.0, 100.0, 72.0});
        playerErrorLabel->setHidden(true);
        playerOverlay->addSubview(playerErrorLabel);

        playerRetryButton = makeGlassCard(20.0, true);
        auto retryLabel = makeLabel("重试", 14.0, FontWeight::Semibold, Color::white(), 1);
        retryLabel->setTextAlignment(uiui::TextAlignment::Center);
        retryLabel->setFrame({0.0, 0.0, 112.0, 40.0});
        playerRetryButton->contentView()->addSubview(retryLabel);
        playerRetryButton->setHidden(true);
        attachTap(playerRetryButton, [this]() {
            if (emit) emit("playerRetry");
        });
        playerOverlay->addSubview(playerRetryButton);

        playerBottomPanel = makeGlassCard(24.0, false);
        playerCurrentLabel = makeLabel("00:00", 11.0, FontWeight::Medium, Color::white(), 1);
        playerDurationLabel = makeLabel("00:00", 11.0, FontWeight::Medium, Color::white(), 1);
        playerDurationLabel->setTextAlignment(uiui::TextAlignment::Right);
        playerBottomPanel->contentView()->addSubview(playerCurrentLabel);
        playerBottomPanel->contentView()->addSubview(playerDurationLabel);

        playerProgressTouch = std::make_shared<View>();
        playerProgressTouch->setBackgroundColor(Color());
        playerProgressTouch->setUserInteractionEnabled(true);
        playerBottomPanel->contentView()->addSubview(playerProgressTouch);
        playerTrackBg = std::make_shared<View>();
        playerTrackBg->setBackgroundColor(Color::white().withAlphaComponent(0.26f));
        playerTrackBg->layer()->setCornerRadius(2.5);
        playerTrackBg->setClipsToBounds(true);
        playerTrackBg->setUserInteractionEnabled(false);
        playerProgressTouch->addSubview(playerTrackBg);
        playerTrackFill = std::make_shared<View>();
        playerTrackFill->setBackgroundColor(Color::white());
        playerTrackFill->layer()->setCornerRadius(2.5);
        playerTrackFill->setClipsToBounds(true);
        playerTrackFill->setUserInteractionEnabled(false);
        playerProgressTouch->addSubview(playerTrackFill);
        playerKnob = std::make_shared<View>();
        playerKnob->setBackgroundColor(Color::white());
        playerKnob->layer()->setCornerRadius(6.0);
        playerKnob->setClipsToBounds(true);
        playerKnob->setUserInteractionEnabled(false);
        playerProgressTouch->addSubview(playerKnob);

        playerProgressTarget = std::make_shared<OneProgressTarget>();
        playerProgressTarget->onTap = [this](uiui::TapGestureRecognizer &tap) {
            if (!playerOpen || playerDurationMs <= 0 || playerTrackWidth <= 0.0) return;
            const auto location = tap.locationInView(playerProgressTouch);
            if (!location) return;
            const double ratio = std::clamp(location->x / playerTrackWidth, 0.0, 1.0);
            playerPositionMs = static_cast<long long>(ratio * static_cast<double>(playerDurationMs));
            applyPlayerProgressInternal(playerPositionMs, playerDurationMs);
            if (emit) emit("playerSeek|" + std::to_string(playerPositionMs));
        };
        playerProgressTarget->onPan = [this](uiui::PanGestureRecognizer &pan) {
            switch (pan.state()) {
                case uiui::GestureState::Began:
                case uiui::GestureState::Changed: {
                    if (playerDurationMs <= 0 || playerTrackWidth <= 0.0) break;
                    const auto location = pan.locationInView(playerProgressTouch);
                    if (!location) break;
                    playerScrubbing = true;
                    const double ratio = std::clamp(location->x / playerTrackWidth, 0.0, 1.0);
                    playerScrubMs = static_cast<long long>(ratio * static_cast<double>(playerDurationMs));
                    applyPlayerProgressInternal(playerScrubMs, playerDurationMs);
                    break;
                }
                case uiui::GestureState::Ended: {
                    if (!playerScrubbing || playerDurationMs <= 0) break;
                    playerScrubbing = false;
                    playerPositionMs = playerScrubMs;
                    if (emit) emit("playerSeek|" + std::to_string(playerPositionMs));
                    break;
                }
                case uiui::GestureState::Cancelled:
                case uiui::GestureState::Failed:
                    playerScrubbing = false;
                    applyPlayerProgressInternal(playerPositionMs, playerDurationMs);
                    break;
                default:
                    break;
            }
        };
        auto progressTap = std::make_shared<uiui::TapGestureRecognizer>(1);
        progressTap->addTarget(playerProgressTarget, &OneProgressTarget::handleTap);
        playerProgressTouch->addGestureRecognizer(progressTap);
        auto progressPan = std::make_shared<uiui::PanGestureRecognizer>();
        progressPan->setMaximumNumberOfTouches(1);
        progressPan->setHysteresis(0.0);
        progressPan->addTarget(playerProgressTarget, &OneProgressTarget::handlePan);
        playerProgressTouch->addGestureRecognizer(progressPan);
        playerOverlay->addSubview(playerBottomPanel);
    }

    void applyPlayerProgressInternal(long long positionMs, long long durationMs) {
        if (!playerCurrentLabel || !playerDurationLabel) return;
        const long long duration = std::max(0LL, durationMs);
        const long long position = std::clamp(positionMs, 0LL, duration > 0 ? duration : std::max(0LL, positionMs));
        playerCurrentLabel->setText(oneClock(position));
        playerDurationLabel->setText(oneClock(duration));
        const double ratio = duration > 0
            ? std::clamp(static_cast<double>(position) / static_cast<double>(duration), 0.0, 1.0) : 0.0;
        const double trackW = std::max(1.0, playerTrackWidth);
        const double fillW = trackW * ratio;
        if (playerTrackFill) playerTrackFill->setFrame({0.0, 13.5, fillW, 5.0});
        if (playerKnob) playerKnob->setFrame({std::max(0.0, fillW - 6.0), 10.0, 12.0, 12.0});
    }

    void syncPlayerOverlay() {
        if (!playerControlsBuilt || !playerOverlay) return;
        if (!playerOpen) {
            playerOverlay->setHidden(true);
            if (scroll) scroll->setHidden(false);
            playerHasFrame = false;
            playerScrubbing = false;
            return;
        }
        if (scroll) scroll->setHidden(true);
        if (channelMenuOverlay) channelMenuOverlay->setHidden(true);
        playerOverlay->setHidden(false);
        const double w = owner && owner->bounds().size.width > 0.0 ? owner->bounds().size.width : 390.0;
        const double h = owner && owner->bounds().size.height > 0.0 ? owner->bounds().size.height : 844.0;
        const double top = insets.top;
        const double bottom = insets.bottom;
        playerOverlay->setFrame({0.0, 0.0, w, h});
        const double videoTop = top + 58.0;
        const double videoBottom = h - bottom - 136.0;
        const double videoH = std::max(120.0, videoBottom - videoTop);
        playerVideo->setFrame({0.0, videoTop, w, videoH});
        playerVideo->setHidden(!playerHasFrame);
        playerVideoTouch->setFrame({0.0, videoTop, w, videoH});

        playerBackButton->setFrame({16.0, top + 8.0, 40.0, 40.0});
        playerTitleLabel->setText(playerTitle.empty() ? "正在播放" : playerTitle);
        playerTitleLabel->setFrame({66.0, top + 12.0, std::max(60.0, w - 66.0 - 20.0), 22.0});
        playerSubtitleLabel->setText(playerSubtitle);
        playerSubtitleLabel->setHidden(playerSubtitle.empty());
        playerSubtitleLabel->setFrame({66.0, top + 35.0, std::max(60.0, w - 66.0 - 20.0), 16.0});

        const double centerX = (w - 64.0) * 0.5;
        const double centerY = (videoTop + videoBottom) * 0.5 - 32.0;
        playerCenterPlayButton->setFrame({centerX, centerY, 64.0, 64.0});
        const bool hasError = !playerError.empty();
        playerCenterPlayButton->setHidden(playerLoading && !hasError);
        if (playerCenterPlayIcon) {
            playerCenterPlayIcon->setImage(flashui::iconImage(
                playerPaused ? flashui::IconName::PlayFill : flashui::IconName::PauseFill
            ));
        }
        playerLoadingLabel->setHidden(!(playerLoading && !hasError));
        playerLoadingLabel->setFrame({24.0, (videoTop + videoBottom) * 0.5 + 42.0, std::max(40.0, w - 48.0), 24.0});
        playerErrorLabel->setHidden(!hasError);
        playerErrorLabel->setText(playerError);
        playerErrorLabel->setFrame({28.0, (videoTop + videoBottom) * 0.5 - 42.0, std::max(80.0, w - 56.0), 76.0});
        playerRetryButton->setHidden(!hasError);
        playerRetryButton->setFrame({(w - 112.0) * 0.5, (videoTop + videoBottom) * 0.5 + 44.0, 112.0, 40.0});

        const double panelX = 16.0;
        const double panelW = std::max(200.0, w - 32.0);
        const double panelH = 108.0;
        const double panelY = h - bottom - 14.0 - panelH;
        playerBottomPanel->setFrame({panelX, panelY, panelW, panelH});
        playerCurrentLabel->setFrame({16.0, 34.0, 52.0, 18.0});
        playerDurationLabel->setFrame({panelW - 16.0 - 52.0, 34.0, 52.0, 18.0});
        const double touchW = std::max(60.0, panelW - 68.0 - 70.0);
        playerProgressTouch->setFrame({68.0, 28.0, touchW, 34.0});
        playerTrackWidth = touchW;
        playerTrackBg->setFrame({0.0, 13.5, touchW, 5.0});
        applyPlayerProgressInternal(playerScrubbing ? playerScrubMs : playerPositionMs, playerDurationMs);
    }

    void presentPlayerFrame(int width, int height, const uint8_t *rgbaBottomUp, size_t size) {
        if (!playerOpen || !playerControlsBuilt || !playerSource || !playerVideo ||
            !rgbaBottomUp || width <= 0 || height <= 0) return;
        playerFrameWidth = width;
        playerFrameHeight = height;
        playerSource->update(width, height, rgbaBottomUp, size);
        if (!playerSource->hasFrame()) return;
        playerVideo->setImage(uiui::Image::fromSource(playerSource, 1.0));
        playerVideo->setHidden(false);
        playerHasFrame = true;
    }

    void setPlayerProgress(long long positionMs, long long durationMs, bool paused) {
        if (!playerOpen || !playerControlsBuilt || playerScrubbing) return;
        playerPositionMs = std::max(0LL, positionMs);
        if (durationMs > 0) playerDurationMs = durationMs;
        playerPaused = paused;
        applyPlayerProgressInternal(playerPositionMs, playerDurationMs);
        if (playerCenterPlayIcon) {
            playerCenterPlayIcon->setImage(flashui::iconImage(
                paused ? flashui::IconName::PlayFill : flashui::IconName::PauseFill
            ));
        }
    }

    void rememberZoomSource(const std::shared_ptr<View> &source) {
        if (!source || !owner) return;
        const auto ownerPtr = owner->shared_from_this();
        const auto container = ownerPtr->superview();
        if (!container) return;
        ipr::Rect rect{};
        if (!momui::pageRectOfViewInContainer(source, container, rect)) return;
        zoomPendingSource = momui::PageZoomAnchor{
            rect, source->layer() ? source->layer()->cornerRadius() : 0.0,
        };
        zoomPendingTimestamp = zoomClockSeconds();
    }

    std::optional<momui::PageZoomAnchor> consumeZoomPending() {
        if (!zoomPendingSource) return std::nullopt;
        const bool fresh = zoomPendingTimestamp > 0.0 && (zoomClockSeconds() - zoomPendingTimestamp) <= 2.0;
        std::optional<momui::PageZoomAnchor> result = fresh ? zoomPendingSource : std::nullopt;
        zoomPendingSource.reset();
        zoomPendingTimestamp = -1.0;
        return result;
    }

    void attachCardTap(const std::shared_ptr<View> &view, std::function<void()> handler) {
        std::weak_ptr<View> weakView = view;
        const bool strongFeedback = selectedId == "jav" || selectedId == "huangguo";
        attachTap(view, [this, weakView, handler = std::move(handler)]() {
            if (const auto v = weakView.lock()) {
                rememberZoomSource(v);
            }
            if (handler) handler();
        }, strongFeedback ? 0.93 : 0.96, strongFeedback ? 0.76 : 0.78, strongFeedback);
    }

    std::optional<momui::PageZoomAnchor> edgeBackAnchor() {
        if (!owner) return std::nullopt;
        const auto it = zoomStageAnchors.find(stage);
        if (it == zoomStageAnchors.end()) return std::nullopt;
        const auto page = owner->shared_from_this();
        const auto origin = page->convertPointFromSuperview(it->second.rect.origin);
        if (!origin) return std::nullopt;
        return momui::PageZoomAnchor{
            ipr::Rect{origin->x, origin->y, it->second.rect.size.width, it->second.rect.size.height},
            it->second.sourceCornerRadius,
        };
    }

    void installInteractiveEdgeBack() {
        if (edgeBackPan || !owner) return;
        const auto page = owner->shared_from_this();
        momui::InteractiveEdgeBackController::Callbacks callbacks;
        callbacks.canBegin = [this]() {
            return stage != "list" && !playerOpen && !importPresented && !cookiePanelPresented;
        };
        callbacks.update = [this, page](double progress) {
            if (!scroll) return;
            momui::updatePageZoomInteraction(scroll, page, edgeBackAnchor().value_or(momui::PageZoomAnchor{}), progress);
        };
        callbacks.finish = [this]() { if (emit) emit("back"); };
        callbacks.cancel = [this]() { momui::cancelPageZoomInteraction(scroll); };
        edgeBackPan = momui::InteractiveEdgeBackController::attach(page, std::move(callbacks));
    }

    void rebuildContent() {
        if (!built || !content) return;
        installInteractiveEdgeBack();
        const bool stageTransition = !lastRenderedStage.empty() && lastRenderedStage != stage;
        const bool stageTransitionForward = (lastRenderedStage == "list" || lastRenderedStage == "catalog" ||
                                             lastRenderedStage == "source") &&
                                            (stage == "catalog" || stage == "detail" ||
                                             stage == "source" || stage == "sourceDetail");
        std::optional<momui::PageZoomAnchor> returnZoomAnchor;
        std::shared_ptr<ScrollView> outgoingScroll;
        if (stageTransition && stageTransitionForward && scroll) {
            stageScrollOffsets[lastRenderedStage] = scroll->contentOffset();
        }
        if (stageTransition && !stageTransitionForward) {
            if (const auto it = zoomStageAnchors.find(lastRenderedStage); it != zoomStageAnchors.end()) {
                returnZoomAnchor = it->second;
                zoomStageAnchors.erase(it);
            }
        }
        if (returnZoomAnchor && scroll && owner) {
            // 返回 zoom 必须保留旧详情作为退出层；旧实现先 clearChildren，再缩放新列表，方向和对象都不对。
            outgoingScroll = scroll;
            outgoingScroll->setUserInteractionEnabled(false);
            scroll = std::make_shared<ScrollView>();
            scroll->setBackgroundColor(Color::clear());
            scroll->setContentInsetAdjustmentBehavior(uiui::ScrollViewContentInsetAdjustmentBehavior::Never);
            scroll->setAlwaysBounceVertical(true);
            scroll->setShowsVerticalScrollIndicator(true);
            scroll->setFrame({0.0, 0.0, owner->bounds().size.width, owner->bounds().size.height});
            content = std::make_shared<View>();
            content->setBackgroundColor(Color::clear());
            scroll->addSubview(content);
            scroll->setDelegate(scrollDelegate);
            owner->insertSubview(scroll, 0);
        }
        rebuildPending = false;
        coverLayoutCoalesceTimer.reset();
        coverLayoutRefreshPending = false;
        coverReceivers.clear();
        pendingCoverLayoutPaths.clear();
        windowSlots.clear();
        windowSyncPending = false;
        windowCacheCount = 0;
        windowStamp = 0;
        clearChildren(content);
        double windowW = owner->bounds().size.width;
        if (!(windowW > 0.0)) windowW = 390.0;
        double windowH = owner->bounds().size.height;
        if (!(windowH > 0.0)) windowH = 844.0;
        const auto metrics = mom::layout::metricsForCurrent(windowW, windowH);
        mom::layout::setActive(metrics);
        const double width = metrics.contentWidth;
        const double contentX = metrics.contentOffsetX();
        const double usable = metrics.usableWidth();
        lastContentWidth = width;
        lastContentOffsetX = contentX;
        double y = insets.top + 14.0;
        if (stage == "catalog") rebuildCatalog(width, usable, y);
        else if (stage == "detail") rebuildDetail(width, usable, y);
        else if (stage == "source") rebuildSource(width, usable, y);
        else if (stage == "sourceDetail") rebuildSourceDetail(width, usable, y);
        else rebuildList(width, usable, y);
        y += 10.0;
        const double contentHeight = std::max(y + kBottomBarClearance + insets.bottom, windowH + 1.0);
        momui::resetPageTransition(content);
        content->setFrame({contentX, 0.0, width, contentHeight});
        scroll->setContentSize({windowW, contentHeight});
        if (outgoingScroll) {
            if (const auto it = stageScrollOffsets.find(stage); it != stageScrollOffsets.end()) {
                scroll->setContentOffset(it->second, false);
            }
        }
        if (!lastRenderedStage.empty() && lastRenderedStage != stage) {
            const bool forward = stageTransitionForward;
            std::optional<momui::PageZoomAnchor> zoomAnchor;
            if (forward) {
                zoomAnchor = consumeZoomPending();
                if (zoomAnchor) zoomStageAnchors[stage] = *zoomAnchor;
            } else {
                zoomAnchor = returnZoomAnchor;
            }
            const auto page = owner ? owner->shared_from_this() : nullptr;
            const auto container = page ? page->superview() : nullptr;
            if (forward && zoomAnchor && page && container) {
                // 整页视图从卡片矩形原位展开（content 本身可能是多屏高的滚动内容，直接缩放会偏离视口）。
                momui::resetPageTransition(page);
                momui::animatePageInFromSource(page, container, zoomAnchor->rect, 0.0, {}, zoomAnchor->sourceCornerRadius);
            } else if (!forward && zoomAnchor && outgoingScroll && page) {
                momui::resetPageTransition(page);
                // 锚点记录于 owner 的父视图坐标；退出层是 owner 的直接子视图，先换算到 owner 局部坐标。
                const auto origin = page->convertPointFromSuperview(zoomAnchor->rect.origin);
                if (origin) {
                    const ipr::Rect localAnchor{origin->x, origin->y, zoomAnchor->rect.size.width, zoomAnchor->rect.size.height};
                    momui::animatePageIn(content, 0.0);
                    momui::animatePageOutToSource(outgoingScroll, page, localAnchor, [outgoingScroll](bool) {
                        // 退出层绝不会重新成为当前层；完成或取消都可移除，避免快速操作留下透明拦截层。
                        outgoingScroll->setHidden(true);
                        outgoingScroll->removeFromSuperview();
                        outgoingScroll->setUserInteractionEnabled(true);
                    }, zoomAnchor->sourceCornerRadius);
                } else {
                    outgoingScroll->removeFromSuperview();
                    momui::animatePageIn(content, 0.0);
                }
            } else {
                if (outgoingScroll) outgoingScroll->removeFromSuperview();
                momui::animatePageIn(content, 0.0);
            }
        }
        lastRenderedStage = stage;
        windowContentHeight = contentHeight;
        windowViewportHeight = windowH;
        syncWindow();
        owner->setNeedsLayout();
    }

    void layout() {
        if (!built || !owner) return;
        const auto size = owner->bounds().size;
        if (!(size.width > 0.0) || !(size.height > 0.0)) return;
        scroll->setFrame({0.0, 0.0, size.width, size.height});
        const auto metrics = mom::layout::metricsForCurrent(size.width, size.height);
        if (std::abs(lastContentWidth - metrics.contentWidth) > 0.5 ||
            std::abs(lastContentOffsetX - metrics.contentOffsetX()) > 0.5) rebuildContent();
        if (overlayPending ||
            std::abs(lastOverlayW - size.width) > 0.5 ||
            std::abs(lastOverlayH - size.height) > 0.5) {
            rebuildOverlays();
        }
        if (channelMenuOpen) rebuildChannelMenu();
        if (playerControlsBuilt) syncPlayerOverlay();
    }
};

SubscriptionPageView::SubscriptionPageView(EventCallback onEvent) : impl_(std::make_unique<Impl>()) {
    impl_->owner = this;
    impl_->emit = std::move(onEvent);
}

SubscriptionPageView::~SubscriptionPageView() = default;

void SubscriptionPageView::prepare() {
    impl_->build();
}

void SubscriptionPageView::setInsets(uiui::EdgeInsets insets) {
    const auto current = impl_->insets;
    if (std::abs(current.top - insets.top) < 0.01 && std::abs(current.left - insets.left) < 0.01 &&
        std::abs(current.bottom - insets.bottom) < 0.01 && std::abs(current.right - insets.right) < 0.01) {
        return;
    }
    impl_->insets = insets;
    if (impl_->built) impl_->rebuildContent();
}

void SubscriptionPageView::applyState(const std::string &payload) {
    impl_->applyState(payload);
}

void SubscriptionPageView::updateCoverImage(const std::string &path) {
    if (!impl_ || path.empty()) return;
    impl_->updateCoverImage(path);
}

void SubscriptionPageView::setScrollObserver(std::function<void(uiui::ScrollView &)> observer) {
    impl_->scrollObserver = std::move(observer);
}

void SubscriptionPageView::presentPlayerFrame(int width, int height, const uint8_t *rgbaBottomUp, size_t size) {
    if (impl_) impl_->presentPlayerFrame(width, height, rgbaBottomUp, size);
}

void SubscriptionPageView::setPlayerProgress(long long positionMs, long long durationMs, bool paused) {
    if (impl_) impl_->setPlayerProgress(positionMs, durationMs, paused);
}

bool SubscriptionPageView::isPlayerOpen() const {
    return impl_ && impl_->playerOpen;
}

bool SubscriptionPageView::handleBack() {
    if (impl_->playerOpen) {
        if (impl_->emit) impl_->emit("playerClose");
        return true;
    }
    if (impl_->channelMenuOpen) {
        impl_->closeChannelMenu();
        return true;
    }
    if (!impl_->pendingDeleteId.empty()) {
        impl_->pendingDeleteKind.clear();
        impl_->pendingDeleteId.clear();
        impl_->pendingDeleteName.clear();
        impl_->overlayPending = true;
        impl_->scheduleRebuild();
        return true;
    }
    if (impl_->importOpen) {
        if (impl_->emit) impl_->emit("importClose");
        return true;
    }
    if (impl_->stage != "list") {
        if (impl_->emit) impl_->emit(impl_->stage == "catalog" ? "catalogBack" : (impl_->stage == "detail" ? "detailClose" : "sourceBack"));
        return true;
    }
    if (!impl_->selectedId.empty()) {
        if (impl_->emit) impl_->emit("selectClear");
        return true;
    }
    return false;
}

void SubscriptionPageView::layoutSubviews() {
    View::layoutSubviews();
    if (impl_) impl_->layout();
}