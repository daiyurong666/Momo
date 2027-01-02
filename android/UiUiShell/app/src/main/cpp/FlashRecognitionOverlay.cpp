// FlashRecognitionOverlay.cpp — 快闪 0.12.1 识图半屏 Sheet、识图搜索全屏页与结果详情预览（纯 UiUi 视图）。

#include "FlashRecognitionOverlay.h"

#include "FlashIcons.h"

#include "MOMDesignTokens.h"
#include "SpringSheetDrag.h"
#include "momui/PageTransition.h"
#include "momui/PressFeedbackTapGestureRecognizer.h"
#include "momui/SearchBarView.h"
#include "momui/SheetPresentationKit.h"
#include "UiUi/Colors/Color.h"
#include "UiUi/Events/EventDispatcher.h"
#include "UiUi/Events/Timer/Timer.h"
#include "UiUi/Feedback/ImpactFeedbackGenerator/ImpactFeedbackGenerator.h"
#include "UiUi/Feedback/SelectionFeedbackGenerator/SelectionFeedbackGenerator.h"
#include "UiUi/Gestures/PanGestureRecognizer/PanGestureRecognizer.h"
#include "UiUi/Gestures/TapGestureRecognizer/TapGestureRecognizer.h"
#include "UiUi/Images/Image.h"
#include "UiUi/Text/Font/Font.h"
#include "UiUi/Views/ActivityIndicatorView/ActivityIndicatorView.h"
#include "UiUi/Views/ImageView/ImageView.h"
#include "UiUi/Views/Label/Label.h"
#include "UiUi/Views/ProgressView/ProgressView.h"
#include "UiUi/Views/ScrollView/ScrollView.h"
#include "UiUi/Views/View/View.h"
#include "UiUi/Views/VisualEffectView/VisualEffectView.h"
#include "UiUi/VisualEffects/BlurEffect.h"
#include "UiUi/VisualEffects/GlassEffect.h"

#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <functional>
#include <iterator>
#include <map>
#include <memory>
#include <set>
#include <span>
#include <string>
#include <utility>
#include <vector>

namespace momflash {

namespace {

using flashui::IconName;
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

constexpr double kSheetRadius = 28.0;
constexpr double kCardRadius = 14.0;
constexpr double kSideMargin = 16.0;

std::string trim(const std::string &value) {
    size_t begin = 0;
    while (begin < value.size() && (value[begin] == ' ' || value[begin] == '\r' || value[begin] == '\t')) {
        ++begin;
    }
    size_t end = value.size();
    while (end > begin && (value[end - 1] == ' ' || value[end - 1] == '\r' || value[end - 1] == '\t')) {
        --end;
    }
    return value.substr(begin, end - begin);
}

std::vector<std::string> splitBy(const std::string &value, const std::string &delimiter) {
    std::vector<std::string> result;
    if (delimiter.empty()) {
        result.push_back(value);
        return result;
    }
    size_t start = 0;
    while (true) {
        const size_t pos = value.find(delimiter, start);
        if (pos == std::string::npos) {
            result.push_back(value.substr(start));
            break;
        }
        result.push_back(value.substr(start, pos - start));
        start = pos + delimiter.size();
    }
    return result;
}

std::string fieldAt(const std::vector<std::string> &fields, size_t index) {
    return index < fields.size() ? fields[index] : std::string();
}

std::string formatSeconds(double seconds) {
    if (seconds < 0.0) {
        return "";
    }
    const int total = static_cast<int>(std::floor(seconds));
    char buffer[32];
    std::snprintf(buffer, sizeof(buffer), "%02d:%02d", total / 60, total % 60);
    return buffer;
}

std::string firstActors(const std::string &joined, int limit) {
    if (joined.empty()) {
        return "";
    }
    const auto parts = splitBy(joined, "\xE3\x80\x81"); // UTF-8 全角顿号「、」
    std::string result;
    for (int i = 0; i < static_cast<int>(parts.size()) && i < limit; ++i) {
        if (parts[i].empty()) {
            continue;
        }
        if (!result.empty()) {
            result += " · ";
        }
        result += parts[i];
    }
    return result;
}

double measuredHeight(const std::shared_ptr<Label> &label, double width) {
    const ipr::Size size = label->sizeThatFits({std::max(10.0, width), 10000.0});
    return std::ceil(size.height);
}

std::shared_ptr<Label> makeLabel(
    const std::string &text,
    double fontSize,
    FontWeight weight,
    Color color,
    size_t lines = 1
) {
    auto label = std::make_shared<Label>();
    label->setText(text);
    label->setFont(mom::design::iosSystemFont(fontSize, weight));
    label->setTextColor(color);
    label->setNumberOfLines(lines);
    label->setAdjustsFontForContentSizeCategory(true);
    if (lines == 1) {
        label->setAdjustsFontSizeToFitWidth(true);
        label->setMinimumScaleFactor(0.80);
    }
    if (lines != 1) {
        label->setLineBreakMode(uiui::LineBreakMode::WordWrapping);
    }
    label->setUserInteractionEnabled(false);
    return label;
}

std::shared_ptr<View> makeFillBox(Color color, double radius, bool clip = true) {
    auto view = std::make_shared<View>();
    view->setBackgroundColor(color);
    if (radius > 0.0) {
        view->layer()->setCornerRadius(radius);
    }
    view->setClipsToBounds(clip);
    return view;
}

std::shared_ptr<VisualEffectView> makeGlassSurface(double radius, bool interactive) {
    auto effect = uiui::GlassEffect::effectWithStyle(uiui::GlassEffectStyle::Regular);
    effect->setInteractive(interactive);
    auto view = std::make_shared<VisualEffectView>(effect);
    view->setContinuousCornerRadius(radius);
    return view;
}

class TapTarget {
    public:
    std::function<void()> onTap;
    void fire() {
        if (onTap) {
            onTap();
        }
    }
};

// UiUi 手势 target 是 weak_ptr；手势对象自身强持 target，保证视图存活期间回调不会被回收。
class RetainingTapGestureRecognizer final : public momui::PressFeedbackTapGestureRecognizer {
    public:
    RetainingTapGestureRecognizer() : momui::PressFeedbackTapGestureRecognizer() {}
    void holdTarget(const std::shared_ptr<TapTarget> &target) { target_ = target; }

    private:
    std::shared_ptr<TapTarget> target_;
};

void attachTap(const std::shared_ptr<View> &view, std::function<void()> onTap) {
    auto target = std::make_shared<TapTarget>();
    target->onTap = std::move(onTap);
    auto tap = std::make_shared<RetainingTapGestureRecognizer>();
    tap->holdTarget(target);
    tap->addTarget(target, &TapTarget::fire);
    view->addGestureRecognizer(tap);
}

bool isPlaceholderCoverUrl(const std::string &raw) {
    std::string lower = raw;
    std::transform(lower.begin(), lower.end(), lower.begin(), [](unsigned char ch) {
        return static_cast<char>(std::tolower(ch));
    });
    return lower.find("nowprinting") != std::string::npos ||
           lower.find("noimage") != std::string::npos ||
           lower.find("placeholder") != std::string::npos;
}

std::shared_ptr<ActivityIndicatorView> makeSpinner(double side, Color color = Color::secondaryLabel()) {
    auto spinner = std::make_shared<ActivityIndicatorView>(ActivityIndicatorViewStyle::Medium);
    spinner->setColor(color);
    spinner->setUserInteractionEnabled(false);
    spinner->setFrame({0.0, 0.0, side, side});
    spinner->startAnimating();
    return spinner;
}

struct GlassPill {
    std::shared_ptr<VisualEffectView> view;
    std::shared_ptr<Label> label;

    void build(const std::string &title, double height, double horizontalPadding, std::function<void()> onTap) {
        view = makeGlassSurface(height * 0.5, true);
        label = makeLabel(title, 14.0, FontWeight::Medium, Color::label());
        view->contentView()->addSubview(label);
        labelHeight_ = height;
        padding_ = horizontalPadding;
        attachTap(view, std::move(onTap));
    }

    double preferredWidth() const {
        const auto size = label->sizeThatFits({240.0, 30.0});
        return std::ceil(size.width) + padding_ * 2.0;
    }

    void setFrame(ipr::Rect frame) {
        view->setFrame(frame);
        const auto size = label->sizeThatFits({std::max(20.0, frame.size.width - padding_ * 2.0), frame.size.height});
        label->setFrame({
            (frame.size.width - size.width) * 0.5,
            (frame.size.height - size.height) * 0.5,
            size.width,
            size.height,
        });
    }

    void setEnabled(bool enabled) {
        // 禁用只关闭交互，不压暗控件文字：保持默认前景色，深浅模式下都清晰可读。
        view->setUserInteractionEnabled(enabled);
        view->setAlpha(1.0);
        label->setTextColor(Color::label());
    }

    private:
    double labelHeight_ = 32.0;
    double padding_ = 16.0;
};

class ScrollCaptureDelegate final : public uiui::ScrollViewDelegate {
    public:
    explicit ScrollCaptureDelegate(std::function<void(double)> onScroll) : onScroll_(std::move(onScroll)) {}

    void scrollViewDidScroll(ScrollView &scroll) override {
        if (onScroll_) {
            onScroll_(scroll.contentOffset().y);
        }
    }

    private:
    std::function<void(double)> onScroll_;
};

constexpr uint64_t kFnvOffset = 14695981039346656037ULL;
constexpr uint64_t kFnvPrime = 1099511628211ULL;

void hashAppend(uint64_t &hash, const std::string &text) {
    for (unsigned char ch : text) {
        hash ^= static_cast<uint64_t>(ch);
        hash *= kFnvPrime;
    }
}

void hashAppendField(uint64_t &hash, const std::string &key, const std::string &value) {
    hashAppend(hash, key);
    hash ^= static_cast<uint64_t>('=');
    hash *= kFnvPrime;
    hashAppend(hash, value);
    hash ^= static_cast<uint64_t>('\n');
    hash *= kFnvPrime;
}

} // namespace

// ---------------------------------------------------------------------------------------------
// Impl
// ---------------------------------------------------------------------------------------------

class FlashRecognitionOverlay::Impl {
    public:
    explicit Impl(FlashRecognitionOverlay *self) : self_(self) {}

    /** 系统返回键：先关详情，再关全屏搜索，最后关识图 Sheet；返回 true 表示已消费。 */
    bool handleBack() {
        if (!state_.sheetVisible && !state_.searchVisible) {
            return false;
        }
        if (state_.searchVisible) {
            if (detailOpen_) {
                defer([this]() {
                    detailOpen_ = false;
                    detailIndex_ = -1;
                    activeDetailScroll_.reset();
                    if (emit_) emit_("detailClose");
                    scheduleRebuild();
                });
            } else {
                defer([this]() {
                    if (emit_) emit_("searchClose");
                });
            }
        } else {
            defer([this]() {
                if (emit_) emit_("recognizeClose");
            });
        }
        return true;
    }

    struct Candidate {
        std::string code;
        std::string similarity;
        std::string framesCount;
        std::string timestamp;
        std::string thumbUrl;
    };

    struct State {
        bool privacy = false;
        bool sheetVisible = false;
        bool recognitionLoading = false;
        std::string recognitionError;
        double localSeconds = -1.0;
        int selectedIndex = 0;
        std::string code;
        std::string similarity;
        std::vector<Candidate> candidates;

