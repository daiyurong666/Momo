// FlashPageView.cpp — 快闪页 UiUi 实现（详见 FlashPageView.h 顶部说明）。
//
// Kotlin → Native 状态协议（UiUiNative.setFlashState 的 payload，逐行 key=value）：
//   active=<i>                当前屏索引
//   muted=<0|1>               静音
//   loading=<0|1>             首屏加载中
//   loadingMore=<0|1>         翻页加载中（顶部胶囊）
//   error=<text>              错误文本（空串表示无错误；换行由 Kotlin 侧替换为空格）
//   favorite=<0|1>            当前条是否已收藏
//   download=<0..3>           当前条下载状态：0 待下载 1 下载中 2 已下载 3 失败
//   recognizedVisible=<0|1>   识图结果卡片可见
//   recognizedText=<text>     识图标签文本（"A · B"）
//   paused=<0|1>              当前条播放器是否暂停
//   positionMs=<n> durationMs=<n>  当前条播放进度 / 总时长
//   toast=<text> toastId=<n>  Toast 文本及其递增序号（同文案再次出现也会重新弹出）
//   item=<id>\t<durationSec>\t<videoUrl>\t<thumbUrl>\t<account>   反复出现，按顺序构成列表

#include "FlashPageView.h"
#include "MOMDesignTokens.h"
#include "MOMLayoutMetrics.h"

#include "FlashIcons.h"

#include <mutex>
#include "FlashRecognitionOverlay.h"
#include "momui/PressFeedbackTapGestureRecognizer.h"

#include "Scene/ImageContent.h"
#include "UiUi/Animation/ViewAnimation/ViewAnimation.h"
#include "UiUi/Colors/Color.h"
#include "UiUi/Events/EventDispatcher.h"
#include "UiUi/Events/Timer/Timer.h"
#include "UiUi/Feedback/ImpactFeedbackGenerator/ImpactFeedbackGenerator.h"
#include "UiUi/Feedback/SelectionFeedbackGenerator/SelectionFeedbackGenerator.h"
#include "UiUi/Gestures/PanGestureRecognizer/PanGestureRecognizer.h"
#include "UiUi/Gestures/TapGestureRecognizer/TapGestureRecognizer.h"
#include "UiUi/Images/Image.h"
#include "UiUi/Text/Font/Font.h"
#include "UiUi/Traits/TraitCollection.h"
#include "UiUi/Views/ImageView/ImageView.h"
#include "UiUi/Views/Label/Label.h"
#include "UiUi/Views/ProgressView/ProgressView.h"
#include "UiUi/Views/ScrollView/ScrollView.h"
#include "UiUi/Views/View/View.h"
#include "UiUi/Views/VisualEffectView/VisualEffectView.h"
#include "UiUi/VisualEffects/BlurEffect.h"
#include "UiUi/VisualEffects/GlassEffect.h"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <limits>
#include <map>
#include <memory>
#include <string>
#include <utility>
#include <vector>

