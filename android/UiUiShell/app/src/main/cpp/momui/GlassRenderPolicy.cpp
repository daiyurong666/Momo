#include "GlassEnvironment.h"
#include "GlassRenderPolicy.h"
#include "GlassPerfSampler.h"
#include <algorithm>
#include <chrono>
#include <cmath>
#include <sstream>

namespace momui {

namespace {
double area(Rect rect) {
    return std::max(0.0, rect.size.width) * std::max(0.0, rect.size.height);
}

Rect intersectRect(Rect a, Rect b) {
    const double x0 = std::max(a.origin.x, b.origin.x);
    const double y0 = std::max(a.origin.y, b.origin.y);
    const double x1 = std::min(a.origin.x + a.size.width, b.origin.x + b.size.width);
    const double y1 = std::min(a.origin.y + a.size.height, b.origin.y + b.size.height);
    return {x0, y0, std::max(0.0, x1 - x0), std::max(0.0, y1 - y0)};
}

Rect expandedRect(Rect a, double reach) {
    const double r = std::max(0.0, reach);
    return {a.origin.x - r, a.origin.y - r, a.size.width + r * 2.0, a.size.height + r * 2.0};
}
} // namespace

VisibleGlassResult resolveVisibleGlassRect(
    Rect glassFrame,
    Rect viewport,
    Rect parentClip,
    double blurReach,
    double alpha,
    bool hidden
) {
    VisibleGlassResult result;
    if (hidden || alpha <= 0.001) {
        result.skipped = true;
        result.reason = hidden ? "hidden" : "transparent";
        return result;
    }
    const Rect clipped = intersectRect(intersectRect(glassFrame, viewport), parentClip);
    if (clipped.size.width <= 0.0 || clipped.size.height <= 0.0) {
        result.skipped = true;
        result.reason = "offscreen";
        return result;
    }
    result.visible = true;
    result.captureRect = intersectRect(expandedRect(clipped, blurReach), viewport);
    return result;
}

double unionArea(const std::vector<Rect> &rects) {
    std::vector<Rect> valid;
    for (const auto &rect : rects) {
        if (rect.size.width > 0.0 && rect.size.height > 0.0) {
            valid.push_back(rect);
        }
    }
    if (valid.empty()) {
        return 0.0;
    }
    std::vector<double> xs;
    for (const auto &rect : valid) {
        xs.push_back(rect.origin.x);
        xs.push_back(rect.origin.x + rect.size.width);
    }
    std::sort(xs.begin(), xs.end());
    xs.erase(std::unique(xs.begin(), xs.end()), xs.end());
    double total = 0.0;
    for (size_t i = 0; i + 1 < xs.size(); ++i) {
        const double x0 = xs[i];
        const double x1 = xs[i + 1];
        if (x1 <= x0) {
            continue;
        }
        std::vector<std::pair<double, double>> spans;
        for (const auto &rect : valid) {
            if (rect.origin.x <= x0 && rect.origin.x + rect.size.width >= x1) {
                spans.emplace_back(rect.origin.y, rect.origin.y + rect.size.height);
            }
        }
        std::sort(spans.begin(), spans.end());
        double covered = 0.0;
        double start = 0.0;
        double end = 0.0;
        bool open = false;
        for (const auto &span : spans) {
            if (!open) {
                start = span.first;
                end = span.second;
                open = true;
            } else if (span.first <= end) {
                end = std::max(end, span.second);
            } else {
                covered += end - start;
                start = span.first;
                end = span.second;
            }
        }
        if (open) {
            covered += end - start;
        }
        total += covered * (x1 - x0);
    }
    return total;
}

void clipRectsTo(Rect viewport, Rect parentClip, double blurReach, std::vector<Rect> &rects) {
    std::vector<Rect> clipped;
    clipped.reserve(rects.size());
    for (const auto &rect : rects) {
        const auto visible = resolveVisibleGlassRect(rect, viewport, parentClip, blurReach);
        if (visible.visible) {
            clipped.push_back(visible.captureRect);
        }
    }
    rects.swap(clipped);
}

void BackdropGroupBudget::setLimits(double maxMpx, double maxScreenMultiple) {
    maxMpx_ = std::max(0.0, maxMpx);
    screenMultiple_ = std::max(0.0, maxScreenMultiple);
}

BackdropGroupBudgetDecision BackdropGroupBudget::evaluate(
    const std::vector<Rect> &glassFrames,
    double screenWidth,
    double screenHeight
) const {
    BackdropGroupBudgetDecision decision;
    const double unionPx = unionArea(glassFrames);
    decision.unionMpx = unionPx / 1'000'000.0;
    const double screenPx = std::max(0.0, screenWidth) * std::max(0.0, screenHeight);
    const double allowedPx = std::min(maxMpx_ * 1'000'000.0, screenPx * screenMultiple_);
    decision.allowedMpx = allowedPx / 1'000'000.0;
    if (unionPx > allowedPx && allowedPx > 0.0) {
        decision.exceeds = true;
        decision.shouldSplit = true;
        std::ostringstream stream;
        stream << "backdrop group union " << decision.unionMpx << " Mpx > " << decision.allowedMpx << " Mpx";
        decision.reason = stream.str();
    }
    return decision;
}

bool NestedGlassAudit::isNestedGlassViolation(bool parentIsGlass, bool childIsGlass) {
    return parentIsGlass && childIsGlass;
}

size_t NestedGlassAudit::countViolations(const std::shared_ptr<uiui::View> &root) {
    if (!root) {
        return 0;
    }
    size_t count = 0;
    struct Frame {
        std::shared_ptr<uiui::View> view;
        bool parentGlass;
    };
    std::vector<Frame> stack;
    stack.push_back({root, false});
    while (!stack.empty()) {
        Frame frame = stack.back();
        stack.pop_back();
        if (!frame.view) {
            continue;
        }
        bool glass = false;
        if (auto effectView = std::dynamic_pointer_cast<uiui::VisualEffectView>(frame.view)) {
            glass = perf::isGlassEffectView(*effectView);
        }
        if (isNestedGlassViolation(frame.parentGlass, glass)) {
            ++count;
        }
        for (const auto &child : frame.view->subviews()) {
            stack.push_back({child, glass});
        }
    }
    return count;
}

void DirtyRegionTracker::markDirty(Rect rect) {
    if (rect.size.width > 0.0 && rect.size.height > 0.0) {
        dirty_.push_back(rect);
    }
}

void DirtyRegionTracker::clear() {
    dirty_.clear();
}

size_t DirtyRegionTracker::coalesce(size_t maxRegions) {
    if (maxRegions == 0 || dirty_.empty()) {
        return 0;
    }
    std::vector<Rect> result;
    std::vector<bool> used(dirty_.size(), false);
    for (size_t i = 0; i < dirty_.size(); ++i) {
        if (used[i]) {
            continue;
        }
        Rect merged = dirty_[i];
        used[i] = true;
        bool changed = true;
        while (changed) {
            changed = false;
            for (size_t j = 0; j < dirty_.size(); ++j) {
                if (used[j]) {
                    continue;
                }
                const Rect candidate = dirty_[j];
                const bool overlapsX = candidate.origin.x <= merged.origin.x + merged.size.width &&
                                        candidate.origin.x + candidate.size.width >= merged.origin.x;
                const bool overlapsY = candidate.origin.y <= merged.origin.y + merged.size.height &&
                                        candidate.origin.y + candidate.size.height >= merged.origin.y;
                if (overlapsX && overlapsY) {
                    const double x0 = std::min(merged.origin.x, candidate.origin.x);
                    const double y0 = std::min(merged.origin.y, candidate.origin.y);
                    const double x1 = std::max(merged.origin.x + merged.size.width, candidate.origin.x + candidate.size.width);
                    const double y1 = std::max(merged.origin.y + merged.size.height, candidate.origin.y + candidate.size.height);
                    merged = {x0, y0, x1 - x0, y1 - y0};
                    used[j] = true;
                    changed = true;
                }
            }
        }
        result.push_back(merged);
    }
    if (result.size() > maxRegions) {
        double x0 = result[0].origin.x;
        double y0 = result[0].origin.y;
        double x1 = x0 + result[0].size.width;
        double y1 = y0 + result[0].size.height;
        for (const auto &rect : result) {
            x0 = std::min(x0, rect.origin.x);
            y0 = std::min(y0, rect.origin.y);
            x1 = std::max(x1, rect.origin.x + rect.size.width);
            y1 = std::max(y1, rect.origin.y + rect.size.height);
        }
        result.assign({Rect{x0, y0, x1 - x0, y1 - y0}});
    }
    dirty_.swap(result);
    return dirty_.size();
}

BlurTextureCache::BlurTextureCache(size_t maxEntries) : maxEntries_(std::max<size_t>(1, maxEntries)) {}

bool BlurTextureCache::acquire(const BlurTextureKey &key) {
    auto it = std::find(entries_.begin(), entries_.end(), key);
    if (it != entries_.end()) {
        ++hits_;
        touch(key);
        return true;
    }
    ++misses_;
    entries_.push_back(key);
    evictIfNeeded();
    return false;
}

void BlurTextureCache::touch(const BlurTextureKey &key) {
    auto it = std::find(entries_.begin(), entries_.end(), key);
    if (it == entries_.end()) {
        return;
    }
    entries_.erase(it);
    entries_.push_back(key);
}

void BlurTextureCache::invalidateAll() {
    entries_.clear();
}

void BlurTextureCache::setMaxEntries(size_t entries) {
    maxEntries_ = std::max<size_t>(1, entries);
    evictIfNeeded();
}

void BlurTextureCache::evictIfNeeded() {
    while (entries_.size() > maxEntries_) {
        entries_.erase(entries_.begin());
    }
}

GlassRenderScheduler &GlassRenderScheduler::shared() {
    static GlassRenderScheduler scheduler;
    return scheduler;
}

void GlassRenderScheduler::setPageBudget(GlassPageBudget budget) {
    budget_ = budget;
}

void GlassRenderScheduler::beginScroll() {
    scrolling_ = true;
    GlassEnvironment::shared().setScrollActive(true);
}

void GlassRenderScheduler::endScroll() {
    scrolling_ = false;
    lastScrollActivitySeconds_ = -1.0;
    GlassEnvironment::shared().setScrollActive(false);
}

void GlassRenderScheduler::noteScrollActivity() {
    const double now = std::chrono::duration<double>(
        std::chrono::steady_clock::now().time_since_epoch()
    ).count();
    lastScrollActivitySeconds_ = now;
    if (!scrolling_) {
        beginScroll();
    }
}

void GlassRenderScheduler::tickScrollIdle() {
    if (!scrolling_ || lastScrollActivitySeconds_ < 0.0) {
        return;
    }
    const double now = std::chrono::duration<double>(
        std::chrono::steady_clock::now().time_since_epoch()
    ).count();
    if (now - lastScrollActivitySeconds_ >= kScrollIdleTimeout) {
        endScroll();
    }
}

bool GlassRenderScheduler::shouldAnimateAmbientBackground() const {
    return dynamicBackgroundEnabled_ && !scrolling_;
}

namespace {
double schedulerNowSeconds() {
    return std::chrono::duration<double>(
        std::chrono::steady_clock::now().time_since_epoch()
    ).count();
}
} // namespace

void GlassRenderScheduler::noteBudgetOutcome(const GlassBudgetReport &report, double frameTimeMs) {
    const double now = schedulerNowSeconds();
    const bool slowFrame = std::isfinite(frameTimeMs) && frameTimeMs > 20.0;
    if (!report.passed || slowFrame) {
        healthyBudgetStreak_ = 0;
        budgetFailureStreak_ = std::min(60, budgetFailureStreak_ + 1);
        const bool sustained = budgetFailureStreak_ >= 2 || (std::isfinite(frameTimeMs) && frameTimeMs > 32.0);
        if (sustained && now >= ambientThrottleUntilSeconds_) {
            ++ambientThrottleEpisodes_;
        }
        if (sustained) {
            ambientThrottleUntilSeconds_ = std::max(ambientThrottleUntilSeconds_, now + 6.0);
        }
        return;
    }
    budgetFailureStreak_ = 0;
    if (now < ambientThrottleUntilSeconds_) {
        ++healthyBudgetStreak_;
        if (healthyBudgetStreak_ >= 45) {
            ambientThrottleUntilSeconds_ = now;
            healthyBudgetStreak_ = 0;
        }
    } else {
        healthyBudgetStreak_ = 0;
    }
}

bool GlassRenderScheduler::ambientThrottled() const {
    return ambientThrottleUntilSeconds_ > 0.0 && schedulerNowSeconds() < ambientThrottleUntilSeconds_;
}

double GlassRenderScheduler::ambientFrameIntervalSeconds() const {
    return ambientThrottled() ? (1.0 / 12.0) : (1.0 / 30.0);
}

uint64_t GlassRenderScheduler::ambientThrottleEpisodes() const {
    return ambientThrottleEpisodes_;
}

void GlassRenderScheduler::setDynamicBackgroundEnabled(bool enabled) {
    dynamicBackgroundEnabled_ = enabled;
}

GlassBudgetReport GlassRenderScheduler::evaluate(const perf::GlassPerfSummary &summary) const {
    GlassBudgetReport report;
    auto fail = [&report](const std::string &message) {
        report.passed = false;
        report.violations.push_back(message);
    };
    if (summary.maxBackdropCaptureMpx > budget_.maxBackdropCaptureMpx) {
        fail("backdrop capture Mpx exceeded");
    }
    if (summary.maxBackdropCaptures > budget_.maxBackdropCaptures) {
        fail("backdrop captures exceeded");
    }
    if (summary.avgGlassLayers > static_cast<double>(budget_.maxGlassLayers)) {
        fail("glass layer count exceeded");
    }
    if (summary.lateFrameRatio > budget_.maxLateFrameRatio) {
        fail("late frame ratio exceeded");
    }
    if (summary.maxPoolPeakInUseBytes > budget_.maxPoolPeakBytes) {
        fail("pool peak memory exceeded");
    }
    return report;
}

GlassBudgetReport GlassRenderScheduler::evaluateSample(const perf::GlassPerfSample &sample) const {
    GlassBudgetReport report;
    auto fail = [&report](const std::string &message) {
        report.passed = false;
        report.violations.push_back(message);
    };
    const double mpx = static_cast<double>(sample.backdropCapturePixels) / 1'000'000.0;
    if (mpx > budget_.maxBackdropCaptureMpx) {
        fail("sample backdrop capture Mpx exceeded");
    }
    if (sample.backdropCaptures > budget_.maxBackdropCaptures) {
        fail("sample backdrop captures exceeded");
    }
    if (sample.drawCalls > budget_.maxDrawCalls) {
        fail("sample draw calls exceeded");
    }
    if (sample.renderEncoders > budget_.maxEncoders) {
        fail("sample render encoders exceeded");
    }
    if (sample.poolPeakInUseBytes > budget_.maxPoolPeakBytes) {
        fail("sample pool peak memory exceeded");
    }
    if (sample.glassLayerCount > budget_.maxGlassLayers) {
        fail("sample glass layers exceeded");
    }
    return report;
}

bool GlassRenderScheduler::beginFrame(uint64_t frameSequence) {
    if (frameOpen_) {
        return false;
    }
    frameOpen_ = true;
    currentFrame_ = frameSequence;
    submissions_.clear();
    return true;
}

bool GlassRenderScheduler::appendGlassSubmission(const std::string &identifier) {
    if (!frameOpen_ || identifier.empty()) {
        return false;
    }
    submissions_.push_back(identifier);
    return true;
}

std::vector<std::string> GlassRenderScheduler::endFrame() {
    frameOpen_ = false;
    auto result = std::move(submissions_);
    submissions_.clear();
    return result;
}

void GlassRenderScheduler::resetStatistics() {
    perf::GlassPerfMonitor::shared().reset();
    submissions_.clear();
    frameOpen_ = false;
}

} // namespace momui
