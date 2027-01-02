// UiUiShell：UiUi 框架的空壳 Android 应用 —— native 层（JNI 门面）。
//
// 本文件只做四件事：
//   1. 把 AndroidHost（Vulkan 渲染 + WindowScene）接到 UiUiHostView（SurfaceView）；
//   2. 创建根控制器 ShellRootViewController（五个空白滚动页 + Safari 式自缩放底栏）；
//   3. 暴露 setAppearance / setSelectedTab，把 UI 层 ShellUiState 映射为
//      uiui::UserInterfaceStyle 与底栏选中下标；
//   4. 用户点按底栏 tab 时，回调 Java 侧 ShellHostView.onTabSelectedFromNative(index)（→ ViewModel）；
//   5. 快闪页桥接：setFlashState / setFlashThumbnail / presentFlashImage / presentFlashFrame / setFlashVideoSize 下发
//      FlashUiState、缩略图、识图与搜索封面、视频帧与视频尺寸；用户手势经 ShellHostView.onFlashEventFromNative(String)
//      回传（→ FlashViewModel）。
//
// JNI 符号与 Java 侧 com.hzs.mo.ui.host.UiUiNative 一一对应。

#include <cstring>
#include "AsyncImageDecoder.h"
#include "Platform/Android/Internal/AndroidGraphicsBridge.h"
#include "Diagnostics/Diagnostics.h"
#include "FlashPageView.h"
#include "SettingsPageView.h"
#include "DiscoverSubscriptionPages.h"
#include "MOMDesignTokens.h"
#include "MOMLayoutMetrics.h"
#include "ShellRootViewController.h"
#include "UiUiAndroidHost.h"
#include "UiUiAndroidTextInputBridge.h"
#include "momui/GlassPerfSampler.h"
#include "momui/GlassEnvironment.h"
#include "momui/GlassRenderPolicy.h"
#include "UiUi/Application/WindowScene.h"
#include "UiUi/Colors/Color.h"
#include "UiUi/Controllers/ViewController.h"
#include "UiUi/Traits/TraitCollection.h"
#include "UiUi/Views/View/View.h"
#include <android/log.h>
#include <algorithm>
#include <atomic>
#include <cstdint>
#include <string_view>
#include <android/native_window_jni.h>
#include <jni.h>
#include <memory>
#include <string>
#include <vector>

namespace {

constexpr const char *kLogTag = "UiUiShell";

struct Session {
    std::shared_ptr<uiui::AndroidHost> host;
    // 根控制器：五个空白滚动页 + 底栏（TabBar + 选中项药丸）。
    std::shared_ptr<ShellRootViewController> shellRoot;
    jobject hostViewGlobalRef = nullptr;
    jmethodID scheduleFrameMethod = nullptr;
    jmethodID hapticMethod = nullptr;
    jmethodID statusBarStyleMethod = nullptr;
    jmethodID homeIndicatorMethod = nullptr;
    jmethodID tabSelectedMethod = nullptr;
    jmethodID flashEventMethod = nullptr;
    jmethodID settingsEventMethod = nullptr;
    jmethodID discoverEventMethod = nullptr;
    jmethodID subscriptionEventMethod = nullptr;
    jmethodID storagePermissionEventMethod = nullptr;
    jmethodID renderDiagnosticMethod = nullptr;
    jmethodID textInputBeginMethod = nullptr;
    jmethodID textInputHideMethod = nullptr;
    jmethodID textInputSyncMethod = nullptr;
    bool glassPerfInitialized = false;
    double glassPerfLastTreeTime = -1.0;
    double glassPerfLastLogTime = -1.0;
    momui::perf::GlassTreeCounts glassPerfTreeCounts;
    uint64_t glassNestedViolations = 0;
    bool glassBackdropBudgetExceeded = false;
    double glassBackdropUnionMpx = 0.0;
    double glassBackdropAllowedMpx = 0.0;