        bool searchVisible = false;
        std::string searchInput;
        std::string searchKeyword;
        bool javLoading = false;
        bool javLoadingMore = false;
        std::string javError;
        bool javHasMore = false;
        bool ltxLoading = false;
        std::string ltxError;
        std::vector<std::vector<std::string>> javRows;
        std::vector<std::vector<std::string>> ltxRows;
        std::string copiedDetail;
    };

    struct ImageSlot {
        std::shared_ptr<ImageView> imageView;
        std::shared_ptr<View> placeholder;
        std::shared_ptr<View> privacy;
        std::shared_ptr<ActivityIndicatorView> spinner;
        std::shared_ptr<View> failedContent;
    };

    explicit Impl(const Impl &) = delete;
    Impl &operator=(const Impl &) = delete;

    FlashRecognitionOverlay *self_;
    EventCallback emit_;

    double topInset_ = 0.0;
    double bottomInset_ = 0.0;
    double builtWidth_ = 0.0;
    double builtHeight_ = 0.0;
    bool built_ = false;
    bool dirty_ = false;
    bool rebuildScheduled_ = false;

    std::string prevSearchKeyword_ = "\x01";
    bool prevSearchVisible_ = false;

    State state_;
    std::weak_ptr<momui::SearchBarView> searchBarView_;
    std::shared_ptr<momui::SpringSheetDrag> sheetDrag_;
    std::shared_ptr<View> sheetDim_;
    bool sheetPresented_ = false;
    bool searchPresented_ = false;
    bool detailPresented_ = false;
    uint64_t signature_ = 0;
    uint64_t candidateSignature_ = 0;
    bool hasSignature_ = false;

    std::map<std::string, std::shared_ptr<const uiui::Image>> images_;
    std::map<std::string, std::vector<ImageSlot>> imageSlots_;
    std::set<std::string> coverRequested_;
    std::set<std::string> failedKeys_;
    std::shared_ptr<uiui::SelectionFeedbackGenerator> hapticSelection_;
    std::shared_ptr<uiui::ImpactFeedbackGenerator> hapticLight_;
    bool sheetExpanded_ = false;

    double lastSheetScrollY_ = 0.0;
    double lastSearchScrollY_ = 0.0;
    std::shared_ptr<ScrollCaptureDelegate> searchScrollDelegate_;
    std::shared_ptr<ScrollView> activeSearchScroll_;
    std::shared_ptr<ScrollView> activeDetailScroll_;
    double lastDetailScrollY_ = 0.0;

    bool detailOpen_ = false;
    std::string detailGroup_;
    int detailIndex_ = -1;

    void prepareFeedback() {
        auto owner = std::static_pointer_cast<View>(self_->shared_from_this());
        hapticLight_ = uiui::ImpactFeedbackGenerator::create(uiui::ImpactFeedbackStyle::Light, owner);
        hapticSelection_ = uiui::SelectionFeedbackGenerator::create(owner);
    }

    void defer(std::function<void()> action) {
        if (!action) {
            return;
        }
        auto dispatcher = uiui::EventDispatcher::eventDispatcherForView(*self_);
        if (!dispatcher) {
            action();
            return;
        }
        // 覆盖层随 Activity 销毁时，挂起的重建/详情定时器可能先于事件分发器清理；持弱引用避免 UAF。
        const std::weak_ptr<uiui::View> weakOwner = self_->weak_from_this();
        auto timer = uiui::Timer::create(0.001, false, [weakOwner, action](uiui::Timer &) {
            if (weakOwner.expired()) {
                return;
            }
            action();
        });
        dispatcher->addTimer(timer);
    }

    void scheduleRebuild() {
        dirty_ = true;
        if (rebuildScheduled_) {
            return;
        }
        rebuildScheduled_ = true;
        defer([this]() {
            rebuildScheduled_ = false;
            rebuildNow();
        });
    }

    void parseState(const std::string &payload) {
        State next;
        uint64_t hash = kFnvOffset;
        uint64_t candidateHash = kFnvOffset;
        std::vector<std::string> candidateLines;
        std::vector<std::string> javLines;
        std::vector<std::string> ltxLines;
        size_t cursor = 0;
        while (cursor <= payload.size()) {
            const size_t newline = payload.find('\n', cursor);
            const std::string line = payload.substr(
                cursor, newline == std::string::npos ? std::string::npos : newline - cursor
            );
            const size_t eq = line.find('=');
            if (eq != std::string::npos) {
                const std::string key = line.substr(0, eq);
                const std::string value = line.substr(eq + 1);
                bool relevant = true;
                if (key == "privacy") {
                    next.privacy = value == "1";
                } else if (key == "recognitionSheet") {
                    next.sheetVisible = value == "1";
                } else if (key == "recognitionLoading") {
                    next.recognitionLoading = value == "1";
                } else if (key == "recognitionError") {
                    next.recognitionError = value;
                } else if (key == "recognitionLocalSeconds") {
                    next.localSeconds = std::atof(value.c_str());
                } else if (key == "recognitionSelected") {
                    next.selectedIndex = std::max(0, std::atoi(value.c_str()));
                } else if (key == "recognizedCode") {
                    next.code = value;
                } else if (key == "recognizedSimilarity") {
                    next.similarity = value;
                } else if (key == "recognizeCandidate") {
                    candidateLines.push_back(value);
                    hashAppendField(candidateHash, key, value);
                } else if (key == "searchVisible") {
                    next.searchVisible = value == "1";
                } else if (key == "searchInput") {
                    // searchInput 不进结构签名：仅输入框文字变化时走原地更新，不重建整页搜索列表。
                    next.searchInput = value;
                    relevant = false;
                } else if (key == "searchKeyword") {
                    next.searchKeyword = value;
                } else if (key == "searchJavLoading") {
                    next.javLoading = value == "1";
                } else if (key == "searchJavLoadingMore") {
                    next.javLoadingMore = value == "1";
                } else if (key == "searchJavError") {
                    next.javError = value;
                } else if (key == "searchJavHasMore") {
                    next.javHasMore = value == "1";
                } else if (key == "searchLtxLoading") {
                    next.ltxLoading = value == "1";
                } else if (key == "searchLtxError") {
                    next.ltxError = value;
                } else if (key == "searchJavRow") {
                    javLines.push_back(value);
                } else if (key == "searchLtxRow") {
                    ltxLines.push_back(value);
                } else if (key == "detailCopied") {
                    next.copiedDetail = value;
                } else {
                    relevant = false;
                }
                if (relevant) {
                    hashAppendField(hash, key, value);
                }
            }
            if (newline == std::string::npos) {
                break;
            }
            cursor = newline + 1;
        }
        for (const auto &line : candidateLines) {
            const auto fields = splitBy(line, "\t");
            next.candidates.push_back({
                fieldAt(fields, 0),
                fieldAt(fields, 1),
                fieldAt(fields, 2),
                fieldAt(fields, 3),
                fieldAt(fields, 4),
            });
        }
        for (const auto &line : javLines) {
            auto fields = splitBy(line, "\t");
            while (fields.size() < 9) {
                fields.emplace_back();
            }
            next.javRows.push_back(std::move(fields));
        }
        for (const auto &line : ltxLines) {
            auto fields = splitBy(line, "\t");
            while (fields.size() < 9) {
                fields.emplace_back();
            }
            next.ltxRows.push_back(std::move(fields));
        }
        if (hasSignature_ && hash == signature_) {
            if (next.searchInput != state_.searchInput) {
                state_.searchInput = std::move(next.searchInput);
                updateSearchInputOnly();
            }
            return;
        }
        if (!hasSignature_ || candidateHash != candidateSignature_) {
            clearAvscanImages();
            candidateSignature_ = candidateHash;
        }
        const bool sheetClosed = !next.sheetVisible && state_.sheetVisible;
        if (sheetClosed) {
            clearAvscanImages();
            lastSheetScrollY_ = 0.0;
        }
        if (next.sheetVisible && !state_.sheetVisible) {
            lastSheetScrollY_ = 0.0;
        }
        const bool searchClosed = !next.searchVisible && (state_.searchVisible || prevSearchVisible_);
        const bool keywordChanged = next.searchKeyword != prevSearchKeyword_;
        if (searchClosed || (next.searchVisible && keywordChanged)) {
            clearSearchImages();
            coverRequested_.clear();
            lastSearchScrollY_ = 0.0;
            lastDetailScrollY_ = 0.0;
            detailOpen_ = false;
            detailIndex_ = -1;
            activeDetailScroll_.reset();
        }
        if (!next.searchVisible) {
            detailOpen_ = false;
            detailPresented_ = false;
            searchPresented_ = false;
            activeDetailScroll_.reset();
        }
        prevSearchVisible_ = next.searchVisible;
        if (next.searchVisible) {
            prevSearchKeyword_ = next.searchKeyword;
        }
        const bool wasSheetVisible = state_.sheetVisible;
        const bool wasRecognitionLoading = state_.recognitionLoading;
        const bool openingSheet = next.sheetVisible && !wasSheetVisible;
        const bool closingSheet = !next.sheetVisible;
        state_ = std::move(next);
        if (openingSheet || closingSheet) {
            sheetExpanded_ = false;
            if (closingSheet) {
                sheetPresented_ = false;
                sheetDrag_.reset();
                sheetDim_.reset();
            }
        }
        if (wasSheetVisible && wasRecognitionLoading && state_.sheetVisible &&
            !state_.recognitionLoading && state_.recognitionError.empty() && !state_.candidates.empty() &&
            hapticLight_) {
            hapticLight_->impactOccurred();
        }
        signature_ = hash;
        hasSignature_ = true;
        const bool visible = state_.sheetVisible || state_.searchVisible;
        self_->setHidden(!visible);
        self_->setUserInteractionEnabled(visible);
        scheduleRebuild();
    }

    void clearAvscanImages() {
        const std::string prefix = "search:avscan:";
        for (auto it = images_.begin(); it != images_.end();) {
            it = it->first.rfind(prefix, 0) == 0 ? images_.erase(it) : std::next(it);
        }
        for (auto it = coverRequested_.begin(); it != coverRequested_.end();) {
            it = it->rfind(prefix, 0) == 0 ? coverRequested_.erase(it) : std::next(it);
        }
        for (auto it = failedKeys_.begin(); it != failedKeys_.end();) {
            it = it->rfind(prefix, 0) == 0 ? failedKeys_.erase(it) : std::next(it);
        }
    }

    void clearSearchImages() {
        const std::string prefix = "search:";
        for (auto it = images_.begin(); it != images_.end();) {
            it = it->first.rfind(prefix, 0) == 0 ? images_.erase(it) : std::next(it);
        }
        for (auto it = failedKeys_.begin(); it != failedKeys_.end();) {
            it = it->rfind(prefix, 0) == 0 ? failedKeys_.erase(it) : std::next(it);
        }
    }

    void clearAllImages() {
        images_.clear();
        imageSlots_.clear();
        coverRequested_.clear();
        failedKeys_.clear();
        activeSearchScroll_.reset();
        activeDetailScroll_.reset();
    }

    std::string detailCoverKey() const {
        return std::string("search:") + (detailGroup_ == "ltx" ? "ltx:" : "jav:") + std::to_string(detailIndex_);
    }

