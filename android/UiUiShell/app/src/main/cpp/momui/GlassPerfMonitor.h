//
//  Created by MOM on 2027/01/01.
//

#pragma once

#include "Rendering/FrameMetrics.h"
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <deque>
#include <iomanip>
#include <sstream>
#include <string>
#include <vector>

namespace momui::perf {

struct GlassTreeCounts {
    uint64_t glassLayerCount = 0;
    uint64_t nestedGlassCount = 0;
    uint64_t offscreenGlassSkipped = 0;
    // 第八十一轮：可见玻璃框（窗口坐标 x/y/w/h）与窗口尺寸，供 BackdropGroupBudget 运行期预算使用。
    std::vector<std::array<double, 4>> visibleGlassFrames;
    double windowWidth = 0.0;
    double windowHeight = 0.0;
};

struct GlassPerfSample {
    uint64_t frameSequence = 0;
    uint64_t backdropCaptures = 0;
    uint64_t backdropCapturePixels = 0;
    uint64_t blurPasses = 0;
    uint64_t blurPixels = 0;
    uint64_t offscreenGroups = 0;
    uint64_t offscreenPixels = 0;
    uint64_t filterApplications = 0;
    uint64_t drawCalls = 0;
    uint64_t renderEncoders = 0;
    uint64_t poolAllocatedBytes = 0;
    uint64_t poolPeakInUseBytes = 0;
    // View-tree counters: filled by GlassPerfSampler from the UiUi window tree; zero means
    // "not collected", never fabricated.
    uint64_t glassLayerCount = 0;
    uint64_t nestedGlassCount = 0;
    uint64_t offscreenGlassSkipped = 0;
    double frameTimeMS = 0.0;
    double encodeMS = 0.0;
    double gpuMS = 0.0;
};

struct GlassPerfBudget {
    double maxBackdropCaptureMpx = 8.0;
    uint64_t maxBackdropCaptures = 10;
    double maxFrameTimeMS = 16.7;
    double maxEncodeMS = 8.3;
    uint64_t maxRenderEncoders = 48;
    uint64_t maxPoolPeakInUseBytes = 256ull * 1024ull * 1024ull;
};

struct GlassPerfSummary {
    size_t samples = 0;
    double avgFrameTimeMS = 0.0;
    double p95FrameTimeMS = 0.0;
    double avgEncodeMS = 0.0;
    double p95EncodeMS = 0.0;
    double avgBackdropCaptureMpx = 0.0;
    double p95BackdropCaptureMpx = 0.0;
    double maxBackdropCaptureMpx = 0.0;
    double avgBackdropCaptures = 0.0;
    uint64_t maxBackdropCaptures = 0;
    uint64_t lateFrameCount = 0;
    double lateFrameRatio = 0.0;
    uint64_t maxPoolPeakInUseBytes = 0;
    double avgGlassLayers = 0.0;
    uint64_t totalOffscreenGlassSkipped = 0;
};

// Rolling performance window fed from IPR FrameMetrics plus UiUi view-tree glass counters
// supplied by GlassPerfSampler on each AndroidHost frame callback.
class GlassPerfMonitor {
    public:
    static constexpr size_t kWindowSize = 240;

    static GlassPerfMonitor &shared() {
        static GlassPerfMonitor monitor;
        return monitor;
    }

    void ingest(const GlassPerfSample &sample) {
        samples_.push_back(sample);
        while (samples_.size() > kWindowSize) {
            samples_.pop_front();
        }
    }

    void reset() {
        samples_.clear();
    }

    const std::deque<GlassPerfSample> &samples() const {
        return samples_;
    }

    GlassPerfSummary snapshot() const {
        GlassPerfSummary summary;
        const size_t n = samples_.size();
        summary.samples = n;
        if (n == 0) {
            return summary;
        }
        std::vector<double> frameTimes;
        std::vector<double> encodeTimes;
        std::vector<double> backdropMpx;
        frameTimes.reserve(n);
        encodeTimes.reserve(n);
        backdropMpx.reserve(n);
        double sumFrame = 0.0;
        double sumEncode = 0.0;
        double sumMpx = 0.0;
        double sumCaptures = 0.0;
        double sumGlassLayers = 0.0;
        for (const auto &sample : samples_) {
            frameTimes.push_back(sample.frameTimeMS);
            encodeTimes.push_back(sample.encodeMS);
            const double mpx = static_cast<double>(sample.backdropCapturePixels) / 1'000'000.0;
            backdropMpx.push_back(mpx);
            sumFrame += sample.frameTimeMS;
            sumEncode += sample.encodeMS;
            sumMpx += mpx;
            sumCaptures += static_cast<double>(sample.backdropCaptures);
            sumGlassLayers += static_cast<double>(sample.glassLayerCount);
            summary.maxBackdropCaptures = std::max(summary.maxBackdropCaptures, sample.backdropCaptures);
            summary.maxPoolPeakInUseBytes = std::max(summary.maxPoolPeakInUseBytes, sample.poolPeakInUseBytes);
            summary.totalOffscreenGlassSkipped += sample.offscreenGlassSkipped;
            if (sample.frameTimeMS > 16.7) {
                ++summary.lateFrameCount;
            }
        }
        const double count = static_cast<double>(n);
        summary.avgFrameTimeMS = sumFrame / count;
        summary.avgEncodeMS = sumEncode / count;
        summary.avgBackdropCaptureMpx = sumMpx / count;
        summary.avgBackdropCaptures = sumCaptures / count;
        summary.avgGlassLayers = sumGlassLayers / count;
        summary.p95FrameTimeMS = percentile95(frameTimes);
        summary.p95EncodeMS = percentile95(encodeTimes);
        summary.p95BackdropCaptureMpx = percentile95(backdropMpx);
        summary.maxBackdropCaptureMpx = *std::max_element(backdropMpx.begin(), backdropMpx.end());
        summary.lateFrameRatio = static_cast<double>(summary.lateFrameCount) / count;
        return summary;
    }