    ~Session() {
        if (hostViewGlobalRef) {
            if (JNIEnv *env = uiui::android::currentJNIEnv()) {
                env->DeleteGlobalRef(hostViewGlobalRef);
            }
            hostViewGlobalRef = nullptr;
        }
    }
};

// 当前会话指针：渲染诊断 sink 是进程级的，用它把 IPR 失败原因转发给 ShellHostView 落盘。
std::atomic<Session *> gDiagnosticSession{nullptr};

Session *sessionFromHandle(jlong handle) {
    return reinterpret_cast<Session *>(handle);
}

std::string javaStringToUtf8(JNIEnv *env, jstring value) {
    if (!env || !value) {
        return {};
    }
    const jsize length = env->GetStringLength(value);
    const jchar *chars = env->GetStringChars(value, nullptr);
    if (!chars) {
        uiui::android::clearJNIException(env);
        return {};
    }
    std::string out;
    out.reserve(static_cast<size_t>(std::max(jsize(0), length)));
    for (jsize i = 0; i < length; ++i) {
        uint32_t codePoint = chars[i];
        if (codePoint >= 0xD800 && codePoint <= 0xDBFF && i + 1 < length &&
            chars[i + 1] >= 0xDC00 && chars[i + 1] <= 0xDFFF) {
            codePoint = 0x10000 + ((codePoint - 0xD800) << 10) + (chars[++i] - 0xDC00);
        } else if (codePoint >= 0xD800 && codePoint <= 0xDFFF) {
            codePoint = 0xFFFD;
        }
        if (codePoint <= 0x7F) {
            out.push_back(static_cast<char>(codePoint));
        } else if (codePoint <= 0x7FF) {
            out.push_back(static_cast<char>(0xC0 | (codePoint >> 6)));
            out.push_back(static_cast<char>(0x80 | (codePoint & 0x3F)));
        } else if (codePoint <= 0xFFFF) {
            out.push_back(static_cast<char>(0xE0 | (codePoint >> 12)));
            out.push_back(static_cast<char>(0x80 | ((codePoint >> 6) & 0x3F)));
            out.push_back(static_cast<char>(0x80 | (codePoint & 0x3F)));
        } else {
            out.push_back(static_cast<char>(0xF0 | (codePoint >> 18)));
            out.push_back(static_cast<char>(0x80 | ((codePoint >> 12) & 0x3F)));
            out.push_back(static_cast<char>(0x80 | ((codePoint >> 6) & 0x3F)));
            out.push_back(static_cast<char>(0x80 | (codePoint & 0x3F)));
        }
    }
    env->ReleaseStringChars(value, chars);
    return out;
}

jstring utf8ToJavaString(JNIEnv *env, const std::string &value) {
    if (!env) {
        return nullptr;
    }
    std::vector<jchar> chars;
    chars.reserve(value.size());
    size_t i = 0;
    while (i < value.size()) {
        const unsigned char lead = static_cast<unsigned char>(value[i]);
        uint32_t codePoint = 0xFFFD;
        size_t width = 1;
        if (lead <= 0x7F) {
            codePoint = lead;
        } else if ((lead & 0xE0) == 0xC0 && i + 1 < value.size()) {
            width = 2;
            codePoint = ((lead & 0x1Fu) << 6) | (static_cast<unsigned char>(value[i + 1]) & 0x3Fu);
        } else if ((lead & 0xF0) == 0xE0 && i + 2 < value.size()) {
            width = 3;
            codePoint = ((lead & 0x0Fu) << 12) |
                        ((static_cast<unsigned char>(value[i + 1]) & 0x3Fu) << 6) |
                        (static_cast<unsigned char>(value[i + 2]) & 0x3Fu);
        } else if ((lead & 0xF8) == 0xF0 && i + 3 < value.size()) {
            width = 4;
            codePoint = ((lead & 0x07u) << 18) |
                        ((static_cast<unsigned char>(value[i + 1]) & 0x3Fu) << 12) |
                        ((static_cast<unsigned char>(value[i + 2]) & 0x3Fu) << 6) |
                        (static_cast<unsigned char>(value[i + 3]) & 0x3Fu);
        }
        i += width;
        if (codePoint <= 0xFFFF) {
            chars.push_back(static_cast<jchar>(codePoint));
        } else {
            codePoint -= 0x10000;
            chars.push_back(static_cast<jchar>(0xD800 + (codePoint >> 10)));
            chars.push_back(static_cast<jchar>(0xDC00 + (codePoint & 0x3FF)));
        }
    }
    if (chars.empty()) {
        return env->NewString(nullptr, 0);
    }
    return env->NewString(chars.data(), static_cast<jsize>(chars.size()));
}

void observeFrameMetrics(Session *session, const ipr::FrameMetrics &metrics) {
    if (!session || !session->host) {
        return;
    }
    const double now = uiui::AndroidHost::monotonicTimeSeconds();
    if (!session->glassPerfInitialized || metrics.sceneHierarchyEvents > 0 ||
        session->glassPerfLastTreeTime < 0.0 || now - session->glassPerfLastTreeTime >= 0.5) {
        if (const auto &scene = session->host->windowScene()) {
            session->glassPerfTreeCounts = momui::perf::collectGlassTreeCounts(*scene);
            session->glassPerfLastTreeTime = now;
            // 第八十一轮：把结构审计与背板组预算从纯静态工具接入运行期（0.5s 级低频，不占帧内热路径）。
            uint64_t nested = 0;
            for (const auto &window : scene->windows()) {
                if (window && window->windowScene().get() == scene.get()) {
                    nested += momui::NestedGlassAudit::countViolations(window);
                }
            }
            session->glassNestedViolations = nested;
            std::vector<momui::Rect> frames;
            frames.reserve(session->glassPerfTreeCounts.visibleGlassFrames.size());
            for (const auto &f : session->glassPerfTreeCounts.visibleGlassFrames) {
                frames.push_back({f[0], f[1], f[2], f[3]});
            }
            momui::BackdropGroupBudget groupBudget;
            const auto decision = groupBudget.evaluate(
                frames,
                session->glassPerfTreeCounts.windowWidth,
                session->glassPerfTreeCounts.windowHeight
            );
            session->glassBackdropBudgetExceeded = decision.exceeds;
            session->glassBackdropUnionMpx = decision.unionMpx;
            session->glassBackdropAllowedMpx = decision.allowedMpx;
        }
        session->glassPerfInitialized = true;
    }
    auto sample = momui::perf::GlassPerfMonitor::fromFrameMetrics(metrics);
    momui::perf::GlassPerfMonitor::applyTreeCounts(sample, session->glassPerfTreeCounts);
    auto &monitor = momui::perf::GlassPerfMonitor::shared();
    monitor.ingest(sample);

    // 第七十五轮：GlassRenderPolicy 运行期接入。滚动活跃态由页面滚动回调标记，
    // 每帧先做空闲回收，再按单帧提交协议登记玻璃批次并评估页面预算。
    auto &scheduler = momui::GlassRenderScheduler::shared();
    scheduler.tickScrollIdle();
    if (scheduler.beginGlassFrame(sample.frameSequence)) {
        if (sample.glassLayerCount > 0) {
            scheduler.appendGlassSubmission("scene-glass-batch");
        }
        scheduler.endGlassFrame();
    }
    const auto budgetReport = scheduler.evaluateSample(sample);
    scheduler.noteBudgetOutcome(budgetReport, sample.frameTimeMS);

    if (session->glassPerfLastLogTime < 0.0 || now - session->glassPerfLastLogTime >= 2.0) {
        session->glassPerfLastLogTime = now;
        const auto summary = monitor.snapshot();
        std::string line = "GLASS " + momui::perf::GlassPerfMonitor::formatSummary(summary);
        line += " scroll=" + std::string(scheduler.isScrolling() ? "1" : "0");
        line += " budget=" + std::string(budgetReport.passed ? "PASS" : "FAIL");
        line += " throttle=" + std::string(scheduler.ambientThrottled() ? "1" : "0");
        line += " throttleEpisodes=" + std::to_string(scheduler.ambientThrottleEpisodes());
        line += " nested=" + std::to_string(session->glassNestedViolations);
        line += " group=" + std::string(session->glassBackdropBudgetExceeded ? "SPLIT" : "OK");
        line += " unionMpx=" + std::to_string(session->glassBackdropUnionMpx);
        line += " allowedMpx=" + std::to_string(session->glassBackdropAllowedMpx);
        if (!budgetReport.passed && !budgetReport.violations.empty()) {
            line += " violations=";
            for (size_t i = 0; i < budgetReport.violations.size(); ++i) {
                if (i > 0) {
                    line += ";";
                }
                line += budgetReport.violations[i];
            }
        }
        ipr::reportDiagnostic(ipr::DiagnosticLevel::Error, "Perf", std::string_view(line));
    }
}

void registerGraphicsBridge(JNIEnv *env) {
    JavaVM *vm = nullptr;
    if (env->GetJavaVM(&vm) != JNI_OK || !vm) {
        return;
    }
    jclass graphicsClass = env->FindClass("me/ktiays/uiui/AndroidPlatformGraphics");
    if (graphicsClass) {
        uiui::android::setJavaGraphicsBridge(vm, graphicsClass);
        env->DeleteLocalRef(graphicsClass);
    } else {
        env->ExceptionClear();
    }
}

// 渲染诊断 sink：IPR 报错（如场景节点 Failed、errorSurface 回退）同时写 logcat 与 App 日志文件。
// 先输出 logcat（等价原 Android sink），再经 JNI 通知 ShellHostView 落盘 MOM/Logs/render.log。
void installRenderDiagnosticSink() {
    ipr::setDiagnosticSink([](const ipr::Diagnostic &diagnostic) {
        // 性能诊断（Perf 类别）是常开审计信息，用 INFO 写 logcat，不冒充渲染 Error 告警。
        const bool perfDiagnostic = diagnostic.category && std::strcmp(diagnostic.category, "Perf") == 0;
        const int priority = perfDiagnostic ? ANDROID_LOG_INFO :
            diagnostic.level == ipr::DiagnosticLevel::Error ? ANDROID_LOG_ERROR :
            diagnostic.level == ipr::DiagnosticLevel::Misuse ? ANDROID_LOG_WARN : ANDROID_LOG_DEBUG;
        const auto line = ipr::diagnostics::message(diagnostic.category, ": ", diagnostic.message);
        __android_log_write(priority, "IPR", line.c_str());
        static thread_local bool inSink = false;
        if (inSink) {
            return;
        }
        Session *session = gDiagnosticSession.load();
        if (!session || !session->hostViewGlobalRef || !session->renderDiagnosticMethod) {
            return;
        }
        JNIEnv *env = uiui::android::currentJNIEnv();
        if (!env) {
            return;
        }
        inSink = true;
        if (jstring message = env->NewStringUTF(line.c_str())) {
            env->CallVoidMethod(session->hostViewGlobalRef, session->renderDiagnosticMethod, message);
            env->DeleteLocalRef(message);
        }
        uiui::android::clearJNIException(env);
        inSink = false;
    });
}

// 用户点按底栏：native UI 线程（Android 主线程）同步回调 ShellHostView.onTabSelectedFromNative。
void notifyTabSelected(Session *session, size_t index) {
    JNIEnv *env = uiui::android::currentJNIEnv();
    if (env && session->hostViewGlobalRef && session->tabSelectedMethod) {
        env->CallVoidMethod(
            session->hostViewGlobalRef, session->tabSelectedMethod, static_cast<jint>(index)
        );
        uiui::android::clearJNIException(env);
    }
}

// 快闪页用户事件：native UI 线程同步回调 ShellHostView.onFlashEventFromNative(String)。
void notifyFlashEvent(Session *session, const std::string &event) {
    JNIEnv *env = uiui::android::currentJNIEnv();
    if (env && session->hostViewGlobalRef && session->flashEventMethod) {
        jstring message = env->NewStringUTF(event.c_str());
        if (message) {
            env->CallVoidMethod(session->hostViewGlobalRef, session->flashEventMethod, message);
            env->DeleteLocalRef(message);
        }
        uiui::android::clearJNIException(env);
    }
}

// 设置页用户事件：native UI 线程同步回调 ShellHostView.onSettingsEventFromNative(String)。
void notifySettingsEvent(Session *session, const std::string &event) {
    JNIEnv *env = uiui::android::currentJNIEnv();
    if (env && session->hostViewGlobalRef && session->settingsEventMethod) {
        jstring message = env->NewStringUTF(event.c_str());
        if (message) {
            env->CallVoidMethod(session->hostViewGlobalRef, session->settingsEventMethod, message);
            env->DeleteLocalRef(message);
        }
        uiui::android::clearJNIException(env);
    }
}

// 发现页用户事件：native UI 线程同步回调 ShellHostView.onDiscoverEventFromNative(String)。
void notifyDiscoverEvent(Session *session, const std::string &event) {
    JNIEnv *env = uiui::android::currentJNIEnv();
    if (env && session->hostViewGlobalRef && session->discoverEventMethod) {
        jstring message = env->NewStringUTF(event.c_str());
        if (message) {
            env->CallVoidMethod(session->hostViewGlobalRef, session->discoverEventMethod, message);
            env->DeleteLocalRef(message);
        }
        uiui::android::clearJNIException(env);
    }
}

// 订阅页用户事件：native UI 线程同步回调 ShellHostView.onSubscriptionEventFromNative(String)。
void notifySubscriptionEvent(Session *session, const std::string &event) {
    JNIEnv *env = uiui::android::currentJNIEnv();
    if (env && session->hostViewGlobalRef && session->subscriptionEventMethod) {
        jstring message = env->NewStringUTF(event.c_str());
        if (message) {
            env->CallVoidMethod(session->hostViewGlobalRef, session->subscriptionEventMethod, message);
            env->DeleteLocalRef(message);
        }
        uiui::android::clearJNIException(env);
    }
}

// 启动文件夹权限弹窗事件：native UI 线程同步回调 ShellHostView.onStoragePermissionEventFromNative(String)。
void notifyStoragePermissionEvent(Session *session, const std::string &event) {
    JNIEnv *env = uiui::android::currentJNIEnv();
    if (env && session->hostViewGlobalRef && session->storagePermissionEventMethod) {
        jstring message = env->NewStringUTF(event.c_str());
        if (message) {
            env->CallVoidMethod(session->hostViewGlobalRef, session->storagePermissionEventMethod, message);
            env->DeleteLocalRef(message);
        }
        uiui::android::clearJNIException(env);
    }
}

uiui::UserInterfaceStyle toUserInterfaceStyle(jint appearance) {
    switch (appearance) {
        case 1: return uiui::UserInterfaceStyle::Light;
        case 2: return uiui::UserInterfaceStyle::Dark;
        default: return uiui::UserInterfaceStyle::Unspecified;
    }
}

} // namespace