    void setImage(const std::string &key, const std::vector<uint8_t> &bytes) {
        if (bytes.empty()) {
            images_.erase(key);
            failedKeys_.insert(key);
            coverRequested_.erase(key);
            updateImageSlots(key);
            if (key.rfind("recognition:", 0) == 0 ||
                (state_.searchVisible && detailOpen_ && key == detailCoverKey())) {
                scheduleRebuild();
            }
            return;
        }
        auto image = uiui::Image::fromData(std::span<const uint8_t>(bytes.data(), bytes.size()), 1.0);
        if (!image) {
            return;
        }
        failedKeys_.erase(key);
        images_[key] = image;
        updateImageSlots(key);
        if ((key.rfind("recognition:", 0) == 0 && state_.sheetVisible && !state_.searchVisible) ||
            (state_.searchVisible && detailOpen_ && key == detailCoverKey())) {
            scheduleRebuild();
        }
    }

    void updateSearchInputOnly() {
        if (auto bar = searchBarView_.lock()) {
            bar->setText(state_.searchInput);
        }
    }

    void setSearchInputText(const std::string &text) {
        if (state_.searchInput == text) {
            return;
        }
        state_.searchInput = text;
        updateSearchInputOnly();
    }

    void updateImageSlots(const std::string &key) {
        const auto imageIt = images_.find(key);
        const auto slotsIt = imageSlots_.find(key);
        if (slotsIt == imageSlots_.end()) {
            return;
        }
        const bool hasImage = imageIt != images_.end();
        const bool failed = !hasImage && failedKeys_.find(key) != failedKeys_.end();
        for (const auto &slot : slotsIt->second) {
            if (!slot.imageView || !slot.placeholder) {
                continue;
            }
            if (!hasImage) {
                slot.imageView->setImage(nullptr);
                slot.imageView->setHidden(true);
                slot.placeholder->setHidden(false);
            } else {
                slot.imageView->setImage(imageIt->second);
                slot.imageView->setHidden(false);
                slot.placeholder->setHidden(true);
            }
            if (slot.spinner) {
                if (failed || hasImage) {
                    slot.spinner->stopAnimating();
                    slot.spinner->setHidden(true);
                } else {
                    slot.spinner->setHidden(false);
                    slot.spinner->startAnimating();
                }
            }
            if (slot.failedContent) {
                slot.failedContent->setHidden(!failed);
            }
            if (slot.privacy) {
                slot.privacy->setHidden(!hasImage);
            }
        }
    }

    void registerImageSlot(
        const std::string &key,
        const std::shared_ptr<ImageView> &imageView,
        const std::shared_ptr<View> &placeholder,
        const std::shared_ptr<View> &privacy = nullptr,
        const std::shared_ptr<ActivityIndicatorView> &spinner = nullptr,
        const std::shared_ptr<View> &failedContent = nullptr
    ) {
        const bool hasImage = images_.find(key) != images_.end();
        const bool failed = !hasImage && failedKeys_.find(key) != failedKeys_.end();
        if (hasImage) {
            imageView->setImage(images_[key]);
        }
        imageView->setHidden(!hasImage);
        placeholder->setHidden(hasImage);
        if (spinner) {
            if (failed || hasImage) {
                spinner->stopAnimating();
                spinner->setHidden(true);
            } else {
                spinner->setHidden(false);
                spinner->startAnimating();
            }
        }
        if (failedContent) {
            failedContent->setHidden(!failed);
        }
        if (privacy) {
            privacy->setHidden(!hasImage);
        }
        imageSlots_[key].push_back({imageView, placeholder, privacy, spinner, failedContent});
    }

    void requestCover(const std::string &group, int index, const std::string &key) {
        if (images_.find(key) != images_.end()) {
            return;
        }
        if (!coverRequested_.insert(key).second) {
            return;
        }
        defer([this, group, index]() { emit_("searchCover|" + group + "|" + std::to_string(index)); });
    }

    void rebuildIfNeeded() {
        const ipr::Size size = self_->bounds().size;
        if (!(size.width > 0.0) || !(size.height > 0.0)) {
            return;
        }
        if (!dirty_ && built_ && std::abs(size.width - builtWidth_) < 0.5 &&
            std::abs(size.height - builtHeight_) < 0.5) {
            return;
        }
        dirty_ = false;
        builtWidth_ = size.width;
        builtHeight_ = size.height;
        rebuildNow();
    }

    void rebuildNow() {
        const ipr::Size size = self_->bounds().size;
        if (!(size.width > 0.0) || !(size.height > 0.0)) {
            dirty_ = true;
            return;
        }
        if (dirty_) {
            dirty_ = false;
        }
        built_ = true;
        builtWidth_ = size.width;
        builtHeight_ = size.height;
        const bool visible = state_.sheetVisible || state_.searchVisible;
        if (!visible) {
            removeAllChildren();
            return;
        }
        if (state_.searchVisible) {
            if (detailOpen_) {
                const auto *rows = detailGroup_ == "ltx" ? &state_.ltxRows : &state_.javRows;
                if (detailIndex_ < 0 || detailIndex_ >= static_cast<int>(rows->size())) {
                    detailOpen_ = false;
                    detailIndex_ = -1;
                }
            }
            if (detailOpen_) {
                buildDetail(size.width, size.height);
            } else {
                buildSearch(size.width, size.height);
            }
        } else {
            buildSheet(size.width, size.height);
        }
    }

    void removeAllChildren() {
        imageSlots_.clear();
        searchBarView_.reset();
        activeSearchScroll_.reset();
        activeDetailScroll_.reset();
        const auto children = self_->subviews();
        for (const auto &child : children) {
            if (child) {
                child->removeFromSuperview();
            }
        }
    }

    std::shared_ptr<View> makePrivacyLayer(double width, double height, double maxLockSize, double blurRadius) {
        auto layer = std::make_shared<View>();
        layer->setBackgroundColor(Color());
        layer->setUserInteractionEnabled(false);
        layer->setFrame({0.0, 0.0, width, height});
        layer->setHidden(true);
        auto blur = std::make_shared<VisualEffectView>(uiui::BlurEffect::effectWithBlurRadius(blurRadius, 0.0));
        blur->setUserInteractionEnabled(false);
        blur->setFrame({0.0, 0.0, width, height});
        layer->addSubview(blur);
        const double side = std::max(26.0, std::min(maxLockSize, std::min(width, height) * 0.34));
        auto disc = makeGlassSurface(side * 0.5, false);
        disc->setUserInteractionEnabled(false);
        disc->setFrame({(width - side) * 0.5, (height - side) * 0.5, side, side});
        auto icon = std::make_shared<ImageView>(flashui::iconImage(IconName::LockFill));
        icon->setContentGravity(ipr::ContentGravity::ResizeAspect);
        icon->setTintColor(Color::white());
        icon->setUserInteractionEnabled(false);
        const double iconSide = std::max(10.0, side * 0.36);
        icon->setFrame({(side - iconSide) * 0.5, (side - iconSide) * 0.5, iconSide, iconSide});
        disc->contentView()->addSubview(icon);
        layer->addSubview(disc);
        return layer;
    }

    double imageAspect(const std::string &key, double fallback, double minAspect, double maxAspect) const {
        const auto it = images_.find(key);
        if (it != images_.end() && it->second) {
            const auto size = it->second->size();
            if (size.width > 0.0 && size.height > 0.0) {
                return std::clamp(size.width / size.height, minAspect, maxAspect);
            }
        }
        return fallback;
    }

    std::shared_ptr<View> makeCompareTile(
        const std::shared_ptr<View> &parent,
        ipr::Rect frame,
        const std::string &key,
        const std::string &captionText,
        IconName captionIcon,
        bool matchTile,
        bool matchLoading,
        bool hasMatch
    ) {
        auto tile = makeFillBox(Color::label().withAlphaComponent(0.06f), 10.0);
        tile->setFrame(frame);
        parent->addSubview(tile);

        auto imageView = std::make_shared<ImageView>();
        imageView->setContentGravity(ipr::ContentGravity::ResizeAspectFill);
        imageView->setFrame({0.0, 0.0, frame.size.width, frame.size.height});
        imageView->setClipsToBounds(true);
        tile->addSubview(imageView);

        auto placeholder = std::make_shared<View>();
        placeholder->setBackgroundColor(Color());
        placeholder->setUserInteractionEnabled(false);
        placeholder->setFrame({0.0, 0.0, frame.size.width, frame.size.height});

        std::shared_ptr<ActivityIndicatorView> tileSpinner;
        if (!matchTile) {
            const double side = 20.0;
            tileSpinner = makeSpinner(side);
            tileSpinner->setFrame({(frame.size.width - side) * 0.5, frame.size.height * 0.5 - 30.0, side, side});
            placeholder->addSubview(tileSpinner);
            auto label = makeLabel("截取当前播放帧", 11.0, FontWeight::Regular, Color::secondaryLabel());
            label->setTextAlignment(uiui::TextAlignment::Center);
            label->setFrame({4.0, frame.size.height * 0.5 - 4.0, frame.size.width - 8.0, 16.0});
            placeholder->addSubview(label);
        } else if (matchLoading) {
            const double side = 20.0;
            tileSpinner = makeSpinner(side);
            tileSpinner->setFrame({(frame.size.width - side) * 0.5, (frame.size.height - side) * 0.5, side, side});
            placeholder->addSubview(tileSpinner);
        } else {
            auto icon = std::make_shared<ImageView>(flashui::iconImage(IconName::Viewfinder));
            icon->setContentGravity(ipr::ContentGravity::ResizeAspect);
            icon->setTintColor(Color::secondaryLabel());
            icon->setUserInteractionEnabled(false);
            const double side = 22.0;
            icon->setFrame({(frame.size.width - side) * 0.5, (frame.size.height - side) * 0.5, side, side});
            placeholder->addSubview(icon);
        }
        tile->addSubview(placeholder);
        registerImageSlot(key, imageView, placeholder, nullptr, tileSpinner);

        auto captionIconView = std::make_shared<ImageView>(flashui::iconImage(captionIcon));
        captionIconView->setContentGravity(ipr::ContentGravity::ResizeAspect);
        const Color captionColor =
            (matchTile && hasMatch) ? Color::label() : Color::secondaryLabel();
        captionIconView->setTintColor(captionColor);
        captionIconView->setUserInteractionEnabled(false);
        captionIconView->setFrame({frame.origin.x, frame.origin.y + frame.size.height + 7.0, 12.0, 12.0});
        parent->addSubview(captionIconView);
        auto caption = makeLabel(captionText, 11.0, FontWeight::Semibold, captionColor);
        caption->setFrame({
            frame.origin.x + 16.0,
            frame.origin.y + frame.size.height + 6.0,
            std::max(10.0, frame.size.width - 16.0),
            15.0,
        });
        parent->addSubview(caption);
        return tile;
    }

    void dismissSheetAnimated() {
        if (sheetDrag_) {
            sheetDrag_->dismissAnimated(0.0);
            return;
        }
        if (emit_) emit_("recognizeClose");
    }

