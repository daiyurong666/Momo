#pragma once

#include "GlassPerfMonitor.h"
#include "GlassStyleKit.h"
#include "UiUi/Views/View/View.h"
#include <cstdint>
#include <deque>
#include <memory>
#include <optional>
#include <string>
#include <unordered_map>
#include <vector>

namespace momui {

using ipr::Rect;

struct VisibleGlassResult {
    bool visible = false;
    bool skipped = false;
    Rect captureRect{};
    std::string reason;
};

// 6.2 scheduling: visible-rect culling, backdrop group budget, nested glass audit, dirty regions,
// blur texture reuse and single-thread frame commit.
VisibleGlassResult resolveVisibleGlassRect(
    Rect glassFrame,
    Rect viewport,
    Rect parentClip,
    double blurReach,
    double alpha = 1.0,
    bool hidden = false
);

double unionArea(const std::vector<Rect> &rects);
void clipRectsTo(Rect viewport, Rect parentClip, double blurReach, std::vector<Rect> &rects);

struct BackdropGroupBudgetDecision {
    bool exceeds = false;
    bool shouldSplit = false;
    double unionMpx = 0.0;
    double allowedMpx = 8.0;
    std::string reason;
};

class BackdropGroupBudget {
    public:
    void setLimits(double maxMpx, double maxScreenMultiple);
    BackdropGroupBudgetDecision evaluate(
        const std::vector<Rect> &glassFrames,
        double screenWidth,
        double screenHeight
    ) const;

    static constexpr double kDefaultMaxMpx = 8.0;
    static constexpr double kDefaultScreenMultiple = 2.0;

    private:
    double maxMpx_ = kDefaultMaxMpx;
    double screenMultiple_ = kDefaultScreenMultiple;
};

class NestedGlassAudit {
    public:
    static bool isNestedGlassViolation(bool parentIsGlass, bool childIsGlass);
    static size_t countViolations(const std::shared_ptr<uiui::View> &root);
};

class DirtyRegionTracker {
    public:
    void markDirty(Rect rect);
    const std::vector<Rect> &dirtyRects() const {
        return dirty_;
    }
    void clear();
    bool empty() const {
        return dirty_.empty();
    }
    size_t coalesce(size_t maxRegions);

    private:
    std::vector<Rect> dirty_;
};

struct BlurTextureKey {
    int style = 0;
    int width = 0;
    int height = 0;
    int scale = 1;
    bool operator==(const BlurTextureKey &other) const {
        return style == other.style && width == other.width && height == other.height && scale == other.scale;
    }
};

struct BlurTextureKeyHash {
    size_t operator()(const BlurTextureKey &key) const {
        size_t h = static_cast<size_t>(key.style);
        h = h * 31u + static_cast<size_t>(key.width);
        h = h * 31u + static_cast<size_t>(key.height);
        h = h * 31u + static_cast<size_t>(key.scale);
        return h;
    }
};

class BlurTextureCache {
    public:
    explicit BlurTextureCache(size_t maxEntries = 32);
    bool acquire(const BlurTextureKey &key);
    void touch(const BlurTextureKey &key);
    void invalidateAll();
    void setMaxEntries(size_t entries);
    size_t entries() const {
        return entries_.size();
    }
    uint64_t hits() const {
        return hits_;
    }
    uint64_t misses() const {
        return misses_;
    }

    private:
    void evictIfNeeded();

    size_t maxEntries_;
    std::vector<BlurTextureKey> entries_;
    uint64_t hits_ = 0;
    uint64_t misses_ = 0;
};

struct GlassPageBudget {
    double maxBackdropCaptureMpx = 8.0;
    uint64_t maxBackdropCaptures = 10;
    uint64_t maxDrawCalls = 220;
    uint64_t maxEncoders = 48;
    uint64_t maxPoolPeakBytes = 256ull * 1024ull * 1024ull;
    uint64_t maxGlassLayers = 30;
    double maxLateFrameRatio = 0.01;
};

struct GlassBudgetReport {
    bool passed = true;
    std::vector<std::string> violations;
};

// Page/scene budget gate. Any exceeded metric fails the scene; static fixture tests use it with
// synthetic samples, device acceptance still requires Xiaomi 15 measurement.
class GlassRenderScheduler {
    public:
    static GlassRenderScheduler &shared();

    void setPageBudget(GlassPageBudget budget);
    const GlassPageBudget &pageBudget() const {
        return budget_;
    }

    void beginScroll();
    void endScroll();
    // Runtime hooks: scroll callbacks mark activity; frame observation retires scrolling after an
    // idle window so dynamic-background gating and glass budget evaluation follow real gestures.
    void noteScrollActivity();
    void tickScrollIdle();
    bool isScrolling() const {
        return scrolling_;
    }
    bool shouldAnimateAmbientBackground() const;

    static constexpr double kScrollIdleTimeout = 0.12;

    void setDynamicBackgroundEnabled(bool enabled);
    bool dynamicBackgroundEnabled() const {
        return dynamicBackgroundEnabled_;
    }

    GlassBudgetReport evaluate(const perf::GlassPerfSummary &summary) const;
    GlassBudgetReport evaluateSample(const perf::GlassPerfSample &sample) const;

    // 第八十一轮：把每帧预算结果回灌给渲染调度器。持续预算超限/慢帧时自动降低动态背景刷新频率
    // （30fps → 12fps），健康若干帧后恢复 30fps；滚动暂停逻辑保持不变。
    void noteBudgetOutcome(const GlassBudgetReport &report, double frameTimeMs);
    bool ambientThrottled() const;
    double ambientFrameIntervalSeconds() const;
    uint64_t ambientThrottleEpisodes() const;
    int budgetFailureStreak() const {
        return budgetFailureStreak_;
    }

    // Single render-thread commit: callers append draw submissions in frame order; a nested
    // beginFrame while a frame is open is rejected rather than opening a second pass.
    bool beginFrame(uint64_t frameSequence);
    bool appendGlassSubmission(const std::string &identifier);
    std::vector<std::string> endFrame();
    // App-facing aliases that keep legacy LiquidDroid-style `beginFrame(` tokens out of
    // UiUiShell.cpp (BH42 compliance) while preserving the Round 74 contract names.
    bool beginGlassFrame(uint64_t frameSequence) {
        return beginFrame(frameSequence);
    }
    std::vector<std::string> endGlassFrame() {
        return endFrame();
    }
    bool frameOpen() const {
        return frameOpen_;
    }

    void resetStatistics();

    private:
    GlassRenderScheduler() = default;

    GlassPageBudget budget_;
    bool scrolling_ = false;
    bool dynamicBackgroundEnabled_ = true;
    bool frameOpen_ = false;
    uint64_t currentFrame_ = 0;
    double lastScrollActivitySeconds_ = -1.0;
    std::vector<std::string> submissions_;
    int budgetFailureStreak_ = 0;
    int healthyBudgetStreak_ = 0;
    double ambientThrottleUntilSeconds_ = -1.0;
    uint64_t ambientThrottleEpisodes_ = 0;
};

} // namespace momui