extern "C" {

JNIEXPORT jint JNICALL JNI_OnLoad(JavaVM *vm, void *) {
    JNIEnv *env = nullptr;
    if (vm->GetEnv(reinterpret_cast<void **>(&env), JNI_VERSION_1_6) != JNI_OK || !env) {
        return JNI_ERR;
    }
    jclass graphicsClass = env->FindClass("me/ktiays/uiui/AndroidPlatformGraphics");
    if (graphicsClass) {
        uiui::android::setJavaGraphicsBridge(vm, graphicsClass);
        env->DeleteLocalRef(graphicsClass);
    } else {
        env->ExceptionClear();
    }
    return JNI_VERSION_1_6;
}

JNIEXPORT jlong JNICALL
Java_com_hzs_mo_ui_host_UiUiNative_createSession(JNIEnv *env, jclass, jobject hostView) {
    registerGraphicsBridge(env);

    auto session = std::make_unique<Session>();
    if (hostView) {
        session->hostViewGlobalRef = env->NewGlobalRef(hostView);
        jclass viewClass = env->GetObjectClass(hostView);
        if (viewClass) {
            session->scheduleFrameMethod = env->GetMethodID(viewClass, "scheduleFrame", "()V");
            session->hapticMethod = env->GetMethodID(viewClass, "performUiUiHaptic", "(ID)V");
            session->statusBarStyleMethod =
                env->GetMethodID(viewClass, "onStatusBarStyleFromNative", "(I)V");
            session->homeIndicatorMethod =
                env->GetMethodID(viewClass, "onHomeIndicatorAutoHiddenFromNative", "(Z)V");
            // ShellHostView（UiUiHostView 的子类）新增的底栏选中回调；找不到时保持为空，
            // 底栏仍可切换页面，只是不回传状态层。
            session->tabSelectedMethod =
                env->GetMethodID(viewClass, "onTabSelectedFromNative", "(I)V");
            session->flashEventMethod =
                env->GetMethodID(viewClass, "onFlashEventFromNative", "(Ljava/lang/String;)V");
            session->settingsEventMethod =
                env->GetMethodID(viewClass, "onSettingsEventFromNative", "(Ljava/lang/String;)V");
            session->discoverEventMethod =
                env->GetMethodID(viewClass, "onDiscoverEventFromNative", "(Ljava/lang/String;)V");
            session->subscriptionEventMethod =
                env->GetMethodID(viewClass, "onSubscriptionEventFromNative", "(Ljava/lang/String;)V");
            session->storagePermissionEventMethod =
                env->GetMethodID(viewClass, "onStoragePermissionEventFromNative", "(Ljava/lang/String;)V");
            session->renderDiagnosticMethod =
                env->GetMethodID(viewClass, "onNativeRenderDiagnosticFromNative", "(Ljava/lang/String;)V");
            session->textInputBeginMethod =
                env->GetMethodID(viewClass, "onBeginTextInputFromNative", "(IILjava/lang/String;Z)V");
            session->textInputHideMethod =
                env->GetMethodID(viewClass, "onEndTextInputFromNative", "()V");
            session->textInputSyncMethod =
                env->GetMethodID(viewClass, "onSyncTextInputFromNative", "(Ljava/lang/String;)V");
            env->DeleteLocalRef(viewClass);
        }
        uiui::android::clearJNIException(env);
    }

    Session *rawSession = session.get();
    session->host = uiui::AndroidHost::create(
        uiui::AndroidHost::Options{},
        nullptr,
        [rawSession]() -> std::shared_ptr<uiui::ViewController> {
            try {
                // 根控制器自己负责构建页面与底栏；模板（图标 + 中文标题）在这里一次性栅格化。
                auto controller = std::make_shared<ShellRootViewController>(
                    [rawSession](size_t index) { notifyTabSelected(rawSession, index); },
                    [rawSession](const std::string &event) { notifyFlashEvent(rawSession, event); },
                    [rawSession](const std::string &event) { notifySettingsEvent(rawSession, event); },
                    [rawSession](const std::string &event) { notifyDiscoverEvent(rawSession, event); },
                    [rawSession](const std::string &event) { notifySubscriptionEvent(rawSession, event); },
                    [rawSession](const std::string &event) { notifyStoragePermissionEvent(rawSession, event); }
                );
                rawSession->shellRoot = controller;
                return controller;
            } catch (const std::exception &error) {
                __android_log_print(
                    ANDROID_LOG_ERROR, kLogTag, "ShellRootViewController creation failed: %s", error.what()
                );
                return nullptr;
            } catch (...) {
                __android_log_print(
                    ANDROID_LOG_ERROR, kLogTag, "ShellRootViewController creation failed: unknown error"
                );
                return nullptr;
            }
        }
    );
    if (!session->host) {
        return 0;
    }
    // AndroidHost::create 已装过默认 sink（仅写 logcat），这里覆盖为「logcat + App 日志文件」。
    gDiagnosticSession.store(session.get());
    installRenderDiagnosticSink();

    session->host->setWakeCallback([rawSession] {
        JNIEnv *cbEnv = uiui::android::currentJNIEnv();
        if (cbEnv && rawSession->hostViewGlobalRef && rawSession->scheduleFrameMethod) {
            cbEnv->CallVoidMethod(rawSession->hostViewGlobalRef, rawSession->scheduleFrameMethod);
            uiui::android::clearJNIException(cbEnv);
        }
    });

    uiui::AndroidTextInputBridge::shared()->setOnShowKeyboard([rawSession](const uiui::TextInputView &input) {
        JNIEnv *cbEnv = uiui::android::currentJNIEnv();
        if (cbEnv && rawSession->hostViewGlobalRef && rawSession->textInputBeginMethod) {
            jstring initial = utf8ToJavaString(cbEnv, input.text());
            if (initial) {
                cbEnv->CallVoidMethod(
                    rawSession->hostViewGlobalRef,
                    rawSession->textInputBeginMethod,
                    static_cast<jint>(input.keyboardType()),
                    static_cast<jint>(input.returnKeyType()),
                    initial,
                    input.isSecureTextEntry() ? JNI_TRUE : JNI_FALSE
                );
                cbEnv->DeleteLocalRef(initial);
            }
            uiui::android::clearJNIException(cbEnv);
        }
    });
    uiui::AndroidTextInputBridge::shared()->setOnHideKeyboard([rawSession]() {
        JNIEnv *cbEnv = uiui::android::currentJNIEnv();
        if (cbEnv && rawSession->hostViewGlobalRef && rawSession->textInputHideMethod) {
            cbEnv->CallVoidMethod(rawSession->hostViewGlobalRef, rawSession->textInputHideMethod);
            uiui::android::clearJNIException(cbEnv);
        }
    });
    uiui::AndroidTextInputBridge::shared()->setOnSyncText([rawSession](const std::string &text) {
        JNIEnv *cbEnv = uiui::android::currentJNIEnv();
        if (cbEnv && rawSession->hostViewGlobalRef && rawSession->textInputSyncMethod) {
            if (jstring value = utf8ToJavaString(cbEnv, text)) {
                cbEnv->CallVoidMethod(rawSession->hostViewGlobalRef, rawSession->textInputSyncMethod, value);
                cbEnv->DeleteLocalRef(value);
            }
            uiui::android::clearJNIException(cbEnv);
        }
    });

    session->host->setFrameMetricsObserver([rawSession](const ipr::FrameMetrics &metrics) {
        observeFrameMetrics(rawSession, metrics);
    });

    session->host->setHapticCallback([rawSession](int kind, double intensity) {
        JNIEnv *cbEnv = uiui::android::currentJNIEnv();
        if (cbEnv && rawSession->hostViewGlobalRef && rawSession->hapticMethod) {
            cbEnv->CallVoidMethod(
                rawSession->hostViewGlobalRef,
                rawSession->hapticMethod,
                static_cast<jint>(kind),
                static_cast<jdouble>(intensity)
            );
            uiui::android::clearJNIException(cbEnv);
        }
    });

    session->host->setStatusBarStyleCallback([rawSession](uiui::StatusBarStyle style) {
        JNIEnv *cbEnv = uiui::android::currentJNIEnv();
        if (cbEnv && rawSession->hostViewGlobalRef && rawSession->statusBarStyleMethod) {
            cbEnv->CallVoidMethod(
                rawSession->hostViewGlobalRef, rawSession->statusBarStyleMethod, static_cast<jint>(style)
            );
            uiui::android::clearJNIException(cbEnv);
        }
    });

    session->host->setHomeIndicatorAutoHiddenCallback([rawSession](bool autoHidden) {
        JNIEnv *cbEnv = uiui::android::currentJNIEnv();
        if (cbEnv && rawSession->hostViewGlobalRef && rawSession->homeIndicatorMethod) {
            cbEnv->CallVoidMethod(
                rawSession->hostViewGlobalRef,
                rawSession->homeIndicatorMethod,
                autoHidden ? JNI_TRUE : JNI_FALSE
            );
            uiui::android::clearJNIException(cbEnv);
        }
    });

    return reinterpret_cast<jlong>(session.release());
}

JNIEXPORT void JNICALL
Java_com_hzs_mo_ui_host_UiUiNative_destroySession(JNIEnv *, jclass, jlong handle) {
    Session *session = sessionFromHandle(handle);
    if (!session) {
        return;
    }
    Session *expected = session;
    gDiagnosticSession.compare_exchange_strong(expected, nullptr);
    uiui::AndroidTextInputBridge::shared()->detach();
    uiui::AndroidTextInputBridge::shared()->setOnShowKeyboard({});
    uiui::AndroidTextInputBridge::shared()->setOnHideKeyboard({});
    uiui::AndroidTextInputBridge::shared()->setOnSyncText({});
    if (session->host) {
        session->host->setFrameMetricsObserver({});
    }
    session->shellRoot.reset();
    delete session;
}

JNIEXPORT void JNICALL Java_com_hzs_mo_ui_host_UiUiNative_nativeTextInputEvent(
    JNIEnv *env, jclass, jlong handle, jint kind, jstring text, jint arg0, jint arg1
) {
    Session *session = sessionFromHandle(handle);
    if (!session) {
        return;
    }
    const std::string utf8 = text ? javaStringToUtf8(env, text) : std::string();
    uiui::AndroidTextInputBridge::shared()->handleEvent(
        static_cast<uiui::AndroidTextInputEvent>(kind), utf8,
        static_cast<int>(arg0), static_cast<int>(arg1)
    );
}

JNIEXPORT void JNICALL Java_com_hzs_mo_ui_host_UiUiNative_attachSurface(
    JNIEnv *env, jclass, jlong handle, jobject surface, jint width, jint height
) {
    Session *session = sessionFromHandle(handle);
    if (!session || !session->host || !surface) {
        return;
    }
    ANativeWindow *window = ANativeWindow_fromSurface(env, surface);
    if (!window) {
        return;
    }
    session->host->attachSurface(window, width, height);
    ANativeWindow_release(window);
}

JNIEXPORT void JNICALL Java_com_hzs_mo_ui_host_UiUiNative_resizeSurface(
    JNIEnv *, jclass, jlong handle, jint width, jint height
) {
    Session *session = sessionFromHandle(handle);
    if (!session || !session->host) {
        return;
    }
    session->host->resizeSurface(width, height);
}

// 回到前台且 Surface 尺寸未变：只请求 native 标记重绘并唤醒帧调度，不重复重建交换链。
JNIEXPORT void JNICALL
Java_com_hzs_mo_ui_host_UiUiNative_requestRedraw(JNIEnv *, jclass, jlong handle) {
    Session *session = sessionFromHandle(handle);
    if (!session || !session->host) {
        return;
    }
    session->host->requestRedraw();
}

JNIEXPORT void JNICALL
Java_com_hzs_mo_ui_host_UiUiNative_detachSurface(JNIEnv *, jclass, jlong handle) {
    Session *session = sessionFromHandle(handle);
    if (!session || !session->host) {
        return;
    }
    session->host->detachSurface();
}

JNIEXPORT void JNICALL
Java_com_hzs_mo_ui_host_UiUiNative_trimMemory(JNIEnv *, jclass, jlong handle) {
    Session *session = sessionFromHandle(handle);
    if (!session || !session->host) {
        return;
    }
    session->host->trimMemory();
    mom::AsyncImageDecoder::shared().trimMemory();
}

JNIEXPORT jboolean JNICALL
Java_com_hzs_mo_ui_host_UiUiNative_tick(JNIEnv *, jclass, jlong handle, jdouble frameTimeSeconds) {
    Session *session = sessionFromHandle(handle);
    if (!session || !session->host) {
        return JNI_FALSE;
    }
    const bool result = session->host->tick(frameTimeSeconds);
    return result ? JNI_TRUE : JNI_FALSE;
}

// 显示刷新率（Hz）：同步到 AndroidHost 的 FrameTargetClock，首帧即按 120 Hz 节拍推进动画。
JNIEXPORT void JNICALL
Java_com_hzs_mo_ui_host_UiUiNative_setDisplayRefreshRate(JNIEnv *, jclass, jlong handle, jdouble hz) {
    Session *session = sessionFromHandle(handle);
    if (!session || !session->host) return;
    session->host->setDisplayRefreshRate(hz);
}

// 自适应刷新率回退阶梯（按显示模式降序，如 [120, 90, 60]）；native 在连续慢帧窗口后自动降档。
JNIEXPORT void JNICALL
Java_com_hzs_mo_ui_host_UiUiNative_setRefreshFallbackRates(JNIEnv *env, jclass, jlong handle, jdoubleArray rates) {
    Session *session = sessionFromHandle(handle);
    if (!session || !session->host || !rates) return;
    const jsize count = env->GetArrayLength(rates);
    if (count <= 0) return;
    std::vector<jdouble> raw(static_cast<size_t>(count));
    env->GetDoubleArrayRegion(rates, 0, count, raw.data());
    std::vector<double> ladder(raw.begin(), raw.end());
    session->host->setRefreshFallbackRates(ladder);
}

// 当前自适应渲染目标刷新率（Hz），Kotlin 定时同步给 Surface.setFrameRate。
JNIEXPORT jdouble JNICALL
Java_com_hzs_mo_ui_host_UiUiNative_getEffectiveRefreshRate(JNIEnv *, jclass, jlong handle) {
    Session *session = sessionFromHandle(handle);
    if (!session || !session->host) return 0.0;
    return session->host->effectiveRefreshRate();
}

// 外观覆盖：只在主线程调用；UiUi 会在下一帧按新的 TraitCollection 重新解析颜色。
JNIEXPORT void JNICALL
Java_com_hzs_mo_ui_host_UiUiNative_setAppearance(JNIEnv *, jclass, jlong handle, jint appearance) {
    Session *session = sessionFromHandle(handle);
    if (!session || !session->shellRoot) {
        return;
    }
    session->shellRoot->setOverrideUserInterfaceStyle(toUserInterfaceStyle(appearance));
}

// 第六十一轮：Kotlin 宿主上报折叠屏硬件能力与系统字体缩放。
// fontScale 写入全局令牌并让页面重建时重新算字号；foldableHardware 只影响分档判定（不改像素/密度）。
JNIEXPORT void JNICALL
Java_com_hzs_mo_ui_host_UiUiNative_setLayoutEnvironment(JNIEnv *, jclass, jlong handle, jboolean foldableHardware, jdouble fontScale) {
    mom::layout::setFoldableHardware(foldableHardware == JNI_TRUE);
    mom::design::setUserFontScale(fontScale);
    Session *session = sessionFromHandle(handle);
    if (!session || !session->host) return;
    session->host->requestRedraw();
}

JNIEXPORT void JNICALL
Java_com_hzs_mo_ui_host_UiUiNative_setReduceMotion(JNIEnv *, jclass, jlong handle, jboolean reduceMotion) {
    momui::GlassEnvironment::shared().setReduceMotion(reduceMotion == JNI_TRUE);
    Session *session = sessionFromHandle(handle);
    if (session && session->host) session->host->requestRedraw();
}

// iOS DynamicBackground 同款根画布：只更新根视图动态背景，不重建任何业务页。
JNIEXPORT void JNICALL
Java_com_hzs_mo_ui_host_UiUiNative_setDynamicBackground(JNIEnv *env, jclass, jlong handle, jboolean enabled, jstring style) {
    Session *session = sessionFromHandle(handle);
    if (!session || !session->shellRoot) return;
    std::string text;
    if (style) {
        const char *chars = env->GetStringUTFChars(style, nullptr);
        if (chars) {
            text.assign(chars);
            env->ReleaseStringUTFChars(style, chars);
        }
    }
    int styleIndex = 0;
    if (text == "iridescence") styleIndex = 1;
    else if (text == "northernLights") styleIndex = 2;
    session->shellRoot->setDynamicBackground(enabled == JNI_TRUE, styleIndex);
}

// 底栏选中 tab（0=媒体库，1=快闪，2=发现，3=订阅，4=设置）：状态层下发，不回传 Kotlin。
JNIEXPORT void JNICALL
Java_com_hzs_mo_ui_host_UiUiNative_setSelectedTab(JNIEnv *, jclass, jlong handle, jint index) {
    Session *session = sessionFromHandle(handle);
    if (!session || !session->shellRoot || index < 0) {
        return;
    }
    session->shellRoot->selectTab(static_cast<size_t>(index));
}

// ---- 快闪页桥接（全部在主线程调用；状态只向下流，事件经 onFlashEventFromNative 向上流）----

JNIEXPORT void JNICALL
Java_com_hzs_mo_ui_host_UiUiNative_setFlashState(JNIEnv *env, jclass, jlong handle, jstring payload) {
    Session *session = sessionFromHandle(handle);
    if (!session || !session->shellRoot || !payload) {
        return;
    }
    const auto flash = session->shellRoot->flashPage();
    if (!flash) {
        return;
    }
    const char *chars = env->GetStringUTFChars(payload, nullptr);
    if (!chars) {
        return;
    }
    std::string text(chars);
    env->ReleaseStringUTFChars(payload, chars);
    flash->applyState(text);
}

JNIEXPORT void JNICALL Java_com_hzs_mo_ui_host_UiUiNative_setFlashThumbnail(
    JNIEnv *env, jclass, jlong handle, jint itemId, jbyteArray jpeg
) {
    Session *session = sessionFromHandle(handle);
    if (!session || !session->shellRoot || !jpeg) {
        return;
    }
    const auto flash = session->shellRoot->flashPage();
    if (!flash) {
        return;
    }
    const jsize length = env->GetArrayLength(jpeg);
    if (length <= 0) {
        return;
    }
    std::vector<uint8_t> bytes(static_cast<size_t>(length));
    env->GetByteArrayRegion(jpeg, 0, length, reinterpret_cast<jbyte *>(bytes.data()));
    uiui::android::clearJNIException(env);
    flash->setThumbnail(static_cast<int>(itemId), bytes.data(), bytes.size());
}

JNIEXPORT void JNICALL Java_com_hzs_mo_ui_host_UiUiNative_presentFlashImage(
    JNIEnv *env, jclass, jlong handle, jstring key, jbyteArray imageBytes
) {
    Session *session = sessionFromHandle(handle);
    if (!session || !session->shellRoot || !key) {
        return;
    }
    const auto flash = session->shellRoot->flashPage();
    if (!flash) {
        return;
    }
    const char *keyChars = env->GetStringUTFChars(key, nullptr);
    if (!keyChars) {
        return;
    }
    std::string keyText(keyChars);
    env->ReleaseStringUTFChars(key, keyChars);
    if (!imageBytes) {
        flash->presentFlashImage(keyText, nullptr, 0);
        return;
    }
    const jsize length = env->GetArrayLength(imageBytes);
    if (length <= 0) {
        flash->presentFlashImage(keyText, nullptr, 0);
        return;
    }
    std::vector<uint8_t> bytes(static_cast<size_t>(length));
    env->GetByteArrayRegion(imageBytes, 0, length, reinterpret_cast<jbyte *>(bytes.data()));
    uiui::android::clearJNIException(env);
    flash->presentFlashImage(keyText, bytes.data(), bytes.size());
}

JNIEXPORT void JNICALL Java_com_hzs_mo_ui_host_UiUiNative_presentFlashFrame(
    JNIEnv *env, jclass, jlong handle, jint itemId, jint width, jint height, jbyteArray rgba
) {
    Session *session = sessionFromHandle(handle);
    if (!session || !session->shellRoot || !rgba || width <= 0 || height <= 0) {
        return;
    }
    const auto flash = session->shellRoot->flashPage();
    if (!flash) {
        return;
    }
    const jsize length = env->GetArrayLength(rgba);
    const size_t expected = static_cast<size_t>(width) * static_cast<size_t>(height) * 4;
    if (length <= 0 || static_cast<size_t>(length) < expected) {
        return;
    }
    // 直接钉住 Java byte[] 的原始地址交给 FrameImageSource::update 原地转换，省掉每帧 ~0.9MB 的
    // 中间 std::vector 分配 + 拷贝；只读使用，释放时 JNI_ABORT 不做回写。
    jbyte *raw = env->GetByteArrayElements(rgba, nullptr);
    if (!raw) {
        uiui::android::clearJNIException(env);
        return;
    }
    flash->presentFrame(
        static_cast<int>(itemId), static_cast<int>(width), static_cast<int>(height),
        reinterpret_cast<const uint8_t *>(raw), expected
    );
    env->ReleaseByteArrayElements(rgba, raw, JNI_ABORT);
    uiui::android::clearJNIException(env);
}

JNIEXPORT void JNICALL Java_com_hzs_mo_ui_host_UiUiNative_setFlashProgress(
    JNIEnv *, jclass, jlong handle, jlong positionMs, jlong durationMs, jboolean paused
) {
    Session *session = sessionFromHandle(handle);
    if (!session || !session->shellRoot) {
        return;
    }
    const auto flash = session->shellRoot->flashPage();
    if (!flash) {
        return;
    }
    flash->setProgress(
        static_cast<long long>(positionMs), static_cast<long long>(durationMs), paused != JNI_FALSE
    );
}

JNIEXPORT void JNICALL Java_com_hzs_mo_ui_host_UiUiNative_setFlashSearchInput(
    JNIEnv *env, jclass, jlong handle, jstring text
) {
    Session *session = sessionFromHandle(handle);
    if (!session || !session->shellRoot || !text) {
        return;
    }
    const auto flash = session->shellRoot->flashPage();
    if (!flash) {
        return;
    }
    const char *chars = env->GetStringUTFChars(text, nullptr);
    if (!chars) {
        uiui::android::clearJNIException(env);
        return;
    }
    flash->setSearchInput(std::string(chars));
    env->ReleaseStringUTFChars(text, chars);
}

JNIEXPORT void JNICALL Java_com_hzs_mo_ui_host_UiUiNative_setFlashVideoSize(
    JNIEnv *, jclass, jlong handle, jint itemId, jint width, jint height
) {
    Session *session = sessionFromHandle(handle);
    if (!session || !session->shellRoot || width <= 0 || height <= 0) {
        return;
    }
    const auto flash = session->shellRoot->flashPage();
    if (!flash) {
        return;
    }
    flash->setVideoSize(static_cast<int>(itemId), static_cast<int>(width), static_cast<int>(height));
}

// ---- 设置页桥接（全部在主线程调用；payload 为 SettingsUiState.toNativePayload 的 key=value 行）----

JNIEXPORT void JNICALL
Java_com_hzs_mo_ui_host_UiUiNative_setSettingsState(JNIEnv *env, jclass, jlong handle, jstring payload) {
    Session *session = sessionFromHandle(handle);
    if (!session || !session->shellRoot || !payload) {
        return;
    }
    const auto page = session->shellRoot->settingsPage();
    if (!page) {
        return;
    }
    const char *chars = env->GetStringUTFChars(payload, nullptr);
    if (!chars) {
        return;
    }
    std::string text(chars);
    env->ReleaseStringUTFChars(payload, chars);
    page->applyState(text);
}

// 设置页下载进度直推（0-100）：不重建设置页与更新 Sheet 的液态玻璃视图树。
JNIEXPORT void JNICALL
Java_com_hzs_mo_ui_host_UiUiNative_setSettingsProgress(JNIEnv *, jclass, jlong handle, jint progress) {
    Session *session = sessionFromHandle(handle);
    if (!session || !session->shellRoot) return;
    const auto page = session->shellRoot->settingsPage();
    if (page) page->setUpdateProgress(static_cast<int>(progress));
}

// ---- 发现页 / 订阅页桥接（状态向下；事件经 onDiscoverEventFromNative / onSubscriptionEventFromNative 向上）----

JNIEXPORT void JNICALL
Java_com_hzs_mo_ui_host_UiUiNative_setDiscoverState(JNIEnv *env, jclass, jlong handle, jstring payload) {
    Session *session = sessionFromHandle(handle);
    if (!session || !session->shellRoot || !payload) return;
    const auto page = session->shellRoot->discoverPage();
    if (!page) return;
    const char *chars = env->GetStringUTFChars(payload, nullptr);
    if (!chars) return;
    std::string text(chars);
    env->ReleaseStringUTFChars(payload, chars);
    page->applyState(text);
}

JNIEXPORT void JNICALL
Java_com_hzs_mo_ui_host_UiUiNative_updateDiscoverCover(JNIEnv *env, jclass, jlong handle, jstring path) {
    Session *session = sessionFromHandle(handle);
    if (!session || !session->shellRoot || !path) return;
    const auto page = session->shellRoot->discoverPage();
    if (!page) return;
    const char *chars = env->GetStringUTFChars(path, nullptr);
    if (!chars) return;
    std::string text(chars);
    env->ReleaseStringUTFChars(path, chars);
    page->updateCoverImage(text);
}

JNIEXPORT void JNICALL Java_com_hzs_mo_ui_host_UiUiNative_presentDiscoverFrame(
    JNIEnv *env, jclass, jlong handle, jint width, jint height, jbyteArray rgba
) {
    Session *session = sessionFromHandle(handle);
    if (!session || !session->shellRoot || !rgba || width <= 0 || height <= 0) return;
    const auto page = session->shellRoot->discoverPage();
    if (!page) return;
    const jsize length = env->GetArrayLength(rgba);
    const size_t expected = static_cast<size_t>(width) * static_cast<size_t>(height) * 4;
    if (length <= 0 || static_cast<size_t>(length) < expected) return;
    jbyte *raw = env->GetByteArrayElements(rgba, nullptr);
    if (!raw) {
        uiui::android::clearJNIException(env);
        return;
    }
    page->presentOneFrame(
        static_cast<int>(width), static_cast<int>(height),
        reinterpret_cast<const uint8_t *>(raw), expected
    );
    env->ReleaseByteArrayElements(rgba, raw, JNI_ABORT);
    uiui::android::clearJNIException(env);
}

JNIEXPORT void JNICALL Java_com_hzs_mo_ui_host_UiUiNative_setDiscoverOneProgress(
    JNIEnv *, jclass, jlong handle, jlong positionMs, jlong durationMs, jboolean paused
) {
    Session *session = sessionFromHandle(handle);
    if (!session || !session->shellRoot) return;
    const auto page = session->shellRoot->discoverPage();
    if (!page) return;
    page->setOnePlaybackProgress(
        static_cast<long long>(positionMs), static_cast<long long>(durationMs), paused == JNI_TRUE
    );
}

JNIEXPORT void JNICALL Java_com_hzs_mo_ui_host_UiUiNative_setDiscoverOneLive(
    JNIEnv *env, jclass, jlong handle, jlong networkSpeedBps, jstring caption, jstring subtitleStatus,
    jstring tracksData, jstring statsData
) {
    Session *session = sessionFromHandle(handle);
    if (!session || !session->shellRoot) return;
    const auto page = session->shellRoot->discoverPage();
    if (!page) return;
    const auto readString = [env](jstring value) {
        std::string text;
        if (value) {
            const char *chars = env->GetStringUTFChars(value, nullptr);
            if (chars) {
                text = chars;
                env->ReleaseStringUTFChars(value, chars);
            } else {
                uiui::android::clearJNIException(env);
            }
        }
        return text;
    };
    page->setOnePlayerLive(
        static_cast<long long>(networkSpeedBps),
        readString(caption), readString(subtitleStatus), readString(tracksData), readString(statsData)
    );
}

JNIEXPORT void JNICALL
Java_com_hzs_mo_ui_host_UiUiNative_setSubscriptionState(JNIEnv *env, jclass, jlong handle, jstring payload) {
    Session *session = sessionFromHandle(handle);
    if (!session || !session->shellRoot || !payload) return;
    const auto page = session->shellRoot->subscriptionPage();
    if (!page) return;
    const char *chars = env->GetStringUTFChars(payload, nullptr);
    if (!chars) return;
    std::string text(chars);
    env->ReleaseStringUTFChars(payload, chars);
    page->applyState(text);
}

JNIEXPORT void JNICALL Java_com_hzs_mo_ui_host_UiUiNative_presentSubscriptionFrame(
    JNIEnv *env, jclass, jlong handle, jint width, jint height, jbyteArray rgba
) {
    Session *session = sessionFromHandle(handle);
    if (!session || !session->shellRoot || !rgba || width <= 0 || height <= 0) return;
    const auto page = session->shellRoot->subscriptionPage();
    if (!page) return;
    const jsize length = env->GetArrayLength(rgba);
    const size_t expected = static_cast<size_t>(width) * static_cast<size_t>(height) * 4;
    if (length <= 0 || static_cast<size_t>(length) < expected) return;
    jbyte *raw = env->GetByteArrayElements(rgba, nullptr);
    if (!raw) {
        uiui::android::clearJNIException(env);
        return;
    }
    page->presentPlayerFrame(
        static_cast<int>(width), static_cast<int>(height),
        reinterpret_cast<const uint8_t *>(raw), expected
    );
    env->ReleaseByteArrayElements(rgba, raw, JNI_ABORT);
    uiui::android::clearJNIException(env);
}

JNIEXPORT void JNICALL Java_com_hzs_mo_ui_host_UiUiNative_setSubscriptionPlayerProgress(
    JNIEnv *, jclass, jlong handle, jlong positionMs, jlong durationMs, jboolean paused
) {
    Session *session = sessionFromHandle(handle);
    if (!session || !session->shellRoot) return;
    const auto page = session->shellRoot->subscriptionPage();
    if (!page) return;
    page->setPlayerProgress(
        static_cast<long long>(positionMs), static_cast<long long>(durationMs), paused == JNI_TRUE
    );
}

JNIEXPORT void JNICALL
Java_com_hzs_mo_ui_host_UiUiNative_updateSubscriptionCover(JNIEnv *env, jclass, jlong handle, jstring path) {
    Session *session = sessionFromHandle(handle);
    if (!session || !session->shellRoot || !path) return;
    const auto page = session->shellRoot->subscriptionPage();
    if (!page) return;
    const char *chars = env->GetStringUTFChars(path, nullptr);
    if (!chars) return;
    std::string text(chars);
    env->ReleaseStringUTFChars(path, chars);
    page->updateCoverImage(text);
}

JNIEXPORT void JNICALL
Java_com_hzs_mo_ui_host_UiUiNative_showStoragePermissionPrompt(
    JNIEnv *env, jclass, jlong handle, jstring payload
) {
    Session *session = sessionFromHandle(handle);
    if (!session || !session->shellRoot) return;
    std::string text;
    if (payload) {
        const char *chars = env->GetStringUTFChars(payload, nullptr);
        if (chars) {
            text.assign(chars);
            env->ReleaseStringUTFChars(payload, chars);
        }
    }
    session->shellRoot->showStoragePermissionPrompt(text);
}

JNIEXPORT void JNICALL
Java_com_hzs_mo_ui_host_UiUiNative_hideStoragePermissionPrompt(JNIEnv *, jclass, jlong handle) {
    Session *session = sessionFromHandle(handle);
    if (!session || !session->shellRoot) return;
    session->shellRoot->hideStoragePermissionPrompt(true);
}

JNIEXPORT void JNICALL Java_com_hzs_mo_ui_host_UiUiNative_updateEnvironment(
    JNIEnv *,
    jclass,
    jlong handle,
    jdouble displayScale,
    jboolean systemDarkMode,
    jboolean rightToLeft,
    jdouble safeTop,
    jdouble safeLeft,
    jdouble safeBottom,
    jdouble safeRight,
    jdouble displayCornerRadius
) {
    Session *session = sessionFromHandle(handle);
    if (!session || !session->host) {
        return;
    }
    session->host->updateEnvironment(
        displayScale,
        systemDarkMode == JNI_TRUE,
        rightToLeft == JNI_TRUE,
        uiui::EdgeInsets{safeTop, safeLeft, safeBottom, safeRight},
        displayCornerRadius
    );
}

JNIEXPORT void JNICALL Java_com_hzs_mo_ui_host_UiUiNative_pointerEvent(
    JNIEnv *,
    jclass,
    jlong handle,
    jint phase,
    jint pointerId,
    jint kind,
    jdouble xPoints,
    jdouble yPoints,
    jdouble pressure,
    jint buttonBits,
    jint modifierBits,
    jdouble eventTimeSeconds
) {
    Session *session = sessionFromHandle(handle);
    if (!session || !session->host || phase < 0 || phase > 3) {
        return;
    }
    const auto pointerKind = (kind == 1) ? uiui::PointerKind::Touch
                                         : ((kind == 2) ? uiui::PointerKind::Pen : uiui::PointerKind::Mouse);
    session->host->pointerEvent(
        static_cast<uiui::PointerPhase>(phase),
        pointerId,
        pointerKind,
        {xPoints, yPoints},
        pressure,
        buttonBits,
        modifierBits,
        eventTimeSeconds
    );
}

JNIEXPORT void JNICALL Java_com_hzs_mo_ui_host_UiUiNative_hoverEvent(
    JNIEnv *,
    jclass,
    jlong handle,
    jdouble xPoints,
    jdouble yPoints,
    jboolean exited,
    jint modifierBits,
    jdouble eventTimeSeconds
) {
    Session *session = sessionFromHandle(handle);
    if (!session || !session->host) {
        return;
    }
    session->host->hoverEvent({xPoints, yPoints}, exited == JNI_TRUE, modifierBits, eventTimeSeconds);
}

JNIEXPORT void JNICALL Java_com_hzs_mo_ui_host_UiUiNative_scrollWheelEvent(
    JNIEnv *,
    jclass,
    jlong handle,
    jdouble xPoints,
    jdouble yPoints,
    jdouble deltaXPoints,
    jdouble deltaYPoints,
    jint modifierBits,
    jdouble eventTimeSeconds
) {
    Session *session = sessionFromHandle(handle);
    if (!session || !session->host) {
        return;
    }
    session->host->scrollWheelEvent(
        {xPoints, yPoints}, {deltaXPoints, deltaYPoints}, modifierBits, eventTimeSeconds
    );
}

JNIEXPORT jboolean JNICALL
Java_com_hzs_mo_ui_host_UiUiNative_handleBackPressed(JNIEnv *, jclass, jlong handle) {
    Session *session = sessionFromHandle(handle);
    if (!session || !session->host) {
        return JNI_FALSE;
    }
    if (session->shellRoot && session->shellRoot->handleBack()) {
        return JNI_TRUE;
    }
    return session->host->handleBackPressed() ? JNI_TRUE : JNI_FALSE;
}

} // extern "C"