    void buildSheet(double width, double height) {
        sheetDim_ = std::make_shared<View>();
        sheetDim_->setBackgroundColor(Color(0.0f, 0.0f, 0.0f, 0.36f));
        sheetDim_->setFrame({0.0, 0.0, width, height});
        auto dim = sheetDim_;
        attachTap(dim, [this]() { dismissSheetAnimated(); });
        self_->addSubview(dim);

        const double available = std::max(260.0, height - topInset_ - 12.0);
        const double mediumHeight = std::min(available, std::max(340.0, height * 0.5));
        const auto mediumGeo = momui::adaptiveSheetGeometry(
            width, height, topInset_, bottomInset_, 0.0, 0.0, 520.0, mediumHeight);
        const auto expandedGeo = momui::adaptiveSheetGeometry(
            width, height, topInset_, bottomInset_, 0.0, 0.0, 520.0, available);
        const ipr::Rect mediumFrame = mediumGeo.frame;
        const ipr::Rect expandedFrame = expandedGeo.frame;
        const auto &activeGeo = sheetExpanded_ ? expandedGeo : mediumGeo;
        const ipr::Rect resting = activeGeo.frame;
        const double panelW = resting.size.width;
        const double panelH = resting.size.height;
        const bool animatePresentation = !sheetPresented_;
        if (sheetDim_) sheetDim_->setAlpha(animatePresentation ? 0.0f : 1.0f);

        auto panel = makeGlassSurface(kSheetRadius, false);
        panel->setCornerRadius(activeGeo.cornerRadius, true, activeGeo.cornerMask);
        panel->setClipsToBounds(true);
        const ipr::Rect initialFrame{resting.origin.x, height + 6.0, panelW, panelH};
        panel->setFrame(animatePresentation ? initialFrame : resting);
        self_->addSubview(panel);
        const auto content = panel->contentView();

        // 第七十轮：统一走 momui::SpringSheetDrag；medium/large detent 与下滑关闭全部由 UiUi SpringState 收敛。
        {
            momui::SpringSheetDrag::Options options;
            options.topHeight = 30.0;
            options.showGrabber = true;
            options.dismissDistance = 110.0;
            options.dismissVelocity = 560.0;
            options.maxUpward = 140.0;
            options.response = 0.36;
            options.dampingRatio = 0.86;
            options.onDismissProgress = [this](double progress) {
                if (sheetDim_) {
                    sheetDim_->setAlpha(static_cast<float>(std::max(0.0, 1.0 - std::clamp(progress, 0.0, 1.0))));
                }
            };
            sheetDrag_ = momui::SpringSheetDrag::attach(
                std::static_pointer_cast<View>(self_->shared_from_this()),
                panel,
                [resting]() { return resting; },
                [this]() {
                    if (emit_) {
                        emit_("recognizeClose");
                    }
                },
                [this, panelW, mediumFrame, expandedFrame](
                    momui::SpringSheetDrag &drag, double dy, double vy, bool cancelled
                ) {
                    if (cancelled) {
                        drag.settleToRest(0.0);
                        return;
                    }
                    if (dy < -56.0 || vy < -420.0) {
                        if (!sheetExpanded_) {
                            sheetExpanded_ = true;
                            lastSheetScrollY_ = 0.0;
                            drag.settleToFrame(expandedFrame, false, vy, [this]() {
                                scheduleRebuild();
                            });
                        } else {
                            drag.settleToRest(vy);
                        }
                    } else if (sheetExpanded_) {
                        if (dy > 64.0 || vy > 320.0) {
                            sheetExpanded_ = false;
                            lastSheetScrollY_ = 0.0;
                            drag.settleToFrame(mediumFrame, false, vy, [this]() { scheduleRebuild(); });
                        } else {
                            drag.settleToRest(vy);
                        }
                    } else if (dy > 110.0 || vy > 560.0) {
                        drag.dismissAnimated(vy);
                    } else {
                        drag.settleToRest(vy);
                    }
                },
                options
            );
        }
        sheetPresented_ = true;

        const double headerHeight = 54.0;
        auto title = makeLabel("识图结果", 17.0, FontWeight::Semibold, Color::label());
        title->setTextAlignment(uiui::TextAlignment::Center);
        title->setFrame({(panelW - 140.0) * 0.5, 15.0, 140.0, 24.0});
        content->addSubview(title);

        auto makeHeaderButton = [&](const std::string &text, bool enabled, std::function<void()> onTap) {
            auto button = makeFillBox(Color::secondarySystemFill(), 16.0);
            button->setFrame({0.0, 0.0, 66.0, 32.0});
            auto label = makeLabel(text, 14.0, FontWeight::Medium, Color::label());
            label->setTextAlignment(uiui::TextAlignment::Center);
            label->setFrame({0.0, 7.0, 66.0, 18.0});
            button->addSubview(label);
            if (enabled) {
                attachTap(button, std::move(onTap));
            } else {
                button->setUserInteractionEnabled(false);
            }
            content->addSubview(button);
            return button;
        };

        auto cancelButton = makeHeaderButton("取消", true, [this]() {
            dismissSheetAnimated();
        });
        cancelButton->setFrame({kSideMargin, 12.0, 66.0, 32.0});

        const std::string code = trim(state_.code);
        const bool searchEnabled = !code.empty() && !state_.recognitionLoading;
        auto searchButton = makeHeaderButton("搜索", searchEnabled, [this, code]() {
            if (emit_) {
                emit_("recognizeSearch|" + code);
            }
        });
        searchButton->setFrame({panelW - kSideMargin - 66.0, 12.0, 66.0, 32.0});

        auto scroll = std::make_shared<ScrollView>();
        scroll->setBackgroundColor(Color());
        scroll->setContentInsetAdjustmentBehavior(uiui::ScrollViewContentInsetAdjustmentBehavior::Never);
        scroll->setShowsVerticalScrollIndicator(false);
        scroll->setAlwaysBounceVertical(true);
        scroll->setClipsToBounds(true);
        const double scrollHeight = panelH - headerHeight;
        scroll->setFrame({0.0, headerHeight, panelW, scrollHeight});
        searchScrollDelegate_ = std::make_shared<ScrollCaptureDelegate>([this](double y) { lastSheetScrollY_ = y; });
        scroll->setDelegate(searchScrollDelegate_);
        content->addSubview(scroll);

        auto body = std::make_shared<View>();
        body->setBackgroundColor(Color());
        scroll->addSubview(body);
        const double innerWidth = panelW;
        const double textLeft = kSideMargin;
        const double textWidth = innerWidth - kSideMargin * 2.0;
        double cursor = 12.0;

        // ---- 画面对比 ----
        auto compareTitle = makeLabel("画面对比", 16.0, FontWeight::Semibold, Color::label());
        compareTitle->setFrame({textLeft, cursor, textWidth, 22.0});
        body->addSubview(compareTitle);
        cursor += 30.0;

        const double tileGap = 12.0;
        const double tileWidth = std::max(80.0, (textWidth - tileGap) * 0.5);
        const double localAspect = imageAspect("recognition:local", 16.0 / 10.0, 0.55, 2.4);
        const double matchAspect = imageAspect("recognition:match", 16.0 / 10.0, 0.55, 2.4);
        const double localHeight = tileWidth / localAspect;
        const double matchHeight = tileWidth / matchAspect;
        const std::string localSeconds = formatSeconds(state_.localSeconds);
        const std::string localCaption = localSeconds.empty() ? "当前播放帧" : ("当前播放帧 · " + localSeconds);
        const std::string selectedCode = trim(state_.code);
        std::string matchCaption = "识图匹配帧";
        if (state_.selectedIndex >= 0 && state_.selectedIndex < static_cast<int>(state_.candidates.size())) {
            const auto &selected = state_.candidates[state_.selectedIndex];
            if (!selected.code.empty()) {
                const std::string timePart = selected.timestamp.empty() ? "" : (selected.timestamp + " · ");
                matchCaption = "匹配帧 · " + timePart + selected.similarity + "%";
            }
        }
        makeCompareTile(
            body,
            {textLeft, cursor, tileWidth, localHeight},
            "recognition:local",
            localCaption,
            IconName::PlayRectangle,
            false,
            false,
            false
        );
        makeCompareTile(
            body,
            {textLeft + tileWidth + tileGap, cursor, tileWidth, matchHeight},
            "recognition:match",
            matchCaption,
            IconName::SparkleMagnifyingglass,
            true,
            state_.recognitionLoading,
            !state_.candidates.empty()
        );
        cursor += std::max(localHeight, matchHeight) + 6.0 + 15.0 + 10.0;
        auto compareHint = makeLabel(
            state_.candidates.empty() ? "等待 avscan 返回匹配帧" : "点击候选番号可切换右侧匹配帧与相似度",
            11.0, FontWeight::Regular, Color::secondaryLabel(), 0
        );
        const double compareHintH = std::max(16.0, measuredHeight(compareHint, textWidth));
        compareHint->setFrame({textLeft, cursor, textWidth, compareHintH});
        body->addSubview(compareHint);
        cursor += compareHintH + 12.0;

        auto footer = makeLabel("本机当前播放帧对比 avscan.cc · 搜索范围：JAV 与 LTX 搜索结果", 12.0, FontWeight::Regular, Color::secondaryLabel(), 0);
        footer->setFrame({textLeft, cursor, textWidth, 36.0});
        body->addSubview(footer);
        cursor += measuredHeight(footer, textWidth) + 14.0;

        // ---- 识别结果 ----
        auto resultTitle = makeLabel("识别结果", 16.0, FontWeight::Semibold, Color::label());
        resultTitle->setFrame({textLeft, cursor, textWidth, 22.0});
        body->addSubview(resultTitle);
        if (state_.recognitionLoading) {
            const double side = 20.0;
            auto headerSpinner = makeSpinner(side);
            headerSpinner->setFrame({textLeft + 82.0, cursor + 1.0, side, side});
            body->addSubview(headerSpinner);
        }
        cursor += 30.0;

        std::string codeDisplay;
        std::string probability = "—";
        Color codeColor = Color::label();
        if (state_.recognitionLoading) {
            codeDisplay = "识别中…";
            codeColor = Color::secondaryLabel();
        } else if (!state_.recognitionError.empty()) {
            codeDisplay = "识别失败";
            codeColor = Color::label();
        } else if (state_.candidates.empty() || selectedCode.empty()) {
            codeDisplay = "未识别到番号";
            codeColor = Color::secondaryLabel();
        } else {
            codeDisplay = selectedCode;
            probability = state_.similarity.empty() ? "—" : (state_.similarity + "%");
        }

        auto resultCard = makeFillBox(Color::secondarySystemFill(), kCardRadius);
        resultCard->setFrame({textLeft, cursor, textWidth, 72.0});
        body->addSubview(resultCard);
        auto codeCaption = makeLabel("番号", 11.0, FontWeight::Medium, Color::secondaryLabel());
        codeCaption->setFrame({14.0, 12.0, textWidth * 0.6 - 20.0, 15.0});
        resultCard->addSubview(codeCaption);
        auto codeValue = makeLabel(codeDisplay, 20.0, FontWeight::Bold, codeColor);
        codeValue->setFrame({14.0, 31.0, textWidth * 0.68 - 24.0, 26.0});
        resultCard->addSubview(codeValue);
        const double rightColumnX = textWidth * 0.68;
        const double rightColumnW = textWidth - rightColumnX - 14.0;
        auto simCaption = makeLabel("最高相似度", 11.0, FontWeight::Medium, Color::secondaryLabel());
        simCaption->setFrame({rightColumnX, 12.0, rightColumnW, 15.0});
        resultCard->addSubview(simCaption);
        auto simValue = makeLabel(probability, 20.0, FontWeight::Bold, Color::label());
        simValue->setTextAlignment(uiui::TextAlignment::Right);
        simValue->setFrame({rightColumnX, 31.0, rightColumnW, 26.0});
        resultCard->addSubview(simValue);
        cursor += 72.0 + 12.0;

        if (state_.recognitionLoading) {
            const bool localFrameReady = images_.find("recognition:local") != images_.end();
            const double side = 20.0;
            auto spinner = makeSpinner(side);
            spinner->setFrame({textLeft, cursor + 1.0, side, side});
            body->addSubview(spinner);
            auto status = makeLabel(
                localFrameReady ? "正在上传当前画面到 avscan 识图…" : "正在截取当前播放画面…",
                12.0, FontWeight::Regular, Color::secondaryLabel(), 0
            );
            const double statusH = std::max(18.0, measuredHeight(status, textWidth - 28.0));
            status->setFrame({textLeft + 28.0, cursor + 1.0, textWidth - 28.0, statusH});
            body->addSubview(status);
            cursor += std::max(22.0, statusH) + 12.0;
        } else if (!state_.recognitionError.empty()) {
            auto statusIcon = std::make_shared<ImageView>(flashui::iconImage(IconName::ExclamationmarkTriangleFill));
            statusIcon->setContentGravity(ipr::ContentGravity::ResizeAspect);
            statusIcon->setTintColor(Color::systemOrange());
            statusIcon->setUserInteractionEnabled(false);
            statusIcon->setFrame({textLeft, cursor + 2.0, 16.0, 16.0});
            body->addSubview(statusIcon);
            auto errorLabel = makeLabel(state_.recognitionError, 12.0, FontWeight::Regular, Color::secondaryLabel(), 0);
            const double errorH = std::max(18.0, measuredHeight(errorLabel, textWidth - 24.0));
            errorLabel->setFrame({textLeft + 24.0, cursor, textWidth - 24.0, errorH});
            body->addSubview(errorLabel);
            cursor += errorH + 12.0;
        } else if (state_.candidates.empty()) {
            auto statusIcon = std::make_shared<ImageView>(flashui::iconImage(IconName::Circle));
            statusIcon->setContentGravity(ipr::ContentGravity::ResizeAspect);
            statusIcon->setTintColor(Color::secondaryLabel());
            statusIcon->setUserInteractionEnabled(false);
            statusIcon->setFrame({textLeft, cursor + 2.0, 16.0, 16.0});
            body->addSubview(statusIcon);
            auto emptyLabel = makeLabel(
                "avscan 没有返回匹配番号，可重新播放到其他画面后再试",
                12.0, FontWeight::Regular, Color::secondaryLabel(), 0
            );
            const double emptyH = std::max(18.0, measuredHeight(emptyLabel, textWidth - 24.0));
            emptyLabel->setFrame({textLeft + 24.0, cursor, textWidth - 24.0, emptyH});
            body->addSubview(emptyLabel);
            cursor += emptyH + 12.0;
        }

        // ---- 候选番号 ----
        if (!state_.recognitionLoading && state_.recognitionError.empty() && state_.candidates.size() > 1) {
            auto candidateTitle = makeLabel(
                "候选番号（" + std::to_string(state_.candidates.size()) + "）", 16.0, FontWeight::Semibold, Color::label()
            );
            candidateTitle->setFrame({textLeft, cursor, textWidth, 22.0});
            body->addSubview(candidateTitle);
            cursor += 30.0;
            for (int i = 0; i < static_cast<int>(state_.candidates.size()); ++i) {
                const auto &candidate = state_.candidates[i];
                const bool selected = i == state_.selectedIndex;
                auto row = makeFillBox(Color::secondarySystemFill(), 12.0);
                row->setFrame({textLeft, cursor, textWidth, 58.0});
                makeCoverTile(
                    row,
                    {12.0, 12.0, 52.0, 34.0},
                    "search:avscan:" + std::to_string(i),
                    "avscan",
                    i,
                    6.0,
                    false,
                    22.0,
                    40.0,
                    12.0,
                    !candidate.thumbUrl.empty(),
                    false
                );
                const double textX = 76.0;
                const double simX = textWidth * 0.62;
                const double leftW = std::max(40.0, simX - textX - 8.0);
                auto codeLabel = makeLabel(candidate.code, 14.0, FontWeight::Semibold, Color::label());
                codeLabel->setFrame({textX, 10.0, leftW, 19.0});
                row->addSubview(codeLabel);
                std::string subtitle = candidate.framesCount + " 个匹配帧";
                if (!candidate.timestamp.empty()) {
                    subtitle += " · " + candidate.timestamp;
                }
                auto subLabel = makeLabel(subtitle, 11.0, FontWeight::Regular, Color::secondaryLabel());
                subLabel->setFrame({textX, 32.0, leftW, 15.0});
                row->addSubview(subLabel);
                auto simLabel = makeLabel(
                    candidate.similarity + "%",
                    15.0,
                    FontWeight::Semibold,
                    Color::label()
                );
                simLabel->setTextAlignment(uiui::TextAlignment::Right);
                simLabel->setFrame({simX, 18.0, std::max(24.0, textWidth - simX - 38.0), 22.0});
                row->addSubview(simLabel);
                auto checkIcon = std::make_shared<ImageView>(
                    flashui::iconImage(selected ? IconName::CheckmarkCircleFill : IconName::Circle)
                );
                checkIcon->setContentGravity(ipr::ContentGravity::ResizeAspect);
                checkIcon->setTintColor(selected ? Color::systemBlue() : Color::label());
                checkIcon->setUserInteractionEnabled(false);
                checkIcon->setFrame({textWidth - 32.0, 18.0, 20.0, 20.0});
                row->addSubview(checkIcon);
                attachTap(row, [this, i]() {
                    if (hapticSelection_) {
                        hapticSelection_->selectionChanged();
                    }
                    if (emit_) {
                        emit_("recognizeSelect|" + std::to_string(i));
                    }
                });
                body->addSubview(row);
                cursor += 58.0 + 8.0;
            }
            cursor += 4.0;
        }

        cursor += std::max(18.0, bottomInset_ + 8.0);
        body->setFrame({0.0, 0.0, panelW, cursor});
        scroll->setContentSize({panelW, cursor});
        const double maxOffset = std::max(0.0, cursor - scrollHeight);
        scroll->setContentOffset({0.0, std::clamp(lastSheetScrollY_, 0.0, maxOffset)}, false);
        if (animatePresentation && sheetDrag_) {
            sheetDrag_->presentFrom(initialFrame, resting);
            if (sheetDim_) {
                std::weak_ptr<View> weakDim = sheetDim_;
                uiui::View::animateSpring(
                    0.34, 0.04, 0.0, 0.0, uiui::AnimationOptions(1, false, false, false, true),
                    [weakDim]() { if (const auto dim = weakDim.lock()) dim->setAlpha(1.0); });
            }
        }
    }