namespace {

using flashui::IconName;
using momflash::FlashRecognitionOverlay;

// MOMDesign.Space / Radius（与 MOM 0.11.9 源码一致的取值）。
constexpr double kSpaceXXS = 4.0;
constexpr double kSpaceXS = 8.0;
constexpr double kSpaceSM = 12.0;
constexpr double kSpaceMD = 16.0;
constexpr double kSpaceMargin = 20.0;
constexpr double kRadiusRow = 18.0;
constexpr double kRadiusCard = 22.0;

// 第六十一轮：快闪页动作钮/中心播放钮/胶囊/进度面板按 Phone/Foldable/Pad 分档表缩放，
// 所有可点控件强制不低于 44pt 触控下限；尺寸在每次 layout 前由分档结果决定。
inline double actionSide() { return mom::layout::controlHeight(44.0); }
inline double actionIconSide() { return mom::layout::visual(21.0); }
constexpr double kActionRailSpacing = 12.0;
inline double capsuleHeight() { return mom::layout::controlHeight(40.0); }
constexpr double kControlDuration = 0.26;
constexpr double kControlBounce = 0.14;
inline double centerPlaySide() { return mom::layout::controlHeight(72.0); }
inline double progressPanelHeight() { return mom::layout::controlHeight(54.0); }
constexpr double kProgressInnerPadX = 12.0;
constexpr double kProgressInnerPadY = 8.0;
constexpr double kProgressTrackRow = 22.0;
constexpr double kProgressTrackHeight = 3.0;
constexpr double kProgressKnobSide = 11.0;
constexpr double kDefaultVideoAspect = 9.0 / 16.0;
// 底栏（49 + safeBottom 的 62pt 药丸 + 上下余量）在页面底部的占位，控件与 Toast 都抬到它上方。
constexpr double kTabBarFootprint = 62.0;
constexpr double kToastHeight = 32.0;
constexpr double kControlsAutoHideSeconds = 4.0;
constexpr double kToastSeconds = 2.0;
// 空闲态（无 item）占位内容整体上移，给居中的玻璃播放钮让位（0.4.3）。
constexpr double kIdlePlaceholderLift = 112.0;

const uiui::AnimationOptions kControlAnimation(
    1, false, false, false, true
);

std::string formatClock(long long milliseconds) {
    long long ms = milliseconds;
    if (ms < 0 || !std::isfinite(static_cast<double>(ms))) {
        ms = 0;
    }
    const long long totalSeconds = ms / 1000;
    char buffer[32];
    std::snprintf(buffer, sizeof(buffer), "%lld:%02lld", totalSeconds / 60, totalSeconds % 60);
    return std::string(buffer);
}

struct FlashItemData {
    int id = 0;
    int durationSec = 0;
    std::string videoUrl;
    std::string thumbUrl;
    std::string account;
};

struct FlashStateData {
    std::vector<FlashItemData> items;
    int activeIndex = 0;
    bool muted = true;
    bool loading = false;
    bool loadingMore = false;
    std::string error;
    bool favorite = false;
    int download = 0;
    bool recognizedVisible = false;
    std::string recognizedText;
    bool privacy = false;
    bool paused = true;
    long long positionMs = 0;
    long long durationMs = 0;
    std::string toast;
    long long toastId = 0;
};

std::vector<std::string> splitBy(const std::string &text, char delimiter) {
    std::vector<std::string> parts;
    size_t start = 0;
    while (start <= text.size()) {
        const size_t end = text.find(delimiter, start);
        if (end == std::string::npos) {
            parts.push_back(text.substr(start));
            break;
        }
        parts.push_back(text.substr(start, end - start));
        start = end + 1;
    }
    return parts;
}

long long parseLong(const std::string &text, long long fallback = 0) {
    try {
        return std::stoll(text);
    } catch (...) {
        return fallback;
    }
}

FlashStateData parseStatePayload(const std::string &payload) {
    FlashStateData state;
    size_t position = 0;
    while (position <= payload.size()) {
        const size_t lineEnd = payload.find('\n', position);
        const std::string line = payload.substr(
            position, lineEnd == std::string::npos ? std::string::npos : lineEnd - position
        );
        if (lineEnd == std::string::npos) {
            position = payload.size() + 1;
        } else {
            position = lineEnd + 1;
        }
        if (line.empty()) {
            continue;
        }
        const size_t eq = line.find('=');
        if (eq == std::string::npos) {
            continue;
        }
        const std::string key = line.substr(0, eq);
        const std::string value = line.substr(eq + 1);
        if (key == "active") {
            state.activeIndex = static_cast<int>(parseLong(value));
        } else if (key == "muted") {
            state.muted = value == "1";
        } else if (key == "loading") {
            state.loading = value == "1";
        } else if (key == "loadingMore") {
            state.loadingMore = value == "1";
        } else if (key == "error") {
            state.error = value;
        } else if (key == "favorite") {
            state.favorite = value == "1";
        } else if (key == "download") {
            state.download = static_cast<int>(parseLong(value));
        } else if (key == "recognizedVisible") {
            state.recognizedVisible = value == "1";
        } else if (key == "recognizedText") {
            state.recognizedText = value;
        } else if (key == "privacy") {
            state.privacy = value == "1";
        } else if (key == "paused") {
            state.paused = value == "1";
        } else if (key == "positionMs") {
            state.positionMs = parseLong(value);
        } else if (key == "durationMs") {
            state.durationMs = parseLong(value);
        } else if (key == "toast") {
            state.toast = value;
        } else if (key == "toastId") {
            state.toastId = parseLong(value);
        } else if (key == "item") {
            const auto fields = splitBy(value, '\t');
            if (fields.size() >= 4) {
                FlashItemData item;
                item.id = static_cast<int>(parseLong(fields[0]));
                item.durationSec = static_cast<int>(parseLong(fields[1]));
                item.videoUrl = fields[2];
                item.thumbUrl = fields[3];
                item.account = fields.size() > 4 ? fields[4] : std::string();
                state.items.push_back(std::move(item));
            }
        }
    }
    return state;
}

bool sameItems(const std::vector<FlashItemData> &a, const std::vector<FlashItemData> &b) {
    if (a.size() != b.size()) {
        return false;
    }
    for (size_t i = 0; i < a.size(); ++i) {
        if (a[i].id != b[i].id || a[i].durationSec != b[i].durationSec || a[i].videoUrl != b[i].videoUrl) {
            return false;
        }
    }
    return true;
}

// ---------------------------------------------------------------------------------------------
// 图像源
// ---------------------------------------------------------------------------------------------

// 视频帧图像源：持有最近一帧 RGBA（自下而上的 GL 读回顺序），转成预乘 BGRA 顶行优先像素，
// rasterize 时按最近邻裁放（ImageView ResizeAspect 已保证宽高比一致）。
class FrameImageSource final : public ipr::ImageSource {
    public:
    void update(int width, int height, const uint8_t *rgbaBottomUp, size_t byteCount) {
        if (width <= 0 || height <= 0 || !rgbaBottomUp) {
            return;
        }
        const size_t w = static_cast<size_t>(width);
        const size_t h = static_cast<size_t>(height);
        if (w > (std::numeric_limits<size_t>::max() / 4) / h || byteCount < w * h * 4) {
            return;
        }
        std::lock_guard<std::mutex> lock(mutex_);
        if (pixels_.size() != w * h * 4) {
            pixels_.assign(w * h * 4, 0);
        }
        // 原地写入复用的 top-down 预乘 BGRA 缓冲，避免每帧再分配 ~0.9MB vector。
        // 视频帧 alpha 恒为 255，走快速通道直接换序 + 写 255；带透明度的帧再走精确预乘。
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
                    // 预乘 BGRA（alpha 非 255 时逐通道乘 alpha）。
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
        // 常见路径：UiUi ImageContent 以 FrameImageSource 的像素尺寸请求栅格化（640x360 等），
        // 直接整块拷贝复用缓冲，避免逐像素浮点最近邻循环造成的每帧 CPU 开销。
        if (width == width_ && height == height_) {
            if (pixels.size() != pixels_.size()) {
                pixels.resize(pixels_.size());
            }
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

// ---------------------------------------------------------------------------------------------
// 通用小部件
// ---------------------------------------------------------------------------------------------

// 穿透式覆盖容器：子视图命中时返回子视图，否则返回 nullptr（等同于 UIView hitTest 不吞
// 空白区域），这样 chrome / controls 覆盖层不会拦截 ScrollView 的滚动手势。
class PassthroughView final : public uiui::View {
    public:
    std::shared_ptr<uiui::View> hitTest(ipr::Point point) override {
        auto hit = uiui::View::hitTest(point);
        if (hit.get() == this) {
            return nullptr;
        }
        return hit;
    }
};

class TapTarget {
    public:
    std::function<void()> onTap;

    void fire() {
        if (onTap) {
            onTap();
        }
    }
};

// UiUi 手势 target 为 weak_ptr；由手势自身强持有回调 target，避免局部 shared_ptr 析构后点击全部失效。
class RetainingTapGestureRecognizer final : public momui::PressFeedbackTapGestureRecognizer {
    public:
    RetainingTapGestureRecognizer() : momui::PressFeedbackTapGestureRecognizer() {}
    void holdTarget(const std::shared_ptr<TapTarget> &target) { target_ = target; }

    private:
    std::shared_ptr<TapTarget> target_;
};

// 整屏横向拖拽手势：仅在横向速度明显大于纵向时开始（与竖直翻页 ScrollView 同时识别）。
class ScrubPanDelegate final : public uiui::GestureRecognizerDelegate {
    public:
    std::weak_ptr<uiui::PanGestureRecognizer> pan;
    std::weak_ptr<uiui::View> host;

    bool gestureRecognizerShouldBegin(const uiui::GestureRecognizer &recognizer) override {
        const auto *panRecognizer = dynamic_cast<const uiui::PanGestureRecognizer *>(&recognizer);
        const auto strongPan = pan.lock();
        const auto strongHost = host.lock();
        if (!panRecognizer || !strongPan || !strongHost) {
            return true;
        }
        const auto velocity = strongPan->velocityInView(strongHost);
        if (!velocity) {
            return true;
        }
        return std::abs(velocity->x) > std::abs(velocity->y) * 1.5;
    }

    bool shouldRecognizeSimultaneously(
        const uiui::GestureRecognizer &, const uiui::GestureRecognizer &
    ) override {
        return true;
    }
};

std::shared_ptr<uiui::VisualEffectView> makeGlassSurface(double cornerRadius, bool interactive) {
    auto effect = uiui::GlassEffect::effectWithStyle(uiui::GlassEffectStyle::Regular);
    effect->setInteractive(interactive);
    auto view = std::make_shared<uiui::VisualEffectView>(effect);
    view->setContinuousCornerRadius(cornerRadius);
    return view;
}

struct GlassIconButton {
    std::shared_ptr<uiui::VisualEffectView> view;
    std::shared_ptr<uiui::ImageView> icon;
    double side = actionSide();
    double iconSide = actionIconSide();

    void build(IconName name, double buttonSide, double glyphSide, std::function<void()> onTap) {
        side = buttonSide;
        iconSide = glyphSide;
        view = makeGlassSurface(buttonSide * 0.5, true);
        icon = std::make_shared<uiui::ImageView>(flashui::iconImage(name));
        icon->setContentGravity(ipr::ContentGravity::ResizeAspect);
        icon->setTintColor(uiui::Color::label());
        view->contentView()->addSubview(icon);
        auto target = std::make_shared<TapTarget>();
        target->onTap = std::move(onTap);
        auto tap = std::make_shared<RetainingTapGestureRecognizer>();
        tap->holdTarget(target);
        tap->addTarget(target, &TapTarget::fire);
        view->addGestureRecognizer(tap);
    }

    void setIcon(IconName name) {
        if (icon) {
            icon->setImage(flashui::iconImage(name));
        }
    }

    void setTint(uiui::Color color) {
        if (icon) {
            icon->setTintColor(color);
        }
    }

    void setFrame(ipr::Rect frame) {
        view->setFrame(frame);
        // 第六十一轮审查修复（D3）：圆形玻璃半径随当前档位 side 重设，不再沿用 build 时手机档圆角。
        view->setContinuousCornerRadius(std::min(frame.size.width, frame.size.height) * 0.5);
        // 图标尺寸随当前分档取视觉尺寸，避免 build 早于 layout 时锁死在手机档。
        const double glyph = std::min(std::min(frame.size.width, frame.size.height) * 0.5, actionIconSide());
        icon->setFrame({(frame.size.width - glyph) * 0.5, (frame.size.height - glyph) * 0.5, glyph, glyph});
    }
};

struct GlassCapsuleButton {
    std::shared_ptr<uiui::VisualEffectView> view;
    std::shared_ptr<uiui::ImageView> icon;
    std::shared_ptr<uiui::Label> label;
    double height = capsuleHeight();
    double iconSide = 17.0;
    double spacing = 5.0;
    double horizontalPadding = 14.0;

    void build(const std::string &title, IconName name, double capsuleHeight, std::function<void()> onTap) {
        height = capsuleHeight;
        view = makeGlassSurface(capsuleHeight * 0.5, true);
        icon = std::make_shared<uiui::ImageView>(flashui::iconImage(name));
        icon->setContentGravity(ipr::ContentGravity::ResizeAspect);
        icon->setTintColor(uiui::Color::label());
        view->contentView()->addSubview(icon);
        label = std::make_shared<uiui::Label>();
        label->setText(title);
        label->setFont(uiui::Font::systemFont(mom::design::scaledPointSize(13.0), uiui::FontWeight::Medium));
        label->setTextColor(uiui::Color::label());
        label->setUserInteractionEnabled(false);
        view->contentView()->addSubview(label);
        auto target = std::make_shared<TapTarget>();
        target->onTap = std::move(onTap);
        auto tap = std::make_shared<RetainingTapGestureRecognizer>();
        tap->holdTarget(target);
        tap->addTarget(target, &TapTarget::fire);
        view->addGestureRecognizer(tap);
    }

    void setTitle(const std::string &title) {
        if (label->text() != title) {
            label->setText(title);
        }
    }

    void setIcon(IconName name) {
        icon->setImage(flashui::iconImage(name));
    }

    double preferredWidth() const {
        const auto size = label->sizeThatFits({400.0, height});
        return horizontalPadding * 2.0 + iconSide + spacing + size.width;
    }

    void setFrameAt(double x, double y, double width) {
        view->setFrame({x, y, width, height});
        // 第六十一轮审查修复（D3）：胶囊半径按当前档位 capsuleHeight 重设。
        view->setContinuousCornerRadius(height * 0.5);
        const auto size = label->sizeThatFits({400.0, height});
        const double contentWidth = iconSide + spacing + size.width;
        const double startX = std::max(0.0, (width - contentWidth) * 0.5);
        icon->setFrame({startX, (height - iconSide) * 0.5, iconSide, iconSide});
        label->setFrame({startX + iconSide + spacing, (height - size.height) * 0.5, size.width, size.height});
    }
};

// ---------------------------------------------------------------------------------------------
// 快闪单屏单元
// ---------------------------------------------------------------------------------------------

class FlashCellView final : public uiui::View {
    public:
    FlashCellView(
        FlashItemData item, size_t index, std::function<void(const std::string &)> emit,
        std::shared_ptr<FrameImageSource> frameSource, std::function<void()> hapticLight,
        std::function<void()> hapticTick
    )
        : item_(std::move(item)), index_(index), emit_(std::move(emit)), frameSource_(std::move(frameSource)),
          hapticLight_(std::move(hapticLight)), hapticTick_(std::move(hapticTick)) {}

    void setup() {
        const auto self = std::static_pointer_cast<FlashCellView>(shared_from_this());

        thumbView_ = std::make_shared<uiui::ImageView>(nullptr);
        thumbView_->setUserInteractionEnabled(false);
        thumbView_->setContentGravity(ipr::ContentGravity::ResizeAspect);
        addSubview(thumbView_);

        videoView_ = std::make_shared<uiui::ImageView>(nullptr);
        videoView_->setUserInteractionEnabled(false);
        videoView_->setContentGravity(ipr::ContentGravity::ResizeAspect);
        videoView_->setHidden(true);
        addSubview(videoView_);

        // 隐私模式（MOM 0.12.1 FlashCell .privacyMode）：媒体区域高斯模糊 + 居中锁标，纯 UiUi。
        auto blurEffect = uiui::BlurEffect::effectWithBlurRadius(24.0, 0.0);
        privacyBlur_ = std::make_shared<uiui::VisualEffectView>(blurEffect);
        privacyBlur_->setUserInteractionEnabled(false);
        privacyBlur_->setHidden(true);
        addSubview(privacyBlur_);
        privacyLock_ = makeGlassSurface(actionSide() * 0.5, false);
        auto lockIcon = std::make_shared<uiui::ImageView>(flashui::iconImage(IconName::LockFill));
        lockIcon->setContentGravity(ipr::ContentGravity::ResizeAspect);
        lockIcon->setTintColor(uiui::Color::label());
        lockIcon->setUserInteractionEnabled(false);
        privacyLock_->contentView()->addSubview(lockIcon);
        privacyLockIcon_ = lockIcon;
        privacyLock_->setUserInteractionEnabled(false);
        privacyLock_->setHidden(true);
        addSubview(privacyLock_);

        // 快闪单屏的整屏手势层必须是可命中的普通 View：旧实现误用 PassthroughView（自身命中时返回
        // nullptr），导致所有触摸穿透到 FlashCellView，挂在 gestureView_ 上的单击/双击/横向 seek
        // 手势永远收不到事件，播放器控件无法唤出、暂停/快进全部失效。
        gestureView_ = std::make_shared<uiui::View>();
        gestureView_->setBackgroundColor(uiui::Color());
        addSubview(gestureView_);
        singleTap_ = std::make_shared<uiui::TapGestureRecognizer>(1);
        doubleTap_ = std::make_shared<uiui::TapGestureRecognizer>(2);
        singleTap_->requireFailureOf(doubleTap_);
        singleTap_->addTarget(self, &FlashCellView::handleSingleTap);
        doubleTap_->addTarget(self, &FlashCellView::handleDoubleTap);
        gestureView_->addGestureRecognizer(singleTap_);
        gestureView_->addGestureRecognizer(doubleTap_);

        scrubPan_ = std::make_shared<uiui::PanGestureRecognizer>();
        scrubPan_->setMaximumNumberOfTouches(1);
        scrubPan_->setHysteresis(8.0);
        scrubPan_->addTarget(self, &FlashCellView::handleScrubPan);
        scrubPanDelegate_ = std::make_shared<ScrubPanDelegate>();
        scrubPanDelegate_->pan = scrubPan_;
        scrubPanDelegate_->host = gestureView_;
        scrubPan_->setDelegate(scrubPanDelegate_);
        gestureView_->addGestureRecognizer(scrubPan_);

        centerPlay_ = makeGlassSurface(centerPlaySide() * 0.5, false);
        centerPlayIcon_ = std::make_shared<uiui::ImageView>(flashui::iconImage(IconName::PlayFill));
        centerPlayIcon_->setContentGravity(ipr::ContentGravity::ResizeAspect);
        centerPlayIcon_->setTintColor(uiui::Color::label());
        centerPlay_->contentView()->addSubview(centerPlayIcon_);
        centerPlay_->setUserInteractionEnabled(false);
        centerPlay_->setHidden(true);
        addSubview(centerPlay_);

        controls_ = std::make_shared<PassthroughView>();
        controls_->setAlpha(0.0);
        controls_->setHidden(true);
        controls_->setUserInteractionEnabled(false);
        addSubview(controls_);

        // 玻璃播放/暂停圆钮
        playPause_.build(IconName::PlayFill, actionSide(), actionIconSide(), [this]() {
            if (hapticLight_) {
                hapticLight_();
            }
            if (emit_) {
                emit_("playPause");
            }
        });
        controls_->addSubview(playPause_.view);

        // 玻璃进度面板：22pt 轨道命中区（含 3pt 轨道 / 11pt 滑块）+ 下方当前/总时长。
        progressPanel_ = makeGlassSurface(kRadiusRow, false);
        trackBg_ = std::make_shared<uiui::View>();
        trackBg_->setBackgroundColor(uiui::Color::label().withAlphaComponent(0.22f));
        trackBg_->layer()->setCornerRadius(kProgressTrackHeight * 0.5);
        trackBg_->setClipsToBounds(true);
        trackBg_->setUserInteractionEnabled(false);
        progressPanel_->contentView()->addSubview(trackBg_);

        trackFill_ = std::make_shared<uiui::View>();
        trackFill_->setBackgroundColor(uiui::Color::label());
        trackFill_->layer()->setCornerRadius(kProgressTrackHeight * 0.5);
        trackFill_->setClipsToBounds(true);
        trackFill_->setUserInteractionEnabled(false);
        progressPanel_->contentView()->addSubview(trackFill_);

        knob_ = std::make_shared<uiui::View>();
        knob_->setBackgroundColor(uiui::Color::label());
        knob_->layer()->setCornerRadius(kProgressKnobSide * 0.5);
        knob_->setClipsToBounds(true);
        knob_->setUserInteractionEnabled(false);
        progressPanel_->contentView()->addSubview(knob_);

        currentLabel_ = makeClockLabel();
        durationLabel_ = makeClockLabel();
        durationLabel_->setTextAlignment(uiui::TextAlignment::Right);
        progressPanel_->contentView()->addSubview(currentLabel_);
        progressPanel_->contentView()->addSubview(durationLabel_);

        scrubTouch_ = std::make_shared<uiui::View>();
        scrubTouch_->setBackgroundColor(uiui::Color());
        progressPanel_->contentView()->addSubview(scrubTouch_);
        progressTap_ = std::make_shared<uiui::TapGestureRecognizer>(1);
        progressTap_->addTarget(self, &FlashCellView::handleProgressTap);
        scrubTouch_->addGestureRecognizer(progressTap_);
        progressPan_ = std::make_shared<uiui::PanGestureRecognizer>();
        progressPan_->setMaximumNumberOfTouches(1);
        progressPan_->setHysteresis(0.0);
        progressPan_->addTarget(self, &FlashCellView::handleProgressPan);
        scrubTouch_->addGestureRecognizer(progressPan_);

        controls_->addSubview(progressPanel_);
        applyProgressInternal(0, 0);
    }

    const FlashItemData &item() const {
        return item_;
    }

    size_t index() const {
        return index_;
    }

    bool isActive() const {
        return active_;
    }

    void setThumbImage(const std::shared_ptr<const uiui::Image> &image) {
        if (image && thumbView_) {
            thumbView_->setImage(image);
        }
    }

    void onFrameAvailable() {
        if (!videoView_ || !frameSource_ || !frameSource_->hasFrame()) {
            return;
        }
        videoView_->setImage(uiui::Image::fromSource(frameSource_, 1.0));
        videoView_->setHidden(false);
        hasVideoFrame_ = true;
    }

    void setVideoNaturalSize(int width, int height) {
        if (width <= 0 || height <= 0) {
            return;
        }
        videoWidth_ = width;
        videoHeight_ = height;
        if (width_ > 0 && height_ > 0) {
            relayoutContent();
        }
    }

    void setActive(bool active) {
        if (active_ == active) {
            return;
        }
        active_ = active;
        if (!active) {
            ++controlsGeneration_;
            controlsVisible_ = false;
            if (hideTimer_) {
                hideTimer_->invalidate();
                hideTimer_.reset();
            }
            scrubbing_ = false;
            positionMs_ = 0;
            durationMs_ = 0;
            paused_ = true;
            if (controls_) {
                controls_->setAlpha(0.0);
                controls_->setHidden(true);
                controls_->setUserInteractionEnabled(false);
            }
            if (centerPlay_) {
                centerPlay_->setHidden(true);
            }
            if (privacyLock_) {
                privacyLock_->setHidden(true);
            }
            lastRatchet_ = -1;
            if (playPause_.icon) {
                playPause_.setIcon(IconName::PlayFill);
            }
            applyProgressInternal(0, 0);
        } else {
            if (privacyLock_) {
                privacyLock_->setHidden(!privacy_);
            }
            if (centerPlay_) {
                centerPlay_->setHidden(!paused_);
            }
            applyProgressInternal(positionMs_, durationMs_);
        }
    }

    void setPrivacy(bool enabled) {
        if (privacy_ == enabled) {
            return;
        }
        privacy_ = enabled;
        if (privacyBlur_) {
            privacyBlur_->setHidden(!privacy_);
        }
        if (privacyLock_) {
            privacyLock_->setHidden(!(privacy_ && active_));
        }
    }

    void setPaused(bool paused) {
        const bool changed = paused_ != paused;
        paused_ = paused;
        if (playPause_.icon && (changed || !pausedIconInitialized_)) {
            pausedIconInitialized_ = true;
            playPause_.setIcon(paused ? IconName::PlayFill : IconName::PauseFill);
        }
        if (centerPlay_ && (changed || !pausedIconInitialized_)) {
            centerPlay_->setHidden(!(paused_ && active_));
        }
    }

    void applyProgress(long long positionMs, long long durationMs) {
        positionMs_ = positionMs;
        durationMs_ = durationMs;
        if (!active_ || scrubbing_) {
            return;
        }
        applyProgressInternal(positionMs, durationMs);
    }

    void layoutCell(double width, double height, double topInset, double bottomInset) {
        if (laidOut_ &&
            std::abs(width_ - width) < 0.01 && std::abs(height_ - height) < 0.01 &&
            std::abs(topInset_ - topInset) < 0.01 && std::abs(bottomInset_ - bottomInset) < 0.01) {
            return;
        }
        width_ = width;
        height_ = height;
        topInset_ = topInset;
        bottomInset_ = bottomInset;
        laidOut_ = true;
        relayoutContent();
    }

    double landscapePromptCenterY() const {
        if (width_ <= 0 || height_ <= 0) {
            return 0;
        }
        const ipr::Rect video = videoRect();
        const double buttonOffset = std::min(video.size.height * 0.5 + 10.0 + 22.0, height_ * 0.5 - 44.0);
        return height_ * 0.5 + buttonOffset;
    }

    private:
    static std::shared_ptr<uiui::Label> makeClockLabel() {
        auto label = std::make_shared<uiui::Label>();
        label->setText("0:00");
        label->setFont(uiui::Font::systemFont(mom::design::scaledPointSize(11.0), uiui::FontWeight::Regular));
        label->setTextColor(uiui::Color::label());
        label->setUserInteractionEnabled(false);
        return label;
    }

    double videoAspect() const {
        if (videoWidth_ > 0 && videoHeight_ > 0) {
            return static_cast<double>(videoWidth_) / static_cast<double>(videoHeight_);
        }
        return kDefaultVideoAspect;
    }

    ipr::Rect videoRect() const {
        if (width_ <= 0 || height_ <= 0) {
            return {0, 0, 0, 0};
        }
        const bool landscapeDevice = width_ > height_;
        if (landscapeDevice) {
            return {0, 0, width_, height_};
        }
        const double naturalWidth = videoWidth_ > 0 ? static_cast<double>(videoWidth_) : width_;
        const double naturalHeight =
            videoHeight_ > 0 ? static_cast<double>(videoHeight_) : width_ / kDefaultVideoAspect;
        const double scale = std::min({1.0, width_ / naturalWidth, height_ / naturalHeight});
        const double shownWidth = std::max(naturalWidth * scale, 1.0);
        const double shownHeight = std::max(naturalHeight * scale, 1.0);
        return {(width_ - shownWidth) * 0.5, (height_ - shownHeight) * 0.5, shownWidth, shownHeight};
    }

    void relayoutContent() {
        if (width_ <= 0 || height_ <= 0) {
            return;
        }
        const bool landscapeDevice = width_ > height_;
        const ipr::Rect video = videoRect();
        const auto gravity =
            landscapeDevice ? ipr::ContentGravity::ResizeAspectFill : ipr::ContentGravity::ResizeAspect;
        for (const auto &view : {thumbView_, videoView_}) {
            if (!view) {
                continue;
            }
            view->setFrame(video);
            view->setContentGravity(gravity);
            if (!landscapeDevice) {
                view->layer()->setCornerRadius(kRadiusCard);
                view->setClipsToBounds(true);
            } else {
                view->layer()->setCornerRadius(0.0);
                view->setClipsToBounds(false);
            }
        }
        if (privacyBlur_) {
            privacyBlur_->setFrame(video);
            if (!landscapeDevice) {
                privacyBlur_->layer()->setCornerRadius(kRadiusCard);
                privacyBlur_->setClipsToBounds(true);
            } else {
                privacyBlur_->layer()->setCornerRadius(0.0);
                privacyBlur_->setClipsToBounds(false);
            }
        }
        if (privacyLock_) {
            privacyLock_->setFrame({
                (width_ - actionSide()) * 0.5, (height_ - actionSide()) * 0.5,
                actionSide(), actionSide()
            });
            privacyLock_->setContinuousCornerRadius(actionSide() * 0.5);
            const double lockGlyph = 21.0;
            if (privacyLockIcon_) {
                privacyLockIcon_->setFrame({
                    (actionSide() - lockGlyph) * 0.5, (actionSide() - lockGlyph) * 0.5,
                    lockGlyph, lockGlyph
                });
            }
        }
        if (gestureView_) {
            gestureView_->setFrame({0, 0, width_, height_});
        }
        if (centerPlay_) {
            const double x = (width_ - centerPlaySide()) * 0.5;
            const double y = (height_ - centerPlaySide()) * 0.5;
            centerPlay_->setFrame({x, y, centerPlaySide(), centerPlaySide()});
            centerPlay_->setContinuousCornerRadius(centerPlaySide() * 0.5);
            const double glyph = 30.0;
            centerPlayIcon_->setFrame({
                (centerPlaySide() - glyph) * 0.5 + 2.0, (centerPlaySide() - glyph) * 0.5, glyph, glyph
            });
        }
        if (controls_) {
            controls_->setFrame({0, 0, width_, height_});
        }
        const double bottomPadding = bottomInset_ + (landscapeDevice ? kSpaceSM : kSpaceXS);
        const double panelWidth = std::max(0.0, width_ - 2.0 * kSpaceMargin);
        panelWidth_ = panelWidth;
        const double panelX = kSpaceMargin;
        const double panelY = height_ - bottomPadding - progressPanelHeight();
        progressPanel_->setFrame({panelX, panelY, panelWidth, progressPanelHeight()});
        trackWidth_ = std::max(0.0, panelWidth - 2.0 * kProgressInnerPadX);
        const double trackY = kProgressInnerPadY + (kProgressTrackRow - kProgressTrackHeight) * 0.5;
        trackBg_->setFrame({kProgressInnerPadX, trackY, trackWidth_, kProgressTrackHeight});
        knob_->setFrame({
            kProgressInnerPadX, kProgressInnerPadY + (kProgressTrackRow - kProgressKnobSide) * 0.5, kProgressKnobSide,
            kProgressKnobSide
        });
        scrubTouch_->setFrame({kProgressInnerPadX, kProgressInnerPadY, trackWidth_, kProgressTrackRow});
        const double labelY = kProgressInnerPadY + kProgressTrackRow + 4.0;
        currentLabel_->setFrame({kProgressInnerPadX, labelY, 60.0, 12.0});
        durationLabel_->setFrame({panelWidth - kProgressInnerPadX - 60.0, labelY, 60.0, 12.0});
        playPause_.setFrame({
            kSpaceMargin, panelY - 4.0 - actionSide(), actionSide(), actionSide()
        });
        applyProgressInternal(positionMs_, durationMs_);
    }

    void applyProgressInternal(long long positionMs, long long durationMs) {
        if (!trackWidth_ || trackWidth_ <= 0.0 || !trackFill_ || !knob_) {
            if (currentLabel_) {
                currentLabel_->setText(formatClock(positionMs));
                durationLabel_->setText(formatClock(durationMs));
            }
            return;
        }
        double ratio = 0.0;
        if (durationMs > 0) {
            ratio = std::clamp(static_cast<double>(positionMs) / static_cast<double>(durationMs), 0.0, 1.0);
        }
        const double trackY = kProgressInnerPadY + (kProgressTrackRow - kProgressTrackHeight) * 0.5;
        const double fillWidth = std::max(std::min(kProgressTrackHeight, trackWidth_), trackWidth_ * ratio);
        trackFill_->setFrame({kProgressInnerPadX, trackY, fillWidth, kProgressTrackHeight});
        const double knobX = std::clamp(
            kProgressInnerPadX + trackWidth_ * ratio - kProgressKnobSide * 0.5, kProgressInnerPadX,
            kProgressInnerPadX + std::max(0.0, trackWidth_ - kProgressKnobSide)
        );
        knob_->setFrame({
            knobX, kProgressInnerPadY + (kProgressTrackRow - kProgressKnobSide) * 0.5, kProgressKnobSide,
            kProgressKnobSide
        });
        currentLabel_->setText(formatClock(positionMs));
        durationLabel_->setText(formatClock(durationMs));
        // Swift 只在拖动进度条 / 手势 seek 时给棘轮 tick（beginScrub + seek(to:)），
        // 正常播放期间只更新进度条，避免每隔 1/60 时长凭空震动。
        if (active_ && scrubbing_ && durationMs > 0 && hapticTick_) {
            const long long ratchet = positionMs * 60 / durationMs;
            if (ratchet != lastRatchet_) {
                if (lastRatchet_ >= 0) {
                    hapticTick_();
                }
                lastRatchet_ = ratchet;
            }
        } else if (durationMs <= 0) {
            lastRatchet_ = -1;
        }
    }

    void handleSingleTap(uiui::TapGestureRecognizer &) {
        toggleControls();
    }

    void handleDoubleTap(uiui::TapGestureRecognizer &) {
        if (hapticLight_) {
            hapticLight_();
        }
        if (emit_) {
            emit_("playPause");
        }
    }

    void beginScrub() {
        if (scrubbing_) {
            return;
        }
        scrubbing_ = true;
        scrubBaseMs_ = positionMs_;
        if (hapticLight_) {
            hapticLight_();
        }
        if (hideTimer_) {
            hideTimer_->invalidate();
            hideTimer_.reset();
        }
        if (!controlsVisible_) {
            showControls();
        }
        if (emit_) {
            emit_("scrubBegan");
        }
    }

    void endScrub() {
        if (!scrubbing_) {
            return;
        }
        scrubbing_ = false;
        scheduleHide();
        if (emit_) {
            emit_("scrubEnded");
        }
    }

    void emitScrubTarget(double targetMs) {
        const double clamped = std::clamp(targetMs, 0.0, std::max(0.0, static_cast<double>(durationMs_)));
        positionMs_ = static_cast<long long>(std::llround(clamped));
        applyProgressInternal(positionMs_, durationMs_);
        if (emit_) {
            emit_("scrub|" + std::to_string(positionMs_));
        }
    }

    void handleScrubPan(uiui::PanGestureRecognizer &pan) {
        switch (pan.state()) {
            case uiui::GestureState::Began:
                beginScrub();
                break;
            case uiui::GestureState::Changed: {
                if (!scrubbing_) {
                    beginScrub();
                }
                const auto translation = pan.translationInView(gestureView_);
                if (!translation || durationMs_ <= 0) {
                    break;
                }
                const double ratio = translation->x / std::max(1.0, width_);
                emitScrubTarget(scrubBaseMs_ + ratio * durationMs_ * 0.9);
                break;
            }
            case uiui::GestureState::Ended:
            case uiui::GestureState::Cancelled:
            case uiui::GestureState::Failed:
                endScrub();
                break;
            default:
                break;
        }
    }

    void handleProgressTap(uiui::TapGestureRecognizer &tap) {
        if (!scrubTouch_ || trackWidth_ <= 0.0 || durationMs_ <= 0) {
            return;
        }
        const auto location = tap.locationInView(scrubTouch_);
        if (!location) {
            return;
        }
        if (hapticLight_) {
            hapticLight_();
        }
        const double ratio = std::clamp(location->x / trackWidth_, 0.0, 1.0);
        positionMs_ = static_cast<long long>(std::llround(ratio * durationMs_));
        applyProgressInternal(positionMs_, durationMs_);
        if (emit_) {
            emit_("seek|" + std::to_string(positionMs_));
        }
        scheduleHide();
    }

    void handleProgressPan(uiui::PanGestureRecognizer &pan) {
        switch (pan.state()) {
            case uiui::GestureState::Began:
            case uiui::GestureState::Changed: {
                if (durationMs_ <= 0 || trackWidth_ <= 0.0) {
                    break;
                }
                const auto location = pan.locationInView(scrubTouch_);
                if (!location) {
                    break;
                }
                if (!scrubbing_) {
                    beginScrub();
                }
                const double ratio = std::clamp(location->x / trackWidth_, 0.0, 1.0);
                emitScrubTarget(ratio * durationMs_);
                break;
            }
            case uiui::GestureState::Ended:
            case uiui::GestureState::Cancelled:
            case uiui::GestureState::Failed:
                endScrub();
                break;
            default:
                break;
        }
    }

    void showControls() {
        if (controlsVisible_) {
            return;
        }
        controlsVisible_ = true;
        const uint64_t generation = ++controlsGeneration_;
        controls_->setHidden(false);
        controls_->setUserInteractionEnabled(true);
        controls_->setAlpha(0.0);
        const std::weak_ptr<FlashCellView> weak = std::static_pointer_cast<FlashCellView>(shared_from_this());
        const auto controls = controls_;
        uiui::View::animateSpring(
            kControlDuration, kControlBounce, 0.0, 0.0, kControlAnimation,
            [controls]() { controls->setAlpha(1.0); },
            [weak, generation](bool) {
                const auto cell = weak.lock();
                if (cell && cell->controlsGeneration_ != generation) {
                    return;
                }
            }
        );
        scheduleHide();
    }

    void hideControls() {
        if (!controlsVisible_) {
            return;
        }
        controlsVisible_ = false;
        const uint64_t generation = ++controlsGeneration_;
        controls_->setUserInteractionEnabled(false);
        const std::weak_ptr<FlashCellView> weak = std::static_pointer_cast<FlashCellView>(shared_from_this());
        const auto controls = controls_;
        uiui::View::animateSpring(
            kControlDuration, kControlBounce, 0.0, 0.0, kControlAnimation,
            [controls]() { controls->setAlpha(0.0); },
            [weak, generation, controls](bool) {
                const auto cell = weak.lock();
                if (cell && cell->controlsGeneration_ == generation && !cell->controlsVisible_) {
                    controls->setHidden(true);
                }
            }
        );
    }

    void toggleControls() {
        if (controlsVisible_) {
            hideControls();
        } else {
            showControls();
        }
    }

    void scheduleHide() {
        if (hideTimer_) {
            hideTimer_->invalidate();
            hideTimer_.reset();
        }
        if (!controlsVisible_ || scrubbing_) {
            return;
        }
        const auto dispatcher = uiui::EventDispatcher::eventDispatcherForView(*this);
        if (!dispatcher) {
            return;
        }
        const std::weak_ptr<FlashCellView> weak = std::static_pointer_cast<FlashCellView>(shared_from_this());
        auto timer = uiui::Timer::create(kControlsAutoHideSeconds, false, [weak](uiui::Timer &) {
            if (const auto cell = weak.lock()) {
                cell->hideTimer_.reset();
                cell->hideControls();
            }
        });
        hideTimer_ = timer;
        dispatcher->addTimer(timer);
    }

    FlashItemData item_;
    size_t index_ = 0;
    std::function<void(const std::string &)> emit_;
    std::shared_ptr<FrameImageSource> frameSource_;
    std::function<void()> hapticLight_;
    std::function<void()> hapticTick_;

    std::shared_ptr<uiui::ImageView> thumbView_;
    std::shared_ptr<uiui::ImageView> videoView_;
    std::shared_ptr<uiui::VisualEffectView> privacyBlur_;
    std::shared_ptr<uiui::VisualEffectView> privacyLock_;
    std::shared_ptr<uiui::ImageView> privacyLockIcon_;
    std::shared_ptr<uiui::View> gestureView_;
    std::shared_ptr<uiui::TapGestureRecognizer> singleTap_;
    std::shared_ptr<uiui::TapGestureRecognizer> doubleTap_;
    std::shared_ptr<uiui::PanGestureRecognizer> scrubPan_;
    std::shared_ptr<ScrubPanDelegate> scrubPanDelegate_;
    std::shared_ptr<uiui::VisualEffectView> centerPlay_;
    std::shared_ptr<uiui::ImageView> centerPlayIcon_;
    std::shared_ptr<PassthroughView> controls_;
    GlassIconButton playPause_;
    std::shared_ptr<uiui::VisualEffectView> progressPanel_;
    std::shared_ptr<uiui::View> trackBg_;
    std::shared_ptr<uiui::View> trackFill_;
    std::shared_ptr<uiui::View> knob_;
    std::shared_ptr<uiui::Label> currentLabel_;
    std::shared_ptr<uiui::Label> durationLabel_;
    std::shared_ptr<uiui::View> scrubTouch_;
    std::shared_ptr<uiui::TapGestureRecognizer> progressTap_;
    std::shared_ptr<uiui::PanGestureRecognizer> progressPan_;

    bool laidOut_ = false;
    bool active_ = false;
    bool paused_ = true;
    bool pausedIconInitialized_ = false;
    bool scrubbing_ = false;
    bool controlsVisible_ = false;
    bool hasVideoFrame_ = false;
    int videoWidth_ = 0;
    int videoHeight_ = 0;
    long long positionMs_ = 0;
    long long durationMs_ = 0;
    double scrubBaseMs_ = 0.0;
    double width_ = 0.0;
    double height_ = 0.0;
    double topInset_ = 0.0;
    double bottomInset_ = 0.0;
    double trackWidth_ = 0.0;
    double panelWidth_ = 0.0;
    uint64_t controlsGeneration_ = 0;
    long long lastRatchet_ = -1;
    bool privacy_ = false;
    std::shared_ptr<uiui::Timer> hideTimer_;
};

class FlashScrollDelegate final : public uiui::ScrollViewDelegate {
    public:
    explicit FlashScrollDelegate(std::function<void(uiui::ScrollView &)> onScroll)
        : onScroll_(std::move(onScroll)) {}

    void scrollViewDidScroll(uiui::ScrollView &scrollView) override {
        if (onScroll_) {
            onScroll_(scrollView);
        }
    }

    private:
    std::function<void(uiui::ScrollView &)> onScroll_;
};

enum class PlaceholderMode { Hidden, Loading, Error, Empty };

} // namespace

// ---------------------------------------------------------------------------------------------
// FlashPageView::Impl
// ---------------------------------------------------------------------------------------------

struct FlashPageView::Impl {
    FlashPageView *owner = nullptr;
    EventCallback emit;

    FlashStateData state;
    std::vector<FlashItemData> builtItems;
    std::vector<std::shared_ptr<FlashCellView>> cells;
    std::map<int, std::shared_ptr<const uiui::Image>> thumbs;
    std::map<int, std::shared_ptr<FrameImageSource>> frames;
    std::map<int, std::pair<int, int>> videoSizes;
    std::map<int, std::pair<int, int>> pendingFrames; // 未建 cell 时只保留 source，尺寸随 source 自带

    std::shared_ptr<uiui::ScrollView> scroll;
    std::shared_ptr<FlashScrollDelegate> scrollDelegate;
    std::function<void(uiui::ScrollView &)> scrollObserver;

    std::shared_ptr<PassthroughView> chrome;
    GlassCapsuleButton refreshButton;
    GlassIconButton muteButton;
    GlassIconButton favoriteButton;
    GlassIconButton downloadButton;
    GlassIconButton recognizeButton;

    std::shared_ptr<uiui::VisualEffectView> loadingPill;
    std::shared_ptr<uiui::Label> loadingPillLabel;

    std::shared_ptr<PassthroughView> placeholder;
    std::shared_ptr<uiui::ImageView> placeholderIcon;
    std::shared_ptr<uiui::Label> placeholderLabel;
    std::shared_ptr<uiui::ProgressView> placeholderBar;
    GlassCapsuleButton retryButton;
    PlaceholderMode placeholderMode = PlaceholderMode::Hidden;

    std::shared_ptr<uiui::VisualEffectView> recognizedPanel;
    std::shared_ptr<uiui::Label> recognizedTitleLabel;
    std::shared_ptr<uiui::Label> recognizedBodyLabel;
    std::shared_ptr<PassthroughView> recognizedCloseTouch;
    std::shared_ptr<uiui::ImageView> recognizedCloseIcon;

    std::shared_ptr<uiui::View> toastView;
    std::shared_ptr<uiui::Label> toastLabel;
    std::shared_ptr<uiui::Timer> toastTimer;
    long long lastToastId = 0;

    GlassCapsuleButton rotateButton;
    bool rotateToLandscape = true;

    std::shared_ptr<FlashRecognitionOverlay> overlay;
    std::shared_ptr<uiui::ImpactFeedbackGenerator> hapticLight;
    std::shared_ptr<uiui::SelectionFeedbackGenerator> hapticSelection;

    // 空闲态播放器舞台（无 item：加载 / 错误 / 空）：顶部按钮常显；整屏承接单击，显隐玻璃播放器控件。
    std::shared_ptr<uiui::View> idleTapCatcher;
    std::shared_ptr<PassthroughView> idleControls;
    std::shared_ptr<uiui::VisualEffectView> idleCenterPlay;
    std::shared_ptr<uiui::ImageView> idleCenterPlayIcon;
    GlassIconButton idlePlayPause;
    std::shared_ptr<uiui::VisualEffectView> idleProgressPanel;
    std::shared_ptr<uiui::View> idleTrackBg;
    std::shared_ptr<uiui::View> idleTrackFill;
    std::shared_ptr<uiui::View> idleKnob;
    std::shared_ptr<uiui::Label> idleCurrentLabel;
    std::shared_ptr<uiui::Label> idleDurationLabel;
    std::shared_ptr<uiui::Timer> idleHideTimer;
    bool idleControlsVisible = false;
    uint64_t idleControlsGeneration = 0;

    uiui::EdgeInsets insets{};
    int activeIndex = 0;
    bool suppressActiveNotification = false;

    double layoutWidth = 0.0;
    double layoutHeight = 0.0;
    bool built = false;

    void sendEvent(const std::string &event) {
        if (emit) {
            emit(event);
        }
    }

    static std::shared_ptr<uiui::Label> makeIdleClockLabel() {
        auto label = std::make_shared<uiui::Label>();
        label->setText("0:00");
        label->setFont(uiui::Font::systemFont(mom::design::scaledPointSize(11.0), uiui::FontWeight::Regular));
        label->setTextColor(uiui::Color::label());
        label->setUserInteractionEnabled(false);
        return label;
    }

    // 0.4.3：空闲态（items 为空）也有完整的页面按钮与播放器控件。
    // 之前 updateChrome 用 hasItems 隐藏四个动作钮、控件只存在于 item cell 里，断网首屏失败时整页只剩占位。
    void buildIdleStage() {
        idleTapCatcher = std::make_shared<uiui::View>();
        idleTapCatcher->setBackgroundColor(uiui::Color());
        chrome->addSubview(idleTapCatcher);
        {
            auto target = std::make_shared<TapTarget>();
            target->onTap = [this]() { toggleIdleControls(); };
            auto tap = std::make_shared<RetainingTapGestureRecognizer>();
            tap->holdTarget(target);
            tap->addTarget(target, &TapTarget::fire);
            idleTapCatcher->addGestureRecognizer(tap);
        }

        idleControls = std::make_shared<PassthroughView>();
        idleControls->setBackgroundColor(uiui::Color());
        idleControls->setAlpha(0.0);
        idleControls->setHidden(true);
        idleControls->setUserInteractionEnabled(false);
        chrome->addSubview(idleControls);

        // 居中玻璃播放钮（与 FlashCellView 的 centerPlay 同规格）。
        idleCenterPlay = makeGlassSurface(centerPlaySide() * 0.5, false);
        idleCenterPlayIcon = std::make_shared<uiui::ImageView>(flashui::iconImage(IconName::PlayFill));
        idleCenterPlayIcon->setContentGravity(ipr::ContentGravity::ResizeAspect);
        idleCenterPlayIcon->setTintColor(uiui::Color::label());
        idleCenterPlay->contentView()->addSubview(idleCenterPlayIcon);
        idleCenterPlay->setUserInteractionEnabled(false);
        idleControls->addSubview(idleCenterPlay);

        // 底部玻璃播放圆钮（与 cell 一致；无 item 时点击由 Kotlin 侧 Toast 提示）。
        idlePlayPause.build(IconName::PlayFill, actionSide(), actionIconSide(), [this]() {
            sendEvent("playPause");
        });
        idleControls->addSubview(idlePlayPause.view);

        // 底部玻璃进度面板（0:00 / 0:00，纯展示、不响应拖动）。
        idleProgressPanel = makeGlassSurface(kRadiusRow, false);
        idleProgressPanel->setUserInteractionEnabled(false);
        idleTrackBg = std::make_shared<uiui::View>();
        idleTrackBg->setBackgroundColor(uiui::Color::label().withAlphaComponent(0.22f));
        idleTrackBg->layer()->setCornerRadius(kProgressTrackHeight * 0.5);
        idleTrackBg->setClipsToBounds(true);
        idleTrackBg->setUserInteractionEnabled(false);
        idleProgressPanel->contentView()->addSubview(idleTrackBg);

        idleTrackFill = std::make_shared<uiui::View>();
        idleTrackFill->setBackgroundColor(uiui::Color::label());
        idleTrackFill->layer()->setCornerRadius(kProgressTrackHeight * 0.5);
        idleTrackFill->setClipsToBounds(true);
        idleTrackFill->setUserInteractionEnabled(false);
        idleProgressPanel->contentView()->addSubview(idleTrackFill);

        idleKnob = std::make_shared<uiui::View>();
        idleKnob->setBackgroundColor(uiui::Color::label());
        idleKnob->layer()->setCornerRadius(kProgressKnobSide * 0.5);
        idleKnob->setClipsToBounds(true);
        idleKnob->setUserInteractionEnabled(false);
        idleProgressPanel->contentView()->addSubview(idleKnob);

        idleCurrentLabel = makeIdleClockLabel();
        idleDurationLabel = makeIdleClockLabel();
        idleDurationLabel->setTextAlignment(uiui::TextAlignment::Right);
        idleProgressPanel->contentView()->addSubview(idleCurrentLabel);
        idleProgressPanel->contentView()->addSubview(idleDurationLabel);

        idleControls->addSubview(idleProgressPanel);
    }

    void layoutIdleStage(double width, double height) {
        if (!idleTapCatcher || !idleControls) {
            return;
        }
        idleTapCatcher->setFrame({0, 0, width, height});
        idleControls->setFrame({0, 0, width, height});
        const double centerX = (width - centerPlaySide()) * 0.5;
        const double centerY = (height - centerPlaySide()) * 0.5;
        idleCenterPlay->setFrame({centerX, centerY, centerPlaySide(), centerPlaySide()});
        idleCenterPlay->setContinuousCornerRadius(centerPlaySide() * 0.5);
        const double glyph = 30.0;
        idleCenterPlayIcon->setFrame({
            (centerPlaySide() - glyph) * 0.5 + 2.0, (centerPlaySide() - glyph) * 0.5, glyph, glyph
        });

        const double bottomPadding =
            (width > height ? insets.bottom : insets.bottom + kTabBarFootprint) + kSpaceXS;
        const double panelWidth = std::max(0.0, width - 2.0 * kSpaceMargin);
        const double panelX = kSpaceMargin;
        const double panelY = height - bottomPadding - progressPanelHeight();
        idleProgressPanel->setFrame({panelX, panelY, panelWidth, progressPanelHeight()});
        const double trackWidth = std::max(0.0, panelWidth - 2.0 * kProgressInnerPadX);
        const double trackY = kProgressInnerPadY + (kProgressTrackRow - kProgressTrackHeight) * 0.5;
        idleTrackBg->setFrame({kProgressInnerPadX, trackY, trackWidth, kProgressTrackHeight});
        idleTrackFill->setFrame({
            kProgressInnerPadX, trackY, std::min(kProgressTrackHeight, trackWidth), kProgressTrackHeight
        });
        idleKnob->setFrame({
            kProgressInnerPadX, kProgressInnerPadY + (kProgressTrackRow - kProgressKnobSide) * 0.5, kProgressKnobSide,
            kProgressKnobSide
        });
        const double labelY = kProgressInnerPadY + kProgressTrackRow + 4.0;
        idleCurrentLabel->setFrame({kProgressInnerPadX, labelY, 60.0, 12.0});
        idleDurationLabel->setFrame({panelWidth - kProgressInnerPadX - 60.0, labelY, 60.0, 12.0});
        idlePlayPause.setFrame({
            kSpaceMargin, panelY - 4.0 - actionSide(), actionSide(), actionSide()
        });
    }

    void hideIdleControlsImmediately() {
        if (idleHideTimer) {
            idleHideTimer->invalidate();
            idleHideTimer.reset();
        }
        ++idleControlsGeneration;
        idleControlsVisible = false;
        if (idleControls) {
            idleControls->setHidden(true);
            idleControls->setAlpha(0.0);
            idleControls->setUserInteractionEnabled(false);
        }
    }

    void scheduleIdleHide() {
        if (idleHideTimer) {
            idleHideTimer->invalidate();
            idleHideTimer.reset();
        }
        if (!idleControlsVisible) {
            return;
        }
        const auto dispatcher = uiui::EventDispatcher::eventDispatcherForView(*owner);
        if (!dispatcher) {
            return;
        }
        const std::weak_ptr<FlashPageView> weak =
            std::static_pointer_cast<FlashPageView>(owner->shared_from_this());
        auto timer = uiui::Timer::create(kControlsAutoHideSeconds, false, [weak](uiui::Timer &) {
            if (const auto view = weak.lock()) {
                view->impl_->idleHideTimer.reset();
                view->impl_->hideIdleControls();
            }
        });
        idleHideTimer = timer;
        dispatcher->addTimer(timer);
    }

    void showIdleControls() {
        if (!idleControls || idleControlsVisible || !idleTapCatcher || idleTapCatcher->isHidden()) {
            return;
        }
        idleControlsVisible = true;
        const uint64_t generation = ++idleControlsGeneration;
        idleControls->setHidden(false);
        idleControls->setUserInteractionEnabled(true);
        idleControls->setAlpha(0.0);
        const auto controls = idleControls;
        const std::weak_ptr<FlashPageView> weak =
            std::static_pointer_cast<FlashPageView>(owner->shared_from_this());
        uiui::View::animateSpring(
            kControlDuration, kControlBounce, 0.0, 0.0, kControlAnimation,
            [controls]() { controls->setAlpha(1.0); },
            [weak, generation](bool) {
                const auto view = weak.lock();
                if (!view || view->impl_->idleControlsGeneration != generation) {
                    return;
                }
            }
        );
        scheduleIdleHide();
    }

    void hideIdleControls() {
        if (!idleControlsVisible || !idleControls) {
            return;
        }
        idleControlsVisible = false;
        const uint64_t generation = ++idleControlsGeneration;
        if (idleHideTimer) {
            idleHideTimer->invalidate();
            idleHideTimer.reset();
        }
        idleControls->setUserInteractionEnabled(false);
        const auto controls = idleControls;
        const std::weak_ptr<FlashPageView> weak =
            std::static_pointer_cast<FlashPageView>(owner->shared_from_this());
        uiui::View::animateSpring(
            kControlDuration, kControlBounce, 0.0, 0.0, kControlAnimation,
            [controls]() { controls->setAlpha(0.0); },
            [weak, generation, controls](bool) {
                const auto view = weak.lock();
                if (!view) {
                    return;
                }
                if (view->impl_->idleControlsGeneration == generation && !view->impl_->idleControlsVisible) {
                    controls->setHidden(true);
                }
            }
        );
    }

    void toggleIdleControls() {
        if (!cells.empty()) {
            return;
        }
        if (idleControlsVisible) {
            hideIdleControls();
        } else {
            showIdleControls();
        }
    }

    void build() {
        if (built) {
            return;
        }
        built = true;
        // 先按当前窗口尺寸设置分档，确保首次 build 出的控件尺寸与首帧 layout 一致。
        mom::layout::setActive(mom::layout::metricsForCurrent(owner->bounds().size.width, owner->bounds().size.height));
        owner->setBackgroundColor(uiui::Color::clear());
        const auto ownerView = std::static_pointer_cast<uiui::View>(owner->shared_from_this());
        hapticLight = uiui::ImpactFeedbackGenerator::create(uiui::ImpactFeedbackStyle::Light, ownerView);
        hapticSelection = uiui::SelectionFeedbackGenerator::create(ownerView);

        scroll = std::make_shared<uiui::ScrollView>();
        scroll->setBackgroundColor(uiui::Color());
        scroll->setContentInsetAdjustmentBehavior(uiui::ScrollViewContentInsetAdjustmentBehavior::Never);
        scroll->setAlwaysBounceVertical(true);
        scroll->setShowsVerticalScrollIndicator(false);
        scroll->setPagingEnabled(true);
        scroll->setClipsToBounds(true);
        scrollDelegate = std::make_shared<FlashScrollDelegate>([this](uiui::ScrollView &sv) { handleScroll(sv); });
        scroll->setDelegate(scrollDelegate);
        owner->addSubview(scroll);

        chrome = std::make_shared<PassthroughView>();
        chrome->setBackgroundColor(uiui::Color());
        owner->addSubview(chrome);

        // 空闲态舞台放在 chrome 最底层：顶部动作钮、占位重试钮都压在它上面优先命中。
        buildIdleStage();

        refreshButton.build("刷新", IconName::Refresh, capsuleHeight(), [this]() { triggerLightHaptic(); sendEvent("refresh"); });
        chrome->addSubview(refreshButton.view);

        muteButton.build(IconName::SpeakerSlashFill, actionSide(), actionIconSide(), [this]() { triggerLightHaptic(); sendEvent("mute"); });
        favoriteButton.build(IconName::Heart, actionSide(), actionIconSide(), [this]() { triggerLightHaptic(); sendEvent("favorite"); });
        downloadButton.build(IconName::ArrowDownCircle, actionSide(), actionIconSide(), [this]() { triggerLightHaptic(); sendEvent("download"); });
        recognizeButton.build(IconName::Viewfinder, actionSide(), actionIconSide(), [this]() { triggerLightHaptic(); sendEvent("recognize"); });
        for (const auto &button : {&muteButton, &favoriteButton, &downloadButton, &recognizeButton}) {
            chrome->addSubview(button->view);
        }

        // 顶部翻页加载胶囊
        loadingPill = makeGlassSurface(18.0, false);
        loadingPillLabel = std::make_shared<uiui::Label>();
        loadingPillLabel->setText("正在加载");
        loadingPillLabel->setFont(uiui::Font::systemFont(mom::design::scaledPointSize(13.0), uiui::FontWeight::Medium));
        loadingPillLabel->setTextColor(uiui::Color::label());
        loadingPillLabel->setUserInteractionEnabled(false);
        loadingPill->contentView()->addSubview(loadingPillLabel);
        loadingPill->setHidden(true);
        chrome->addSubview(loadingPill);

        // 占位视图（加载 / 错误 / 空）
        placeholder = std::make_shared<PassthroughView>();
        placeholder->setBackgroundColor(uiui::Color());
        chrome->addSubview(placeholder);

        placeholderBar = std::make_shared<uiui::ProgressView>(uiui::ProgressViewStyle::Bar);
        placeholderBar->setProgress(0.45f);
        placeholderBar->setProgressTintColor(uiui::Color::label());
        placeholderBar->setTrackTintColor(uiui::Color::label().withAlphaComponent(0.2f));
        placeholderBar->setUserInteractionEnabled(false);
        placeholder->addSubview(placeholderBar);

        placeholderIcon = std::make_shared<uiui::ImageView>(flashui::iconImage(IconName::WifiExclamationmark));
        placeholderIcon->setContentGravity(ipr::ContentGravity::ResizeAspect);
        placeholderIcon->setTintColor(uiui::Color::secondaryLabel());
        placeholderIcon->setUserInteractionEnabled(false);
        placeholder->addSubview(placeholderIcon);

        placeholderLabel = std::make_shared<uiui::Label>();
        placeholderLabel->setText("正在加载");
        placeholderLabel->setFont(uiui::Font::systemFont(mom::design::scaledPointSize(15.0), uiui::FontWeight::Regular));
        placeholderLabel->setTextColor(uiui::Color::secondaryLabel());
        placeholderLabel->setTextAlignment(uiui::TextAlignment::Center);
        placeholderLabel->setNumberOfLines(0);
        placeholderLabel->setLineBreakMode(uiui::LineBreakMode::WordWrapping);
        placeholderLabel->setUserInteractionEnabled(false);
        placeholder->addSubview(placeholderLabel);

        retryButton.build("重试", IconName::Refresh, capsuleHeight(), [this]() { sendEvent("retry"); });
        placeholder->addSubview(retryButton.view);

        // 识图结果玻璃卡片
        recognizedPanel = makeGlassSurface(kRadiusCard, false);
        recognizedPanel->setHidden(true);
        chrome->addSubview(recognizedPanel);
        recognizedTitleLabel = std::make_shared<uiui::Label>();
        recognizedTitleLabel->setText("识图结果");
        recognizedTitleLabel->setFont(uiui::Font::systemFont(mom::design::scaledPointSize(15.0), uiui::FontWeight::Semibold));
        recognizedTitleLabel->setTextColor(uiui::Color::label());
        recognizedTitleLabel->setUserInteractionEnabled(false);
        recognizedPanel->contentView()->addSubview(recognizedTitleLabel);
        recognizedBodyLabel = std::make_shared<uiui::Label>();
        recognizedBodyLabel->setFont(uiui::Font::systemFont(mom::design::scaledPointSize(13.0), uiui::FontWeight::Regular));
        recognizedBodyLabel->setTextColor(uiui::Color::secondaryLabel());
        recognizedBodyLabel->setNumberOfLines(0);
        recognizedBodyLabel->setLineBreakMode(uiui::LineBreakMode::WordWrapping);
        recognizedBodyLabel->setUserInteractionEnabled(false);
        recognizedPanel->contentView()->addSubview(recognizedBodyLabel);
        recognizedCloseTouch = std::make_shared<PassthroughView>();
        recognizedCloseTouch->setBackgroundColor(uiui::Color());
        recognizedPanel->contentView()->addSubview(recognizedCloseTouch);
        recognizedCloseIcon = std::make_shared<uiui::ImageView>(flashui::iconImage(IconName::XmarkCircleFill));
        recognizedCloseIcon->setContentGravity(ipr::ContentGravity::ResizeAspect);
        recognizedCloseIcon->setTintColor(uiui::Color::label());
        recognizedCloseTouch->addSubview(recognizedCloseIcon);
        {
            auto target = std::make_shared<TapTarget>();
            target->onTap = [this]() { sendEvent("recognizeClose"); };
            auto tap = std::make_shared<RetainingTapGestureRecognizer>();
            tap->holdTarget(target);
            tap->addTarget(target, &TapTarget::fire);
            recognizedCloseTouch->addGestureRecognizer(tap);
        }

        // Toast
        toastView = std::make_shared<uiui::View>();
        toastView->setBackgroundColor(uiui::Color::withWhite(0.0f, 0.72f));
        toastView->layer()->setCornerRadius(kToastHeight * 0.5);
        toastView->setClipsToBounds(true);
        toastView->setUserInteractionEnabled(false);
        toastView->setHidden(true);
        chrome->addSubview(toastView);
        toastLabel = std::make_shared<uiui::Label>();
        toastLabel->setFont(uiui::Font::systemFont(mom::design::scaledPointSize(13.0), uiui::FontWeight::Medium));
        toastLabel->setTextColor(uiui::Color::white());
        toastLabel->setUserInteractionEnabled(false);
        toastView->addSubview(toastLabel);

        // 转屏胶囊
        rotateButton.build("横屏", IconName::Landscape, capsuleHeight(), [this]() {
            sendEvent(rotateToLandscape ? "rotate|landscape" : "rotate|portrait");
        });
        rotateButton.view->setHidden(true);
        chrome->addSubview(rotateButton.view);

        // 0.12.1 识图 / 识图搜索覆盖层：半屏液态玻璃 Sheet、分组搜索结果、结果详情预览。
        overlay = std::make_shared<FlashRecognitionOverlay>([this](const std::string &event) { sendEvent(event); });
        overlay->prepare();
        owner->addSubview(overlay);
    }

    void triggerLightHaptic() {
        if (hapticLight) {
            hapticLight->impactOccurred();
        }
    }

    int activeItemId() const {
        if (builtItems.empty()) {
            return 0;
        }
        const int idx = std::clamp(activeIndex, 0, static_cast<int>(builtItems.size()) - 1);
        return builtItems[static_cast<size_t>(idx)].id;
    }

    double activeVideoAspect() const {
        if (builtItems.empty()) {
            return kDefaultVideoAspect;
        }
        const int idx = std::clamp(activeIndex, 0, static_cast<int>(builtItems.size()) - 1);
        const int id = builtItems[static_cast<size_t>(idx)].id;
        const auto it = videoSizes.find(id);
        if (it != videoSizes.end() && it->second.first > 0 && it->second.second > 0) {
            return static_cast<double>(it->second.first) / static_cast<double>(it->second.second);
        }
        return kDefaultVideoAspect;
    }

    std::shared_ptr<FrameImageSource> frameSourceFor(int itemId) {
        auto it = frames.find(itemId);
        if (it != frames.end()) {
            return it->second;
        }
        auto source = std::make_shared<FrameImageSource>();
        frames.emplace(itemId, source);
        return source;
    }

    bool isCellAttached(size_t index) const {
        return index < cells.size() && cells[index] != nullptr &&
            cells[index]->superview().get() == scroll.get();
    }

    // 第四十六轮：按窗口懒创建 cell。未进入当前页 ±1 的条目不再创建几十套液态玻璃子树，
    // 滚出 ±2 的 cell 直接释放并保留缩略图/视频帧缓存，回滚回来时按同一状态重建。
    std::shared_ptr<FlashCellView> ensureCell(size_t index) {
        if (index >= builtItems.size()) {
            return nullptr;
        }
        if (cells.size() < builtItems.size()) {
            cells.resize(builtItems.size());
        }
        auto &slot = cells[index];
        if (!slot) {
            const auto &item = builtItems[index];
            slot = std::make_shared<FlashCellView>(
                item, static_cast<int>(index), [this](const std::string &event) { sendEvent(event); },
                frameSourceFor(item.id), [this]() { triggerLightHaptic(); },
                [this]() {
                    if (hapticSelection) {
                        hapticSelection->selectionChanged();
                    }
                }
            );
            slot->setup();
        }
        return slot;
    }

    void mountCell(size_t index) {
        if (index >= builtItems.size() || isCellAttached(index)) {
            return;
        }
        auto cell = ensureCell(index);
        if (!cell) {
            return;
        }
        scroll->addSubview(cell);
        if (layoutWidth > 0.0 && layoutHeight > 0.0) {
            const double pageHeight = std::max(1.0, layoutHeight);
            const bool landscapeDevice = layoutWidth > layoutHeight;
            cell->setFrame({0.0, static_cast<double>(index) * pageHeight, layoutWidth, pageHeight});
            cell->layoutCell(
                layoutWidth, pageHeight, insets.top,
                landscapeDevice ? 0.0 : (insets.bottom + kTabBarFootprint)
            );
        }
        cell->setPrivacy(state.privacy);
        const auto thumbIt = thumbs.find(cell->item().id);
        if (thumbIt != thumbs.end()) {
            cell->setThumbImage(thumbIt->second);
        }
        const auto sizeIt = videoSizes.find(cell->item().id);
        if (sizeIt != videoSizes.end()) {
            cell->setVideoNaturalSize(sizeIt->second.first, sizeIt->second.second);
        }
        if (frames[cell->item().id]->hasFrame()) {
            cell->onFrameAvailable();
        }
    }

    // 第四十四轮：只把当前页与前后相邻页挂到滚动视图。48 个 cell 全挂时场景约 5800 节点，
    // 任何一次层级变化都会整表重算；窗口化后常驻场景的 cell 仅 3 个，切页时整文件重写内容
    // 也无需重排非可见页。
    void syncCellWindow(int center) {
        const int count = static_cast<int>(cells.size());
        if (count == 0) {
            return;
        }
        center = std::clamp(center, 0, count - 1);
        const int low = std::max(0, center - 1);
        const int high = std::min(count - 1, center + 1);
        const int keepLow = std::max(0, center - 2);
        const int keepHigh = std::min(count - 1, center + 2);
        for (int index = count - 1; index >= 0; --index) {
            auto &cell = cells[static_cast<size_t>(index)];
            if (index < keepLow || index > keepHigh) {
                if (cell) {
                    cell->removeFromSuperview();
                    cell.reset();
                }
                continue;
            }
            if ((index < low || index > high) && cell && cell->superview().get() == scroll.get()) {
                cell->removeFromSuperview();
            }
        }
        for (int index = low; index <= high; ++index) {
            mountCell(static_cast<size_t>(index));
        }
    }

    void rebuildCells() {
        for (auto &cell : cells) {
            if (cell) {
                cell->removeFromSuperview();
            }
        }
        builtItems = state.items;
        cells.assign(builtItems.size(), nullptr);
        // 只为当前页 ±1 创建并挂载 cell，其余条目保持为空槽，滚动到附近时再懒创建。
        syncCellWindow(activeIndex);
    }

    void applyActiveToCells(int target, bool applyProgress) {
        for (size_t i = 0; i < cells.size(); ++i) {
            if (!cells[i]) {
                continue;
            }
            const bool isTarget = static_cast<int>(i) == target;
            cells[i]->setActive(isTarget);
            if (isTarget) {
                cells[i]->setPaused(state.paused);
                if (applyProgress) {
                    cells[i]->applyProgress(state.positionMs, state.durationMs);
                } else {
                    cells[i]->applyProgress(0, 0);
                }
            }
        }
    }

    void handleScroll(uiui::ScrollView &sv) {
        if (scrollObserver) {
            scrollObserver(sv);
        }
        if (cells.empty() || layoutHeight <= 0.0) {
            return;
        }
        const double offsetY = sv.contentOffset().y;
        const int count = static_cast<int>(cells.size());
        const int index = std::clamp(static_cast<int>(std::llround(offsetY / layoutHeight)), 0, count - 1);
        if (index == activeIndex) {
            return;
        }
        activeIndex = index;
        syncCellWindow(index);
        applyActiveToCells(index, false);
        if (!suppressActiveNotification) {
            sendEvent("active|" + std::to_string(index));
        }
        // 翻页仅切换 cell 活跃态与控件显隐，不改变任何视图几何；不再触发整棵根树 setNeedsLayout()，
        // 避免快速滑动时每页一次全量重排造成掉帧。
    }

    void updateChrome() {
        muteButton.setIcon(state.muted ? IconName::SpeakerSlashFill : IconName::SpeakerWave2Fill);
        favoriteButton.setIcon(state.favorite ? IconName::HeartFill : IconName::Heart);
        favoriteButton.setTint(state.favorite ? uiui::Color::systemRed() : uiui::Color::label());
        switch (state.download) {
            case 1:
                downloadButton.setIcon(IconName::ArrowDownCircleDotted);
                break;
            case 2:
                downloadButton.setIcon(IconName::CheckmarkCircleFill);
                break;
            case 3:
                downloadButton.setIcon(IconName::ExclamationmarkCircle);
                break;
            default:
                downloadButton.setIcon(IconName::ArrowDownCircle);
                break;
        }
        const bool hasItems = !cells.empty();
        // 0.4.3：顶部动作按钮常显——加载 / 错误 / 空态（无 item）也显示，不再随 hasItems 隐藏。
        for (const auto &button : {&muteButton, &favoriteButton, &downloadButton, &recognizeButton}) {
            button->view->setHidden(false);
        }
        loadingPill->setHidden(!(state.loadingMore && hasItems));
        // 空闲态（无 item）：整屏单击层生效，单击显隐玻璃播放器控件；有 item 时交给各 cell 的控件层。
        if (idleTapCatcher) {
            idleTapCatcher->setHidden(hasItems);
            idleTapCatcher->setUserInteractionEnabled(!hasItems);
        }
        if (hasItems) {
            hideIdleControlsImmediately();
        }
    }

    void updatePlaceholderMode() {
        if (!state.items.empty()) {
            placeholderMode = PlaceholderMode::Hidden;
        } else if (state.loading) {
            placeholderMode = PlaceholderMode::Loading;
        } else if (!state.error.empty()) {
            placeholderMode = PlaceholderMode::Error;
        } else {
            placeholderMode = PlaceholderMode::Empty;
        }
        placeholder->setHidden(placeholderMode == PlaceholderMode::Hidden);
        placeholderBar->setHidden(placeholderMode != PlaceholderMode::Loading);
        placeholderIcon->setHidden(placeholderMode != PlaceholderMode::Error);
        retryButton.view->setHidden(placeholderMode != PlaceholderMode::Error);
        switch (placeholderMode) {
            case PlaceholderMode::Loading:
                placeholderLabel->setText("正在加载");
                break;
            case PlaceholderMode::Error:
                placeholderLabel->setText(state.error);
                break;
            case PlaceholderMode::Empty:
                placeholderLabel->setText("暂无内容");
                break;
            default:
                break;
        }
    }

    void updateRecognized() {
        // 0.12.1 改用 FlashRecognitionOverlay 的半屏 Sheet；旧玻璃结果卡始终隐藏，避免与 Sheet 冲突。
        if (recognizedPanel) {
            recognizedPanel->setHidden(true);
        }
    }

    void showToast(const std::string &text, long long toastId) {
        lastToastId = toastId;
        if (text.empty()) {
            toastView->setHidden(true);
            return;
        }
        toastLabel->setText(text);
        toastView->setHidden(false);
        if (toastTimer) {
            toastTimer->invalidate();
            toastTimer.reset();
        }
        const auto dispatcher = uiui::EventDispatcher::eventDispatcherForView(*owner);
        if (dispatcher) {
            const auto toast = toastView;
            auto timer = uiui::Timer::create(kToastSeconds, false, [toast](uiui::Timer &) {
                if (toast) {
                    toast->setHidden(true);
                }
            });
            toastTimer = timer;
            dispatcher->addTimer(timer);
        }
        owner->setNeedsLayout();
    }

    void applyState(const std::string &payload) {
        if (!built) {
            return;
        }
        if (overlay) {
            overlay->applyState(payload);
        }
        FlashStateData newState = parseStatePayload(payload);
        const bool itemsChanged = !sameItems(newState.items, builtItems);
        const bool loadingChanged = state.loading != newState.loading;
        const bool loadingMoreChanged = state.loadingMore != newState.loadingMore;
        const bool errorPresenceChanged = state.error.empty() != newState.error.empty();
        // 第四十七轮 P2-10：记录本次真正变化的状态，只同步受影响节点，避免任意非进度状态
        // 变化都遍历全部 cell 重设隐私、重刷 Chrome 图标和占位模式。
        const bool privacyChanged = state.privacy != newState.privacy;
        const bool mutedChanged = state.muted != newState.muted;
        const bool favoriteChanged = state.favorite != newState.favorite;
        const bool downloadChanged = state.download != newState.download;
        const bool emptyChanged = state.items.empty() != newState.items.empty();
        const bool chromeChanged = mutedChanged || favoriteChanged || downloadChanged ||
            loadingMoreChanged || emptyChanged || itemsChanged;
        const bool placeholderChanged = itemsChanged || loadingChanged || errorPresenceChanged || emptyChanged;
        state = std::move(newState);

        if (itemsChanged) {
            activeIndex = 0;
            rebuildCells();
            if (!cells.empty()) {
                const int target = std::clamp(state.activeIndex, 0, static_cast<int>(cells.size()) - 1);
                activeIndex = target;
                syncCellWindow(target);
                applyActiveToCells(target, true);
            }
            scroll->setContentSize({layoutWidth > 0 ? layoutWidth : 1.0, 0.0});
            owner->setNeedsLayout();
            layout();
            if (!cells.empty() && layoutHeight > 0.0) {
                suppressActiveNotification = true;
                scroll->setContentOffset({0.0, static_cast<double>(activeIndex) * layoutHeight}, false);
                suppressActiveNotification = false;
            }
        } else if (!cells.empty()) {
            const int target = std::clamp(state.activeIndex, 0, static_cast<int>(cells.size()) - 1);
            if (target != activeIndex) {
                activeIndex = target;
                syncCellWindow(target);
                applyActiveToCells(target, true);
                if (layoutHeight > 0.0) {
                    suppressActiveNotification = true;
                    scroll->setContentOffset({0.0, static_cast<double>(target) * layoutHeight}, false);
                    suppressActiveNotification = false;
                }
                owner->setNeedsLayout();
            } else {
                auto &cell = cells[static_cast<size_t>(activeIndex)];
                if (cell) {
                    cell->setPaused(state.paused);
                    cell->applyProgress(state.positionMs, state.durationMs);
                }
            }
        }

        if (privacyChanged) {
            for (auto &cell : cells) {
                if (cell) cell->setPrivacy(state.privacy);
            }
        }
        if (chromeChanged) {
            updateChrome();
        }
        if (placeholderChanged) {
            updatePlaceholderMode();
        }
        if (itemsChanged) {
            updateRecognized();
        }
        if (state.toastId != lastToastId) {
            showToast(state.toast, state.toastId);
        }
        // 第四十四轮：进度/播放态/隐私等仅更新内容时不再无条件 setNeedsLayout，避免每拍进度
        // 触发根布局与快闪页全量重排；只有占位/加载胶囊等几何相关状态变化才请求布局。
        if (loadingChanged || loadingMoreChanged || errorPresenceChanged) {
            owner->setNeedsLayout();
        }
    }

    void setThumbnail(int itemId, const uint8_t *bytes, size_t size) {
        if (!built || !bytes || size == 0) {
            return;
        }
        auto image = uiui::Image::fromData(std::span<const uint8_t>(bytes, size), 1.0);
        if (!image) {
            return;
        }
        thumbs[itemId] = image;
        for (auto &cell : cells) {
            if (cell && cell->item().id == itemId) {
                cell->setThumbImage(image);
            }
        }
    }

    void presentFrame(int itemId, int width, int height, const uint8_t *rgba, size_t size) {
        // 第二十五轮续：即使首帧早于页面 build/cell 创建到达也先写入 frames 缓存，
        // rebuildCells 时由 cell->setup() 直接取用，实现「打开快闪即有画面」。
        if (!rgba || width <= 0 || height <= 0) {
            return;
        }
        auto source = frameSourceFor(itemId);
        source->update(width, height, rgba, size);
        if (!source->hasFrame()) {
            return;
        }
        for (auto &cell : cells) {
            if (cell && cell->item().id == itemId) {
                cell->onFrameAvailable();
            }
        }
    }

    void setSearchInput(const std::string &text) {
        if (overlay) {
            overlay->setSearchInputText(text);
        }
    }

    void setProgressFromNative(long long positionMs, long long durationMs, bool paused) {
        if (!built) {
            return;
        }
        state.positionMs = positionMs;
        state.durationMs = durationMs;
        state.paused = paused;
        if (cells.empty()) {
            return;
        }
        const int target = std::clamp(activeIndex, 0, static_cast<int>(cells.size()) - 1);
        auto &cell = cells[static_cast<size_t>(target)];
        if (cell) {
            cell->setPaused(paused);
            cell->applyProgress(positionMs, durationMs);
        }
    }

    void setVideoSize(int itemId, int width, int height) {
        if (!built || width <= 0 || height <= 0) {
            return;
        }
        videoSizes[itemId] = {width, height};
        for (auto &cell : cells) {
            if (cell && cell->item().id == itemId) {
                cell->setVideoNaturalSize(width, height);
            }
        }
        owner->setNeedsLayout();
    }

    void layoutPlaceholder() {
        if (placeholderMode == PlaceholderMode::Hidden || layoutWidth <= 0.0 || layoutHeight <= 0.0) {
            return;
        }
        placeholder->setFrame({0, 0, layoutWidth, layoutHeight});
        const double contentWidth = std::max(0.0, layoutWidth - 2.0 * kSpaceMargin);
        const double labelMaxWidth = std::min(contentWidth, 320.0);
        const auto labelSize = placeholderLabel->sizeThatFits({labelMaxWidth, 400.0});
        const double spacing = kSpaceMD;
        double total = 0.0;
        if (placeholderMode == PlaceholderMode::Loading) {
            total += 8.0 + spacing;
        } else if (placeholderMode == PlaceholderMode::Error) {
            total += 40.0 + spacing;
        }
        total += labelSize.height;
        if (placeholderMode == PlaceholderMode::Error) {
            total += spacing + capsuleHeight();
        }
        // 无 item 时占位整体上移：中央让给玻璃播放钮，底部让给播放圆钮 + 进度面板（0.4.3）。
        double y = std::max(insets.top + 72.0, (layoutHeight - total) * 0.5 - kIdlePlaceholderLift);
        if (placeholderMode == PlaceholderMode::Loading) {
            const double barWidth = std::min(160.0, contentWidth);
            placeholderBar->setFrame({(layoutWidth - barWidth) * 0.5, y, barWidth, 8.0});
            y += 8.0 + spacing;
        } else if (placeholderMode == PlaceholderMode::Error) {
            placeholderIcon->setFrame({(layoutWidth - 40.0) * 0.5, y, 40.0, 40.0});
            y += 40.0 + spacing;
        }
        placeholderLabel->setFrame({(layoutWidth - labelMaxWidth) * 0.5, y, labelMaxWidth, labelSize.height});
        y += labelSize.height;
        if (placeholderMode == PlaceholderMode::Error) {
            y += spacing;
            const double width = retryButton.preferredWidth();
            retryButton.setFrameAt((layoutWidth - width) * 0.5, y, width);
        }
    }

    void layoutRecognized() {
        // 旧识图卡已由 FlashRecognitionOverlay 取代，不再参与布局。
        return;
        if (layoutWidth <= 0.0 || layoutHeight <= 0.0) {
            return;
        }
        const double panelWidth = std::min(300.0, layoutWidth - 2.0 * kSpaceMargin);
        const double innerWidth = panelWidth - 2.0 * kSpaceMD;
        const double titleHeight = 20.0;
        double bodyHeight = 0.0;
        if (!state.recognizedText.empty()) {
            const auto bodySize = recognizedBodyLabel->sizeThatFits({innerWidth, 200.0});
            bodyHeight = bodySize.height;
        }
        const double totalHeight =
            kSpaceMD + titleHeight + (bodyHeight > 0.0 ? kSpaceXS + bodyHeight : 0.0) + kSpaceMD;
        const double x = (layoutWidth - panelWidth) * 0.5;
        const double y = (layoutHeight - totalHeight) * 0.5;
        recognizedPanel->setFrame({x, y, panelWidth, totalHeight});
        recognizedTitleLabel->setFrame({kSpaceMD, kSpaceMD, innerWidth - 34.0, titleHeight});
        recognizedCloseTouch->setFrame({panelWidth - kSpaceMD - 28.0, kSpaceMD - 4.0, 28.0, 28.0});
        recognizedCloseIcon->setFrame({3.0, 3.0, 22.0, 22.0});
        if (bodyHeight > 0.0) {
            recognizedBodyLabel->setFrame({
                kSpaceMD, kSpaceMD + titleHeight + kSpaceXS, innerWidth, bodyHeight
            });
        }
    }

    void layoutToast() {
        if (!toastView || toastView->isHidden() || layoutWidth <= 0.0) {
            return;
        }
        const double maxWidth = std::max(60.0, layoutWidth - 80.0);
        const auto labelSize = toastLabel->sizeThatFits({maxWidth - 32.0, kToastHeight});
        const double width = labelSize.width + 32.0;
        const bool landscapeDevice = layoutWidth > layoutHeight;
        const double bottomInset = landscapeDevice ? insets.bottom : insets.bottom + kTabBarFootprint;
        const double x = (layoutWidth - width) * 0.5;
        const double y = layoutHeight - bottomInset - 56.0 - kToastHeight;
        toastView->setFrame({x, y, width, kToastHeight});
        toastLabel->setFrame({16.0, (kToastHeight - labelSize.height) * 0.5, labelSize.width, labelSize.height});
    }

    void layoutRotateButton() {
        const bool landscapeDevice = layoutWidth > layoutHeight;
        const bool landscapeVideo = activeVideoAspect() > 1.02;
        if (landscapeVideo && !landscapeDevice && !cells.empty()) {
            rotateToLandscape = true;
            rotateButton.setTitle("横屏");
            rotateButton.setIcon(IconName::Landscape);
            rotateButton.view->setHidden(false);
            const int idx = std::clamp(activeIndex, 0, static_cast<int>(cells.size()) - 1);
            const auto activeCell = cells[static_cast<size_t>(idx)];
            const double centerY = activeCell ? activeCell->landscapePromptCenterY() : layoutHeight * 0.5;
            const double width = rotateButton.preferredWidth();
            rotateButton.setFrameAt((layoutWidth - width) * 0.5, centerY - capsuleHeight() * 0.5, width);
        } else if (landscapeVideo && landscapeDevice) {
            rotateToLandscape = false;
            rotateButton.setTitle("竖屏");
            rotateButton.setIcon(IconName::Portrait);
            rotateButton.view->setHidden(false);
            const double width = rotateButton.preferredWidth();
            rotateButton.setFrameAt(kSpaceMargin, insets.top + kSpaceXS, width);
        } else {
            rotateButton.view->setHidden(true);
        }
    }

    void layout() {
        if (!built) {
            return;
        }
        const ipr::Size size = owner->bounds().size;
        const double width = size.width;
        const double height = size.height;
        if (!(width > 0.0) || !(height > 0.0)) {
            return;
        }
        const double previousWidth = layoutWidth;
        const double previousHeight = layoutHeight;
        const bool sizeChanged = previousWidth > 0.5 && previousHeight > 0.5 &&
                                 (std::abs(previousWidth - width) > 0.5 || std::abs(previousHeight - height) > 0.5);
        layoutWidth = width;
        layoutHeight = height;
        mom::layout::setActive(mom::layout::metricsForCurrent(width, height));
        // 胶囊高度在控件内部缓存用于 preferredWidth；每次布局按当前分档同步，防止 Pad/折叠屏沿用手机高度。
        refreshButton.height = capsuleHeight();
        retryButton.height = capsuleHeight();
        rotateButton.height = capsuleHeight();

        scroll->setFrame({0, 0, width, height});
        chrome->setFrame({0, 0, width, height});
        if (overlay) {
            overlay->setFrame({0, 0, width, height});
            overlay->setInsets(insets.top, insets.bottom);
        }
        layoutIdleStage(width, height);

        const bool landscapeDevice = width > height;
        const double pageHeight = std::max(1.0, height);
        const size_t count = cells.size();
        scroll->setContentSize({width, count == 0 ? height : pageHeight * static_cast<double>(count)});
        const double cellBottomInset = landscapeDevice ? 0.0 : (insets.bottom + kTabBarFootprint);
        for (size_t i = 0; i < count; ++i) {
            if (!isCellAttached(i)) {
                continue;
            }
            cells[i]->setFrame({0.0, static_cast<double>(i) * pageHeight, width, pageHeight});
            cells[i]->layoutCell(width, pageHeight, insets.top, cellBottomInset);
        }
        if (sizeChanged && !cells.empty()) {
            // 横竖屏切换后定位回当前条，等价 Swift FlashSection GeometryChange 的 scrollTo(active)。
            suppressActiveNotification = true;
            scroll->setContentOffset({0.0, static_cast<double>(activeIndex) * pageHeight}, false);
            suppressActiveNotification = false;
        }

        const double safeTop = insets.top;
        const double railTop = safeTop + kSpaceXS + (landscapeDevice ? 48.0 : 0.0);

        // 左上刷新（横屏隐藏，与 MOM 一致）。
        refreshButton.view->setHidden(landscapeDevice);
        if (!landscapeDevice) {
            refreshButton.setFrameAt(kSpaceMD, safeTop + kSpaceXS, refreshButton.preferredWidth());
        }

        // 右上动作栏。
        const double railX = width - kSpaceMD - actionSide();
        double railY = railTop;
        for (const auto &button : {&muteButton, &favoriteButton, &downloadButton, &recognizeButton}) {
            button->setFrame({railX, railY, actionSide(), actionSide()});
            railY += actionSide() + kActionRailSpacing;
        }

        // 顶部加载胶囊。
        if (loadingPill && !loadingPill->isHidden()) {
            const auto labelSize = loadingPillLabel->sizeThatFits({240.0, 36.0});
            const double pillWidth = labelSize.width + 32.0;
            const double pillHeight = 36.0;
            loadingPill->setFrame({(width - pillWidth) * 0.5, safeTop + kSpaceSM, pillWidth, pillHeight});
            loadingPillLabel->setFrame({16.0, (pillHeight - labelSize.height) * 0.5, labelSize.width, labelSize.height});
        }

        layoutPlaceholder();
        layoutRecognized();
        layoutToast();
        layoutRotateButton();
    }
};

// ---------------------------------------------------------------------------------------------
// FlashPageView
// ---------------------------------------------------------------------------------------------

FlashPageView::FlashPageView(EventCallback onEvent) : impl_(std::make_unique<Impl>()) {
    // 只保存回调；子视图构建推迟到 prepare()（见头文件：构造期调用 addSubview 会触发
    // shared_from_this() → std::bad_weak_ptr，0.4.0 启动即闪退的根因）。
    impl_->owner = this;
    impl_->emit = std::move(onEvent);
}

void FlashPageView::prepare() {
    impl_->build();
    impl_->updateChrome();
    impl_->updatePlaceholderMode();
}

FlashPageView::~FlashPageView() = default;

void FlashPageView::setInsets(uiui::EdgeInsets insets) {
    if (impl_->insets.top == insets.top && impl_->insets.bottom == insets.bottom &&
        impl_->insets.left == insets.left && impl_->insets.right == insets.right) {
        return;
    }
    impl_->insets = insets;
    setNeedsLayout();
}

void FlashPageView::applyState(const std::string &payload) {
    impl_->applyState(payload);
}

void FlashPageView::setProgress(long long positionMs, long long durationMs, bool paused) {
    if (impl_) {
        impl_->setProgressFromNative(positionMs, durationMs, paused);
    }
}

void FlashPageView::setSearchInput(const std::string &text) {
    if (impl_) {
        impl_->setSearchInput(text);
    }
}

bool FlashPageView::handleBack() {
    if (!impl_->built || !impl_->overlay) {
        return false;
    }
    return impl_->overlay->handleBack();
}

void FlashPageView::setThumbnail(int itemId, const uint8_t *bytes, size_t size) {
    impl_->setThumbnail(itemId, bytes, size);
}

void FlashPageView::presentFlashImage(const std::string &key, const uint8_t *bytes, size_t size) {
    if (!impl_->built || !impl_->overlay) {
        return;
    }
    if (!bytes || size == 0) {
        impl_->overlay->setImage(key, {});
        return;
    }
    impl_->overlay->setImage(key, std::vector<uint8_t>(bytes, bytes + size));
}

void FlashPageView::presentFrame(int itemId, int width, int height, const uint8_t *rgbaBottomUp, size_t size) {
    impl_->presentFrame(itemId, width, height, rgbaBottomUp, size);
}

void FlashPageView::setVideoSize(int itemId, int width, int height) {
    impl_->setVideoSize(itemId, width, height);
}

void FlashPageView::setScrollObserver(std::function<void(uiui::ScrollView &)> observer) {
    impl_->scrollObserver = std::move(observer);
}

std::shared_ptr<uiui::ScrollView> FlashPageView::scrollView() const {
    return impl_->scroll;
}

int FlashPageView::activeIndex() const {
    return impl_->activeIndex;
}

size_t FlashPageView::itemCount() const {
    return impl_->builtItems.size();
}

void FlashPageView::layoutSubviews() {
    uiui::View::layoutSubviews();
    impl_->layout();
}