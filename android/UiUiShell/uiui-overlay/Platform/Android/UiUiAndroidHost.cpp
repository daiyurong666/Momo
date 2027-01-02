//
//  Created by ktiays on 2026/11/18.
//  Copyright (c) 2026 ktiays. All rights reserved.
//

#include "Platform/Android/include/UiUiAndroidHost.h"
#include "Platform/Internal/FrameTargetClock.h"
#include "Android/Diagnostics.h"
#include "Diagnostics/Diagnostics.h"
#include "UiUi/Application/Application.h"
#include "UiUi/Controllers/NavigationController/NavigationController.h"
#include "UiUi/Controllers/SplitViewController/SplitViewController.h"
#include "UiUi/Events/EventDispatcher.h"
#include "UiUi/Events/InputEvents.h"
#include "UiUi/Feedback/FeedbackGenerator/FeedbackPerformer.h"
#include "Vulkan/Device.h"
#include "Vulkan/LayerRenderer.h"
#include "Vulkan/RenderOutput.h"
#include <android/log.h>
#include <sys/system_properties.h>
#include <time.h>
#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <string>
#include <exception>
#include <mutex>
#include <variant>
#include <vector>

namespace uiui {

namespace {

constexpr const char *kLogCategory = "UiUiAndroid";

enum AndroidHapticKind : int {
    HapticImpactLight = 0,
    HapticImpactMedium = 1,
    HapticImpactHeavy = 2,
    HapticImpactSoft = 3,
    HapticImpactRigid = 4,
    HapticSelection = 5,
    HapticNotificationSuccess = 6,
    HapticNotificationWarning = 7,
    HapticNotificationError = 8,
    HapticPressDown = 9,
    HapticPressUp = 10,
};

class AndroidFeedbackPerformer final : public FeedbackPerformer {
    public:
    AndroidFeedbackPerformer(
        FeedbackGeneratorConfiguration configuration, std::function<void(int, double)> invoke
    )
        : configuration_(std::move(configuration)), invoke_(std::move(invoke)) {}

    void prepare() override {}

    void activate() override {}

    void deactivate() override {}

    void perform(const Feedback &feedback) override {
        if (!invoke_) {
            return;
        }
        std::visit([this](const auto &occurrence) { dispatch(occurrence); }, feedback.occurrence);
    }

    private:
    void dispatch(const Feedback::Impact &impact) {
        int kind = HapticImpactMedium;
        if (const auto *config =
                std::get_if<FeedbackGeneratorConfiguration::Impact>(&configuration_.generator)) {
            switch (config->style) {
                case ImpactFeedbackStyle::Light:
                    kind = HapticImpactLight;
                    break;
                case ImpactFeedbackStyle::Medium:
                    kind = HapticImpactMedium;
                    break;
                case ImpactFeedbackStyle::Heavy:
                    kind = HapticImpactHeavy;
                    break;
                case ImpactFeedbackStyle::Soft:
                    kind = HapticImpactSoft;
                    break;
                case ImpactFeedbackStyle::Rigid:
                    kind = HapticImpactRigid;
                    break;
            }
        }
        invoke_(kind, std::clamp(impact.intensity, 0.0, 1.0));
    }

    void dispatch(const Feedback::SelectionChange &) {
        invoke_(HapticSelection, 1.0);
    }

    void dispatch(const Feedback::Alignment &) {
        invoke_(HapticSelection, 0.8);
    }

    void dispatch(const Feedback::PathCompletion &) {
        invoke_(HapticNotificationSuccess, 1.0);
    }

    void dispatch(const Feedback::Notification &notification) {
        switch (notification.type) {
            case NotificationFeedbackType::Success:
                invoke_(HapticNotificationSuccess, 1.0);
                break;
            case NotificationFeedbackType::Warning:
                invoke_(HapticNotificationWarning, 1.0);
                break;
            case NotificationFeedbackType::Error:
                invoke_(HapticNotificationError, 1.0);
                break;
        }
    }

    void dispatch(const Feedback::PressedDown &) {
        invoke_(HapticPressDown, 1.0);
    }

    void dispatch(const Feedback::PressedUp &) {
        invoke_(HapticPressUp, 1.0);
    }

    FeedbackGeneratorConfiguration configuration_;
    std::function<void(int, double)> invoke_;
};

void installAndroidDiagnosticsOnce() {
    static std::once_flag once;
    std::call_once(once, [] { ipr::android::installDiagnosticSink(); });
}

bool androidFrameLogEnabled() {
    char value[PROP_VALUE_MAX] = {};
    const int length = __system_property_get("debug.uiui.frame_log", value);
    return length > 0 && value[0] == '1';
}

constexpr size_t kPerfCauseCount = 16;
const char *perfCauseName(size_t index) {
    static constexpr const char *kNames[kPerfCauseCount] = {
        "UNKNOWN",
        "MAIN_THREAD_GAP",
        "GPU_BACKPRESSURE_ACQUIRE",
        "PRESENT_WAIT",
        "SUBMIT_WAIT",
        "UI_UPDATE_LAYOUT",
        "GLASS_BACKDROP",
        "GLASS_SDF_FIELD",
        "GLASS_FILTER",
        "SCENE_ANALYSIS",
        "RESOURCE_ATLAS",
        "COMPOSE_DRAW",
        "FINAL_ENCODE",
        "RENDER_CPU",
        "VSYNC_PACING",
        "IDLE_GAP",
    };
    return index < kPerfCauseCount ? kNames[index] : kNames[0];
}

void reportPerfLine(const char *line) {
    ipr::reportDiagnostic(ipr::DiagnosticLevel::Error, "Perf", std::string_view(line));
}

} // namespace

double AndroidHost::monotonicTimeSeconds() {
    struct timespec spec{};
    clock_gettime(CLOCK_MONOTONIC, &spec);
    return static_cast<double>(spec.tv_sec) + static_cast<double>(spec.tv_nsec) * 1e-9;
}

struct AndroidHost::State {
    Options options;
    std::shared_ptr<WindowScene> windowScene;
    std::shared_ptr<Window> contentWindow;
    std::shared_ptr<ViewController> rootViewController;
    std::shared_ptr<View> rootView;

    std::shared_ptr<ipr::vulkan::Device> device;
    std::shared_ptr<ipr::vulkan::WindowOutput> output;
    std::unique_ptr<ipr::vulkan::LayerRenderer> renderer;

    std::function<void()> wakeCallback;
    std::function<void(StatusBarStyle)> statusBarStyleCallback;
    std::function<void(bool)> homeIndicatorAutoHiddenCallback;
    std::function<void(int, double)> hapticCallback;
    std::function<void(const ipr::FrameMetrics &)> frameMetricsObserver;

    double displayScale = 2.625;
    bool systemDarkMode = false;
    bool rightToLeft = false;
    EdgeInsets safeAreaInsets{};
    double displayCornerRadius = 0.0;
    int pixelWidth = 0;
    int pixelHeight = 0;
    double pointWidth = 0.0;
    double pointHeight = 0.0;

    detail::FrameTargetClock frameClock;
    // preferredRefreshHz = the panel rate Android is currently running at (never forced above it);
    // effectiveRefreshHz = adaptive render target, stepping down a fallback ladder when sustained
    // slow frames show this device cannot carry the panel rate with UiUi liquid glass.
    double preferredRefreshHz = 60.0;
    double effectiveRefreshHz = 60.0;
    std::vector<double> refreshFallbackRates;
    int perfSlowStreak = 0;
    int perfHealthyStreak = 0;
    double perfLastAdaptLogTime = -1.0;
    double adaptiveNextRenderTime = 0.0;
    double lastInputTime = 0.0;
    bool frameScheduled = false;
    bool frameLogEnabled = false;
    uint32_t frameLogCheckCounter = 0;
    VkFormat preparedFormat = VK_FORMAT_UNDEFINED;

    // 常开性能诊断（不依赖系统属性，热路径无分配、无文件 IO）：
    // 仅做时间戳与现有 FrameMetrics 计数汇总，慢帧逐条、每 2 秒一条 SUMMARY 通过 IPR 诊断 sink 落 render.log。
    bool hasLastTick = false;
    bool continuousFrame = false;
    double lastTickTime = 0.0;
    double lastPointerInputTime = -1.0;
    double lastPointerSlowLogTime = -1.0;
    double perfWindowStart = 0.0;
    uint64_t perfWindowFrames = 0;
    uint64_t perfWindowRendered = 0;
    uint64_t perfWindowSlow = 0;
    uint64_t perfWindowDropped = 0;
    uint64_t perfWindowInput = 0;
    uint64_t perfWindowGpu = 0;
    double perfSumTick = 0.0;
    double perfSumUpdate = 0.0;
    double perfSumLayout = 0.0;
    double perfSumRender = 0.0;
    double perfSumAnalysis = 0.0;
    double perfSumAnaGeo = 0.0;
    double perfSumAnaCmp = 0.0;
    double perfSumAnaCull = 0.0;
    double perfSumAnaSdf = 0.0;
    double perfSumAnaBd = 0.0;
    double perfSumAcquire = 0.0;
    double perfSumSubmit = 0.0;
    double perfSumPresent = 0.0;
    double perfSumGpu = 0.0;
    double perfMaxTick = 0.0;
    double perfMaxUpdate = 0.0;
    double perfMaxLayout = 0.0;
    double perfMaxRender = 0.0;
    double perfMaxAcquire = 0.0;
    double perfMaxPresent = 0.0;
    double perfMaxGpu = 0.0;
    uint64_t perfWindowBackdrops = 0;
    uint64_t perfWindowSdfHits = 0;
    uint64_t perfWindowSdfStores = 0;
    uint64_t perfWindowSdfUnstored = 0;
    uint64_t perfWindowFields = 0;
    uint64_t perfWindowFilters = 0;
    uint64_t perfWindowCorners = 0;
    uint64_t perfWindowDraws = 0;
    double perfLastSlowLogTime = -1.0;
    uint64_t perfSuppressedSlow = 0;
    std::array<uint64_t, 16> perfCauseCounts{};
    std::atomic<double> lastGpuMS{0.0};
    std::atomic<double> lastCompletionLatencyMS{0.0};
    std::atomic<int> lastGpuAvailable{0};
    std::atomic<uint64_t> lastGpuSequence{0};