    std::shared_ptr<View> makeLoadingRow(const std::shared_ptr<View> &parent, double width, double &cursor, const std::string &text) {
        const double side = 20.0;
        auto spinner = makeSpinner(side);
        spinner->setFrame({kSideMargin, cursor + 2.0, side, side});
        parent->addSubview(spinner);
        auto label = makeLabel(text, 12.0, FontWeight::Regular, Color::secondaryLabel(), 2);
        const double labelH = std::max(18.0, measuredHeight(label, width - kSideMargin * 2.0 - 28.0));
        label->setFrame({kSideMargin + 28.0, cursor + 2.0, width - kSideMargin * 2.0 - 28.0, labelH});
        parent->addSubview(label);
        cursor += std::max(side, labelH) + 2.0 + 10.0;
        return label;
    }

    std::shared_ptr<View> makeLoadingCard(const std::shared_ptr<View> &parent, double width, double &cursor, const std::string &text) {
        return makeLoadingRow(parent, width, cursor, text);
    }

    void makeEmptyRow(const std::shared_ptr<View> &parent, double width, double &cursor, const std::string &text) {
        auto icon = std::make_shared<ImageView>(flashui::iconImage(IconName::Magnifyingglass));
        icon->setContentGravity(ipr::ContentGravity::ResizeAspect);
        icon->setTintColor(Color::secondaryLabel());
        icon->setUserInteractionEnabled(false);
        icon->setFrame({kSideMargin, cursor + 3.0, 16.0, 16.0});
        parent->addSubview(icon);
        auto label = makeLabel(text, 12.0, FontWeight::Regular, Color::secondaryLabel());
        label->setFrame({kSideMargin + 24.0, cursor + 2.0, width - kSideMargin * 2.0 - 24.0, 18.0});
        parent->addSubview(label);
        cursor += 28.0;
    }

    void makeErrorCard(
        const std::shared_ptr<View> &parent,
        double width,
        double &cursor,
        const std::string &message
    ) {
        const double contentWidth = width - kSideMargin * 2.0;
        auto icon = std::make_shared<ImageView>(flashui::iconImage(IconName::ExclamationmarkTriangleFill));
        icon->setContentGravity(ipr::ContentGravity::ResizeAspect);
        icon->setTintColor(Color::systemOrange());
        icon->setUserInteractionEnabled(false);
        icon->setFrame({kSideMargin, cursor + 2.0, 16.0, 16.0});
        parent->addSubview(icon);
        auto label = makeLabel(
            message.empty() ? "搜索失败，请稍后重试" : message, 12.0, FontWeight::Regular, Color::secondaryLabel(), 0
        );
        const double textWidth = contentWidth - 24.0;
        const double textHeight = std::max(18.0, measuredHeight(label, textWidth));
        label->setFrame({kSideMargin + 24.0, cursor, textWidth, textHeight});
        parent->addSubview(label);
        auto retry = makeFillBox(Color(), 0.0, false);
        retry->setFrame({kSideMargin + 20.0, cursor + textHeight + 2.0, 72.0, 28.0});
        auto retryLabel = makeLabel("重试", 12.0, FontWeight::Semibold, Color::systemBlue());
        retryLabel->setFrame({4.0, 4.0, 60.0, 18.0});
        retry->addSubview(retryLabel);
        attachTap(retry, [this]() {
            if (emit_) {
                const std::string input = trim(state_.searchInput);
                emit_("searchSubmit|" + (input.empty() ? state_.searchKeyword : input));
            }
        });
        parent->addSubview(retry);
        cursor += textHeight + 2.0 + 28.0 + 10.0;
    }