    bool exceedsBudget(const GlassPerfSample &sample, const GlassPerfBudget &budget, std::string *reason = nullptr) const {
        auto fail = [reason](const std::string &message) {
            if (reason) {
                *reason = message;
            }
            return true;
        };
        const double mpx = static_cast<double>(sample.backdropCapturePixels) / 1'000'000.0;
        if (mpx > budget.maxBackdropCaptureMpx) {
            std::ostringstream stream;
            stream << "backdrop capture " << std::fixed << std::setprecision(2) << mpx
                   << " Mpx > " << budget.maxBackdropCaptureMpx << " Mpx";
            return fail(stream.str());
        }
        if (sample.backdropCaptures > budget.maxBackdropCaptures) {
            return fail("backdrop captures " + std::to_string(sample.backdropCaptures) + " > " +
                        std::to_string(budget.maxBackdropCaptures));
        }
        if (sample.frameTimeMS > budget.maxFrameTimeMS) {
            std::ostringstream stream;
            stream << "frame " << std::fixed << std::setprecision(2) << sample.frameTimeMS
                   << " ms > " << budget.maxFrameTimeMS << " ms";
            return fail(stream.str());
        }
        if (sample.encodeMS > budget.maxEncodeMS) {
            std::ostringstream stream;
            stream << "encode " << std::fixed << std::setprecision(2) << sample.encodeMS
                   << " ms > " << budget.maxEncodeMS << " ms";
            return fail(stream.str());
        }
        if (sample.renderEncoders > budget.maxRenderEncoders) {
            return fail("render encoders " + std::to_string(sample.renderEncoders) + " > " +
                        std::to_string(budget.maxRenderEncoders));
        }
        if (sample.poolPeakInUseBytes > budget.maxPoolPeakInUseBytes) {
            return fail("pool peak in use " + std::to_string(sample.poolPeakInUseBytes) + " > " +
                        std::to_string(budget.maxPoolPeakInUseBytes));
        }
        return false;
    }

    static void applyTreeCounts(GlassPerfSample &sample, const GlassTreeCounts &counts) {
        sample.glassLayerCount = counts.glassLayerCount;
        sample.nestedGlassCount = counts.nestedGlassCount;
        sample.offscreenGlassSkipped = counts.offscreenGlassSkipped;
    }

    static GlassPerfSample fromFrameMetrics(const ipr::FrameMetrics &metrics) {
        GlassPerfSample sample;
        sample.frameSequence = metrics.sequence;
        sample.backdropCaptures = metrics.backdropCaptures;
        sample.backdropCapturePixels = metrics.backdropCapturePixels;
        const size_t backdropIndex = static_cast<size_t>(ipr::RenderPassReason::backdrop);
        if (backdropIndex < metrics.reasons.size()) {
            sample.blurPasses = metrics.reasons[backdropIndex].passes;
            sample.blurPixels = metrics.reasons[backdropIndex].validPixels;
        }
        sample.offscreenGroups = metrics.offscreenGroups;
        sample.offscreenPixels = metrics.offscreenPixels;
        sample.filterApplications = metrics.filterApplications;
        sample.drawCalls = metrics.draws.size();
        sample.renderEncoders = metrics.renderEncoders + metrics.blitEncoders + metrics.computeEncoders;
        sample.poolAllocatedBytes = metrics.poolAllocatedBytes;
        sample.poolPeakInUseBytes = metrics.poolPeakInUseBytes;
        sample.frameTimeMS = metrics.totalMS > 0.0 ? metrics.totalMS : metrics.encodeMS;
        sample.encodeMS = metrics.encodeMS;
        sample.gpuMS = metrics.gpuMS;
        return sample;
    }

    static std::string formatSummary(const GlassPerfSummary &summary) {
        std::ostringstream stream;
        stream << std::fixed << std::setprecision(2)
               << "samples=" << summary.samples
               << " frameAvg=" << summary.avgFrameTimeMS << "ms"
               << " frameP95=" << summary.p95FrameTimeMS << "ms"
               << " encodeAvg=" << summary.avgEncodeMS << "ms"
               << " encodeP95=" << summary.p95EncodeMS << "ms"
               << " captureAvg=" << summary.avgBackdropCaptures << "/" << summary.avgBackdropCaptureMpx << "Mpx"
               << " captureMax=" << summary.maxBackdropCaptures << "/" << summary.maxBackdropCaptureMpx << "Mpx"
               << " late=" << summary.lateFrameCount << "(" << (summary.lateFrameRatio * 100.0) << "%)"
               << " poolPeak=" << (static_cast<double>(summary.maxPoolPeakInUseBytes) / (1024.0 * 1024.0)) << "MiB"
               << " glassAvg=" << summary.avgGlassLayers
               << " skipped=" << summary.totalOffscreenGlassSkipped;
        return stream.str();
    }

    private:
    static double percentile95(std::vector<double> values) {
        if (values.empty()) {
            return 0.0;
        }
        std::sort(values.begin(), values.end());
        const size_t index = std::min(
            values.size() - 1,
            static_cast<size_t>(std::ceil(0.95 * static_cast<double>(values.size()))) - 1
        );
        return values[index];
    }

    GlassPerfMonitor() = default;
    std::deque<GlassPerfSample> samples_;
};

} // namespace momui::perf