    struct ActiveContact {
        int pointerId = 0;
        TouchContact contact;
    };

    std::vector<ActiveContact> contacts;
    // 第八十一轮：帧/触摸异常隔离与限流，避免单次异常演变为每 8ms 刷屏的死循环。
    int consecutiveTickFailures = 0;
    double lastTickFailureLogTime = -1.0;
    double tickFailureBackoffUntil = 0.0;
    uint64_t suppressedTickFailures = 0;
    double lastTouchFailureLogTime = -1.0;
    uint64_t suppressedTouchFailures = 0;
    double lastFailureRecoveryLogTime = -1.0;
    uint64_t nextIdentifier = 0;
    EventButtonMask buttons = EventButtonMask::None;
    KeyModifierFlags modifiers = KeyModifierFlags::None;

    void wake() {
        if (!frameScheduled && wakeCallback) {
            frameScheduled = true;
            wakeCallback();
        }
    }

    UserInterfaceStyle effectiveAppearance() const {
        if (options.appearanceOverride) {
            return *options.appearanceOverride;
        }
        return systemDarkMode ? UserInterfaceStyle::Dark : UserInterfaceStyle::Light;
    }

    void applyTraits() {
        TraitCollection traits;
        traits.userInterfaceStyle = effectiveAppearance();
        traits.userInterfaceLevel = UserInterfaceLevel::Base;
        traits.accessibilityContrast = AccessibilityContrast::Normal;
        traits.displayScale = displayScale > 0.0 ? displayScale : 1.0;

        const double width = pointWidth > 0.0 ? pointWidth : 393.0;
        const double height = pointHeight > 0.0 ? pointHeight : 852.0;
        const double shortestSide = std::min(width, height);
        const bool isPad = shortestSide >= 600.0;

        traits.userInterfaceIdiom = isPad ? UserInterfaceIdiom::Pad : UserInterfaceIdiom::Phone;
        traits.horizontalSizeClass =
            (isPad && width >= 700.0) ? UserInterfaceSizeClass::Regular : UserInterfaceSizeClass::Compact;
        traits.verticalSizeClass =
            (!isPad && height < 500.0) ? UserInterfaceSizeClass::Compact : UserInterfaceSizeClass::Regular;
        traits.preferredContentSizeCategory = ContentSizeCategory::Large;
        traits.legibilityWeight = LegibilityWeight::Regular;
        traits.layoutDirection = rightToLeft ? TraitEnvironmentLayoutDirection::RightToLeft
                                             : TraitEnvironmentLayoutDirection::LeftToRight;

        try {
            Application::setBaseFallbackTraitCollection(traits);
            windowScene->setTraitCollection(traits);
        } catch (const std::exception &error) {
            IPR_REPORT_ERROR(kLogCategory, "Trait update failed: ", error.what());
        }
    }

    void applyGeometry() {
        if (pixelWidth <= 0 || pixelHeight <= 0 || displayScale <= 0.0) {
            return;
        }
        const double newPointWidth = static_cast<double>(pixelWidth) / displayScale;
        const double newPointHeight = static_cast<double>(pixelHeight) / displayScale;
        const bool changed =
            std::abs(newPointWidth - pointWidth) > 1e-4 || std::abs(newPointHeight - pointHeight) > 1e-4;
        pointWidth = newPointWidth;
        pointHeight = newPointHeight;
        if (renderer) {
            renderer->setRenderScale(displayScale);
            renderer->setNeedsRedraw();
        }
        if (changed) {
            const ipr::Rect bounds{0.0, 0.0, pointWidth, pointHeight};
            try {
                if (rootView) {
                    rootView->setFrame(bounds);
                }
                contentWindow->setFrame(bounds);
                windowScene->setBounds(bounds);
                applyTraits();
                windowScene->setDisplayCorners(std::max(0.0, displayCornerRadius), bounds);
            } catch (const std::exception &error) {
                IPR_REPORT_ERROR(kLogCategory, "Geometry update failed: ", error.what());
            }
        }
    }

    double normalizeEventTime(double eventTimeSeconds) {
        const double now = AndroidHost::monotonicTimeSeconds();
        const double chosen = (std::isfinite(eventTimeSeconds) && eventTimeSeconds > 0.0 &&
                               eventTimeSeconds <= now + 0.05 && eventTimeSeconds > now - 2.0)
                                  ? eventTimeSeconds
                                  : now;
        lastInputTime = std::max(lastInputTime, chosen);
        return lastInputTime;
    }

    ActiveContact *findContact(int pointerId) {
        for (auto &entry : contacts) {
            if (entry.pointerId == pointerId) {
                return &entry;
            }
        }
        return nullptr;
    }

    void reportStatusBarStyle() {
        if (statusBarStyleCallback && windowScene) {
            statusBarStyleCallback(windowScene->preferredStatusBarStyle());
        }
    }