    std::shared_ptr<View> makeCoverTile(
        const std::shared_ptr<View> &parent,
        ipr::Rect frame,
        const std::string &key,
        const std::string &group,
        int index,
        double cornerRadius = 10.0,
        bool privacyEnabled = false,
        double privacyBlurRadius = 22.0,
        double privacyLockMax = 40.0,
        double placeholderIconSide = 22.0,
        bool requestable = true,
        bool showSpinner = true,
        bool showFailedLabel = false,
        const std::string &failedText = "暂无封面"
    ) {
        if (!requestable) {
            failedKeys_.insert(key);
        }
        auto tile = makeFillBox(Color::label().withAlphaComponent(0.06f), cornerRadius);
        tile->setFrame(frame);
        parent->addSubview(tile);
        auto imageView = std::make_shared<ImageView>();
        imageView->setContentGravity(ipr::ContentGravity::ResizeAspectFill);
        imageView->setFrame({0.0, 0.0, frame.size.width, frame.size.height});
        imageView->setClipsToBounds(true);
        tile->addSubview(imageView);
        std::shared_ptr<View> privacy;
        if (privacyEnabled) {
            privacy = makePrivacyLayer(frame.size.width, frame.size.height, privacyLockMax, privacyBlurRadius);
            tile->addSubview(privacy);
        }
        auto placeholder = std::make_shared<View>();
        placeholder->setBackgroundColor(Color());
        placeholder->setUserInteractionEnabled(false);
        placeholder->setFrame({0.0, 0.0, frame.size.width, frame.size.height});
        std::shared_ptr<View> failedContent = std::make_shared<View>();
        failedContent->setBackgroundColor(Color());
        failedContent->setUserInteractionEnabled(false);
        failedContent->setFrame({0.0, 0.0, frame.size.width, frame.size.height});
        auto failedIcon = std::make_shared<ImageView>(flashui::iconImage(IconName::Photo));
        failedIcon->setContentGravity(ipr::ContentGravity::ResizeAspect);
        failedIcon->setTintColor(Color::secondaryLabel());
        failedIcon->setUserInteractionEnabled(false);
        const double side = placeholderIconSide;
        const double failedLabelH = showFailedLabel ? 12.0 : 0.0;
        const double failedContentH = side + (showFailedLabel ? 4.0 + failedLabelH : 0.0);
        const double failedTop = std::max(2.0, (frame.size.height - failedContentH) * 0.5);
        failedIcon->setFrame({(frame.size.width - side) * 0.5, failedTop, side, side});
        failedContent->addSubview(failedIcon);
        if (showFailedLabel) {
            auto failedLabel = makeLabel(failedText, 9.0, FontWeight::Medium, Color::secondaryLabel());
            failedLabel->setTextAlignment(uiui::TextAlignment::Center);
            failedLabel->setFrame({2.0, failedTop + side + 4.0, frame.size.width - 4.0, failedLabelH});
            failedContent->addSubview(failedLabel);
        }
        placeholder->addSubview(failedContent);
        std::shared_ptr<ActivityIndicatorView> spinner;
        if (showSpinner) {
            spinner = makeSpinner(20.0);
            spinner->setFrame({(frame.size.width - 20.0) * 0.5, (frame.size.height - 20.0) * 0.5, 20.0, 20.0});
            placeholder->addSubview(spinner);
        }
        tile->addSubview(placeholder);
        registerImageSlot(key, imageView, placeholder, privacy, spinner, failedContent);
        if (requestable) {
            requestCover(group, index, key);
        }
        return tile;
    }

    void buildSearch(double width, double height) {
        auto root = makeFillBox(Color::secondarySystemGroupedBackground(), 0.0, false);
        root->setFrame({0.0, 0.0, width, height});
        self_->addSubview(root);
        if (!searchPresented_) {
            searchPresented_ = true;
            momui::animatePageIn(root, 0.0);
        }

        const double headerY = topInset_ + 8.0;
        const double headerHeight = 36.0;
        const std::string keyword = state_.searchKeyword;
        GlassPill closePill;
        closePill.build("关闭", 32.0, 14.0, [this]() {
            if (emit_) {
                emit_("searchClose");
            }
        });
        const double closeW = closePill.preferredWidth();
        closePill.setFrame({kSideMargin, headerY, closeW, 32.0});
        root->addSubview(closePill.view);

        auto title = makeLabel("识图搜索", 17.0, FontWeight::Semibold, Color::label());
        title->setTextAlignment(uiui::TextAlignment::Center);
        title->setFrame({(width - 180.0) * 0.5, headerY + 6.0, 180.0, 22.0});
        root->addSubview(title);

        const double searchBarY = headerY + headerHeight + 10.0;
        const double searchBarH = 44.0;
        const double searchBarWidth = width - kSideMargin * 2.0;
        // 第七十七轮：识图搜索栏统一为 momui::SearchBarView 液态玻璃胶囊。
        auto searchBar = std::make_shared<momui::SearchBarView>();
        searchBar->setFrame({kSideMargin, searchBarY, searchBarWidth, searchBarH});
        searchBar->setPlaceholder("搜索番号/标题/女优");
        searchBar->setText(state_.searchInput);
        searchBar->setIconImage(flashui::iconImage(IconName::Magnifyingglass), 18.0);
        searchBar->setClearImage(flashui::iconImage(IconName::XmarkCircleFill), 18.0);
        searchBar->setOnActivate([this]() {
            if (emit_) emit_("searchBeginEdit|" + state_.searchInput);
        });
        searchBar->setOnClear([this]() {
            if (emit_) emit_("searchClear");
        });
        root->addSubview(searchBar);
        searchBarView_ = searchBar;

        const double scrollY = searchBarY + searchBarH + 10.0;
        const double scrollHeight = std::max(60.0, height - scrollY - bottomInset_ - 6.0);
        auto scroll = std::make_shared<ScrollView>();
        scroll->setBackgroundColor(Color());
        scroll->setContentInsetAdjustmentBehavior(uiui::ScrollViewContentInsetAdjustmentBehavior::Never);
        scroll->setShowsVerticalScrollIndicator(false);
        scroll->setAlwaysBounceVertical(true);
        scroll->setClipsToBounds(true);
        scroll->setFrame({0.0, scrollY, width, scrollHeight});
        searchScrollDelegate_ = std::make_shared<ScrollCaptureDelegate>([this](double y) { lastSearchScrollY_ = y; });
        scroll->setDelegate(searchScrollDelegate_);
        root->addSubview(scroll);
        activeSearchScroll_ = scroll;

        auto body = std::make_shared<View>();
        body->setBackgroundColor(Color());
        scroll->addSubview(body);
        double cursor = 4.0;
        const double cardMargin = 12.0;
        const double cardWidth = width - cardMargin * 2.0;

        if (keyword.empty()) {
            auto hint = makeLabel("输入关键词搜索 JAV 与 LTX", 14.0, FontWeight::Regular, Color::secondaryLabel());
            hint->setTextAlignment(uiui::TextAlignment::Center);
            hint->setFrame({kSideMargin, 40.0, width - kSideMargin * 2.0, 20.0});
            body->addSubview(hint);
            cursor = 90.0;
        } else {
            // ---- JAV 搜索结果 ----
            auto javHeader = makeLabel("JAV 搜索结果", 17.0, FontWeight::Semibold, Color::label());
            javHeader->setFrame({kSideMargin, cursor + 2.0, 180.0, 22.0});
            body->addSubview(javHeader);
            if (state_.javLoading && !state_.javRows.empty()) {
                const double side = 20.0;
                auto javHeaderSpinner = makeSpinner(side);
                javHeaderSpinner->setFrame({kSideMargin + 108.0, cursor + 1.0, side, side});
                body->addSubview(javHeaderSpinner);
            }
            if (!state_.javRows.empty()) {
                auto javCount = makeLabel(
                    std::to_string(state_.javRows.size()) + " 条", 12.0, FontWeight::Regular, Color::secondaryLabel()
                );
                javCount->setTextAlignment(uiui::TextAlignment::Right);
                javCount->setFrame({width - kSideMargin - 140.0, cursor + 5.0, 140.0, 17.0});
                body->addSubview(javCount);
            }
            cursor += 34.0;

            if (state_.javLoading && state_.javRows.empty()) {
                makeLoadingCard(body, width, cursor, "正在搜索 JAV 结果（首次需下载全站索引）…");
            } else if (!state_.javError.empty() && state_.javRows.empty()) {
                makeErrorCard(body, width, cursor, state_.javError);
            } else if (state_.javRows.empty()) {
                makeEmptyRow(body, width, cursor, "未找到相关 JAV 结果");
            } else {
                for (int i = 0; i < static_cast<int>(state_.javRows.size()); ++i) {
                    const auto &fields = state_.javRows[i];
                    const std::string &code = fields[0];
                    const std::string &score = fields[1];
                    const std::string &coverUrl = fields[2];
                    const std::string &identifier = fields[3];
                    const std::string &rowTitle = fields[4];
                    const double cardHeight = 88.0;
                    auto card = makeFillBox(Color::secondarySystemFill(), kCardRadius);
                    card->setFrame({cardMargin, cursor, cardWidth, cardHeight});
                    body->addSubview(card);
                    const double coverW = 96.0;
                    const double coverH = 64.0;
                    makeCoverTile(
                        card, {10.0, 12.0, coverW, coverH}, "search:jav:" + std::to_string(i), "jav", i,
                        8.0, state_.privacy, 22.0, 40.0, 22.0, !trim(coverUrl).empty(), true
                    );
                    const double rowTextX = 10.0 + coverW + 10.0;
                    const double rowTextW = cardWidth - rowTextX - 10.0;
                    auto titleLabel = makeLabel(
                        rowTitle.empty() ? code : rowTitle, 15.0, FontWeight::Semibold, Color::label(), 2
                    );
                    const double titleH = std::min(38.0, std::max(19.0, measuredHeight(titleLabel, rowTextW)));
                    titleLabel->setFrame({rowTextX, 8.0, rowTextW, titleH});
                    card->addSubview(titleLabel);
                    double metaY = 8.0 + titleH + 4.0;
                    if (!code.empty()) {
                        auto codeLabel = makeLabel(code, 12.0, FontWeight::Regular, Color::secondaryLabel());
                        codeLabel->setFrame({rowTextX, metaY, rowTextW, 16.0});
                        card->addSubview(codeLabel);
                        metaY += 18.0;
                    }
                    if (!score.empty()) {
                        auto scoreLabel = makeLabel(score + " 分", 12.0, FontWeight::Regular, Color::secondaryLabel());
                        scoreLabel->setFrame({rowTextX, metaY, rowTextW, 16.0});
                        card->addSubview(scoreLabel);
                    }
                    const std::string openKey = identifier.empty() ? code : identifier;
                    attachTap(card, [this, openKey]() {
                        defer([this, openKey]() { openDetail("jav", openKey); });
                    });
                    cursor += cardHeight + 8.0;
                }
                if (state_.javHasMore) {
                    auto more = makeFillBox(Color(), 0.0, false);
                    more->setFrame({kSideMargin, cursor, width - kSideMargin * 2.0, 40.0});
                    const std::string moreText = state_.javLoadingMore ? "加载中…" : "加载更多 JAV 结果";
                    auto moreLabel = makeLabel(
                        moreText,
                        13.0,
                        FontWeight::Medium,
                        Color::label()
                    );
                    const double moreWidth = moreLabel->sizeThatFits({260.0, 20.0}).width;
                    const double rowStart = std::max(0.0, (width - kSideMargin * 2.0 - moreWidth - (state_.javLoadingMore ? 24.0 : 0.0)) * 0.5);
                    if (state_.javLoadingMore) {
                        const double side = 20.0;
                        auto moreSpinner = makeSpinner(side);
                        moreSpinner->setFrame({rowStart, 8.0, side, side});
                        more->addSubview(moreSpinner);
                    }
                    moreLabel->setFrame({rowStart + (state_.javLoadingMore ? 24.0 : 0.0), 10.0, moreWidth + 4.0, 20.0});
                    more->addSubview(moreLabel);
                    if (!state_.javLoadingMore) {
                        attachTap(more, [this]() {
                            if (emit_) {
                                emit_("searchLoadMore");
                            }
                        });
                    }
                    body->addSubview(more);
                    cursor += 44.0;
                }
            }
            cursor += 14.0;

            // ---- LTX 搜索结果 ----
            auto ltxHeader = makeLabel("LTX 搜索结果", 17.0, FontWeight::Semibold, Color::label());
            ltxHeader->setFrame({kSideMargin, cursor + 2.0, 180.0, 22.0});
            body->addSubview(ltxHeader);
            if (state_.ltxLoading) {
                const double side = 20.0;
                auto ltxHeaderSpinner = makeSpinner(side);
                ltxHeaderSpinner->setFrame({kSideMargin + 110.0, cursor + 1.0, side, side});
                body->addSubview(ltxHeaderSpinner);
            }
            if (!state_.ltxRows.empty()) {
                auto ltxCount = makeLabel(
                    std::to_string(state_.ltxRows.size()) + " 条", 12.0, FontWeight::Regular, Color::secondaryLabel()
                );
                ltxCount->setTextAlignment(uiui::TextAlignment::Right);
                ltxCount->setFrame({width - kSideMargin - 140.0, cursor + 5.0, 140.0, 17.0});
                body->addSubview(ltxCount);
            }
            cursor += 34.0;

            if (state_.ltxLoading && state_.ltxRows.empty()) {
                makeLoadingCard(body, width, cursor, "正在搜索 LTX 结果…");
            } else if (!state_.ltxError.empty() && state_.ltxRows.empty()) {
                makeErrorCard(body, width, cursor, state_.ltxError);
            } else if (state_.ltxRows.empty()) {
                makeEmptyRow(body, width, cursor, "未找到相关 LTX 结果");
            } else {
                for (int i = 0; i < static_cast<int>(state_.ltxRows.size()); ++i) {
                    const auto &fields = state_.ltxRows[i];
                    const std::string &code = fields[0];
                    const std::string &rowTitle = fields[1];
                    const std::string &coverUrl = fields[2];
                    const std::string &actors = fields[3];
                    const double cardHeight = 88.0;
                    auto card = makeFillBox(Color::secondarySystemFill(), kCardRadius);
                    card->setFrame({cardMargin, cursor, cardWidth, cardHeight});
                    body->addSubview(card);
                    const double coverW = 96.0;
                    const double coverH = 64.0;
                    const bool coverRequestable = !trim(coverUrl).empty() && !isPlaceholderCoverUrl(coverUrl);
                    makeCoverTile(
                        card, {10.0, 12.0, coverW, coverH}, "search:ltx:" + std::to_string(i), "ltx", i,
                        8.0, state_.privacy, 18.0, 34.0, 20.0, coverRequestable, true, true, "暂无封面"
                    );
                    const double rowTextX = 10.0 + coverW + 10.0;
                    const double rowTextW = cardWidth - rowTextX - 10.0;
                    auto titleLabel = makeLabel(
                        rowTitle.empty() ? code : rowTitle, 15.0, FontWeight::Semibold, Color::label(), 2
                    );
                    const double titleH = std::min(38.0, std::max(19.0, measuredHeight(titleLabel, rowTextW)));
                    titleLabel->setFrame({rowTextX, 8.0, rowTextW, titleH});
                    card->addSubview(titleLabel);
                    double metaY = 8.0 + titleH + 4.0;
                    if (!code.empty()) {
                        auto codeLabel = makeLabel(code, 12.0, FontWeight::Regular, Color::secondaryLabel());
                        codeLabel->setFrame({rowTextX, metaY, rowTextW, 16.0});
                        card->addSubview(codeLabel);
                        metaY += 18.0;
                    }
                    const std::string actorText = firstActors(actors, 2);
                    if (!actorText.empty()) {
                        auto actorLabel = makeLabel(actorText, 12.0, FontWeight::Regular, Color::secondaryLabel());
                        actorLabel->setFrame({rowTextX, metaY, rowTextW, 16.0});
                        card->addSubview(actorLabel);
                    }
                    const std::string detailCode = code;
                    attachTap(card, [this, detailCode]() {
                        defer([this, detailCode]() { openDetail("ltx", detailCode); });
                    });
                    cursor += cardHeight + 8.0;
                }
                if (state_.ltxRows.size() >= 200) {
                    auto note = makeLabel(
                        "仅显示前 200 条 LTX 结果，可输入更精确的关键词缩小范围", 12.0, FontWeight::Regular, Color::secondaryLabel(), 0
                    );
                    note->setFrame({kSideMargin, cursor + 4.0, width - kSideMargin * 2.0, 34.0});
                    body->addSubview(note);
                    cursor += measuredHeight(note, width - kSideMargin * 2.0) + 10.0;
                }
            }
        }
        cursor += std::max(24.0, bottomInset_ + 10.0);
        body->setFrame({0.0, 0.0, width, cursor});
        scroll->setContentSize({width, cursor});
        const double maxOffset = std::max(0.0, cursor - scrollHeight);
        scroll->setContentOffset({0.0, std::clamp(lastSearchScrollY_, 0.0, maxOffset)}, false);
    }

    void openDetail(const std::string &group, const std::string &key) {
        if (activeSearchScroll_) {
            lastSearchScrollY_ = activeSearchScroll_->contentOffset().y;
        }
        const auto &rows = group == "ltx" ? state_.ltxRows : state_.javRows;
        int index = -1;
        for (int i = 0; i < static_cast<int>(rows.size()); ++i) {
            const auto &fields = rows[i];
            const std::string candidateKey = group == "jav" && !fields[3].empty() ? fields[3] : fields[0];
            if (candidateKey == key) {
                index = i;
                break;
            }
        }
        if (index < 0) {
            return;
        }
        detailOpen_ = true;
        detailPresented_ = false;
        detailGroup_ = group;
        detailIndex_ = index;
        lastDetailScrollY_ = 0.0;
        rebuildNow();
    }

    void addInfoRow(
        const std::shared_ptr<View> &parent,
        double width,
        double &cursor,
        const std::string &title,
        const std::string &value
    ) {
        if (trim(value).empty()) {
            return;
        }
        const double textWidth = width - kSideMargin * 2.0;
        auto caption = makeLabel(title, 12.0, FontWeight::Medium, Color::secondaryLabel());
        caption->setFrame({kSideMargin, cursor, textWidth, 17.0});
        parent->addSubview(caption);
        cursor += 20.0;
        auto body = makeLabel(value, 15.0, FontWeight::Regular, Color::label(), 0);
        const double textH = std::max(20.0, measuredHeight(body, textWidth));
        body->setFrame({kSideMargin, cursor, textWidth, textH});
        parent->addSubview(body);
        cursor += textH + 16.0;
    }