    void reportHomeIndicatorAutoHidden() {
        if (homeIndicatorAutoHiddenCallback && windowScene) {
            homeIndicatorAutoHiddenCallback(windowScene->prefersHomeIndicatorAutoHidden());
        }
    }
};

AndroidHost::AndroidHost() : state_(std::make_unique<State>()) {}

AndroidHost::~AndroidHost() {
    detachSurface();
}

std::shared_ptr<AndroidHost> AndroidHost::create(
    const Options &options,
    std::function<void(ipr::vulkan::Device &)> deviceReadyHandler,
    std::function<std::shared_ptr<ViewController>()> makeRootViewController
) {
    installAndroidDiagnosticsOnce();

    auto host = std::shared_ptr<AndroidHost>(new AndroidHost());
    State &state = *host->state_;
    state.options = options;

    ipr::vulkan::Device::Options deviceOptions;
    deviceOptions.enablesValidation = options.enablesValidation;
    deviceOptions.enablesSurfaceExtensions = true;
    state.device = ipr::vulkan::Device::create(deviceOptions);
    if (!state.device) {
        IPR_REPORT_ERROR(kLogCategory, "Failed to create Vulkan device for UiUiAndroidHost");
        return nullptr;
    }
    if (options.enablesValidation && state.device->enablesValidation()) {
        IPR_TRACE(kLogCategory, "Khronos validation enabled");
    }

    state.output = std::make_shared<ipr::vulkan::WindowOutput>(*state.device);
    state.renderer = std::make_unique<ipr::vulkan::LayerRenderer>(state.device);
#if defined(IPR_DEBUG)
    state.renderer->frameEncoder().setValidatesUsages(true);
#endif

    if (deviceReadyHandler) {
        deviceReadyHandler(*state.device);
    }

    state.windowScene = std::make_shared<WindowScene>();
    state.windowScene->layer()->setBackgroundColor({0, 0, 0, 1});
    state.windowScene->setMediaTimeSource(&AndroidHost::monotonicTimeSeconds);

    State *rawState = &state;
    auto feedbackProvider =
        [rawState](const FeedbackGeneratorConfiguration &config) -> std::unique_ptr<FeedbackPerformer> {
        return std::make_unique<AndroidFeedbackPerformer>(config, [rawState](int kind, double intensity) {
            if (rawState->hapticCallback) {
                rawState->hapticCallback(kind, intensity);
            }
        });
    };
    state.windowScene->setFeedbackPerformerProvider(feedbackProvider);
    if (!Application::feedbackPerformerProvider()) {
        Application::setFeedbackPerformerProvider(feedbackProvider);
    }

    state.windowScene->setStatusBarAppearanceHandler([rawState] { rawState->reportStatusBarStyle(); });
    state.windowScene->setHomeIndicatorAutoHiddenHandler([rawState] {
        rawState->reportHomeIndicatorAutoHidden();
        rawState->wake();
    });

    state.contentWindow = std::make_shared<Window>();
    state.windowScene->addWindow(state.contentWindow);
    state.applyTraits();

    state.renderer->setLayer(state.windowScene->layer());
    state.renderer->setOutput(state.output);
    // 帧指标与 GPU 时间戳默认开启：FrameMetrics 是轻量计数，GPU 查询每帧仅 2 个时间戳，
    // 目的是让卡顿/掉帧原因默认就能进入 render.log，而不是依赖 debug.uiui.frame_log 开关。
    state.renderer->setRecordsFrameMetrics(true);
    state.renderer->setRecordsGPUTimestamps(true);
    state.renderer->setRedrawHandler([rawState] { rawState->wake(); });
    state.renderer->setCompletedFrameMetricsHandler([rawState](const ipr::FrameMetrics &completed) {
        rawState->lastGpuMS.store(completed.gpuMS, std::memory_order_relaxed);
        rawState->lastCompletionLatencyMS.store(completed.completionLatencyMS, std::memory_order_relaxed);
        rawState->lastGpuAvailable.store(completed.gpuTimeAvailable ? 1 : 0, std::memory_order_relaxed);
        rawState->lastGpuSequence.store(completed.sequence, std::memory_order_relaxed);
        if (!rawState->frameLogEnabled) {
            return;
        }
        __android_log_print(
            ANDROID_LOG_INFO,
            "IPR_ANDROID_FRAME",
            "GPU seq=%llu gpu=%.2f compLat=%.2f avail=%d",
            static_cast<unsigned long long>(completed.sequence),
            completed.gpuMS,
            completed.completionLatencyMS,
            completed.gpuTimeAvailable ? 1 : 0
        );
    });

    if (makeRootViewController) {
        state.rootViewController = makeRootViewController();
        if (state.rootViewController) {
            state.contentWindow->setRootViewController(state.rootViewController);
            state.rootView = state.rootViewController->view();
        }
    }
    state.contentWindow->makeKeyAndVisible();
    state.reportStatusBarStyle();
    state.reportHomeIndicatorAutoHidden();
    return host;
}

const std::shared_ptr<WindowScene> &AndroidHost::windowScene() const {
    return state_->windowScene;
}

const std::shared_ptr<Window> &AndroidHost::contentWindow() const {
    return state_->contentWindow;
}

ipr::vulkan::Device *AndroidHost::device() const {
    return state_->device.get();
}

ipr::vulkan::LayerRenderer *AndroidHost::renderer() const {
    return state_->renderer.get();
}

void AndroidHost::setWakeCallback(std::function<void()> callback) {
    state_->wakeCallback = std::move(callback);
}

void AndroidHost::setStatusBarStyleCallback(std::function<void(StatusBarStyle)> callback) {
    state_->statusBarStyleCallback = std::move(callback);
    state_->reportStatusBarStyle();
}

void AndroidHost::setHomeIndicatorAutoHiddenCallback(std::function<void(bool)> callback) {
    state_->homeIndicatorAutoHiddenCallback = std::move(callback);
    state_->reportHomeIndicatorAutoHidden();
}

void AndroidHost::setHapticCallback(std::function<void(int, double)> callback) {
    state_->hapticCallback = std::move(callback);
}

void AndroidHost::setFrameMetricsObserver(std::function<void(const ipr::FrameMetrics &)> callback) {
    state_->frameMetricsObserver = std::move(callback);
}

void AndroidHost::updateEnvironment(
    double displayScale,
    bool systemDarkMode,
    bool rightToLeft,
    EdgeInsets safeAreaInsets,
    double displayCornerRadius
) {
    State &state = *state_;
    const double sanitizedScale = (std::isfinite(displayScale) && displayScale > 0.0) ? displayScale : 1.0;
    const double sanitizedCorner =
        (std::isfinite(displayCornerRadius) && displayCornerRadius >= 0.0) ? displayCornerRadius : 0.0;

    const bool traitsChanged = std::abs(sanitizedScale - state.displayScale) > 1e-4 ||
                               systemDarkMode != state.systemDarkMode || rightToLeft != state.rightToLeft;
    const bool insetsChanged = safeAreaInsets != state.safeAreaInsets;
    const bool cornerChanged = std::abs(sanitizedCorner - state.displayCornerRadius) > 1e-4;

    state.displayScale = sanitizedScale;
    state.systemDarkMode = systemDarkMode;
    state.rightToLeft = rightToLeft;
    state.safeAreaInsets = safeAreaInsets;
    state.displayCornerRadius = sanitizedCorner;

    if (traitsChanged) {
        state.applyTraits();
        state.applyGeometry();
    }
    if (insetsChanged) {
        try {
            state.windowScene->setSafeAreaInsets(safeAreaInsets);
        } catch (const std::exception &error) {
            IPR_REPORT_ERROR(kLogCategory, "Safe area update failed: ", error.what());
        }
    }
    if (cornerChanged && state.pointWidth > 0.0 && state.pointHeight > 0.0) {
        try {
            state.windowScene->setDisplayCorners(
                state.displayCornerRadius, {0.0, 0.0, state.pointWidth, state.pointHeight}
            );
        } catch (const std::exception &error) {
            IPR_REPORT_ERROR(kLogCategory, "Display corner update failed: ", error.what());
        }
    }
    if (traitsChanged || insetsChanged || cornerChanged) {
        state.reportStatusBarStyle();
        state.wake();
    }
}

bool AndroidHost::attachSurface(ANativeWindow *window, int pixelWidth, int pixelHeight) {
    State &state = *state_;
    if (!window || !state.output || !state.device) {
        return false;
    }
    state.pixelWidth = pixelWidth;
    state.pixelHeight = pixelHeight;
    if (!state.output->attachWindow(window)) {
        return false;
    }
    if (pixelWidth > 0 && pixelHeight > 0) {
        state.output->resize(pixelWidth, pixelHeight);
    }
    state.applyGeometry();
    if (state.renderer) {
        const VkFormat surfaceFormat = state.output->format();
        if (surfaceFormat != VK_FORMAT_UNDEFINED && surfaceFormat != state.preparedFormat) {
            state.renderer->prepare(surfaceFormat);
            state.preparedFormat = surfaceFormat;
        }
        state.renderer->setNeedsRedraw();
    }
    state.frameClock.markPaused();
    state.frameScheduled = false;
    state.wake();
    return true;
}

void AndroidHost::resizeSurface(int pixelWidth, int pixelHeight) {
    State &state = *state_;
    if (pixelWidth <= 0 || pixelHeight <= 0) {
        return;
    }
    state.pixelWidth = pixelWidth;
    state.pixelHeight = pixelHeight;
    if (state.output && state.output->hasWindow()) {
        state.output->resize(pixelWidth, pixelHeight);
        state.output->refreshSize();
        const VkExtent2D liveExtent = state.output->pixelSize();
        if (liveExtent.width > 0 && liveExtent.height > 0) {
            state.pixelWidth = static_cast<int>(liveExtent.width);
            state.pixelHeight = static_cast<int>(liveExtent.height);
        }
    }
    state.applyGeometry();
    if (state.renderer) {
        state.renderer->setNeedsRedraw();
    }
    state.frameScheduled = false;
    state.wake();
}

void AndroidHost::requestRedraw() {
    State &state = *state_;
    if (!state.output || !state.output->hasWindow() || !state.renderer) {
        return;
    }
    state.renderer->setNeedsRedraw();
    state.frameScheduled = false;
    state.wake();
}

void AndroidHost::detachSurface() {
    State &state = *state_;
    state.frameScheduled = false;
    cancelAllInput();
    if (state.device) {
        state.device->waitUntilIdle();
    }
    if (state.output && state.output->hasWindow()) {
        state.output->detachWindow();
        state.hasLastTick = false;
        state.continuousFrame = false;
        IPR_TRACE(kLogCategory, "Surface detached");
    }
}

void AndroidHost::trimMemory() {
    State &state = *state_;
    if (state.renderer) {
        state.renderer->releaseTransientResources();
    }
}

void AndroidHost::setDisplayRefreshRate(double hz) {
    State &state = *state_;
    if (!std::isfinite(hz) || hz <= 0.0) {
        return;
    }
    const double clamped = std::clamp(hz, 30.0, 240.0);
    const bool displayChanged = std::abs(clamped - state.preferredRefreshHz) > 0.5;
    state.preferredRefreshHz = clamped;
    // Keep the adaptive target when Android re-reports the same panel rate (onResume/focus);
    // only a real panel change starts again from the new display rate.
    if (displayChanged || state.effectiveRefreshHz <= 0.0) {
        state.effectiveRefreshHz = clamped;
        state.perfSlowStreak = 0;
        state.perfHealthyStreak = 0;
        state.adaptiveNextRenderTime = 0.0;
    }
    state.effectiveRefreshHz = std::min(state.effectiveRefreshHz, state.preferredRefreshHz);
    state.frameClock.setPreferredInterval(1.0 / state.effectiveRefreshHz);
    state.wake();
}

void AndroidHost::setRefreshFallbackRates(const std::vector<double> &rates) {
    State &state = *state_;
    std::vector<double> ladder;
    for (const double rate : rates) {
        if (!std::isfinite(rate) || rate < 59.5) {
            continue;
        }
        const double clamped = std::min(rate, 240.0);
        bool duplicate = false;
        for (const double existing : ladder) {
            if (std::abs(existing - clamped) <= 0.5) {
                duplicate = true;
                break;
            }
        }
        if (!duplicate) {
            ladder.push_back(clamped);
        }
    }
    std::sort(ladder.begin(), ladder.end(), std::greater<double>());
    state.refreshFallbackRates = std::move(ladder);
}

double AndroidHost::effectiveRefreshRate() const {
    return state_ ? state_->effectiveRefreshHz : 0.0;
}

bool AndroidHost::tick(double frameTimeSeconds) {
    State &state = *state_;
    state.frameScheduled = false;
    if (!state.device || !state.renderer || !state.output) {
        return false;
    }

    const double rawTime = (std::isfinite(frameTimeSeconds) && frameTimeSeconds > 0.0) ? frameTimeSeconds
                                                                                      : monotonicTimeSeconds();
    if (state.tickFailureBackoffUntil > 0.0) {
        if (rawTime < state.tickFailureBackoffUntil) {
            // 退避期间保持 Choreographer 链路存活，但不再高频重试失败的 tick。
            state.continuousFrame = true;
            state.frameScheduled = true;
            return true;
        }
        state.tickFailureBackoffUntil = 0.0;
    }
    const double time = rawTime;
    const UpdateInfo updateInfo{time, state.frameClock.targetTimestamp(time)};

    if ((state.frameLogCheckCounter++ & 31u) == 0u) {
        state.frameLogEnabled = androidFrameLogEnabled();
    }
    const bool logFrame = state.frameLogEnabled;
    const double budgetMs = 1000.0 / std::clamp(state.effectiveRefreshHz, 30.0, 240.0);
    const bool continuous = state.hasLastTick && state.continuousFrame;
    double dtMs = 0.0;
    if (continuous) {
        dtMs = std::max(0.0, (time - state.lastTickTime) * 1000.0);
    }
    state.lastTickTime = time;
    state.hasLastTick = true;

    double updateMs = 0.0;
    double layoutMs = 0.0;
    double renderCallMs = 0.0;
    double tickMs = 0.0;
    bool rendered = false;
    const ipr::FrameMetrics *metrics = nullptr;
    double acqMs = 0.0;
    double submitMs = 0.0;
    double presentMs = 0.0;
    const bool hasWindow = state.output->hasWindow();

    // Adaptive render pacing: when the host stepped the render target below the panel rate,
    // skip intermediate vsync callbacks so each rendered frame has the full 1/effectiveRefreshHz
    // budget (e.g. 16.7 ms at 60 on a 120 Hz panel) without changing the liquid glass material.
    if (hasWindow && state.effectiveRefreshHz + 0.5 < state.preferredRefreshHz) {
        const double period = 1.0 / std::clamp(state.effectiveRefreshHz, 30.0, 240.0);
        if (state.adaptiveNextRenderTime > 0.0 && time + 0.004 < state.adaptiveNextRenderTime) {
            const bool more = state.renderer->needsRedraw() || state.renderer->hasPendingWork() ||
                state.windowScene->hasPendingUpdates();
            state.continuousFrame = more;
            // 只有确实继续回调下一帧时才把 frameScheduled 置 true；返回 false 时若仍留 true，
            // Java 侧 doFrame 会停止 Choreographer 回调，而 native wake() 又因 frameScheduled
            // 为 true 不再请求帧，应用会永久停在最后一帧（ADAPT 降频后一空闲就卡死）。
            if (more) {
                state.frameScheduled = true;
            } else {
                state.frameScheduled = false;
                state.frameClock.markPaused();
            }
            return more;
        }
        state.adaptiveNextRenderTime =
            state.adaptiveNextRenderTime > 0.0 && time - state.adaptiveNextRenderTime <= period * 1.7
            ? state.adaptiveNextRenderTime + period
            : time + period;
    } else {
        state.adaptiveNextRenderTime = 0.0;
    }

    try {
        const double t0 = monotonicTimeSeconds();
        if (hasWindow && state.output->needsSwapchainRecreation()) {
            state.output->refreshSize();
            const VkExtent2D liveExtent = state.output->pixelSize();
            if (liveExtent.width > 0 && liveExtent.height > 0 &&
                (static_cast<int>(liveExtent.width) != state.pixelWidth ||
                 static_cast<int>(liveExtent.height) != state.pixelHeight)) {
                state.pixelWidth = static_cast<int>(liveExtent.width);
                state.pixelHeight = static_cast<int>(liveExtent.height);
                state.applyGeometry();
            }
        }
        const double t1 = monotonicTimeSeconds();
        state.windowScene->update(updateInfo);
        const double t2 = monotonicTimeSeconds();
        for (const auto &window : state.windowScene->windows()) {
            if (window->windowScene() == state.windowScene) {
                window->layoutIfNeeded();
            }
        }
        const double t3 = monotonicTimeSeconds();
        double tEnd = t3;
        if (hasWindow && state.pixelWidth > 0 && state.pixelHeight > 0) {
            if (state.renderer->needsRedraw()) {
                const bool didRender = state.renderer->renderIfNeeded();
                tEnd = monotonicTimeSeconds();
                renderCallMs = (tEnd - t3) * 1000.0;
                if (didRender) {
                    rendered = true;
                    metrics = &state.renderer->frameMetrics();
                    acqMs = state.renderer->lastAcquireMS();
                    submitMs = state.renderer->lastSubmitMS();
                    presentMs = state.renderer->lastPresentMS();
                    if (logFrame) {
                        const ipr::FrameMetrics &m = *metrics;
                        auto reasonPasses = [&](ipr::RenderPassReason r) -> unsigned long long {
                            return static_cast<unsigned long long>(m.reasons[static_cast<size_t>(r)].passes);
                        };
                        auto reasonMpx = [&](ipr::RenderPassReason r) -> double {
                            return static_cast<double>(m.reasons[static_cast<size_t>(r)].allocatedPixels) * 1e-6;
                        };
                        auto reasonValidMpx = [&](ipr::RenderPassReason r) -> double {
                            return static_cast<double>(m.reasons[static_cast<size_t>(r)].validPixels) * 1e-6;
                        };
                        double totalAllocMpx = 0.0;
                        double totalValidMpx = 0.0;
                        for (size_t i = 0; i < ipr::renderPassReasonCount; ++i) {
                            totalAllocMpx += static_cast<double>(m.reasons[i].allocatedPixels) * 1e-6;
                            totalValidMpx += static_cast<double>(m.reasons[i].validPixels) * 1e-6;
                        }
                        __android_log_print(
                            ANDROID_LOG_INFO,
                            "IPR_ANDROID_FRAME",
                            "seq=%llu tick=%.2f ref=%.2f upd=%.2f lay=%.2f ren=%.2f "
                            "acq=%.2f ana=%.2f res=%.2f atl=%.2f cmp=%.2f fin=%.2f sub=%.2f pres=%.2f "
                            "rp=%llu blt=%llu cp=%llu seg=%llu draws=%llu inst=%llu "
                            "allocMpx=%.2f validMpx=%.2f "
                            "cm=%llu bc=%llu off=%llu poolHit=%llu poolAlloc=%llu poolEv=%llu "
                            "texAlloc=%llu bufAlloc=%llu resMB=%.1f "
                            "R(fin=%llu/%.1f bc=%llu/%.1f flt=%llu/%.1f fld=%llu/%.1f cm=%llu/%.1f cp=%llu/%.1f)",
                            static_cast<unsigned long long>(m.sequence),
                            (tEnd - t0) * 1000.0,
                            (t1 - t0) * 1000.0,
                            (t2 - t1) * 1000.0,
                            (t3 - t2) * 1000.0,
                            (tEnd - t3) * 1000.0,
                            acqMs,
                            m.analysisMS,
                            m.resourcesMS,
                            m.atlasMS,
                            m.composeMS,
                            m.finalEncodeMS,
                            submitMs,
                            presentMs,
                            static_cast<unsigned long long>(m.renderEncoders),
                            static_cast<unsigned long long>(m.blitEncoders),
                            static_cast<unsigned long long>(m.computeEncoders),
                            static_cast<unsigned long long>(m.frameTargetSegments),
                            static_cast<unsigned long long>(m.compositeDrawCalls),
                            static_cast<unsigned long long>(m.compositeInstances),
                            totalAllocMpx,
                            totalValidMpx,
                            static_cast<unsigned long long>(m.cornerMasks),
                            static_cast<unsigned long long>(m.backdropCaptures),
                            static_cast<unsigned long long>(m.offscreenGroups),
                            static_cast<unsigned long long>(m.poolHits),
                            static_cast<unsigned long long>(m.poolAllocations),
                            static_cast<unsigned long long>(m.poolEvictions),
                            static_cast<unsigned long long>(m.textureAllocations),
                            static_cast<unsigned long long>(m.bufferAllocations),
                            static_cast<double>(m.poolResidentBytes) / (1024.0 * 1024.0),
                            reasonPasses(ipr::RenderPassReason::final),
                            reasonMpx(ipr::RenderPassReason::final),
                            reasonPasses(ipr::RenderPassReason::backdrop),
                            reasonMpx(ipr::RenderPassReason::backdrop),
                            reasonPasses(ipr::RenderPassReason::filter),
                            reasonMpx(ipr::RenderPassReason::filter),
                            reasonPasses(ipr::RenderPassReason::field),
                            reasonMpx(ipr::RenderPassReason::field),
                            reasonPasses(ipr::RenderPassReason::cornerMask),
                            reasonMpx(ipr::RenderPassReason::cornerMask),
                            reasonPasses(ipr::RenderPassReason::copy),
                            reasonValidMpx(ipr::RenderPassReason::copy)
                        );
                    }
                }
            } else if (state.renderer->hasPendingWork()) {
                state.renderer->pollCompletedWork();
            }
        }
        updateMs = (t2 - t1) * 1000.0;
        layoutMs = (t3 - t2) * 1000.0;
        tickMs = (tEnd - t0) * 1000.0;
    } catch (const std::exception &error) {
        const double now = monotonicTimeSeconds();
        state.consecutiveTickFailures = std::min(16, state.consecutiveTickFailures + 1);
        const int shift = std::min(4, std::max(0, state.consecutiveTickFailures - 1));
        const double backoff = std::min(0.2, 0.016 * static_cast<double>(1 << shift));
        state.tickFailureBackoffUntil = now + backoff;
        if (state.consecutiveTickFailures <= 2 && state.windowScene) {
            // 清掉可能卡住的指针/按压状态，防止异常后手势永久停在按下态。
            try {
                state.windowScene->cancelAllPointers();
            } catch (const std::exception &cancelError) {
                IPR_REPORT_ERROR(kLogCategory, "Tick failure pointer cancel failed: ", cancelError.what());
            }
            state.contacts.clear();
            state.buttons = EventButtonMask::None;
        }
        if (state.lastTickFailureLogTime < 0.0 || now - state.lastTickFailureLogTime >= 1.0) {
            IPR_REPORT_ERROR(kLogCategory, "Frame tick failed: ", error.what(),
                             " failures=", state.consecutiveTickFailures,
                             " backoffMs=", backoff * 1000.0,
                             " suppressed=", static_cast<unsigned long long>(state.suppressedTickFailures));
            state.lastTickFailureLogTime = now;
            state.suppressedTickFailures = 0;
        } else {
            ++state.suppressedTickFailures;
        }
        state.continuousFrame = true;
        state.frameScheduled = true;
        return true;
    }

    if (state.consecutiveTickFailures > 0) {
        const double now = monotonicTimeSeconds();
        if (state.lastFailureRecoveryLogTime < 0.0 || now - state.lastFailureRecoveryLogTime >= 1.0) {
            char recoverLine[160];
            snprintf(recoverLine, sizeof(recoverLine), "RECOVER tick failures=%d backoff=0",
                     state.consecutiveTickFailures);
            reportPerfLine(recoverLine);
            state.lastFailureRecoveryLogTime = now;
        }
        state.consecutiveTickFailures = 0;
        state.tickFailureBackoffUntil = 0.0;
        state.suppressedTickFailures = 0;
    }

    const bool keepRunning =
        hasWindow && (state.renderer->needsRedraw() || state.renderer->hasPendingWork() ||
                      state.windowScene->hasPendingUpdates());

    // 常开性能诊断：无属性开关也能在 render.log 里看到慢帧原因与 2 秒汇总。
    if (hasWindow && tickMs > 0.0) {
        const double now = monotonicTimeSeconds();
        const bool inputRecent =
            state.lastPointerInputTime > 0.0 && (now - state.lastPointerInputTime) < 0.35;
        const bool gpuAvailable = state.lastGpuAvailable.load(std::memory_order_relaxed) != 0;
        const double gpuMs = gpuAvailable ? state.lastGpuMS.load(std::memory_order_relaxed) : 0.0;

        const double renderCpuMs = metrics
            ? metrics->analysisMS + metrics->resourcesMS + metrics->atlasMS + metrics->composeMS +
                  metrics->finalEncodeMS
            : 0.0;
        const double updateLayoutMs = updateMs + layoutMs;
        const double gapMs = continuous ? std::max(0.0, dtMs - tickMs) : 0.0;

        double totalAllocMpx = 0.0;
        double backdropMpx = 0.0;
        double filterMpx = 0.0;
        double fieldMpx = 0.0;
        double cornerMpx = 0.0;
        unsigned long long backdropPasses = 0;
        unsigned long long filterPasses = 0;
        unsigned long long fieldPasses = 0;
        unsigned long long cornerPasses = 0;
        if (metrics) {
            for (size_t i = 0; i < ipr::renderPassReasonCount; ++i) {
                totalAllocMpx += static_cast<double>(metrics->reasons[i].allocatedPixels) * 1e-6;
            }
            auto passesFor = [&](ipr::RenderPassReason r) {
                return static_cast<unsigned long long>(metrics->reasons[static_cast<size_t>(r)].passes);
            };
            auto mpxFor = [&](ipr::RenderPassReason r) {
                return static_cast<double>(metrics->reasons[static_cast<size_t>(r)].allocatedPixels) * 1e-6;
            };
            backdropPasses = passesFor(ipr::RenderPassReason::backdrop);
            filterPasses = passesFor(ipr::RenderPassReason::filter);
            fieldPasses = passesFor(ipr::RenderPassReason::field);
            cornerPasses = passesFor(ipr::RenderPassReason::cornerMask);
            backdropMpx = mpxFor(ipr::RenderPassReason::backdrop);
            filterMpx = mpxFor(ipr::RenderPassReason::filter);
            fieldMpx = mpxFor(ipr::RenderPassReason::field);
            cornerMpx = mpxFor(ipr::RenderPassReason::cornerMask);
        }

        if (state.perfWindowStart <= 0.0) {
            state.perfWindowStart = now;
        }
        state.perfWindowFrames++;
        if (rendered) {
            state.perfWindowRendered++;
        }
        if (inputRecent) {
            state.perfWindowInput++;
        }
        state.perfSumTick += tickMs;
        state.perfSumUpdate += updateMs;
        state.perfSumLayout += layoutMs;
        state.perfSumRender += renderCallMs;
        state.perfMaxTick = std::max(state.perfMaxTick, tickMs);
        state.perfMaxUpdate = std::max(state.perfMaxUpdate, updateMs + layoutMs);
        state.perfMaxLayout = std::max(state.perfMaxLayout, layoutMs);
        state.perfMaxRender = std::max(state.perfMaxRender, renderCallMs);
        if (rendered) {
            state.perfSumAcquire += acqMs;
            state.perfSumSubmit += submitMs;
            state.perfSumPresent += presentMs;
            state.perfMaxAcquire = std::max(state.perfMaxAcquire, acqMs);
            state.perfMaxPresent = std::max(state.perfMaxPresent, presentMs);
            if (gpuAvailable) {
                state.perfWindowGpu++;
                state.perfSumGpu += gpuMs;
                state.perfMaxGpu = std::max(state.perfMaxGpu, gpuMs);
            }
            if (metrics) {
                state.perfSumAnalysis += metrics->analysisMS;
                state.perfSumAnaGeo += metrics->analysisGeometryMS;
                state.perfSumAnaCmp += metrics->analysisCompositionMS;
                state.perfSumAnaCull += metrics->analysisCullMS;
                state.perfSumAnaSdf += metrics->analysisSdfMS;
                state.perfSumAnaBd += metrics->analysisBackdropMS;
                state.perfWindowBackdrops += metrics->backdropCaptures;
                state.perfWindowSdfHits += metrics->sdfCacheHits;
                state.perfWindowSdfStores += metrics->sdfCacheStores;
                state.perfWindowSdfUnstored += metrics->sdfCacheUnstored;
                state.perfWindowFields += fieldPasses;
                state.perfWindowFilters += filterPasses;
                state.perfWindowCorners += metrics->cornerMasks;
                state.perfWindowDraws += metrics->compositeDrawCalls;
            }
        }

        uint64_t missedFrames = 0;
        if (continuous && dtMs > budgetMs * 1.35) {
            const long long frameSlots = static_cast<long long>(std::floor(dtMs / budgetMs + 0.25));
            if (frameSlots > 1) {
                missedFrames = static_cast<uint64_t>(frameSlots - 1);
            }
        }
        const bool slow = tickMs > budgetMs * 1.25 || (continuous && dtMs > budgetMs * 1.5);
        if (slow) {
            size_t causeIndex = 0;
            if (continuous && gapMs > budgetMs * 1.25 && gapMs > tickMs * 0.6) {
                causeIndex = 1; // MAIN_THREAD_GAP
            } else if (acqMs > budgetMs * 0.5 && acqMs >= renderCallMs * 0.35) {
                causeIndex = 2; // GPU_BACKPRESSURE_ACQUIRE
            } else if (presentMs > budgetMs * 0.5 && presentMs >= renderCallMs * 0.35) {
                causeIndex = 3; // PRESENT_WAIT
            } else if (submitMs > budgetMs * 0.5) {
                causeIndex = 4; // SUBMIT_WAIT
            } else if (updateLayoutMs >= budgetMs * 0.45 && updateLayoutMs >= renderCpuMs * 0.5) {
                causeIndex = 5; // UI_UPDATE_LAYOUT
            } else if (metrics && renderCpuMs >= budgetMs * 0.55 && renderCpuMs >= gpuMs * 0.90 &&
                       metrics->analysisMS >= renderCpuMs * 0.30) {
                // CPU 场景分析/合成比 GPU 背板更重时先报 SCENE_ANALYSIS，避免被后面的 GLASS_BACKDROP 掩盖。
                causeIndex = 9; // SCENE_ANALYSIS
            } else if (backdropPasses > 0 && backdropMpx >= std::max(0.75, totalAllocMpx * 0.15)) {
                causeIndex = 6; // GLASS_BACKDROP
            } else if (fieldPasses > 0 && fieldMpx >= std::max(0.30, totalAllocMpx * 0.08)) {
                causeIndex = 7; // GLASS_SDF_FIELD
            } else if (filterPasses > 0 && filterMpx >= std::max(0.25, totalAllocMpx * 0.08)) {
                causeIndex = 8; // GLASS_FILTER
            } else if (metrics && (renderCpuMs >= budgetMs * 0.35 || renderCallMs >= budgetMs * 0.70)) {
                if (metrics->analysisMS >= renderCpuMs * 0.30) {
                    causeIndex = 9; // SCENE_ANALYSIS
                } else if (metrics->resourcesMS + metrics->atlasMS >= renderCpuMs * 0.30) {
                    causeIndex = 10; // RESOURCE_ATLAS
                } else if (metrics->composeMS >= renderCpuMs * 0.30) {
                    causeIndex = 11; // COMPOSE_DRAW
                } else if (metrics->finalEncodeMS >= renderCpuMs * 0.30) {
                    causeIndex = 12; // FINAL_ENCODE
                } else {
                    causeIndex = 13; // RENDER_CPU
                }
            } else {
                causeIndex = 14; // VSYNC_PACING
            }

            state.perfWindowSlow++;
            state.perfWindowDropped += missedFrames;
            state.perfCauseCounts[causeIndex]++;

            if (state.perfLastSlowLogTime < 0.0 || now - state.perfLastSlowLogTime >= 0.25) {
                char line[1900];
                const unsigned long long suppressed = static_cast<unsigned long long>(state.perfSuppressedSlow);
                const unsigned long long seq = metrics ? static_cast<unsigned long long>(metrics->sequence) : 0ULL;
                const double encodeMs = metrics ? metrics->encodeMS : 0.0;
                const double analyses = metrics ? metrics->analysisMS : 0.0;
                const double resources = metrics ? metrics->resourcesMS : 0.0;
                const double atlas = metrics ? metrics->atlasMS : 0.0;
                const double compose = metrics ? metrics->composeMS : 0.0;
                const double finalEncode = metrics ? metrics->finalEncodeMS : 0.0;
                const unsigned long long analyzedLayers =
                    metrics ? static_cast<unsigned long long>(metrics->analyzedLayers) : 0ULL;
                const unsigned long long recomputedLayers =
                    metrics ? static_cast<unsigned long long>(metrics->recomputedLayers) : 0ULL;
                const unsigned long long culledLayers =
                    metrics ? static_cast<unsigned long long>(metrics->culledLayers) : 0ULL;
                const unsigned long long culledSubtrees =
                    metrics ? static_cast<unsigned long long>(metrics->culledSubtrees) : 0ULL;
                const unsigned long long backdropCaptures =
                    metrics ? static_cast<unsigned long long>(metrics->backdropCaptures) : 0ULL;
                const unsigned long long partialBackdrops =
                    metrics ? static_cast<unsigned long long>(metrics->partialBackdropCaptures) : 0ULL;
                const unsigned long long filterApplications =
                    metrics ? static_cast<unsigned long long>(metrics->filterApplications) : 0ULL;
                const unsigned long long cornerMasks =
                    metrics ? static_cast<unsigned long long>(metrics->cornerMasks) : 0ULL;
                const unsigned long long draws =
                    metrics ? static_cast<unsigned long long>(metrics->compositeDrawCalls) : 0ULL;
                const unsigned long long instances =
                    metrics ? static_cast<unsigned long long>(metrics->compositeInstances) : 0ULL;
                const unsigned long long poolHits =
                    metrics ? static_cast<unsigned long long>(metrics->poolHits) : 0ULL;
                const unsigned long long poolAlloc =
                    metrics ? static_cast<unsigned long long>(metrics->poolAllocations) : 0ULL;
                const unsigned long long poolEvict =
                    metrics ? static_cast<unsigned long long>(metrics->poolEvictions) : 0ULL;
                const unsigned long long texAlloc =
                    metrics ? static_cast<unsigned long long>(metrics->textureAllocations) : 0ULL;
                const unsigned long long bufAlloc =
                    metrics ? static_cast<unsigned long long>(metrics->bufferAllocations) : 0ULL;
                const unsigned long long enc =
                    metrics ? static_cast<unsigned long long>(metrics->renderEncoders) : 0ULL;
                const unsigned long long blt =
                    metrics ? static_cast<unsigned long long>(metrics->blitEncoders) : 0ULL;
                const unsigned long long cmp =
                    metrics ? static_cast<unsigned long long>(metrics->computeEncoders) : 0ULL;
                const double resMb = metrics ? static_cast<double>(metrics->poolResidentBytes) / (1024.0 * 1024.0) : 0.0;
                std::snprintf(
                    line,
                    sizeof(line),
                    "SLOW seq=%llu cause=%s hz=%.0f displayHz=%.0f dt=%.2f budget=%.2f tick=%.2f missed=%llu input=%d "
                    "upd=%.2f lay=%.2f ren=%.2f[cpu=%.2f ana=%.2f res=%.2f atl=%.2f cmp=%.2f fin=%.2f] "
                    "anaGeo=%.2f anaCmp=%.2f anaCull=%.2f anaSdf=%.2f anaBd=%.2f "
                    "acq=%.2f sub=%.2f pres=%.2f gpu=%.2f(gpuAvail=%d) "
                    "layers=%llu/%llu/%llu/%llu bc=%llu(part=%llu)/%.2fMpx flt=%llu/%llu/%.2fMpx "
                    "fld=%llu/%.2fMpx cm=%llu/%llu/%.2fMpx draws=%llu inst=%llu "
                    "enc=%llu/%llu/%llu pool=%llu/%llu/%llu tex=%llu buf=%llu resMB=%.1f sup=%llu "
                    "sc=%llu/%llu/%llu lrc=%d lrh=%llu",
                    seq,
                    perfCauseName(causeIndex),
                    state.effectiveRefreshHz,
                    state.preferredRefreshHz,
                    dtMs,
                    budgetMs,
                    tickMs,
                    static_cast<unsigned long long>(missedFrames),
                    inputRecent ? 1 : 0,
                    updateMs,
                    layoutMs,
                    renderCallMs,
                    encodeMs,
                    analyses,
                    resources,
                    atlas,
                    compose,
                    finalEncode,
                    metrics ? metrics->analysisGeometryMS : 0.0,
                    metrics ? metrics->analysisCompositionMS : 0.0,
                    metrics ? metrics->analysisCullMS : 0.0,
                    metrics ? metrics->analysisSdfMS : 0.0,
                    metrics ? metrics->analysisBackdropMS : 0.0,
                    acqMs,
                    submitMs,
                    presentMs,
                    gpuMs,
                    gpuAvailable ? 1 : 0,
                    analyzedLayers,
                    recomputedLayers,
                    culledLayers,
                    culledSubtrees,
                    backdropCaptures,
                    partialBackdrops,
                    backdropMpx,
                    filterPasses,
                    filterApplications,
                    filterMpx,
                    fieldPasses,
                    fieldMpx,
                    cornerMasks,
                    cornerPasses,
                    cornerMpx,
                    draws,
                    instances,
                    enc,
                    blt,
                    cmp,
                    poolHits,
                    poolAlloc,
                    poolEvict,
                    texAlloc,
                    bufAlloc,
                    resMb,
                    suppressed,
                    metrics ? static_cast<unsigned long long>(metrics->sdfCacheHits) : 0ULL,
                    metrics ? static_cast<unsigned long long>(metrics->sdfCacheStores) : 0ULL,
                    metrics ? static_cast<unsigned long long>(metrics->sdfCacheUnstored) : 0ULL,
                    metrics ? metrics->sceneRebuildReason : 0,
                    metrics ? static_cast<unsigned long long>(metrics->sceneHierarchyEvents) : 0ULL
                );
                // 第四十二轮：把本帧最大的背板捕获组直接写进慢帧行，查看日志即可知道哪一组占像素。
                if (metrics) {
                    size_t used = std::strlen(line);
                    const uint32_t shown = std::min<uint32_t>(metrics->backdropSampleCount, 3);
                    for (uint32_t bi = 0; bi < shown && used + 96 < sizeof(line); ++bi) {
                        const auto &sample = metrics->backdropSamples[bi];
                        const int added = std::snprintf(
                            line + used, sizeof(line) - used, " bd%u=%s/%um/%ux%u",
                            bi, sample.group, sample.members, sample.width, sample.height
                        );
                        if (added <= 0) break;
                        used += static_cast<size_t>(added);
                    }
                }
                reportPerfLine(line);
                state.perfLastSlowLogTime = now;
                state.perfSuppressedSlow = 0;
            } else {
                state.perfSuppressedSlow++;
            }
        }

        const double elapsed = now - state.perfWindowStart;
        if (elapsed >= 2.0 && state.perfWindowFrames >= 10) {
            size_t topCause = 0;
            uint64_t topCauseCount = 0;
            for (size_t i = 0; i < kPerfCauseCount; ++i) {
                if (state.perfCauseCounts[i] > topCauseCount) {
                    topCause = i;
                    topCauseCount = state.perfCauseCounts[i];
                }
            }
            const double frames = static_cast<double>(state.perfWindowFrames);
            const double drawn = static_cast<double>(std::max<uint64_t>(1, state.perfWindowRendered));
            const double gpuFrames = static_cast<double>(std::max<uint64_t>(1, state.perfWindowGpu));
            char line[1300];
            std::snprintf(
                line,
                sizeof(line),
                "SUMMARY win=%.2fs frames=%llu drawn=%llu fps=%.1f tickHz=%.1f hz=%.0f displayHz=%.0f "
                "slow=%llu dropped=%llu input=%llu budget=%.2fms tickAvg=%.2f tickMax=%.2f updAvg=%.2f layAvg=%.2f "
                "renAvg=%.2f renMax=%.2f anaAvg=%.2f anaGeo=%.2f anaCmp=%.2f anaCull=%.2f anaSdf=%.2f anaBd=%.2f "
                "acqAvg=%.2f acqMax=%.2f subAvg=%.2f presAvg=%.2f presMax=%.2f gpuAvg=%.2f gpuMax=%.2f "
                "bcAvg=%.1f fldAvg=%.1f fltAvg=%.1f cmAvg=%.1f drawsAvg=%.0f scHit=%.1f scStore=%.1f scUn=%.1f top=%s(%llu)",
                elapsed,
                static_cast<unsigned long long>(state.perfWindowFrames),
                static_cast<unsigned long long>(state.perfWindowRendered),
                drawn / std::max(0.001, elapsed),
                frames / std::max(0.001, elapsed),
                state.effectiveRefreshHz,
                state.preferredRefreshHz,
                static_cast<unsigned long long>(state.perfWindowSlow),
                static_cast<unsigned long long>(state.perfWindowDropped),
                static_cast<unsigned long long>(state.perfWindowInput),
                budgetMs,
                state.perfSumTick / frames,
                state.perfMaxTick,
                state.perfSumUpdate / frames,
                state.perfSumLayout / frames,
                state.perfSumRender / frames,
                state.perfMaxRender,
                state.perfSumAnalysis / drawn,
                state.perfSumAnaGeo / drawn,
                state.perfSumAnaCmp / drawn,
                state.perfSumAnaCull / drawn,
                state.perfSumAnaSdf / drawn,
                state.perfSumAnaBd / drawn,
                state.perfSumAcquire / drawn,
                state.perfMaxAcquire,
                state.perfSumSubmit / drawn,
                state.perfSumPresent / drawn,
                state.perfMaxPresent,
                state.perfSumGpu / gpuFrames,
                state.perfMaxGpu,
                static_cast<double>(state.perfWindowBackdrops) / drawn,
                static_cast<double>(state.perfWindowFields) / drawn,
                static_cast<double>(state.perfWindowFilters) / drawn,
                static_cast<double>(state.perfWindowCorners) / drawn,
                static_cast<double>(state.perfWindowDraws) / drawn,
                static_cast<double>(state.perfWindowSdfHits) / drawn,
                static_cast<double>(state.perfWindowSdfStores) / drawn,
                static_cast<double>(state.perfWindowSdfUnstored) / drawn,
                perfCauseName(topCause),
                static_cast<unsigned long long>(topCauseCount)
            );
            reportPerfLine(line);

            // Adaptive render rate: keep the device's actual panel rate unless two consecutive
            // 2-second windows prove this device cannot sustain it with liquid glass. Step down the
            // display's own supported ladder (e.g. 120 -> 90 -> 60) instead of forcing a fixed 120.
            const double tickAvg = state.perfSumTick / frames;
            const double gpuAvg = state.perfSumGpu / gpuFrames;
            const double slowPct = static_cast<double>(state.perfWindowSlow) / frames;
            const double workMs = std::max(tickAvg, gpuAvg);
            const bool hasDown = std::any_of(state.refreshFallbackRates.begin(), state.refreshFallbackRates.end(),
                [&](double rate) { return rate < state.effectiveRefreshHz - 0.5; });
            const uint64_t drawnFramesWindow = state.perfWindowRendered;
            if (drawnFramesWindow >= 30 && state.effectiveRefreshHz > 60.5) {
                const bool unhealthy = slowPct >= 0.30 || tickAvg > budgetMs * 0.90 || gpuAvg > budgetMs * 0.85;
                if (unhealthy) {
                    ++state.perfSlowStreak;
                    state.perfHealthyStreak = 0;
                    if (state.perfSlowStreak >= 2) {
                        double nextHz = 60.0;
                        if (hasDown) {
                            double severe = workMs > budgetMs * 1.35 ? 0.0 : -1.0;
                            if (severe >= 0.0) {
                                nextHz = 1e9;
                                for (const double rate : state.refreshFallbackRates) {
                                    if (rate < state.effectiveRefreshHz - 0.5) nextHz = std::min(nextHz, rate);
                                }
                            } else {
                                nextHz = 0.0;
                                for (const double rate : state.refreshFallbackRates) {
                                    if (rate < state.effectiveRefreshHz - 0.5) nextHz = std::max(nextHz, rate);
                                }
                            }
                        } else if (state.effectiveRefreshHz > 65.0) {
                            nextHz = 60.0;
                        } else {
                            nextHz = state.effectiveRefreshHz;
                        }
                        if (nextHz < state.effectiveRefreshHz - 0.5) {
                            const double fromHz = state.effectiveRefreshHz;
                            state.effectiveRefreshHz = std::max(60.0, nextHz);
                            state.adaptiveNextRenderTime = 0.0;
                            state.frameClock.setPreferredInterval(1.0 / state.effectiveRefreshHz);
                            state.perfSlowStreak = 0;
                            state.perfHealthyStreak = 0;
                            state.perfLastAdaptLogTime = now;
                            char adaptLine[320];
                            std::snprintf(adaptLine, sizeof(adaptLine),
                                "ADAPT from=%.0f to=%.0f displayHz=%.0f slowPct=%.0f tickAvg=%.2f gpuAvg=%.2f "
                                "anaAvg=%.2f budget=%.2f reason=sustained_slow",
                                fromHz, state.effectiveRefreshHz, state.preferredRefreshHz, slowPct * 100.0,
                                tickAvg, gpuAvg, state.perfSumAnalysis / drawn, budgetMs);
                            reportPerfLine(adaptLine);
                        } else {
                            state.perfSlowStreak = 0;
                        }
                    }
                } else {
                    state.perfSlowStreak = 0;
                    const bool healthy = slowPct < 0.08 && tickAvg < budgetMs * 0.65 && gpuAvg < budgetMs * 0.65;
                    state.perfHealthyStreak = healthy ? state.perfHealthyStreak + 1 : 0;
                    if (state.perfHealthyStreak >= 4) {
                        double nextHz = state.effectiveRefreshHz;
                        for (const double rate : state.refreshFallbackRates) {
                            if (rate > state.effectiveRefreshHz + 0.5 && rate <= state.preferredRefreshHz + 0.5) {
                                nextHz = std::min(nextHz == state.effectiveRefreshHz ? 1e9 : nextHz, rate);
                            }
                        }
                        if (nextHz > state.effectiveRefreshHz + 0.5) {
                            const double fromHz = state.effectiveRefreshHz;
                            state.effectiveRefreshHz = std::min(nextHz, state.preferredRefreshHz);
                            state.adaptiveNextRenderTime = 0.0;
                            state.frameClock.setPreferredInterval(1.0 / state.effectiveRefreshHz);
                            state.perfHealthyStreak = 0;
                            state.perfLastAdaptLogTime = now;
                            char adaptLine[320];
                            std::snprintf(adaptLine, sizeof(adaptLine),
                                "ADAPT from=%.0f to=%.0f displayHz=%.0f slowPct=%.0f tickAvg=%.2f gpuAvg=%.2f "
                                "reason=healthy_raise",
                                fromHz, state.effectiveRefreshHz, state.preferredRefreshHz, slowPct * 100.0,
                                tickAvg, gpuAvg);
                            reportPerfLine(adaptLine);
                        } else {
                            state.perfHealthyStreak = 0;
                        }
                    }
                }
            }
            state.perfWindowStart = now;
            state.perfWindowFrames = 0;
            state.perfWindowRendered = 0;
            state.perfWindowSlow = 0;
            state.perfWindowDropped = 0;
            state.perfWindowInput = 0;
            state.perfWindowGpu = 0;
            state.perfSumTick = state.perfSumUpdate = state.perfSumLayout = state.perfSumRender = 0.0;
            state.perfSumAnalysis = 0.0;
            state.perfSumAnaGeo = state.perfSumAnaCmp = state.perfSumAnaCull = 0.0;
            state.perfSumAnaSdf = state.perfSumAnaBd = 0.0;
            state.perfSumAcquire = state.perfSumSubmit = state.perfSumPresent = state.perfSumGpu = 0.0;
            state.perfMaxTick = state.perfMaxUpdate = state.perfMaxLayout = state.perfMaxRender = 0.0;
            state.perfMaxAcquire = state.perfMaxPresent = state.perfMaxGpu = 0.0;
            state.perfWindowBackdrops = state.perfWindowFields = state.perfWindowFilters = 0;
            state.perfWindowSdfHits = state.perfWindowSdfStores = state.perfWindowSdfUnstored = 0;
            state.perfWindowCorners = state.perfWindowDraws = 0;
            state.perfCauseCounts.fill(0);
        }
    }

    if (rendered && metrics && state.frameMetricsObserver) {
        state.frameMetricsObserver(*metrics);
    }

    state.continuousFrame = keepRunning;
    if (keepRunning) {
        state.frameScheduled = true;
    } else {
        state.frameClock.markPaused();
    }
    return keepRunning;
}

void AndroidHost::pointerEvent(
    PointerPhase phase,
    int pointerId,
    PointerKind kind,
    ipr::Point locationPoints,
    double pressure,
    int buttonBits,
    int modifierBits,
    double eventTimeSeconds
) {
    State &state = *state_;
    const double inputStartTime = monotonicTimeSeconds();
    const double timestamp = state.normalizeEventTime(eventTimeSeconds);
    state.lastPointerInputTime = inputStartTime;

    if (phase == PointerPhase::Began) {
        std::erase_if(state.contacts, [&](const State::ActiveContact &entry) {
            return entry.pointerId == pointerId;
        });
        State::ActiveContact entry;
        entry.pointerId = pointerId;
        entry.contact.identifier = ++state.nextIdentifier;
        const bool simulatesTouch =
            kind == PointerKind::Mouse && !state.windowScene->drawsPointer() &&
            (buttonBits == 0 || static_cast<EventButtonMask>(buttonBits) == EventButtonMask::Primary);
        entry.contact.kind = simulatesTouch ? PointerKind::Touch : kind;
        if (entry.contact.kind == PointerKind::Mouse) {
            entry.contact.pathIndex = 0;
        }
        state.contacts.push_back(entry);
    }

    State::ActiveContact *changed = state.findContact(pointerId);
    if (!changed) {
        return;
    }

    kind = changed->contact.kind;
    changed->contact.phase = phase;
    changed->contact.location = locationPoints;
    changed->contact.pressure = pressure;
    if (kind == PointerKind::Mouse && (phase == PointerPhase::Began || phase == PointerPhase::Moved)) {
        state.buttons = static_cast<EventButtonMask>(buttonBits);
    }
    state.modifiers = static_cast<KeyModifierFlags>(modifierBits);

    TouchesFrame frame;
    frame.timestamp = timestamp;
    frame.buttonMask = kind == PointerKind::Mouse ? state.buttons : EventButtonMask::None;
    frame.modifierFlags = state.modifiers;
    for (auto &entry : state.contacts) {
        if (&entry != changed) {
            entry.contact.phase = PointerPhase::Moved;
        }
        frame.contacts.push_back(entry.contact);
    }

    const bool isEndingPhase = phase == PointerPhase::Ended || phase == PointerPhase::Cancelled;
    bool dispatchFailed = false;
    try {
        state.windowScene->sendEvent(frame);
    } catch (const std::exception &error) {
        dispatchFailed = true;
        // 事件派发失败时不能在 sendEvent 之前就把 contact 删掉：保留给 cancelAllPointers 收尾，
        // 再统一清空本地指针/按键状态，下一次触摸从干净状态开始。
        try {
            state.windowScene->cancelAllPointers();
        } catch (const std::exception &cancelError) {
            IPR_REPORT_ERROR(kLogCategory, "Touch failure pointer cancel failed: ", cancelError.what());
        }
        state.contacts.clear();
        state.buttons = EventButtonMask::None;
        const double now = monotonicTimeSeconds();
        if (state.lastTouchFailureLogTime < 0.0 || now - state.lastTouchFailureLogTime >= 1.0) {
            IPR_REPORT_ERROR(kLogCategory, "Touch dispatch failed: ", error.what(),
                             " phase=", static_cast<int>(phase),
                             " suppressed=", static_cast<unsigned long long>(state.suppressedTouchFailures));
            state.lastTouchFailureLogTime = now;
            state.suppressedTouchFailures = 0;
        } else {
            ++state.suppressedTouchFailures;
        }
    }
    if (!dispatchFailed && isEndingPhase) {
        std::erase_if(state.contacts, [&](const State::ActiveContact &entry) {
            return entry.pointerId == pointerId;
        });
        if (kind == PointerKind::Mouse) {
            state.buttons = EventButtonMask::None;
        }
    }
    const double inputCostMs = (monotonicTimeSeconds() - inputStartTime) * 1000.0;
    if (inputCostMs >= 24.0 &&
        (state.lastPointerSlowLogTime < 0.0 || inputStartTime - state.lastPointerSlowLogTime >= 0.5)) {
        state.lastPointerSlowLogTime = inputStartTime;
        char inputLine[160];
        snprintf(inputLine, sizeof(inputLine), "INPUT_SLOW ms=%.1f phase=%d pointers=%zu contacts=%zu",
                 inputCostMs, static_cast<int>(phase), frame.contacts.size(), state.contacts.size());
        reportPerfLine(inputLine);
    }
    state.wake();
}

void AndroidHost::hoverEvent(
    ipr::Point locationPoints, bool exited, int modifierBits, double eventTimeSeconds
) {
    State &state = *state_;
    const double timestamp = state.normalizeEventTime(eventTimeSeconds);
    try {
        state.windowScene->dispatchHover({
            locationPoints,
            exited,
            static_cast<uint32_t>(modifierBits),
            timestamp,
        });
    } catch (const std::exception &error) {
        IPR_REPORT_ERROR(kLogCategory, "Hover dispatch failed: ", error.what());
    }
    state.wake();
}

void AndroidHost::scrollWheelEvent(
    ipr::Point locationPoints, ipr::Point deltaPoints, int modifierBits, double eventTimeSeconds
) {
    State &state = *state_;
    const double timestamp = state.normalizeEventTime(eventTimeSeconds);
    state.lastPointerInputTime = monotonicTimeSeconds();
    try {
        ScrollFrame begin{};
        begin.location = locationPoints;
        begin.delta = {0.0, 0.0};
        begin.phase = InputPhase::Began;
        begin.source = ScrollSource::Mouse;
        begin.hasDigitizerSurface = false;
        begin.modifiers = static_cast<uint32_t>(modifierBits);
        begin.timestamp = timestamp;
        state.windowScene->dispatchScroll(begin);

        ScrollFrame changed = begin;
        changed.delta = deltaPoints;
        changed.phase = InputPhase::Changed;
        state.windowScene->dispatchScroll(changed);

        ScrollFrame end = begin;
        end.phase = InputPhase::Ended;
        state.windowScene->dispatchScroll(end);
    } catch (const std::exception &error) {
        IPR_REPORT_ERROR(kLogCategory, "Scroll dispatch failed: ", error.what());
    }
    state.wake();
}

void AndroidHost::cancelAllInput() {
    State &state = *state_;
    state.contacts.clear();
    state.buttons = EventButtonMask::None;
    if (state.windowScene) {
        try {
            state.windowScene->cancelAllPointers();
        } catch (const std::exception &error) {
            IPR_REPORT_ERROR(kLogCategory, "Cancel pointers failed: ", error.what());
        }
    }
}

bool AndroidHost::handleBackPressed() {
    State &state = *state_;
    if (!state.rootViewController) {
        return false;
    }
    try {
        std::shared_ptr<ViewController> topModal = state.rootViewController;
        while (topModal->presentedViewController()) {
            topModal = topModal->presentedViewController();
        }
        if (topModal != state.rootViewController) {
            if (!topModal->isModalInPresentation() && !topModal->isBeingDismissed() &&
                !topModal->isBeingPresented()) {
                topModal->dismiss(true);
                state.wake();
            }
            return true;
        }

        std::shared_ptr<NavigationController> navigation;
        if (const auto split = std::dynamic_pointer_cast<SplitViewController>(state.rootViewController)) {
            if (split->isCollapsed()) {
                navigation = split->navigationController(SplitViewController::Column::Primary);
            } else {
                navigation = split->navigationController(SplitViewController::Column::Secondary);
            }
        } else {
            navigation = std::dynamic_pointer_cast<NavigationController>(state.rootViewController);
        }

        if (navigation && navigation->viewControllers().size() > 1) {
            if (!navigation->isTransitioning()) {
                (void)navigation->popViewController(true);
                state.wake();
            }
            return true;
        }
    } catch (const std::exception &error) {
        IPR_REPORT_ERROR(kLogCategory, "Back navigation failed: ", error.what());
    }
    return false;
}

} // namespace uiui