    void buildDetail(double width, double height) {
        auto root = makeFillBox(Color::secondarySystemGroupedBackground(), 0.0, false);
        root->setFrame({0.0, 0.0, width, height});
        self_->addSubview(root);
        if (!detailPresented_) {
            detailPresented_ = true;
            momui::animatePageIn(root, 0.0);
        }

        const bool isLtx = detailGroup_ == "ltx";
        const auto &rows = isLtx ? state_.ltxRows : state_.javRows;
        if (detailIndex_ < 0 || detailIndex_ >= static_cast<int>(rows.size())) {
            return;
        }
        const auto &fields = rows[detailIndex_];
        const std::string &code = fields[0];
        const std::string coverKey = std::string(isLtx ? "search:ltx:" : "search:jav:") + std::to_string(detailIndex_);

        const double headerY = topInset_ + 8.0;
        const double headerHeight = 36.0;
        GlassPill backPill;
        backPill.build("返回", 32.0, 14.0, [this]() {
            defer([this]() {
                detailOpen_ = false;
                detailIndex_ = -1;
                activeDetailScroll_.reset();
                searchPresented_ = false;
                if (emit_) emit_("detailClose");
                rebuildNow();
            });
        });
        backPill.setFrame({kSideMargin, headerY, backPill.preferredWidth(), 32.0});
        root->addSubview(backPill.view);

        auto title = makeLabel(code, 17.0, FontWeight::Semibold, Color::label());
        title->setTextAlignment(uiui::TextAlignment::Center);
        title->setFrame({80.0, headerY + 6.0, width - 160.0, 22.0});
        root->addSubview(title);

        const double scrollY = headerY + headerHeight + 10.0;
        const double scrollHeight = std::max(60.0, height - scrollY - bottomInset_ - 6.0);
        auto scroll = std::make_shared<ScrollView>();
        scroll->setBackgroundColor(Color());
        scroll->setContentInsetAdjustmentBehavior(uiui::ScrollViewContentInsetAdjustmentBehavior::Never);
        scroll->setShowsVerticalScrollIndicator(false);
        scroll->setAlwaysBounceVertical(true);
        scroll->setClipsToBounds(true);
        scroll->setFrame({0.0, scrollY, width, scrollHeight});
        searchScrollDelegate_ = std::make_shared<ScrollCaptureDelegate>([this](double y) { lastDetailScrollY_ = y; });
        scroll->setDelegate(searchScrollDelegate_);
        root->addSubview(scroll);
        activeDetailScroll_ = scroll;

        auto body = std::make_shared<View>();
        body->setBackgroundColor(Color());
        scroll->addSubview(body);
        double cursor = 6.0;
        const double contentWidth = width - kSideMargin * 2.0;

        const std::string &coverUrl = fields[2];
        const bool coverRequestable = !trim(coverUrl).empty() && !(isLtx && isPlaceholderCoverUrl(coverUrl));
        const double fallbackAspect = isLtx ? (3.0 / 4.0) : (800.0 / 539.0);
        const double coverAspect = coverRequestable ? imageAspect(coverKey, fallbackAspect, 0.35, 4.0) : fallbackAspect;
        const double coverHeight = std::clamp(contentWidth / coverAspect, 120.0, 520.0);
        auto coverTile = makeFillBox(Color::label().withAlphaComponent(0.06f), 20.0);
        coverTile->setFrame({kSideMargin, cursor, contentWidth, coverHeight});
        body->addSubview(coverTile);
        auto coverImage = std::make_shared<ImageView>();
        coverImage->setContentGravity(isLtx ? ipr::ContentGravity::ResizeAspectFill : ipr::ContentGravity::ResizeAspect);
        coverImage->setFrame({0.0, 0.0, contentWidth, coverHeight});
        coverImage->setClipsToBounds(true);
        coverTile->addSubview(coverImage);
        std::shared_ptr<View> coverPrivacy;
        if (state_.privacy) {
            coverPrivacy = makePrivacyLayer(contentWidth, coverHeight, isLtx ? 44.0 : 40.0, 22.0);
            coverTile->addSubview(coverPrivacy);
        }
        auto coverPlaceholder = std::make_shared<View>();
        coverPlaceholder->setBackgroundColor(Color());
        coverPlaceholder->setUserInteractionEnabled(false);
        coverPlaceholder->setFrame({0.0, 0.0, contentWidth, coverHeight});

        auto coverFailed = std::make_shared<View>();
        coverFailed->setBackgroundColor(Color());
        coverFailed->setUserInteractionEnabled(false);
        coverFailed->setFrame({0.0, 0.0, contentWidth, coverHeight});
        const double coverIconSide = isLtx ? 26.0 : 28.0;
        const double coverTextH = isLtx ? 14.0 : 0.0;
        const double coverStackH = coverIconSide + (isLtx ? 6.0 + coverTextH : 0.0);
        const double coverStackY = (coverHeight - coverStackH) * 0.5;
        auto coverIcon = std::make_shared<ImageView>(flashui::iconImage(IconName::Photo));
        coverIcon->setContentGravity(ipr::ContentGravity::ResizeAspect);
        coverIcon->setTintColor(Color::secondaryLabel());
        coverIcon->setUserInteractionEnabled(false);
        coverIcon->setFrame({(contentWidth - coverIconSide) * 0.5, coverStackY, coverIconSide, coverIconSide});
        coverFailed->addSubview(coverIcon);
        if (isLtx) {
            auto coverNoneLabel = makeLabel("暂无封面", 10.0, FontWeight::Medium, Color::secondaryLabel());
            coverNoneLabel->setTextAlignment(uiui::TextAlignment::Center);
            coverNoneLabel->setFrame({0.0, coverStackY + coverIconSide + 6.0, contentWidth, coverTextH});
            coverFailed->addSubview(coverNoneLabel);
        }
        coverPlaceholder->addSubview(coverFailed);
        std::shared_ptr<ActivityIndicatorView> coverSpinner;
        if (coverRequestable) {
            coverSpinner = makeSpinner(22.0);
            coverSpinner->setFrame({(contentWidth - 22.0) * 0.5, (coverHeight - 22.0) * 0.5, 22.0, 22.0});
            coverPlaceholder->addSubview(coverSpinner);
        } else {
            failedKeys_.insert(coverKey);
        }
        coverTile->addSubview(coverPlaceholder);
        registerImageSlot(coverKey, coverImage, coverPlaceholder, coverPrivacy, coverSpinner, coverFailed);
        if (coverRequestable) {
            requestCover(detailGroup_, detailIndex_, coverKey);
        }
        cursor += coverHeight + 16.0;

        if (isLtx) {
            const std::string &titleText = fields[1];
            const std::string &actors = fields[3];
            const std::string &date = fields[4];
            const std::string &maker = fields[5];
            const std::string &size = fields[6];
            const std::string &genres = fields[7];
            const std::string &resourcesRaw = fields[8];
            auto titleLabel = makeLabel(titleText.empty() ? code : titleText, 20.0, FontWeight::Bold, Color::label(), 0);
            const double titleH = std::max(26.0, measuredHeight(titleLabel, contentWidth));
            titleLabel->setFrame({kSideMargin, cursor, contentWidth, titleH});
            body->addSubview(titleLabel);
            cursor += titleH + 8.0;
            auto codeLabel = makeLabel("番号 " + code, 14.0, FontWeight::Medium, Color::secondaryLabel());
            codeLabel->setFrame({kSideMargin, cursor, contentWidth, 20.0});
            body->addSubview(codeLabel);
            cursor += 28.0;
            addInfoRow(body, width, cursor, "女优", actors);
            addInfoRow(body, width, cursor, "发行日期", date);
            addInfoRow(body, width, cursor, "片商", maker);
            addInfoRow(body, width, cursor, "大小", size);
            addInfoRow(body, width, cursor, "类型", genres);

            auto resHeader = makeLabel("资源链接", 16.0, FontWeight::Semibold, Color::label());
            resHeader->setFrame({kSideMargin, cursor, contentWidth, 22.0});
            body->addSubview(resHeader);
            cursor += 30.0;
            const auto resourceItems = resourcesRaw.empty() ? std::vector<std::string>() : splitBy(resourcesRaw, "\x1f");
            if (resourceItems.empty() || (resourceItems.size() == 1 && resourceItems[0].empty())) {
                auto none = makeLabel("该目录条目未包含可用的磁力 / ed2k 链接", 13.0, FontWeight::Regular, Color::secondaryLabel(), 0);
                none->setFrame({kSideMargin, cursor, contentWidth, 36.0});
                body->addSubview(none);
                cursor += measuredHeight(none, contentWidth) + 12.0;
            } else {
                for (int r = 0; r < static_cast<int>(resourceItems.size()); ++r) {
                    const auto &item = resourceItems[r];
                    const auto parts = splitBy(item, "\x1e");
                    const std::string type = fieldAt(parts, 0);
                    const std::string resSize = fieldAt(parts, 1);
                    const std::string link = fieldAt(parts, 2);
                    const std::string copiedKey = "ltx|" + std::to_string(detailIndex_) + "|" + std::to_string(r);
                    const bool copied = state_.copiedDetail == copiedKey;
                    auto resourceCard = makeFillBox(Color::secondarySystemFill(), 12.0);
                    auto typeLabel = makeLabel(
                        type + (resSize.empty() ? "" : " · " + resSize), 13.0, FontWeight::Semibold, Color::label()
                    );
                    typeLabel->setFrame({14.0, 14.0, contentWidth - 28.0 - 70.0, 18.0});
                    resourceCard->addSubview(typeLabel);

                    auto copyBox = makeFillBox(Color(), 0.0, false);
                    copyBox->setFrame({contentWidth - 14.0 - 68.0, 6.0, 68.0, 32.0});
                    auto copyIcon = std::make_shared<ImageView>(
                        flashui::iconImage(copied ? IconName::Checkmark : IconName::DocOnDoc)
                    );
                    copyIcon->setContentGravity(ipr::ContentGravity::ResizeAspect);
                    copyIcon->setTintColor(Color::systemBlue());
                    copyIcon->setUserInteractionEnabled(false);
                    copyIcon->setFrame({2.0, 9.0, 14.0, 14.0});
                    copyBox->addSubview(copyIcon);
                    auto copyLabel = makeLabel(
                        copied ? "已复制" : "复制", 12.0, FontWeight::Semibold, Color::systemBlue()
                    );
                    copyLabel->setFrame({20.0, 7.0, 48.0, 18.0});
                    copyBox->addSubview(copyLabel);
                    attachTap(copyBox, [this, r]() {
                        if (hapticSelection_) {
                            hapticSelection_->selectionChanged();
                        }
                        if (emit_) {
                            emit_("detailCopy|" + std::string("ltx|") + std::to_string(detailIndex_) + "|" + std::to_string(r));
                        }
                    });
                    resourceCard->addSubview(copyBox);

                    auto linkLabel = makeLabel(link, 12.0, FontWeight::Regular, Color::secondaryLabel(), 2);
                    const double linkH = std::min(38.0, std::max(17.0, measuredHeight(linkLabel, contentWidth - 28.0)));
                    linkLabel->setFrame({14.0, 42.0, contentWidth - 28.0, linkH});
                    resourceCard->addSubview(linkLabel);
                    const double cardH = 42.0 + linkH + 12.0;
                    resourceCard->setFrame({kSideMargin, cursor, contentWidth, cardH});
                    body->addSubview(resourceCard);
                    cursor += cardH + 8.0;
                }
            }
            cursor += 4.0;
            auto source = makeLabel("来源：LTX 内置目录（只读预览；下载与播放模块随 MOM 主工程移植）", 12.0, FontWeight::Regular, Color::secondaryLabel(), 0);
            source->setFrame({kSideMargin, cursor, contentWidth, 34.0});
            body->addSubview(source);
            cursor += measuredHeight(source, contentWidth) + 10.0;
        } else {
            const std::string &score = fields[1];
            const std::string &identifier = fields[3];
            const std::string &titleText = fields[4];
            const std::string &actors = fields[5];
            const std::string &date = fields[6];
            const std::string &maker = fields[7];
            const std::string &synopsis = fields[8];
            auto titleLabel = makeLabel(titleText.empty() ? code : titleText, 20.0, FontWeight::Bold, Color::label(), 0);
            const double titleH = std::max(26.0, measuredHeight(titleLabel, contentWidth));
            titleLabel->setFrame({kSideMargin, cursor, contentWidth, titleH});
            body->addSubview(titleLabel);
            cursor += titleH + 8.0;
            std::string meta = "番号 " + code;
            if (!score.empty()) {
                meta += " · " + score + " 分";
            }
            auto metaLabel = makeLabel(meta, 14.0, FontWeight::Medium, Color::secondaryLabel());
            metaLabel->setFrame({kSideMargin, cursor, contentWidth, 20.0});
            body->addSubview(metaLabel);
            cursor += 28.0;
            addInfoRow(body, width, cursor, "女优", actors);
            addInfoRow(body, width, cursor, "发行日期", date);
            addInfoRow(body, width, cursor, "片商", maker);
            addInfoRow(body, width, cursor, "番号 ID", identifier);
            if (!trim(synopsis).empty() && trim(synopsis) != trim(titleText)) {
                addInfoRow(body, width, cursor, "简介", synopsis);
            }
            auto source = makeLabel("来源：JavRanking 全站搜索索引（详情播放模块随 MOM 主工程移植）", 12.0, FontWeight::Regular, Color::secondaryLabel(), 0);
            source->setFrame({kSideMargin, cursor, width - kSideMargin * 2.0, 34.0});
            body->addSubview(source);
            cursor += measuredHeight(source, width - kSideMargin * 2.0) + 10.0;
        }

        cursor += std::max(24.0, bottomInset_ + 10.0);
        body->setFrame({0.0, 0.0, width, cursor});
        scroll->setContentSize({width, cursor});
        const double maxOffset = std::max(0.0, cursor - scrollHeight);
        scroll->setContentOffset({0.0, std::clamp(lastDetailScrollY_, 0.0, maxOffset)}, false);
    }
};

// ---------------------------------------------------------------------------------------------
// FlashRecognitionOverlay
// ---------------------------------------------------------------------------------------------

FlashRecognitionOverlay::FlashRecognitionOverlay(EventCallback emit)
    : impl_(std::make_unique<Impl>(this)) {
    impl_->emit_ = std::move(emit);
}

FlashRecognitionOverlay::~FlashRecognitionOverlay() = default;

void FlashRecognitionOverlay::prepare() {
    setBackgroundColor(uiui::Color());
    setHidden(true);
    setUserInteractionEnabled(false);
    impl_->prepareFeedback();
}

void FlashRecognitionOverlay::applyState(const std::string &payload) {
    impl_->parseState(payload);
}

void FlashRecognitionOverlay::setSearchInputText(const std::string &text) {
    impl_->setSearchInputText(text);
}

bool FlashRecognitionOverlay::handleBack() {
    return impl_->handleBack();
}

void FlashRecognitionOverlay::setInsets(double top, double bottom) {
    if (std::abs(impl_->topInset_ - top) < 0.25 && std::abs(impl_->bottomInset_ - bottom) < 0.25) {
        return;
    }
    impl_->topInset_ = std::max(0.0, top);
    impl_->bottomInset_ = std::max(0.0, bottom);
    impl_->dirty_ = true;
    setNeedsLayout();
}

void FlashRecognitionOverlay::setImage(const std::string &key, const std::vector<uint8_t> &bytes) {
    impl_->setImage(key, bytes);
}

void FlashRecognitionOverlay::clearImages() {
    impl_->clearAllImages();
}

void FlashRecognitionOverlay::layoutSubviews() {
    uiui::View::layoutSubviews();
    const auto size = bounds().size;
    if (!(size.width > 0.0) || !(size.height > 0.0)) {
        return;
    }
    if (!impl_->built_ || std::abs(size.width - impl_->builtWidth_) >= 0.5 ||
        std::abs(size.height - impl_->builtHeight_) >= 0.5) {
        impl_->scheduleRebuild();
    }
}

} // namespace momflash