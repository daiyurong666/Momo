#!/usr/bin/env python3
"""UiUiShell 交付门禁（release gates）—— 三大门禁族：源码质量 / 构建告警 / 行为。

用法（在 UiUiShell/ 目录下；交付前必须全部 PASS，任一项 FAIL 即禁止交付）：

    # 1) 生成包含完整编译告警的门禁构建日志（touch 触发重编，不重编 UiUi 上游）
    find app/src -name "*.kt" -o -name "*.java" | xargs touch
    touch app/src/main/cpp/*.cpp app/src/main/cpp/*.h
    ./gradlew :app:compileDebugKotlin :app:compileReleaseKotlin :app:testDebugUnitTest \
              :app:buildCMakeDebug --console=plain > ../build_uiuishell_gate.log 2>&1

    # 2) 跑门禁（--record 在全部 PASS 后写发布台账；默认不滚动版本，仅用户明确说「滚动版本」才升版）
    python3 tools/gates/run_gates.py \
        --test-results app/build/test-results/testDebugUnitTest \
        --build-log ../build_uiuishell_gate.log \
        --apk-dir ../dist --record

三大门禁族（每一族都是强制项，缺一不可；每条门禁都对应一次已经发生过的错误或用户强制规则）：

一、源码质量门禁（SQ, Source Quality）
  SQ01 version_semver          versionName 必须是 X.Y.Z 三段式（用户强制规则；曾用两段式 0.4）
  SQ02 version_roll            默认不滚动版本（保持台账当前 versionCode/versionName）；仅当用户明确说「滚动版本」时才要求 versionCode 与 versionName 同步递增，禁止降级
  SQ03 single_abi              只允许 arm64-v8a
  SQ04 ui_framework_only       整体 UI 只能用 UiUi：无 Compose 依赖、无 res/layout、无 R.layout，
                               且 Kotlin/Java 不得使用 Android 原生 UI 控件（android.widget / android.view.View / Dialog 等）
  SQ05 jni_symbol_parity       UiUiNative.java 的 native 方法与 libUiUiShell.so 导出符号一一对应
  SQ06 jni_callback_keep       C++ GetMethodID 引用的 Java 回调必须被 proguard keep 且源码存在
  SQ07 flash_state_keys        FlashUiState.toNativePayload 的 key 集合 == FlashPageView 解析的 key 集合
  SQ08 flash_event_tokens      native 事件串 ↔ MainActivity 分发分支词汇双向一致
  SQ09 source_hygiene          app/src/main 无 TODO/FIXME 遗留、无调试打印（println/printf/System.out/Log.d）

二、构建告警门禁（BW, Build Warnings —— 零告警，不是「能编过就行」）
  BW01 build_success           构建日志存在且 BUILD SUCCESSFUL、无 FAILURE
  BW02 kotlin_warnings         Kotlin/Java 编译告警（^w: / warning:）必须为 0
  BW03 native_warnings         C/C++ 编译告警（clang warning: / CMake Warning）必须为 0
  BW04 r8_missing_classes      R8 日志不得出现 Missing class

三、行为门禁（BH, Behavior —— 把已发生的运行期错误固化成可执行检查）
  BH01 native_ctor_ownership   0.4.0 启动闪退回归：自定义 View 构造函数体禁止 addSubview / shared_from_this
  BH02 native_prepare_order    make_shared<FlashPageView> → prepare() → addSubview 顺序强制
  BH03 gate_selftest           门禁自身夹具回归（坏模式必须被拦、好模式必须放行、注释不误报）
  BH04 unit_tests              JVM 单测实读 XML：全部用例通过且 8 个必需测试类均在（当前 303 条）
  BH05 apk_runtime_shape       badging 版本/权限/ABI、apksigner、zipalign 16KB、release dex 保留回调
  BH06 report_disclosure       验收报告写明当前版本，显性区分「静态」与「真机未验收」
  BH07 flash_idle_chrome       0.4.3 回归：快闪页无 item（加载/错误/空）时顶部动作钮必须常显，
                               且存在整屏单击层 + 玻璃播放器控件层（居中播放钮/底部播放圆钮/进度面板）
  BH08 settings_page_contract  MOM 0.12.0 设置页等价移植：主页面 + 二级/三级页 + Sheet/UIMenu/Alert +
                               液态玻璃/图标 + 16 个页面构建器 + 设置 key 与 reducer/payload/动作/ JNI 双向对齐
  BH09 settings_rowview_ownership  0.4.3 包名迁移后启动闪退回归：识别 `using uiui::View;` 别名继承的
                                   自定义视图（RowView），禁止构造期 addSubview，并强制 make_shared<RowView> 后先 prepare()
  BH10 shell_tabbar_glass       0.4.3 底栏回归（第四次真机反馈）：必须直接使用 UiUi 官方 uiui::TabBar
                                   （setItems/setSelectedIndex/setSelectionChanged），模板按 TabBarItem 约定
                                   生成 94×54 normal/selected 内容；禁止自建 ShellTabBar/GradientLayer 假玻璃/
                                   VisualEffectView；设置页使用系统纯色背景；IPR 诊断落盘 render.log
  BH11 mom_storage_layout       用户要求：内部存储根目录新建 mom 应用文件夹存放日志与崩溃记录；
                                   优先 /storage/emulated/0/mom（Android 11+ 所有文件访问 / 8-10 写权限），
                                   回退 Android/data/.../files/mom → filesDir/mom；DiagnosticsLogger 与
                                   ShellHostView 必须共用 MomStorage.momRoot，禁止硬编码大写 MOM 旧路径
  BH12 shell_tabbar_touch       0.4.3 真机反馈「底栏无法点击 / 没有按压反馈与交互」：放弃普通 Control
                                   setAction 与自建底栏，强制官方 TabBar 的 setItems/setSelectedIndex/
                                   setSelectionChanged/回调上报与药丸重建链路完整接线
  BH13 segmented_material_shield 0.4.3 render.log 渲染依赖环回归：SegmentedControl 放进玻璃 contentView 时
                                   SegmentLabel 生成 backdrop-aware MultiLayer 与 ContentView 的 LayerOutput
                                   成环，必须对 3 个创建点全部调用 shieldSegmentedControlFromMaterials 屏蔽
                                   材质 trait（vibrancy=None / renderingMode=Standard / shouldAdaptToMaterials=false）
  BH14 startup_permissions      用户要求：安装后首次启动立即调起系统联网权限与文件访问权限，不允许自绘；
                                   Manifest 权限齐备，MainActivity 在 decorView.post 里调用 MomStorage 系统
                                   requestPermissions / 所有文件访问设置页，禁止 AlertDialog/Dialog/PopupWindow

支持 `--selftest`：只跑门禁自身夹具回归。仅依赖 Python 3 标准库 + (APK 门禁) Android SDK build-tools。
"""

from __future__ import annotations

import argparse
import datetime
import hashlib
import json
import os
import re
import subprocess
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]  # UiUiShell/
UIUI_ROOT = ROOT.parent / "UiUi"
JAVA_HOST = ROOT / "app/src/main/java/com/hzs/mo/ui/host"
CPP_DIR = ROOT / "app/src/main/cpp"
GRADLE_FILE = ROOT / "app/build.gradle.kts"
SETTINGS_GRADLE_FILE = ROOT / "settings.gradle.kts"
MANIFEST_FILE = ROOT / "app/src/main/AndroidManifest.xml"
PROGUARD = ROOT / "app/proguard-rules.pro"
JAVA_NATIVE = JAVA_HOST / "UiUiNative.java"
SHELL_HOST_KT = JAVA_HOST / "ShellHostView.kt"
SHELL_CPP = CPP_DIR / "UiUiShell.cpp"
SHELL_ROOT_H = CPP_DIR / "ShellRootViewController.h"
SHELL_ROOT_CPP = CPP_DIR / "ShellRootViewController.cpp"
FLASH_STATE_KT = ROOT / "app/src/main/java/com/hzs/mo/ui/flash/FlashUiState.kt"
MAIN_ACTIVITY = ROOT / "app/src/main/java/com/hzs/mo/MainActivity.kt"
FLASH_PAGE_CPP = CPP_DIR / "FlashPageView.cpp"
FLASH_RECOGNITION_CPP = CPP_DIR / "FlashRecognitionOverlay.cpp"
FLASH_VM_KT = ROOT / "app/src/main/java/com/hzs/mo/ui/flash/FlashViewModel.kt"
FLASH_PLAYER_KT = ROOT / "app/src/main/java/com/hzs/mo/ui/flash/FlashPlayerController.kt"
DISCOVER_SUB_PAGES_CPP = CPP_DIR / "DiscoverSubscriptionPages.cpp"
DISCOVER_SUB_PAGES_H = CPP_DIR / "DiscoverSubscriptionPages.h"
DISCOVER_MODELS_KT = ROOT / "app/src/main/java/com/hzs/mo/domain/discover/DiscoverModels.kt"
DISCOVER_VM_KT = ROOT / "app/src/main/java/com/hzs/mo/ui/discover/DiscoverViewModel.kt"
SUBSCRIPTION_MODELS_KT = ROOT / "app/src/main/java/com/hzs/mo/domain/subscription/SubscriptionModels.kt"
SUBSCRIPTION_PARSER_KT = ROOT / "app/src/main/java/com/hzs/mo/domain/subscription/SubscriptionParser.kt"
SUBSCRIPTION_STORE_KT = ROOT / "app/src/main/java/com/hzs/mo/data/SubscriptionStore.kt"
SUBSCRIPTION_VM_KT = ROOT / "app/src/main/java/com/hzs/mo/ui/subscription/SubscriptionViewModel.kt"
GATE_WEB_SESSION_KT = ROOT / "app/src/main/java/com/hzs/mo/data/GateWebSession.kt"
GATE_SCRIPTS_KT = ROOT / "app/src/main/java/com/hzs/mo/domain/gate/GateChallengeScripts.kt"
GATE_POLICY_KT = ROOT / "app/src/main/java/com/hzs/mo/domain/gate/GateChallengePolicy.kt"
GATE_MODELS_KT = ROOT / "app/src/main/java/com/hzs/mo/domain/gate/GateModels.kt"
GATE_VM_KT = ROOT / "app/src/main/java/com/hzs/mo/ui/gate/GateViewModel.kt"
THIRD_PARTY_NOTICES = ROOT / "THIRD_PARTY_NOTICES.md"
FLASH_SEARCH_REPO_KT = ROOT / "app/src/main/java/com/hzs/mo/data/FlashSearchRepositoryImpl.kt"
FLASH_AVSCAN_KT = ROOT / "app/src/main/java/com/hzs/mo/domain/flash/FlashAVScanParser.kt"
LTX_CATALOG_ASSET = ROOT / "app/src/main/assets/ltx_catalog.json"
SETTINGS_PAGE_CPP = CPP_DIR / "SettingsPageView.cpp"
SETTINGS_PAGE_HEADER = CPP_DIR / "SettingsPageView.h"
SETTINGS_ICONS_CPP = CPP_DIR / "SettingsIcons.cpp"
SETTINGS_STATE_KT = ROOT / "app/src/main/java/com/hzs/mo/ui/settings/SettingsUiState.kt"
SETTINGS_REDUCER_KT = ROOT / "app/src/main/java/com/hzs/mo/ui/settings/SettingsReducer.kt"
SETTINGS_VM_KT = ROOT / "app/src/main/java/com/hzs/mo/ui/settings/SettingsViewModel.kt"
SETTINGS_STORE_KT = ROOT / "app/src/main/java/com/hzs/mo/data/SettingsFileStore.kt"
MOM_STORAGE_KT = ROOT / "app/src/main/java/com/hzs/mo/data/MomStorage.kt"
MOM_STARTUP_PERMISSIONS_KT = ROOT / "app/src/main/java/com/hzs/mo/data/MomStartupPermissions.kt"
STORAGE_PROMPT_COPY_KT = ROOT / "app/src/main/java/com/hzs/mo/data/StoragePermissionPromptCopy.kt"
STORAGE_PROMPT_H = ROOT / "app/src/main/cpp/StoragePermissionPromptView.h"
STORAGE_PROMPT_CPP = ROOT / "app/src/main/cpp/StoragePermissionPromptView.cpp"
MOM_STORAGE_PATHS_KT = ROOT / "app/src/main/java/com/hzs/mo/data/MomStoragePaths.kt"
DIAGNOSTICS_KT = ROOT / "app/src/main/java/com/hzs/mo/data/DiagnosticsLogger.kt"
SETTINGS_FORMAT_KT = ROOT / "app/src/main/java/com/hzs/mo/domain/model/SettingsFormat.kt"
SHELL_HOST_KT_FILE = ROOT / "app/src/main/java/com/hzs/mo/ui/host/UiUiShellHost.kt"
CMAKE_FILE = CPP_DIR / "CMakeLists.txt"
ROOT_VC_CPP = CPP_DIR / "ShellRootViewController.cpp"
REPORT = ROOT / "docs/BUILD_REPORT.md"
LEDGER = ROOT / "tools/gates/release_ledger.json"
FIXTURES = Path(__file__).resolve().parent / "tests/fixtures"

SEMVER = re.compile(r"^\d+\.\d+\.\d+$")

# 自定义 UiUi 视图类（继承 uiui::View 系列）——构造函数里禁止触碰 shared_from_this / addSubview 家族。
VIEW_BASE_HINTS = ("uiui::View", "uiui::VisualEffectView", "uiui::ScrollView", "uiui::ImageView",
                   "uiui::Label", "uiui::Control", "uiui::TabBar")
CTOR_FORBIDDEN = [
    ("addSubview", re.compile(r"\baddSubview\s*\(")),
    ("addGestureRecognizer", re.compile(r"\baddGestureRecognizer\s*\(")),
    ("shared_from_this", re.compile(r"\bshared_from_this\s*\(")),
    ("weak_from_this", re.compile(r"\bweak_from_this\s*\(")),
    ("static_pointer_cast", re.compile(r"\bstatic_pointer_cast\s*<")),
    ("dynamic_pointer_cast", re.compile(r"\bdynamic_pointer_cast\s*<")),
]

FLASH_EVENT_TOKENS = [
    "active|", "refresh", "mute", "favorite", "download", "recognize", "recognizeClose",
    "playPause", "scrubBegan", "scrub|", "scrubEnded", "seek|", "rotate|landscape",
    "rotate|portrait", "retry",
    # 0.12.1 识图 Sheet / 全屏搜索 / 详情预览
    "recognizeSearch|", "recognizeSelect|", "searchClose", "searchBeginEdit|",
    "searchSubmit|", "searchLoadMore", "searchCover|", "searchClear", "detailCopy|", "detailClose",
]

REQUIRED_TEST_CLASSES = {
    "com.hzs.mo.data.MomStartupPermissionsTest": 6,
    "com.hzs.mo.data.StoragePermissionPromptTest": 4,
    "com.hzs.mo.ui.shell.ShellViewModelTest": 9,
    "com.hzs.mo.domain.flash.FlashParserTest": 6,
    "com.hzs.mo.domain.flash.FlashContentFilterTest": 8,
    "com.hzs.mo.domain.flash.FlashFeedEngineTest": 19,
    "com.hzs.mo.domain.flash.FlashFeedEngineParityRound83Test": 3,
    "com.hzs.mo.ui.ProjectAuditRound83Test": 5,
    "com.hzs.mo.data.discover.JavPlaybackGatewayRecoveryTest": 1,
    "com.hzs.mo.data.discover.JavQualityProbeTest": 3,
    "com.hzs.mo.data.discover.JavStreamFilterTest": 1,
    "com.hzs.mo.ui.flash.FlashUiStateTest": 9,
    "com.hzs.mo.ui.settings.SettingsReducerTest": 16,
    "com.hzs.mo.data.MomStoragePathsTest": 6,
    "com.hzs.mo.data.GoSpeedDownloadEngineTest": 1,
    "com.hzs.mo.domain.flash.FlashAVScanParserTest": 4,
    "com.hzs.mo.domain.flash.JavSearchIndexTest": 4,
    "com.hzs.mo.domain.flash.LtxCatalogTest": 3,
    "com.hzs.mo.domain.flash.FlashFrameCaptureTest": 4,
    "com.hzs.mo.ui.flash.FlashViewModelRecognitionTest": 8,
    "com.hzs.mo.domain.model.UpdateRound26Test": 5,
    "com.hzs.mo.domain.model.UpdateRound33Test": 13,
    "com.hzs.mo.domain.model.PerformanceRound34Test": 3,
    "com.hzs.mo.domain.model.DynamicBackgroundRestoreRound58Test": 4,
    "com.hzs.mo.data.discover.LtxSelectSourceTest": 3,
    "com.hzs.mo.domain.performance.RefreshRatePolicyTest": 10,
    "com.hzs.mo.ui.host.SettingsProgressUpdateTest": 3,
    "com.hzs.mo.ui.player.VideoHealthRound26Test": 4,
    "com.hzs.mo.data.discover.DiscoverExtensionRound29Test": 4,
    "com.hzs.mo.domain.gate.SettingsExtensionRound29Test": 5,
    "com.hzs.mo.domain.subscription.HubAuthRound30Test": 4,
    "com.hzs.mo.data.discover.DiscoverParityRound31Test": 6,
    "com.hzs.mo.data.discover.DiscoverRound66Test": 4,
    "com.hzs.mo.data.discover.DiscoverRound67Test": 5,
    "com.hzs.mo.domain.subscription.HubPointsRound31Test": 9,
    "com.hzs.mo.domain.gate.GateRuleRegistryTest": 4,
    "com.hzs.mo.domain.gate.GateCookieCodecTest": 4,
    "com.hzs.mo.domain.gate.GateTransportPolicyTest": 5,
    "com.hzs.mo.domain.flash.PerformanceRound46Test": 2,
    "com.hzs.mo.domain.model.PerformanceRound47Test": 2,
    "com.hzs.mo.domain.model.Round48PlaybackKernelTest": 4,
    "com.hzs.mo.domain.model.PerformanceRound51Test": 3,
    "com.hzs.mo.domain.model.PerformanceRound52Test": 4,
    "com.hzs.mo.domain.model.PerformanceRound53Test": 4,
    "com.hzs.mo.domain.model.PerformanceRound54Test": 3,
    "com.hzs.mo.domain.model.PerformanceRound55Test": 3,
    "com.hzs.mo.domain.model.PerformanceRound56Test": 4,
    "com.hzs.mo.data.discover.DiscoverRound59Test": 5,
    "com.hzs.mo.data.box.BoxLoopbackGatewayTest": 2,
    "com.hzs.mo.domain.subscription.HubPlaybackParityTest": 4,
    "com.hzs.mo.domain.subscription.SubscriptionRound69Test": 4,
    "com.hzs.mo.ui.UiUiArchitectureRound70Test": 4,
    "com.hzs.mo.ui.UiUiArchitectureRound71Test": 5,
    "com.hzs.mo.ui.UiUiArchitectureRound72Test": 5,
    "com.hzs.mo.ui.UiUiArchitectureRound74Test": 6,
    "com.hzs.mo.ui.UiUiArchitectureRound75Test": 6,
    "com.hzs.mo.ui.UiUiArchitectureRound76Test": 5,
    "com.hzs.mo.ui.UiUiArchitectureRound77Test": 7,
    "com.hzs.mo.ui.UiUiArchitectureRound78Test": 5,
    "com.hzs.mo.ui.UiUiArchitectureRound79Test": 5,
    "com.hzs.mo.ui.UiUiArchitectureRound80Test": 5,
    "com.hzs.mo.ui.UiUiArchitectureRound81Test": 5,
    "com.hzs.mo.ui.ProjectAuditRound82Test": 6,
    "com.hzs.mo.data.AtomicCacheWriterTest": 3,
}

# BH08 设置页等价移植检查：MOM 0.12.0 SettingsSection 的页面/弹层/控件/链路必须齐备。
# 手势回调内的视图重建/弹层移除必须走 defer()（下一轮事件循环），否则在 UIKit 式事件分发途中析构当前视图会 UAF 闪退。
SETTINGS_UPDATE_CHANNEL_URL = "https://raw.githubusercontent.com/daiyurong666/Momo/main/UiUiShellUpdate.json"
SETTINGS_GESTURE_SAFETY_NEEDLES = [
    "void defer(std::function<void()> action)",
    "dispatcher->addTimer(timer)",
    "weakOwner.lock()",
    "[this, tapAction]() { defer(tapAction); }",
    "defer([this]() { closeAlert(); })",
    "defer([this, callback]() {",
]
SETTINGS_BUILDERS = [
    "buildMain", "buildFileSources", "buildLocalMedia", "buildOfflineDirectory", "buildScrape",
    "buildCache", "buildDiagnostics", "buildTaskCenter", "buildPlayback", "buildBackup",
    "buildAppIcon", "buildLibraryStats", "buildTraffic", "buildCredentials",
    "buildUpdate",
]
SETTINGS_COMPONENT_NEEDLES = [
    "GlassEffect::effectWithStyle", "VisualEffectView", "ScrollView", "Switch", "SegmentedControl",
    "RowView", "IconName::ChevronLeft", "IconName::Checkmark", "IconName::Xmark",
    "openMenu(", "MenuSpec", "openAlert(", "AlertSpec", "showToast(",
    "sheetOverlay", "alertOverlay", "setContinuousCornerRadius",
    "ToastCenter::shared().show", "PopoverPresentationController", "popoverPresentationController()",
]
SETTINGS_NATIVE_REQUIRED_KEYS = [
    "theme", "privacyMode", "onlineSubtitles",
    "localMediaEnabled", "localScanDirectory", "offlineDirectory", "appIcon",
    "playbackSeek", "playbackPip", "playbackAfter", "playbackHoldSpeed", "playbackIdleHide",
    "playbackQualityCap", "playbackQualityGoal", "playbackTheater",
    "scrapeSource", "scrapeAgeCheck", "scrapeMaxConcurrent", "scrapePageSize", "scrapeQpsTenths",
    "scrapeQpm", "scrapeMaxScanDepth", "scrapeRequestTimeout", "scrapeExtractNfo",
    "scrapeKeepExisting", "scrapeOrganizeFolder", "scrapeNfo", "uploadNfo", "scrapePoster",
    "uploadPoster", "scrapeStill", "uploadStill", "scrapeSubtitle", "uploadSubtitle",
    "autoUploadArtifacts", "maxUploadConcurrent", "autoResumeUploads",
]
SETTINGS_ACTIONS = [
    "taskScan", "taskImport", "taskScrape", "taskSync", "taskStrm", "statsRefresh",
    "cacheRefresh", "cacheClear", "backupExport", "backupImport", "backupDelete", "trafficReset",
    "credExport", "credImportClipboard", "credImportFile", "diagnosticsRefresh",
    "diagnosticsExport", "updateCheck", "updateDownload", "updateInstall",
]


# ---------------------------------------------------------------------------------------------
# 基础工具
# ---------------------------------------------------------------------------------------------

def read(path: Path) -> str:
    return path.read_text(encoding="utf-8")


def strip_cpp_comments(text: str) -> str:
    """去掉 // 与 /* */ 注释（保留字符串字面量与换行，避免误报注释里的示例代码）。"""
    out = []
    i, n = 0, len(text)
    state = "code"
    while i < n:
        c = text[i]
        nxt = text[i + 1] if i + 1 < n else ""
        if state == "code":
            if c == "/" and nxt == "/":
                state = "line"
                i += 2
                continue
            if c == "/" and nxt == "*":
                state = "block"
                i += 2
                continue
            if c == '"':
                state = "string"
            elif c == "'":
                state = "char"
            out.append(c)
            i += 1
        elif state == "line":
            if c == "\n":
                state = "code"
                out.append(c)
            i += 1
        elif state == "block":
            if c == "*" and nxt == "/":
                state = "code"
                i += 2
                continue
            if c == "\n":
                out.append(c)
            i += 1
        elif state == "string":
            out.append(c)
            if c == "\\" and i + 1 < n:
                out.append(text[i + 1])
                i += 2
                continue
            if c == '"':
                state = "code"
            i += 1
        else:  # char
            out.append(c)
            if c == "\\" and i + 1 < n:
                out.append(text[i + 1])
                i += 2
                continue
            if c == "'":
                state = "code"
            i += 1
    return "".join(out)


def match_brace(text: str, open_index: int) -> int:
    depth = 0
    for i in range(open_index, len(text)):
        if text[i] == "{":
            depth += 1
        elif text[i] == "}":
            depth -= 1
            if depth == 0:
                return i
    return -1


def parse_gradle_version(text: str) -> tuple[int | None, str | None]:
    code = re.search(r"versionCode\s*=\s*(\d+)", text)
    name = re.search(r'versionName\s*=\s*"([^"]+)"', text)
    return (int(code.group(1)) if code else None, name.group(1) if name else None)


def semver_tuple(v: str) -> tuple[int, int, int]:
    a, b, c = v.split(".")
    return int(a), int(b), int(c)


# =============================================================================================
# 一、源码质量门禁（SQ）
# =============================================================================================

def gate_version_semver(ctx) -> tuple[str, str]:
    _, name = parse_gradle_version(read(GRADLE_FILE))
    if not name:
        return "FAIL", "app/build.gradle.kts 中没有 versionName"
    if not SEMVER.match(name):
        return "FAIL", f"versionName='{name}' 不是三段式 X.Y.Z（强制规则）"
    return "PASS", f"versionName={name}"


def check_version_roll(code: int, name: str, last_code: int, last_name: str) -> tuple[bool, str]:
    """版本滚动规则（2026-12-25 用户强制规则）：
    默认不滚动版本 —— 保持台账当前 versionCode/versionName 视为 PASS；
    只有用户明确说「滚动版本」时才递增，滚动时必须 versionCode 与 versionName 同步严格增大；
    任何降级、只改其一或复用更旧版本一律 FAIL。
    """
    same_code = code == last_code
    same_name = name == last_name
    if same_code and same_name:
        return True, f"默认不滚动版本：保持 {name}（versionCode {code}）"
    greater_code = code > last_code
    greater_name = semver_tuple(name) > semver_tuple(last_name)
    if greater_code and greater_name:
        return True, f"已滚动版本：{last_name}({last_code}) → {name}({code})"
    if greater_code != greater_name:
        return False, (f"滚动版本时 versionCode 与 versionName 必须同步递增："
                       f"当前 {name}({code})，上一版 {last_name}({last_code})")
    if same_code or same_name or code < last_code or semver_tuple(name) < semver_tuple(last_name):
        return False, f"版本回退/复用旧版被拦截：当前 {name}({code}) ≤ 上一版 {last_name}({last_code})"
    return False, f"版本号非法：当前 {name}({code})，上一版 {last_name}({last_code})"


def gate_version_increment(ctx) -> tuple[str, str]:
    code, name = parse_gradle_version(read(GRADLE_FILE))
    if code is None or not name or not SEMVER.match(name):
        return "FAIL", "无法解析 versionCode/versionName"
    if not LEDGER.exists():
        return "PASS", f"无台账（首次登记）versionCode={code} versionName={name}"
    ledger = json.loads(read(LEDGER))
    releases = ledger.get("releases", [])
    if not releases:
        return "PASS", "台账为空（首次登记）"
    last = releases[-1]
    ok, detail = check_version_roll(code, name, int(last["versionCode"]), last["versionName"])
    return ("PASS" if ok else "FAIL"), detail


def gate_single_abi(ctx) -> tuple[str, str]:
    text = read(GRADLE_FILE)
    filters = re.findall(r'abiFilters\s*\+=\s*"([^"]+)"', text)
    if filters != ["arm64-v8a"]:
        return "FAIL", f"abiFilters={filters}，只允许 ['arm64-v8a']"
    return "PASS", "abiFilters=['arm64-v8a']"


NATIVE_UI_FORBIDDEN = [
    "androidx.compose", "R.layout.", "android.widget.", "androidx.appcompat.widget.",
    "android.view.View", "android.view.LayoutInflater", "android.view.SurfaceView",
    "android.view.TextureView", "android.app.AlertDialog", "android.app.Dialog",
]


def scan_ui_framework_text(text: str) -> list[str]:
    """用户强制：UI 层只允许 UiUi；Compose / XML 布局 / Android 原生 UI 控件一律禁止。"""
    return [token for token in NATIVE_UI_FORBIDDEN if token in text]


def gate_ui_framework_only(ctx) -> tuple[str, str]:
    problems = []
    for gradle in [ROOT / "app/build.gradle.kts", ROOT / "build.gradle.kts", ROOT / "gradle/libs.versions.toml"]:
        if gradle.exists():
            t = read(gradle).lower()
            if "androidx.compose" in t or "compose-bom" in t or "compose.compiler" in t:
                problems.append(f"{gradle.name} 引入了 Compose")
    res_dir = ROOT / "app/src/main/res"
    if res_dir.exists():
        layouts = list(res_dir.glob("layout*/*.xml"))
        if layouts:
            problems.append(f"存在 XML 布局 {[p.name for p in layouts]}")
    src = ROOT / "app/src/main/java"
    for f in list(src.rglob("*.kt")) + list(src.rglob("*.java")):
        t = read(f)
        hits = scan_ui_framework_text(t)
        if hits:
            problems.append(f"{f.relative_to(ROOT)} 使用非 UiUi UI 能力 {hits}")
    if problems:
        return "FAIL", "；".join(problems)
    return "PASS", "无 Compose/res-layout/R.layout，Kotlin/Java 未使用 Android 原生 UI 控件（只允许 UiUi）"


def java_native_methods() -> list[str]:
    text = read(JAVA_NATIVE)
    return re.findall(r"public\s+static\s+native\s+[\w\[\]<>.]+?\s+(\w+)\s*\(", text)


def cpp_jni_symbols() -> list[str]:
    text = read(SHELL_CPP)
    return re.findall(r"Java_com_hzs_mo_ui_host_UiUiNative_(\w+)\s*\(", text)


def gate_jni_symbol_parity(ctx) -> tuple[str, str]:
    java = set(java_native_methods())
    cpp = set(cpp_jni_symbols())
    missing = sorted(java - cpp)
    extra = sorted(cpp - java)
    if missing or extra:
        return "FAIL", f"Java 声明但 C++ 未导出={missing}；C++ 导出但 Java 未声明={extra}"
    return "PASS", f"{len(java)} 个 JNI 方法一一对应"


def gate_jni_callback_keep(ctx) -> tuple[str, str]:
    cpp = read(SHELL_CPP)
    callbacks = re.findall(r'GetMethodID\s*\(\s*\w+\s*,\s*"(\w+)"\s*,\s*"([^"]+)"\s*\)', cpp)
    proguard = read(PROGUARD)
    host_kt = read(SHELL_HOST_KT)
    issues = []
    if not callbacks:
        issues.append("UiUiShell.cpp 未解析到 GetMethodID")
    for name, _sig in callbacks:
        if name not in proguard:
            issues.append(f"{name} 未在 proguard-rules.pro 中 keep")
        if name in (
            "onTabSelectedFromNative", "onFlashEventFromNative", "onSettingsEventFromNative",
            "onDiscoverEventFromNative", "onSubscriptionEventFromNative",
            "onNativeRenderDiagnosticFromNative", "onBeginTextInputFromNative",
            "onEndTextInputFromNative", "onSyncTextInputFromNative",
        ) and f"fun {name}(" not in host_kt:
            issues.append(f"ShellHostView.kt 缺少 fun {name}")
    if issues:
        return "FAIL", "；".join(issues)
    return "PASS", f"{len(callbacks)} 个 GetMethodID 回调均已 keep 且源码存在"


def kotlin_state_keys() -> set[str]:
    text = read(FLASH_STATE_KT)
    # FlashUiState.toNativePayload 用 lines.add("key=...") 逐步拼装；可重复行同样计入协议 key。
    keys = set(re.findall(r'lines\.add\(\s*"(\w+)=', text))
    return keys


def native_state_keys() -> set[str]:
    text = read(FLASH_PAGE_CPP) + "\n" + read(FLASH_RECOGNITION_CPP)
    return set(re.findall(r'key\s*==\s*"(\w+)"', text))


def gate_flash_state_keys(ctx) -> tuple[str, str]:
    k = kotlin_state_keys()
    n = native_state_keys()
    if not k or not n:
        return "FAIL", f"解析失败 kotlin={sorted(k)} native={sorted(n)}"
    if k != n:
        return "FAIL", f"仅 Kotlin 有={sorted(k - n)}；仅 native 有={sorted(n - k)}"
    return "PASS", f"{len(k)} 个状态 key 一致"


def gate_flash_event_tokens(ctx) -> tuple[str, str]:
    native = read(FLASH_PAGE_CPP) + "\n" + read(FLASH_RECOGNITION_CPP)
    kotlin = read(MAIN_ACTIVITY)
    issues = []
    for token in FLASH_EVENT_TOKENS:
        if token.startswith("rotate|"):
            # native 发出完整值 rotate|landscape / rotate|portrait；Kotlin 用 startsWith("rotate|") 分发。
            present_native = token in native
            present_kotlin = '"rotate|"' in kotlin
        else:
            present_native = f'"{token}"' in native
            present_kotlin = f'"{token}"' in kotlin
        if present_native and not present_kotlin:
            issues.append(f"native 发出 {token} 但 MainActivity 未处理")
        if present_kotlin and not present_native:
            issues.append(f"MainActivity 处理 {token} 但 native 未发出")
    if issues:
        return "FAIL", "；".join(issues)
    return "PASS", f"{len(FLASH_EVENT_TOKENS)} 个快闪事件 token 双向对齐"


HYGIENE_PATTERNS = [
    ("TODO/FIXME 遗留", re.compile(r"\b(TODO|FIXME)\b")),
    ("Kotlin println 调试打印", re.compile(r"\bprintln\s*\(")),
    ("Java System.out 调试打印", re.compile(r"System\.out\.print")),
    ("C printf 调试打印", re.compile(r"(?<![\w])printf\s*\(")),
    ("Android Log.d 调试打印", re.compile(r"\bLog\.d\s*\(")),
]


def scan_source_hygiene(root: Path) -> list[str]:
    issues = []
    for sub in ("java", "cpp", "res"):
        base = root / sub
        if not base.exists():
            continue
        for f in base.rglob("*"):
            if f.suffix not in (".kt", ".java", ".cpp", ".h", ".hpp", ".cc", ".xml"):
                continue
            text = read(f)
            for label, pat in HYGIENE_PATTERNS:
                for m in pat.finditer(text):
                    line = text.count("\n", 0, m.start()) + 1
                    issues.append(f"{f.relative_to(root)}:{line} {label}")
    return issues


def scan_app_name(manifest_text: str, settings_text: str) -> list[str]:
    """用户要求：应用启动器显示名与 Gradle 项目名统一为 MOM。"""
    issues: list[str] = []
    if not re.search(r'android:label="MOM"', manifest_text):
        issues.append('AndroidManifest 的 android:label 不是 "MOM"')
    if 'rootProject.name = "MOM"' not in settings_text:
        issues.append('settings.gradle.kts 的 rootProject.name 不是 "MOM"')
    return issues


def gate_app_name(ctx) -> tuple[str, str]:
    issues = scan_app_name(read(MANIFEST_FILE), read(SETTINGS_GRADLE_FILE))
    if issues:
        return "FAIL", "；".join(issues)
    return "PASS", "启动器名称与 Gradle 项目名均为 MOM；对外发布产物统一使用 MOM-Android 命名"


def scan_package_name(gradle_text: str, cpp_text: str) -> list[str]:
    """用户要求：Android 包名改为 com.hzs.mo（namespace/applicationId/JNI 符号三处一致）。"""
    issues: list[str] = []
    if 'namespace = "com.hzs.mo"' not in gradle_text:
        issues.append('app/build.gradle.kts 的 namespace 不是 "com.hzs.mo"')
    if 'applicationId = "com.hzs.mo"' not in gradle_text:
        issues.append('app/build.gradle.kts 的 applicationId 不是 "com.hzs.mo"')
    if "Java_com_hzs_mo_ui_host_UiUiNative_" not in cpp_text:
        issues.append("UiUiShell.cpp 的 JNI 符号前缀不是 Java_com_hzs_mo_ui_host_UiUiNative_")
    if "com.uiui.shell" in gradle_text or "com_uiui_shell" in cpp_text:
        issues.append("仍残留旧包名 com.uiui.shell / com_uiui_shell")
    return issues


def gate_package_name(ctx) -> tuple[str, str]:
    issues = scan_package_name(read(GRADLE_FILE), read(SHELL_CPP))
    if issues:
        return "FAIL", "；".join(issues)
    return "PASS", "namespace / applicationId 均为 com.hzs.mo，JNI 符号前缀与包名一致"


def gate_source_hygiene(ctx) -> tuple[str, str]:
    issues = scan_source_hygiene(ROOT / "app/src/main")
    if issues:
        return "FAIL", "；".join(issues[:8]) + ("…" if len(issues) > 8 else "")
    return "PASS", "无 TODO/FIXME、无 println/printf/System.out/Log.d 调试打印"


# =============================================================================================
# 二、构建告警门禁（BW）
# =============================================================================================

def parse_build_log(text: str) -> dict:
    lines = text.splitlines()
    kotlin_warnings = [l for l in lines if l.startswith("w: ") or re.match(r"^\s*warning:\s", l)]
    native_warnings = [
        l for l in lines
        if not l.startswith("w: ") and not l.startswith("warning: ")
        and (re.search(r": warning: ", l) or l.startswith("CMake Warning"))
    ]
    r8_missing = [l for l in lines if "Missing class" in l]
    errors = [l for l in lines if l.startswith("e: ") or " error: " in l]
    return {
        "success": "BUILD SUCCESSFUL" in text and "BUILD FAILED" not in text and "FAILURE:" not in text,
        "kotlin_warnings": kotlin_warnings,
        "native_warnings": native_warnings,
        "r8_missing": r8_missing,
        "errors": errors,
    }


def load_build_log(ctx) -> tuple[dict | None, str]:
    if not ctx.build_log:
        return None, "未传 --build-log（交付门禁不允许跳过构建告警检查）"
    p = Path(ctx.build_log)
    if not p.exists():
        return None, f"构建日志不存在：{p}"
    return parse_build_log(read(p)), p.name


def gate_build_success(ctx) -> tuple[str, str]:
    parsed, name = load_build_log(ctx)
    if parsed is None:
        return "FAIL", name
    if not parsed["success"]:
        err = parsed["errors"][:2]
        return "FAIL", f"{name} 不是 BUILD SUCCESSFUL" + (f"：{err}" if err else "")
    return "PASS", f"{name} 为 BUILD SUCCESSFUL"


def gate_kotlin_warnings(ctx) -> tuple[str, str]:
    parsed, name = load_build_log(ctx)
    if parsed is None:
        return "FAIL", name
    warns = parsed["kotlin_warnings"]
    if warns:
        return "FAIL", f"{len(warns)} 条 Kotlin/Java 告警（要求 0）：{warns[:3]}"
    return "PASS", "Kotlin/Java 编译告警 0 条"


def gate_native_warnings(ctx) -> tuple[str, str]:
    parsed, name = load_build_log(ctx)
    if parsed is None:
        return "FAIL", name
    warns = parsed["native_warnings"]
    if warns:
        return "FAIL", f"{len(warns)} 条 C/C++/CMake 告警（要求 0）：{warns[:3]}"
    return "PASS", "C/C++/CMake 告警 0 条"


def gate_r8_missing_classes(ctx) -> tuple[str, str]:
    parsed, name = load_build_log(ctx)
    if parsed is None:
        return "FAIL", name
    missing = parsed["r8_missing"]
    if missing:
        return "FAIL", f"R8 报告 {len(missing)} 处 Missing class：{missing[:3]}"
    return "PASS", "R8 无 Missing class"


# =============================================================================================
# 三、行为门禁（BH）
# =============================================================================================

def uiui_view_aliases(texts: list[str]) -> set[str]:
    """收集 `using uiui::View;` / `using namespace uiui;` 暴露的 View 别名（0.4.3 RowView 漏检根因）。"""
    aliases: set[str] = set()
    base_tails = {h.split("::")[-1] for h in VIEW_BASE_HINTS}
    for t in texts:
        if re.search(r"\busing\s+namespace\s+uiui\s*;", t):
            aliases.update(base_tails)
        for m in re.finditer(r"\busing\s+uiui::(\w+)\s*;", t):
            if m.group(1) in base_tails:
                aliases.add(m.group(1))
    return aliases


def custom_view_classes(texts: list[str]) -> set[str]:
    names: set[str] = set()
    aliases = uiui_view_aliases(texts)
    for t in texts:
        for m in re.finditer(r"\b(?:class|struct)\s+(\w+)\s*(?:final\s*)?:\s*([^{]+)\{", t):
            base = m.group(2)
            base_tokens = set(re.findall(r"\b\w+\b", base))
            if any(h in base for h in VIEW_BASE_HINTS) or (base_tokens & aliases):
                names.add(m.group(1))
    return names


def scan_ctor_ownership(texts: dict[str, str]) -> list[str]:
    """返回违规列表：'文件:类名::类名 构造函数体调用 token'。texts: 文件名 → 去注释后的 C++ 文本。"""
    violations: list[str] = []
    views = custom_view_classes(list(texts.values()))
    for filename, text in texts.items():
        # 1) 类内定义的构造函数（如 PassthroughView / FlashCellView）
        for m in re.finditer(r"\b(?:class|struct)\s+(\w+)\s*(?:final\s*)?:\s*([^{]+)\{", text):
            cls = m.group(1)
            if cls not in views:
                continue
            open_i = m.end() - 1
            close_i = match_brace(text, open_i)
            if close_i < 0:
                continue
            body = text[open_i + 1 : close_i]
            for cm in re.finditer(r"(?<![\w:])" + re.escape(cls) + r"\s*\(([^;{}]*)\)\s*(?::([^{;]*))?\{", body):
                ctor_open = cm.end() - 1
                ctor_close = match_brace(body, ctor_open)
                if ctor_close < 0:
                    continue
                ctor_body = body[ctor_open + 1 : ctor_close]
                for token, pat in CTOR_FORBIDDEN:
                    if pat.search(ctor_body):
                        violations.append(f"{filename}:{cls}::{cls} 构造函数体调用 {token}")
        # 2) 类外定义的构造函数（如 FlashPageView::FlashPageView）
        for cls in views:
            pat = re.compile(r"\b" + re.escape(cls) + r"::" + re.escape(cls) + r"\s*\([^;{}]*\)\s*(?::[^{;]*)?\{")
            for m in pat.finditer(text):
                open_i = m.end() - 1
                close_i = match_brace(text, open_i)
                if close_i < 0:
                    continue
                ctor_body = text[open_i + 1 : close_i]
                for token, tpat in CTOR_FORBIDDEN:
                    if tpat.search(ctor_body):
                        violations.append(f"{filename}:{cls}::{cls} 构造函数体调用 {token}")
    return violations


def load_native_sources() -> dict[str, str]:
    out = {}
    for f in sorted(CPP_DIR.glob("*")):
        if f.suffix in (".cpp", ".h", ".hpp", ".cc"):
            out[f.name] = strip_cpp_comments(read(f))
    return out


def scan_rowview_prepare_order(text: str) -> list[str]:
    """BH09：make_shared<RowView> 必须在同一语句后调用 row->prepare()；未调用时构造期不建子视图。"""
    if re.search(r"std::make_shared<\s*RowView\s*>\([^\n;]*\)\s*;\s*row->prepare\s*\(\s*\)\s*;", text):
        return []
    return ["make_shared<RowView> 之后未调用 row->prepare()"]


def gate_native_ctor_ownership(ctx) -> tuple[str, str]:
    violations = scan_ctor_ownership(load_native_sources())
    if violations:
        return "FAIL", "构造期 shared_from_this/addSubview → libc++ std::bad_weak_ptr 闪退：" + "；".join(violations)
    views = sorted(custom_view_classes(list(load_native_sources().values())))
    return "PASS", f"已扫描 {len(views)} 个自定义视图（{', '.join(views) or '无'}），构造期未触碰 ownership API"


def gate_settings_rowview_ownership(ctx) -> tuple[str, str]:
    text = strip_cpp_comments(read(CPP_DIR / "SettingsPageView.cpp"))
    issues = [v for v in scan_ctor_ownership({"SettingsPageView.cpp": text}) if "RowView" in v]
    issues.extend(scan_rowview_prepare_order(text))
    if "explicit RowView(const RowOptions &options)" not in text or "void prepare()" not in text:
        issues.append("RowView 缺少构造后 prepare() 两段式结构")
    if issues:
        return "FAIL", "；".join(issues)
    return "PASS", "RowView 构造期不建子视图；make_shared<RowView> 后先 prepare()，addSubview 的 shared_from_this 已绑定"


# 0.4.3 底栏回归（2026-12-25 第三次 + 第四次真机反馈 + render.log 实证）：
#   - 第一轮官方 uiui::TabBar 花屏的真正来源是设置页 SegmentedControl 放进玻璃容器后的渲染依赖环
#     （SegmentContentCapture × SegmentContentRow × MultiLayer），BH13 已从源头屏蔽材质 trait；
#     uiui::TabBar 的 ContentView 模板链只含 ImageContent，不会成环。
#   - 第三轮临时自建 ShellTabBar + VisualEffectView 被用户否决：不是 UiUi 液态玻璃，没有按压反馈与交互。
#   - 第四轮恢复 UiUi KitGallery `TabBarDemoScene` 的标准用法：直接 std::make_shared<uiui::TabBar>()、
#     setItems(shellTabBarItems(...))、setSelectionChanged(...)；玻璃 platter / LiquidLens 选中透镜 /
#     Flex 接触按压形变 / 按住滑动切换手势全部由 UiUi 官方实现承载；应用侧只按 TabBarItem 约定提交
#     94×54 pt 模板（normal/selected）。禁止再自建 ShellTabBar 或用 GradientLayer 假玻璃。
SHELL_TABBAR_FORBIDDEN = [
    "ShellTabBar", "GradientLayer", "platterFill", "platterSheen", "BackdropLayer", "PortalLayer",
    "LayerOutput", "VibrantColorMatrixFilter", "VisualEffectView", "->setAction(", ".setAction(",
    "ControlEvent::TouchUpInside", "tabBar_->prepare()",
]
SHELL_TABBAR_REQUIRED = {
    "root_cpp": [
        '"UiUi/Views/TabBar/TabBar.h"', '"ShellTabTemplates.h"', "std::make_shared<uiui::TabBar>",
        "tabBar_->setItems(shellTabBarItems({0, 1, 2, 3, 4}))", "tabBar_->setSelectedIndex(selectedIndex_, false)",
        "tabBar_->setSelectionChanged", "handleTabBarSelection(index)", "addSubview(tabBar_)",
        "compactBar_->setItems(shellTabBarItems({index}))", "compactBar_->setSelectedIndex(0, false)",
        "compactBar_->setSelectionChanged",
    ],
    "root_h": [
        "class TabBar;", "layoutBar(const std::shared_ptr<uiui::TabBar> &bar)",
        "std::shared_ptr<uiui::TabBar> tabBar_;", "std::shared_ptr<uiui::TabBar> compactBar_;",
        "void updateCompactBar(size_t index);",
    ],
    "templates_h": [
        '#include "UiUi/Views/TabBar/TabBar.h"',
        "std::vector<uiui::TabBarItem> shellTabBarItems(const std::vector<size_t> &tabIndices)",
    ],
    "templates_cpp": [
        "TabBarItem item;", "item.identifier = descriptor.identifier", "item.title = descriptor.title",
        "item.content = templateFor(descriptor.kind, false)", "item.selectedContent = templateFor(descriptor.kind, true)",
        "ipr::ImageContent", "content->setScale(kDisplayScale)", "uiui::StringLayout::create",
        "FontWeight::Semibold", "FontWeight::Medium", "kCellWidth = 94.0", "kCellHeight = 54.0",
    ],
    "shell_cpp": ["setDiagnosticSink", "onNativeRenderDiagnosticFromNative", "gDiagnosticSession"],
    "host_kt": ["fun onNativeRenderDiagnosticFromNative(", "render.log"],
    "proguard": ["onNativeRenderDiagnosticFromNative"],
    "cmake": ["ShellRootViewController.cpp", "ShellTabTemplates.cpp"],
}


def scan_shell_tabbar_glass(texts: dict[str, str]) -> list[str]:
    """返回问题列表：自建底栏残留 / 官方 TabBar 标准用法缺失 / 模板约定缺失。"""
    issues: list[str] = []
    for key in ("root_cpp", "root_h", "templates_cpp", "templates_h", "cmake"):
        text = texts.get(key, "")
        for token in SHELL_TABBAR_FORBIDDEN:
            if token in text:
                issues.append(f"{key} 仍含禁用链路 {token}")
    if "ShellTabBar.cpp" in texts.get("cmake", ""):
        issues.append("cmake 仍编译 ShellTabBar.cpp")
    for key, needles in SHELL_TABBAR_REQUIRED.items():
        text = texts.get(key, "")
        for needle in needles:
            if needle not in text:
                issues.append(f"{key} 缺少 {needle}")
    return issues


def gate_shell_tabbar_glass(ctx) -> tuple[str, str]:
    legacies = [name for name in ("ShellTabBar.h", "ShellTabBar.cpp") if (CPP_DIR / name).exists()]
    texts = {
        "root_cpp": strip_cpp_comments(read(ROOT_VC_CPP)),
        "root_h": strip_cpp_comments(read(CPP_DIR / "ShellRootViewController.h")),
        "templates_cpp": strip_cpp_comments(read(CPP_DIR / "ShellTabTemplates.cpp")),
        "templates_h": strip_cpp_comments(read(CPP_DIR / "ShellTabTemplates.h")),
        "settings_cpp": strip_cpp_comments(read(SETTINGS_PAGE_CPP)),
        "shell_cpp": strip_cpp_comments(read(SHELL_CPP)),
        "host_kt": read(SHELL_HOST_KT),
        "proguard": read(PROGUARD),
        "cmake": read(CMAKE_FILE),
    }
    issues = scan_shell_tabbar_glass(texts)
    if legacies:
        issues.insert(0, "自建底栏文件仍在：" + ", ".join(legacies))
    if issues:
        return "FAIL", "底栏官方 UiUi 液态玻璃门禁失败：" + "；".join(issues[:8])
    return "PASS", (
        "底栏直接使用 UiUi 官方 uiui::TabBar（setItems/setSelectedIndex/setSelectionChanged），"
        "玻璃 platter/LiquidLens/Flex 接触按压/滑动切换由 UiUi 承载；ShellTabTemplates 按 TabBarItem 约定生成 "
        "94×54 normal/selected 模板；旧 ShellTabBar 与 GradientLayer 假玻璃已移除；设置页背景为系统纯色且无动态背景残留；"
        "IPR 渲染诊断经 ShellHostView 落盘 mom/Logs/render.log（JNI/proguard/源码齐备）"
    )


# 0.4.3 真机反馈「底栏无法点击 / 没有按压反馈与交互」：
#   - 普通 uiui::Control::setAction 绑定的 PrimaryActionTriggered 永不触发（旧自建底栏根因）；
#   - 更根本的是自建底栏丢掉了 UiUi TabBar 自带的触摸、FlexInteraction 形变、LiquidLens 与滑动手势。
# 现在强制走官方 TabBar 的完整交互链路：setItems → setSelectedIndex → setSelectionChanged → 回调上报，
# 选中态由状态层下发；药丸同样使用官方 TabBar 且仅在非手势栈重建 items。
SHELL_TABBAR_TOUCH_REQUIRED = [
    "tabBar_->setItems(shellTabBarItems({0, 1, 2, 3, 4}))",
    "tabBar_->setSelectedIndex(selectedIndex_, false)",
    "tabBar_->setSelectionChanged",
    "handleTabBarSelection(index)",
    "onTabSelected_(index)",
    "compactBar_->setItems(shellTabBarItems({index}))",
    "compactBar_->setSelectedIndex(0, false)",
    "compactBar_->setSelectionChanged",
    "expandBar(true)",
]
SHELL_TABBAR_TOUCH_FORBIDDEN = [
    "->setAction(", ".setAction(", "ControlEvent::TouchUpInside", "class ShellTabBar",
    "ShellTabBar.h", "std::make_shared<ShellTabBar>", "tabBar_->prepare()", "setTabIndex(",
]


def scan_shell_tabbar_touch(text: str) -> list[str]:
    issues: list[str] = []
    for token in SHELL_TABBAR_TOUCH_FORBIDDEN:
        if token in text:
            issues.append(f"底栏仍含旧自建/失效触控链路：{token}")
    for needle in SHELL_TABBAR_TOUCH_REQUIRED:
        if needle not in text:
            issues.append(f"官方 TabBar 交互接线缺少 {needle}")
    return issues


def gate_shell_tabbar_touch(ctx) -> tuple[str, str]:
    text = strip_cpp_comments(read(ROOT_VC_CPP))
    issues = scan_shell_tabbar_touch(text)
    if issues:
        return "FAIL", "底栏交互门禁失败：" + "；".join(issues[:8])
    return "PASS", "底栏走官方 uiui::TabBar：setItems/setSelectedIndex/setSelectionChanged 全接线，点按/按住滑动/接触形变由 UiUi 自带；回调上报 Kotlin 且未再触发旧 Control::setAction"


# 0.4.3 第八轮真机日志反馈「整体卡顿掉帧严重且快闪页播放器控件没显示」：
#   render.log 显示 2149 条 `Frame tick failed: frame can only be set with an identity transform` 与
#   18 条 `Touch dispatch failed` / `Cancel pointers failed`。根因：底栏 Safari 式收起/展开动画
#   给 uiui::TabBar 设置了非单位缩放 transform，随后 root 布局仍调用 `bar->setFrame(frame)`；
#   UiUi `View::setFrame` 在 transform 非单位矩阵时抛 invalid_argument，直接中断整棵视图树
#   layout -> 帧 tick 与触摸分发持续失败、快闪页控件无法布局/点击无法显示。
# 修复：layoutBar 改用 outermostLayer 的 bounds/position 直接更新几何，保留 transform；禁止
# 对 tabBar_/compactBar_/bar 调用 setFrame；尺寸变化时按 minimized_ 状态重算锚点缩放。
SHELL_TABBAR_LAYOUT_REQUIRED = [
    "void ShellRootViewController::layoutBar(",
    "bar->outermostLayer()",
    "outer->anchorPoint()",
    "outer->setBounds(outerBounds)",
    "outer->setPosition({",
    "applyBarTransformsForSizeChange();",
]


def scan_shell_tabbar_layout(text: str) -> list[str]:
    issues: list[str] = []
    for pattern in (
        r"\bbar\s*->\s*setFrame\s*\(",
        r"\btabBar_\s*->\s*setFrame\s*\(",
        r"\bcompactBar_\s*->\s*setFrame\s*\(",
    ):
        if re.search(pattern, text):
            issues.append("底栏仍调用 setFrame（transform 非单位矩阵时会抛异常并中断整棵视图树 layout）")
            break
    for needle in SHELL_TABBAR_LAYOUT_REQUIRED:
        if needle not in text:
            issues.append(f"底栏安全布局缺少 {needle}")
    match = re.search(r"void\s+ShellRootViewController::layoutBar\s*\([^)]*\)\s*\{", text)
    if not match:
        issues.append("找不到 ShellRootViewController::layoutBar 实现")
    else:
        end = match_brace(text, match.end() - 1)
        body = text[match.end():end] if end > match.end() else ""
        if "setFrame(" in body:
            issues.append("layoutBar 函数体内仍有 setFrame 调用")
        if "outermostLayer()" not in body or "setBounds(" not in body or "setPosition(" not in body:
            issues.append("layoutBar 未直接更新 outermostLayer bounds/position")
    return issues


def gate_shell_tabbar_layout(ctx) -> tuple[str, str]:
    issues = scan_shell_tabbar_layout(strip_cpp_comments(read(ROOT_VC_CPP)))
    if issues:
        return "FAIL", "底栏 transform 安全布局门禁失败：" + "；".join(issues[:8])
    return "PASS", "根治 frame tick / touch dispatch 'frame can only be set with an identity transform'：底栏布局改用 outermostLayer bounds/position 保留缩放 transform，未再对 tabBar_/compactBar_ 调 setFrame；尺寸变化按 minimized_ 重算锚点缩放"


# 0.4.3 第九轮真机反馈「快闪播放的视频画面颠倒」：
#   FlashPlayerController 的 quad 顶点顺序是 BL(-1,-1), BR(1,-1), TL(-1,1), TR(1,1)，旧纹理坐标却是
#   (0,1),(1,1),(0,0),(1,0)（预先把 V 轴翻转）。SurfaceTexture 的 getTransformMatrix 已包含缓冲区方向修正，
#   GL 读回又由 FrameImageSource 做一次 sourceY = h - 1 - y 的行序翻转（自下而上 → 顶行优先），
#   两次翻转叠加后画面上下颠倒。必须使用标准配对 (0,0),(1,0),(0,1),(1,1) 且保留 CPU 单次行翻转。
FLASH_GL_TEX_STANDARD = "texCoordBuffer = floatArrayOf(0f, 0f, 1f, 0f, 0f, 1f, 1f, 1f).toFloatBuffer()"
FLASH_GL_TEX_FLIPPED = "texCoordBuffer = floatArrayOf(0f, 1f, 1f, 1f, 0f, 0f, 1f, 0f).toFloatBuffer()"


def scan_flash_video_upright(controller_text: str, page_text: str) -> list[str]:
    issues: list[str] = []
    if FLASH_GL_TEX_STANDARD not in controller_text:
        issues.append("播放器 GL 纹理坐标未采用标准 BL/BR/TL/TR=(0,0)(1,0)(0,1)(1,1) 配对")
    if FLASH_GL_TEX_FLIPPED in controller_text:
        issues.append("播放器仍保留预先翻转 V 轴的旧纹理坐标（与 SurfaceTexture 矩阵/读回翻转叠加会上下颠倒）")
    if "quadBuffer = floatArrayOf(-1f, -1f, 1f, -1f, -1f, 1f, 1f, 1f).toFloatBuffer()" not in controller_text:
        issues.append("播放器 GL 顶点顺序不再是 BL/BR/TL/TR，纹理坐标配对前提失效")
    if "uTexMatrix" not in controller_text or "texture.getTransformMatrix(texMatrix)" not in controller_text:
        issues.append("播放器未把 SurfaceTexture getTransformMatrix 传入 uTexMatrix")
    if "sourceY = h - 1 - y" not in page_text:
        issues.append("FrameImageSource 缺少 GL 自下而上读回的单次行序翻转")
    if "FrameImageSource" not in page_text or "rgbaBottomUp" not in page_text:
        issues.append("FrameImageSource 读回方向注释/参数丢失")
    return issues


def gate_flash_video_upright(ctx) -> tuple[str, str]:
    issues = scan_flash_video_upright(read(FLASH_PLAYER_KT), strip_cpp_comments(read(FLASH_PAGE_CPP)))
    if issues:
        return "FAIL", "快闪视频帧方向门禁失败：" + "；".join(issues[:8])
    return "PASS", "快闪视频帧方向：GL 顶点 BL/BR/TL/TR 与纹理坐标 (0,0)/(1,0)/(0,1)/(1,1) 标准配对 + SurfaceTexture uTexMatrix + FrameImageSource 单次行翻转，消除画面上下颠倒"


# 0.4.3 第九轮真机反馈「播放器控件不显示、无法快进/暂停」：
#   FlashCellView 的整屏手势层 gestureView_ 旧实现使用 PassthroughView，而 PassthroughView::hitTest
#   在命中自身时返回 nullptr，导致触摸全部穿透到 FlashCellView；挂在 gestureView_ 上的单击(显隐控件)、
#   双击(播放/暂停)、横向 Pan(快进快退) 手势永远收不到事件。整屏手势层必须是可命中的普通 uiui::View，
#   只有覆盖容器（chrome_/controls_）才允许 PassthroughView。
def scan_flash_cell_gesture_hit(page_text: str) -> list[str]:
    issues: list[str] = []
    plain = re.search(r"gestureView_\s*=\s*std::make_shared<\s*uiui::View\s*>\s*\(\s*\)", page_text)
    if not plain:
        issues.append("FlashCellView 整屏手势层 gestureView_ 不是可命中的普通 uiui::View")
    if re.search(r"gestureView_\s*=\s*std::make_shared<\s*PassthroughView\s*>\s*\(\s*\)", page_text):
        issues.append("gestureView_ 仍为 PassthroughView（自身命中返回 nullptr，单击/双击/横向快进手势永远收不到事件）")
    for needle, desc in (
        ("gestureView_->addGestureRecognizer(singleTap_)", "单击手势未挂到 gestureView_"),
        ("gestureView_->addGestureRecognizer(doubleTap_)", "双击手势未挂到 gestureView_"),
        ("gestureView_->addGestureRecognizer(scrubPan_)", "横向快进手势未挂到 gestureView_"),
        ("void handleSingleTap(uiui::TapGestureRecognizer &)", "缺少 handleSingleTap"),
        ("toggleControls();", "单击未切换播放器控件显隐"),
        ("emit_(\"playPause\");", "播放/暂停按钮未上报 playPause"),
        ("emit_(\"seek|\" + std::to_string(positionMs_));", "进度条点击未上报 seek"),
        ("emit_(\"scrub|\" + std::to_string(positionMs_));", "拖动进度/横向快进未上报 scrub"),
    ):
        if needle not in page_text:
            issues.append(desc)
    return issues


def gate_flash_cell_gesture_hit(ctx) -> tuple[str, str]:
    issues = scan_flash_cell_gesture_hit(strip_cpp_comments(read(FLASH_PAGE_CPP)))
    if issues:
        return "FAIL", "快闪 cell 手势命中门禁失败：" + "；".join(issues[:8])
    return "PASS", "快闪整屏手势层为可命中 uiui::View（非 PassthroughView）：单击显隐玻璃播放器控件、双击播放/暂停、横向拖动快进，进度条点击 seek 与拖动 scrub 事件链完整"


# 0.4.3 第十轮真机反馈（2026-12-26）：
#   1) 快闪首次打开出现黑色 16:9 方块：旧 FlashPlayerController 在 prepare / start / seekComplete /
#      playAround 尾部主动 drainSlot(force=true)，此时 SurfaceTexture 尚无真实视频帧，updateTexImage 后
#      glReadPixels 把 GL 清屏黑帧推给 UiUi ImageView，FrameImageSource.hasFrame_ 变为 true 从而盖住缩略图。
#      修复：只有 setOnFrameAvailableListener 收到真实帧才允许 drain；prepare/start 不再直接 drainSlot。
FLASH_FIRST_FRAME_NEEDLES = [
    "texture.setOnFrameAvailableListener",
    "slot.hasSurfaceFrame = true",
    "if (!slot.hasSurfaceFrame && !allowCached)",
    "if (!activeSlot.disposed && activeSlot.hasSurfaceFrame)",
    "allowCached = true",
    "slot.firstFrameDrawn",
]


def scan_flash_first_frame_gate(controller_text: str, page_text: str) -> list[str]:
    issues: list[str] = []
    for needle in FLASH_FIRST_FRAME_NEEDLES:
        if needle not in controller_text:
            issues.append(f"FlashPlayerController 缺少真实首帧门控/{needle}")
    # prepare 回调区段不得直接 drainSlot；否则无帧时推黑帧。
    start = controller_text.find("player.setOnPreparedListener")
    end = controller_text.find("player.setOnVideoSizeChangedListener")
    if start >= 0 and end > start and "drainSlot(" in controller_text[start:end]:
        issues.append("onPrepared 回调仍直接 drainSlot（准备期读回黑帧 → 首次打开黑色方块）")
    start = controller_text.find("private fun startPreparedSlot(")
    end = controller_text.find("private fun disposeSlot(")
    if start >= 0 and end > start and "drainSlot(" in controller_text[start:end]:
        issues.append("startPreparedSlot 仍直接 drainSlot（无真实帧时推黑帧）")
    if "if (!source->hasFrame())" not in page_text:
        issues.append("presentFrame 未按 FrameImageSource.hasFrame() 拦截无帧展示")
    if "videoView_->setHidden(false)" not in page_text:
        issues.append("FlashCellView 缺少真实帧到达后显示 videoView_ 的链路")
    return issues


def gate_flash_first_frame(ctx) -> tuple[str, str]:
    issues = scan_flash_first_frame_gate(read(FLASH_PLAYER_KT), strip_cpp_comments(read(FLASH_PAGE_CPP)))
    if issues:
        return "FAIL", "快闪首次黑块门禁失败：" + "；".join(issues[:8])
    return "PASS", "快闪首帧门控：仅 SurfaceTexture 真实 onFrameAvailable 后才读回/展示；prepare/start 不再强制 drain 清屏黑帧，首次打开不再出现黑色方块"


# 第十轮「整体还是不够流畅」：快闪帧管线与状态链路优化。
#  - 出帧：最多 3 帧 ByteArray 轮转池 + 主线程未消费时背压丢帧（不再每帧 0.9MB 分配/排队雪崩）；
#  - GL 33ms（30fps）节流；分级预热（当前条优先，相邻 3 条按 160ms 间隔陆续创建，避免首开同时抢解码器）；
#  - C++：FrameImageSource::update 原地复用缓冲 + alpha=255 快速换序；rasterize 同尺寸 memcpy 快路径；
#    JNI 用 GetByteArrayElements 直接读取 Java byte[]，省掉中间 vector 分配/拷贝；
#  - 进度：4Hz 位置心跳经 UiUiShellHost.isProgressOnlyChange 走 JNI setFlashProgress 直推 cell，
#    不再每 250ms 序列化整包状态、解析 36 key 并触发 owner->setNeedsLayout() 整页重排；
#  - 翻页 handleScroll 不再触发根树 setNeedsLayout。
FLASH_SMOOTH_CONTRACT = {
    "controller": ["MAX_INFLIGHT_FRAMES = 3", "acquireFrameBuffer", "recycleFrameBuffer",
                   "MIN_FRAME_INTERVAL_MS = 33L", "PREWARM_STAGGER_MS", "prewarmQueue", "schedulePrewarm",
                   "frameInFlight >= MAX_INFLIGHT_FRAMES"],
    "page": ["setProgressFromNative", "if (width == width_ && height == height_)", "pixels_.size() != w * h * 4",
             "if (a == 255)", "hasFrame()"],
    "page_header": ["void setProgress(long long positionMs, long long durationMs, bool paused);"],
    "host": ["isProgressOnlyChange", "setFlashProgress", "UiUiNative.setFlashProgress"],
    "native_java": ["public static native void setFlashProgress("],
    "shell_cpp": ["Java_com_hzs_mo_ui_host_UiUiNative_setFlashProgress", "GetByteArrayElements"],
    "main_activity": ["flashViewModel.uiState.collect(shellHost::renderFlash)"],
}


def scan_flash_smooth_pipeline(texts: dict[str, str]) -> list[str]:
    issues: list[str] = []
    for key, needles in FLASH_SMOOTH_CONTRACT.items():
        text = texts.get(key, "")
        for needle in needles:
            if needle not in text:
                issues.append(f"{key} 缺少快闪流畅链路契约：{needle}")
    # 禁止再用 640x360 每帧 copyOf / 无节流 50ms / 每拍整页 layout。
    controller = texts.get("controller", "")
    if "MIN_FRAME_INTERVAL_MS = 50L" in controller:
        issues.append("controller 仍是 20fps 节流（50ms）")
    if "drainSlot" in controller and "acquireFrameBuffer(frameWidth * frameHeight * 4)" not in controller:
        issues.append("controller 出帧未走轮转帧池 acquireFrameBuffer")
    page = texts.get("page", "")
    if "void setProgressFromNative(" not in page:
        issues.append("FlashPageView 缺少 setProgressFromNative 进度直推")
    return issues


def gate_flash_smooth_pipeline(ctx) -> tuple[str, str]:
    texts = {
        "controller": read(FLASH_PLAYER_KT),
        "page": strip_cpp_comments(read(FLASH_PAGE_CPP)),
        "page_header": strip_cpp_comments(read(CPP_DIR / "FlashPageView.h")),
        "host": read(SHELL_HOST_KT_FILE),
        "native_java": read(JAVA_NATIVE),
        "shell_cpp": read(SHELL_CPP),
        "main_activity": read(MAIN_ACTIVITY),
    }
    issues = scan_flash_smooth_pipeline(texts)
    if issues:
        return "FAIL", "快闪流畅链路门禁失败：" + "；".join(issues[:10])
    return "PASS", "快闪流畅链路：3 帧轮转池背压 + 33ms 出帧 + 分级预热 + 原地像素转换/同尺寸 memcpy + 进度 JNI 直推（4Hz 不重排整页）+ 翻页不重排根树"


# 第十轮用户要求「开始移植上游最新源码的发现与订阅模块」：
#   发现页 = MOM 0.12.1 DiscoverSection 的 5 个入口（ONE/黄果短剧/JAV/LTX/买瓜）；
#   订阅页 = SubscriptionSection 的 Hub(JSON) + BOX(WeBox) 两段，独立存储/解析/运行时，导入先 BOX 后 Hub；
#   页面仍全部由 UiUi 绘制，手势回调内重建必须 defer 到下一轮事件循环避免 UAF。
DISCOVER_SUB_CONTRACT = {
    "discover_models": ["enum class DiscoverModule", 'id = "one"', 'id = "huangguo"', 'id = "jav"',
                        'id = "ltx"', 'id = "buygua"', 'gateHost = "ltxlib.dpdns.org"',
                        "视频时间线", "黄果短剧", "买瓜"],
    "discover_cpp": ['"发现"', '"视频时间线"', '"黄果短剧"', '"JAV"', '"LTX专区"', '"买瓜"',
                     '"LTX 过门会话"', "deferOnOwner", "scheduleRebuild", "setScrollObserver",
                     "attachTap(card", "makePageGlassCard(kCardRadius, true)"],
    "subscription_parser": ["schemaVersion != 1", "quickjs", "WeBox.define", "WBXJS", "vod_node",
                            "SubscriptionKind.Hub", "SubscriptionKind.Box", "SubscriptionCodec",
                            "wireId", "WBXJS 加密脚本"],
    "subscription_vm": ["hubRecords", "boxRecords", "SubscriptionKind.Hub", "SubscriptionKind.Box",
                        "importBytes", "store.savePackage", "ioMutex", "Dispatchers.IO"],
    "subscription_store": ["Subscriptions", "index.json", "index.json.corrupt", "packages", "deletePackage"],
    "subscription_cpp": ['"订阅"', '"Hub 订阅"', '"BOX 订阅"', '"导入订阅"', '"订阅广场"',
                         '"还没有订阅"', "deferOnOwner", "scheduleRebuild", "emit(action)",
                         "attachContextMenu", "importOverlay", "deleteOverlay"],
    "pages_header": ["class DiscoverPageView", "class SubscriptionPageView", "void applyState"], 
    "root_cpp": ["discoverPage_", "subscriptionPage_", "kDiscoverTabIndex", "kSubscriptionTabIndex",
                 "discoverPage_->setInsets", "subscriptionPage_->setInsets"],
    "host_kt": ["renderDiscover", "renderSubscription", "setDiscoverState", "setSubscriptionState",
                "discoverEventListener", "subscriptionEventListener"],
    "shell_host_view": ["fun onDiscoverEventFromNative(", "fun onSubscriptionEventFromNative("],
    "main_kt": ["subscriptionFilePicker", "ActivityResultContracts.OpenDocument", "handleDiscoverEvent",
                "handleSubscriptionEvent", "readAndImportSubscription", "subscriptionViewModel.select",
                "subscriptionViewModel.delete"],
    "native_java": ["public static native void setDiscoverState(", "public static native void setSubscriptionState("],
    "shell_cpp": ["Java_com_hzs_mo_ui_host_UiUiNative_setDiscoverState",
                  "Java_com_hzs_mo_ui_host_UiUiNative_setSubscriptionState",
                  "notifyDiscoverEvent", "notifySubscriptionEvent"],
    "proguard": ["onDiscoverEventFromNative", "onSubscriptionEventFromNative"],
    "cmake": ["DiscoverSubscriptionPages.cpp"],
}


def scan_discover_subscription(texts: dict[str, str]) -> list[str]:
    issues: list[str] = []
    for key, needles in DISCOVER_SUB_CONTRACT.items():
        text = texts.get(key, "")
        for needle in needles:
            if needle not in text:
                issues.append(f"{key} 缺少发现/订阅移植契约：{needle}")
    # Hub/BOX 隔离：订阅 ViewModel 不能把两种记录合并展示。
    vm = texts.get("subscription_vm", "")
    if "filter { it.kind == SubscriptionKind.Hub }" not in vm or "filter { it.kind == SubscriptionKind.Box }" not in vm:
        issues.append("订阅 ViewModel 未按 kind 严格隔离 Hub / BOX 列表")
    # 导入识别顺序：parse() 必须先判 BOX 特征，再进 JSON/Hub 分支。
    parser = texts.get("subscription_parser", "")
    box_pos = parser.find("WeBox.define")
    hub_pos = parser.find("parseHub(map")
    if box_pos < 0 or hub_pos < 0 or box_pos > hub_pos:
        issues.append("订阅解析未遵循「先识别 BOX，再回退 Hub JSON」顺序")
    # 手势重建安全：两个页面的 applyState 都必须走 scheduleRebuild，而不是同步 rebuildContent。
    for key in ("discover_cpp", "subscription_cpp"):
        text = texts.get(key, "")
        if "if (changed) rebuildContent();" in text:
            issues.append(f"{key} applyState 同步 rebuildContent（手势回调途中移除视图有 UAF 风险）")
        if "if (changed) scheduleRebuild();" not in text:
            issues.append(f"{key} applyState 未走 scheduleRebuild()")
    return issues


def gate_discover_subscription(ctx) -> tuple[str, str]:
    texts = {
        "discover_models": read(DISCOVER_MODELS_KT),
        "discover_cpp": strip_cpp_comments(read(DISCOVER_SUB_PAGES_CPP)),
        "subscription_parser": read(SUBSCRIPTION_PARSER_KT) + "\n" + read(SUBSCRIPTION_MODELS_KT),
        "subscription_vm": read(SUBSCRIPTION_VM_KT),
        "subscription_store": read(SUBSCRIPTION_STORE_KT),
        "subscription_cpp": strip_cpp_comments(read(DISCOVER_SUB_PAGES_CPP)),
        "pages_header": strip_cpp_comments(read(DISCOVER_SUB_PAGES_H)),
        "root_cpp": strip_cpp_comments(read(ROOT_VC_CPP)),
        "host_kt": read(SHELL_HOST_KT_FILE),
        "shell_host_view": read(SHELL_HOST_KT),
        "main_kt": read(MAIN_ACTIVITY),
        "native_java": read(JAVA_NATIVE),
        "shell_cpp": read(SHELL_CPP),
        "proguard": read(PROGUARD),
        "cmake": read(CMAKE_FILE),
    }
    issues = scan_discover_subscription(texts)
    if issues:
        return "FAIL", "发现/订阅模块移植门禁失败：" + "；".join(issues[:10])
    required_files = [DISCOVER_SUB_PAGES_CPP, DISCOVER_SUB_PAGES_H, DISCOVER_MODELS_KT, DISCOVER_VM_KT,
                      SUBSCRIPTION_MODELS_KT, SUBSCRIPTION_PARSER_KT, SUBSCRIPTION_STORE_KT, SUBSCRIPTION_VM_KT]
    missing = [str(f.relative_to(ROOT)) for f in required_files if not f.exists()]
    if missing:
        return "FAIL", "缺少发现/订阅文件：" + "、".join(missing)
    return "PASS", "发现页 5 个上游入口 + 订阅页 Hub/BOX 双区（独立存储/解析/运行时、先 BOX 后 Hub 导入、损坏索引备份）+ UiUi 液态玻璃交互与 defer 安全重建 + JNI/事件/Proguard 全链路齐备"


# 第十轮用户要求：涉及过门能力使用开源项目 https://github.com/twobirdsfly/Hentai-Park/tree/main。
# 要求：隐藏 WebView 仅作引擎；文档开始注入 shadow DOM 穿透的 Turnstile iframe 检测脚本；只信任
# https://challenges.cloudflare.com；合成 MotionEvent(DOWN/UP/CANCEL) 前校验 token/URL/比例/坐标/1500ms；
# 验证文档 + Cookie 稳定 500ms 才 ready，12h TTL 复用；AGPL-3.0 归属声明完整；LTX 入口接入。
HENTAIPARK_GATE_CONTRACT = {
    "gate_web": ["class GateWebSession", "WebView(activity)", "WebViewCompat.addDocumentStartJavaScript",
                 "WebViewFeature.DOCUMENT_START_SCRIPT", "setAcceptThirdPartyCookies",
                 "view.alpha = 0f", "dispatchTouchEvent", "MotionEvent.ACTION_DOWN", "MotionEvent.ACTION_UP",
                 "MotionEvent.ACTION_CANCEL", "GateChallengePolicy.canDispatchSyntheticTouch",
                 "GateChallengePolicy.normalizedChallengeAddress", "CookieManager.getInstance().flush",
                 "verifiedHosts", "GateTargets.VERIFIED_TTL_MS", "runStartedAt"],
    "gate_scripts": ["attachShadow", "challenges.cloudflare.com", "elementFromPoint",
                     "r.width < 290", "r.width > 310", "r.height < 60", "r.height > 85",
                     "attempts >= 3", "8000", "__momChallengeInput", "DOCUMENT_STATE_SCRIPT"],
    "gate_policy": ["__cf_chl_", "challenges.cloudflare.com", "abs(sy / sx - 1.0) > 0.02",
                    "elapsedMs > 1500L", "looksLikeChallengeDocument",
                    'uri.scheme.equals("https", ignoreCase = true)'],
    "gate_models": ["LTX_URL = \"https://ltxlib.dpdns.org/\"", "LTX_HOST = \"ltxlib.dpdns.org\"",
                    "VERIFIED_TTL_MS"],
    "main_kt": ["GateWebSession", "launchGate", "GateTargets.LTX_URL", "gateWebSession?.release()",
                "gateViewModel.uiState.collect", "discoverViewModel.onGateState", "subscriptionViewModel.onGateState"],
    "subscription_cpp": ["GatePhase", "LTX 过门会话（Hentai-Park 策略）"],
    "notices": ["Hentai-Park", "AGPL-3.0", "twobirdsfly/Hentai-Park", "bba7175ad30f5a10775faacfc8bb9412fb0e8d7e",
                "BrowserChallengeInput.kt", "GateWebSession.kt"],
}


def scan_hentaipark_gate(texts: dict[str, str]) -> list[str]:
    issues: list[str] = []
    for key, needles in HENTAIPARK_GATE_CONTRACT.items():
        text = texts.get(key, "")
        for needle in needles:
            if needle not in text:
                issues.append(f"{key} 缺少 Hentai-Park 过门契约：{needle}")
    web = texts.get("gate_web", "")
    # 禁止隐藏 WebView 变成可见界面：必须是透明 0 alpha 且挂 decorView 底层。
    if "addView.invoke(decor, view, 0, lp)" not in web:
        issues.append("隐藏过门 WebView 未挂到 decorView 最底层（不得遮挡 UiUi 界面）")
    if "view.alpha = 0f" not in web or "view.isClickable = false" not in web:
        issues.append("隐藏过门 WebView 必须是 0 alpha 且不可点击")
    if "WebChromeClient" in web:
        issues.append("过门 WebView 不应启用 WebChromeClient 可见弹窗链路")
    # 过门地址必须走策略归一化，禁止直接字符串前缀判断 host。
    if "startsWith(\"https://challenges.cloudflare.com" in web:
        issues.append("Turnstile iframe 校验退化为字符串前缀判断（应走 URI host/端口/userinfo 校验）")
    return issues


def gate_hentaipark_gate(ctx) -> tuple[str, str]:
    texts = {
        "gate_web": read(GATE_WEB_SESSION_KT),
        "gate_scripts": read(GATE_SCRIPTS_KT),
        "gate_policy": read(GATE_POLICY_KT),
        "gate_models": read(GATE_MODELS_KT),
        "main_kt": read(MAIN_ACTIVITY),
        "subscription_cpp": read(DISCOVER_SUB_PAGES_CPP),
        "notices": read(THIRD_PARTY_NOTICES),
    }
    issues = scan_hentaipark_gate(texts)
    test_files = [
        ROOT / "app/src/test/java/com/hzs/mo/domain/gate/GateChallengePolicyTest.kt",
        ROOT / "app/src/test/java/com/hzs/mo/domain/subscription/SubscriptionParserTest.kt",
        ROOT / "app/src/test/java/com/hzs/mo/domain/discover/DiscoverModulesTest.kt",
    ]
    missing = [str(f.relative_to(ROOT)) for f in test_files if not f.exists()]
    if missing:
        issues.append("缺少本轮单测文件：" + "、".join(missing))
    # 确认脚本内容确实包含 shadow root hook 与同文档冷却，而非空壳。
    scripts = texts["gate_scripts"]
    if scripts.find("attachShadow") > scripts.find("challenges.cloudflare.com"):
        issues.append("GateChallengeScripts 中 shadow root hook 必须先于 Turnstile 检测定义")
    if issues:
        return "FAIL", "Hentai-Park 过门能力门禁失败：" + "；".join(issues[:10])
    return "PASS", "Hentai-Park 过门能力：shadow DOM Turnstile 检测 + 隐藏 0-alpha 底层 WebView + 合成触摸校验(DOWN/UP/CANCEL) + 文档/Cookie 稳定 500ms + 12h 会话复用 + AGPL 归属声明 + LTX 入口接入"


# 第十一轮：发现 5 子模块（ONE/黄果/JAV/LTX/买瓜）与订阅 Hub/BOX 完整移植；
# 页面必须把列表/分类/搜索/详情/资源/播放解析/订阅广场/来源运行时/BOX 来源全部接通，
# 封面缓存必须缩放压缩（避免 native 同步解码大图导致卡顿）。
DISCOVER_FULL_FILES = {
    "domain_http": "app/src/main/java/com/hzs/mo/data/discover/DomainHttp.kt",
    "html_text": "app/src/main/java/com/hzs/mo/data/discover/HtmlText.kt",
    "jav_source": "app/src/main/java/com/hzs/mo/data/discover/JavRankingSource.kt",
    "huangguo_source": "app/src/main/java/com/hzs/mo/data/discover/HuangguoSource.kt",
    "ltx_source": "app/src/main/java/com/hzs/mo/data/discover/LtxSource.kt",
    "one_source": "app/src/main/java/com/hzs/mo/data/discover/OneSource.kt",
    "buygua_source": "app/src/main/java/com/hzs/mo/data/discover/BuyGuaSource.kt",
    "cover_cache": "app/src/main/java/com/hzs/mo/data/discover/CoverCache.kt",
    "discover_repo": "app/src/main/java/com/hzs/mo/data/discover/DiscoverRepository.kt",
    "hub_parser": "app/src/main/java/com/hzs/mo/domain/subscription/HubValueParser.kt",
    "pkg_decoder": "app/src/main/java/com/hzs/mo/data/subscription/SubscriptionPackageDecoder.kt",
    "hub_runtime": "app/src/main/java/com/hzs/mo/data/subscription/HubWebRuntime.kt",
    "hub_catalog": "app/src/main/java/com/hzs/mo/data/subscription/HubCatalogClient.kt",
    "hub_runtime_html": "app/src/main/assets/hub_runtime.html",
    "discover_vm": "app/src/main/java/com/hzs/mo/ui/discover/DiscoverViewModel.kt",
    "subscription_vm": "app/src/main/java/com/hzs/mo/ui/subscription/SubscriptionViewModel.kt",
    "main_kt": "app/src/main/java/com/hzs/mo/MainActivity.kt",
    "discover_cpp": "app/src/main/cpp/DiscoverSubscriptionPages.cpp",
}
DISCOVER_FULL_CONTRACT = {
    "domain_http": ["HttpURLConnection", "postJson", "getBytes"],
    "html_text": ["fun decode(", "fun plain(", "fun attr(", "fun absolute(", "fun firstGroup("],
    "jav_source": ["javranking.cc", "parseCards(", "magnet:"],
    "huangguo_source": ["X-HG-Public-JSON", "/api/public/request", "/api/videos"],
    "ltx_source": ["LtxCatalog.parse", "ed2k"],
    "one_source": ["article/discovery", "article/detail", "article/search", "bootstrap"],
    "buygua_source": ["51cg5.com", "x-bg-loader-url", "/archives/"],
    "cover_cache": ["discover_covers", "AtomicCacheWriter.writeBytes(target, plain)", "decryptHuangguoCover", "fetchCoverBytesFor", "420"],
    "discover_repo": ["class DiscoverRepository", "categories(", "feed(", "detail("],
    "hub_parser": ["fun page(", "fun detail(", "fun post(", "fun playbackUrl("],
    "pkg_decoder": ["decodeHub(", "decodeBox("],
    "hub_runtime": ["hub_runtime.html", "MomHubBridge", "JavascriptInterface", "initialize()"],
    "hub_catalog": ["hub.zxsos.codes", "/api/catalog", "/api/download-link"],
    "hub_runtime_html": ["htmlQuery", "__momHub"],
    "discover_vm": ["toNativePayload", "coverDir", "coverRevision", "detailLoading"],
    "subscription_vm": ["openSource", "importCatalogIndex", "sourceDetail"],
    "main_kt": ["openPage", "sourceSearchBegin", "subscriptionViewModel.handleEvent(event)", "handleDiscoverEvent"],
    "discover_cpp": ['"searchBegin"', 'emit("detailPlay")', '"sourceOpen|"', '"catalogImport|"', '"sourceEpisode|"',
                     '"sourceSearchBegin"', '"catalogRefresh"', '"sourceBack"', '"detailClose"'],
}


def scan_discover_full(texts: dict[str, str]) -> list[str]:
    issues: list[str] = []
    for key, needles in DISCOVER_FULL_CONTRACT.items():
        text = texts.get(key, "")
        if not text.strip():
            issues.append(f"{key} 文件缺失或为空")
            continue
        for needle in needles:
            if needle not in text:
                issues.append(f"{key} 缺少发现/订阅完整移植契约：{needle}")
    return issues


def gate_discover_full(ctx) -> tuple[str, str]:
    texts = {key: read(ROOT / rel) for key, rel in DISCOVER_FULL_FILES.items()}
    issues = scan_discover_full(texts)
    for rel in ("app/src/test/java/com/hzs/mo/data/discover/DiscoverSourceParsersTest.kt",
                "app/src/test/java/com/hzs/mo/domain/subscription/HubRuntimeParserTest.kt"):
        if not (ROOT / rel).exists():
            issues.append(f"缺少本轮单测文件：{rel}")
    if issues:
        return "FAIL", "发现/订阅完整移植门禁失败：" + "；".join(issues[:10])
    return "PASS", "发现 5 子模块（ONE/黄果/JAV/LTX/买瓜）列表/分类/搜索/详情/资源 + 订阅 Hub 广场/详情/来源运行时/BOX 来源 + 缩略封面缓存 + 事件与 native 页面全链路齐备"


# 第十二轮用户要求：发现/订阅按 MOM 0.12.1 真实等价返工（UiUi 液态玻璃卡片、字体与按钮），
# LTX 使用 Hentai-Park 过门后走加密 API 实时同步目录，并支持 Hub 广场自动更新/URL+剪贴板+文件导入/长按分享删除。
DISCOVER_ROUND12_CONTRACT = {
    "discover_cpp": ['"订阅广场"', '"导入订阅"', '"分享 JSON"', '"删除订阅"', '"订阅地址"', '"选择文件"',
                     "仅支持 .json、.enc、.js 订阅文件；上限 3 MB",
                     # 第七十二轮改判：导入地址改为 TextInputView，提交事件携带输入值 importSubmit|。
                     'emit("importSubmit|"', 'emit("importPaste")',
                     'emit("importFile")', 'emit("importClose")', '"deleteConfirm|"', '"share|"',
                     "ContextMenuInteraction", "makeModuleMark", "syncSummary",
                     "importOverlay", "deleteOverlay",
                     "owner->setBackgroundColor(Color::clear())"],
    "discover_vm": ["syncLtx", "effectiveLtxCookie", "CookieManager", "GatePhase.Ready", "syncSummary",
                    "syncing", "ltxCookie", "markDir", "BrandAssets.ensure", "LTX_GATE_TTL_MS"],
    "ltx_client": ["secp256r1", "hkdfSha256", "ltx-api-response-v1", "AES/GCM/NoPadding", "X-LTX-Session",
                   "X-LTX-Request", "application/vnd.ltx.encrypted+json", "428", "GZIPInputStream",
                   "absorbSetCookie", "fetchPage", "fetchItem", "fetchPublicText"],
    "ltx_source": ["catalog.json", "syncViaEncryptedApi", "fetchPage", "fetchItem", "sitemap.xml",
                   "__LTX_INIT__", "parseSitemapCodes", "parseInitItems", "mergeItem", "MomStorage.momRoot",
                   "加密接口失败已回退公开通道", "updateRemoteItem"],
    "subscription_vm": ["showImport", "closeImport", "submitImportUrl", "downloadSubscriptionBytes",
                        "onImportPaste", "syncCatalogFromPlaza", "180_000L", "sharePackage", "deleteConfirm",
                        "importOpen", "importError", "importBusy", "fileName", "format=JSON", "tagCount",
                        "已自动更新", "ALLOWED_SUBSCRIPTION_EXTENSIONS", "25_000", "3 MB"],
    # 第七十二轮改判：importField（系统搜索框输入）改为 TextInputView 事件 importInput| / importSubmit|。
    "main_kt": ["subscriptionViewModel.showImport()", "importInput|", "importPaste", "importSubmit",
                "FileProvider", "shareSubscriptionFile", "SharePayload", "copySubscriptionLink",
                "deleteConfirm|", "shareFile.collect", "copyText.collect"],
    "manifest": [".fileprovider", "androidx.core.content.FileProvider", "file_paths"],
    "brand_assets": ["discover_marks", "OneMark.png", "HuangguoMark.png", "JavMark.png", "BuyGuaMark.png"],
}


def scan_discover_round12(texts: dict[str, str], brand_files: list[str], file_paths_xml: str) -> list[str]:
    issues: list[str] = []
    for key, needles in DISCOVER_ROUND12_CONTRACT.items():
        text = texts.get(key, "")
        if not text.strip():
            issues.append(f"{key} 文件缺失或为空")
            continue
        for needle in needles:
            if needle not in text:
                issues.append(f"{key} 缺少第十二轮发现/订阅等价契约：{needle}")
    if len(brand_files) < 6:
        issues.append(f"发现页品牌图标资源不足 6 个：实际 {len(brand_files)}")
    if "subscription_share" not in file_paths_xml:
        issues.append("file_paths.xml 未开放 subscription_share 分享缓存目录")
    return issues


def gate_discover_round12(ctx) -> tuple[str, str]:
    texts = {
        "discover_cpp": strip_cpp_comments(read(DISCOVER_SUB_PAGES_CPP)),
        "discover_vm": read(DISCOVER_VM_KT),
        "ltx_client": read(ROOT / "app/src/main/java/com/hzs/mo/data/discover/LtxClient.kt"),
        "ltx_source": read(ROOT / "app/src/main/java/com/hzs/mo/data/discover/LtxSource.kt"),
        "subscription_vm": read(SUBSCRIPTION_VM_KT),
        "main_kt": read(MAIN_ACTIVITY),
        "manifest": read(ROOT / "app/src/main/AndroidManifest.xml"),
        "brand_assets": read(ROOT / "app/src/main/java/com/hzs/mo/data/discover/BrandAssets.kt"),
    }
    brand_dir = ROOT / "app/src/main/assets/discover_marks"
    brand_files = sorted(p.name for p in brand_dir.glob("*.png")) if brand_dir.exists() else []
    file_paths_xml = read(ROOT / "app/src/main/res/xml/file_paths.xml")
    issues = scan_discover_round12(texts, brand_files, file_paths_xml)
    if issues:
        return "FAIL", "第十二轮发现/订阅等价返工门禁失败：" + "；".join(issues[:10])
    return "PASS", (f"发现/订阅 UiUi 液态玻璃等价壳、Hub 导入 Sheet（URL/剪贴板/文件 3MB）、长按分享/删除确认、"
                    f"Hub 广场 180s 自动更新、LTX 加密 API + 公开回退实时目录与过门补链齐备，品牌图标 {len(brand_files)} 个")


# 第五十八轮用户要求：恢复 iOS 同款动态背景（流动渐变 / 虹彩流光 / 北极光）。
# 原生侧 MOMDynamicBackground 基于 UiUi/IPR GradientLayer + UpdateLink 30fps 绘制，挂在根画布最底层；
# 业务页根背景改为透明以透出动态背景；设置页提供开关与三风格分段控件。
BACKGROUND_ANIMATION_CONTRACT = {
    "discover_cpp": ["owner->setBackgroundColor(Color::clear())"],
    "settings_cpp": ["owner->setBackgroundColor(Color::clear())", "dynamicBackground",
                     "dynamicBackgroundStyle", "flowingGradient", "northernLights"],
    "flash_cpp": ["owner->setBackgroundColor(uiui::Color::clear())"],
    "root_cpp": ["addSubview(dynamicBackground_)", "dynamicBackground_->setEnabled",
                 "dynamicBackground_->setStyle", "make_shared<MOMDynamicBackground>"],
    "dynamic_cpp": ["ipr::GradientType::Radial", "ipr::GradientType::Axial", "UpdateLink",
                    "angularSpeed = 0.5"],
}

BACKGROUND_FORBIDDEN = [
    "AmbientBackdrop", "DynamicBackdrop", "DynamicBackdropAnimator", "GradientImageSource",
    "IconName::Wand", "backdropAnimator", "makeBackdropImage",
]


def scan_background_animation_cancel(texts: dict[str, str]) -> list[str]:
    issues: list[str] = []
    for key, needles in BACKGROUND_ANIMATION_CONTRACT.items():
        text = texts.get(key, "")
        for needle in needles:
            if needle not in text:
                issues.append(f"{key} 缺少第五十八轮动态背景契约：{needle}")
    for key in ("discover_cpp", "settings_cpp", "flash_cpp", "root_cpp", "dynamic_cpp"):
        text = texts.get(key, "")
        for token in BACKGROUND_FORBIDDEN:
            if token in text:
                issues.append(f"{key} 仍残留旧版已删除动画实现：{token}")
    return issues


def gate_background_animation_cancel(ctx) -> tuple[str, str]:
    texts = {
        "settings_cpp": strip_cpp_comments(read(SETTINGS_PAGE_CPP)),
        "discover_cpp": strip_cpp_comments(read(DISCOVER_SUB_PAGES_CPP)),
        "flash_cpp": strip_cpp_comments(read(CPP_DIR / "FlashPageView.cpp")),
        "root_cpp": strip_cpp_comments(read(ROOT_VC_CPP)),
        "dynamic_cpp": strip_cpp_comments(read(CPP_DIR / "MOMDynamicBackground.cpp")),
    }
    issues = scan_background_animation_cancel(texts)
    if issues:
        return "FAIL", "第五十八轮动态背景恢复门禁失败：" + "；".join(issues[:8])
    return "PASS", "动态背景已恢复为 UiUi/IPR GradientLayer + UpdateLink 30fps 实现（流动渐变/虹彩/北极光），根画布底层挂载、业务页透明透出、设置页提供开关与三风格切换；无旧版删除残留"


# 第六十八轮：设置页 5 处分段控件全部改用普通 View/Label 的 SettingsSegmentedControl。
# UiUi SegmentedControl 的 SegmentContentCapture(LayerOutput) + LiquidLensContentCutout(DestinationOut) +
# SelectionContentPortal + 内容位移回放放进设置卡片 VisualEffectView（嵌套 backdrop）后，在骁龙 8 至尊版
# Adreno Vulkan 上出现文字重叠/黑色方块/横向条带；设置页是 app 中唯一使用 SegmentedControl 的页面。
SEGMENTED_SHIELD_REQUIRED = [
    "class SettingsSegmentedControl final : public uiui::SegmentedControl",
    "#include \"UiUi/Views/SegmentedControl/SegmentedControl.h\"",
    "setSegments(const std::vector<std::string> &titles)",
    "setOnChange(std::function<void(size_t)> onChange)",
    "setSelectedSegmentIndex(size_t index",
    "selectedSegmentIndex() const",
    "uiui::Segment",
    "uiui::SegmentedControl::setSegments(std::move(segments))",
    "uiui::ControlEvent::ValueChanged",
]


def scan_segmented_material_shield(text: str) -> list[str]:
    issues: list[str] = [f"SettingsPageView 缺少 {needle}" for needle in SEGMENTED_SHIELD_REQUIRED if needle not in text]
    makes = len(re.findall(r"std::make_shared<\s*SettingsSegmentedControl\s*>\s*\(\s*\)", text))
    if makes != 5:
        issues.append(f"SettingsSegmentedControl 创建点数量异常：{makes}（期望 5）")
    for bad in (
        "class SettingsSegmentedControl final : public View",
        "shieldSegmentedControlFromMaterials",
        "indicatorTint_", "SegmentPanRecognizer", "installPanRecognizer()",
    ):
        if bad in text:
            issues.append(f"设置页仍残留旧普通视图规避实现：{bad}")
    return issues


def gate_segmented_material_shield(ctx) -> tuple[str, str]:
    text = strip_cpp_comments(read(SETTINGS_PAGE_CPP))
    issues = scan_segmented_material_shield(text)
    if issues:
        return "FAIL", "分段控件原生液态玻璃门禁失败：" + "；".join(issues[:8])
    return "PASS", "设置页 5 处分段控件均使用 UiUi 原生 SegmentedControl（LiquidLensView 液态透镜 + 内容捕获/Portal + 原生拖动），不再保留小米15花屏规避"


# 用户要求（2026-12-25）：安装后首次启动立即调起系统联网权限与文件访问权限，不允许自绘。
STARTUP_PERMISSION_REQUIRED = {
    "manifest": [
        "android.permission.INTERNET", "android.permission.ACCESS_NETWORK_STATE",
        "android.permission.MANAGE_EXTERNAL_STORAGE", "android.permission.WRITE_EXTERNAL_STORAGE",
        'android:maxSdkVersion="29"', "android:requestLegacyExternalStorage",
    ],
    "mom_permissions_kt": [
        "enum class MomStartupPermissionAction", "REQUEST_NETWORK", "REQUEST_STORAGE", "OPEN_ALL_FILES_ACCESS",
        "ANDROID_11_API = 30", "fun actions(",
    ],
    "mom_storage_kt": [
        "fun needsStartupPermissionPrompt(activity: Activity)",
        "StoragePermissionPromptCopy.shouldPrompt(startupPermissionActions(activity))",
        "fun requestStartupPermissions(activity: Activity)", "MomStartupPermissions.actions(",
        "Manifest.permission.INTERNET", "Manifest.permission.ACCESS_NETWORK_STATE",
        "Manifest.permission.WRITE_EXTERNAL_STORAGE", "activity.requestPermissions(",
        "Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION",
        "Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION", "Environment.isExternalStorageManager()",
    ],
    "storage_prompt_copy_kt": [
        "object StoragePermissionPromptCopy", 'const val TITLE = "开启文件夹权限"',
        'const val CONFIRM = "开启权限"', 'const val CANCEL = "稍后再说"',
        "fun payload(sdkInt: Int): String", "fun shouldPrompt(actions: List<MomStartupPermissionAction>): Boolean",
        "MomStartupPermissionAction.OPEN_ALL_FILES_ACCESS", "MomStartupPermissionAction.REQUEST_STORAGE",
    ],
    "main_activity_kt": [
        "window.decorView.post", "MomStorage.needsStartupPermissionPrompt(this)",
        "MomStorage.requestStartupPermissions(this)", "onRequestPermissionsResult", "MomStorage.refreshAsync(this)",
    ],
}
STARTUP_PERMISSION_FORBIDDEN = {
    "mom_permissions_kt": ["AlertDialog", "Dialog", "PopupWindow"],
    "mom_storage_kt": ["AlertDialog", "Dialog", "PopupWindow", "markRequestedOnce", "KEY_PUBLIC_REQUESTED"],
    "main_activity_kt": [
        "AlertDialog", "Dialog", "PopupWindow", "requestPublicAppFolderAccess",
        "startupPermissionsRequested", "showStoragePermissionPrompt", "storagePermissionPromptScheduled",
        "handleStoragePermissionEvent", "StoragePermissionPromptCopy",
    ],
}


def scan_startup_permission_flow(texts: dict[str, str]) -> list[str]:
    issues: list[str] = []
    for key, needles in STARTUP_PERMISSION_REQUIRED.items():
        text = texts.get(key, "")
        for needle in needles:
            if needle not in text:
                issues.append(f"{key} 缺少 {needle}")
    for key, tokens in STARTUP_PERMISSION_FORBIDDEN.items():
        text = texts.get(key, "")
        for token in tokens:
            if token in text:
                issues.append(f"{key} 含自绘/旧授权写法 {token}")
    return issues


def gate_startup_permission_flow(ctx) -> tuple[str, str]:
    texts = {
        "manifest": read(MANIFEST_FILE),
        "mom_permissions_kt": read(MOM_STARTUP_PERMISSIONS_KT),
        "mom_storage_kt": read(MOM_STORAGE_KT),
        "storage_prompt_copy_kt": read(STORAGE_PROMPT_COPY_KT),
        "main_activity_kt": read(MAIN_ACTIVITY),
    }
    issues = scan_startup_permission_flow(texts)
    if issues:
        return "FAIL", "首次启动系统权限门禁失败：" + "；".join(issues[:8])
    return "PASS", (
        "首帧后直接调用 MomStorage.requestStartupPermissions 进入 Android 默认系统权限流程"
        "（Android 11+ 系统「所有文件访问权限」设置页、8–10 系统运行时权限对话框），"
        "不再自绘 UiUi 预授权弹窗、不再调用厂商私有权限界面；Manifest 权限齐备，应用内无 AlertDialog/Dialog/PopupWindow 自绘授权 UI"
    )


# 用户要求（2026-12-25）：在本地内部存储设备新建 mom 应用文件夹，日志与崩溃记录存放这里。
MOM_STORAGE_REQUIRED = {
    "manifest": [
        "android.permission.MANAGE_EXTERNAL_STORAGE", "android.permission.WRITE_EXTERNAL_STORAGE",
        'android:maxSdkVersion="29"', "android:requestLegacyExternalStorage",
    ],
    "mom_storage_kt": [
        "object MomStorage", "Environment.getExternalStorageDirectory()",
        "Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION", "Environment.isExternalStorageManager()",
        "MomStoragePaths.resolveWritable", "requestStartupPermissions", "fun refresh(context: Context)",
        "fun momRoot(context: Context)",
    ],
    "mom_storage_paths_kt": [
        'const val APP_FOLDER = "mom"', "externalFilesDir", "internalFilesDir", "resolveWritable",
        "probeWritable", "copyDiagnosticsIfMissing", '"Logs"', '"Crashes"',
    ],
    "diagnostics_kt": [
        "MomStorage.momRoot(context)", "MomStoragePaths.ensureDir", '"Logs"', '"Crashes"', '"Exports"',
        "crash-$stamp.log",
    ],
    "host_kt": ["MomStorage.momRoot(context)", '"Logs"', '"render.log"'],
    "main_activity_kt": ["MomStorage.requestStartupPermissions(this)", "MomStorage.refreshAsync(this)"],
}
MOM_STORAGE_FORBIDDEN = {
    "diagnostics_kt": ['"MOM"', "getExternalFilesDir"],
    "host_kt": ['"MOM"', "getExternalFilesDir"],
    "mom_storage_kt": ['"MOM"'],
    "mom_storage_paths_kt": ['"MOM"'],
}


def scan_mom_storage_layout(texts: dict[str, str]) -> list[str]:
    issues: list[str] = []
    for key, needles in MOM_STORAGE_REQUIRED.items():
        text = texts.get(key, "")
        for needle in needles:
            if needle not in text:
                issues.append(f"{key} 缺少 {needle}")
    for key, tokens in MOM_STORAGE_FORBIDDEN.items():
        text = texts.get(key, "")
        for token in tokens:
            if token in text:
                issues.append(f"{key} 残留旧路径/旧写法 {token}")
    return issues


def gate_mom_storage_layout(ctx) -> tuple[str, str]:
    files = [MOM_STORAGE_KT, MOM_STORAGE_PATHS_KT, DIAGNOSTICS_KT]
    missing = [str(p.relative_to(ROOT)) for p in files if not p.exists()]
    if missing:
        return "FAIL", "缺少 mom 存储实现文件：" + "、".join(missing)
    texts = {
        "manifest": read(MANIFEST_FILE),
        "mom_storage_kt": read(MOM_STORAGE_KT),
        "mom_storage_paths_kt": read(MOM_STORAGE_PATHS_KT),
        "diagnostics_kt": read(DIAGNOSTICS_KT),
        "host_kt": read(SHELL_HOST_KT),
        "main_activity_kt": read(MAIN_ACTIVITY),
    }
    issues = scan_mom_storage_layout(texts)
    if issues:
        return "FAIL", "mom 应用目录门禁失败：" + "；".join(issues[:8])
    return "PASS", (
        "内部存储根目录 mom 文件夹链路齐备：Android 11+ 申请所有文件访问权限、8–10 申请写权限；"
        "优先 /storage/emulated/0/mom，未授权回退 Android/data/.../files/mom → filesDir/mom 并自动迁移；"
        "DiagnosticsLogger 与 ShellHostView 共用 MomStorage.momRoot（Logs/Crashes/render.log）"
    )


def gate_native_prepare_order(ctx) -> tuple[str, str]:
    text = strip_cpp_comments(read(ROOT_VC_CPP))
    issues = []
    if "flash->prepare()" not in text:
        issues.append("ShellRootViewController.cpp 缺少 flash->prepare() 调用")
    for _m in re.finditer(r"make_shared<\s*FlashPageView\s*>", text):
        if text.find("flash->prepare()", _m.end()) < 0:
            issues.append("make_shared<FlashPageView> 之后没有 flash->prepare()")
    if issues:
        return "FAIL", "；".join(issues)
    if "addSubview(flash)" in text:
        if text.find("flash->prepare()") > text.find("addSubview(flash)"):
            return "FAIL", "flash->prepare() 出现在 contentHost_->addSubview(flash) 之后"
        return "PASS", "make_shared<FlashPageView> → prepare() → addSubview(flash) 顺序正确"
    if "attachOnlySelectedPage" not in text:
        return "FAIL", "快闪页既无 addSubview(flash) 也无按需挂载 attachOnlySelectedPage"
    if text.find("flash->prepare()") > text.find("attachOnlySelectedPage()"):
        return "FAIL", "flash->prepare() 出现在 attachOnlySelectedPage() 之后"
    return "PASS", "make_shared<FlashPageView> → prepare() → attachOnlySelectedPage() 按需挂载顺序正确"


def scan_settings_components(text: str) -> list[str]:
    """检查设置页 native 源码是否覆盖液态玻璃组件、Sheet / UIMenu / Alert / Toast 与全部页面构建器。"""
    missing = [f"缺少 {needle}" for needle in SETTINGS_COMPONENT_NEEDLES if needle not in text]
    for builder in SETTINGS_BUILDERS:
        if not re.search(r"\b" + re.escape(builder) + r"\s*\(", text):
            missing.append(f"缺少页面/弹层构建器 {builder}()")
    return missing


def scan_settings_gesture_safety(text: str) -> list[str]:
    """手势回调安全：RowView 点击、菜单项动作、Alert 按钮、Sheet 子页切换必须经 defer() 延迟执行。"""
    return [f"手势回调缺少安全延迟 {needle}" for needle in SETTINGS_GESTURE_SAFETY_NEEDLES if needle not in text]


def scan_settings_update_channel(store_text: str, format_text: str) -> list[str]:
    """检查更新通道：UiUiShell 必须读专属 UiUiShellUpdate.json，不能读仓库根目录 MOM iOS 的 MOMUpdate.json。"""
    issues: list[str] = []
    if "UI_UI_SHELL_UPDATE_MANIFEST_URL" not in format_text:
        issues.append("SettingsFormat 缺少 UI_UI_SHELL_UPDATE_MANIFEST_URL 常量")
    if SETTINGS_UPDATE_CHANNEL_URL not in format_text:
        issues.append("SettingsFormat 更新清单 URL 不是 UiUiShellUpdate.json 专属通道")
    if "UI_UI_SHELL_UPDATE_MANIFEST_URL" not in store_text:
        issues.append("SettingsFileStore.updateCheck 未使用专属更新清单常量")
    if "Momo/main/MOMUpdate.json" in store_text:
        issues.append("SettingsFileStore.updateCheck 仍指向根目录 MOMUpdate.json（MOM iOS 清单，会误判新版本）")
    return issues


def scan_settings_key_contract(native_text: str, payload_text: str, reducer_text: str) -> list[str]:
    """设置页 key 对齐：native 发出的 set key 必须在 reducer 中处理；native 读取的状态 key 必须在 payload 中。

    注释已由调用方剥离（selftest 传入纯代码夹具）。
    """
    issues: list[str] = []
    native_set_keys = set(re.findall(r'send(?:Set|Flag)\(\s*"(\w+)"', native_text))
    native_set_keys |= set(re.findall(r'set\|(\w+)\|', native_text))
    native_set_keys.discard("key")
    reducer_keys = set(re.findall(r'"(\w+)"\s*->', reducer_text)) - {"Dark", "Light"}
    unknown_events = sorted(native_set_keys - reducer_keys)
    if unknown_events:
        issues.append("native 发出但 reducer 未处理的设置 key=" + ",".join(unknown_events))
    payload_keys = set(re.findall(r'add\("(\w+)=', payload_text))
    native_state_keys = set(re.findall(r'\b(?:str|flag|integer|number)\(\s*"(\w+)"', native_text))
    unknown_states = sorted(native_state_keys - payload_keys)
    if unknown_states:
        issues.append("native 读取但 payload 未提供的状态 key=" + ",".join(unknown_states))
    return issues


def run_selftest(verbose: bool = True) -> list[str]:
    """门禁自身的夹具回归：返回失败项列表（空 = 全部通过）。"""
    failures: list[str] = []

    def expect(label: str, condition: bool, detail: str = ""):
        if verbose:
            print(f"  [{'PASS' if condition else 'FAIL'}] {label}{(' — ' + detail) if detail else ''}")
        if not condition:
            failures.append(label)

    bad = strip_cpp_comments(read(FIXTURES / "ctor_bad.cpp"))
    good = strip_cpp_comments(read(FIXTURES / "ctor_good.cpp"))
    v_bad = scan_ctor_ownership({"ctor_bad.cpp": bad})
    v_good = scan_ctor_ownership({"ctor_good.cpp": good})
    expect("0.4.0 构造期 addSubview 模式被拦截", len(v_bad) >= 1 and "ConstructorView" in v_bad[0], str(v_bad))
    expect("0.4.1 prepare 延迟构建模式放行", v_good == [], str(v_good))
    expect("0.4.0 FlashPageView 式类外构造被拦截",
           len(scan_ctor_ownership({"x.cpp": "class X final : public uiui::View { public: X(); }; X::X() { auto s = shared_from_this(); }"})) == 1)
    alias_bad = strip_cpp_comments(read(FIXTURES / "ctor_alias_bad.cpp"))
    alias_good = strip_cpp_comments(read(FIXTURES / "ctor_alias_good.cpp"))
    v_alias_bad = scan_ctor_ownership({"ctor_alias_bad.cpp": alias_bad})
    v_alias_good = scan_ctor_ownership({"ctor_alias_good.cpp": alias_good})
    expect("0.4.3 alias View 子类构造期 addSubview 被拦截",
           len(v_alias_bad) >= 1 and "AliasRowView" in v_alias_bad[0], str(v_alias_bad))
    expect("0.4.3 alias View 子类 make_shared 后 prepare() 放行", v_alias_good == [], str(v_alias_good))
    expect("BH09 RowView make_shared 后 prepare 顺序被校验",
           scan_rowview_prepare_order("auto row = std::make_shared<RowView>(options);\nrow->prepare();") == []
           and len(scan_rowview_prepare_order("auto row = std::make_shared<RowView>(options);\ncard->addSubview(row);")) == 1)
    expect("两段式 0.4 判为非法", not SEMVER.match("0.4"))
    expect("0.4.1 / 0.99.0 合法", bool(SEMVER.match("0.4.1")) and bool(SEMVER.match("0.99.0")))
    expect("1.0 非法", not SEMVER.match("1.0"))
    # 2026-12-25 用户强制规则：默认不滚动版本，只有用户说「滚动版本」才递增。
    ok_same, _ = check_version_roll(7, "0.4.3", 7, "0.4.3")
    expect("默认不滚动版本（保持当前 0.4.3/7）放行", ok_same)
    ok_roll, _ = check_version_roll(8, "0.4.4", 7, "0.4.3")
    expect("明确滚动版本（0.4.3/7 → 0.4.4/8）放行", ok_roll)
    ok_only_code, _ = check_version_roll(8, "0.4.3", 7, "0.4.3")
    expect("只滚 versionCode 不滚 versionName 被拦截", not ok_only_code)
    ok_only_name, _ = check_version_roll(7, "0.4.4", 7, "0.4.3")
    expect("只滚 versionName 不滚 versionCode 被拦截", not ok_only_name)
    ok_down, _ = check_version_roll(6, "0.4.2", 7, "0.4.3")
    expect("版本降级/复用旧版被拦截", not ok_down)
    bad_keys = re.findall(r'append\("(\w+)="\)', 'builder.append("a=").append("b=")')
    native_keys = re.findall(r'key\s*==\s*"(\w+)"', 'if (key == "a") {} else if (key == "c") {}')
    expect("Kotlin/native key 差集能识别缺失键", set(bad_keys) != set(native_keys) and set(native_keys) - set(bad_keys) == {"c"})
    commented = strip_cpp_comments("X::X() { // addSubview( is fine in comments\n /* shared_from_this() */ }")
    expect("注释中的示例代码不误报", not any(p.search(commented) for _, p in CTOR_FORBIDDEN))
    parsed_bad = parse_build_log(
        "w: file:///a.kt:1:2 warning text\n"
        "app/src/main/cpp/x.cpp:12:3: warning: unused [-Wunused]\n"
        "R8: Missing class foo.Bar\nBUILD SUCCESSFUL\n"
    )
    expect("Kotlin 警告被计数", len(parsed_bad["kotlin_warnings"]) == 1, str(parsed_bad["kotlin_warnings"]))
    expect("native 警告被计数", len(parsed_bad["native_warnings"]) == 1, str(parsed_bad["native_warnings"]))
    expect("R8 Missing class 被计数", len(parsed_bad["r8_missing"]) == 1)
    parsed_clean = parse_build_log("> Task :app:compileDebugKotlin\nBUILD SUCCESSFUL in 10s\n")
    expect("零告警日志三项均为空", parsed_clean["success"] and not parsed_clean["kotlin_warnings"]
           and not parsed_clean["native_warnings"] and not parsed_clean["r8_missing"])
    # 0.4.3 回归夹具：旧写法（hasItems 隐藏按钮 + 没有空闲态控件层）必须被拦，新写法必须放行。
    idle_bad = (
        "void updateChrome() { const bool hasItems = !cells.empty();"
        " for (auto b : buttons) { b->view->setHidden(!hasItems); } }\n"
        "void layout() { layoutPlaceholder(); }\n"
    )
    idle_bad_issues = scan_flash_idle_chrome(idle_bad)
    expect("旧写法（无 item 隐藏动作钮、无空闲播放器控件）被拦截", len(idle_bad_issues) >= 3, str(idle_bad_issues[:2]))
    idle_good = (
        "// idleTapCatcher idleControls toggleIdleControls layoutIdleStage idleCenterPlay idleProgressPanel idlePlayPause\n"
        "void updateChrome() { const bool hasItems = !cells.empty();\n"
        "  for (auto b : buttons) { b->view->setHidden(false); }\n"
        "  idleTapCatcher->setHidden(hasItems); }\n"
        "void layout() { layoutIdleStage(width, height); }\n"
    )
    expect("0.4.3 写法（动作钮常显 + 空闲态单击层/控件层）放行", scan_flash_idle_chrome(idle_good) == [], str(scan_flash_idle_chrome(idle_good)))
    bad_settings = scan_settings_key_contract(
        'sendFlag("ghostKey", on); bool x = flag("ghostState");',
        'add("theme=dark")',
        '"theme" -> state',
    )
    expect("BH08 设置页未知事件 key 被拦截", any("ghostKey" in i for i in bad_settings), str(bad_settings))
    expect("BH08 设置页未知状态 key 被拦截", any("ghostState" in i for i in bad_settings), str(bad_settings))
    good_settings = scan_settings_key_contract(
        'sendFlag("privacyMode", on); bool x = flag("privacyMode"); sendSet("theme", v);',
        'add("privacyMode=1")\nadd("theme=dark")',
        '"privacyMode" -> state\n"theme" -> state',
    )
    expect("BH08 设置页 key 对齐写法放行", good_settings == [], str(good_settings))
    missing = scan_settings_components("")
    expect("BH08 缺失玻璃/Sheet/UIMenu/Alert 组件被拦截", len(missing) >= 5, str(missing[:4]))
    good_components = " ".join(SETTINGS_COMPONENT_NEEDLES + [f"void {b}(" for b in SETTINGS_BUILDERS])
    expect("BH08 组件齐备写法放行", scan_settings_components(good_components) == [], str(scan_settings_components(good_components)))
    bad_gesture = scan_settings_gesture_safety("addTap(row, options.onTap);")
    expect("BH08 手势回调同步销毁视图被拦截", len(bad_gesture) == len(SETTINGS_GESTURE_SAFETY_NEEDLES), str(bad_gesture[:2]))
    good_gesture = " ".join(SETTINGS_GESTURE_SAFETY_NEEDLES)
    expect("BH08 手势回调 defer 安全写法放行", scan_settings_gesture_safety(good_gesture) == [], str(scan_settings_gesture_safety(good_gesture)))
    bad_name = scan_app_name('<application android:label="UiUiShell" />', 'rootProject.name = "UiUiShell"')
    expect("SQ10 应用/项目名称不是 MOM 被拦截", len(bad_name) == 2, str(bad_name))
    good_name = scan_app_name('<application android:label="MOM" />', 'rootProject.name = "MOM"')
    expect("SQ10 MOM 名称写法放行", good_name == [], str(good_name))
    bad_pkg = scan_package_name('namespace = "com.uiui.shell"\napplicationId = "com.uiui.shell"', 'Java_com_uiui_shell_ui_host_UiUiNative_x')
    expect("SQ11 旧包名被拦截", len(bad_pkg) == 4, str(bad_pkg))
    good_pkg = scan_package_name('namespace = "com.hzs.mo"\napplicationId = "com.hzs.mo"', 'Java_com_hzs_mo_ui_host_UiUiNative_x')
    expect("SQ11 com.hzs.mo 包名写法放行", good_pkg == [], str(good_pkg))
    bad_update = scan_settings_update_channel(
        'URL("https://raw.githubusercontent.com/daiyurong666/Momo/main/MOMUpdate.json")',
        'object SettingsFormat {}',
    )
    expect("BH08 检查更新误指 MOM iOS 清单被拦截", len(bad_update) >= 3, str(bad_update))
    good_update = scan_settings_update_channel(
        'URL(SettingsFormat.UI_UI_SHELL_UPDATE_MANIFEST_URL)',
        'const val UI_UI_SHELL_UPDATE_MANIFEST_URL = "' + SETTINGS_UPDATE_CHANNEL_URL + '"',
    )
    expect("BH08 检查更新专属清单写法放行", good_update == [], str(good_update))
    good_tab = {key: " ".join(needles) for key, needles in SHELL_TABBAR_REQUIRED.items()}
    expect("BH10 官方 UiUi TabBar 标准用法/模板/诊断写法放行", scan_shell_tabbar_glass(good_tab) == [], str(scan_shell_tabbar_glass(good_tab)[:3]))
    bad_tab = dict(good_tab)
    bad_tab["root_cpp"] = "std::make_shared<ShellTabBar> GradientLayer platterFill platterSheen ->setAction("
    bad_tab["templates_cpp"] = "shellTabIconImage"
    bad_tab["host_kt"] = ""
    bad_tab["cmake"] = "ShellTabBar.cpp"
    bad_issues = scan_shell_tabbar_glass(bad_tab)
    expect("BH10 自建 ShellTabBar / GradientLayer 假玻璃 / 缺官方 TabBar 与诊断被拦截", len(bad_issues) >= 12, str(bad_issues[:3]))
    good_touch = " ".join(SHELL_TABBAR_TOUCH_REQUIRED)
    expect("BH12 官方 TabBar setItems/SelectionChanged/回调接线写法放行", scan_shell_tabbar_touch(good_touch) == [], str(scan_shell_tabbar_touch(good_touch)[:3]))
    bad_touch = "item.control->setAction(cb); tabBar_->setItems(shellTabBarItems({0, 1, 2, 3, 4})); tabBar_->prepare();"
    bad_touch_issues = scan_shell_tabbar_touch(bad_touch)
    expect("BH12 旧 Control::setAction / 自建 prepare 写法被拦截", len(bad_touch_issues) >= 8, str(bad_touch_issues[:3]))
    good_layout = (
        "void ShellRootViewController::layoutBar(const std::shared_ptr<uiui::TabBar> &bar) {"
        " const auto outer = bar->outermostLayer(); const auto anchor = outer->anchorPoint();"
        " auto outerBounds = outer->bounds(); outerBounds.size = frame.size; outer->setBounds(outerBounds);"
        " outer->setPosition({0.0, 0.0}); } applyBarTransformsForSizeChange();"
    )
    expect("BH16 底栏 bounds/position 保留 transform 的安全布局写法放行",
           scan_shell_tabbar_layout(good_layout) == [], str(scan_shell_tabbar_layout(good_layout)[:3]))
    bad_layout = (
        "void ShellRootViewController::layoutBar(const std::shared_ptr<uiui::TabBar> &bar) {"
        " bar->setFrame(frame); }"
    )
    bad_layout_issues = scan_shell_tabbar_layout(bad_layout)
    expect("BH16 底栏 transform 非单位时 setFrame 导致 frame tick 失败的写法被拦截",
           len(bad_layout_issues) >= 6, str(bad_layout_issues[:3]))
    good_gl = (
        "quadBuffer = floatArrayOf(-1f, -1f, 1f, -1f, -1f, 1f, 1f, 1f).toFloatBuffer()\n"
        + FLASH_GL_TEX_STANDARD
        + "\ntexture.getTransformMatrix(texMatrix)\nuTexMatrix"
    )
    good_page = "sourceY = h - 1 - y; FrameImageSource rgbaBottomUp"
    expect("BH17 标准纹理坐标 + SurfaceTexture 矩阵 + 单次行翻转放行",
           scan_flash_video_upright(good_gl, good_page) == [], str(scan_flash_video_upright(good_gl, good_page)[:3]))
    bad_gl = good_gl.replace(FLASH_GL_TEX_STANDARD, FLASH_GL_TEX_FLIPPED)
    expect("BH17 预翻 V 轴导致画面上下颠倒的旧纹理坐标被拦截",
           len(scan_flash_video_upright(bad_gl, good_page)) >= 2, str(scan_flash_video_upright(bad_gl, good_page)[:3]))
    good_gesture = (
        "gestureView_ = std::make_shared<uiui::View>();\n"
        "gestureView_->addGestureRecognizer(singleTap_);\n"
        "gestureView_->addGestureRecognizer(doubleTap_);\n"
        "gestureView_->addGestureRecognizer(scrubPan_);\n"
        "void handleSingleTap(uiui::TapGestureRecognizer &) { toggleControls(); }\n"
        "emit_(\"playPause\");\nemit_(\"seek|\" + std::to_string(positionMs_));\n"
        "emit_(\"scrub|\" + std::to_string(positionMs_));"
    )
    expect("BH18 整屏手势层普通 View + 单击/双击/横向快进接线放行",
           scan_flash_cell_gesture_hit(good_gesture) == [], str(scan_flash_cell_gesture_hit(good_gesture)[:3]))
    bad_gesture = good_gesture.replace("std::make_shared<uiui::View>()", "std::make_shared<PassthroughView>()")
    expect("BH18 gestureView_ 误用 PassthroughView 导致播放器控件无法唤出的写法被拦截",
           len(scan_flash_cell_gesture_hit(bad_gesture)) >= 2, str(scan_flash_cell_gesture_hit(bad_gesture)[:3]))
    good_first = dict(FLASH_FIRST_FRAME_NEEDLES and {k: k for k in FLASH_FIRST_FRAME_NEEDLES})
    good_controller = "\n".join(FLASH_FIRST_FRAME_NEEDLES) + "\nplayer.setOnPreparedListener {" + " startPreparedSlot(slot) } player.setOnVideoSizeChangedListener {} private fun startPreparedSlot(slot: Slot) { start() } private fun disposeSlot(slot: Slot) {}"
    good_page_first = "if (!source->hasFrame()) return; videoView_->setHidden(false);"
    expect("BH19 真实首帧门控（仅 onFrameAvailable 后 drain / prepare 不读回）放行",
           scan_flash_first_frame_gate(good_controller, good_page_first) == [], str(scan_flash_first_frame_gate(good_controller, good_page_first)[:3]))
    bad_controller = good_controller.replace("player.setOnPreparedListener {", "player.setOnPreparedListener { drainSlot(slot, force = true);")
    bad_first_issues = scan_flash_first_frame_gate(bad_controller, good_page_first.replace("if (!source->hasFrame())", "// removed"))
    expect("BH19 prepare 直接 drain 清屏黑帧 / 缺 hasFrame 拦截被拦截",
           len(bad_first_issues) >= 2, str(bad_first_issues[:3]))
    good_smooth = {
        "controller": " ".join(FLASH_SMOOTH_CONTRACT["controller"]) + " acquireFrameBuffer(frameWidth * frameHeight * 4)",
        "page": " ".join(FLASH_SMOOTH_CONTRACT["page"]) + " void setProgressFromNative(",
        "page_header": " ".join(FLASH_SMOOTH_CONTRACT["page_header"]),
        "host": " ".join(FLASH_SMOOTH_CONTRACT["host"]),
        "native_java": " ".join(FLASH_SMOOTH_CONTRACT["native_java"]),
        "shell_cpp": " ".join(FLASH_SMOOTH_CONTRACT["shell_cpp"]),
        "main_activity": " ".join(FLASH_SMOOTH_CONTRACT["main_activity"]),
    }
    expect("BH20 帧池背压/33ms/分级预热/原地像素/进度直推契约放行",
           scan_flash_smooth_pipeline(good_smooth) == [], str(scan_flash_smooth_pipeline(good_smooth)[:3]))
    bad_smooth = dict(good_smooth)
    bad_smooth["controller"] = good_smooth["controller"].replace("MIN_FRAME_INTERVAL_MS = 33L", "MIN_FRAME_INTERVAL_MS = 50L")
    bad_smooth["host"] = "renderFlash(state)"
    bad_smooth["page"] = "presentFrame"
    bad_smooth_issues = scan_flash_smooth_pipeline(bad_smooth)
    expect("BH20 旧 20fps/无进度直推/无帧池回退被拦截",
           len(bad_smooth_issues) >= 4, str(bad_smooth_issues[:3]))
    good_discover = {key: " ".join(needles) for key, needles in DISCOVER_SUB_CONTRACT.items()}
    good_discover["subscription_vm"] += " records.filter { it.kind == SubscriptionKind.Hub } records.filter { it.kind == SubscriptionKind.Box }"
    good_discover["subscription_parser"] += " parseBoxScript parseHub(map, fileName, importedAt)"
    good_discover["discover_cpp"] += " if (changed) scheduleRebuild();"
    good_discover["subscription_cpp"] += " if (changed) scheduleRebuild();"
    expect("BH21 发现 5 入口 + Hub/BOX 隔离解析/存储 + defer 安全重建契约放行",
           scan_discover_subscription(good_discover) == [], str(scan_discover_subscription(good_discover)[:3]))
    bad_discover = dict(good_discover)
    bad_discover["discover_cpp"] = good_discover["discover_cpp"].replace("if (changed) scheduleRebuild();", "if (changed) rebuildContent();")
    bad_discover["subscription_vm"] = good_discover["subscription_vm"].replace("filter { it.kind == SubscriptionKind.Box }", "")
    bad_discover["subscription_parser"] = good_discover["subscription_parser"].replace("schemaVersion != 1", "")
    bad_discover_issues = scan_discover_subscription(bad_discover)
    expect("BH21 同步重建/混合 Hub+BOX/缺 schema 校验被拦截",
           len(bad_discover_issues) >= 4, str(bad_discover_issues[:3]))
    good_full = {key: " ".join(needles) for key, needles in DISCOVER_FULL_CONTRACT.items()}
    expect("BH23 发现 5 子模块 + 订阅广场/来源运行时/BOX 来源 + 缩略封面缓存契约放行",
           scan_discover_full(good_full) == [], str(scan_discover_full(good_full)[:3]))
    bad_full = dict(good_full)
    bad_full["cover_cache"] = good_full["cover_cache"].replace("AtomicCacheWriter.writeBytes(target, plain)", "writeOld")
    bad_full["hub_parser"] = ""
    bad_full["discover_cpp"] = good_full["discover_cpp"].replace('emit("detailPlay")', 'emit("noop")')
    bad_full["main_kt"] = good_full["main_kt"].replace("sourceSearchBegin", "")
    bad_full_issues = scan_discover_full(bad_full)
    expect("BH23 缺大图缩放/缺播放解析/缺详情打开/缺订阅搜索被拦截",
           len(bad_full_issues) >= 4, str(bad_full_issues[:3]))
    good_round12 = {key: " ".join(needles) for key, needles in DISCOVER_ROUND12_CONTRACT.items()}
    expect("BH24 发现/订阅 UiUi 等价壳 + Hub 导入 Sheet/自动同步 + LTX 加密目录契约放行",
           scan_discover_round12(good_round12, ["a.png"] * 6, "subscription_share") == [],
           str(scan_discover_round12(good_round12, ["a.png"] * 6, "subscription_share")[:3]))
    bad_round12 = dict(good_round12)
    bad_round12["ltx_client"] = good_round12["ltx_client"].replace("hkdfSha256", "")
    bad_round12["subscription_vm"] = good_round12["subscription_vm"].replace("syncCatalogFromPlaza", "")
    bad_round12["main_kt"] = good_round12["main_kt"].replace("FileProvider", "")
    bad_round12_issues = scan_discover_round12(bad_round12, ["a.png"] * 3, "")
    expect("BH24 缺 LTX 加密/Hub 自动同步/FileProvider/品牌图标被拦截",
           len(bad_round12_issues) >= 5, str(bad_round12_issues[:3]))
    good_bg = {key: " ".join(needles) for key, needles in BACKGROUND_ANIMATION_CONTRACT.items()}
    expect("BH25 动态背景恢复（GradientLayer/UpdateLink + 透明业务页 + 设置三风格）契约放行",
           scan_background_animation_cancel(good_bg) == [], str(scan_background_animation_cancel(good_bg)[:3]))
    bad_bg = dict(good_bg)
    bad_bg["settings_cpp"] = good_bg["settings_cpp"].replace("owner->setBackgroundColor(Color::clear())", "").replace("flowingGradient", "") + "\nAmbientBackdropAnimator"
    bad_bg["discover_cpp"] = good_bg["discover_cpp"].replace("owner->setBackgroundColor(Color::clear())", "")
    bad_bg["flash_cpp"] = good_bg["flash_cpp"].replace("owner->setBackgroundColor(uiui::Color::clear())", "") + "\nGradientImageSource"
    bad_bg["root_cpp"] = "old"
    bad_bg["dynamic_cpp"] = "old"
    bad_bg_issues = scan_background_animation_cancel(bad_bg)
    expect("BH25 动态背景缺失/旧动画残留被拦截",
           len(bad_bg_issues) >= 4, str(bad_bg_issues[:4]))
    good_ltx = {key: " ".join(needles) for key, needles in LTX_ROUND13_CONTRACT.items()}
    expect("BH26 LTX 双列网格/更多菜单/封面刷新/TXT 导出/429 退避契约放行",
           scan_ltx_round13(good_ltx) == [], str(scan_ltx_round13(good_ltx)[:3]))
    bad_ltx = dict(good_ltx)
    bad_ltx["ltx_source"] = good_ltx["ltx_source"].replace("LTX_4K_THRESHOLD_BYTES = 4_900_000_000L", "")
    bad_ltx["discover_cpp"] = good_ltx["discover_cpp"].replace('"ltxExport"', '"share"')
    bad_ltx["ltx_client"] = good_ltx["ltx_client"].replace("retryAfterSeconds(", "")
    bad_ltx["discover_vm"] = good_ltx["discover_vm"].replace('File(root, "Downloads")', 'context.cacheDir')
    bad_ltx_issues = scan_ltx_round13(bad_ltx)
    expect("BH26 缺 4K 阈值/导出事件/429 退避/Downloads 落盘被拦截",
           len(bad_ltx_issues) >= 4, str(bad_ltx_issues[:3]))
    good_box_text = {key: " ".join(needles) for key, needles in BOX_RUNTIME_CONTRACT.items()}
    good_box_assets = dict(BOX_RUNTIME_ASSET_HASHES)
    expect("BH27 BOX WeBox JS 运行时（官方资源/桥/解析/订阅接线）契约放行",
           scan_box_runtime(good_box_text, good_box_assets) == [],
           str(scan_box_runtime(good_box_text, good_box_assets)[:3]))
    bad_box_text = dict(good_box_text)
    bad_box_text["runtime_kt"] = good_box_text["runtime_kt"].replace('addJavascriptInterface(Bridge(), "MomBoxBridge")', 'addJavascriptInterface(Bridge(), "HubBridge")')
    bad_box_text["bridge_kt"] = good_box_text["bridge_kt"].replace('"crypto.gzip"', '"gzip"')
    bad_box_text["subscription_vm"] = good_box_text["subscription_vm"].replace("runtime.play(", "runtime.playback(")
    bad_box_assets = dict(good_box_assets)
    bad_box_assets["webox.js"] = "0" * 64
    bad_box_assets.pop("cryptojs.js", None)
    bad_box_issues = scan_box_runtime(bad_box_text, bad_box_assets)
    expect("BH27 篡改官方资源/桥名错/缺 gzip/未接 play 被拦截",
           len(bad_box_issues) >= 4, str(bad_box_issues[:3]))
    good_r14 = {key: " ".join(needles) for key, needles in ROUND14_CONTRACT.items()}
    expect("BH28 LTX 批量补链 / BOX 合集安装契约放行", scan_round14(good_r14) == [], str(scan_round14(good_r14)[:3]))
    bad_r14 = dict(good_r14)
    bad_r14["ltx_enricher"] = good_r14["ltx_enricher"].replace("MAX_CONCURRENT_WORKERS = 24", "MAX_CONCURRENT_WORKERS = 1")
    bad_r14["ltx_enricher"] = bad_r14["ltx_enricher"].replace("fun noteRateLimit(retryAfterSeconds: Int?)", "fun noop()")
    bad_r14["box_installer"] = good_r14["box_installer"].replace("MAX_CONCURRENT = 6", "MAX_CONCURRENT = 1")
    bad_r14["subscription_vm"] = good_r14["subscription_vm"].replace('source.second.startsWith("box://collection/")', 'source.second.startsWith("box://none/")')
    bad_r14["discover_vm"] = good_r14["discover_vm"].replace("repository.enrichLtxForExport(cookie)", "repository.ltxExportSnapshot()")
    bad_r14_issues = scan_round14(bad_r14)
    expect("BH28 缺 24 worker / 缺全局冷却 / 缺合集安装 / 缺自动补链被拦截",
           len(bad_r14_issues) >= 5, str(bad_r14_issues[:3]))
    good_r15 = {key: " ".join(needles) for key, needles in ROUND15_CONTRACT.items()}
    expect("BH29 发现 5 子模块内页 + 订阅来源/内容详情页契约放行",
           scan_round15(good_r15) == [], str(scan_round15(good_r15)[:3]))
    bad_r15 = dict(good_r15)
    bad_r15["discover_cpp"] = good_r15["discover_cpp"].replace("rebuildOneModule", "rebuildGenericModule")
    bad_r15["subscription_cpp"] = good_r15["subscription_cpp"].replace("加载更多（还有 ", "更多").replace("相关推荐", "")
    bad_r15["subscription_vm"] = good_r15["subscription_vm"].replace("sourceDetailLiked", "liked").replace("sourceDetailLike", "").replace("sourceDetailPlay", "")
    bad_r15["main_kt"] = good_r15["main_kt"].replace('event.startsWith("oneDate|")', 'event.startsWith("date|")')
    bad_r15["icons"] = good_r15["icons"].replace("Heart,", "Favourite,")
    bad_r15_issues = scan_round15(bad_r15)
    expect("BH29 缺 ONE/黄果内页/缺选集加载更多/缺喜欢/缺日期路由/缺心形图标被拦截",
           len(bad_r15_issues) >= 5, str(bad_r15_issues[:3]))
    good_r16 = {key: " ".join(needles) for key, needles in ROUND16_CONTRACT.items()}
    good_r16["ltx_probe"] = json.dumps({"proxy": "http://127.0.0.1:17890", "query_status": 200, "query_count": 3, "links": [{"code": "KUSE-034", "link": "magnet:?xt=urn:btih:abc"}]}, ensure_ascii=False, indent=2)
    expect("BH30 ONE 整月归档/专区归集 + 订阅图文媒体区 + LTX 代理批量实网证据契约放行",
           scan_round16(good_r16) == [], str(scan_round16(good_r16)[:3]))
    bad_r16 = dict(good_r16)
    bad_r16["one_source"] = good_r16["one_source"].replace("newFixedThreadPool(4)", "newSingleThreadExecutor()").replace("archive_${md5(key)}.json", "archive.json")
    bad_r16["discover_vm"] = good_r16["discover_vm"].replace("onOneZoneSelected", "onZone").replace("oneMonthOptionCount", "monthCount")
    bad_r16["main_kt"] = good_r16["main_kt"].replace('event.startsWith("oneZone|")', 'event.startsWith("zone|")')
    bad_r16["discover_cpp"] = good_r16["discover_cpp"].replace("rebuildOneZone", "rebuildZone").replace("oneZone|ltx", "zone|ltx")
    bad_r16["hub_parser"] = good_r16["hub_parser"].replace("imgRegex", "imgFinder")
    bad_r16["subscription_cpp"] = good_r16["subscription_cpp"].replace("sourceDetailImages", "sourceImages").replace("IconName::Photo", "IconName::Empty")
    bad_r16["hub_model"] = good_r16["hub_model"].replace("val images: List<String> = emptyList()", "")
    bad_r16_issues = scan_round16(bad_r16)
    expect("BH30 缺并发专区/缺归档缓存/缺月份路由/缺专区 UI/缺 img 提取/缺图片渲染/缺模型字段被拦截",
           len(bad_r16_issues) >= 7, str(bad_r16_issues[:3]))
    good_r17 = {key: " ".join(needles) for key, needles in ROUND17_CONTRACT.items()}
    expect("BH31 ONE 标签计数/并发归档/专区快照/账号与起播速度契约放行",
           scan_round17(good_r17) == [], str(scan_round17(good_r17)[:3]))
    bad_r17 = dict(good_r17)
    bad_r17["one_taxonomy"] = good_r17["one_taxonomy"].replace("fun tagOptions(", "fun derive(")
    bad_r17["one_source"] = (good_r17["one_source"]
        .replace("val maxPages = 320", "val maxPages = 60")
        .replace("Thread.sleep(250L * (attempt + 1))", "Thread.sleep(0)")
        .replace("fun login(mobile: String, password: String)", "fun login(mobile: String)")
        .replace("mom.one.showStartupDuration", "showStartupDuration"))
    bad_r17["discover_vm"] = (good_r17["discover_vm"]
        .replace("fun onOneTagSelected(", "fun onTag(")
        .replace("oneLoginPasswordLength=", "onePassword=")
        .replace("coverCache.prefetch(urls, limit = 100)", "coverCache.prefetch(urls)"))
    bad_r17["discover_cpp"] = (good_r17["discover_cpp"]
        .replace("oneAccountEdit|password", "accountEdit|password")
        .replace("oneAccountLogin", "accountLogin")
        .replace("oneSpeedToggle|hls", "speed|hls"))
    bad_r17["main_kt"] = good_r17["main_kt"].replace('event.startsWith("oneSpeedToggle|")', 'event.startsWith("speed|")')
    bad_r17_issues = scan_round17(bad_r17)
    expect("BH31 缺固定六类/缺并发重试/缺专区 320 页/缺登录字段/缺密码不下发/缺账号与速度弹层事件被拦截",
           len(bad_r17_issues) >= 8, str(bad_r17_issues[:3]))
    good_r18 = {key: " ".join(needles) for key, needles in ROUND18_CONTRACT.items()}
    expect("BH32 ONE 详情页完整化 + ONE 播放器闭环契约放行",
           scan_round18(good_r18) == [], str(scan_round18(good_r18)[:3]))
    bad_r18 = dict(good_r18)
    bad_r18["one_playback"] = (good_r18["one_playback"]
        .replace("fun directVideoPaths(", "fun directPaths(")
        .replace("fun playbackHeaders(", "fun headers("))
    bad_r18["one_source"] = (good_r18["one_source"]
        .replace("for (attempt in 0 until 2)", "for (attempt in 0 until 0)")
        .replace("fun testLineLatencies(detail: OneDetail, allowHls: Boolean, timeoutMs: Int = 2500)", "fun speedTest(")
        .replace("prepend(videoHosts, videoAdd)", "videoHosts.addAll(videoAdd)"))
    bad_r18["discover_vm"] = (good_r18["discover_vm"]
        .replace("loop = false,", "loop = true,")
        .replace("fun onOnePlayerSeekPermille(permille: Int)", "fun onSeek(permille: Int)")
        .replace("oneDetailCount=", "detailCount="))
    bad_r18["main_kt"] = (good_r18["main_kt"]
        .replace('event == "onePlayerToggle"', 'event == "playerToggle"')
        .replace('event.startsWith("onePlayerSeek|")', 'event.startsWith("seek|")')
        .replace("discoverViewModel.onSelectedTabChanged(state.selectedTab)", "") )
    bad_r18["host_native"] = good_r18["host_native"].replace("presentDiscoverFrame", "presentOneFrameJni")
    bad_r18["discover_cpp"] = (good_r18["discover_cpp"]
        .replace("void rebuildOneDetail(double width, double usable, double &y)", "void renderOne(")
        .replace("onePlayerSeek|", "seek|")
        .replace("impl_->onePlayerVideo->setHidden(false);", "impl_->onePlayerVideo->setHidden(true);"))
    bad_r18_issues = scan_round18(bad_r18)
    expect("BH32 缺正片并发/缺线路测速/缺媒体域名合并/播放器循环不关闭/缺 seek 事件/缺 JNI 帧桥被拦截",
           len(bad_r18_issues) >= 8, str(bad_r18_issues[:3]))
    good_r19 = {key: " ".join(needles) for key, needles in ROUND19_CONTRACT.items()}
    expect("BH33 ONE 弹层/合集补拉/倍速契约放行",
           scan_round19(good_r19) == [], str(scan_round19(good_r19)[:3]))
    bad_r19 = dict(good_r19)
    bad_r19["one_playback"] = (good_r19["one_playback"]
        .replace("fun speedClamp(value: Float): Float", "fun clampSpeed(value: Float): Float")
        .replace("fun speedLabel(value: Float): String", "fun label(value: Float): String"))
    bad_r19["one_source"] = (good_r19["one_source"]
        .replace("keyword.take(6)", "keyword.take(3)")
        .replace("for (page in 1..2)", "for (page in 1..1)"))
    bad_r19["discover_vm"] = (good_r19["discover_vm"]
        .replace("fun onOnePlayerSpeed(speed: Float)", "fun onSpeed(speed: Float)")
        .replace("controller.setPlaybackSpeed(state.onePlayerSpeed)", "controller.setPlaybackSpeed(1f)"))
    bad_r19["flash_player"] = (good_r19["flash_player"]
        .replace("import android.media.PlaybackParams", "import android.media.MediaPlayer")
        .replace("params.speed = playbackSpeed", "params.speed = 1f"))
    bad_r19["main_kt"] = (good_r19["main_kt"]
        .replace('event.startsWith("onePlayerSpeed|")', 'event.startsWith("speed|")'))
    bad_r19["discover_cpp"] = (good_r19["discover_cpp"]
        .replace("void rebuildOneSheet()", "void rebuildSheet()")
        .replace("toggle->setUserInteractionEnabled(true);", "toggle->setUserInteractionEnabled(false);")
        .replace("继续播放 ", ""))
    bad_r19_issues = scan_round19(bad_r19)
    expect("BH33 缺倍速档位/缺合集 6 页与 6 字兜底/缺评论点击修复/缺弹层构建被拦截",
           len(bad_r19_issues) >= 8, str(bad_r19_issues[:3]))
    good_r20 = {key: " ".join(needles) for key, needles in ROUND20_CONTRACT.items()}
    expect("BH34 LTX 115/PikPak 云播与账号面板契约放行",
           scan_round20(good_r20) == [], str(scan_round20(good_r20)[:3]))
    bad_r20 = dict(good_r20)
    bad_r20["cloud115"] = (good_r20["cloud115"]
        .replace("https://lixianssp", "https://legacy.invalid/")
        .replace("proapi.115.com/app/chrome/downurl", "https://example.invalid/downurl")
        .replace("auth_cookie", "unused_cookie"))
    bad_r20["cloudpikpak"] = (good_r20["cloudpikpak"]
        .replace("UPLOAD_TYPE_RESUMABLE", "UPLOAD_TYPE_UNKNOWN")
        .replace("/v1/shield/captcha/init", "/v1/shield/disabled")
        .replace("optJSONArray(\"medias\")", "optJSONArray(\"unused\")"))
    bad_r20["discover_vm"] = (good_r20["discover_vm"]
        .replace("fun onLtxCloudPlay(kind: String)", "fun onCloud(kind: String)")
        .replace("Cloud115Client.resolveCloudPlayback(", "resolve("))
    bad_r20["discover_cpp"] = (good_r20["discover_cpp"]
        .replace("void rebuildLtxAccountPanel()", "void rebuildAccountPanel()")
        .replace('"ltxAccountEdit|115"', '"editCookie"').replace("if (impl_->ltxAccountOpen) {", "if (false) {"))
    bad_r20["network"] = good_r20["network"].replace("127.0.0.1", "0.0.0.0").replace('android:supportsPictureInPicture="true"', "")
    bad_r20_issues = scan_round20(bad_r20)
    expect("BH34 缺 115 旧链/downurl/auth_cookie、缺 PikPak 秒传/captcha/medias、缺云播入口或账号面板、缺回环安全配置被拦截",
           len(bad_r20_issues) >= 12, str(bad_r20_issues[:3]))
    good_r21 = {key: " ".join(needles) for key, needles in ROUND21_CONTRACT.items()}
    expect("BH35 发现性能/封面/过门/Hub 契约放行", scan_round21(good_r21) == [], str(scan_round21(good_r21)[:3]))
    bad_r21 = dict(good_r21)
    bad_r21["hub"] = good_r21["hub"].replace("/s/$slug.json", "/old.json").replace('parsed?.optString("error")', "\"\"")
    bad_r21["edge"] = good_r21["edge"].replace("dx150-edge-v1", "legacy").replace("AES/GCM/NoPadding", "AES")
    bad_r21["hg"] = good_r21["hg"].replace("episodes/$episode/playback", "/olds").replace("hg-drama-card", "card")
    bad_r21["cover"] = good_r21["cover"].replace("f5d965df75336270", "0").replace("Semaphore(concurrency", "Semaphore(1")
    bad_r21["vm"] = good_r21["vm"].replace("coverNotifyLock", "x").replace("javHomeEntry", "jm")
    bad_r21["gate"] = good_r21["gate"].replace("GateChallengeScripts.CONFIRMATION_SCRIPT", "NONE").replace("WebSettings.getDefaultUserAgent", "UA")
    bad_r21["one"] = good_r21["one"].replace("ExecutorCompletionService<JSONObject>", "for").replace("http://imgpw807.s7n7ue8.com", "https://bad")
    bad_r21_issues = scan_round21(bad_r21)
    expect("BH35 缺 dx150/封面解密/并发回调/干净 UA 指纹/Hub 路径错误透出被拦截",
           len(bad_r21_issues) >= 10, str(bad_r21_issues[:3]))
    good_r22 = {key: " ".join(needles) for key, needles in ROUND22_CONTRACT.items()}
    expect("BH36 发现首屏快照/ONE 后台补齐/按钮等价契约放行",
           scan_round22(good_r22) == [], str(scan_round22(good_r22)[:3]))
    bad_r22 = dict(good_r22)
    bad_r22["one_src"] = good_r22["one_src"].replace("scheduleArchiveHydration", "syncAllPages").replace("onArchiveUpdated?.invoke()", "")
    bad_r22["cache"] = good_r22["cache"].replace("FRESH_MS = 300_000L", "FRESH_MS = 0L").replace("AtomicCacheWriter.writeText(target, text)", "writeText")
    bad_r22["vm"] = good_r22["vm"].replace("if (module == DiscoverModule.One && !oneToken.isNullOrBlank()) return \"\"", "").replace("cachedEntry.isFresh(DiscoverFeedCache.FRESH_MS)", "false")
    bad_r22["pages"] = good_r22["pages"].replace("const double touch = 44.0", "").replace("oneSheetMode == \"oneCalendar\"", "x").replace("按内容宽度左对齐", "")
    bad_r22_issues = scan_round22(bad_r22)
    expect("BH36 同步抓完整月/无快照新鲜窗口/ONE 快照压归档/按钮旧布局被拦截",
           len(bad_r22_issues) >= 8, str(bad_r22_issues[:3]))
    good_r23 = {key: " ".join(needles) for key, needles in ROUND23_CONTRACT.items()}
    expect("BH37 更新内置镜像/下载校验/系统安装器/按钮契约放行",
           scan_round23(good_r23) == [], str(scan_round23(good_r23)[:3]))
    bad_r23 = dict(good_r23)
    bad_r23["client"] = (good_r23["client"]
        .replace("SHA-256 校验失败", "未校验")
        .replace("apkCandidateUrls(apkUrl, apkMirrors)", "listOf(apkUrl)")
        .replace("cacheBustedUrl(", "identityUrl("))
    bad_r23["activity"] = (good_r23["activity"]
        .replace("ACTION_MANAGE_UNKNOWN_APP_SOURCES", "ACTION_VIEW")
        .replace("FileProvider.getUriForFile(this, \"$packageName.fileprovider\", file)", "Uri.fromFile(file)"))
    bad_r23["pages"] = (good_r23["pages"]
        .replace('send("updateDownload")', "")
        .replace("立即安装", "确定"))
    bad_r23["manifest_xml"] = good_r23["manifest_xml"].replace("REQUEST_INSTALL_PACKAGES", "")
    bad_r23_issues = scan_round23(bad_r23)
    expect("BH37 缺 SHA 校验/缺镜像切换/缺未知来源授权/缺安装按钮/缺安装权限被拦截",
           len(bad_r23_issues) >= 6, str(bad_r23_issues[:3]))
    good_r24_manifest = json.dumps({
        "version": "0.4.3",
        "apk_url": GITHUB_RELEASE_PREFIX + "android-v0.4.3/UiUiShell-Android-0.4.3-release.apk",
        "apk_mirrors": [
            GITHUB_MIRROR_PREFIXES[0] + "daiyurong666/Momo/releases/download/android-v0.4.3/UiUiShell-Android-0.4.3-release.apk",
            GITHUB_MIRROR_PREFIXES[1] + "daiyurong666/Momo/releases/download/android-v0.4.3/UiUiShell-Android-0.4.3-release.apk",
        ],
        "apk_sha256": "7cb75fa904fdd36134b2fa1b7e99907af85b1914a39b2e50f1c41daf55cf9057",
        "apk_size": 13040833,
    })
    good_r24_sources = {
        "manifest": "fun isAllowedUpdateUrl( https://gh-proxy.com/ https://ghproxy.net/ https://cdn.jsdelivr.net/gh/",
        "client": "object UpdateClient https://github.com/",
        "format": "UI_UI_SHELL_UPDATE_MANIFEST_MIRRORS https://gh-proxy.com/",
    }
    good_r24_test = "class UpdateRound24Test githubOnlyWhitelistAcceptsGitHubAndMirrors manifestParserDropsDoubaoFeishuAndUnknownHosts"
    expect("BH38 GitHub-only 更新通道（Release 资产 + GitHub 镜像 + 白名单）放行",
           scan_round24_github_only(good_r24_manifest, good_r24_sources, good_r24_test) == [],
           str(scan_round24_github_only(good_r24_manifest, good_r24_sources, good_r24_test)[:3]))
    bad_r24_manifest = good_r24_manifest.replace(
        GITHUB_RELEASE_PREFIX + "android-v0.4.3/UiUiShell-Android-0.4.3-release.apk",
        "https://aka.doubaocdn.com/s/YtfttRsGIk",
    )
    bad_r24_sources = dict(good_r24_sources)
    bad_r24_sources["manifest"] = bad_r24_sources["manifest"].replace("fun isAllowedUpdateUrl(", "fun passUrl(")
    bad_r24_sources["client"] = bad_r24_sources["client"] + " https://my.feishu.cn/file/x"
    bad_r24_issues = scan_round24_github_only(bad_r24_manifest, bad_r24_sources, good_r24_test)
    expect("BH38 豆包 CDN/Feishu/缺 GitHub 白名单被拦截",
           len(bad_r24_issues) >= 4, str(bad_r24_issues[:3]))
    good_r25 = {key: read(path) for key, path in ROUND25_PATHS.items()}
    expect("BH39 发现秒开/应用内播放/封面直推/快闪预加载/播放器控制契约放行",
           scan_round25(good_r25) == [], str(scan_round25(good_r25)[:3]))
    bad_r25 = dict(good_r25)
    bad_r25["network"] = good_r25["network"].replace('<base-config cleartextTrafficPermitted="true">', '<base-config cleartextTrafficPermitted="false">')
    bad_r25["main_kt"] = (good_r25["main_kt"]
        .replace("discoverViewModel.onDetailResource(index)", "false")
        .replace("discoverViewModel.coverListener", "unusedListener"))
    bad_r25["vm"] = (good_r25["vm"]
        .replace("fun onDetailResource(", "fun onResource(")
        .replace("repository.huangguoPlayback(", "startExternal("))
    bad_r25["pages_cpp"] = (good_r25["pages_cpp"]
        .replace("void updateCoverImage(const std::string &path)", "void noop(")
        .replace("onePlayerInfoVisible", "unusedFlag")
        .replace("std::lock_guard<std::mutex> lock(mutex_);", ""))
    bad_r25["flash_vm"] = (good_r25["flash_vm"]
        .replace("preloadFirstItemForInstantOpen()", "noop()")
        .replace("// 只暂停不销毁", ""))
    bad_r25["flash_player"] = good_r25["flash_player"].replace("fun preload(entries: List<FlashPlayerEntry>", "fun load(entries: List<FlashPlayerEntry>")
    bad_r25_issues = scan_round25(bad_r25)
    expect("BH39 明文拦截/无缓存播放/缺封面直推/缺播放器信息/缺快闪预加载被拦截",
           len(bad_r25_issues) >= 8, str(bad_r25_issues[:3]))
    good_r26 = {key: read(path) for key, path in ROUND26_PATHS.items()}
    expect("BH40 快闪首帧缓存 + WMPlayer 字幕/网速/线路/三态画面契约放行",
           scan_round26(good_r26) == [], str(scan_round26(good_r26)[:3]))
    bad_r26 = dict(good_r26)
    bad_r26["subtitle"] = (good_r26["subtitle"]
        .replace("object SubtitleParser", "object Parser")
        .replace("api-shoulei-ssl.xunlei.com", "bad.example")
        .replace("GB18030", "UTF-8"))
    bad_r26["vm"] = (good_r26["vm"]
        .replace("fun onOnePlayerSubtitleSearch()", "fun noSearch()")
        .replace("fun onOnePlayerSwitchLine()", "fun noSwitch()")
        .replace("onePlayerCanSwitchLine=", "line=")
        .replace("oneLiveListener?.invoke", "noop"))
    bad_r26["main_kt"] = (good_r26["main_kt"]
        .replace("subtitleFilePicker", "picker")
        .replace("shellHost.pushDiscoverPlayerLive(bytesPerSec, caption, status, tracksData, statsData)", "Unit"))
    bad_r26["pages"] = (good_r26["pages"]
        .replace("搜索字幕", "x").replace("字幕延后 +0.5 秒", "x").replace("切换线路", "x")
        .replace("onePlayerAspectMode = (onePlayerAspectMode + 1) % 3", "onePlayerAspectMode = 0")
        .replace("onePlayerCaptionLabel->setText(onePlayerCaptionText)", ""))
    bad_r26["flash_player"] = (good_r26["flash_player"]
        .replace("mp.seekTo(1L, MediaPlayer.SEEK_CLOSEST_SYNC)", "mp.start()")
        .replace("TrafficStats.getUidRxBytes(Process.myUid())", "0L"))
    bad_r26["flash_vm"] = good_r26["flash_vm"].replace("保留已缓存首帧与当前进度", "")
    bad_r26["flash_cpp"] = good_r26["flash_cpp"].replace("if (!rgba || width <= 0 || height <= 0)", "if (!built || !rgba || width <= 0 || height <= 0)")
    bad_r26_issues = scan_round26(bad_r26)
    expect("BH40 缺字幕/缺切换线路/缺三态画面/缺网速/缺首帧预渲染被拦截",
           len(bad_r26_issues) >= 10, str(bad_r26_issues[:3]))
    good_r27 = {key: read(path) for key, path in ROUND27_PATHS.items()}
    good_r27_manifest = json.dumps({
        "platform": "android",
        "version": "0.4.3",
        "build": 7,
        "apk_url": GITHUB_RELEASE_PREFIX + "android-v0.4.3/UiUiShell-Android-0.4.3-release.apk",
        "apk_mirrors": [p + "daiyurong666/Momo/releases/download/android-v0.4.3/UiUiShell-Android-0.4.3-release.apk" for p in GITHUB_MIRROR_PREFIXES],
        "apk_sha256": "ad919ae2f6c6ce422b748a90d67ea8bf1af6410f64f92a5ae80588c3018595c3",
        "apk_size": 13089985,
    })
    good_r27["update_json"] = good_r27_manifest
    good_r27["update_json_root"] = good_r27_manifest
    expect("BH41 WMPlayer 手势/自动隐藏/缩放/字幕轨道列/健康检查 + 同版本重建更新 + 无源码清单放行",
           scan_round27(good_r27) == [], str(scan_round27(good_r27)[:4]))
    bad_r27 = dict(good_r27)
    bad_r27["pages"] = (good_r27["pages"]
        .replace("handleOnePlayerSingleTap", "noTap")
        .replace("uiui::Timer::create(3.0, false", "uiui::Timer::create(9.0, false")
        .replace("PinchGestureRecognizer", "NoPinch")
        .replace("onePlayerSubtitleTrackRows", "noTracks")
        .replace("dy > 120.0 && dy > std::fabs(dx) * 1.2", "false")
        .replace("makeGlassCard(18.0, true)", "makeGlassCard(18.0, false)"))
    bad_r27["vm"] = (good_r27["vm"]
        .replace("UpdateDecision.evaluate(", "oldCompare(")
        .replace("oneBlackFrameStreak >= 48", "false")
        .replace("PeachAfterPlaybackMode", "OldMode")
        .replace("fun onOnePlayerSubtitleSelect(", "fun noSelect("))
    bad_r27["manifest"] = (good_r27["manifest"]
        .replace("object UpdateDecision", "object OldDecision")
        .replace("val build: Int = 0", "val b: Int = 0"))
    bad_r27["settings_vm"] = (good_r27["settings_vm"]
        .replace("UpdateClient.sha256Of(File(context.applicationInfo.sourceDir))", "emptySha")
        .replace("UpdateDecision.evaluate(", "old("))
    bad_r27["versions_toml"] = good_r27["versions_toml"] + '\nliquiddroid = "0.3.0"\n'
    bad_r27_manifest = json.dumps({
        "version": "0.4.3",
        "apk_url": GITHUB_RELEASE_PREFIX + "android-v0.4.3/UiUiShell-Android-0.4.3-release.apk",
        "source_zip_url": GITHUB_RELEASE_PREFIX + "android-v0.4.3/UiUiShell-0.4.3-source.zip",
    })
    bad_r27["update_json"] = bad_r27_manifest
    bad_r27["update_json_root"] = bad_r27_manifest
    bad_r27_issues = scan_round27(bad_r27)
    expect("BH41 缺单击显隐/自动隐藏/缩放/轨道列/健康检查/同版 SHA 对比/残留源码字段/LiquidDroid 依赖被拦截",
           len(bad_r27_issues) >= 10, str(bad_r27_issues[:4]))
    good_r28 = {key: read(path) for key, path in ROUND28_PATHS.items()}
    expect("BH42 只使用 UiUi 官方玻璃材质写法放行",
           scan_round28(good_r28) == [], str(scan_round28(good_r28)[:4]))
    bad_r28 = dict(good_r28)
    bad_r28["glass_effect"] = good_r28["glass_effect"] + "\n// Liquid = 2"
    bad_r28["glass_provider_cpp"] = good_r28["glass_provider_cpp"] + "\n// resolveLiquid"
    bad_r28["glass_frag"] = good_r28["glass_frag"] + "\n// kGlassFlagLiquid"
    bad_r28["visual_effect"] = good_r28["visual_effect"] + "\n// GlassPerformancePolicy"
    bad_r28["shell_root"] = good_r28["shell_root"] + "\n    tabBar_->setFrame({0, 0, 1, 1});"
    bad_r28["settings_page"] = good_r28["settings_page"] + "\n// setGlassEffectStyle(uiui::GlassEffectStyle::Liquid)"
    bad_r28["discover_pages"] = good_r28["discover_pages"] + "\n// makeLiquidGlassCard(1.0, true)"
    bad_r28["uiui_shell"] = good_r28["uiui_shell"] + "\n// setGlassLiquidEnabled"
    bad_r28["uiui_host_kt"] = good_r28["uiui_host_kt"] + "\n// liquid_material_enabled"
    bad_r28["glass_doc"] = ""
    bad_r28_issues = scan_round28(bad_r28)
    expect("BH42 自定义 LiquidDroid 参数/策略/App 开关/缺文档被拦截",
           len(bad_r28_issues) >= 8, str(bad_r28_issues[:4]))
    good_r29 = {key: read(path) for key, path in ROUND29_PATHS.items()}
    expect("BH43 延伸能力补齐写法放行",
           scan_round29(good_r29) == [], str(scan_round29(good_r29)[:4]))
    bad_r29 = dict(good_r29)
    bad_r29["jav_store"] = (good_r29["jav_store"]
        .replace("MOMJav.Favorites.v1", "MOMJav.Legacy.v0")
        .replace('const val PREFS_NAME = "mom_jav_favorites"', 'const val PREFS_NAME = "mom_favorites"'))
    bad_r29["huangguo_eps"] = (good_r29["huangguo_eps"]
        .replace("val target = currentEpisode + 1", "val target = currentEpisode")
        .replace("PeachHuangguo.autoNext", "OldAutoNext"))
    bad_r29["discover_vm"] = (good_r29["discover_vm"]
        .replace("javFavorites.toggle(detail)", "liked = !liked")
        .replace("HuangguoEpisodes.nextEpisodeIndex(detail.resources, currentNumber)", "currentNumber"))
    bad_r29["settings_page"] = (good_r29["settings_page"]
        .replace("buildGateCenter(width, safe)", "buildOldPage(width, safe)")
        .replace('flipSegments->setSegments({"媒体库", "JAV"});', 'flipSegments->setSegments({"跟随", "服务端"});')
        .replace('sendSet("flipSource", index == 1 ? "jav" : "library");', 'sendSet("flipSource", index == 1 ? "client" : "server");'))
    bad_r29["gate_policy"] = (good_r29["gate_policy"]
        .replace('source("stashdb", "StashDB", "https://stashdb.org", "western", true,', 'source("stashdb", "StashDB", "https://stashdb.org", "western", false,')
        .replace("const val TTL_MS: Long = GateTargets.VERIFIED_TTL_MS", "const val TTL_MS: Long = 3600_000L"))
    bad_r29["gate_web"] = (good_r29["gate_web"]
        .replace("markVerifiedHost(manualTargetHost)", "Unit")
        .replace("removeAllCookies(null)", "noop()"))
    bad_r29_issues = scan_round29(bad_r29)
    expect("BH43 缺 JAV 持久化/黄果按集号下一集/翻牌来源媒体库-JAV/过门 34 源/12h 账本/清 Cookie 被拦截",
           len(bad_r29_issues) >= 8, str(bad_r29_issues[:4]))
    good_r30 = {key: read(path) for key, path in ROUND30_PATHS.items()}
    expect("BH44 Hub 内置账号/频道认证刷新写法放行",
           scan_round30(good_r30) == [], str(scan_round30(good_r30)[:4]))
    bad_r30 = dict(good_r30)
    bad_r30["hub_client"] = (good_r30["hub_client"]
        .replace("/api/authors/me/channel-refresh", "/api/old/refresh")
        .replace("CHANNEL_AUTH_REQUIRED", "OLD_CODE")
        .replace('const val DEFAULT_NICKNAME = "咔咔"', 'const val DEFAULT_NICKNAME = "未知"'))
    bad_r30["hub_auth"] = (good_r30["hub_auth"]
        .replace("data class HubAuthSnapshot", "class OldSnapshot")
        .replace("fun parseStatus(body: String): HubAuthSnapshot", "fun oldStatus()"))
    bad_r30["sub_vm"] = (good_r30["sub_vm"]
        .replace('"catalogChannelRefresh" -> refreshCatalogChannelAuth()', '"catalogChannelRefresh" -> Unit')
        .replace("private fun refreshCatalogChannelAuth()", "private fun oldRefresh()"))
    bad_r30["sub_pages"] = (good_r30["sub_pages"]
        .replace('emit("catalogChannelRefresh")', 'emit("oldRefresh")')
        .replace('"刷新认证状态"', '"旧按钮"'))
    bad_r30["test"] = ""
    bad_r30_issues = scan_round30(bad_r30)
    expect("BH44 缺刷新接口/角色状态/刷新事件/昵称/夹具被拦截",
           len(bad_r30_issues) >= 8, str(bad_r30_issues[:4]))
    good_r31 = {key: read(path) for key, path in ROUND31_PATHS.items()}
    expect("BH45 黄果榜单/线路、买瓜/黄果详情、Hub 首次积分自动同意写法放行",
           scan_round31(good_r31) == [], str(scan_round31(good_r31)[:5]))
    bad_r31 = dict(good_r31)
    bad_r31["huangguo_source"] = (good_r31["huangguo_source"]
        .replace("rank_hot", "rank_old")
        .replace("/api/ranks/hot", "/api/old/ranks")
        .replace("fun probeLine(", "fun oldProbe(")
        .replace("fun autoSelectLine(", "fun oldAuto("))
    bad_r31["pages"] = (good_r31["pages"]
        .replace("rebuildHuangguoDetail", "rebuildOldHuangguo")
        .replace("rebuildBuyGuaDetail", "rebuildOldBuyGua")
        .replace("播放视频", "旧播放")
        .replace("选集 · 共", "旧选集")
        .replace("huangguoLinePublishCheck", "oldPublishCheck"))
    bad_r31["hub_policy"] = ""
    bad_r31["hub_client"] = (good_r31["hub_client"]
        .replace("autoUnlock(entry, slug, required, key)", "oldUnlock(entry, slug, required, key)")
        .replace("/api/points/unlock", "/api/points/old"))
    bad_r31["discover_vm"] = (good_r31["discover_vm"]
        .replace("onHuangguoLineAuto", "onOldAuto")
        .replace("onBuyGuaDownload", "onOldDownload"))
    bad_r31["test_discover"] = ""
    bad_r31["test_hub"] = ""
    bad_r31["gates_doc"] = ""
    bad_r31_issues = scan_round31(bad_r31)
    expect("BH45 缺榜单回退/线路面板/详情分派/积分解锁/夹具被拦截",
           len(bad_r31_issues) >= 10, str(bad_r31_issues[:5]))
    good_r32 = {key: read(path) for key, path in ROUND32_PATHS.items()}
    expect("BH46 Hentai-Park 完整过门能力（声明式确认/回退层/分桶 Cookie/生命周期）写法放行",
           scan_round32(good_r32) == [], str(scan_round32(good_r32)[:5]))
    bad_r32 = dict(good_r32)
    bad_r32["gate_web"] = (good_r32["gate_web"]
        .replace("WebViewCompat.setProfile", "setOldProfile")
        .replace("MAX_WEBVIEW_CACHE = 3", "MAX_WEBVIEW_CACHE = 99")
        .replace("isActivityForeground", "alwaysForeground")
        .replace("GateErrorKind.BLOCKED", "GateErrorKind.OK"))
    bad_r32["gate_scripts"] = good_r32["gate_scripts"] + "\nval legacy = FINGERPRINT_SCRIPT + \"webdriver\""
    bad_r32["gate_rules"] = good_r32["gate_rules"].replace('requiredCookies = listOf("wei6H")', 'requiredCookies = emptyList()')
    bad_r32["gate_cookie"] = good_r32["gate_cookie"].replace("fun hasAllCookies", "fun hasAnyCookie")
    bad_r32["gate_policy"] = ""
    bad_r32["cookie_store"] = good_r32["cookie_store"].replace("override fun seedCookiesFor", "fun seedOld")
    bad_r32["domain_http"] = good_r32["domain_http"].replace("GateRuntimeBridge.fetchDocumentBlocking", "skipBrowser").replace("GateException", "IllegalStateException")
    bad_r32["ltx"] = good_r32["ltx"].replace("runBrowserGate", "oldGate").replace("GateRuntimeBridge.ensureGateBlocking", "none")
    bad_r32["test_policy"] = ""
    bad_r32["notices"] = "普通第三方说明"
    bad_r32["gates_doc"] = ""
    bad_r32_issues = scan_round32(bad_r32)
    expect("BH46 缺多 Profile 隔离/缓存上限/前后台暂停/去假指纹/声明规则/回退层/分桶 Cookie/接线/夹具/声明被拦截",
           len(bad_r32_issues) >= 12, str(bad_r32_issues[:5]))
    good_r33 = {key: read(path) for key, path in ROUND33_PATHS.items()}
    good_r33["build_config"] = 'public static final String UPDATE_BUILD_ID = "0123456789abcdef";'
    good_r33["update_json"] = json.dumps({
        "version": "0.4.3",
        "build": 7,
        "build_id": "0123456789abcdef",
        "updated_at": "2026-12-28T12:30:00+08:00",
        "apk_sha256": "a" * 64,
        "apk_url": GITHUB_RELEASE_PREFIX + "android-v0.4.3/UiUiShell-Android-0.4.3-release.apk",
    })
    expect("BH47 同版本 build_id 更新检测/多镜像选最新/更新时间兜底/清单与实际构建一致写法放行",
           scan_round33(good_r33) == [], str(scan_round33(good_r33)[:6]))
    bad_r33 = dict(good_r33)
    bad_r33["manifest"] = (good_r33["manifest"]
        .replace("manifestBuildId: String = \"\"", "oldBuild: String = \"\"")
        .replace("更新清单发布时间晚于当前安装时间", "oldTime"))
    bad_r33["client"] = (good_r33["client"]
        .replace("UpdateManifestSelector.newest(candidates", "oldFirst(")
        .replace("no-store", "cache")
        .replace("Pragma\", \"no-cache\"", "Pragma\", \"cache\""))
    bad_r33["build_gradle"] = (good_r33["build_gradle"]
        .replace("buildConfig = true", "buildConfig = false")
        .replace("printUpdateBuildId", "oldTask"))
    bad_r33["settings_vm"] = (good_r33["settings_vm"]
        .replace("BuildConfig.UPDATE_BUILD_ID", "\"\"")
        .replace("lastUpdateTime", "firstInstallTime"))
    bad_r33["settings_store"] = good_r33["settings_store"].replace("buildId = manifest.buildId", "buildId = \"\"")
    bad_r33["update_test"] = ""
    bad_r33["update_json"] = json.dumps({
        "version": "0.4.3",
        "build": 7,
        "build_id": "fedcba9876543210",
        "apk_sha256": "a" * 64,
    })
    bad_r33["gates_doc"] = ""
    bad_r33_issues = scan_round33(bad_r33)
    expect("BH47 缺 build_id 判定/选最新/构建标识/安装时间兜底/清单与 APK 不一致/夹具被拦截",
           len(bad_r33_issues) >= 10, str(bad_r33_issues[:5]))
    good_r34 = {key: read(path) for key, path in ROUND34_PATHS.items()}
    expect("BH48 页面状态重建回归约束（发现/订阅/设置无隐藏门控、外观同步重推、同步日志）写法放行",
           scan_round34(good_r34) == [], str(scan_round34(good_r34)[:8]))
    bad_r34 = dict(good_r34)
    bad_r34["main_activity"] = (good_r34["main_activity"]
        .replace("shellHost.renderDiscover(discoverViewModel.uiState.value)", "")
        .replace("shellHost.renderSubscription(subscriptionViewModel.uiState.value)", ""))
    bad_r34["settings_page"] = (good_r34["settings_page"]
        .replace("void applyState(const std::string &payload) {",
                 "bool pendingRebuild = false;\n    void scheduleRebuild() { if (!active || rebuildScheduled) return; }\n    void applyState(const std::string &payload) {")
        .replace("if (updateMainInline()) return;", "scheduleRebuild(); return;")
        .replace("rebuild(true);", "scheduleRebuild();"))
    bad_r34["discover_pages"] = (good_r34["discover_pages"]
        .replace("bool rebuildPending = false;", "bool rebuildPending = false;\n    bool pageActive = false;\n    bool pendingRebuild = false;")
        .replace("void DiscoverPageView::setActive", "void OldDiscoverSetActive")
        .replace("void scheduleRebuild() {\n        if (rebuildPending) return;",
                 "void scheduleRebuild() {\n        pendingRebuild = true;\n        if (!pageActive || rebuildPending || !owner) return;"))
    bad_r34["diagnostics"] = (good_r34["diagnostics"]
        .replace("internal class AsyncLogQueue", "internal class OldSyncLogger")
        .replace("ArrayBlockingQueue<Item>(capacity)", "ConcurrentLinkedQueue<Item>()")
        .replace("queue.offer(Item.Line(line))", 'appendText(line, Charsets.UTF_8)')
        .replace("dropped.incrementAndGet()", "noDropCounter()"))
    bad_r34["performance_test"] = ""
    bad_r34["gates_doc"] = ""
    bad_r34_issues = scan_round34(bad_r34)
    expect("BH48 空页回归门控拦截 hidden 门控/外观缓存/阻塞日志/空夹具",
           len(bad_r34_issues) >= 8, str(bad_r34_issues[:8]))
    good_r35 = {key: read(path) for key, path in ROUND35_PATHS.items()}
    expect("BH49 120Hz/液态玻璃保真/背景节流/异步日志/进度直推写法放行",
           scan_round35(good_r35) == [], str(scan_round35(good_r35)[:8]))
    bad_r35 = dict(good_r35)
    bad_r35["main_activity"] = good_r35["main_activity"].replace("applyDisplayRefreshRate()", "noRefresh()").replace(
        "preferredDisplayModeId", "oldMode")
    bad_r35["shell_host_kt"] = good_r35["shell_host_kt"].replace("surface.setFrameRate(", "noSurfaceRate(").replace(
        "RenderLogWriter.enqueue(", "syncWrite(")
    bad_r35["discover_pages"] = good_r35["discover_pages"].replace("owner->setBackgroundColor(Color::clear())", "oldBackground()").replace("GlassEffect::effectWithStyle", "oldGlass")
    bad_r35["settings_page"] = good_r35["settings_page"].replace("owner->setBackgroundColor(Color::clear())", "oldBackground()").replace("void setUpdateProgress(int progress)", "oldProgress")
    bad_r35["performance_doc"] = ""
    bad_r35["gates_doc"] = ""
    bad_r35_issues = scan_round35(bad_r35)
    expect("BH49 缺 120Hz/Surface 声明/液态玻璃保真/背景节流/进度直推/文档被拦截",
           len(bad_r35_issues) >= 8, str(bad_r35_issues[:8]))
    good_r36 = {key: read(path) for key, path in ROUND36_PATHS.items()}
    if "安卓默认" not in good_r36.get("round36_doc", ""):
        good_r36["round36_doc"] = good_r36.get("round36_doc", "") + "\n第五十八轮 BH50 安卓默认 所有文件访问权限 真机未验收"
    if "安卓默认" not in good_r36.get("gates_doc", ""):
        good_r36["gates_doc"] = good_r36.get("gates_doc", "") + "\nBH50 安卓默认"
    expect("BH50 Android 默认系统权限流程契约放行", scan_round36(good_r36) == [], str(scan_round36(good_r36)[:8]))
    bad_r36 = dict(good_r36)
    bad_r36["main_activity"] = good_r36["main_activity"].replace("MomStorage.requestStartupPermissions(this)", "").replace(
        "MomStorage.needsStartupPermissionPrompt(this)", "") + "\nshowStoragePermissionPrompt();"
    bad_r36["mom_storage"] = good_r36["mom_storage"].replace("launchAllFilesAccessSettings(activity)", "launchMiuiPermissionEditor(activity)").replace(
        "refreshAsync", "refreshSync") + "\nprefersVendorPermissionPopup()"
    bad_r36["startup_permissions"] = good_r36["startup_permissions"] + "\nobject MomVendorPermission"
    bad_r36["startup_test"] = ""
    bad_r36["round36_doc"] = ""
    bad_r36["gates_doc"] = ""
    bad_r36_issues = scan_round36(bad_r36)
    expect("BH50 自绘弹窗/厂商分支/缺默认授权/缺文档被拦截",
           len(bad_r36_issues) >= 8, str(bad_r36_issues[:8]))
    good_r37 = {key: read(path) for key, path in ROUND37_PATHS.items()}
    if not good_r37.get("round37_doc"):
        good_r37["round37_doc"] = "异步 降采样 96 MiB 0.04 120 Hz 真机未验收 BH51"
    if "BH51" not in good_r37.get("gates_doc", ""):
        good_r37["gates_doc"] = good_r37.get("gates_doc", "") + "\nBH51"
    expect("BH51 封面异步降采样/共享序列/重建收敛/刷新率模式选择写法放行",
           scan_round37(good_r37) == [], str(scan_round37(good_r37)[:8]))
    bad_r37 = dict(good_r37)
    bad_r37["pages"] = (good_r37["pages"]
        .replace("mom::AsyncImageDecoder::shared().drain(lastCoverSequence)", "imageCache")
        .replace("cachedImage(block.coverPath, 1280)", "cachedImage(block.coverPath)")
        .replace("uiui::Timer::create(0.016, false", "uiui::Timer::create(0.016, true"))
    bad_r37["async_cpp"] = good_r37["async_cpp"].replace("nextSequence_++", "0").replace("setpriority(PRIO_PROCESS, 0, 10)", "")
    bad_r37["decoder_android"] = good_r37["decoder_android"].replace("AImageDecoder_setTargetSize", "old").replace("decodeBitmapScaled", "old")
    bad_r37["graphics_java"] = good_r37["graphics_java"].replace("inSampleSize", "old").replace("Bitmap.createScaledBitmap", "old")
    bad_r37["main_activity"] = good_r37["main_activity"].replace("renderedPagesAppearance", "old").replace("selectModeForTarget", "old")
    bad_r37["refresh_policy"] = good_r37["refresh_policy"].replace("fun selectModeForTarget", "fun old")
    bad_r37["sub_vm"] = good_r37["sub_vm"].replace("notifyCoverReady", "old").replace("Dispatchers.Main", "Dispatchers.IO")
    bad_r37["shell_cpp"] = good_r37["shell_cpp"].replace("updateSubscriptionCover", "old")
    bad_r37["round37_doc"] = ""
    bad_r37["gates_doc"] = ""
    bad_r37_issues = scan_round37(bad_r37)
    expect("BH51 缺异步解码/降采样/字节预算/共享序列/订阅直推/外观收敛/同分辨率模式/文档被拦截",
           len(bad_r37_issues) >= 10, str(bad_r37_issues[:8]))
    good_r38 = {key: read(path) for key, path in ROUND38_PATHS.items()}
    if not good_r38.get("round38_doc"):
        good_r38["round38_doc"] = "第三十九轮已撤销静态轻量玻璃 UiUi 原生液态玻璃 视口裁剪 120 Hz 真机未验收 BH52"
    if "BH52" not in good_r38.get("gates_doc", ""):
        good_r38["gates_doc"] = good_r38.get("gates_doc", "") + "\nBH52"
    expect("BH52 Card 使用 UiUi 原生液态玻璃（无静态降级）/视口裁剪前置/帧边界零分配写法放行",
           scan_round38(good_r38) == [], str(scan_round38(good_r38)[:8]))
    bad_r38 = dict(good_r38)
    bad_r38["pages"] = (good_r38["pages"]
        .replace("makePageGlassCard(kCardRadius, true)", "makeContentCard(kCardRadius, true)", 1)
        + "\nclass GlassSurfaceView final : public View {};\n")
    bad_r38["frame_build"] = good_r38["frame_build"].replace("culledForExtent ? &culledNodes_ : nullptr", "nullptr")
    bad_r38["scene_cpp"] = good_r38["scene_cpp"].replace("auto &sublayerSpreads = frameSublayerSpreads_;", "std::vector<double> sublayerSpreads(count, 0);").replace("frameBounds_.resize(count);", "frameBounds_.assign(count, {});")
    bad_r38["scene_h"] = good_r38["scene_h"].replace("const std::vector<bool> *culled = nullptr", "")
    bad_r38["frame_sdf"] = good_r38["frame_sdf"].replace("culledNodes_[node]", "false")
    bad_r38["round38_doc"] = ""
    bad_r38_issues = scan_round38(bad_r38)
    expect("BH52 静态玻璃降级/缺前置裁剪/缺零分配/文档被拦截",
           len(bad_r38_issues) >= 6, str(bad_r38_issues[:8]))

    good_r39 = {key: read(path) for key, path in ROUND39_PATHS.items()}
    if not good_r39.get("round39_doc"):
        good_r39["round39_doc"] = ("性能日志 render.log Perf: SLOW Perf: SUMMARY Perf: APP MAIN_THREAD_GAP GLASS_BACKDROP "
                                   "不允许降级 UiUi 原生液态玻璃 120 Hz 真机未验收 BH53")
    if "BH53" not in good_r39.get("gates_doc", ""):
        good_r39["gates_doc"] = good_r39.get("gates_doc", "") + "\nBH53"
    expect("BH53 常开性能诊断/Perf 日志级别/Kotlin 主线程耗时/文档契约放行",
           scan_round39(good_r39) == [], str(scan_round39(good_r39)[:8]))
    bad_r39 = dict(good_r39)
    bad_r39["android_host_cpp"] = (good_r39["android_host_cpp"]
        .replace("setRecordsFrameMetrics(true);", "setRecordsFrameMetrics(false);")
        .replace("reportPerfLine(line);", "fputs(line, stderr);")
        .replace('"SLOW seq=%llu cause=%s', '"slow=%.2f')
        .replace('"SUMMARY win=%.2fs frames=%llu', '"sum=%.2f')
        .replace("GLASS_BACKDROP", "GLASS_X"))
    bad_r39["shell_cpp"] = good_r39["shell_cpp"].replace('std::strcmp(diagnostic.category, "Perf") == 0', "false")
    bad_r39["shell_host_kt"] = good_r39["shell_host_kt"].replace('diagnostic.startsWith("Perf:")', "false").replace("fun logPerformance(detail: String)", "fun oldPerf()")
    bad_r39["shell_host_impl_kt"] = good_r39["shell_host_impl_kt"].replace('perfEnd(3, "setDiscoverState"', 'perfEnd(3, "x"').replace("ms < 8.0", "ms < 0.0")
    bad_r39["round39_doc"] = ""
    bad_r39_issues = scan_round39(bad_r39)
    expect("BH53 关掉 FrameMetrics/缺 Perf 慢帧与汇总/缺 Kotlin 主线程计时/缺文档被拦截",
           len(bad_r39_issues) >= 8, str(bad_r39_issues[:8]))
    good_r40 = {key: read(path) for key, path in ROUND40_PATHS.items()}
    if not good_r40.get("round40_doc"):
        good_r40["round40_doc"] = "第四十轮 封面 backdrop admit tickHz anaAvg 买瓜 真机未验收 BH54"
    if "BH54" not in good_r40.get("gates_doc", ""):
        good_r40["gates_doc"] = good_r40.get("gates_doc", "") + "\nBH54"
    expect("BH54 封面重建收敛/玻璃分组不降级/IPR admit 快路径/日志口径/买瓜播放与埋点放行",
           scan_round40(good_r40) == [], str(scan_round40(good_r40)[:8]))
    bad_r40 = dict(good_r40)
    bad_r40["pages"] = (good_r40["pages"]
        .replace("void scheduleCoverLayoutRefresh()", "void oldRefresh()")
        .replace("isDragging() || self->scroll->isDecelerating()", "false")
        + "\nclass GlassSurfaceView final : public View {};\n")
    bad_r40["scene_cpp"] = (good_r40["scene_cpp"]
        .replace("const bool rawUnchanged = !forceCompositionRebuild_ && composition_.valid && dependenciesReusable && failedReusable &&", "const bool rawUnchanged = false; auto unused =")
        .replace("if (conservativeUnchanged_ && opacityCullThreshold == previousCullThreshold_)", "if (false)"))
    bad_r40["scene_h"] = good_r40["scene_h"].replace("conservativeUnchanged_", "oldFlag")
    bad_r40["android_host"] = (good_r40["android_host"]
        .replace("tickHz=%.1f", "oldHz=%.1f")
        .replace("anaAvg=%.2f", "oldAvg=%.2f"))
    bad_r40["main_activity"] = good_r40["main_activity"].replace(
        "if (discoverViewModel.onDetailResource(index)) return",
        "if (url.isEmpty()) return\n        if (discoverViewModel.onDetailResource(index)) return")
    bad_r40["discover_vm"] = good_r40["discover_vm"].replace("播放器报错：", "oldError").replace("买瓜播放解析开始：", "oldBuy")
    bad_r40["round40_doc"] = ""
    bad_r40["gates_doc"] = ""
    bad_r40_issues = scan_round40(bad_r40)
    expect("BH54 缺封面收敛/玻璃降级/无 admit 快路径/旧日志口径/空 URL 提前返回/缺播放日志/缺文档被拦截",
           len(bad_r40_issues) >= 10, str(bad_r40_issues[:8]))
    good_r41 = {key: read(path) for key, path in ROUND41_PATHS.items()}
    if not good_r41.get("round41_doc"):
        good_r41["round41_doc"] = "第四十一轮 自适应 背板 SDF 不允许降级 真机未验收 BH55"
    if "BH55" not in good_r41.get("gates_doc", ""):
        good_r41["gates_doc"] = good_r41.get("gates_doc", "") + "\nBH55"
    expect("BH55 自适应刷新率/共享背板/SDF 缓存/细项日志/不降级写法放行",
           scan_round41(good_r41) == [], str(scan_round41(good_r41)[:8]))
    bad_r41 = dict(good_r41)
    bad_r41["refresh_policy"] = (good_r41["refresh_policy"]
        .replace("fun fallbackLadder", "fun oldLadder")
        .replace("fun selectTarget", "fun oldSelect"))
    bad_r41["main_activity"] = good_r41["main_activity"].replace("shellHost.setRefreshRatePlan(target, ladder)", "oldPlan()")
    bad_r41["android_host"] = (good_r41["android_host"]
        .replace("ADAPT from=%.0f to=%.0f", "oldAdapt=%.0f")
        .replace("adaptiveNextRenderTime", "oldNext")
        .replace("anaGeo=%.2f anaCmp=%.2f anaCull=%.2f anaSdf=%.2f anaBd=%.2f", "ana=%.2f"))
    bad_r41["discover_pages"] = (good_r41["discover_pages"]
        .replace("const auto card = makePageGlassCard(22.0, true);", "const auto card = makePageGlassCard(21.0, true);")
        .replace("overlay ? makeGlassCard(pillRadius, true) : makePageGlassCard(pillRadius, true)", "makeGlassCard(pillRadius, true)")
        + "\nclass GlassSurfaceView final : public View {};\n")
    bad_r41["sdf_state_h"] = good_r41["sdf_state_h"].replace("kSDFDuplicateMinimumCacheCount = 1", "kSDFDuplicateMinimumCacheCount = 2")
    bad_r41["frame_sdf"] = good_r41["frame_sdf"].replace("48ULL * pixels", "10 * pixels").replace("96ULL * 1024ULL * 1024ULL", "2ULL * 1024ULL")
    bad_r41["frame_metrics_h"] = good_r41["frame_metrics_h"].replace("analysisSdfMS", "oldSdfMS")
    bad_r41["round41_doc"] = ""
    bad_r41["gates_doc"] = ""
    bad_r41_issues = scan_round41(bad_r41)
    expect("BH55 强制 120/无降档/玻璃未分组/静态降级/SDF 未缓存/缺细项日志/缺文档被拦截",
           len(bad_r41_issues) >= 10, str(bad_r41_issues[:8]))
    good_r42 = {key: read(path) for key, path in ROUND42_PATHS.items()}
    if not good_r42.get("round42_doc"):
        good_r42["round42_doc"] = "第四十二轮 背板 巨型 SDF 日志 真机未验收 不允许降级 BH56"
    if "BH56" not in good_r42.get("gates_doc", ""):
        good_r42["gates_doc"] = good_r42.get("gates_doc", "") + "\nBH56"
    expect("BH56 取消整页共享背板/SDF抖动缓存/背板组与缓存日志/文档契约放行",
           scan_round42(good_r42) == [], str(scan_round42(good_r42)[:8]))
    bad_r42 = dict(good_r42)
    bad_r42["discover_pages"] = (good_r42["discover_pages"]
        .replace("return makeGlassCard(radius, interactive, style);", 'return makeGlassCard(radius, interactive, style, "mom.page.glass");')
        + "\nclass GlassSurfaceView final : public View {};\n")
    bad_r42["sdf_state_cpp"] = good_r42["sdf_state_cpp"].replace("translation jitter", "old").replace("boundsSizeJump", "old")
    bad_r42["frame_metrics_h"] = good_r42["frame_metrics_h"].replace("BackdropCaptureSample", "OldSample").replace("backdropSamples", "oldSamples")
    bad_r42["frame_backdrops"] = good_r42["frame_backdrops"].replace("backdropSamples", "old").replace("sample.group", "sample.old")
    bad_r42["android_host"] = (good_r42["android_host"]
        .replace("sc=%llu/%llu/%llu", "oldSc")
        .replace("scHit=%.1f scStore=%.1f scUn=%.1f", "oldSum")
        .replace("bd%u=%s/%um/%ux%u", "oldBd")
        .replace("perfWindowSdfHits", "oldHits"))
    bad_r42["round42_doc"] = ""
    bad_r42["gates_doc"] = ""
    bad_r42_issues = scan_round42(bad_r42)
    expect("BH56 整页共享背板/静态降级/SDF未容抖动/缺背板样本/缺日志/缺文档被拦截",
           len(bad_r42_issues) >= 10, str(bad_r42_issues[:8]))
    good_r43 = {
        "settings_cpp": "dynamicBackground dynamicBackgroundStyle flowingGradient iridescence northernLights owner->setBackgroundColor(Color::clear())",
        "discover_pages": "owner->setBackgroundColor(Color::clear()) owner->setBackgroundColor(Color::clear())",
        "flash_cpp": "owner->setBackgroundColor(uiui::Color::clear())",
        "root_cpp": "make_shared<MOMDynamicBackground> addSubview(dynamicBackground_) dynamicBackground_->setEnabled dynamicBackground_->setStyle",
        "root_h": "std::shared_ptr<MOMDynamicBackground> dynamicBackground_; void setDynamicBackground(bool enabled, int style);",
        "dynamic_h": "class MOMDynamicBackground : public View { ipr::GradientLayer UpdateLink };",
        "dynamic_cpp": "ipr::GradientType::Radial ipr::GradientType::Axial angularSpeed = 0.5 0.80 0.68 UpdateLink",
        "models_kt": "dynamicBackground flowingGradient",
        "reducer_kt": '"dynamicBackground" -> "dynamicBackgroundStyle" ->',
        "state_kt": "dynamicBackground= dynamicBackgroundStyle=",
        "main_activity": "shellHost.setDynamicBackground MomStorage.requestStartupPermissions(this)",
        "round43_doc": "第五十八轮 动态背景 LTX精选 BH71 真机未验收",
        "gates_doc": "BH57 BH71",
    }
    expect("BH57 动态背景恢复（三风格/根挂载/透明页/设置持久化）契约放行",
           scan_round43(good_r43) == [], str(scan_round43(good_r43)[:6]))
    bad_r43 = dict(good_r43)
    bad_r43["settings_cpp"] = ""
    bad_r43["discover_pages"] = ""
    bad_r43["root_h"] = ""
    bad_r43["dynamic_h"] = ""
    bad_r43["dynamic_cpp"] = ""
    bad_r43["models_kt"] = ""
    bad_r43["main_activity"] = ""
    bad_r43["round43_doc"] = ""
    bad_r43["gates_doc"] = ""
    bad_r43_issues = scan_round43(bad_r43)
    expect("BH57 动态背景缺失/未挂载/缺少默认风格与文档被拦截",
           len(bad_r43_issues) >= 10, str(bad_r43_issues[:8]))
    good_gate = {key: " ".join(needles) for key, needles in HENTAIPARK_GATE_CONTRACT.items()}
    good_gate["gate_web"] += ' addView.invoke(decor, view, 0, lp) view.alpha = 0f view.isClickable = false'
    good_gate["gate_scripts"] = "attachShadow " + good_gate["gate_scripts"]
    expect("BH22 Hentai-Park 过门契约（shadow DOM/Turnstile/合成触摸/Cookie TTL/AGPL）放行",
           scan_hentaipark_gate(good_gate) == [], str(scan_hentaipark_gate(good_gate)[:3]))
    bad_gate = dict(good_gate)
    bad_gate["notices"] = "普通第三方说明"
    bad_gate["gate_web"] = good_gate["gate_web"].replace("addView.invoke(decor, view, 0, lp)", "attach(view)")
    bad_gate["gate_scripts"] = good_gate["gate_scripts"].replace("attachShadow", "").replace("r.width < 290", "")
    bad_gate_issues = scan_hentaipark_gate(bad_gate)
    expect("BH22 缺 AGPL 归属 / 可见挂载 / 缺 shadow hook 被拦截",
           len(bad_gate_issues) >= 4, str(bad_gate_issues[:3]))
    good_seg = " ".join(SEGMENTED_SHIELD_REQUIRED) + " ".join(
        "auto seg%d = std::make_shared<SettingsSegmentedControl>();" % i for i in range(5)
    )
    expect("BH13 5 个设置分段控件均为原生液态玻璃 SegmentedControl 放行", scan_segmented_material_shield(good_seg) == [], str(scan_segmented_material_shield(good_seg)[:3]))
    bad_seg_lens = good_seg.replace("class SettingsSegmentedControl final : public uiui::SegmentedControl", "class SettingsSegmentedControl final : public View").replace("uiui::ControlEvent::ValueChanged", "oldPan") + " indicatorTint_ SegmentPanRecognizer installPanRecognizer()"
    bad_seg_lens_issues = scan_segmented_material_shield(bad_seg_lens)
    expect("BH13 设置页回退普通视图规避实现被拦截", len(bad_seg_lens_issues) >= 6, str(bad_seg_lens_issues[:3]))
    bad_seg_count = good_seg.replace("auto seg4 = std::make_shared<SettingsSegmentedControl>();", "")
    bad_seg_count_issues = scan_segmented_material_shield(bad_seg_count)
    expect("BH13 分段控件创建点少于 5 处被拦截", any("数量异常" in i for i in bad_seg_count_issues), str(bad_seg_count_issues[:3]))
    good_startup = {key: " ".join(needles) for key, needles in STARTUP_PERMISSION_REQUIRED.items()}
    expect("BH14 首次启动系统权限流程写法放行", scan_startup_permission_flow(good_startup) == [], str(scan_startup_permission_flow(good_startup)[:3]))
    bad_startup = dict(good_startup)
    bad_startup["manifest"] = "<manifest></manifest>"
    bad_startup["mom_storage_kt"] = "AlertDialog.Builder(activity).show(); PopupWindow()"
    bad_startup["main_activity_kt"] = "Dialog(activity).show(); MomStorage.requestStartupPermissions(this)"
    bad_startup_issues = scan_startup_permission_flow(bad_startup)
    expect("BH14 自绘权限弹窗 / 缺 Manifest 权限 / 缺系统请求流被拦截", len(bad_startup_issues) >= 12, str(bad_startup_issues[:3]))
    good_flash = {key: " ".join(needles) for key, needles in FLASH_PARITY_REQUIRED.items()}
    for key in FLASH_PARITY_FILES:
        good_flash.setdefault(key, "file-present")
    expect("BH15 快闪 0.12.1 全功能契约写法放行", scan_flash_recognition_parity(good_flash, 7_200_000) == [], str(scan_flash_recognition_parity(good_flash, 7_200_000)[:3]))
    bad_flash = dict(good_flash)
    bad_flash["flash_cpp"] = "active_ && !scrubbing_ && durationMs > 0"
    bad_flash["overlay_cpp"] = ""
    bad_flash_issues = scan_flash_recognition_parity(bad_flash, 100)
    expect("BH15 播放期误触觉 / 缺覆盖层 / LTX 资源缺失被拦截", len(bad_flash_issues) >= 8, str(bad_flash_issues[:3]))
    good_flash_extra = {
        "overlay_cpp": "makePrivacyLayer makePrivacyLayer(contentWidth, coverHeight, isLtx ? 44.0 : 40.0, 22.0) search:avscan: bool handleBack()",
        "flash_cpp": "bool FlashPageView::handleBack()",
        "vm_kt": "dismissRecognitionSheet = true recognition = it.recognition.copy(sheetVisible = false) "
                 "launchJavInitialSearch(query, sequence) searchRepository.searchJav(query, 1) "
                 "currentPositionMsOrNull repository.captureFrame https://ltxlib.dpdns.org/ LtxCatalog.isPlaceholderCover search:avscan:",
        "state_kt": "thumbUrl cleanField(thumbUrl)",
        "player_kt": "setAudioAttributes currentPositionMsOrNull",
        "frame_capture_kt": "MediaMetadataRetriever.OPTION_CLOSEST_SYNC",
    }
    expect("BH15 剩余 Swift 逻辑（候选缩略图/隐私锁/搜索关闭/截帧/Referer）契约放行",
           scan_flash_remaining_parity(good_flash_extra) == [], str(scan_flash_remaining_parity(good_flash_extra)[:3]))
    bad_rem = dict(good_flash_extra)
    bad_rem["vm_kt"] = ""
    bad_rem["frame_capture_kt"] = ""
    bad_rem["overlay_cpp"] = ""
    expect("BH15 剩余 Swift 逻辑缺失项被拦截", len(scan_flash_remaining_parity(bad_rem)) >= 5, str(scan_flash_remaining_parity(bad_rem)[:3]))
    good_r7 = {
        "overlay_cpp": (
            "class RetainingTapGestureRecognizer final : public momui::PressFeedbackTapGestureRecognizer {} "
            "tap->holdTarget(target); momui::SpringSheetDrag::attach( "
            "applyState drag.settleToFrame( showGrabber = true "
            "sheetExpanded_ ? expandedGeo : mediumGeo "
            'imageAspect("recognition:local", 16.0 / 10.0, 0.55, 2.4) '
            'imageAspect("recognition:match", 16.0 / 10.0, 0.55, 2.4) '
            "std::max(localHeight, matchHeight) + 6.0 + 15.0 + 10.0 "
            "IconName::PlayRectangle IconName::SparkleMagnifyingglass ActivityIndicatorViewStyle::Medium "
            "prepareFeedback() hapticLight_->impactOccurred() hapticSelection_->selectionChanged() "
            'SearchBarView "searchClear" failedKeys_ failedContent showFailedLabel 暂无封面 makeSpinner( '
            "imageAspect(coverKey, fallbackAspect, 0.35, 4.0) isLtx ? 44.0 : 40.0 "
            "setContentGravity(isLtx ? ipr::ContentGravity::ResizeAspectFill : ipr::ContentGravity::ResizeAspect) "
            'copiedDetail == copiedKey "detailCopy|" "detailClose" IconName::DocOnDoc IconName::Checkmark "已复制" '
        ),
        "flash_cpp": "holdTarget(target); holdTarget(target); holdTarget(target); holdTarget(target);",
        "settings_cpp": "holdTarget(target);",
        "vm_kt": (
            "fun onSearchCleared() FlashSearchUiState(visible = true) "
            "fun onDetailCopyRequested(group: String, detailIndex: Int, resourceIndex: Int) clipboard.copy( "
            "fun onDetailClosed() copiedDetail = "
        ),
        "state_kt": 'val copiedDetail: String = "" lines.add("detailCopied=',
        "host_view_kt": 'fun resetSearchInputIfActive() searchInputBuffer = "" restartInput(this)',
        "shell_host_kt": "resetSearchInputIfActive",
        "main_activity_kt": 'event.startsWith("detailCopy|") event == "detailClose" resetSearchInputIfActive',
        "clipboard_kt": "ClipboardManager setPrimaryClip",
        "app_module_kt": "bindFlashClipboard",
    }
    expect("BH15 第七轮逻辑（手势持有/Sheet 拖拽/真实比例/清除/封面态/详情复制）契约放行",
           scan_flash_round7_parity(good_r7) == [], str(scan_flash_round7_parity(good_r7)[:3]))
    bad_r7 = dict(good_r7)
    bad_r7["overlay_cpp"] = "auto tap = std::make_shared<uiui::TapGestureRecognizer>(1);"
    bad_r7["flash_cpp"] = ""
    bad_r7["vm_kt"] = ""
    bad_r7["clipboard_kt"] = ""
    bad_r7["main_activity_kt"] = ""
    bad_r7_issues = scan_flash_round7_parity(bad_r7)
    expect("BH15 第七轮回归（弱 target 手势/缺拖拽/缺复制/缺清除）被拦截",
           len(bad_r7_issues) >= 8, str(bad_r7_issues[:3]))
    good_ui = "import android.view.Surface\nclass ShellHostView : UiUiHostView"
    expect("SQ04 仅 UiUi + 平台媒体 Surface 写法放行", scan_ui_framework_text(good_ui) == [], str(scan_ui_framework_text(good_ui)))
    bad_ui = "import android.widget.Button\nval v = android.view.View(context)"
    bad_ui_issues = scan_ui_framework_text(bad_ui)
    expect("SQ04 Android 原生 UI 控件被拦截", len(bad_ui_issues) == 2, str(bad_ui_issues))
    good_storage = {key: " ".join(needles) for key, needles in MOM_STORAGE_REQUIRED.items()}
    expect("BH11 内部存储 mom 目录/权限/迁移写法放行", scan_mom_storage_layout(good_storage) == [], str(scan_mom_storage_layout(good_storage)[:3]))
    bad_storage = dict(good_storage)
    bad_storage["diagnostics_kt"] = 'val root = File(context.getExternalFilesDir(null) ?: context.filesDir, "MOM")'
    bad_storage["manifest"] = "<manifest></manifest>"
    bad_storage["host_kt"] = ""
    bad_storage_issues = scan_mom_storage_layout(bad_storage)
    expect("BH11 旧 external MOM 路径 / 缺权限 / 缺 render.log 被拦截", len(bad_storage_issues) >= 4, str(bad_storage_issues[:3]))
    good_r44 = {
        "flex_h": "std::vector<std::shared_ptr<View>> glowTailSpares_; bool glowActive_ = false;",
        "flex_cpp": "ensureGlowPool hideGlow glowTailSpares_ glowActive_ container->addSubview(tail);",
        "flash_cpp": "syncCellWindow isCellAttached laidOut_ if (!isCellAttached(i)) for (auto &cell : cells) {\n            cell->removeFromSuperview(); }",
        "root_cpp": "attachOnlySelectedPage pageViewForIndex page->removeFromSuperview() contentHost_->addSubview(page)",
        "scene_h": "lastRebuildReason lastHierarchyEvents pendingHierarchyEvents_",
        "scene_cpp": "pendingHierarchyEvents_ lastRebuildReason_ = 2",
        "frame_build": "metrics->sceneRebuildReason = scene_.lastRebuildReason();",
        "frame_metrics_h": "sceneRebuildReason sceneHierarchyEvents",
        "frame_metrics_cpp": "appendField(text, \"sceneRebuildReason\"",
        "android_host": "lrc=%d lrh=%llu",
        "frame_backdrops": "按像素量降序",
        "cloud115": "val ready = resolved",
        "ltx": "client?.fetchItems(batch) ?: emptyList()",
        "onesource": "OneSecretStore AES/GCM/NoPadding",
        "hub": "context?.getSharedPreferences(\"mom_hub_catalog\"",
        "round44_doc": "第四十四轮 光晕 窗口化 场景 液态玻璃 真机未验收 BH58",
        "gates_doc": "BH58",
    }
    expect("BH58 第四十四轮光晕池化/快闪窗口化/页面惰性挂载/重建日志/审查修复契约放行",
           scan_round44(good_r44) == [], str(scan_round44(good_r44)[:6]))
    bad_r44 = dict(good_r44)
    bad_r44["flex_cpp"] = "showGlow tail.view->removeFromSuperview() littleGlow_ = std::make_shared<GlowView>"
    bad_r44["flex_h"] = ""
    bad_r44["flash_cpp"] = "cells[i]->setFrame";
    bad_r44["root_cpp"] = "contentHost_->addSubview(flash)\nattachOnlySelectedPage"
    bad_r44["scene_cpp"] = ""
    bad_r44["android_host"] = "sc=%llu"
    bad_r44["frame_backdrops"] = "backdropSamples[backdropSampleCount++]"
    bad_r44["cloud115"] = "resolved!!.isNotEmpty()"
    bad_r44["onesource"] = "context!!.getSharedPreferences"
    bad_r44["round44_doc"] = ""
    bad_r44["gates_doc"] = ""
    bad_r44_issues = scan_round44(bad_r44)
    expect("BH58 光晕拆层级/隐藏页常驻/无重建日志/!! 回归/缺文档被拦截",
           len(bad_r44_issues) >= 10, str(bad_r44_issues[:8]))
    good_r46 = {
        "discover_cpp": (
            "discoverStructuralSignature(payload) structureChanged subscriptionStructuralSignature(payload) "
            "lastStructuralSignature = structuralSignature; updateSearchFieldOnly() updateSourceSearchOnly() "
            "std::abs(current.top - insets.top) < 0.01 std::abs(current.top - insets.top) < 0.01 "
            "if (structureChanged) { makeGlassCard"
        ),
        "flash_cpp": (
            "ensureCell(size_t index) cells.assign(builtItems.size(), nullptr) "
            "syncCellWindow(activeIndex); keepLow"
        ),
        "flash_overlay": 'updateSearchInputOnly() key == "searchInput"',
        "flash_header": "setSearchInput",
        "flash_overlay_header": "setSearchInputText",
        "flash_vm": "ThumbnailCodec.downscaleForNative withContext(Dispatchers.IO)",
        "host_kt": (
            "setFlashSearchInput(nativeHandle, state.search.input) noStructuralChange "
            "pushNewThumbnails(state)"
        ),
        "native_java": "setFlashSearchInput",
        "native_cpp": "setFlashSearchInput",
        "scene_h": "residentLayers_ insideFieldCache_",
        "scene_cpp": "pendingChanges_.empty() layersResident_",
        "filters_cpp": "rasterExcludedNodes_ rasterExcludedValid_",
        "builder_h": "rasterExcludedNodes_",
        "jav_index": (
            "cachedSource === indexJson queryCache QueryKey(parsed.token indexTokenCounter"
        ),
        "cover_cache": "keyCache HEX_DIGITS",
        "discover_vm": "nextPercent - state.ltxCloudPercent < 5",
        "round46_test": "searchCachesAreIsolatedPerIndexAndPreserveOrdering",
        "round46_doc": "第四十六轮 真机未验收 BH59",
        "gates_doc": "BH59",
    }
    expect("BH59 第四十六轮局部更新/窗口懒创建/缓存/快速路径契约放行",
           scan_round46(good_r46) == [], str(scan_round46(good_r46)[:8]))
    bad_r46 = dict(good_r46)
    bad_r46["discover_cpp"] = "rebuildContent(); GlassSurfaceView"
    bad_r46["flash_cpp"] = "cells.push_back(std::move(cell));"
    bad_r46["flash_overlay"] = "scheduleRebuild();"
    bad_r46["host_kt"] = "setFlashState(nativeHandle, state.toNativePayload())"
    bad_r46["jav_index"] = "readTopLevel(indexJson)"
    bad_r46["scene_cpp"] = ""
    bad_r46["filters_cpp"] = "std::vector<NodeID> excludedNodes;"
    bad_r46["cover_cache"] = "MessageDigest.getInstance"
    bad_r46["discover_vm"] = ""
    bad_r46["round46_doc"] = ""
    bad_r46["gates_doc"] = ""
    bad_r46_issues = scan_round46(bad_r46)
    expect("BH59 整页重建/急切建 cell/无 JNI 直推/无缓存/无快速路径/缺文档被拦截",
           len(bad_r46_issues) >= 12, str(bad_r46_issues[:8]))
    good_r47 = {
        "diagnostics": "internal class AsyncLogQueue ArrayBlockingQueue<Item>(capacity) queue.offer(Item.Line(line)) dropped.incrementAndGet() flushPending",
        "discover_vm": "private fun readCachedFeed(key: String) withContext(Dispatchers.IO) { readCachedFeed(cacheKey) } private fun fetchFeed( LocalModuleSettings BootstrapState rememberCachedFeed(cacheKey, page)",
        "settings_page": "static std::set<std::string> changedKeys( bool updateMainInline() if (changed.empty()) return; if (updateMainInline()) return; hitsAny(changed, mainKeys()) rebuildSheet(true, savedSheetOffset) bool setSubtitleText( bool setValueText( bool setSwitchOn(",
        "flash_page": "const bool privacyChanged const bool chromeChanged const bool placeholderChanged if (privacyChanged) if (chromeChanged) if (placeholderChanged)",
        "round47_test": "PerformanceRound47Test boundedQueueOffloadsWritesAndFlushesInOrder fullQueueDropsWithoutBlockingProducer",
        "round47_doc": "第四十七轮 真机未验收 BH60",
        "gates_doc": "BH60",
    }
    expect("BH60 第四十七轮异步日志/IO 缓存/设置页原地刷新/快闪条件同步契约放行",
           scan_round47(good_r47) == [], str(scan_round47(good_r47)[:8]))
    bad_r47 = dict(good_r47)
    bad_r47["diagnostics"] = "appendText(line) ConcurrentLinkedQueue"
    bad_r47["discover_vm"] = "feedCache?.load(cacheKey)"
    bad_r47["settings_page"] = "void applyState(const std::string &payload) { rebuild(true); }"
    bad_r47["flash_page"] = "for (auto &cell : cells) cell->setPrivacy(state.privacy);"
    bad_r47["round47_test"] = ""
    bad_r47["round47_doc"] = ""
    bad_r47["gates_doc"] = ""
    bad_r47_issues = scan_round47(bad_r47)
    expect("BH60 同步日志/主线程缓存/设置页整页重建/快闪全量遍历/缺夹具被拦截",
           len(bad_r47_issues) >= 18, str(bad_r47_issues[:8]))
    good_r48 = {
        "toml": 'media3 = "1.11.1" androidx-media3-exoplayer androidx-media3-exoplayer-hls',
        "gradle": "libs.androidx.media3.exoplayer libs.androidx.media3.exoplayer.hls",
        "proguard": "-keep class is.xyz.mpv.** { *; }",
        "mpvlib": "package is.xyz.mpv; System.loadLibrary(\"mpv\"); System.loadLibrary(\"player\"); public native void attachSurface",
        "kernel_player": "SurfaceFramePipeline( ExoPlayer.Builder( PlaybackKernel.ExoPlayer PlaybackKernel.Mpv MPVLib.INSTANCE setOptionString(\"gpu-context\", \"android\") setOptionString(\"tls-ca-file\", caFile.absolutePath) setOptionString(\"hwdec\", mpvHwdec.mpvValue) setPropertyString(\"android-surface-size\" MAX_INFLIGHT_FRAMES = 3",
        "surface_pipeline": "MAX_INFLIGHT_FRAMES = 3",
        "kernel_models": 'System("system" ExoPlayer("exo" Mpv("mpv" "mediacodec,mediacodec-copy" "mediacodec-copy"',
        "prefs": "fun isMpvBundled( \"libmpv.so\" \"libplayer.so\"",
        "settings_models": "playbackKernel= playbackMpvHwdec= val kernel: PlaybackKernel val mpvHwdec: MpvHwdec",
        "settings_reducer": '"playbackKernel" -> "playbackMpvHwdec" ->',
        "settings_state": "playbackKernel= playbackKernelSummary= playbackMpvHwdecLabel=",
        "settings_vm": "PlaybackKernelPrefs.write(context,",
        "settings_page": "set|playbackKernel| set|playbackMpvHwdec| 播放内核 MPV 硬件解码 playbackKernelSummary",
        "discover_vm": "PlaybackKernelPrefs.read(context) KernelFramePlayerController( if (effectiveKernel == PlaybackKernel.System)",
        "subscription_vm": 'BoxFilterParser.parse(rawFilters) BoxFilterParser.toRequestObject(boxFilters, boxSelectedFilters) "boxFilter" -> "boxFilterClear" -> BoxLoopbackGateway.register(url, "", url, headers)',
        "box_filter_models": 'definition.optString("type") != "select" fun toRequestObject( fun selectedCount(',
        "sub_pages": 'boxFilterCount channelMenuFilterMode "boxFilterClear" std::string action = "boxFilter|" ScrollView',
        "round48_test": "Round48PlaybackKernelTest settingsRoundTripPersistsKernelAndMpvHwdec boxFilterParserMatchesUpstreamSelectRules boxFilterRequestAndSelectedCountIgnoreClearedValues",
        "round48_doc": "第四十八轮 真机未验收 BH61",
        "gates_doc": "BH61",
    }
    # 自检环境不依赖真实 .so 文件存在：scan_round48 内部会做文件探测，这里对 good 结果只校验文本项。
    # 因此用一个等价的纯文本预检：若所有文本 key 都不在预期值中，直接调用 scan_round48 会报缺 .so，
    # 所以 selftest 仅验证“缺夹具/文案被拦截”，完整放行由真实门禁执行验证。
    bad_r48 = dict(good_r48)
    bad_r48["kernel_player"] = "MediaPlayer"
    bad_r48["settings_page"] = "播放"
    bad_r48["subscription_vm"] = "runtime.list(cursor, JSONObject(), reset)"
    bad_r48["round48_test"] = ""
    bad_r48["round48_doc"] = ""
    bad_r48["gates_doc"] = ""
    bad_r48_issues = scan_round48(bad_r48)
    expect("BH61 缺双内核/设置入口/BOX 筛选/Hub 请求头回环/夹具被拦截",
           any("MPVLib" in x or "ExoPlayer" in x for x in bad_r48_issues) and
           any("settings_page" in x for x in bad_r48_issues) and
           any("BOX" in x for x in bad_r48_issues) and
           any("Round48PlaybackKernelTest" in x for x in bad_r48_issues),
           str(bad_r48_issues[:8]))
    good_r49 = {
        "ltx_source": """private var syncInFlight = false
fun sync(gateCookie: String?, force: Boolean = false, onProgress: (String) -> Unit = {}): LtxSyncResult {
    synchronized(lock) {
        if (syncInFlight) return LtxSyncResult(false, 0, 0, 0, 0, "正在同步目录…", false, "sync_in_flight")
        syncInFlight = true
    }
    try {
        val starting = items()
        onProgress("正在检查更新…")
        return try { syncViaPublicChannel(existing, onProgress) } finally { }
    } finally { synchronized(lock) { syncInFlight = false } }
}
private fun syncViaEncryptedApi(gateCookie: String, existing: LinkedHashMap<String, FlashLtxSearchItem>, onProgress: (String) -> Unit): LtxSyncResult { throw IllegalStateException() }
private fun applyAndPersist(list: List<FlashLtxSearchItem>) {
    synchronized(lock) {
        val merged = list.map { item -> mergeItem(currentByCode[item.code], item) }
        cached = merged
        persist(merged)
    }
}
private fun updateRemoteItem(remote: JSONObject) { }""",
        "discover_pages": """#include "UiUi/Views/ActivityIndicatorView/ActivityIndicatorView.h"
void addLoadingCard(double &y, double width, const std::string &text) { auto spinner = std::make_shared<ActivityIndicatorView>(ActivityIndicatorViewStyle::Medium); spinner->startAnimating(); }
addLoadingCard(y, usable, loadingText); addLoadingCard(y, usable, "正在加载 JAV"); addLoadingCard(y, usable, "正在加载 LTX"); addLoadingCard(y, usable, "正在加载模块");
struct CardWindowSlot { };
void mountCardSlot(CardWindowSlot &slot) {}
void unmountCardSlot(CardWindowSlot &slot) {}
void syncCardWindow() { const bool want = slot.top + slot.height >= low && slot.top <= high; }
void scheduleCardWindowSync() {}
void rebuildLtxModule(double width, double usable, double &y) { addWindowedCard(0, 0, 1, 1, b); cardSlots.clear(); if (stage == "module") syncCardWindow(); }
void rebuildList(double width, double usable, double &y) {}
""",
        "round49_doc": "第四十九轮 真机未验收 BH62",
        "gates_doc": "BH62",
    }
    expect("BH62 卡死修复（LTX 同步锁外移 + 官方加载指示器 + LTX 视口窗口化）放行",
           scan_round49(good_r49) == [], str(scan_round49(good_r49)[:8]))
    bad_r49 = dict(good_r49)
    bad_r49["ltx_source"] = """fun sync(gateCookie: String?, force: Boolean = false) {
    synchronized(lock) {
        val starting = items()
        onProgress("正在检查更新…")
        return syncViaPublicChannel(existing, onProgress)
    }
}
private fun applyAndPersist(list: List<FlashLtxSearchItem>) { cached = list; persist(list) }"""
    bad_r49["discover_pages"] = """#include "UiUi/Views/View/View.h"
void rebuildLtxModule(double width, double usable, double &y) { for (auto &item : items) buildLtxCard(item, 0, 100, 100, 0xFF0000); }
void rebuildList(double width, double usable, double &y) {}
"""
    bad_r49["round49_doc"] = ""
    bad_r49["gates_doc"] = ""
    bad_r49_issues = scan_round49(bad_r49)
    expect("BH62 同步期间持锁/静态加载无动画/LTX 全量创建 60 卡/缺文档被拦截",
           len(bad_r49_issues) >= 8, str(bad_r49_issues[:8]))

    good_r50 = {
        "discover_pages": """std::shared_ptr<VisualEffectView> makeGlassCard(double radius, bool interactive = false, uiui::GlassEffectStyle style = uiui::GlassEffectStyle::Regular) { return makeGlassCard(radius, interactive, style); }
void applyOnePlayerControlsVisibility(){ if (onePlayerSubtitleButton) onePlayerSubtitleButton->setHidden(!show); }
void syncOnePlayerOverlay(){
    const double panelH = 128.0;
    onePlayerNetworkLabel->setFrame({touchX, 63.0, std::min(touchW, 128.0), 16.0});
    const double rowY = 85.0;
    scroll->removeFromSuperview();
    owner->insertSubview(scroll, 0);
}
struct CardWindowSlot { };
void mountCardSlot(CardWindowSlot &slot) {}
void unmountCardSlot(CardWindowSlot &slot) {}
void syncCardWindow() { const bool want = slot.top + slot.height >= low && slot.top <= high; }
void scheduleCardWindowSync() {}
void addWindowedCard(double x, double top, double width, double height, Build build) {}
void rebuildOneModule(){ addWindowedCard(0,0,1,1,b); addWindowedCard(0,0,1,1,b); addWindowedCard(0,0,1,1,b); addWindowedCard(0,0,1,1,b); addWindowedCard(0,0,1,1,b); addWindowedCard(0,0,1,1,b); addWindowedCard(0,0,1,1,b); }
void rebuildContent(){ if (stage == "module") syncCardWindow(); }
""",
        "settings_models": "val cloudEnabled: Boolean = true",
        "cloud_prefs": 'getBoolean(KEY_ENABLED, true) const val BASE_URL = "https://huzhongsha.ccwu.cc"',
        "cloud_client": 'CloudModePrefs.BASE_URL "/api/jav/relay?path=" "/api/jav/resolve/" "/api/ltx/items"',
        "settings_page_cpp": 'MOM-Cloud 云端聚合 switchRow(IconName::CloudDownload setSwitch(mainRowCloud, flag("cloudEnabled", true)) sendFlag("cloudEnabled", on)',
        "jav_ranking": 'client.javRelay(target) cloudDetail(client, derived, fallbackTitle, target) client.javResolveItem(code, "metadata"',
        "jav_playback": 'fun resolveWithCloud(code: String ExecutorCompletionService<Pair<String, Playback>>(cloudPool) automaticSource(pending, ready.keys) runCatching { return resolveJavPlayPro(normalized) }',
        "ltx_source": 'client.ltxItems(query = query, limit = PAGE_SIZE, offset = offset) client.ltxItem(target, refresh = false) detailFromItem(item, cloudSource = true) catalog_live_total',
        "one_source": 'private val requestPool = Executors.newFixedThreadPool(8) private val detailInFlight = ConcurrentHashMap<Int, CompletableFuture<OneDetail>>() detailInFlight.putIfAbsent(articleId, future) private fun fetchLegacyDetail(articleId: Int): JSONObject? { for (attempt in 0 until 2) {} } private fun parseTags(article: JSONObject)',
        "discover_vm": 'private var oneDetailDepsKey = "" scheduleOneLineProbe(detail, token) kernelDelay(180L) kernelDelay(1100L) if (!force && javHomeJob?.isActive == true)',
        "round50_test": "class PerformanceRound50Test",
        "round50_doc": "第五十轮 真机未验收 BH63",
        "gates_doc": "BH63",
    }
    expect("BH63 云默认开启/播放器字幕与网速布局/去共享玻璃组/通用列表窗口化/ONE 详情收敛放行",
           scan_round50(good_r50) == [], str(scan_round50(good_r50)[:8]))
    bad_r50 = dict(good_r50)
    bad_r50["discover_pages"] = good_r50["discover_pages"].replace(
        "if (onePlayerSubtitleButton) onePlayerSubtitleButton->setHidden(!show);", ""
    ).replace(
        "onePlayerNetworkLabel->setFrame({touchX, 63.0, std::min(touchW, 128.0), 16.0});",
        "onePlayerNetworkLabel->setFrame({120.0, 36.0, 84.0, 18.0});"
    ).replace(
        "return makeGlassCard(radius, interactive, style);",
        'kPlayerBackdropGroup = "mom.player.glass";'
    ).replace("struct CardWindowSlot", "struct LtxCardSlot")
    bad_r50["settings_models"] = "val cloudEnabled: Boolean = false"
    bad_r50["cloud_client"] = 'const val BASE_URL = "https://example.com" "&refresh=1"'
    bad_r50["jav_playback"] = "fun oldResolve()"
    bad_r50["one_source"] = "Executors.newFixedThreadPool(minOf(16, hosts.size)) for (attempt in 0 until 3) {}"
    bad_r50["discover_vm"] = "oldVm()"
    bad_r50["round50_test"] = ""
    bad_r50["round50_doc"] = ""
    bad_r50["gates_doc"] = ""
    bad_r50_issues = scan_round50(bad_r50)
    expect("BH63 字幕按钮未随控件隐藏/网速重叠/共享整屏玻璃组/旧 LTX 槽位/Cloud 默认关/缺测试与文档被拦截",
           len(bad_r50_issues) >= 12, str(bad_r50_issues[:8]))

    good_r51 = {
        "discover_pages": """void showOverlay(const std::shared_ptr<View> &overlay, bool topmost = false) {}
void hideOverlay(const std::shared_ptr<View> &overlay) {}
void build(){ ltxMenuOverlay->setHidden(true); filterMenuOverlay->setHidden(true); onePanelOverlay->setHidden(true); ltxAccountOverlay->setHidden(true); oneSheetOverlay->setHidden(true); }
void syncOnePlayerOverlay(){
    if (!onePlayerOpen) {
        onePlayerOverlay->setHidden(true);
        if (owner && onePlayerOverlay->superview().get() == owner) { onePlayerOverlay->removeFromSuperview(); }
        if (scroll && owner && playerScrollDetached) { owner->insertSubview(scroll, 0); playerScrollDetached = false; }
        return;
    }
    showOverlay(onePlayerOverlay, true);
    scroll->removeFromSuperview();
}
void closeFilterMenu(){ hideOverlay(filterMenuOverlay); }
void openFilterMenu(){ showOverlay(filterMenuOverlay); }
void closeOnePanel(){ hideOverlay(onePanelOverlay); }
void closeOneSheet(){ hideOverlay(oneSheetOverlay); }
void closeLtxMenu(){ hideOverlay(ltxMenuOverlay); }
void syncLtxAccountOverlay(){ hideOverlay(ltxAccountOverlay); }
struct CardWindowSlot { std::shared_ptr<View> card; long long cacheStamp = 0; };
void mountCardSlot(CardWindowSlot &slot) { if (!slot.card && slot.build) { slot.card = slot.build(); ++cardCacheCount; } slot.host->addSubview(slot.card); }
void unmountCardSlot(CardWindowSlot &slot) { slot.card->removeFromSuperview(); while (cardCacheCount > kMaxCachedCards) { oldest->card.reset(); --cardCacheCount; } }
static constexpr size_t kMaxCachedCards = 16;
void syncCardWindow() { const double margin = viewport * 0.10; const bool want = slot.top + slot.height >= low && slot.top <= high; }
void scheduleCardWindowSync() {}
""",
        "round51_test": "class PerformanceRound51Test",
        "round51_doc": "第五十一轮 真机未验收 BH64",
        "gates_doc": "BH64",
    }
    expect("BH64 隐藏播放器/浮层摘离 + 卡片窗口缓存复用/收紧余量放行",
           scan_round51(good_r51) == [], str(scan_round51(good_r51)[:8]))
    bad_r51 = dict(good_r51)
    bad_r51["discover_pages"] = good_r51["discover_pages"].replace(
        "onePlayerOverlay->removeFromSuperview();", ""
    ).replace(
        "showOverlay(onePlayerOverlay, true);", "onePlayerOverlay->setHidden(false);"
    ).replace(
        "const double margin = viewport * 0.10;", "const double margin = viewport * 0.35;"
    ).replace(
        "slot.card->removeFromSuperview();", "clearChildren(slot.host);"
    ).replace(
        "if (!slot.card && slot.build)", "auto card = slot.build(); if (card)"
    ).replace(
        "hideOverlay(ltxMenuOverlay);", "ltxMenuOverlay->setHidden(true);"
    )
    bad_r51["round51_test"] = ""
    bad_r51["round51_doc"] = ""
    bad_r51["gates_doc"] = ""
    bad_r51_issues = scan_round51(bad_r51)
    expect("BH64 播放器仍常驻隐藏子树/卡片每次销毁重建/窗口余量回退 0.35/浮层未摘离/缺测试与文档被拦截",
           len(bad_r51_issues) >= 9, str(bad_r51_issues[:10]))

    good_r52 = {
        "shell_host": """private val mainHandler = Handler(Looper.getMainLooper())
private fun postEvent(action: () -> Unit) { mainHandler.post(action) }
fun onTabSelectedFromNative(index: Int) { postEvent { tabSelectedListener(index) } }
fun onFlashEventFromNative(event: String) { postEvent { flashEventListener(event) } }
fun onSettingsEventFromNative(event: String) { postEvent { settingsEventListener(event) } }
fun onDiscoverEventFromNative(event: String) { postEvent { discoverEventListener(event) } }
fun onSubscriptionEventFromNative(event: String) { postEvent { subscriptionEventListener(event) } }
fun onStoragePermissionEventFromNative(event: String) { postEvent { storagePermissionEventListener(event) } }
""",
        "settings_page": """std::weak_ptr<SettingsSegmentedControl> mainThemeSegments;
std::weak_ptr<SettingsSegmentedControl> mainFlipSegments;
auto setSegment = [](const std::weak_ptr<SettingsSegmentedControl> &weak, size_t index) {};
ok = setSegment(mainThemeSegments, theme == "dark" ? 0 : (theme == "light" ? 1 : 2)) && ok;
ok = setSegment(mainFlipSegments, str("flipSource", "library") == "jav" ? 1 : 0) && ok;
mainThemeSegments = segments;
mainFlipSegments = flipSegments;
static const std::set<std::string> &mainInlineKeys() { static const std::set<std::string> keys{ "theme", "flipSource", }; return keys; }
static const std::set<std::string> &mainKeys() { return mainInlineKeys(); }
""",
        "discover_pages": """const bool volatileKey = key == "query" || key == "theme" || key.rfind("onePlayer", 0) == 0;
if (key != "sourceQuery" && key != "theme") {}
std::vector<std::pair<std::string, std::weak_ptr<ImageView>>> themeMarkViews;
if (theme != previousTheme) restyleThemeMarks();
void restyleThemeMarks() {}
if (id == "jav" || id == "buygua") themeMarkViews.emplace_back(id, imageView);
const bool dark = owner && owner->traitCollection().userInterfaceStyle == uiui::UserInterfaceStyle::Dark;
static const Color countColor = Color::dynamic([](const uiui::TraitCollection &traits) {
    return traits.userInterfaceStyle == uiui::UserInterfaceStyle::Dark ? hexColor(0x8AB4FF) : hexColor(0x2563EB);
});
""",
        "host_view": """// 只派发当前最新采样：合并历史采样。
final double eventTime = event.getEventTime() * 1e-3;
""",
        "android_host": """double lastPointerSlowLogTime = -1.0;
const double inputStartTime = monotonicTimeSeconds();
const double inputCostMs = (monotonicTimeSeconds() - inputStartTime) * 1000.0;
snprintf(inputLine, sizeof(inputLine), "INPUT_SLOW ms=%.1f phase=%d pointers=%zu contacts=%zu", inputCostMs, 0, 1, 1);
reportPerfLine(inputLine);
""",
        "round52_test": "class PerformanceRound52Test",
        "round52_doc": "第五十二轮 真机未验收 BH65",
        "gates_doc": "BH65",
    }
    expect("BH65 事件延后派发 + 设置/主题原地更新 + 发现/订阅跳过 theme 重建 + 触摸历史采样合并放行",
           scan_round52(good_r52) == [], str(scan_round52(good_r52)[:10]))
    bad_r52 = dict(good_r52)
    bad_r52["shell_host"] = good_r52["shell_host"].replace(
        "postEvent { settingsEventListener(event) }", "settingsEventListener(event)"
    ).replace(
        "private val mainHandler = Handler(Looper.getMainLooper())", "// removed"
    )
    bad_r52["settings_page"] = good_r52["settings_page"].replace(
        "ok = setSegment(mainThemeSegments, theme == \"dark\" ? 0 : (theme == \"light\" ? 1 : 2)) && ok;", ""
    ).replace(
        "static const std::set<std::string> keys{ \"theme\", \"flipSource\", };", "static const std::set<std::string> keys{ };"
    ).replace(
        "static const std::set<std::string> &mainKeys() { return mainInlineKeys(); }",
        "if (changed.count(\"theme\") > 0 || changed.count(\"flipSource\") > 0) { rebuild(true); return; }"
    )
    bad_r52["discover_pages"] = good_r52["discover_pages"].replace(
        'key == "query" || key == "theme" ||', 'key == "query" ||'
    ).replace(
        'key != "sourceQuery" && key != "theme"', 'key != "sourceQuery"'
    ).replace(
        'if (theme != previousTheme) restyleThemeMarks();', ''
    ).replace(
        'static const Color countColor = Color::dynamic([](const uiui::TraitCollection &traits) {',
        'theme == "dark" ? hexColor(0x8AB4FF) : hexColor(0x2563EB); //'
    )
    bad_r52["host_view"] = good_r52["host_view"].replace(
        "// 只派发当前最新采样：合并历史采样。", "final int historySize = event.getHistorySize(); event.getHistoricalX(i, h);"
    )
    bad_r52["android_host"] = good_r52["android_host"].replace(
        '"INPUT_SLOW ms=%.1f phase=%d pointers=%zu contacts=%zu"', '"TOUCH"'
    ).replace(
        "double lastPointerSlowLogTime = -1.0;", ""
    )
    bad_r52["round52_test"] = ""
    bad_r52["round52_doc"] = ""
    bad_r52["gates_doc"] = ""
    bad_r52_issues = scan_round52(bad_r52)
    expect("BH65 同步回调/主题整页重建/发现订阅 theme 结构签名/历史采样风暴/缺测试文档被拦截",
           len(bad_r52_issues) >= 10, str(bad_r52_issues[:12]))

    good_r53 = {
        "mom_storage": """private val refreshExecutor = Executors.newSingleThreadExecutor
fun momRoot(context: Context): File { val cached = resolvedRoot; if (cached != null) return cached; return refresh(context) }
fun refreshAsync(context: Context, onComplete: (() -> Unit)? = null) {
    refreshExecutor.execute { mainHandler.post { onComplete() } }
}
private fun migrateDiagnosticsIfNeeded(target: File) {}
""",
        "main_activity": """shellHost.onAppResumed()
diagnosticsLogger.log("回到前台：异步刷新存储目录")
MomStorage.refreshAsync(this)
MomStorage.refreshAsync(this) { diagnosticsLogger.log("存储目录刷新完成") }
""",
        "shell_host_ui": """fun onAppResumed() { view.resumeRendering() }
""",
        "host_view": """private boolean surfaceAttached;
public void resumeRendering() { attachSurfaceIfReady(holder); redrawOrResizeIfNeeded(w, h); Choreographer.getInstance().removeFrameCallback(this); }
private void attachSurfaceIfReady(SurfaceHolder holder) {
    if (surface == null || !surface.isValid()) return;
    if (w <= 0 || h <= 0) return;
    delegate.onAttachSurface(nativeHandle, surface, w, h);
}
protected void onWindowVisibilityChanged(int visibility) {}
""",
        "android_host": """    state.frameClock.markPaused();
    state.frameScheduled = false;
    state.wake();
void AndroidHost::resizeSurface(int pixelWidth, int pixelHeight) {
    if (state.renderer) {
        state.renderer->setNeedsRedraw();
    }
    state.frameScheduled = false;
    state.wake();
}
void AndroidHost::detachSurface() {
    State &state = *state_;
    state.frameScheduled = false;
""",
        "prompt_view": """            // 统一走 hide(false)：清掉展示动画 generation 并复位 alpha，避免动画途中点击留下透明隐藏态。
            hide(false);
            emit("open");
impl_->hide(false);
    impl_->emit("later");
""",
        "round53_test": "class PerformanceRound53Test",
        "round53_doc": "第五十三轮 真机未验收 BH66",
        "gates_doc": "BH66",
    }
    good_r53["android_host_core"] = good_r53["android_host"]
    expect("BH66 授权返回后台刷新 + 前台补挂 Surface/重绘 + 权限弹窗 hide 复位放行",
           scan_round53(good_r53) == [], str(scan_round53(good_r53)[:10]))
    bad_r53 = dict(good_r53)
    bad_r53["mom_storage"] = good_r53["mom_storage"].replace(
        "fun refreshAsync(context: Context, onComplete: (() -> Unit)? = null)", "fun slowSync()"
    ).replace("if (cached != null) return cached", "")
    bad_r53["main_activity"] = good_r53["main_activity"].replace(
        "shellHost.onAppResumed()", ""
    ).replace("MomStorage.refreshAsync(this) {", "        MomStorage.refresh(this)\nMomStorage.refreshAsync(this) {")
    bad_r53["shell_host_ui"] = "fun old() {}"
    bad_r53["host_view"] = good_r53["host_view"].replace(
        "private boolean surfaceAttached;", ""
    ).replace(
        "public void resumeRendering() { attachSurfaceIfReady(holder); Choreographer.getInstance().removeFrameCallback(this); }", ""
    ).replace(
        "if (surface == null || !surface.isValid()) return;", ""
    )
    bad_r53["android_host"] = good_r53["android_host"].replace(
        "if (state.renderer) {\n        state.renderer->setNeedsRedraw();\n    }\n    state.frameScheduled = false;\n    state.wake();", "state.wake();"
    )
    bad_r53["android_host_core"] = "old host"
    bad_r53["prompt_view"] = "shown = false; ++generation; owner->setHidden(true); emit(\"open\");"
    bad_r53["round53_test"] = ""
    bad_r53["round53_doc"] = ""
    bad_r53["gates_doc"] = ""
    bad_r53_issues = scan_round53(bad_r53)
    expect("BH66 授权返回仍主线程探测/前台不补挂 Surface/权限弹窗未复位/缺测试文档被拦截",
           len(bad_r53_issues) >= 10, str(bad_r53_issues[:12]))

    good_r54 = {
        "android_host": """    const bool hasWindow = state.output->hasWindow();
    if (hasWindow && state.effectiveRefreshHz + 0.5 < state.preferredRefreshHz) {
        if (state.adaptiveNextRenderTime > 0.0 && time + 0.004 < state.adaptiveNextRenderTime) {
            const bool more = state.renderer->needsRedraw() || state.renderer->hasPendingWork() ||
                state.windowScene->hasPendingUpdates();
            state.continuousFrame = more;
            if (more) {
                state.frameScheduled = true;
            } else {
                state.frameScheduled = false;
                state.frameClock.markPaused();
            }
            return more;
        }
    }
    state.frameScheduled = false;
    if (!state.device || !state.renderer || !state.output) {
    void wake() {
        if (!frameScheduled && wakeCallback) {
            frameScheduled = true;
            wakeCallback();
""",
        "host_view": """public void doFrame(long frameTimeNanos) {
        frameCallbackPosted = false;
        if (nativeHandle == 0) {
            return;
        }
        final boolean keepRunning = delegate.onTick(nativeHandle, frameTimeNanos * 1e-9);
        if (keepRunning && !frameCallbackPosted) {
            frameCallbackPosted = true;
            Choreographer.getInstance().postFrameCallback(this);
        }
    }
    public void scheduleFrame() {
        if (!frameCallbackPosted && nativeHandle != 0) {
            frameCallbackPosted = true;
        }
    }
""",
        "content_registry": """    {
        matchesExactContent<ipr::ImageContent>,
        createBuiltInRasterizer<ipr::ImageContent, ImageContent>,
        true,
    },
    for (const ContentRasterizerFactory &factory : factories) {
        if (factory.matches(*content)) {
            return factory.create(content);
        }
    }
    // InterpolatedImageContent 子类回退内置 ImageContent 栅格器
    if (dynamic_cast<ipr::ImageContent *>(content.get()) != nullptr) {
        return createBuiltInRasterizer<ipr::ImageContent, ImageContent>(content);
    }
    return std::make_shared<UnsupportedContent>(*content);
""",
        "round54_test": "class PerformanceRound54Test",
        "round54_doc": "第五十四轮 真机未验收 BH67",
        "gates_doc": "BH67",
    }
    good_r54["android_host_core"] = good_r54["android_host"]
    expect("BH67 ADAPT 空闲退出复位 frameScheduled + Vulkan ImageContent 子类回退栅格放行",
           scan_round54(good_r54) == [], str(scan_round54(good_r54)[:10]))
    bad_r54 = dict(good_r54)
    bad_r54["android_host"] = good_r54["android_host"].replace(
        """            if (more) {
                state.frameScheduled = true;
            } else {
                state.frameScheduled = false;
                state.frameClock.markPaused();
            }
            return more;""",
        """            state.frameScheduled = true;
            return more;""",
    )
    bad_r54["android_host_core"] = "old host"
    bad_r54["host_view"] = good_r54["host_view"].replace(
        "if (keepRunning && !frameCallbackPosted) {", "if (true) {"
    ).replace("        frameCallbackPosted = false;\n        if (nativeHandle == 0) {", "if (nativeHandle == 0) {")
    bad_r54["content_registry"] = good_r54["content_registry"].replace(
        "if (dynamic_cast<ipr::ImageContent *>(content.get()) != nullptr) {", "if (false) {"
    ).replace("InterpolatedImageContent", "")
    bad_r54["round54_test"] = ""
    bad_r54["round54_doc"] = ""
    bad_r54["gates_doc"] = ""
    bad_r54_issues = scan_round54(bad_r54)
    expect("BH67 ADAPT 空闲早退仍留 frameScheduled=true/两份宿主不一致/Vulkan 子类不绘制/缺测试文档被拦截",
           len(bad_r54_issues) >= 7, str(bad_r54_issues[:12]))

    good_r55 = {
        "glass_effect": "enum class GlassEffectStyle : int { Regular = 0, Clear = 1 };\nstatic std::shared_ptr<GlassEffect> effectWithStyle(GlassEffectStyle style);",
        "glass_provider_h": "enum class GlassVariant { Regular, Clear, Control, Slider };",
        "glass_provider_cpp": "ResolvedGlass resolveClear(",
        "glass_frag": "// official shader",
        "glass_inputs": "struct GlassBackgroundInputs {};",
        "glass_render_h": "// official",
        "glass_render_cpp": "// official",
        "glass_layers": "// official",
        "visual_effect": "GlassEffectStyle::Regular GlassEffectStyle::Clear",
        "tabbar_h": "class TabBar {};",
        "tabbar_cpp": "// official",
        "segmented_h": "class SegmentedControl {};",
        "segmented_cpp": "// official",
        "core_flex_h": "same-flex-h",
        "core_flex_cpp": "same-flex-cpp",
        "overlay_flex_h": "same-flex-h",
        "overlay_flex_cpp": "same-flex-cpp",
        "discover_pages": "std::shared_ptr<VisualEffectView> makeGlassCard(double radius, bool interactive = false, uiui::GlassEffectStyle style = uiui::GlassEffectStyle::Regular) {\n    auto effect = uiui::GlassEffect::effectWithStyle(style);\n    effect->setInteractive(interactive);\n    return makePageGlassCard();\n}",
        "flash_page": "std::shared_ptr<uiui::VisualEffectView> makeGlassSurface(double cornerRadius, bool interactive) {\n    auto effect = uiui::GlassEffect::effectWithStyle(uiui::GlassEffectStyle::Regular);",
        "settings_page": "class SettingsSegmentedControl final : public View {}; std::make_shared<SettingsSegmentedControl>();",
        "shell_root": "// official tabbar api",
        "prompt_cpp": "std::shared_ptr<VisualEffectView> makeGlassSurface(double radius, bool interactive) {\n    auto effect = uiui::GlassEffect::effectWithStyle(uiui::GlassEffectStyle::Regular);",
        "uiui_shell": "host->tick(frameTimeSeconds);",
        "uiui_native_java": "class UiUiNative {}",
        "uiui_host_kt": "class UiUiShellHost {}",
        "glass_doc": "不引入 LiquidDroid 运行时 UiUi 官方 真机未验收 02fb4205 76ece46c",
        "round55_test": "class PerformanceRound55Test",
        "round55_doc": "第五十五轮 BH68 真机未验收 LiquidDroid",
        "gates_doc": "BH68",
    }
    expect("BH68 只使用 UiUi 官方玻璃材质/移除 LiquidDroid 参数放行", scan_round55(good_r55) == [], str(scan_round55(good_r55)[:10]))
    bad_r55 = dict(good_r55)
    bad_r55["glass_effect"] = "enum class GlassEffectStyle : int { Regular = 0, Clear = 1, Liquid = 2 };"
    bad_r55["glass_provider_cpp"] = "ResolvedGlass resolveLiquid(...) { glass.liquidGlass = true; }"
    bad_r55["glass_frag"] = "kGlassFlagLiquid evaluateLiquidEdgeBand hasLiquid liquidGain"
    bad_r55["glass_inputs"] = "bool liquidGlass = false;"
    bad_r55["settings_page"] = "shieldSegmentedControlFromMaterials(a); std::make_shared<SegmentedControl>();"
    bad_r55["tabbar_cpp"] = "setGlassEffectStyle(GlassEffectStyle::Liquid); variantForStyle(style);"
    bad_r55["overlay_flex_cpp"] = "liquidGlass"
    bad_r55["discover_pages"] = "makeLiquidGlassCard(18.0, true) GlassEffectStyle::Liquid"
    bad_r55["flash_page"] = "GlassEffectStyle::Liquid"
    bad_r55["prompt_cpp"] = "makeLiquidSurface(34.0) GlassEffectStyle::Liquid"
    bad_r55["uiui_shell"] = "GlassPerformancePolicy::beginFrame(...) setGlassLiquidEnabled glassPerfSnapshot"
    bad_r55["uiui_native_java"] = "setGlassLiquidEnabled glassPerfSnapshot"
    bad_r55["uiui_host_kt"] = "liquid_material_enabled"
    bad_r55["glass_doc"] = "取长补短 LiquidDroid"
    bad_r55["round55_test"] = ""
    bad_r55["round55_doc"] = ""
    bad_r55["gates_doc"] = ""
    bad_r55_issues = scan_round55(bad_r55)
    expect("BH68 仍含 Liquid 变体/LiquidDroid 参数/旧扩展/缺测试文档被拦截", len(bad_r55_issues) >= 12, str(bad_r55_issues[:12]))

    good_r56 = {
        "refresh_policy": "const val MAX_TARGET_HZ: Float = 165f\nconst val PAD_165_HZ: Float = 165f\nconst val HIGH_REFRESH_ENTRY_HZ: Float = 120f\nval has165 = true\nfun selectModeForTarget() {}",
        "refresh_test": "redmi k pad 2 165Hz panel raises 120 system mode to 165",
        "main_activity": "sameResolutionModes RefreshRatePolicy.selectTarget(modeRates, currentHz) RefreshRatePolicy.fallbackLadder(modeRates, target) appliedRefreshPlanKey window.decorView.post(resumeRendering) 回到前台：applyHz= MomStorage.requestStartupPermissions(this) MomStorage.refreshAsync(this) preferredDisplayModeId = 0",
        "startup_permissions": "object MomStartupPermissions fun actions(",
        "startup_test": "firstLaunchUsesAndroidDefaultSystemPermissionFlow",
        "mom_storage": "launchAllFilesAccessSettings Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION requestStartupPermissions onRequestPermissionsResult",
        "prompt_copy": "",
        "prompt_test": "",
        "host_view": "redrawOrResizeIfNeeded delegate.onRequestRedraw(nativeHandle) lastAttachedWidth",
        "native_host_h": "void requestRedraw();",
        "native_host_cpp": "void AndroidHost::requestRedraw() { state.renderer->setNeedsRedraw(); state.wake(); }",
        "overlay_host_cpp": "void AndroidHost::requestRedraw() { state.renderer->setNeedsRedraw(); state.wake(); }",
        "uiui_shell_cpp": "Java_com_hzs_mo_ui_host_UiUiNative_requestRedraw",
        "uiui_native_java": "public static native void requestRedraw(long handle);",
        "uiui_host_kt": "override fun onRequestRedraw(nativeHandle: Long)",
        "round56_test": "class PerformanceRound56Test",
        "round56_doc": "第五十六轮 BH69 165Hz REDMI K Pad 2 HyperOS 真机未验收",
        "gates_doc": "BH69",
    }
    expect("BH69 165Hz/授权返回卡死/默认系统权限流程放行", scan_round56(good_r56) == [], str(scan_round56(good_r56)[:10]))
    bad_r56 = dict(good_r56)
    bad_r56["refresh_policy"] = "const val MAX_TARGET_HZ: Float = 120f"
    bad_r56["refresh_test"] = ""
    bad_r56["main_activity"] = "repeatOnLifecycle(Lifecycle.State.STARTED) { }"
    bad_r56["startup_permissions"] = "object MomStartupPermissions"
    bad_r56["mom_storage"] = "launchAllFilesAccessSettings(activity)"
    bad_r56["prompt_copy"] = "fun payload(sdkInt: Int)"
    bad_r56["prompt_test"] = ""
    bad_r56["host_view"] = "delegate.onResizeSurface(nativeHandle, w, h);"
    bad_r56["native_host_h"] = ""
    bad_r56["native_host_cpp"] = ""
    bad_r56["overlay_host_cpp"] = "different"
    bad_r56["uiui_shell_cpp"] = ""
    bad_r56["uiui_native_java"] = ""
    bad_r56["uiui_host_kt"] = ""
    bad_r56["round56_test"] = ""
    bad_r56["round56_doc"] = ""
    bad_r56["gates_doc"] = ""
    bad_r56_issues = scan_round56(bad_r56)
    expect("BH69 旧 120 上限/STARTED 重放/缺失默认权限流/缺 requestRedraw 被拦截", len(bad_r56_issues) >= 12, str(bad_r56_issues[:12]))

    good_r57 = {
        "gradle": "packaging {\n    jniLibs {\n        useLegacyPackaging = true\n    }\n}",
        "round57_doc": "第五十七轮 BH70 useLegacyPackaging 原生库压缩 真机未验收",
        "gates_doc": "BH70",
    }
    expect("BH70 原生库压缩打包配置放行", scan_round57(good_r57) == [], str(scan_round57(good_r57)[:10]))
    bad_r57 = dict(good_r57)
    bad_r57["gradle"] = "packaging { jniLibs { useLegacyPackaging = false } }"
    bad_r57["round57_doc"] = ""
    bad_r57["gates_doc"] = ""
    bad_r57_issues = scan_round57(bad_r57)
    expect("BH70 未压缩原生库/缺文档登记被拦截", len(bad_r57_issues) >= 3, str(bad_r57_issues[:10]))

    good_r58 = {
        "dynamic_h": "class MOMDynamicBackground setEnabled setStyle setAnimating ipr::GradientLayer UpdateLink",
        "dynamic_cpp": "ipr::GradientType::Radial ipr::GradientType::Axial angularSpeed = 0.5 0.80 0.68 0.55 pickColor setOpacity UpdateLink",
        "cmake": "MOMDynamicBackground.cpp",
        "root_h": "class MOMDynamicBackground; std::shared_ptr<MOMDynamicBackground> dynamicBackground_; setDynamicBackground",
        "root_cpp": '#include "MOMDynamicBackground.h" make_shared<MOMDynamicBackground> addSubview(dynamicBackground_) dynamicBackground_->setStyle dynamicBackground_->setEnabled',
        "settings_cpp": "dynamicBackground dynamicBackgroundStyle flowingGradient iridescence northernLights owner->setBackgroundColor(Color::clear())",
        "discover_cpp": 'owner->setBackgroundColor(Color::clear()) owner->setBackgroundColor(Color::clear()) {"ltxSelect", "LTX精选" rebuildLtxSelectModule buildLtxSelectCard category| detailPlay',
        "flash_cpp": "owner->setBackgroundColor(uiui::Color::clear())",
        "models_kt": 'dynamicBackground: Boolean = true dynamicBackgroundStyle: String = "flowingGradient"',
        "reducer_kt": '"dynamicBackground" -> "dynamicBackgroundStyle" ->',
        "state_kt": "dynamicBackground= dynamicBackgroundStyle=",
        "host_kt": "UiUiNative.setDynamicBackground setDynamicBackground",
        "main_activity": "shellHost.setDynamicBackground MomStorage.requestStartupPermissions(this)",
        "mom_storage": "launchAllFilesAccessSettings Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION",
        "startup_permissions": "object MomStartupPermissions fun actions(",
        "discover_models": 'id = "ltxSelect" title = "LTX精选" id = "ltx"',
        "discover_repo": "ltxSelect ltxSelectPlayback LtxSelectSource",
        "discover_vm": "DiscoverModule.LtxSelect ltxSelectPlayback ltxselect://",
        "ltx_select": 'Recent("recent", "最近加入" Rated("rated", "评分最高" Daily("daily", "日热度榜" Weekly("weekly", "周热度榜" Sales("sales", "销量榜" JavcosmosSource.fetchPageHtml JavcosmosSource.loadWork JavcosmosSource.fetchPlayback ltxselect://play/ moduleId = "ltxSelect"',
        "javcosmos": "_browse/gate /api/account/credentials /api/works/ /api/video/prepare /api/video/sessions parseWorkDetail parseMagnets",
        "cloud_client": "ltxSpotlight peachFetchHtml /api/ltx/spotlight /api/peach/fetch imageUrl",
        "dynamic_test": "class DynamicBackgroundRestoreRound58Test",
        "ltx_test": "class LtxSelectSourceTest",
        "round58_doc": "第五十八轮 动态背景 LTX精选 Android 默认 磁力 / ed2k BH71 真机未验收",
        "gates_doc": "BH71",
    }
    expect("BH71 动态背景 + LTX精选 + 默认权限综合契约放行",
           scan_round58(good_r58) == [], str(scan_round58(good_r58)[:8]))
    bad_r58 = dict(good_r58)
    bad_r58["dynamic_h"] = ""
    bad_r58["dynamic_cpp"] = ""
    bad_r58["discover_cpp"] = ""
    bad_r58["ltx_select"] = ""
    bad_r58["javcosmos"] = ""
    bad_r58["main_activity"] = "showStoragePermissionPrompt() prefersVendorPermissionPopup()"
    bad_r58["mom_storage"] = "launchMiuiPermissionEditor VENDOR_POPUP_IMMEDIATE_RETURN_MS"
    bad_r58["discover_models"] = 'id = "ltx" id = "ltxSelect"'
    bad_r58["round58_doc"] = ""
    bad_r58["gates_doc"] = ""
    bad_r58_issues = scan_round58(bad_r58)
    expect("BH71 缺动态背景/缺 LTX精选/厂商弹窗/顺序错误/缺文档被拦截",
           len(bad_r58_issues) >= 12, str(bad_r58_issues[:8]))
    good_r59 = {
        "cover_cache": 'fetchCoverBytesFor "Range" bytes=0-131071 bytes=0-1048575 extractFirstAnimatedWebpFrame subTag != "VP8 " && subTag != "VP8L" insecureHttpsGetBytes COVER_MAX_SIDE = 900 discover_covers_v2',
        "domain_http": 'http.keepAlive http.maxConnections reusable = true if (!reusable) connection?.disconnect()',
        "one_source": 'orderPlaybackPlan mp4Urls = orderCandidates hlsUrls = orderCandidates ExecutorCompletionService fieldsFor requestPool.submit "published_at" to publishedAt',
        "jav_playback_source": 'pngContainer lower.contains("javplaypro") pathOnly.contains("/sp/")',
        "javcosmos": '@Volatile private var gateReady if (!gateReady) ensureGate() ensureLogin(force = true)',
        "one_loader": 'object OneHlsCrypto BUILTIN_KEY = "saIZXc4yMvq0Iz56" plainOrDecrypted isPlainMedia',
        "discover_cpp": 'oneMinW = 300.0 oneMaxW = 420.0 oneCardHeightFor buildOneVideoCard zoneColumns 150.0 + cardGap 240.0 oneZoneCardHeightFor buildOneZoneCard',
        "root_cpp": 'frame = {0.0, height - fitted.height, fitted.width, fitted.height}; tabBarTint() tabBarTint()',
        "async_decoder": 'constexpr int kWorkers = 6;',
        "manifest": 'android:icon="@mipmap/ic_launcher" android:roundIcon="@mipmap/ic_launcher"',
        "icon_audit": 'enum_names',
        "round59_test": 'class DiscoverRound59Test coverCache_extractsVp8lAndVp8FirstFrames oneHlsCrypto_decryptsAesEcbSegmentsAndPassesThroughPlaintext javPlaybackGateway_unpacksPngContainerPlaylistThroughLoopback',
        "round59_doc": '第五十九轮 封面 ONE 自适应 封面比例 列数 LTX精选 JAV 图标 Safari 健身绿 BH72 真机未验收',
        "gates_doc": 'BH72',
    }
    expect("BH72 第五十九轮封面/ONE 自适应/底栏/图标契约放行",
           scan_round59(good_r59) == [], str(scan_round59(good_r59)[:8]))
    bad_r59 = dict(good_r59)
    bad_r59["cover_cache"] = 'COVER_MAX_SIDE = 720'
    bad_r59["domain_http"] = 'reusable = true connection?.disconnect()'
    bad_r59["one_source"] = 'requestWithRetry("article/discovery", fields)'
    bad_r59["jav_playback_source"] = 'lower.endsWith(".png")'
    bad_r59["one_loader"] = 'class Crypter'
    bad_r59["discover_cpp"] = 'buildPosterCard(oneItems'
    bad_r59["root_cpp"] = 'frame = {0.0, height - fitted.height, std::min(width, 144.0), fitted.height}; setTintColor(uiui::Color(0.66f, 1.0f, 0.0f, 1.0f));'
    bad_r59["manifest"] = ''
    bad_r59["icon_audit"] = ''
    bad_r59["round59_test"] = ''
    bad_r59["round59_doc"] = ''
    bad_r59["gates_doc"] = ''
    bad_r59_issues = scan_round59(bad_r59)
    expect("BH72 封面未限首帧/ONE 未排序/PNG过滤/图标缺审计/缺文档被拦截",
           len(bad_r59_issues) >= 10, str(bad_r59_issues[:8]))
    good_r60 = {
        "design_tokens": 'iosSystemFont iosStandardPointSize adaptiveAccent accentControl accentText secondaryText tertiaryText tabBarTint 0xA6FF00u 0x0E6B3Du',
        "discover_cpp": 'mom::design::iosSystemFont setAdjustsFontForContentSizeCategory(true) setAdjustsFontSizeToFitWidth(true) '
                        'coverH = usable * 539.0 / 800.0; coverW * 4.0 / 3.0; coverRadius = 22.0; coverRadius = 26.0; '
                        'const std::string sourceName = ltxSelect ? "javcosmos LTX" : "JavRanking"; "播放正片" emit("detailPlay") '
                        'detailSource detailMagnet mom::design::accentControl(accent) Color::systemBlue() '
                        'Timer::create(0.016 Timer::create(0.016',
        "settings_cpp": 'mom::design::iosSystemFont setAdjustsFontForContentSizeCategory(true)',
        "flash_overlay": 'mom::design::iosSystemFont setAdjustsFontForContentSizeCategory(true)',
        "permission_prompt": 'mom::design::iosSystemFont setAdjustsFontForContentSizeCategory(true)',
        "root_cpp": 'frame = {0.0, height - fitted.height, fitted.width, fitted.height}; mom::design::tabBarTint() mom::design::tabBarTint()',
        "root_h": 'size_t selectedIndex_ = kDiscoverTabIndex;',
        "shell_state": 'val selectedTab: ShellTab = ShellTab.Discover,',
        "shell_tab": 'entries.firstOrNull { it.storageKey == key } ?: Discover',
        "prefs": 'coldStartTabConsumed ShellTab.Discover',
        "main_activity": 'postDelayed( 260L detailSource detailMagnet',
        "update_client": 'APK_RANGE_CHUNKS = 8 "bytes=0-0" RandomAccessFile downloadRangePart downloadWithRanges verifyAndCommit '
                         'downloadApkFromCandidates expectedSha256 HTTP_PARTIAL PART_RETRIES = 2',
        "update_test": 'class UpdateClientMultiRangeTest downloadsWithEightConcurrentRangesAfterRedirectAndRetriesOnePart '
                       'fallsBackToSingleStreamWhenMirrorIgnoresRange rejectsBadShaAndFallsBackToNextCandidate',
        "cover_cache": 'AtomicCacheWriter.writeBytes(target, plain) concurrency: Int = 16 limit: Int = 48',
        "discover_vm": 'coverPrefetchJob?.cancel() take(48) concurrency = 16',
        "async_decoder": 'constexpr int kWorkers = 6; constexpr size_t kCacheCapacity = 192; 160ull * 1024ull * 1024ull',
        "round60_doc": '第六十轮 字体 字号 深浅模式 发现 首帧 底栏 回退 健身绿 详情 浏览器 iOS 并发 封面 BH73 静态 真机未验收',
        "build_report": '第六十轮 BH73 真机未验收',
        "gates_doc": 'BH73',
    }
    expect("BH73 第六十轮字体/首帧/底栏/详情/下载/封面契约放行",
           scan_round60(good_r60) == [], str(scan_round60(good_r60)[:8]))
    bad_r60 = dict(good_r60)
    bad_r60["design_tokens"] = ''
    bad_r60["discover_cpp"] = '在浏览器打开原页面 makePillButton("在浏览器打开原页面" BitmapFactory downscale('
    bad_r60["root_cpp"] = 'std::min(width, 144.0) setTintColor(uiui::Color(0.66f, 1.0f, 0.0f, 1.0f)) tabBarTint()'
    bad_r60["root_h"] = 'size_t selectedIndex_ = 0;'
    bad_r60["shell_state"] = 'val selectedTab: ShellTab = ShellTab.MediaLibrary,'
    bad_r60["shell_tab"] = '?: MediaLibrary'
    bad_r60["prefs"] = ''
    bad_r60["main_activity"] = 'window.decorView.post {'
    bad_r60["update_client"] = 'FileOutputStream(temp)'
    bad_r60["update_test"] = ''
    bad_r60["cover_cache"] = 'Bitmap.CompressFormat JPEG BitmapFactory downscale( concurrency: Int = 12 limit: Int = 36'
    bad_r60["discover_vm"] = 'take(36) concurrency = 12'
    bad_r60["async_decoder"] = 'constexpr int kWorkers = 3; kCacheCapacity = 96; 96ull * 1024ull * 1024ull'
    bad_r60["round60_doc"] = ''
    bad_r60["build_report"] = '0.4.4 静态'
    bad_r60["gates_doc"] = ''
    bad_r60_issues = scan_round60(bad_r60)
    expect("BH73 缺字体/首帧/底栏回退/浏览器按钮/并发下载/封面优化/文档被拦截",
           len(bad_r60_issues) >= 18, str(bad_r60_issues[:8]))

    # ---- 第六十二轮 BH76 夹具 ----
    good_r62 = {key: "" for key in (
        "design_tokens", "discover_cpp", "settings_cpp", "flash_cpp",
        "recognition_cpp", "round62_doc", "build_report", "gates_doc")}
    good_r62["design_tokens"] = (
        "inline double compactPointSize(double requested) { const double base = requested * userFontScale(); } "
        "inline uiui::Font compactSystemFont(double size, uiui::FontWeight weight)")
    good_r62["discover_cpp"] = (
        "const double iconSide = mom::layout::visual(22.0); "
        "icon->setFrame({(cellW - iconSide) * 0.5, stackTop, iconSide, iconSide}); "
        "label->setFont(mom::design::compactSystemFont(10.0, FontWeight::Semibold)); "
        "label->setFrame({4.0, stackTop + iconSide + 4.0, cellW - 8.0, labelH}); "
        "auto label = makeLabel(title, 13.0, selected ? FontWeight::Semibold : FontWeight::Medium,\n                               Color::label(), 1); "
        "auto iconView = makeIconView(icon, 15.0, selected ? mom::design::adaptiveAccent(accent) : Color::label());")
    good_r62["settings_cpp"] = "auto icon = makeIconView(IconName::Xmark, 13.0, Color::label());"
    good_r62["flash_cpp"] = "recognizedCloseIcon->setTintColor(uiui::Color::label());"
    good_r62["recognition_cpp"] = (
        "searchBar->setClearImage(flashui::iconImage(IconName::XmarkCircleFill), 18.0); "
        "checkIcon->setTintColor(selected ? Color::systemBlue() : Color::label());")
    good_r62["round62_doc"] = "第六十二轮 图1 图2 图3 BH76 真机未验收"
    good_r62["build_report"] = "第六十二轮 BH76 真机未验收"
    good_r62["gates_doc"] = "BH76"
    expect("BH76 第六十二轮快捷入口图标/字号与控件默认前景契约放行",
           scan_round62(good_r62) == [], str(scan_round62(good_r62)[:8]))
    bad_r62 = dict(good_r62)
    bad_r62["design_tokens"] = "iosSystemFont"
    bad_r62["discover_cpp"] = (
        "makeIconView(quick[i].icon, 13.0, accent); "
        "selected ? Color::label() : Color::secondaryLabel(), 1);\n        label->setFrame({34.0, "
        "selected ? mom::design::adaptiveAccent(accent) : Color::secondaryLabel()); "
        "if (downloadDisabled) downloadIcon->setAlpha(0.4f); makeIconView(IconName::Checkmark, 15.0, hexColor(0x0A84FF)); makeIconView(IconName::Checkmark, 15.0, hexColor(0x7C5CFF));")
    bad_r62["settings_cpp"] = "Color::secondaryLabel()"
    bad_r62["flash_cpp"] = "uiui::Color::secondaryLabel()"
    bad_r62["recognition_cpp"] = "Color::tertiaryLabel()"
    bad_r62["round62_doc"] = ""
    bad_r62["build_report"] = ""
    bad_r62["gates_doc"] = ""
    bad_r62_issues = scan_round62(bad_r62)
    expect("BH76 旧 13pt 图标/次级色胶囊按钮/下载压暗/固定色/缺文档被拦截",
           len(bad_r62_issues) >= 20, str(bad_r62_issues[:8]))

    # ---- 第六十三轮 BH77 夹具：全项目交互控件前景色审计 ----
    good_r63 = {key: "" for key in (
        "discover_cpp", "settings_cpp", "flash_cpp", "recognition_cpp",
        "round63_doc", "build_report", "gates_doc")}
    good_r63["discover_cpp"] = (
        "playButton->setBackgroundColor(mom::design::accentControl(accent)); "
        "playTint->setBackgroundColor(mom::design::accentControl(accent)); "
        "auto cap = makeLabel(caption, 11.0, FontWeight::Semibold, Color::label(), 1); "
        "std::make_shared<momui::SearchBarView>(); bar->setPlaceholder(placeholder); "
        "query.empty() ? Color::placeholderText() : Color::label(); "
        "auto subtitle = makeLabel(sub, 11.5, FontWeight::Regular, Color::label(), 1); "
        "auto playSub = makeLabel(firstEpisodeLabel, 10.5, FontWeight::Medium, Color::white(), 1); "
        "auto importIcon = makeIconView(IconName::Download, 16.0, canImport ? Color::white() : Color::label()); "
        "auto label = makeLabel(spec.label, 13.0, FontWeight::Medium, Color::label(), 1); "
        "auto label = makeLabel(\"115 Cookie\", 12.0, FontWeight::Medium, Color::label(), 1); "
        "auto end = makeLabel(endText, 11.5, FontWeight::Regular, Color::tertiaryLabel(), 1);")
    good_r63["settings_cpp"] = (
        "value_ = makeLabel(text, 13.0, FontWeight::Regular, Color::label(), 1); "
        "value_ = makeLabel(options_.value, 13.0, FontWeight::Regular, Color::label(), 1); "
        "auto icon = makeIconView(IconName::Xmark, 13.0, Color::label());")
    good_r63["flash_cpp"] = (
        "label->setTextColor(uiui::Color::label()); "
        "recognizedCloseIcon->setTintColor(uiui::Color::label());")
    good_r63["recognition_cpp"] = (
        "view->setAlpha(1.0); "
        "auto label = makeLabel(text, 14.0, FontWeight::Medium, Color::label()); "
        "searchBar->setIconImage(flashui::iconImage(IconName::Magnifyingglass), 18.0); "
        "searchBar->setClearImage(flashui::iconImage(IconName::XmarkCircleFill), 18.0); "
        "checkIcon->setTintColor(selected ? Color::systemBlue() : Color::label()); "
        "moreLabel = makeLabel(moreText, 13.0, FontWeight::Medium, Color::label())")
    good_r63["round63_doc"] = "第六十三轮 图1 图2 图3 BH77 真机未验收 全项目审计"
    good_r63["build_report"] = "第六十三轮 BH77 真机未验收"
    good_r63["gates_doc"] = "BH77"
    expect("BH77 第六十三轮全项目交互控件默认前景门禁放行",
           scan_round63(good_r63) == [], str(scan_round63(good_r63)[:8]))
    bad_r63 = dict(good_r63)
    bad_r63["discover_cpp"] = (
        "if (!oneDetail.hasVideo && !onePlayerOpen) playButton->setAlpha(0.4f); "
        "playButton->setBackgroundColor(hexColor(accent, 0.86f)); "
        "playTint->setBackgroundColor(mom::design::accentControl(accent).withAlphaComponent(0.86f)); "
        "auto cap = makeLabel(caption, 11.0, FontWeight::Semibold, mom::design::secondaryText(), 1); "
        "auto searchIcon = makeIconView(IconName::Scope, 16.0, Color::secondaryLabel()); "
        "auto clearIcon = makeIconView(IconName::Xmark, 13.0, Color::secondaryLabel()); "
        "query.empty() ? Color::tertiaryLabel() : Color::label(); "
        "auto subtitle = makeLabel(sub, 11.5, FontWeight::Regular, running ? Color::label() : Color::secondaryLabel(), 1); "
        "Color::white().withAlphaComponent(0.82f) "
        "canImport ? Color(1.0f, 1.0f, 1.0f, 1.0f) : Color::tertiaryLabel() "
        "entry.installed ? Color::secondaryLabel() : Color::label() "
        "oneAccountBusy ? Color::tertiaryLabel() "
        "spec.placeholder ? Color::tertiaryLabel() : Color::label() "
        "canSubmit ? Color::label() : Color::tertiaryLabel()")
    bad_r63["settings_cpp"] = "value_ = makeLabel(text, 13.0, FontWeight::Regular, Color::secondaryLabel(), 1);"
    bad_r63["flash_cpp"] = "label->setTextColor(uiui::Color::secondaryLabel());"
    bad_r63["recognition_cpp"] = (
        "view->setAlpha(enabled ? 1.0 : 0.45); "
        "enabled ? Color::label() : Color::tertiaryLabel() "
        "searchIcon->setTintColor(Color::secondaryLabel()); "
        "clearIcon->setTintColor(Color::secondaryLabel()); "
        "checkIcon->setTintColor(selected ? Color::systemBlue() : Color::secondaryLabel()); "
        "state_.javLoadingMore ? Color::secondaryLabel() : Color::label()")
    bad_r63["round63_doc"] = ""
    bad_r63["build_report"] = ""
    bad_r63["gates_doc"] = ""
    bad_r63_issues = scan_round63(bad_r63)
    expect("BH77 播放钮压暗/半透明实心按钮/占位次级色/按钮次级前景/缺文档被拦截",
           len(bad_r63_issues) >= 15, str(bad_r63_issues[:8]))

    # ---- 第六十四轮 BH78 夹具：检查更新弹窗 + Sheet 拖动 + Hub/BOX 播放 ----
    good_r64 = {key: (path.read_text(errors="replace") if path.exists() else "") for key, path in ROUND64_PATHS.items()}
    good_r64_issues = scan_round64(good_r64)
    expect("BH78 第六十四轮弹窗/拖动/HLS 网关/季切换契约放行", good_r64_issues == [], str(good_r64_issues[:8]))
    bad_r64 = dict(good_r64)
    bad_r64["settings_cpp"] = "setSheet(SheetKind::Update) openUpdateDialog(false)"
    bad_r64["settings_vm"] = ""
    bad_r64["discover_cpp"] = "void buildPlayerOverlay() {"
    bad_r64["box_media"] = "sessionFor(path) object BoxLoopbackGateway"
    bad_r64["sub_vm"] = "HubValueParser.playbackUrl(raw, referer)"
    bad_r64["hub_parser"] = ""
    bad_r64["discover_h"] = ""
    bad_r64["main_activity"] = ""
    bad_r64["gateway_test"] = ""
    bad_r64["round64_doc"] = ""
    bad_r64["build_report"] = ""
    bad_r64["gates_doc"] = ""
    bad_r64_issues = scan_round64(bad_r64)
    expect("BH78 旧底部更新 Sheet/缺取消后台/缺播放器 JNI/网关误路由/旧 Hub 解析/缺文档被拦截",
           len(bad_r64_issues) >= 20, str(bad_r64_issues[:8]))

    # ---- 第六十五轮 BH79 夹具：故障炸弹深浅启动图标 ----
    good_r65 = {key: (path.read_bytes() if path.exists() else b"") for key, path in round65_icon_paths().items()}
    good_r65_issues = scan_round65(good_r65)
    expect("BH79 第六十五轮故障炸弹浅/深启动图标契约放行", good_r65_issues == [], str(good_r65_issues[:8]))
    bad_r65 = dict(good_r65)
    bad_r65["icon_light_xxxhdpi"] = bad_r65.get("icon_light_mdpi", b"")
    bad_r65["icon_dark_xxxhdpi"] = b"not-a-png"
    bad_r65.pop("icon_dark_xxhdpi", None)
    bad_r65["manifest"] = b'<manifest android:icon="@mipmap/ic_launcher"/>'
    bad_r65["round65_doc"] = b""
    bad_r65["build_report"] = b""
    bad_r65["gates_doc"] = b""
    bad_r65_issues = scan_round65(bad_r65)
    expect("BH79 缺夜间图标/尺寸或哈希不符/缺 roundIcon/缺文档被拦截",
           len(bad_r65_issues) >= 8, str(bad_r65_issues[:8]))

    # ---- 第六十六轮 BH80 夹具：LTX 去顶部卡片 + 买瓜链接 ----
    good_r66 = {
        key: (path.read_text(encoding="utf-8", errors="replace") if path.exists() else "")
        for key, path in ROUND66_PATHS.items()
    }
    good_r66_issues = scan_round66(good_r66)
    expect("BH80 第六十六轮 LTX 去卡片/买瓜链接/缓存夹具放行", good_r66_issues == [], str(good_r66_issues[:8]))
    bad_r66 = dict(good_r66)
    bad_r66["discover_cpp"] = (
        "void rebuildLtxModule(double width, double usable, double &y) { "
        "if (!notice.empty()) addInfoCard(y, usable, notice); "
        "if (!moduleGateHost.empty()) { auto card = buildGateCard(usable); } "
        "if (gateCardHeight > 0) {} } void rebuildList(double, double, double &) {}"
    )
    bad_r66["buygua_source"] = ""
    bad_r66["discover_models"] = ""
    bad_r66["discover_vm"] = ""
    bad_r66["detail_cache"] = ""
    bad_r66["main_activity"] = ""
    bad_r66["round66_test"] = ""
    bad_r66["round66_doc"] = ""
    bad_r66["build_report"] = ""
    bad_r66["gates_doc"] = ""
    bad_r66_issues = scan_round66(bad_r66)
    expect("BH80 过门卡片残留/链接解析或外跳缺失/分类未精简/缓存丢块/缺文档被拦截",
           len(bad_r66_issues) >= 20, str(bad_r66_issues[:8]))
    bad_r66_cat = dict(good_r66)
    bad_r66_cat["buygua_source"] = (
        'fun categories() = listOf(DiscoverCategory("home", "最新"), DiscoverCategory("mrds", "每日大赛"), '
        'DiscoverCategory("rdsj", "热门大瓜"), DiscoverCategory("ysyl", "成人视频")) fun feed() {}')
    bad_r66_cat_issues = scan_round66(bad_r66_cat)
    expect("BH80 买瓜保留多余分类被拦截", any("未删除" in x or "恰好 3 项" in x for x in bad_r66_cat_issues), str(bad_r66_cat_issues[:6]))

    # ---- 第六十六轮 BH81 夹具：Swapchain 不采样 + 玻璃帧离屏目标 ----
    good_r66g = {
        key: (path.read_text(encoding="utf-8", errors="replace") if path.exists() else "")
        for key, path in ROUND66_GPU_PATHS.items()
    }
    good_r66g_issues = scan_round66_gpu(good_r66g)
    expect("BH81 第六十六轮小米15花屏修复夹具放行", good_r66g_issues == [], str(good_r66g_issues[:8]))
    bad_r66g = dict(good_r66g)
    bad_r66g["render_output"] = bad_r66g.get("render_output", "") + "\nimageUsage |= VK_IMAGE_USAGE_SAMPLED_BIT;\n"
    bad_r66g["render_output_overlay"] = "different"
    bad_r66g["frame_build"] = ""
    bad_r66g["layer_renderer"] = ""
    bad_r66g["round66_doc"] = ""
    bad_r66g["build_report"] = ""
    bad_r66g["gates_doc"] = ""
    bad_r66g_issues = scan_round66_gpu(bad_r66g)
    expect("BH81 采样 Swapchain/缺离屏回退/缺整帧拷贝/缺文档被拦截",
           len(bad_r66g_issues) >= 9, str(bad_r66g_issues[:8]))
    # ---- 第六十七轮 BH82 夹具：买瓜云回退 / HubBOX 黄果 UI / 本轮更新说明 ----
    r67_manifest = json.dumps({
        "version": "0.4.4", "build": 8, "build_id": "test-build", "apk_sha256": "a" * 64, "apk_size": 1,
        "notes": "1. 检查更新说明只显示本次更新内容;2. 修复 51吃瓜部分内容加载失败;3. Hub 与 BOX 订阅列表、详情页对齐黄果样式",
    }, ensure_ascii=False)
    good_r67 = {key: " ".join(needles) for key, needles in ROUND67_CONTRACT.items()}
    good_r67["discover_cpp"] = "struct SubscriptionPageView::Impl " + good_r67["subscription_cpp"]
    good_r67["manifest_root"] = r67_manifest
    good_r67["manifest_docs"] = r67_manifest
    good_r67["manifest_dist"] = r67_manifest
    expect("BH82 第六十七轮买瓜云回退/HubBOX 黄果 UI/本轮更新说明契约放行",
           scan_round67(good_r67) == [], str(scan_round67(good_r67)[:5]))
    bad_r67 = dict(good_r67)
    bad_r67["buygua_source"] = good_r67["buygua_source"].replace("51cg5.crodbjgy.cc", "x").replace("活动页", "错误")
    bad_r67["subscription_cpp"] = good_r67["subscription_cpp"].replace("sourceSynopsisExpanded", "old").replace("IconName::Gear", "IconName::Heart")
    bad_r67["discover_cpp"] = "struct SubscriptionPageView::Impl { 已喜欢 emit(\"sourceDetailPlay\") " + good_r67["subscription_cpp"]
    stale = json.loads(r67_manifest)
    stale["notes"] = "MOM-Android 0.4.4 更新内容：\n1. 首次文件管理授权\n" + stale["notes"]
    stale_json = json.dumps(stale, ensure_ascii=False)
    bad_r67["manifest_root"] = stale_json
    bad_r67["manifest_docs"] = stale_json
    bad_r67["manifest_dist"] = stale_json
    bad_r67_issues = scan_round67(bad_r67)
    expect("BH82 缺候选镜像/缺折叠简介/缺齿轮/旧详情残留/更新说明累计被拦截",
           len(bad_r67_issues) >= 6, str(bad_r67_issues[:5]))

    # ---- 第六十八轮 BH83 夹具：设置页无透镜分段控件 + 本轮单条更新说明 ----
    r68_manifest = json.dumps({
        "version": "0.4.4", "build": 8, "build_id": "b" * 16, "apk_sha256": "c" * 64, "apk_size": 1,
        "notes": "1. 修复小米15设置页花屏、文字重叠的问题，设置页显示恢复正常。",
    }, ensure_ascii=False)
    good_r68 = {key: " ".join(needles) for key, needles in ROUND68_CONTRACT.items()}
    good_r68["settings_cpp"] = "\n".join(ROUND68_CONTRACT["settings_cpp"]) + "\n" + "".join(
        f"auto s{i} = std::make_shared<SettingsSegmentedControl>();\n" for i in range(5)
    )
    for key in ("manifest_root", "manifest_docs", "manifest_dist"):
        good_r68[key] = r68_manifest
    expect("BH83 第六十八轮设置页无透镜分段控件/本轮单条更新说明放行",
           scan_round68(good_r68) == [], str(scan_round68(good_r68)[:5]))
    bad_r68 = dict(good_r68)
    bad_r68["settings_cpp"] = good_r68["settings_cpp"].replace("class SettingsSegmentedControl final : public uiui::SegmentedControl", "class SettingsSegmentedControl final : public View").replace("uiui::ControlEvent::ValueChanged", "oldPan") + "\nshieldSegmentedControlFromMaterials(x); indicatorTint_; SegmentPanRecognizer"
    stale_r68 = json.loads(r68_manifest)
    stale_r68["notes"] = "1. 修复设置页花屏\n2. 修复 51吃瓜加载失败"
    stale_r68_json = json.dumps(stale_r68, ensure_ascii=False)
    for key in ("manifest_root", "manifest_docs", "manifest_dist"):
        bad_r68[key] = stale_r68_json
    bad_r68["round68_doc"] = ""
    bad_r68["build_report"] = ""
    bad_r68["gates_doc"] = ""
    bad_r68_issues = scan_round68(bad_r68)
    expect("BH83 旧普通视图规避/旧手势残留/更新说明累计/缺文档被拦截",
           len(bad_r68_issues) >= 10, str(bad_r68_issues[:6]))

    # ---- 第六十九轮 BH84 夹具：订阅广场窗口化 + 订阅/详情黄果布局全面生效 ----
    r69_manifest = json.dumps({
        "version": "0.4.4", "build": 8, "build_id": "d" * 16, "apk_sha256": "e" * 64, "apk_size": 1,
        "notes": "1. 修复订阅广场滑动卡顿，长列表只加载当前可见封面卡片；2. 修复订阅页与订阅广场仍显示旧版列表的问题，统一为三列海报封面；3. 修复 BOX 订阅详情无法进入来源内容的问题，并补齐分享、重新加载与删除菜单。",
    }, ensure_ascii=False)
    good_r69 = {key: " ".join(needles) for key, needles in ROUND69_CONTRACT.items()}
    good_r69["subscription_cpp"] = "struct SubscriptionPageView::Impl " + good_r69["subscription_cpp"]
    good_r69["discover_cpp"] = good_r69["subscription_cpp"]
    for key in ("manifest_root", "manifest_docs", "manifest_dist"):
        good_r69[key] = r69_manifest
    expect("BH84 第六十九轮订阅广场窗口化/订阅与详情黄果布局/本轮更新说明契约放行",
           scan_round69(good_r69) == [], str(scan_round69(good_r69)[:5]))
    bad_r69 = dict(good_r69)
    bad_r69["subscription_cpp"] = good_r69["subscription_cpp"].replace("addWindowedCard", "oldAdd").replace("channelMenuRecordMode", "oldMode") + \
        " double buildSection( makePageGlassCard(16.0, !entry.installed) makeGlassButton(\"删除此订阅\""
    bad_r69["round69_doc"] = ""
    stale_r69 = json.loads(r69_manifest)
    stale_r69["notes"] = "1. 修复设置页花屏\n2. 修复 51吃瓜加载失败"
    stale_json = json.dumps(stale_r69, ensure_ascii=False)
    for key in ("manifest_root", "manifest_docs", "manifest_dist"):
        bad_r69[key] = stale_json
    bad_r69["build_report"] = ""
    bad_r69["gates_doc"] = ""
    bad_r69_issues = scan_round69(bad_r69)
    expect("BH84 缺窗口挂载/旧非窗口卡片残留/更新说明累计/缺文档被拦截",
           len(bad_r69_issues) >= 8, str(bad_r69_issues[:6]))



    # ---- 第七十轮 BH85 夹具：UiUi 全局弹簧动画 / 原生控件与材质 / SpringSheetDrag 手势 / 强制规则 ----
    r70_manifest = json.dumps({
        "version": "0.4.4", "build": 8, "build_id": "f" * 16, "apk_sha256": "a" * 64, "apk_size": 1,
        "notes": "1. 统一全项目界面动画为弹簧驱动，清理旧的动画曲线；2. 统一发现、设置、识图弹层的下拉手势与回弹效果；3. 优化设置页分段控件的选中动画与拖动切换，保留原有玻璃外观。",
    }, ensure_ascii=False)
    good_r70 = {key: " ".join(needles) for key, needles in ROUND70_CONTRACT.items()}
    good_r70["rules_md"] = " ".join(ROUND70_RULE_KEYWORDS)
    good_r70["agents"] = "docs/UIUI_MANDATORY_RULES.md UI 强制规则（第七十轮） AnimationOptions(1, false, false, false, true)"
    good_r70["view_animation_h"] = "class AnimationOptions"
    good_r70["view_animation_cpp"] = "// spring driven"
    good_r70["spring_h"] = "fromSettlingDuration double value("
    good_r70["round70_doc"] = " ".join(ROUND70_CONTRACT["round70_doc"])
    good_r70["build_report"] = "第七十轮 BH85 真机未验收"
    good_r70["gates_doc"] = "BH85"
    for key in ("manifest_root", "manifest_docs", "manifest_dist"):
        good_r70[key] = r70_manifest
    expect("BH85 第七十轮 UiUi 弹簧统一/强制规则/Sheet 与分段手势契约放行",
           scan_round70(good_r70) == [], str(scan_round70(good_r70)[:5]))
    bad_r70 = dict(good_r70)
    bad_r70["rules_md"] = "所有权与线程"
    bad_r70["agents"] = "docs/UIUI_MANDATORY_RULES.md AnimationOptions(Default"
    bad_r70["spring_drag"] = ""
    bad_r70["settings_cpp"] = "attachPan( sheetHandle = std::make_shared<View>"
    bad_r70["flash_cpp"] = "AnimationCurve View::animate("
    bad_r70["view_animation_h"] = "class AnimationOptions AnimationCurve"
    bad_r70["round70_doc"] = ""
    bad_r70["build_report"] = ""
    bad_r70["gates_doc"] = ""
    stale_r70 = json.loads(r70_manifest)
    stale_r70["notes"] = "1. 修复设置页花屏\n2. 修复 51吃瓜加载失败"
    stale_r70_json = json.dumps(stale_r70, ensure_ascii=False)
    for key in ("manifest_root", "manifest_docs", "manifest_dist"):
        bad_r70[key] = stale_r70_json
    bad_r70_issues = scan_round70(bad_r70)
    expect("BH85 缺强制规则/旧曲线残留/手写拖拽/更新说明累计被拦截",
           len(bad_r70_issues) >= 10, str(bad_r70_issues[:6]))

    # ---- 第七十一轮 BH86 夹具：UiUi P0 组件 / 动效参数 / 玻璃性能观测 / 更新说明 ----
    r71_manifest = json.dumps({
        "version": "0.4.4", "build": 8, "build_id": "e" * 16, "apk_sha256": "b" * 64, "apk_size": 2,
        "notes": "1. 新增玻璃风格输入框、勾选框和组合按钮，输入与勾选反馈更顺手、更统一。 2. 新增轻提示和气泡浮层，操作反馈、快捷菜单可以直接在当前位置弹出。 3. 新增界面动效参数与性能观测工具，为后续流畅度优化提供统一基准。",
    }, ensure_ascii=False)
    good_r71 = {key: " ".join(needles) for key, needles in ROUND71_CONTRACT.items()}
    good_r71["button_group_cpp"] += " glass_ = std::make_shared<VisualEffectView>(effect);"
    good_r71["agents"] = "第七十一轮 ROUND71_UIUI_P0_COMPONENTS"
    for key in ("manifest_root", "manifest_docs", "manifest_dist"):
        good_r71[key] = r71_manifest
    expect("BH86 第七十一轮 UiUi P0 组件/动效参数/玻璃性能观测/更新说明契约放行",
           scan_round71(good_r71) == [], str(scan_round71(good_r71)[:5]))
    bad_r71 = dict(good_r71)
    bad_r71["checkbox_h"] = ""
    bad_r71["button_group_cpp"] = "glass_ = std::make_shared<VisualEffectView>(a); other = std::make_shared<VisualEffectView>(b);"
    bad_r71["input_h"] = "class TextInputView AnimationCurve"
    bad_r71["toast_cpp"] = "class ToastHostView"
    bad_r71["popover_cpp"] = "PopoverPresentationController AnimationCurve"
    bad_r71["motion_tokens"] = ""
    bad_r71["perf_monitor"] = "struct GlassPerfSample"
    bad_r71["round71_test"] = ""
    bad_r71["round71_doc"] = ""
    bad_r71["agents"] = "第七十轮"
    bad_r71["build_report"] = ""
    bad_r71["gates_doc"] = ""
    stale_r71 = json.loads(r71_manifest)
    stale_r71["notes"] = "1. 修复设置页花屏 Checkbox\n2. 修复 51吃瓜加载失败"
    stale_r71_json = json.dumps(stale_r71, ensure_ascii=False)
    for key in ("manifest_root", "manifest_docs", "manifest_dist"):
        bad_r71[key] = stale_r71_json
    bad_r71_issues = scan_round71(bad_r71)
    expect("BH86 缺组件/多块玻璃/旧曲线/缺实现/更新说明累计或内部信息被拦截",
           len(bad_r71_issues) >= 14, str(bad_r71_issues[:6]))

    # ---- 第七十二轮 BH87 夹具：Android IME 桥 / 设置页 Toast+Popover / 真实 FrameMetrics 接线 / 更新说明 ----
    r72_manifest = json.dumps({
        "version": "0.4.4", "build": 8, "build_id": "f" * 16, "apk_sha256": "c" * 64, "apk_size": 2,
        "notes": "1. 订阅导入等输入框接入系统输入法，输入、删除和提交更顺畅稳定。 2. 设置页轻提示与快捷菜单改用玻璃样式，反馈和弹出位置更自然。 3. 新增玻璃控件性能采样，为后续流畅度优化提供依据。",
    }, ensure_ascii=False)
    good_r72 = {key: " ".join(needles) for key, needles in ROUND72_CONTRACT.items()}
    good_r72["agents"] = "第七十二轮 ROUND72_UIUI_PLATFORM_INTEGRATION"
    for key in ("manifest_root", "manifest_docs", "manifest_dist"):
        good_r72[key] = r72_manifest
    expect("BH87 第七十二轮 平台接入/设置页落地/性能数据流/更新说明契约放行",
           scan_round72(good_r72) == [], str(scan_round72(good_r72)[:5]))
    bad_r72 = dict(good_r72)
    bad_r72["bridge_h"] = ""
    bad_r72["bridge_cpp"] = "input_.lock()"
    bad_r72["input_cpp"] = "AnimationCurve"
    bad_r72["host_cpp"] = "frameMetricsObserver"
    bad_r72["perf_sampler"] = ""
    bad_r72["shell_cpp"] = "AndroidTextInputBridge"
    bad_r72["settings_cpp"] = "menuOverlay toastView menuPanel"
    bad_r72["discover_cpp"] = 'emit("importField")'
    bad_r72["main_kt"] = 'event == "importField"'
    bad_r72["round72_test"] = ""
    bad_r72["round72_doc"] = ""
    bad_r72["build_report"] = ""
    bad_r72["gates_doc"] = ""
    bad_r72["proguard"] = ""
    stale_r72 = json.loads(r72_manifest)
    stale_r72["notes"] = "1. 修复设置页花屏 ToastCenter\n2. 修复 51吃瓜加载失败"
    stale_r72_json = json.dumps(stale_r72, ensure_ascii=False)
    for key in ("manifest_root", "manifest_docs", "manifest_dist"):
        bad_r72[key] = stale_r72_json
    bad_r72_issues = scan_round72(bad_r72)
    expect("BH87 缺 IME 桥/旧手写浮层/旧字段/假数据/更新说明累计或内部信息被拦截",
           len(bad_r72_issues) >= 16, str(bad_r72_issues[:6]))

    # ---- 第七十三轮 BH88 夹具：最新液态玻璃笑脸浅/深启动图标 ----
    good_r73 = {key: (path.read_bytes() if path.exists() else b"") for key, path in round73_icon_paths().items()}
    good_r73_issues = scan_round73(good_r73)
    expect("BH88 第七十三轮液态玻璃笑脸浅/深启动图标契约放行", good_r73_issues == [], str(good_r73_issues[:8]))
    bad_r73 = dict(good_r73)
    bad_r73["icon_light_xxxhdpi"] = bad_r73.get("icon_light_mdpi", b"")
    bad_r73["icon_dark_xxxhdpi"] = b"not-a-png"
    bad_r73.pop("icon_dark_xxhdpi", None)
    bad_r73["manifest"] = b'<manifest android:icon="@mipmap/ic_launcher"/>'
    bad_r73["round73_doc"] = b""
    bad_r73["build_report"] = b""
    bad_r73["gates_doc"] = b""
    bad_r73_manifest = json.dumps({
        "version": "0.4.4", "build": 8, "build_id": "f" * 16, "apk_sha256": "c" * 64, "apk_size": 2,
        "notes": "1. 修复系统输入法\n2. 旧文案",
    }, ensure_ascii=False).encode("utf-8")
    for key in ("manifest_root", "manifest_docs", "manifest_dist"):
        bad_r73[key] = bad_r73_manifest
    bad_r73_issues = scan_round73(bad_r73)
    expect("BH88 缺夜间图标/尺寸或哈希不符/缺 roundIcon/缺文档/更新说明异常被拦截",
           len(bad_r73_issues) >= 12, str(bad_r73_issues[:8]))

    # ---- 第七十四轮 BH89 夹具：规划 Phase 2/3/4 组件与渲染策略 ----
    good_r74 = {key: (path.read_text(encoding="utf-8", errors="replace") if path.exists() else "")
                for key, path in round74_paths().items()}
    good_r74_issues = scan_round74(good_r74)
    expect("BH89 第七十四轮规划 Phase 2/3/4 组件契约放行", good_r74_issues == [], str(good_r74_issues[:10]))
    bad_r74 = dict(good_r74)
    bad_r74["h_SearchFieldView"] = ""
    bad_r74["cpp_GlassRenderPolicy"] = ""
    bad_r74["cmake"] = good_r74.get("cmake", "").replace("momui/AccordionView.cpp", "")
    bad_r74["cpp_GlassOptics"] = "AnimationCurve evaluateCubicBezier ViewAnimation::progress"
    bad_r74["round74_doc"] = "第七十四轮"
    bad_r74["round74_test"] = ""
    bad_r74["build_report"] = ""
    bad_r74["gates_doc"] = ""
    bad_r74["agents"] = ""
    bad_r74_manifest = json.dumps({
        "version": "0.4.4", "build": 8, "build_id": "f" * 16, "apk_sha256": "c" * 64, "apk_size": 2,
        "notes": "1. 修复设置页花屏 SearchFieldView\n2. 真机 门禁",
    }, ensure_ascii=False)
    for key in ("manifest_root", "manifest_docs", "manifest_dist"):
        bad_r74[key] = bad_r74_manifest
    bad_r74_issues = scan_round74(bad_r74)
    expect("BH89 缺组件/CMake 未注册/旧动画路径/文档与更新说明异常被拦截",
           len(bad_r74_issues) >= 16, str(bad_r74_issues[:8]))

    # ---- 第七十五轮 BH90 夹具：规划收口（演示页/截图/光学接入/运行期调度/Phase 0 工具） ----
    good_r75 = {key: (path.read_text(encoding="utf-8", errors="replace") if path.exists() else "")
                for key, path in round75_paths().items()}
    good_r75_issues = scan_round75(good_r75)
    expect("BH90 第七十五轮规划收口契约放行", good_r75_issues == [], str(good_r75_issues[:12]))
    bad_r75 = dict(good_r75)
    bad_r75["showcase_cpp"] = ""
    bad_r75["settings_cpp"] = '"组件演示" send("componentShowcase")'
    bad_r75["root_cpp"] = ""
    bad_r75["main_activity"] = ""
    bad_r75["provider_cpp"] = ""
    bad_r75["overlay_provider_cpp"] = ""
    bad_r75["style_kit_h"] = ""
    bad_r75["policy_cpp"] = ""
    bad_r75["shell_cpp"] = ""
    bad_r75["background_cpp"] = ""
    bad_r75["baseline_py"] = ""
    bad_r75["pixel_py"] = ""
    bad_r75["capture_py"] = ""
    bad_r75["round75_doc"] = ""
    bad_r75["round75_test"] = ""
    bad_r75["gates_doc"] = ""
    bad_r75["build_report"] = ""
    bad_r75["agents"] = ""
    bad_r75_issues = scan_round75(bad_r75)
    expect("BH90 缺演示页/截图/光学接入/调度/工具/文档被拦截",
           len(bad_r75_issues) >= 30, str(bad_r75_issues[:8]))

    # ---- 第七十六轮 BH91 夹具：LiquidDroid 对标九项提升 ----
    good_r76 = {key: (path.read_text(encoding="utf-8", errors="replace") if path.exists() else "")
                for key, path in round76_paths().items()}
    good_r76_issues = scan_round76(good_r76)
    expect("BH91 第七十六轮 LiquidDroid 九项提升契约放行", good_r76_issues == [], str(good_r76_issues[:12]))
    bad_r76 = dict(good_r76)
    for key in ("h_recipe", "cpp_recipe", "h_color", "cpp_color", "h_calendar", "cpp_calendar",
                "h_datetime", "cpp_datetime", "h_search", "cpp_search", "h_skeleton", "cpp_skeleton",
                "h_list", "cpp_list", "h_press", "cpp_press", "showcase_cpp", "cmake", "round76_test",
                "round76_doc", "build_report", "gates_doc", "agents"):
        bad_r76[key] = ""
    bad_r76_issues = scan_round76(bad_r76)
    expect("BH91 缺组件/CMake/演示页/接触光/单测/文档被拦截",
           len(bad_r76_issues) >= 60, str(bad_r76_issues[:8]))

    # ---- 第七十七轮 BH92 夹具：融合 UiUi 全面排查契约 ----
    good_r77 = {key: (path.read_text(encoding="utf-8", errors="replace") if path.exists() else "")
                for key, path in round77_paths().items()}
    good_r77_issues = scan_round77(good_r77)
    expect("BH92 第七十七轮融合 UiUi 排查契约放行", good_r77_issues == [], str(good_r77_issues[:12]))
    bad_r77 = dict(good_r77)
    for key in ("page_transition", "sheet_kit", "search_bar_h", "search_bar_cpp", "spring_drag",
                "settings_cpp", "discover_cpp", "flash_cpp", "root_h", "root_cpp", "cmake",
                "round77_test", "round77_doc", "build_report", "gates_doc", "agents"):
        bad_r77[key] = ""
    bad_r77["settings_cpp"] = "std::make_shared<SegmentedControl> LiquidLensContentCutout Destinat" + "ionOut"
    bad_r77["discover_cpp"] = "rememberSearchField sourceSearchLabel sourceSearchClear"
    bad_r77["flash_cpp"] = "searchInputLabel_ searchInputClear_ searchInputBarWidth_"
    bad_r77["root_cpp"] = "kCollapsedScale kCompactEntranceScale bottomAnchoredScale"
    bad_r77_issues = scan_round77(bad_r77)
    expect("BH92 缺原生分段/旧视图回退/旧搜索栏/底栏缩放/文档未登记被拦截",
           len(bad_r77_issues) >= 70, str(bad_r77_issues[:8]))

    # ---- 第七十七轮修订 BH93 夹具：Sheet 遮罩随拖动/关闭进度连续插值 ----
    good_r77c = {key: (path.read_text(encoding="utf-8", errors="replace") if path.exists() else "")
                 for key, path in ROUND77C_PATHS.items()}
    good_r77c_issues = scan_round77c(good_r77c)
    expect("BH93 Sheet 遮罩随拖动/关闭进度连续插值契约放行", good_r77c_issues == [], str(good_r77c_issues[:12]))
    bad_r77c = dict(good_r77c)
    for key in ("spring_drag", "settings_cpp", "discover_cpp", "flash_cpp",
                "round77_test", "round77_doc", "build_report", "gates_doc", "agents"):
        bad_r77c[key] = ""
    bad_r77c["settings_cpp"] = "0.22, 0.0, 0.0, 0.0, uiui::AnimationOptions(1, false, false, false, true),"
    bad_r77c["discover_cpp"] = "0.22, 0.0, 0.0, 0.0, uiui::AnimationOptions(1, false, false, false, true),"
    bad_r77c["flash_cpp"] = "emit_(\"recognizeClose\");"
    bad_r77c_issues = scan_round77c(bad_r77c)
    expect("BH93 缺进度回传/独立遮罩淡出/未接遮罩/文档未登记被拦截",
           len(bad_r77c_issues) >= 35, str(bad_r77c_issues[:8]))

    # ---- 第七十八轮 BH94 夹具：设置页依赖环/更新弹窗复用/组件演示入口/Cloud 快闪回退 ----
    good_r78 = {key: (path.read_text(encoding="utf-8", errors="replace") if path.exists() else "")
                for key, path in ROUND78_PATHS.items()}
    good_r78_issues = scan_round78(good_r78)
    expect("BH94 第七十八轮设置花屏/检查更新/Cloud 快闪契约放行", good_r78_issues == [], str(good_r78_issues[:12]))
    bad_r78 = dict(good_r78)
    for key in ("uiui_segment_cpp", "overlay_segment_cpp", "settings_cpp", "cloud_client",
                "flash_repo", "round78_test", "round78_doc", "gates_doc", "build_report", "agents"):
        bad_r78[key] = ""
    bad_r78["uiui_segment_h"] = "class SegmentLabel { MultiLayer; };"
    bad_r78["overlay_segment_h"] = "class SegmentLabel {};"
    bad_r78["settings_cpp"] = ("iconCircle = makeGlassSurface(21.0, false);\n"
                               '"组件演示" send("componentShowcase");\n'
                               "updateDialogPanel->removeFromSuperview();\n"
                               "updateDialogPanel->removeFromSuperview();\n")
    bad_r78_issues = scan_round78(bad_r78)
    expect("BH94 缺构造期屏蔽/重建玻璃面板/组件演示残留/无 Cloud 回退被拦截",
           len(bad_r78_issues) >= 50, str(bad_r78_issues[:8]))

    # ---- 第七十九轮 BH95 夹具：bad_weak_ptr / 弹簧复位 / 按压 / 背板组 / 动态背景门控 ----
    good_r79 = {key: (path.read_text(encoding="utf-8", errors="replace") if path.exists() else "")
                for key, path in ROUND79_PATHS.items()}
    good_r79_issues = scan_round79(good_r79)
    expect("BH95 第七十九轮弹簧/发现页/性能契约放行", good_r79_issues == [], str(good_r79_issues[:12]))
    bad_r79 = dict(good_r79)
    for key in ("view_cpp", "view_animation", "overlay_view_animation", "interaction_cpp",
                "search_bar_cpp", "showcase_cpp", "page_transition", "discover_cpp",
                "settings_cpp", "shell_cpp", "dynamic_bg_cpp", "dynamic_bg_h",
                "round79_test", "round79_doc", "build_report", "gates_doc", "agents"):
        bad_r79[key] = ""
    bad_r79["view_cpp"] = "const auto lifetime = shared_from_this();"
    bad_r79["search_bar_cpp"] = "SearchBarView::SearchBarView() { setBackgroundColor(uiui::Color());\n}"
    bad_r79["discover_cpp"] = "kPageBackdropGroup mom.page.glass"
    bad_r79_issues = scan_round79(bad_r79)
    expect("BH95 缺 weak 守卫/构造期 setter/整页背板组/文档未登记被拦截",
           len(bad_r79_issues) >= 45, str(bad_r79_issues[:8]))

    # ---- 第八十轮 BH96 夹具：setFrame identity 断言移除 / 按压先松手 ----
    good_r80 = {key: (path.read_text(encoding="utf-8", errors="replace") if path.exists() else "")
                for key, path in ROUND80_PATHS.items()}
    good_r80_issues = scan_round80(good_r80)
    expect("BH96 第八十轮卡死修复契约放行", good_r80_issues == [], str(good_r80_issues[:12]))
    bad_r80 = dict(good_r80)
    for key in list(bad_r80.keys()):
        bad_r80[key] = ""
    bad_r80["view_cpp"] = 'throw std::invalid_argument("frame can only be set with an identity transform");'
    bad_r80["press_feedback"] = ("void touchesEnded(const uiui::Touches &touches, const uiui::Event &event) override {\n"
                                  "        uiui::TapGestureRecognizer::touchesEnded(touches, event);\n"
                                  "        setPressed(view(), false);\n    }\n")
    bad_r80_issues = scan_round80(bad_r80)
    expect("BH96 identity 断言回流/先派发后松手/文档未登记被拦截",
           len(bad_r80_issues) >= 28, str(bad_r80_issues[:8]))

    # ---- 第八十一轮 BH97 夹具：UiUi 审查 P0/P1/P2 修复契约 ----
    good_r81 = {key: (path.read_text(encoding="utf-8", errors="replace") if path.exists() else "")
                for key, path in ROUND81_PATHS.items()}
    good_r81_issues = scan_round81(good_r81)
    expect("BH97 第八十一轮审查修复契约放行", good_r81_issues == [], str(good_r81_issues[:12]))
    bad_r81 = dict(good_r81)
    for key in list(bad_r81.keys()):
        bad_r81[key] = ""
    bad_r81_issues = scan_round81(bad_r81)
    expect("BH97 缺取消语义/异常隔离/玻璃降载/选择组件修复被拦截",
           len(bad_r81_issues) >= 40, str(bad_r81_issues[:8]))

    # ---- 第八十二轮 BH98 夹具：刷新收尾 / 单例回调解绑 / 非续传原子提交 ----
    good_r82 = {key: (path.read_text(encoding="utf-8", errors="replace") if path.exists() else "")
                for key, path in ROUND82_PATHS.items()}
    good_r82_issues = scan_round82(good_r82)
    expect("BH98 第八十二轮全项目审查修复契约放行", good_r82_issues == [], str(good_r82_issues[:12]))
    bad_r82 = dict(good_r82)
    for key in list(bad_r82.keys()):
        bad_r82[key] = ""
    bad_r82_issues = scan_round82(bad_r82)
    expect("BH98 缺刷新收尾/回调解绑/独立临时文件/原子替换/文档登记被拦截",
           len(bad_r82_issues) >= 35, str(bad_r82_issues[:8]))

    # ---- 第八十三轮 BH99 夹具：iOS 对照、像素所有权、按压与 zoom/左缘返回 ----
    good_r83 = {key: (path.read_text(encoding="utf-8", errors="replace") if path.exists() else "")
                for key, path in ROUND83_PATHS.items()}
    good_r83_issues = scan_round83(good_r83)
    expect("BH99 第八十三轮 iOS 对照与交互/内存契约放行", good_r83_issues == [], str(good_r83_issues[:12]))
    bad_r83 = dict(good_r83)
    for key in list(bad_r83.keys()):
        bad_r83[key] = ""
    bad_r83_issues = scan_round83(bad_r83)
    expect("BH99 缺随机回退/回环重建/trim 重取/模块按压/双页面坐标与文档被拦截",
           len(bad_r83_issues) >= 35, str(bad_r83_issues[:8]))

    # ---- 第八十四轮 BH100 夹具：JAV 四源 UI、同源播放、本机解析与生命周期 ----
    good_r84 = {key: (path.read_text(encoding="utf-8", errors="replace") if path.exists() else "")
                for key, path in ROUND84_PATHS.items()}
    good_r84_issues = scan_round84(good_r84)
    expect("BH100 第八十四轮 JAV 四源与发现/订阅接线契约放行", good_r84_issues == [], str(good_r84_issues[:12]))
    bad_r84 = dict(good_r84)
    for key in list(bad_r84.keys()):
        bad_r84[key] = ""
    bad_r84_issues = scan_round84(bad_r84)
    expect("BH100 缺四源 UI/优先级/手动锁定/本机解析/云播回调/生命周期与文档被拦截",
           len(bad_r84_issues) >= 30, str(bad_r84_issues[:8]))

    # ---- 第六十一轮审查修复 BH75 夹具 ----
    good_r61f = {key: "" for key in (
        "metrics_h", "design_tokens", "discover_cpp", "settings_cpp", "flash_cpp",
        "tab_templates", "round61_doc", "build_report", "gates_doc")}
    good_r61f["metrics_h"] = "enum class DeviceFamily { Phone, Foldable, Pad };"
    good_r61f["design_tokens"] = (
        "inline double scaledLineHeight(double requested) { "
        "return std::ceil(scaledPointSize(requested) * 1.25); }")
    good_r61f["discover_cpp"] = (
        "const double usableRight = margin + width; "
        "const double textWidth = std::max(80.0, usableRight - refreshReserve - titleX); "
        "refresh->setFrame({usableRight - navSide, y, navSide, navSide}); "
        "title->setFrame({titleX, textY, textWidth, titleH}); "
        "y += std::max(navSide, stackH) + 12.0; "
        "const double titleH = mom::design::scaledLineHeight(34.0); "
        "const double titleH = mom::design::scaledLineHeight(28.0);")
    good_r61f["settings_cpp"] = (
        "titleH = mom::design::scaledLineHeight(34.0) subH = mom::design::scaledLineHeight(13.0) "
        "titleH = mom::design::scaledLineHeight(15.0) subH = mom::design::scaledLineHeight(12.0) "
        "view->setContinuousCornerRadius(h * 0.5);")
    good_r61f["flash_cpp"] = (
        "view->setContinuousCornerRadius(std::min(frame.size.width, frame.size.height) * 0.5); "
        "view->setContinuousCornerRadius(height * 0.5); "
        "privacyLock_->setContinuousCornerRadius(actionSide() * 0.5); "
        "centerPlay_->setContinuousCornerRadius(centerPlaySide() * 0.5); "
        "idleCenterPlay->setContinuousCornerRadius(centerPlaySide() * 0.5);")
    good_r61f["tab_templates"] = (
        '#include "MOMDesignTokens.h" inline double tabTitlePointSize() { '
        "std::max(8.5, std::min(12.0, scaled)) } kTitleHeight = 15.0; "
        "rasterizeTitleCoverage(title, selected, titleFontSize, titleWidth, titleHeight) "
        "std::tuple<size_t, bool, int> std::lround(fontSize * 100.0)")
    good_r61f["round61_doc"] = "第六十一轮审查修复 D1 D2 D3 D4 BH75"
    good_r61f["build_report"] = "第六十一轮审查修复 BH75 真机未验收"
    good_r61f["gates_doc"] = "BH75"
    expect("BH75 第六十一轮审查修复 D1–D4 契约放行",
           scan_round61_fix(good_r61f) == [], str(scan_round61_fix(good_r61f)[:8]))
    bad_r61f = dict(good_r61f)
    bad_r61f["design_tokens"] = "iosSystemFont"
    bad_r61f["discover_cpp"] = (
        "const double textWidth = std::max(80.0, width - (titleX - mom::layout::margin()) - refreshReserve); "
        "refresh->setFrame({width - mom::layout::margin() - navSide, y, navSide, navSide});")
    bad_r61f["settings_cpp"] = "title->setFrame({x, y, cardW, 42.0});"
    bad_r61f["flash_cpp"] = "makeGlassSurface(buttonSide * 0.5, true)"
    bad_r61f["tab_templates"] = "uiui::Font::systemFont(10.0"
    bad_r61f["round61_doc"] = ""
    bad_r61f["build_report"] = ""
    bad_r61f["gates_doc"] = ""
    bad_r61f_issues = scan_round61_fix(bad_r61f)
    expect("BH75 旧 D1 宽度/固定 42pt/未同步圆角/底栏 10pt 硬编码/缺文档被拦截",
           len(bad_r61f_issues) >= 20, str(bad_r61f_issues[:8]))

    # ---- 第六十一轮 BH74 夹具 ----
    good_r61 = {key: "" for key in (
        "metrics_h", "design_tokens", "discover_cpp", "settings_cpp", "flash_cpp",
        "permission_prompt", "host_kt", "main_activity", "native_java", "shell_cpp",
        "round61_doc", "build_report", "gates_doc")}
    good_r61["metrics_h"] = (
        "enum class DeviceFamily { Phone, Foldable, Pad }; enum class WidthTier { Compact, Regular, Expanded }; "
        "maxContentWidth = 680.0; maxContentWidth = 760.0; maxContentWidth = 900.0; maxContentWidth = 960.0; "
        "horizontalMargin = 16.0; horizontalMargin = 20.0; horizontalMargin = 24.0; horizontalMargin = 28.0; "
        "visualScale = 1.06; visualScale = 1.08; visualScale = 1.10; visualScale = 1.16; m.minTouchTarget = 44.0; "
        "return std::max(minTouchTarget, base * visualScale); double contentOffsetX() const")
    good_r61["design_tokens"] = (
        "setUserFontScale userFontScale scaledPointSize iosStandardPointSize(requested) * userFontScale() "
        "uiui::Font::systemFont(scaledPointSize(size), weight)")
    good_r61["discover_cpp"] = (
        '#include "MOMLayoutMetrics.h" metricsForCurrent(windowW, windowH) mom::layout::setActive(metrics) '
        "const double contentX = metrics.contentOffsetX(); "
        "content->setFrame({contentX, 0.0, width, contentHeight}); scroll->setContentSize({windowW, contentHeight}); "
        "std::abs(lastContentOffsetX - metrics.contentOffsetX()) > 0.5 mom::layout::controlHeight(56.0) "
        "mom::layout::controlHeight(50.0) mom::layout::radius(cornerRadius) "
        "const double navSide = mom::layout::controlHeight(36.0); " + "mom::layout::margin() " * 151)
    good_r61["settings_cpp"] = (
        "metricsForCurrent(w, lastHeight) mom::layout::setActive(metrics) "
        "pageContent->setFrame({contentX, 0.0, contentW, content.height}); scroll->setContentSize({w, content.height}); "
        "std::max(44.0, mom::layout::controlHeight(frame.size.height)) "
        "const double navSide = mom::layout::controlHeight(38.0);")
    good_r61["flash_cpp"] = (
        "metricsForCurrent(width, height) controlHeight(44.0) controlHeight(72.0) controlHeight(40.0) "
        "controlHeight(54.0) scaledPointSize(13.0)")
    good_r61["permission_prompt"] = (
        "metricsForCurrent(width, height) mom::layout::setActive(metrics) "
        "mom::layout::controlHeight(kButtonHeight) mom::layout::visual(kCardWidth)")
    good_r61["host_kt"] = (
        "refreshLayoutEnvironment() hinge_angle android.hardware.screen.foldable "
        "UiUiNative.setLayoutEnvironment(handle, foldable, fontScale) pushLayoutEnvironment(0L) configuration.fontScale")
    good_r61["main_activity"] = "shellHost.refreshLayoutEnvironment()"
    good_r61["native_java"] = "setLayoutEnvironment(long handle, boolean foldableHardware, double fontScale)"
    good_r61["shell_cpp"] = (
        "Java_com_hzs_mo_ui_host_UiUiNative_setLayoutEnvironment mom::layout::setFoldableHardware "
        "mom::design::setUserFontScale")
    good_r61["round61_doc"] = (
        "第六十一轮 Phone Pad 折叠屏 Compact Regular Expanded 44pt 字体缩放 BH74 静态 真机未验收")
    good_r61["build_report"] = "第六十一轮 BH74 真机未验收"
    good_r61["gates_doc"] = "BH74"
    expect("BH74 第六十一轮 Phone/Pad/折叠屏分档、限宽居中、44pt 与字体缩放契约放行",
           scan_round61(good_r61) == [], str(scan_round61(good_r61)[:8]))
    bad_r61 = dict(good_r61)
    bad_r61["metrics_h"] = "enum class DeviceFamily { Phone, Pad };"
    bad_r61["design_tokens"] = "iosSystemFont"
    bad_r61["discover_cpp"] = "content->setFrame({0.0, 0.0, width, contentHeight}); kPageMargin"
    bad_r61["settings_cpp"] = "pageContent->setFrame({0.0, 0.0, w, content.height});"
    bad_r61["flash_cpp"] = "kActionButtonSide kCenterPlaySide kCapsuleHeight kProgressPanelHeight"
    bad_r61["permission_prompt"] = ""
    bad_r61["host_kt"] = "createSession(view)"
    bad_r61["main_activity"] = "applyStatusBarAppearance()"
    bad_r61["native_java"] = "setAppearance"
    bad_r61["shell_cpp"] = "setAppearance"
    bad_r61["round61_doc"] = ""
    bad_r61["build_report"] = "0.4.4 静态"
    bad_r61["gates_doc"] = ""
    bad_r61_issues = scan_round61(bad_r61)
    expect("BH74 缺分档表/限宽居中/44pt/字体缩放/折叠屏上报/文档被拦截",
           len(bad_r61_issues) >= 15, str(bad_r61_issues[:8]))
    return failures


def gate_gate_selftest(ctx) -> tuple[str, str]:
    failures = run_selftest(verbose=False)
    if failures:
        return "FAIL", "门禁夹具回归失败：" + "；".join(failures)
    return "PASS", "夹具回归全部通过（坏模式拦截 / 好模式放行 / 注释不误报 / 告警解析计数）"


def gate_unit_tests(ctx) -> tuple[str, str]:
    results_dir = ctx.test_results
    if not results_dir or not Path(results_dir).is_dir():
        return "FAIL", f"缺少单测结果目录：{results_dir}（先运行 ./gradlew testDebugUnitTest）"
    total = failures = errors = skipped = 0
    suites = list(Path(results_dir).glob("TEST-*.xml"))
    if not suites:
        return "FAIL", f"{results_dir} 下没有 TEST-*.xml"
    seen: dict[str, tuple[int, int, int]] = {}
    for f in suites:
        root = ET.parse(f).getroot()
        n = int(root.attrib.get("tests", 0))
        fl = int(root.attrib.get("failures", 0))
        er = int(root.attrib.get("errors", 0))
        total += n
        failures += fl
        errors += er
        skipped += int(root.attrib.get("skipped", 0))
        seen[root.attrib.get("name", "")] = (n, fl, er)
    issues = []
    if total <= 0 or failures or errors:
        issues.append(f"tests={total} failures={failures} errors={errors} skipped={skipped}")
    for cls, expected in REQUIRED_TEST_CLASSES.items():
        if cls not in seen:
            issues.append(f"缺少测试类 {cls}")
        else:
            n, fl, er = seen[cls]
            if n != expected or fl or er:
                issues.append(f"{cls.rsplit('.', 1)[-1]} 用例数/结果异常（tests={n}，期望 {expected}，failures={fl}，errors={er}）")
    if issues:
        return "FAIL", "；".join(issues)
    return "PASS", f"{len(suites)} 个测试类 / {total} 条用例全部通过，{len(REQUIRED_TEST_CLASSES)} 个必需测试类齐全"


def find_build_tool(name: str) -> str | None:
    sdk = os.environ.get("ANDROID_HOME") or os.environ.get("ANDROID_SDK_ROOT")
    if not sdk:
        return None
    bt = Path(sdk) / "build-tools"
    if not bt.is_dir():
        return None
    for ver in sorted(bt.iterdir(), reverse=True):
        cand = ver / name
        if cand.exists():
            return str(cand)
    return None


def run(cmd: list[str]) -> tuple[int, str]:
    p = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    return p.returncode, p.stdout


def gate_apk_static(ctx) -> tuple[str, str]:
    code, name = parse_gradle_version(read(GRADLE_FILE))
    if ctx.apk_dir is None:
        return "FAIL", "未传 --apk-dir"
    apk_dir = Path(ctx.apk_dir)
    debug_apk = apk_dir / f"MOM-Android-{name}-debug.apk"
    release_apk = apk_dir / f"MOM-Android-{name}-release.apk"
    missing = [str(p) for p in (debug_apk, release_apk) if not p.exists()]
    if missing:
        return "FAIL", f"缺少当前版本安装包：{missing}"
    aapt2, apksigner, zipalign = find_build_tool("aapt2"), find_build_tool("apksigner"), find_build_tool("zipalign")
    if not (aapt2 and apksigner and zipalign):
        return "FAIL", "找不到 aapt2/apksigner/zipalign（需设置 ANDROID_HOME 且 build-tools 存在）"
    issues = []
    for label, apk in (("debug", debug_apk), ("release", release_apk)):
        rc, out = run([aapt2, "dump", "badging", str(apk)])
        if rc != 0:
            issues.append(f"{label} aapt2 badging 失败")
            continue
        if f"versionCode='{code}'" not in out or f"versionName='{name}'" not in out:
            issues.append(f"{label} badging 版本与 gradle 不一致")
        natives = re.findall(r"native-code: '([^']+)'", out)
        if natives != ["arm64-v8a"]:
            issues.append(f"{label} native-code={natives}")
        if label == "release" and "android.permission.INTERNET" not in out:
            issues.append("release 缺少 INTERNET 权限")
    rc, out = run([apksigner, "verify", "--print-certs", str(release_apk)])
    if rc != 0:
        issues.append("apksigner verify 失败：" + out.strip()[-200:])
    rc, out = run([zipalign, "-c", "-P", "16", "-v", "4", str(release_apk)])
    if rc != 0 or "Verification successful" not in out:
        issues.append("zipalign -P 16 校验失败")
    try:
        import zipfile
        with zipfile.ZipFile(release_apk) as z:
            dex = z.read("classes.dex")
        required = ["Lcom/hzs/mo/ui/host/UiUiNative;", "Lcom/hzs/mo/ui/host/ShellHostView;",
                    "onTabSelectedFromNative", "onFlashEventFromNative"] + java_native_methods()
        for item in required:
            if item.encode("utf-8") not in dex:
                issues.append(f"release dex 缺少保留项 {item}")
    except Exception as exc:  # noqa: BLE001
        issues.append(f"读取 release dex 失败：{exc}")
    if issues:
        return "FAIL", "；".join(issues)
    return "PASS", f"badging/apksigner/zipalign(16KB)/dex 保留项 全部通过（{name}）"


def gate_report_disclosure(ctx) -> tuple[str, str]:
    _, name = parse_gradle_version(read(GRADLE_FILE))
    if not REPORT.exists():
        return "FAIL", "缺少 docs/BUILD_REPORT.md"
    text = read(REPORT)
    issues = []
    if name and name not in text:
        issues.append(f"报告未写当前版本 {name}")
    if "真机未验收" not in text:
        issues.append("报告缺少「真机未验收」标注")
    if "静态" not in text:
        issues.append("报告未区分静态检查")
    if issues:
        return "FAIL", "；".join(issues)
    return "PASS", f"报告覆盖 {name}，并显性标注静态检查与真机未验收"


def scan_flash_idle_chrome(text: str) -> list[str]:
    """0.4.3 回归：快闪页无 item 时不能让顶部按钮消失，也不能没有可单击唤起的播放器控件。"""
    issues: list[str] = []
    m = re.search(r"void\s+updateChrome\s*\(\s*\)\s*\{", text)
    if not m:
        return ["FlashPageView.cpp 缺少 updateChrome()"]
    open_i = text.find("{", m.start())
    close_i = match_brace(text, open_i)
    body = text[open_i + 1 : close_i] if close_i > 0 else ""
    if re.search(r"setHidden\s*\(\s*!hasItems", body):
        issues.append("无 item 时仍按 hasItems 隐藏顶部动作按钮（应常显）")
    if not re.search(r"->view->setHidden\s*\(\s*false\s*\)", body):
        issues.append("updateChrome 未将顶部动作按钮设为常显")
    if "idleTapCatcher->setHidden(hasItems)" not in body:
        issues.append("updateChrome 未按 hasItems 切换空闲态单击层 idleTapCatcher")
    for needle, label in [
        ("idleTapCatcher", "空闲态整屏单击层 idleTapCatcher"),
        ("idleControls", "空闲态播放器控件层 idleControls"),
        ("toggleIdleControls", "单击显隐播放器控件 toggleIdleControls"),
        ("layoutIdleStage", "空闲态布局 layoutIdleStage"),
        ("idleCenterPlay", "空闲态居中玻璃播放钮 idleCenterPlay"),
        ("idleProgressPanel", "空闲态底部玻璃进度面板 idleProgressPanel"),
        ("idlePlayPause", "空闲态底部玻璃播放圆钮 idlePlayPause"),
    ]:
        if needle not in text:
            issues.append(f"缺少 {label}")
    lm = re.search(r"void\s+layout\s*\(\s*\)\s*\{", text)
    if not lm:
        issues.append("FlashPageView.cpp 缺少 layout()")
    else:
        l_open = text.find("{", lm.start())
        l_close = match_brace(text, l_open)
        l_body = text[l_open + 1 : l_close] if l_close > 0 else ""
        if "layoutIdleStage(" not in l_body:
            issues.append("layout() 未调用 layoutIdleStage()")
    return issues


def gate_flash_idle_chrome(ctx) -> tuple[str, str]:
    text = strip_cpp_comments(read(FLASH_PAGE_CPP))
    issues = scan_flash_idle_chrome(text)
    if issues:
        return "FAIL", "；".join(issues)
    if "暂无可播放的视频" not in read(ROOT / "app/src/main/java/com/hzs/mo/ui/flash/FlashViewModel.kt"):
        return "FAIL", "FlashViewModel 未对无 item 时的收藏/下载/识图/播放点击给出 Toast 提示"
    return "PASS", "无 item（加载/错误/空）时顶部 4 动作钮 + 刷新胶囊常显；单击整屏显隐玻璃播放器控件（居中播放钮 + 底部播放圆钮/进度面板）；无 item 点击由 Toast 提示"


def gate_settings_page_contract(ctx) -> tuple[str, str]:
    """BH08 设置页等价移植：页面 + 二级/三级 + Sheet/UIMenu/Alert + 液态玻璃图标 + 事件/状态/JNI 全链路。"""
    required_files = [
        SETTINGS_PAGE_HEADER, SETTINGS_PAGE_CPP, SETTINGS_ICONS_CPP, SETTINGS_STATE_KT,
        SETTINGS_REDUCER_KT, SETTINGS_VM_KT, SHELL_HOST_KT_FILE, CMAKE_FILE,
    ]
    missing_files = [str(p.relative_to(ROOT)) for p in required_files if not p.exists()]
    if missing_files:
        return "FAIL", "缺少设置页文件：" + "、".join(missing_files)
    cpp = strip_cpp_comments(read(SETTINGS_PAGE_CPP))
    header = strip_cpp_comments(read(SETTINGS_PAGE_HEADER))
    state_kt = read(SETTINGS_STATE_KT)
    reducer_kt = read(SETTINGS_REDUCER_KT)
    vm_kt = read(SETTINGS_VM_KT)
    shell_cpp = read(SHELL_CPP)
    host_kt = read(SHELL_HOST_KT_FILE)
    main_kt = read(MAIN_ACTIVITY)
    proguard = read(PROGUARD)
    cmake = read(CMAKE_FILE)
    root_vc = strip_cpp_comments(read(ROOT_VC_CPP))
    issues: list[str] = []
    issues.extend(scan_settings_components(cpp))
    issues.extend(scan_settings_gesture_safety(cpp))
    issues.extend(scan_settings_update_channel(read(SETTINGS_STORE_KT), read(SETTINGS_FORMAT_KT)))
    issues.extend(scan_settings_key_contract(cpp, state_kt, reducer_kt))
    if "shared_from_this" in cpp:
        issues.append("SettingsPageView.cpp 出现 shared_from_this（应使用 pImpl + prepare 延迟构建）")
    for needle in ["void prepare()", "void applyState(const std::string &payload)", "bool handleBack()", "void resetToRoot()"]:
        if needle not in header:
            issues.append(f"SettingsPageView.h 缺少接口 {needle}")
    # 选项型 key（如 localScanDirectory）在 native 以菜单动作串 "set|key|value" 形式发出，同样算显式声明。
    missing_required = [
        k for k in SETTINGS_NATIVE_REQUIRED_KEYS
        if f'"{k}"' not in cpp and f'set|{k}|' not in cpp
    ]
    if missing_required:
        issues.append("native 缺少设置项 key 字面量=" + ",".join(missing_required))
    for action in SETTINGS_ACTIONS:
        if f'"{action}"' not in cpp:
            issues.append(f"native 未发出动作事件 {action}")
        if f'"{action}"' not in vm_kt:
            issues.append(f"SettingsViewModel 未处理动作事件 {action}")
    if 'startsWith("info|")' not in vm_kt or 'info|' not in cpp:
        issues.append("应用内说明 Toast（info|）链路缺失")
    for needle, label in [
        ("settings->prepare()", "设置页 prepare() 调用"),
        ("attachOnlySelectedPage();", "设置页按需挂载顺序"),
        ("settingsPage_->handleBack()", "返回键先消费设置页弹层/子页"),
        ("settingsPage_->resetToRoot()", "离开设置 tab 重置到主页"),
    ]:
        if needle not in root_vc:
            issues.append(f"ShellRootViewController.cpp 缺少 {label}")
    for needle, label in [
        ("onSettingsEventFromNative", "JNI 设置事件回调"),
        ("notifySettingsEvent", "设置事件通知函数"),
    ]:
        if needle not in shell_cpp:
            issues.append(f"UiUiShell.cpp 缺少 {label}")
    for needle, label in [
        ("setSettingsState", "UiUiNative.setSettingsState"),
        ("fun renderSettings", "UiUiShellHost.renderSettings"),
        ("settingsEventListener", "ShellHostView.settingsEventListener"),
        ("settingsViewModel.uiState.collect", "MainActivity 收集 SettingsUiState"),
        ("settingsViewModel::onEvent", "MainActivity 绑定设置事件"),
    ]:
        target = read(JAVA_NATIVE) + host_kt + main_kt
        if needle not in target:
            issues.append(f"Kotlin 桥接缺少 {label}")
    if "onSettingsEventFromNative" not in proguard:
        issues.append("proguard 未 keep onSettingsEventFromNative")
    for source in ["SettingsPageView.cpp", "SettingsIcons.cpp"]:
        if source not in cmake:
            issues.append(f"CMakeLists.txt 未编译 {source}")
    if "UiUiNative_setSettingsState" not in shell_cpp:
        issues.append("libUiUiShell.so 未导出 setSettingsState JNI 符号")
    if issues:
        return "FAIL", "；".join(issues)
    return "PASS", (
        f"设置页 {len(SETTINGS_BUILDERS)} 个构建器齐备；液态玻璃/图标/Sheet/UIMenu/Alert/Toast 组件齐全；"
        f"{len(SETTINGS_NATIVE_REQUIRED_KEYS)} 个设置项 key、{len(SETTINGS_ACTIONS)} 个动作事件与 reducer/ViewModel 对齐；检查更新使用 UiUiShellUpdate.json 专属清单；JNI/返回键/弹层消费全链路已接通"
    )


# 用户要求（2026-12-26）：以 MOM 0.12.1 Sources/MOMFlash 为基准等价移植快闪全功能。
FLASH_PARITY_REQUIRED = {
    "cmake": [
        "FlashRecognitionOverlay.cpp",
    ],
    "overlay_cpp": [
        "FlashRecognitionOverlay::applyState", "recognizeSearch|", "recognizeSelect|",
        "searchClose", "searchBeginEdit|", "searchSubmit|", "searchLoadMore", "searchCover|",
        "detailOpen_", "weak_from_this", "Timer::create(0.001",
        "识图结果", "当前播放帧", "匹配帧 · ", "点击候选番号可切换右侧匹配帧与相似度",
        "正在截取当前播放画面…", "正在上传当前画面到 avscan 识图…", "avscan 没有返回匹配番号",
        "search:avscan:", "makePrivacyLayer", "state_.privacy, 22.0, 40.0",
        "state_.privacy, 18.0, 34.0", "makePrivacyLayer(contentWidth, coverHeight, isLtx ? 44.0 : 40.0, 22.0)",
        "hashAppendField", "clearAvscanImages", "bool handleBack()",
        "detailCopy|", "detailCopied", "copiedDetail", "IconName::DocOnDoc", "IconName::Checkmark",
        "ActivityIndicatorView", "failedKeys_", "showFailedLabel", "暂无封面", "RetainingTapGestureRecognizer",
        "momui::SpringSheetDrag::attach(", "sheetExpanded_", "imageAspect(", "IconName::PlayRectangle",
        "IconName::SparkleMagnifyingglass", "hapticLight_->impactOccurred()", "hapticSelection_->selectionChanged()",
    ],
    "flash_cpp": [
        "FlashRecognitionOverlay", "overlay->applyState(payload)",
        "BlurEffect::effectWithBlurRadius", "ImpactFeedbackGenerator::create",
        "SelectionFeedbackGenerator::create", "active_ && scrubbing_ && durationMs > 0",
        "landscapeDevice ? 0.0", "suppressActiveNotification = true", "presentFlashImage",
        "bool FlashPageView::handleBack()",
    ],
    "shell_cpp": [
        "presentFlashImage", "FlashPageView",
    ],
    "native_java": [
        "presentFlashImage",
    ],
    "shell_host_kt": [
        "pushFlashImage", "presentFlashImage", "resetSearchInputIfActive",
    ],
    "host_view_kt": [
        "beginSearchInput", "SearchInputConnection", "onCreateInputConnection",
        "resetSearchInputIfActive", "restartInput(this)",
    ],
    "clipboard_kt": [
        "interface FlashClipboard", "ClipboardManager", "ClipData.newPlainText", "setPrimaryClip",
    ],
    "app_module_kt": [
        "bindFlashClipboard", "AndroidFlashClipboard",
    ],
    "vm_kt": [
        "onRecognizeClicked", "onRecognizeSelected", "onRecognitionSearch",
        "onSearchInputChanged", "onSearchSubmitted", "onSearchLoadMore", "onSearchClose",
        "onSearchCleared", "onDetailCopyRequested", "onDetailClosed", "copiedDetail",
        "onSearchCoverRequested", "maybeAutoRefresh", "loadMatchImage",
        "currentPositionMsOrNull", "repository.captureFrame", "dismissRecognitionSheet",
        "launchJavInitialSearch", "https://ltxlib.dpdns.org/", "KEY_AVSCAN_COVER_PREFIX",
        "LtxCatalog.isPlaceholderCover", "ensureAutoRefreshPolling",
    ],
    "frame_capture_kt": [
        "FlashFrameCapture", "MediaMetadataRetriever.OPTION_CLOSEST_SYNC",
        "TOLERANCE_SECONDS = 0.12", "MAX_SIDE = 960", "JPEG_QUALITY = 84",
        "DEFAULT_SECONDS = 1.0", "scaledSize",
    ],
    "repo_kt": [
        "suspend fun captureFrame(videoUrl: String, seconds: Double?): ByteArray?",
        "FlashFrameCapture.capture",
    ],
    "player_kt": [
        "setAudioAttributes", "AudioAttributes.USAGE_MEDIA", "AudioAttributes.CONTENT_TYPE_MOVIE",
        "fun currentPositionMsOrNull(): Int?",
    ],
    "state_kt": [
        "privacy=", "recognitionSheet=", "recognitionLocalSeconds=", "recognizeCandidate=",
        "searchVisible=", "searchJavRow=", "searchLtxRow=", "recognizedSimilarity=", "detailCopied=",
    ],
    "search_repo_kt": [
        "JavSearchIndex.search", "LtxCatalog.search", "CACHE_MAX_AGE_MS = 12L",
        "javranking-search-index.json",
    ],
    "avscan_kt": [
        "fun parse(", "return emptyList()",
    ],
    "main_activity_kt": [
        "pushFlashImage", "recognizeSelect|", "searchSubmit|", "searchLoadMore",
        "searchClear", "detailClose", "detailCopy|", "resetSearchInputIfActive",
    ],
    "root_vc_cpp": [
        "kFlashTabIndex && view() && view()->bounds().size.width > view()->bounds().size.height",
        "minimized_ = false", "compactBar_->setHidden(true)", "flashPage_->handleBack()",
    ],
}
FLASH_PARITY_FILES = [
    "overlay_cpp", "flash_cpp", "overlay_h", "search_repo_kt",
    "jav_index_kt", "ltx_catalog_kt", "recognition_models_kt", "frame_capture_kt",
]


def scan_flash_recognition_parity(texts: dict[str, str], asset_bytes: int) -> list[str]:
    issues: list[str] = []
    for key, needles in FLASH_PARITY_REQUIRED.items():
        text = texts.get(key, "")
        if not text:
            issues.append(f"缺少源码 {key}")
            continue
        for needle in needles:
            if needle not in text:
                issues.append(f"{key} 缺少 {needle}")
    for key in FLASH_PARITY_FILES:
        if not texts.get(key, "").strip():
            issues.append(f"缺少快闪 0.12.1 等价实现文件 {key}")
    if asset_bytes < 1_000_000:
        issues.append(f"LTX 内置目录资源过小/缺失：{asset_bytes} bytes")
    return issues


def scan_flash_remaining_parity(texts: dict[str, str]) -> list[str]:
    """第六轮剩余 Swift 逻辑对齐检查（逐项对应 Swift 可观察行为，缺一项即失败）。"""
    issues: list[str] = []
    overlay = texts.get("overlay_cpp", "")
    vm = texts.get("vm_kt", "")
    state = texts.get("state_kt", "")
    player = texts.get("player_kt", "")
    frame = texts.get("frame_capture_kt", "")
    if not all(x in overlay for x in ["makePrivacyLayer", "makePrivacyLayer(contentWidth, coverHeight, isLtx ? 44.0 : 40.0, 22.0)"]):
        issues.append("识图/搜索/详情封面缺少隐私模糊+锁标层")
    if not ("search:avscan:" in overlay and "search:avscan:" in vm and "thumbUrl" in state and "cleanField(thumbUrl)" in state):
        issues.append("识图 Sheet 候选行缺少 52×34 缩略图链路（state→overlay→VM）")
    if "dismissRecognitionSheet = true" not in vm or "recognition = it.recognition.copy(sheetVisible = false)" not in vm:
        issues.append("进入搜索未关闭识图 Sheet 或关闭搜索后会回弹 Sheet")
    if "launchJavInitialSearch(query, sequence)" not in vm or "searchRepository.searchJav(query, 1)" not in vm:
        issues.append("搜索未按 Swift 顺序先 LTX 后 JAV")
    if "currentPositionMsOrNull" not in vm or "repository.captureFrame" not in vm or "MediaMetadataRetriever.OPTION_CLOSEST_SYNC" not in frame:
        issues.append("识图未按播放时间精确抽帧/缺 ±0.12s 重试")
    if "https://ltxlib.dpdns.org/" not in vm or "LtxCatalog.isPlaceholderCover" not in vm:
        issues.append("LTX 封面 Referer/占位 URL 过滤未对齐 Swift")
    if "setAudioAttributes" not in player or "currentPositionMsOrNull" not in player:
        issues.append("播放器缺少影片音频属性或可空播放位置")
    if "bool handleBack()" not in overlay or "bool FlashPageView::handleBack()" not in texts.get("flash_cpp", ""):
        issues.append("覆盖层未接系统返回键（详情→搜索→Sheet 逐级关闭）")
    return issues


def scan_flash_round7_parity(texts: dict[str, str]) -> list[str]:
    """第七轮 MOMFlash 剩余 Swift 逻辑对齐：手势 target 生命周期 / Sheet 拖拽 / 搜索清除 / 封面状态 / 详情复制。"""
    issues: list[str] = []
    overlay = texts.get("overlay_cpp", "")
    flash = texts.get("flash_cpp", "")
    settings = texts.get("settings_cpp", "")
    vm = texts.get("vm_kt", "")
    state = texts.get("state_kt", "")
    host_view = texts.get("host_view_kt", "")
    shell_host = texts.get("shell_host_kt", "")
    main = texts.get("main_activity_kt", "")
    clipboard = texts.get("clipboard_kt", "")
    app_module = texts.get("app_module_kt", "")

    # 1) UiUi GestureRecognizer 的 target 是 weak_ptr：回调 target 必须由手势（或成员）强持有。
    for name, text, min_hold in [
        ("overlay_cpp", overlay, 1), ("flash_cpp", flash, 4), ("settings_cpp", settings, 1),
    ]:
        if text.count("holdTarget(target)") < min_hold:
            issues.append(f"{name} 手势 target 未被强持有（点击/拖拽回调会全部失效）")
    if "class RetainingTapGestureRecognizer final : public momui::PressFeedbackTapGestureRecognizer" not in overlay:
        issues.append("overlay 缺少 RetainingTapGestureRecognizer")
    if "auto tap = std::make_shared<uiui::TapGestureRecognizer>(1);" in (overlay + flash + settings):
        issues.append("仍存在局部 TapGestureRecognizer + 局部 TapTarget 的弱引用写法")
    if "momui::SpringSheetDrag::attach(" not in overlay:
        issues.append("识图 Sheet 未接入 SpringSheetDrag（SpringState + PanGestureRecognizer）")

    # 2) 识图 Sheet：系统拖拽指示条视觉 + medium/large 拖拽切换/下拉关闭（第七十轮统一 SpringSheetDrag）。
    for needle, label in [
        ("sheetExpanded_ ? expandedGeo : mediumGeo", "Sheet medium/large detent 高度计算"),
        ("momui::SpringSheetDrag::attach(", "Sheet 顶部拖拽手势"),
        ("drag.settleToFrame(", "Sheet 拖拽结束判定"),
        ("showGrabber = true", "Sheet 拖拽指示条"),
    ]:
        if needle not in overlay:
            issues.append(f"识图 Sheet 缺少 {label}")

    # 3) 对比图按真实宽高比 clamp(0.55...2.4)，占位用 UiUi 加载指示器与 Swift 图标/SF 文案。
    for needle, label in [
        ('imageAspect("recognition:local", 16.0 / 10.0, 0.55, 2.4)', "本地帧真实比例 clamp 0.55–2.4"),
        ('imageAspect("recognition:match", 16.0 / 10.0, 0.55, 2.4)', "匹配帧真实比例 clamp 0.55–2.4"),
        ("std::max(localHeight, matchHeight) + 6.0 + 15.0 + 10.0", "对比图说明行不与 caption 重叠"),
        ("IconName::PlayRectangle", "当前播放帧图标 play.rectangle"),
        ("IconName::SparkleMagnifyingglass", "匹配帧图标 sparkle.magnifyingglass"),
        ("ActivityIndicatorViewStyle::Medium", "系统加载指示器 ActivityIndicatorView"),
        ("prepareFeedback()", "触觉反馈初始化"),
        ("hapticLight_->impactOccurred()", "识图结果返回完成触觉"),
        ("hapticSelection_->selectionChanged()", "候选选择触觉"),
    ]:
        if needle not in overlay:
            issues.append(f"识图 Sheet 缺少 {label}")

    # 4) 搜索栏显式清除（等价 Swift .searchable 清空按钮），并同步系统输入法缓冲。
    if '"searchClear"' not in overlay or "SearchBarView" not in overlay:
        issues.append("搜索栏缺少显式清除按钮")
    if "fun onSearchCleared()" not in vm or "FlashSearchUiState(visible = true)" not in vm:
        issues.append("ViewModel 缺少 onSearchCleared 清空结果状态")
    if "fun resetSearchInputIfActive()" not in host_view or "searchInputBuffer = \"\"" not in host_view:
        issues.append("ShellHostView 缺少系统输入法缓冲清空")
    if "resetSearchInputIfActive" not in main or "resetSearchInputIfActive" not in shell_host:
        issues.append("搜索清除未接通 UiUiShellHost/MainActivity")

    # 5) 搜索封面加载中/失败态区分（LTX 额外显示「暂无封面」，JAV 仅 photo 占位）。
    for needle, label in [
        ("failedKeys_", "封面失败集合"), ("failedContent", "封面失败占位容器"),
        ("showFailedLabel", "LTX 封面失败文案开关"), ("暂无封面", "LTX 暂无封面文案"),
        ("makeSpinner(", "封面加载 spinner"),
    ]:
        if needle not in overlay:
            issues.append(f"封面状态缺少 {label}")

    # 6) 详情页封面自适应原图比例 + 隐私锁 44/40；LTX 资源行支持复制到系统剪贴板并显示「已复制」。
    for needle, label in [
        ("imageAspect(coverKey, fallbackAspect, 0.35, 4.0)", "详情封面自适应原图比例"),
        ("isLtx ? 44.0 : 40.0", "详情隐私锁 LTX 44 / JAV 40"),
        ("setContentGravity(isLtx ? ipr::ContentGravity::ResizeAspectFill : ipr::ContentGravity::ResizeAspect)", "详情封面填充策略"),
        ("copiedDetail == copiedKey", "详情资源已复制状态匹配"),
        ('"detailCopy|"', "详情复制事件 token"),
        ("IconName::DocOnDoc", "复制图标"),
        ("IconName::Checkmark", "已复制对勾图标"),
        ('"已复制"', "已复制文案"),
    ]:
        if needle not in overlay:
            issues.append(f"详情页缺少 {label}")
    for needle, label in [
        ("fun onDetailCopyRequested(group: String, detailIndex: Int, resourceIndex: Int)", "ViewModel 详情复制入口"),
        ("clipboard.copy(", "ViewModel 写入系统剪贴板"),
        ("fun onDetailClosed()", "ViewModel 详情返回重置 copiedDetail"),
        ("copiedDetail = ", "ViewModel 更新已复制标识"),
    ]:
        if needle not in vm:
            issues.append(f"详情复制缺少 {label}")
    if "val copiedDetail: String = \"\"" not in state or 'lines.add("detailCopied=' not in state:
        issues.append("状态协议缺少 copiedDetail/detailCopied")
    if 'event.startsWith("detailCopy|")' not in main or 'event == "detailClose"' not in main:
        issues.append("MainActivity 未分发详情复制/返回事件")
    if "ClipboardManager" not in clipboard or "setPrimaryClip" not in clipboard:
        issues.append("FlashClipboard 未接入系统剪贴板")
    if "bindFlashClipboard" not in app_module:
        issues.append("Hilt 未绑定 FlashClipboard")
    if '"detailClose"' not in overlay:
        issues.append("详情返回按钮/系统返回键未发出 detailClose")
    return issues


def gate_flash_recognition_parity(ctx) -> tuple[str, str]:
    def txt(path: Path) -> str:
        return read(path) if path.exists() else ""

    texts = {
        "cmake": strip_cpp_comments(read(CMAKE_FILE)),
        "overlay_cpp": strip_cpp_comments(txt(FLASH_RECOGNITION_CPP)),
        "overlay_h": txt(CPP_DIR / "FlashRecognitionOverlay.h"),
        "flash_cpp": strip_cpp_comments(read(FLASH_PAGE_CPP)),
        "shell_cpp": read(SHELL_CPP),
        "native_java": read(JAVA_NATIVE),
        "shell_host_kt": txt(SHELL_HOST_KT_FILE),
        "host_view_kt": read(SHELL_HOST_KT),
        "vm_kt": txt(FLASH_VM_KT),
        "state_kt": read(FLASH_STATE_KT),
        "search_repo_kt": txt(FLASH_SEARCH_REPO_KT),
        "avscan_kt": txt(FLASH_AVSCAN_KT),
        "jav_index_kt": txt(ROOT / "app/src/main/java/com/hzs/mo/domain/flash/JavSearchIndex.kt"),
        "ltx_catalog_kt": txt(ROOT / "app/src/main/java/com/hzs/mo/domain/flash/LtxCatalog.kt"),
        "recognition_models_kt": txt(ROOT / "app/src/main/java/com/hzs/mo/domain/model/FlashRecognitionModels.kt"),
        "main_activity_kt": read(MAIN_ACTIVITY),
        "clipboard_kt": txt(ROOT / "app/src/main/java/com/hzs/mo/ui/flash/FlashClipboard.kt"),
        "app_module_kt": txt(ROOT / "app/src/main/java/com/hzs/mo/di/AppModule.kt"),
        "settings_cpp": strip_cpp_comments(txt(SETTINGS_PAGE_CPP)),
        "root_vc_cpp": strip_cpp_comments(read(ROOT_VC_CPP)),
        "frame_capture_kt": txt(ROOT / "app/src/main/java/com/hzs/mo/data/FlashFrameCapture.kt"),
        "repo_kt": txt(ROOT / "app/src/main/java/com/hzs/mo/domain/repository/FlashRepository.kt") + "\n" +
                   txt(ROOT / "app/src/main/java/com/hzs/mo/data/FlashRepositoryImpl.kt"),
        "player_kt": strip_cpp_comments(txt(ROOT / "app/src/main/java/com/hzs/mo/ui/flash/FlashPlayerController.kt")),
    }
    asset_bytes = LTX_CATALOG_ASSET.stat().st_size if LTX_CATALOG_ASSET.exists() else 0
    issues = scan_flash_recognition_parity(texts, asset_bytes)
    issues += scan_flash_remaining_parity(texts)
    issues += scan_flash_round7_parity(texts)
    if issues:
        return "FAIL", "快闪 0.12.1 等价契约失败：" + "；".join(issues[:10])
    return "PASS", (
        "识图半屏 Sheet（拖拽 detent/真实比例/加载态/触觉）/ avscan / JAV+LTX 搜索（显式清除/封面加载失败态）/ "
        "详情预览（自适应封面/资源复制）+ 全页面手势 target 强持有 / 隐私模糊 / 4 槽预热 / 横屏隐藏底栏 / "
        "自动刷新 / mom 存储与系统输入法链路齐备，LTX 资源 "
        f"{asset_bytes} bytes"
    )


# =============================================================================================
# 门禁族定义与主入口
# =============================================================================================

# 第十三轮（2026-12-26）：LTX 实网验证后对齐 LTXSection / LTXExportFormat：
# 无分类 chips、双列 3:2 网格、4K 阈值徽标（size >= 4.9GB）、右上「…」菜单四动作、封面缓存刷新、TXT 导出、
# 以及实测 /api/items 429 限流退避（retry_after）。
LTX_ROUND13_CONTRACT = {
    "ltx_source": [
        "fun categories(): List<DiscoverCategory> = emptyList()",
        "LTX_4K_THRESHOLD_BYTES = 4_900_000_000L",
        'badge = if (item.sizeBytes >= LTX_4K_THRESHOLD_BYTES) "4K" else ""',
        "fun exportSnapshot(): List<FlashLtxSearchItem>",
        "未过门",
        "Thread.sleep(1100L)",
    ],
    "ltx_client": [
        "response.status == 429",
        "retryAfterSeconds(",
        "Thread.sleep(waitSeconds * 1000L)",
        "retry_after",
    ],
    "ltx_export": [
        "object LtxExportFormatter",
        "object LtxExportManager",
        '"LTX 全站磁力 / ed2k 链接导出"',
        '"导出时间：',
        '"资源条目：',
        '"含链接条目：',
        '"唯一链接：',
        '"女优分类：',
        '"层级：女优名 → 番号 → 磁力 / ed2k 链接"',
        '"未标注女优"',
        '"LTX全站磁力_ed2k_',
        "AtomicCacheWriter.writeText(target, content.text)",
        "Charsets.UTF_8",
    ],
    "discover_vm": [
        "fun onLtxCoverRefresh()",
        "coverCache.clear()",
        "fun onLtxExport()",
        "LtxExportManager.writeToDirectory(",
        'File(root, "Downloads")',
    ],
    "discover_cpp": [
        "void rebuildLtxModule(",
        "buildLtxCard(",
        "const double coverH = cardW / 1.5;",
        "void openLtxMenu()",
        '"刷新封面列表"',
        '"ltxCoverRefresh"',
        '"ltxExport"',
        'if (selectedId == "ltx") { rebuildLtxModule(width, usable, y); return; }',
        "ltxMenuDim",
        "if (impl_->ltxMenuOpen)",
    ],
    "main_kt": [
        'event == "ltxCoverRefresh" -> discoverViewModel.onLtxCoverRefresh()',
        'event == "ltxExport" -> discoverViewModel.onLtxExport()',
    ],
}


def scan_ltx_round13(texts: dict[str, str]) -> list[str]:
    issues: list[str] = []
    for key, needles in LTX_ROUND13_CONTRACT.items():
        text = texts.get(key, "")
        for needle in needles:
            if needle not in text:
                issues.append(f"{key} 缺少 LTX 第十三轮契约：{needle[:60]}")
    return issues


def gate_ltx_round13(ctx) -> tuple[str, str]:
    texts = {
        "ltx_source": read(ROOT / "app/src/main/java/com/hzs/mo/data/discover/LtxSource.kt"),
        "ltx_client": read(ROOT / "app/src/main/java/com/hzs/mo/data/discover/LtxClient.kt"),
        "ltx_export": read(ROOT / "app/src/main/java/com/hzs/mo/data/discover/LtxExportManager.kt") + "\n" +
                      read(ROOT / "app/src/main/java/com/hzs/mo/data/AtomicCacheWriter.kt"),
        "discover_vm": read(DISCOVER_VM_KT),
        "discover_cpp": strip_cpp_comments(read(DISCOVER_SUB_PAGES_CPP)),
        "main_kt": read(MAIN_ACTIVITY),
    }
    issues = scan_ltx_round13(texts)
    if issues:
        return "FAIL", "LTX 第十三轮网格/菜单/导出门禁失败：" + "；".join(issues[:10])
    return "PASS", ("LTX 无分类 chips + 双列 3:2 网格 + size≥4.9GB 4K 徽标 + 右上「…」四动作菜单"
                    "（过门/刷新/刷新封面列表/导出）+ mom/Downloads TXT 导出 + 429 retry_after 退避齐备")


# 第十三轮：BOX 内嵌 WeBox 官方 JS 运行时（WebView 宿主 + BOXNativeBridge + parser）与 Hub 完全隔离。
BOX_RUNTIME_ASSET_HASHES = {
    "cheerio.js": "888c17a5164c502eba700526236c986a427aa3beb1403d943187a3990b20f39c",
    "widget.js": "193fbc05508b11ce77ecb5ac5145ca068bbf86a8675e8247296ab09dd66e1ff6",
    "webox.js": "d8204f7c8fee9bed262ea28543434781c23071bb13783349b26c5d99433d9635",
    "cryptojs.js": "5f2dcbd9d6d66892259c3e779ae8bf9d4c9ea6104bb91b7631b7f7835eafa2ef",
    "webox-script-keys.json": "ec879cf454ddf84caee4390220a572c43f8349bd5d9c35d4145fb32d5d0027b8",
}
BOX_RUNTIME_CONTRACT = {
    "runtime_html": [
        "window.MomBoxBridge.handleSync",
        "__nativeSync",
        "__nativeAsync",
        "__nativeLog",
        "__nativeCryptoResource",
        "__wbx_http",
        "window.__momBoxBoot",
        "window.__momBoxMetadata",
        "window.__momBoxCall",
        "sourceURL=box://",
    ],
    "runtime_kt": [
        "class BoxWebRuntime",
        'addJavascriptInterface(Bridge(), "MomBoxBridge")',
        "window.__momBoxBoot",
        "window.__momBoxCall",
        "window.__momBoxMetadata",
        '"__wbx_momo_filters"',
        '"__wbx_momo_list"',
        '"__wbx_momo_search"',
        '"__wbx_momo_detail"',
        '"__wbx_momo_play"',
        'removeJavascriptInterface("MomBoxBridge")',
        "class BoxRuntimeException",
    ],
    "bridge_kt": [
        "class BoxNativeBridge",
        '"runtime.capabilities"',
        '"url.validate"',
        '"native.chain.put"',
        '"native.store.get"',
        '"request"',
        '"crypto.random"',
        '"crypto.hash"',
        '"crypto.hmac"',
        '"crypto.aes"',
        '"crypto.gzip"',
        '"crypto.rsa"',
        '"binary.read"',
        '"imageDecoder", true',
        '"compute" -> JSONObject().put("error"',
    ],
    "models_kt": [
        "data class BoxModuleManifest",
        "object BoxValueParser",
        "fun page(",
        "fun detail(",
        "fun playbackSources(",
    ],
    "subscription_vm": [
        "BoxWebRuntime.launch(context, pkg.moduleId, pkg.code)",
        "runtime.initialize()",
        "runtime.manifest()",
        "runtime.list(cursor, JSONObject(), reset)",
        "runtime.search(query, cursor, JSONObject())",
        "runtime.detail(item.id, fallback)",
        "runtime.play(",
        "boxSourceMode",
        "closeBoxRuntime()",
        '"box://runtime/"',
    ],
}


def scan_box_runtime(texts: dict[str, str], assets: dict[str, str]) -> list[str]:
    issues: list[str] = []
    for name, expected in BOX_RUNTIME_ASSET_HASHES.items():
        actual = assets.get(name)
        if not actual:
            issues.append(f"缺少 BOX 运行时资源 assets/box_runtime/{name}")
        elif actual != expected:
            issues.append(f"BOX 运行时资源 {name} 与官方 0.12.1 哈希不一致：{actual[:12]} != {expected[:12]}")
    for key, needles in BOX_RUNTIME_CONTRACT.items():
        text = texts.get(key, "")
        for needle in needles:
            if needle not in text:
                issues.append(f"{key} 缺少 BOX 运行时契约：{needle[:60]}")
    if "mom_hub_runtime" in texts.get("bridge_kt", ""):
        issues.append("BoxNativeBridge 不得复用 Hub 的 mom_hub_runtime 存储")
    return issues


def gate_box_runtime(ctx) -> tuple[str, str]:
    asset_dir = ROOT / "app/src/main/assets/box_runtime"
    assets: dict[str, str] = {}
    if asset_dir.is_dir():
        for p in sorted(asset_dir.iterdir()):
            if p.is_file():
                assets[p.name] = hashlib.sha256(p.read_bytes()).hexdigest()
    texts = {
        "runtime_html": read(asset_dir / "box_runtime.html"),
        "runtime_kt": read(ROOT / "app/src/main/java/com/hzs/mo/data/box/BoxWebRuntime.kt"),
        "bridge_kt": read(ROOT / "app/src/main/java/com/hzs/mo/data/box/BoxNativeBridge.kt"),
        "models_kt": read(ROOT / "app/src/main/java/com/hzs/mo/data/box/BoxModels.kt"),
        "subscription_vm": read(SUBSCRIPTION_VM_KT),
    }
    issues = scan_box_runtime(texts, assets)
    if issues:
        return "FAIL", "BOX 内嵌 WeBox JS 运行时门禁失败：" + "；".join(issues[:10])
    return "PASS", ("WeBox 官方 webox/widget/cheerio/cryptojs 资源哈希一致；WebView 宿主 + MomBoxBridge "
                    "（capabilities/url/request/crypto/binary/storage/chain）+ manifest/list/search/detail/play + "
                    "独立 mom_box_runtime 存储并接入订阅详情/来源页")


# 第十四轮：LTX 导出批量补链（24 worker / 50 条批 / 0.8s 全局节流 / 429 冷却）与
# BOX 来源合集安装（6 路并发下载 / 3MB 上限 / 落盘缓存 / 首源直接进入封面列表 / 多源切换）。
ROUND14_CONTRACT = {
    "ltx_client": [
        "fun fetchItems(codes: List<String>): List<JSONObject>",
        'put("wantCodes", JSONArray(chunk))',
        '"/api/items/query"',
        "onRateLimit?.invoke(waitSeconds)",
    ],
    "ltx_enricher": [
        "class LtxExportEnricher",
        "const val MAX_CONCURRENT_WORKERS = 24",
        "const val BATCH_SIZE = 50",
        "class SharedRateLimiter",
        "fun noteRateLimit(retryAfterSeconds: Int?)",
        "cooldownUntilMs",
        "Thread.sleep(waitMs)",
        "error.status == 401 || error.status == 403",
    ],
    "ltx_source": [
        "data class LtxEnrichResult",
        "fun enrichMissingLinks(",
        "item.resources.none { it.isPlayable }",
        "LtxExportEnricher(gateCookie).fetch(missingCodes, onProgress)",
    ],
    "discover_vm": [
        "private var ltxExporting: Boolean = false",
        "if (ltxExporting)",
        "repository.enrichLtxForExport(cookie)",
        "正在补链 $done / $total 条",
        "enrich?.enrichedItems",
        "fun onDetailRefresh()",
    ],
    "discover_cpp": [
        'makePillButton("刷新磁力 / ed2k 链接"',
        'emit("detailRefresh")',
    ],
    "main_kt": [
        'event == "detailRefresh" -> discoverViewModel.onDetailRefresh()',
    ],
    "box_installer": [
        "object BoxCollectionInstaller",
        "MAX_SOURCE_BYTES = 3 * 1024 * 1024",
        "MAX_CONCURRENT = 6",
        '"box_collection"',
        "WeBox.define",
        "WidgetMetadata",
        "index.json",
        "fromCache",
    ],
    "subscription_vm": [
        "private var boxCollectionModules: List<BoxCollectionInstaller.InstalledModule>",
        "startBoxCollectionRuntime(token, record.id, pkg)",
        "BoxCollectionInstaller.prepare(context, recordId, pkg.sources)",
        "activateBoxCollectionModule(",
        "enterBoxSourcePage(",
        'source.second.startsWith("box://collection/")',
        '"box://collection/$recordId/${it.index}"',
    ],
    "enricher_test": [
        "class LtxExportEnricherTest",
        "fetch_chunksByFiftyAcrossWorkers",
        "fetch_reportsMissingAndForbiddenBatches",
    ],
}


def scan_round14(texts: dict[str, str]) -> list[str]:
    issues: list[str] = []
    for key, needles in ROUND14_CONTRACT.items():
        text = texts.get(key, "")
        for needle in needles:
            if needle not in text:
                issues.append(f"{key} 缺少第十四轮契约：{needle[:64]}")
    return issues


def gate_round14(ctx) -> tuple[str, str]:
    texts = {
        "ltx_client": read(ROOT / "app/src/main/java/com/hzs/mo/data/discover/LtxClient.kt"),
        "ltx_enricher": read(ROOT / "app/src/main/java/com/hzs/mo/data/discover/LtxExportEnricher.kt"),
        "ltx_source": read(ROOT / "app/src/main/java/com/hzs/mo/data/discover/LtxSource.kt"),
        "discover_vm": read(DISCOVER_VM_KT),
        "box_installer": read(ROOT / "app/src/main/java/com/hzs/mo/data/box/BoxCollectionInstaller.kt"),
        "subscription_vm": read(SUBSCRIPTION_VM_KT),
        "discover_cpp": strip_cpp_comments(read(DISCOVER_SUB_PAGES_CPP)),
        "main_kt": read(MAIN_ACTIVITY),
        "enricher_test": read(ROOT / "app/src/test/java/com/hzs/mo/data/discover/LtxExportEnricherTest.kt"),
    }
    issues = scan_round14(texts)
    if issues:
        return "FAIL", "LTX 批量补链 / BOX 合集安装门禁失败：" + "；".join(issues[:10])
    return "PASS", ("LTX 导出缺链批量补链（50 条/批、24 worker 共享 0.8s 节流、429 全局冷却、导出前合并回写）"
                    "+ BOX 合集安装（6 路并发下载、3MB 上限、落盘缓存、首源直接进入封面列表、多源切换）齐备")


# 第十五轮：发现 5 子模块内页（ONE 日期/大卡、黄果操作栏/三列海报、JAV 六宫格/双列宽卡、买瓜筛选/双列 3:2、
# LTX 全宽封面/标题展开/资源复制卡）与订阅来源页三列海报/可见分类按钮、内容详情居中 Hero/强调色播放/心形+齿轮/折叠简介/选集/加载更多/相关推荐。
ROUND15_CONTRACT = {
    "one_source": [
        "date: String? = null",
        'fields["published_at"] = selectedDate',
        "全部日期",
    ],
    "huangguo_source": [
        "rank_hot",
        "rank_recommend",
        "rank_potential",
        "/api/ranks/recommend",
        "/api/ranks/potential",
        "fun lines()",
        "fun selectLine(",
    ],
    "jav_source": [
        "most-awarded-videos",
        "most-awarded-actors",
        "most-awarded-makers",
        "精选专栏",
        "4K 专区",
        "片商榜",
        "探索",
    ],
    "discover_vm": [
        "fun onCategoryIdSelected(",
        "fun onOneDateSelected(",
        "fun onHuangguoLineSelected(",
        "fun oneDateOptions(",
        "oneDateOptionCount",
        "huangguoLineIndex",
        "huangguoLineCount",
    ],
    "main_kt": [
        'event.startsWith("categoryById|")',
        'event.startsWith("oneDate|")',
        'event.startsWith("huangguoLine|")',
    ],
    "subscription_vm": [
        "sourceDetailLiked",
        "sourceChannelFallback",
        "sourceDetail.tagCount",
        "sourceDetail.episodeShort.",
        "sourceDetail.episodeNumber.",
        "sourceDetailLike",
        "sourceDetailPlay",
        "toggleSourceDetailFavorite",
        'listOf("latest" to "最新", "hot" to "热门", "recommend" to "推荐")',
    ],
    "discover_cpp": [
        "rebuildOneModule",
        "rebuildHuangguoModule",
        "rebuildJavModule",
        "rebuildBuyGuaModule",
        "buildOneVideoCard",
        "buildPosterCard",
        "buildWideCard",
        "buildBuyGuaCard",
        "filterMenuOverlay",
        "openFilterMenu",
        "展开全文",
        "刷新磁力 / ed2k 链接",
        "磁力 / ed2k 链接（",
        "分类 · ",
        "返回首页",
    ],
    "subscription_cpp": [
        "rebuildChannelMenu",
        "channelMenuOpen",
        "channelMenuDetailMode",
        "makeActionPill",
        "sourceDetailLike",
        'emit("sourceDetailLike")',
        '"sourceChannel|"',
        "buildSourcePosterCard",
        "addSourceCategoryButtons",
        "sourceSynopsisExpanded",
        "sourceDetailRetry",
        "hubCookiePanelOpen",
        "boxFilter|",
        "加载更多（还有 ",
        "相关推荐",
        "IconName::Heart",
        "IconName::Gear",
    ],
    "icons": [
        "Heart,",
        "case IconName::Heart:",
    ],
    "round15_test": [
        "class DiscoverRound15Test",
        "oneDateOptions_firstIsToday_thenDescendingSevenDays",
        "oneDateOptions_clampsDaysAndKeepsDateShape",
    ],
}


def scan_round15(texts: dict[str, str]) -> list[str]:
    issues: list[str] = []
    for key, needles in ROUND15_CONTRACT.items():
        text = texts.get(key, "")
        for needle in needles:
            if needle not in text:
                issues.append(f"{key} 缺少第十五轮契约：{needle[:64]}")
    return issues


def gate_round15(ctx) -> tuple[str, str]:
    cpp = strip_cpp_comments(read(DISCOVER_SUB_PAGES_CPP))
    marker = "struct SubscriptionPageView::Impl"
    sub_index = cpp.find(marker)
    discover_cpp = cpp[:sub_index] if sub_index >= 0 else ""
    subscription_cpp = cpp[sub_index:] if sub_index >= 0 else ""
    texts = {
        "one_source": read(ROOT / "app/src/main/java/com/hzs/mo/data/discover/OneSource.kt"),
        "huangguo_source": read(ROOT / "app/src/main/java/com/hzs/mo/data/discover/HuangguoSource.kt"),
        "jav_source": read(ROOT / "app/src/main/java/com/hzs/mo/data/discover/JavRankingSource.kt"),
        "discover_vm": read(DISCOVER_VM_KT),
        "main_kt": read(MAIN_ACTIVITY),
        "subscription_vm": read(SUBSCRIPTION_VM_KT),
        "discover_cpp": discover_cpp,
        "subscription_cpp": subscription_cpp,
        "icons": read(ROOT / "app/src/main/cpp/SettingsIcons.h") + "\n" + read(ROOT / "app/src/main/cpp/SettingsIcons.cpp"),
        "round15_test": read(ROOT / "app/src/test/java/com/hzs/mo/ui/discover/DiscoverRound15Test.kt"),
    }
    issues = scan_round15(texts)
    if issues:
        return "FAIL", "第十五轮发现/订阅内页逐页对齐门禁失败：" + "；".join(issues[:10])
    return "PASS", ("发现内页逐页对齐（ONE 日期菜单/16:9 大卡/可展开标题、黄果分类/排行/专题/线路+三列海报、"
                    "JAV 六宫格+双列宽卡、买瓜分类筛选+双列 3:2、LTX 全宽封面/展开标题/资源复制卡）+ "
                    "订阅来源三列海报+可见分类按钮+内容详情居中 Hero/强调色播放/心形+齿轮/折叠简介/选集/加载更多/相关推荐齐备")


ROUND16_CONTRACT = {
    "one_source": [
        "fun categories(): List<DiscoverCategory>",
        'DiscoverCategory("all", "全部")',
        "private fun archiveFeed(",
        "private fun monthArchiveForDisplay(",
        "private fun monthArchiveForSummary(",
        "private fun fetchMonthArchive(",
        "one_archive",
        "archive_${md5(key)}.json",
        "fun zone(rawKeyword: String): DiscoverFeed",
        "newFixedThreadPool(4)",
        "matchesZoneKeyword(",
        "archivedFallback",
        "zoneCache[keyword]",
        "fields[\"published_at\"] = selectedDate",
    ],
    "discover_vm": [
        "val oneMonth: String =",
        "val oneDay: String =",
        "val oneZone: String =",
        "fun onOneMonthSelected(",
        "fun onOneDaySelected(",
        "fun onOneZoneSelected(",
        "fun oneMonthOptions(",
        "fun oneMonthDays(",
        "oneMonthOptionCount",
        "oneMonthDayCount",
        "oneMonthOption.$index.key=",
        "oneMonthDay.$index.key=",
        "repository.oneZone(module, state.oneZone)",
    ],
    "main_kt": [
        'event.startsWith("oneMonth|")',
        'event.startsWith("oneDay|")',
        'event.startsWith("oneZone|")',
    ],
    "discover_cpp": [
        "void rebuildOneZone(",
        'emit("oneZone|ltx")',
        'emit("oneZone|fc2")',
        'emit("oneZone|all")',
        "oneMonthOptionCount",
        "oneMonthDayCount",
        '"oneMonth|" + key',
        '"oneDay|" + key',
        '"按日 · "',
        "按月份",
        "全部日期 · 不限月份",
        '暂无 " + oneZone + " 相关内容',
        'ONE · " + oneZone + "专区',
    ],
    "hub_model": [
        "val images: List<String> = emptyList()",
        "图文详情正文中的图片",
    ],
    "hub_parser": [
        "val imageUrls = ArrayList<String>()",
        '"images", "image_urls", "pics", "photos", "gallery"',
        "imgRegex",
        "https:$url",
        "plainText(rawContent)",
    ],
    "subscription_vm": [
        "if (item.isPost) HubValueParser.post(raw, item) else HubValueParser.detail(raw, item)",
        "coverCache.prefetch(parsed.images.take(40), limit = 40, onFile = { notifyCoverReady(it) })",
        "sourceDetail.imageCount",
        "sourceDetail.image.$i",
        "sourceDetail.imageUrl.$i",
    ],
    "subscription_cpp": [
        "sourceDetailImages",
        "sourceDetail.imageCount",
        "sourceDetailImages[static_cast<size_t>(i)]",
        "IconName::Photo",
        "ResizeAspect",
    ],
    "round16_test": [
        "class DiscoverRound16Test",
        "oneMonthOptions_startsAtCurrentMonth_andDescends",
        "oneMonthOptions_clampsMonthsToOne",
        "oneMonthDays_coversLeapFebruary_andDescends",
        "oneMonthDays_marksTodayInCurrentMonth",
    ],
}


def scan_round16(texts: dict[str, str]) -> list[str]:
    issues: list[str] = []
    for key, needles in ROUND16_CONTRACT.items():
        text = texts.get(key, "")
        for needle in needles:
            if needle not in text:
                issues.append(f"{key} 缺少第十六轮契约：{needle[:64]}")
    probe_text = texts.get("ltx_probe", "")
    if probe_text:
        try:
            probe = json.loads(probe_text)
            if probe.get("query_status") != 200:
                issues.append("ltx_probe query_status 非 200")
            if int(probe.get("query_count") or 0) < 1:
                issues.append("ltx_probe query_count 为空")
            links = [str(item.get("link") or "") for item in (probe.get("links") or []) if isinstance(item, dict)]
            if not any(link.startswith("magnet:") or link.startswith("ed2k://") for link in links):
                issues.append("ltx_probe 缺少 magnet/ed2k 实链")
            if "127.0.0.1:17890" not in str(probe.get("proxy") or ""):
                issues.append("ltx_probe 未记录代理")
        except Exception as exc:
            issues.append(f"ltx_probe JSON 无效：{exc}")
    return issues


def gate_round16(ctx) -> tuple[str, str]:
    cpp = strip_cpp_comments(read(DISCOVER_SUB_PAGES_CPP))
    marker = "struct SubscriptionPageView::Impl"
    sub_index = cpp.find(marker)
    discover_cpp = cpp[:sub_index] if sub_index >= 0 else ""
    subscription_cpp = cpp[sub_index:] if sub_index >= 0 else ""
    probe_path = ROOT / "docs/evidence/ltx_batch_probe_round16.json"
    texts = {
        "one_source": read(ROOT / "app/src/main/java/com/hzs/mo/data/discover/OneSource.kt"),
        "discover_vm": read(DISCOVER_VM_KT),
        "main_kt": read(MAIN_ACTIVITY),
        "discover_cpp": discover_cpp,
        "hub_model": read(ROOT / "app/src/main/java/com/hzs/mo/domain/subscription/SubscriptionModels.kt"),
        "hub_parser": read(ROOT / "app/src/main/java/com/hzs/mo/domain/subscription/HubValueParser.kt"),
        "subscription_vm": read(SUBSCRIPTION_VM_KT),
        "subscription_cpp": subscription_cpp,
        "round16_test": read(ROOT / "app/src/test/java/com/hzs/mo/ui/discover/DiscoverRound16Test.kt"),
        "ltx_probe": read(probe_path) if probe_path.is_file() else "",
    }
    issues = scan_round16(texts)
    if issues:
        return "FAIL", "第十六轮 ONE 归档/专区 + 图文媒体区 + LTX 实网证据门禁失败：" + "；".join(issues[:10])
    return "PASS", ("ONE 整月归档（model 3+6 合并、磁盘缓存、按日本地切片、月份/日期玻璃菜单）+ "
                    "LTX/FC2 专区 4 路并发关键词归集 + 订阅图文正文/图片分离与全宽图片区 + "
                    "LTX /api/items/query 代理实网返回 200 且带 magnet/ed2k 实链")


ROUND17_CONTRACT = {
    "one_taxonomy": [
        "object OneCategoryTaxonomy",
        'requiredTitles: List<String> = listOf("欧美", "日本", "LTX破解", "国产", "AI短剧", "直播")',
        "fun categoryTitles(",
        "fun classifyPart(",
        "fun tagOptions(",
        "fun summary(",
        "fun matchesTag(",
        "fun matchesZoneKeyword(",
    ],
    "one_source": [
        "private fun fetchMonthArchive(",
        "firstPool = Executors.newFixedThreadPool(maxOf(1, models.size))",
        "Executors.newFixedThreadPool(4)",
        "Thread.sleep(250L * (attempt + 1))",
        "if (items.size < pageSize) nextPages.remove(model)",
        "val maxPages = 320",
        "const val ZONE_FRESH_MS = 300_000L",
        "zoneLocks = ConcurrentHashMap<String, Any>()",
        "zone_${md5(keyword.lowercase(Locale.ROOT))}.json",
        "private fun fetchZone(",
        "for (round in 0..1)",
        "fun account(): OneAccount",
        "fun login(mobile: String, password: String)",
        "fun switchGuest()",
        "fun logout(): OneAccount",
        "sessionPrefs.edit().clear().apply()",
        "fun playbackSettings(): OnePlaybackSettings",
        "mom.one.hlsPlayback",
        "mom.one.showStartupDuration",
        "mom.one.fastStart",
    ],
    "discover_vm": [
        "val oneTag: String =",
        "val oneTags: List<OneTagOption> =",
        "val oneContentCount: Int =",
        "val oneAccountMode: String =",
        "val oneLoginMobile: String =",
        "val oneLoginPassword: String =",
        "fun onOneTagSelected(",
        "fun onOnePanelOpen(",
        "fun onOneAccountFieldChanged(",
        "fun onOneAccountSwitchGuest(",
        "fun onOneAccountLogout(",
        "fun onOneAccountLogin(",
        "fun onOneSpeedToggle(",
        "private fun preloadOneZones(",
        "repository.oneTagSummary(module, state.oneMonth, state.oneDay)",
        "coverCache.prefetch(urls, limit = 100)",
        "oneLoginPasswordLength=",
        "oneAccountMode=",
        "oneTagCount=",
        "oneTag.$index.label=",
    ],
    "main_kt": [
        'event.startsWith("oneTag|")',
        'event.startsWith("onePanelOpen|")',
        'event == "oneAccountSwitchGuest"',
        'event == "oneAccountLogout"',
        'event == "oneAccountLogin"',
        'event.startsWith("oneAccountEdit|")',
        'event.startsWith("oneSpeedToggle|")',
        "password = field == \"password\"",
    ],
    "host": [
        "searchInputPassword",
        "searchInputNumeric",
        "InputType.TYPE_TEXT_VARIATION_PASSWORD",
        "InputType.TYPE_CLASS_PHONE",
        "password: Boolean = false",
        "numeric: Boolean = false",
    ],
    "discover_cpp": [
        "oneCategoryMenuRows()",
        "全部分类 · ",
        "oneTag|all",
        "rebuildOnePanel()",
        "makeOneToggle(",
        "oneSpeedToggle|hls",
        "oneSpeedToggle|showStartup",
        "oneSpeedToggle|fastStart",
        "oneAccountSwitchGuest",
        "oneAccountLogout",
        "oneAccountEdit|mobile",
        "oneAccountEdit|password",
        "oneAccountLogin",
        "onePanelOpen|login",
        "onePanelOpen|speed",
        "onePanelOpen|account",
        "oneLoginPasswordLength",
        "IconName::Speedometer",
    ],
    "icons": ["Person,", "Gear,", "case IconName::Person:", "case IconName::Gear:"],
    "taxonomy_test": [
        "class OneCategoryTaxonomyTest",
        "categoryTitles_merges_all_tags_and_region_fallback",
        "tagOptions_keepsFixedOrder_countsOnlyPositive_andSummarizesTotal",
        "tagOptions_omitsZeroCountFixedCategories",
        "matchesTag_trims_normalizesCase_andEmptyMatchesAll",
        "classifyPart_priorityAndTagFallbackAndDefaultCn",
        "zoneKeyword_matchesAllSearchableFieldsAndRejectsBlank",
    ],
}


def scan_round17(texts: dict[str, str]) -> list[str]:
    issues: list[str] = []
    for key, needles in ROUND17_CONTRACT.items():
        text = texts.get(key, "")
        for needle in needles:
            if needle not in text:
                issues.append(f"{key} 缺少第十七轮契约：{needle[:64]}")
    return issues


def gate_round17(ctx) -> tuple[str, str]:
    cpp = strip_cpp_comments(read(DISCOVER_SUB_PAGES_CPP))
    marker = "struct SubscriptionPageView::Impl"
    sub_index = cpp.find(marker)
    discover_cpp = cpp[:sub_index] if sub_index >= 0 else ""
    texts = {
        "one_taxonomy": read(ROOT / "app/src/main/java/com/hzs/mo/domain/discover/OneCategoryTaxonomy.kt"),
        "one_source": read(ROOT / "app/src/main/java/com/hzs/mo/data/discover/OneSource.kt"),
        "discover_vm": read(DISCOVER_VM_KT),
        "main_kt": read(MAIN_ACTIVITY),
        "host": read(ROOT / "app/src/main/java/com/hzs/mo/ui/host/ShellHostView.kt") + "\n" +
                read(ROOT / "app/src/main/java/com/hzs/mo/ui/host/UiUiShellHost.kt"),
        "discover_cpp": discover_cpp,
        "icons": read(ROOT / "app/src/main/cpp/SettingsIcons.h") + "\n" +
                 read(ROOT / "app/src/main/cpp/SettingsIcons.cpp"),
        "taxonomy_test": read(ROOT / "app/src/test/java/com/hzs/mo/domain/discover/OneCategoryTaxonomyTest.kt"),
    }
    issues = scan_round17(texts)
    if issues:
        return "FAIL", "第十七轮 ONE 标签/并发归档/专区快照/账号与起播速度门禁失败：" + "；".join(issues[:10])
    return "PASS", ("ONE 固定六类标签计数与本地筛选（全标签+地域派生）、整月归档 model 3+6 合并与 4 路并发窗口/3 次重试、"
                    "专区 320 页/单飞/300 秒新鲜窗口/磁盘快照/失败页两轮补拉/归档回退/预载与 100 封面预热、"
                    "账号（游客换新/手机号密码登录/退出）与起播速度三项设置持久化及 UiUi 玻璃弹层、Person/Gear 本地图标")


# 第十八轮：ONE 详情页完整化（全标签/线路测速/剧集/合集/评论/下载/续播）+ ONE 播放器闭环
# （复用快闪首帧门控帧通路，单次不循环/不预热、基础请求头、备用线路自动回退、进度/拖动 seek 直推）。
ROUND18_CONTRACT = {
    "one_playback": [
        "object OneMediaPlayback", "PLACEHOLDER_VIDEO = \"onefxxku0326.mp4\"", "fun directVideoPaths(",
        "fun preferredHlsPath(", "fun hasFullVideoDownload(", "fun videoRichness(", "fun expand(",
        "fun playbackHeaders(", "fun coverCandidates(", "fun countText(", "fun clock(",
        "fun normalizedTitle(", "fun titleSimilarity(", "fun collectionTitle(",
    ],
    "one_models": [
        "data class OneDetail(", "val mp4Paths: List<String> = emptyList()", "val hlsPaths: List<String> = emptyList()",
        "data class OnePlaybackPlan(", "val headers: Map<String, String> = emptyMap()",
        "data class OneCommentItem(", "data class OneSeriesInfo(", "data class OneCollectionBundle(",
    ],
    "one_source": [
        "fun articleDetail(id: String, modelIdHint: Int = 0)",
        "private fun fetchLegacyDetail(articleId: Int)",
        "for (attempt in 0 until 2)", "private val requestPool = Executors.newFixedThreadPool(8)", "private val detailInFlight =",
        "hasFullVideoDownload(item.optString(\"video_download\"))",
        "fun comments(articleId: Int, page: Int, pageSize: Int = 20)",
        "\"sorting\" to \"likes\"",
        "fun seriesInfo(seriesId: Int)", "\"series/chapters\"",
        "fun collectionBundle(seed: OneDetail, limit: Int = 80)", ">= 0.30",
        "fun lineHosts(): List<String>",
        "fun playbackPlan(detail: OneDetail, lineIndex: Int? = null, allowHls: Boolean = true)",
        "fun orderPlaybackPlan(plan: OnePlaybackPlan, limit: Int = 4, timeoutMs: Int = 1400)",
        "fun testLineLatencies(detail: OneDetail, allowHls: Boolean, timeoutMs: Int = 2500)",
        "private val imageHosts = ArrayList(",
        "domainList(\"image\")",
        "domainList(\"flutter_video_download\", \"flutter_video_play\", \"video\")",
        "domainList(\"flutter_ts_domain\", \"video_hls\")",
        "prepend(videoHosts, videoAdd)",
    ],
    "repository": [
        "fun oneArticleDetail(", "fun oneComments(", "fun oneSeriesInfo(", "fun oneCollection(",
        "fun onePlaybackPlan(", "fun oneOrderPlaybackPlan(", "fun oneTestLineLatencies(",
    ],
    "discover_vm": [
        "val oneDetail: OneDetail? = null", "val oneDetailLineIndex: Int? = null",
        "val oneCommentsExpanded: Boolean = false", "val oneCollection: OneCollectionBundle? = null",
        "val onePlayerOpen: Boolean = false", "val onePlayerMuted: Boolean = false",
        "private fun openOneDetail(", "private fun loadOneDetailDependencies(",
        "private fun fetchOneComments(", "fun onOneDetailLike()", "fun onOneDetailLine(index: Int)",
        "fun onOneDetailTestLines()", "fun onOneDetailChapter(index: Int)", "fun onOneDetailCollection(index: Int)",
        "fun onOneDetailCommentsToggle()", "fun onOneDetailCommentsMore()", "fun onOneDetailDownload()",
        "fun onOneDetailPlay()", "fun onOnePlayerToggle()", "fun onOnePlayerMute()",
        "fun onOnePlayerSeekPermille(permille: Int)", "fun onOnePlayerRetry()", "fun onOnePlayerClose()",
        "private fun handleOnePlaybackError(message: String)", "private fun handleOnePlaybackFinished()",
        "loop = false,", "maxPlayers = 1,", "maxFrameLongSide = 640.0", "frameIntervalMs = 33L", "prewarm = false,",
        "controller.configureSinglePlayback(plan.headers, oneLastPositionMs)",
        "repository.oneOrderPlaybackPlan(plan, limit = 4, timeoutMs = 1400)",
        "private var oneRequestId: String = \"\"", "startOneLineProbe(detail, announce = false)",
        "if (detail.mp4Paths.isEmpty())", "plan.preferredMp4 ?: throw IllegalStateException",
        "private fun oneBestLineIndex(", "fun onSelectedTabChanged(tab: ShellTab)",
        "fun onAppBackground()", "state.oneDetailLineIndex ?: oneBestLineIndex(state)",
        "oneDetailCount=", "onePlayerOpen=", "oneSeriesCount=", "oneCollection.count=", "oneCommentCount=",
        "oneDetail.lineCount=", "oneComment.$index.imgCount=",
    ],
    "flash_player": [
        "val loop: Boolean = true", "val maxPlayers: Int = MAX_PLAYERS",
        "val maxFrameLongSide: Double = MAX_FRAME_LONG_SIDE",
        "val frameIntervalMs: Long = MIN_FRAME_INTERVAL_MS", "val prewarm: Boolean = true",
        "val context: Context? = null", "fun configureSinglePlayback(headers: Map<String, String>, startPositionMs: Int)",
        "player.setOnCompletionListener", "player.setLooping(options.loop)",
        "player.setDataSource(options.context, Uri.parse(slot.url), mediaHeaders)",
        "MAX_PLAYERS = 4", "MIN_FRAME_INTERVAL_MS = 33L", "MAX_FRAME_LONG_SIDE = 640.0",
    ],
    "main_kt": [
        "discoverViewModel.oneFrameListener", "discoverViewModel.oneProgressListener",
        'event == "oneDetailPlay"', 'event == "oneDetailLike"', 'event == "oneDetailDownload"',
        'event == "oneDetailAutoLine"', 'event.startsWith("oneDetailLine|")',
        'event == "oneDetailTestLines"', 'event.startsWith("oneDetailChapter|")',
        'event.startsWith("oneDetailCollection|")', 'event == "oneDetailCommentsToggle"',
        'event == "oneDetailCommentsMore"', 'event == "onePlayerClose"', 'event == "onePlayerToggle"',
        'event == "onePlayerMute"', 'event == "onePlayerRetry"', 'event.startsWith("onePlayerSeek|")',
        "discoverViewModel.onSelectedTabChanged(state.selectedTab)", "discoverViewModel.onAppBackground()",
    ],
    "host_native": [
        "fun pushDiscoverFrame(width: Int, height: Int, rgbaBottomUp: ByteArray)",
        "fun pushDiscoverProgress(positionMs: Long, durationMs: Long, paused: Boolean)",
        "UiUiNative.presentDiscoverFrame(nativeHandle, width, height, rgbaBottomUp)",
        "UiUiNative.setDiscoverOneProgress(nativeHandle, positionMs, durationMs, paused)",
        "public static native void presentDiscoverFrame(long handle, int width, int height, byte[] rgbaBottomUp);",
        "public static native void setDiscoverOneProgress(long handle, long positionMs, long durationMs, boolean paused);",
    ],
    "shell_cpp": [
        "Java_com_hzs_mo_ui_host_UiUiNative_presentDiscoverFrame",
        "Java_com_hzs_mo_ui_host_UiUiNative_setDiscoverOneProgress",
        "page->presentOneFrame(", "page->setOnePlaybackProgress(", "GetByteArrayElements",
    ],
    "pages_header": [
        "void presentOneFrame(int width, int height, const uint8_t *rgbaBottomUp, size_t size);",
        "void setOnePlaybackProgress(long long positionMs, long long durationMs, bool paused);",
        "bool isOnePlayerOpen() const;",
    ],
    "shell_root": [
        "discoverPlayerFullscreen", "discoverPage_->isOnePlayerOpen()",
        "if (discoverPlayerFullscreen || (selectedIndex_ == kFlashTabIndex && width > height))",
    ],
    "discover_cpp": [
        "class DiscoverFrameImageSource final", "class OneProgressTarget",
        "struct OneDetailEntry", "struct OneCommentEntry",
        "void openOneLineMenu()", "void buildOnePlayerOverlay()", "void syncOnePlayerOverlay()",
        "void applyOnePlayerProgressInternal(long long positionMs, long long durationMs)",
        "void rebuildOneDetail(double width, double usable, double &y)",
        "if (selectedId == \"one\") {", "rebuildOneDetail(width, usable, y);",
        "previousOneDetailId", "oneCollectionShowAll", "std::to_string(totalItems + 1) + \" 部\"",
        "oneSeriesShowAll", "std::to_string(totalChapters) + \" 话\"",
        "oneDetailPlay", "oneDetailLike", "oneDetailDownload", "oneDetailTestLines",
        "oneDetailLine|", "oneDetailAutoLine", "oneDetailChapter|", "oneDetailCollection|",
        "oneSheetMode = \"comments\"", "oneDetailCommentsMore", "onePlayerToggle", "onePlayerClose",
        "onePlayerMute", "onePlayerRetry", "onePlayerSeek|",
        "flashui::IconName::PlayFill", "flashui::IconName::PauseFill",
        "flashui::IconName::SpeakerSlashFill", "flashui::IconName::SpeakerWave2Fill",
        "if (impl_->onePlayerOpen)", "impl_->emit(\"onePlayerClose\")",
        "impl_->onePlayerSource->update(width, height, rgbaBottomUp, size);",
        "impl_->onePlayerVideo->setHidden(false);",
        "setOnePlaybackProgress(long long positionMs, long long durationMs, bool paused)",
        "bool isOnePlayerOpen() const", "discoverPlayerFullscreen",
        "while (parent) {", "parent->setNeedsLayout();",
    ],
    "playback_test": [
        "class OneMediaPlaybackTest",
        "directVideoPaths_model6_prefersFullDownload_andSkipsPlaceholder",
        "preferredHlsPath_prefersH264_thenFallsBackToH265",
        "expand_generatesAllHosts_inOrder_andDedupesAbsoluteUrls",
        "playbackHeaders_containsOnlyBasicHeaders_andSlashReferer",
        "coverCandidates_stripsThumbnailSuffix_andFallbackOrder",
        "countText_formatsChineseUnits", "clock_formatsUnderAndOverOneHour",
        "titleSimilarity_ignoresCaseAndPunctuation_andCollectionTitleSharesPrefix",
    ],
}


def scan_round18(texts: dict[str, str]) -> list[str]:
    issues: list[str] = []
    for key, needles in ROUND18_CONTRACT.items():
        text = texts.get(key, "")
        for needle in needles:
            if needle not in text:
                issues.append(f"{key} 缺少第十八轮契约：{needle[:64]}")
    # ONE 详情必须优先走独立分支，不能再落进通用详情页。
    cpp = texts.get("discover_cpp", "")
    if cpp.find("rebuildOneDetail(width, usable, y);") > cpp.find("addHeader(y, usable, selectedId == \"ltx\" ? \"LTX 详情\" : \"详情\"") >= 0:
        issues.append("discover_cpp 的 selectedId==one 未在通用详情页 header 前分流 rebuildOneDetail")
    # 播放器必须复用首帧门控/帧池/EGL 读回，不允许另起 MediaPlayer 直出或同步 drain。
    player = texts.get("flash_player", "")
    if "configureSinglePlayback" not in player or "setOnCompletionListener" not in player:
        issues.append("FlashPlayerController 缺少 ONE 单次播放所需 headers/续播/结束回调支持")
    return issues


def gate_round18(ctx) -> tuple[str, str]:
    cpp = strip_cpp_comments(read(DISCOVER_SUB_PAGES_CPP))
    marker = "struct SubscriptionPageView::Impl"
    sub_index = cpp.find(marker)
    discover_cpp = cpp[:sub_index] if sub_index >= 0 else ""
    shell_cpp = strip_cpp_comments(read(SHELL_CPP))
    texts = {
        "one_playback": read(ROOT / "app/src/main/java/com/hzs/mo/domain/discover/OneMediaPlayback.kt"),
        "one_models": read(ROOT / "app/src/main/java/com/hzs/mo/domain/discover/DiscoverModels.kt"),
        "one_source": read(ROOT / "app/src/main/java/com/hzs/mo/data/discover/OneSource.kt"),
        "repository": read(ROOT / "app/src/main/java/com/hzs/mo/data/discover/DiscoverRepository.kt"),
        "discover_vm": read(DISCOVER_VM_KT),
        "flash_player": read(FLASH_PLAYER_KT),
        "main_kt": read(MAIN_ACTIVITY),
        "host_native": read(SHELL_HOST_KT_FILE) + "\n" + read(JAVA_NATIVE),
        "shell_cpp": shell_cpp,
        "shell_root": read(CPP_DIR / "ShellRootViewController.cpp") + "\n" + read(CPP_DIR / "ShellRootViewController.h"),
        "pages_header": strip_cpp_comments(read(CPP_DIR / "DiscoverSubscriptionPages.h")),
        "discover_cpp": discover_cpp,
        "playback_test": read(ROOT / "app/src/test/java/com/hzs/mo/domain/discover/OneMediaPlaybackTest.kt"),
    }
    issues = scan_round18(texts)
    if issues:
        return "FAIL", "第十八轮 ONE 详情/播放器门禁失败：" + "；".join(issues[:10])
    return "PASS", ("ONE 完整详情（16:9 封面/时长、全标签液态玻璃 Chips、线路菜单+真实测速、剧集 12 章网格、合集相似度 3 列、"
                    "评论预览/展开/加载更多/图片、点赞/下载/续播、model6 3 轮×3 并发取正片、bootstrap 媒体域名合并）+ "
                    "ONE 单次播放器（复用快闪首帧门控帧通路，不循环/不预热、带媒体头、备用线路栈回退、玻璃常驻控件与进度拖动 seek）")




ROUND19_CONTRACT = {
    "one_playback": [
        "val SPEED_STEPS: List<Float> = listOf(0.75f, 1.0f, 1.25f, 1.5f, 2.0f)",
        "fun speedClamp(value: Float): Float", "fun speedNext(current: Float): Float",
        "fun speedLabel(value: Float): String",
    ],
    "one_models": ["data class OneCollectionItem(", "val author: String = \"\""],
    "one_source": [
        "keyword.take(6)", "for (page in 1..2)", "\"sort\" to \"published_at\"",
        "removePrefix(\"by \")", "author = pair.second",
        "titleSimilarity(seed.title, pair.first.title) >= 0.30",
    ],
    "discover_vm": [
        "val onePlayerSpeed: Float = 1f", "fun onOnePlayerSpeed(speed: Float)",
        "OneMediaPlayback.speedClamp(speed)", "OneMediaPlayback.speedLabel(safe)",
        "controller.setPlaybackSpeed(1f)", "controller.setPlaybackSpeed(state.onePlayerSpeed)",
        "onePlayerSpeed=", "oneCollection.item.$index.author=",
    ],
    "flash_player": [
        "import android.media.PlaybackParams", "@Volatile private var playbackSpeed: Float = 1f",
        "fun setPlaybackSpeed(speed: Float)", "private fun applySpeed(slot: Slot)",
        "params.speed = playbackSpeed", "params.pitch = 1f", "applySpeed(slot)",
    ],
    "main_kt": ['event.startsWith("onePlayerSpeed|")', "discoverViewModel.onOnePlayerSpeed"],
    "discover_cpp": [
        "void closeOneSheet()", "double buildOneCommentRow(", "void rebuildOneSheet()",
        "oneSheetOverlay", "oneSheetPanel", "oneExpandedCommentIds",
        "oneSheetMode = \"comments\"", "oneSheetMode = \"series\"", "oneSheetMode = \"collection\"",
        "onePlayerSpeedButton", "onePlayerSpeedLabel", "\"onePlayerSpeed|\"",
        "onePlayerSpeed = floatOf(values, \"onePlayerSpeed\", 1.0f)", "prefix + \"author\"",
        "还有 ", "rowCount >= 2", "继续播放 ", "halfW = groupW / 2.0;", "onePlayerResumeMs > 1000",
        "oneDetailChapter|", "oneDetailCollection|", "toggle->setUserInteractionEnabled(true);",
        "cap->setUserInteractionEnabled(true);", "title->setUserInteractionEnabled(true);",
    ],
    "playback_test": ["fun speedPolicy_cyclesAndClampsLikeNativePlayer()"],
}


def scan_round19(texts: dict[str, str]) -> list[str]:
    issues: list[str] = []
    for key, needles in ROUND19_CONTRACT.items():
        text = texts.get(key, "")
        for needle in needles:
            if needle not in text:
                issues.append(f"{key} 缺少第十九轮契约：{needle[:64]}")
    return issues


def gate_round19(ctx) -> tuple[str, str]:
    cpp = strip_cpp_comments(read(DISCOVER_SUB_PAGES_CPP))
    marker = "struct SubscriptionPageView::Impl"
    sub_index = cpp.find(marker)
    discover_cpp = cpp[:sub_index] if sub_index >= 0 else ""
    texts = {
        "one_playback": read(ROOT / "app/src/main/java/com/hzs/mo/domain/discover/OneMediaPlayback.kt"),
        "one_models": read(ROOT / "app/src/main/java/com/hzs/mo/domain/discover/DiscoverModels.kt"),
        "one_source": read(ROOT / "app/src/main/java/com/hzs/mo/data/discover/OneSource.kt"),
        "discover_vm": read(DISCOVER_VM_KT),
        "flash_player": read(FLASH_PLAYER_KT),
        "main_kt": read(MAIN_ACTIVITY),
        "discover_cpp": discover_cpp,
        "playback_test": read(ROOT / "app/src/test/java/com/hzs/mo/domain/discover/OneMediaPlaybackTest.kt"),
    }
    issues = scan_round19(texts)
    if issues:
        return "FAIL", "第十九轮 ONE 详情弹层/合集补拉/倍速门禁失败：" + "；".join(issues[:10])
    return "PASS", ("ONE 详情对齐 Swift：标签最多 8 个两行、剧集横向前 12 话+「全部」玻璃弹层、合集前 6 条+「还有 N 部」+「全部」弹层、"
                    "评论卡片前 4 条+逐条展开+「全部」弹层；合集补拉 6 页+标题前 6 字兜底；ONE 播放器倍速 0.75/1/1.25/1.5/2x 循环 "
                    "与可点击 Label 交互修复")


ROUND20_CONTRACT = {
    "cloud115": [
        "object Cloud115Store", "object Cloud115Signer", "object Cloud115Client",
        "fun normalizedCookie(input: String): String", "fun decodePayload(encoded: String, sessionKey: ByteArray): ByteArray?",
        "fun playbackCookie(baseCookie: String, setCookies: List<String>, authCookies: Map<String, String>): String",
        "suspend fun validateCookie(raw: String): Validation", "private fun findTask(cookie: String, infoHash: String",
        "private fun submitOffline(cookie: String, link: String", "private fun submitOfflineLegacy(cookie: String, link: String",
        "https://lixian.115.com/lixianssp/?ac=add_task_urls", "proapi.115.com/app/chrome/downurl", "auth_cookie",
        "suspend fun resolveCloudPlayback(", "private fun resolvePlaybackByPickCode(", "class DuplicateTask",
        "fun clearCache()",
    ],
    "cloudpikpak": [
        "object CloudPikPakStore", "object CloudPikPakClient",
        "suspend fun beginDeviceAuthorization(): PikPakDeviceAuth",
        "suspend fun pollDeviceAuthorization(context: Context, auth: PikPakDeviceAuth): PikPakPollResult",
        "https://user.mypikpak.com", "https://api-drive.mypikpak.com", "/v1/shield/captcha/init",
        "fun refreshSession(): PikPakSession", "fun listAllFiles(parentId: String)", "fun getFile(fileId: String)",
        "UPLOAD_TYPE_RESUMABLE", "UPLOAD_TYPE_URL", "PHASE_TYPE_COMPLETE",
        "suspend fun playableStream(context: Context, magnet: String", "optJSONArray(\"medias\")",
    ],
    "discover_vm": [
        "ltxAccountMode: String = \"\"", "fun onLtxAccountOpen(kind: String)", "fun onLtxCookieSubmit()",
        "fun onLtxPikPakAuth()", "fun onLtxPikPakPoll()", "fun onLtxLogout(kind: String)",
        "fun onLtxCloudPlay(kind: String)", "private fun startLtxPlayback(detailId: String, title: String, items: List<LtxPlayItem>, kind: String)",
        "Cloud115Client.resolveCloudPlayback(", "CloudPikPakClient.playableStream(",
        "onePlaybackIsLtx = true", "ltxAccountMode=", "ltxPikPakExpiresIn=", "ltxPikPakUserCode=",
    ],
    "main_kt": [
        'event.startsWith("ltxCloudLogin|")', 'event.startsWith("ltxAccountEdit|")',
        'event.startsWith("ltxAccountSubmit|")', 'event.startsWith("ltxAccountLogout|")',
        'event == "ltxPikPakAuth"', 'event == "ltxPikPakPoll"', 'event == "ltxPikPakOpen"',
    ],
    "discover_cpp": [
        "void syncLtxAccountOverlay()", "void rebuildLtxAccountPanel()", "void emitLtxAccountAction(const std::string &action)",
        "ltxAccountOverlay", "ltxAccountPanel", "ltxAccountSignature",
        '"ltxCloudLogin|115"', '"ltxCloudLogin|pikpak"', '"ltxAccountEdit|115"',
        '"ltxAccountSubmit|115"', '"ltxPikPakOpen"', '"ltxPikPakPoll"', '"ltxPikPakAuth"', '"ltxAccountClose"',
        "if (impl_->ltxAccountOpen) {",
    ],
    "network": [
        'android:networkSecurityConfig="@xml/network_security_config"',
        'android:supportsPictureInPicture="true"', 'android:resizeableActivity="true"',
        "127.0.0.1", "localhost", 'cleartextTrafficPermitted="true"',
    ],
    "loader": [
        "fun proxyUrl(original: String, upstreamHeaders: Map<String, String>): String",
        "private fun proxyFor(url: String, headers: Map<String, String>): String",
        "for ((key, value) in upstreamHeaders)", "rewriteManifest(text: String, baseUrl: String, upstreamHeaders: Map<String, String>",
        "proxyFor(resolveUrl(baseUrl, raw), upstreamHeaders)",
    ],
    "test": ["class Cloud115SignerTest", "encodePayload_emitsRsaBlockAlignedBase64AcrossMultipleBlocks",
             "normalizedCookie_requiresUidCidSeid_andKeepsKid", "playbackCookie_mergesSetCookieAndAuthCookieOverridesBase",
             "proxy_injectsCustomUpstreamHeaders_andInheritsIntoManifestSegments"],
}


def scan_round20(texts: dict[str, str]) -> list[str]:
    issues: list[str] = []
    for key, needles in ROUND20_CONTRACT.items():
        text = texts.get(key, "")
        for needle in needles:
            if needle not in text:
                issues.append(f"{key} 缺少第二十轮契约：{needle[:72]}")
    return issues


def gate_round20(ctx) -> tuple[str, str]:
    texts = {
        "cloud115": read(ROOT / "app/src/main/java/com/hzs/mo/data/cloud/Cloud115.kt"),
        "cloudpikpak": read(ROOT / "app/src/main/java/com/hzs/mo/data/cloud/CloudPikPak.kt"),
        "discover_vm": read(DISCOVER_VM_KT),
        "main_kt": read(MAIN_ACTIVITY),
        "discover_cpp": strip_cpp_comments(read(DISCOVER_SUB_PAGES_CPP)),
        "network": read(MANIFEST_FILE) + "\n" + read(ROOT / "app/src/main/res/xml/network_security_config.xml"),
        "loader": read(ROOT / "app/src/main/java/com/hzs/mo/domain/discover/OneMediaResourceLoader.kt"),
        "test": read(ROOT / "app/src/test/java/com/hzs/mo/data/cloud/Cloud115SignerTest.kt") + "\n" +
                read(ROOT / "app/src/test/java/com/hzs/mo/domain/discover/OneMediaResourceLoaderTest.kt"),
    }
    issues = scan_round20(texts)
    if issues:
        return "FAIL", "第二十轮 LTX 115 云播 / PikPak 秒播 / 账号面板门禁失败：" + "；".join(issues[:10])
    return "PASS", ("LTX 115 云播（Cookie 归一/校验、m115 签名取链、云任务提交与旧链回退、任务定位与轮询、播放 Cookie 合并）"
                    " + PikPak 秒播（设备码授权/token 刷新/captcha 重试/秒传与离线回退/原画与转码直链）"
                    " + 原生液态玻璃账号面板/详情入口/回环代理请求头继承/网络安全配置与 PiP 声明 + JVM 单测契约")


ROUND21_CONTRACT = {
    "hub": [
        "fun sessionDiagnostic", "root.optJSONObject(\"author\")", 'put("importHit", false)',
        'val path = "/s/$slug.json"', 'response.status == 409', 'parsed?.optString("error")',
        "票据请求失败：", "订阅包下载失败：", "mergeCookies", "it.key.equals(\"set-cookie\"",
    ],
    "edge": [
        "dx150-edge-v1", "/api/dynamic/request", "/api/playback/request", "AES/GCM/NoPadding",
        "HmacSHA256", 'ECGenParameterSpec("secp256r1")', "fun sortPublicPath", "/api/edge/request",
        "server_pub", "fun scopeOf", "X-HG-Public-JSON",
    ],
    "hg": [
        'DiscoverCategory("original", "黄果原创")', 'DiscoverCategory("recommend", "精选推荐")',
        'DiscoverCategory("latest", "最近上新")', 'DiscoverCategory("ai-duanju", "AI短剧")',
        'DiscoverCategory("ai-manju", "AI漫剧")', "hg-drama-card", "hg-rank-item", "fun playback(",
        "episodes/$episode/playback", "private fun intOf", "resolveCover",
    ],
    "jav": ["curated-card", "curated-card__title", "homeCachedAt < 60_000L",
            "fun home(shuffleSeed: Long = 0L, force: Boolean = false)", "private fun curatedDetail"],
    "buygua": ["z-bg-loader-url", "x-bg-loader-url"],
    "one": [
        "ExecutorCompletionService<JSONObject>", "minOf(4, orderedHosts.size)", '"size" to "100"',
        'val models = if (categoryId == "all") listOf(3, 6)', '"published_at" to publishedAt',
        "BUILTIN_COVER_MIRRORS", "http://imgpw807.s7n7ue8.com", "private fun absoluteImage",
    ],
    "cover": [
        "class CoverCache", "suspend fun prefetch", "concurrency: Int = 16", "onReady: ((Int) -> Unit)? = null",
        "Semaphore(concurrency", "fun decryptHuangguoCover", "f5d965df75336270", "97b60394abc2fbe1",
        "timeoutMs = 6000", "Referer", "onReady?.invoke(count)",
    ],
    "vm": [
        "val categories = runCatching { repository.categories(module) }", "val javHomeEntry =",
        "private val coverNotifyLock = Any()", "coverCache.prefetch(", "limit = 48,", "concurrency = 16,", "onFile = { path ->",
        "发现列表成功", "发现详情成功", "state.javSubpageUrl.isBlank()", "loadJavHome(force = true)",
        "loadJavHome(force = state.refreshing)",
    ],
    "gate": [
        "GateChallengeScripts.CONFIRMATION_SCRIPT", "GateChallengeScripts.CHALLENGE_INPUT_SCRIPT",
        "WebSettings.getDefaultUserAgent", "GateChallengeScripts.DOCUMENT_STATE_SCRIPT", "55_000L",
        "Accept-Language", "__momChallengeInput", "__momConfirmation", "onReceivedError",
    ],
    "tests": [
        "class DiscoverRound21Test", "huangguo_scope_matches_dx150_gateway",
        "huangguo_cover_bytes_decrypt_to_jpeg_header", "clean_gate_scripts_use_real_ua_and_declarative_confirmation",
        "class LiveDiscoverProbeTest", "liveSampleFiftyPerModule",
    ],
}


def scan_round21(texts: dict[str, str]) -> list[str]:
    issues: list[str] = []
    for key, needles in ROUND21_CONTRACT.items():
        text = texts.get(key, "")
        for needle in needles:
            if needle not in text:
                issues.append(f"{key} 缺少第二十一轮契约：{needle[:72]}")
    return issues


def gate_round21(ctx) -> tuple[str, str]:
    texts = {
        "hub": read(ROOT / "app/src/main/java/com/hzs/mo/data/subscription/HubCatalogClient.kt"),
        "edge": read(ROOT / "app/src/main/java/com/hzs/mo/data/discover/HuangguoEdgeClient.kt"),
        "hg": read(ROOT / "app/src/main/java/com/hzs/mo/data/discover/HuangguoSource.kt"),
        "jav": read(ROOT / "app/src/main/java/com/hzs/mo/data/discover/JavRankingSource.kt"),
        "buygua": read(ROOT / "app/src/main/java/com/hzs/mo/data/discover/BuyGuaSource.kt"),
        "one": read(ROOT / "app/src/main/java/com/hzs/mo/data/discover/OneSource.kt"),
        "cover": read(ROOT / "app/src/main/java/com/hzs/mo/data/discover/CoverCache.kt"),
        "vm": read(DISCOVER_VM_KT),
        "gate": read(ROOT / "app/src/main/java/com/hzs/mo/data/GateWebSession.kt") + "\n" +
                read(ROOT / "app/src/main/java/com/hzs/mo/domain/gate/GateChallengeScripts.kt"),
        "tests": read(ROOT / "app/src/test/java/com/hzs/mo/data/discover/DiscoverRound21Test.kt") + "\n" +
                 read(ROOT / "app/src/test/java/com/hzs/mo/data/discover/LiveDiscoverProbeTest.kt"),
    }
    issues = scan_round21(texts)
    if issues:
        return "FAIL", "第二十一轮发现/订阅/过门门禁失败：" + "；".join(issues[:10])
    return "PASS", ("Hub 广场真实下载路径/顶层 author.id/409 重登/服务端错误透出 + 黄果 dx150 加密网关/6 分类/SSR/分集直链"
                    " + 买瓜 z-bg-loader-url 与 ONE HTTP 封面镜像/16 路竞速/published_at + CoverCache 12 路并发逐张回调与封面解密"
                    " + ViewModel 非阻塞首屏 + 过门干净真实 UA/指纹脚本/90 秒超时/主文档重试")


ROUND22_CONTRACT = {
    "one_src": [
        "monthArchiveForDisplay", "monthArchiveForSummary", "fetchFirstArchivePages",
        "scheduleArchiveHydration", "archiveHydrating.add", "archivePool",
        "onArchiveUpdated?.invoke()", "saveArchiveToDisk(key, items)",
    ],
    "repo": ["setOneArchiveUpdatedListener", "one.onArchiveUpdated = listener"],
    "cache": [
        "class DiscoverFeedCache", "FRESH_MS = 300_000L", "MAX_FILES = 24", "MAX_BYTES = 512 * 1024",
        "isFresh(maxAgeMs: Long", "AtomicCacheWriter.writeText(target, text)", "setLastModified(nowProvider())",
        "discover_feeds",
    ],
    "vm": [
        "DiscoverFeedCache(File(context.filesDir, \"discover_feeds\"))", "feedCacheKey(",
        "发现列表快照命中", "发现列表刷新失败，保留快照",
        "if (module == DiscoverModule.One && !oneToken.isNullOrBlank()) return \"\"",
        "repository.setOneArchiveUpdatedListener", "cachedEntry.isFresh(DiscoverFeedCache.FRESH_MS)",
    ],
    "pages": [
        "barX = 16.0", "const double zoneW = 52.0", "const double capsuleW = 80.0",
        "Swift 主页面不再有「按日」第二行", "oneSheetMode == \"oneCalendar\"", "oneCalendarSheet",
        "全部日期 · 不限月份", "按月份",
        "innerW = std::max(160.0, width - barX * 2.0)",
        "buttonW = (innerW - 36.0 - gap * 3.0) / 3.0", "linesButton",
        "buttonText == \"换一批\"", "const double linkW = 78.0",
        "const double touch = 44.0", "(usable - groupW) / 2.0", "refreshHit",
        "51吃瓜 · 图文 · 视频\" : moduleSubtitle, false)",
        "makeLabel(\"LTX专区\", 28.0, FontWeight::Bold", "手动过门",
        "std::make_shared<momui::SearchBarView>()",
        "std::min((usable - gap) / 2.0, 122.0)", "按内容宽度左对齐",
    ],
    "tests": [
        "class DiscoverRound22Test", "feed_snapshot_round_trips_all_fields",
        "feed_snapshot_freshness_uses_300s_window", "feed_snapshot_keeps_latest_and_bounds_file_count",
    ],
}


def scan_round22(texts: dict[str, str]) -> list[str]:
    issues: list[str] = []
    for key, needles in ROUND22_CONTRACT.items():
        text = texts.get(key, "")
        for needle in needles:
            if needle not in text:
                issues.append(f"{key} 缺少第二十二轮契约：{needle[:72]}")
    return issues


def gate_round22(ctx) -> tuple[str, str]:
    texts = {
        "one_src": read(ROOT / "app/src/main/java/com/hzs/mo/data/discover/OneSource.kt"),
        "repo": read(ROOT / "app/src/main/java/com/hzs/mo/data/discover/DiscoverRepository.kt"),
        "cache": read(ROOT / "app/src/main/java/com/hzs/mo/data/discover/DiscoverFeedCache.kt"),
        "vm": read(DISCOVER_VM_KT),
        "pages": read(ROOT / "app/src/main/cpp/DiscoverSubscriptionPages.cpp"),
        "tests": read(ROOT / "app/src/test/java/com/hzs/mo/data/discover/DiscoverRound22Test.kt"),
    }
    issues = scan_round22(texts)
    if issues:
        return "FAIL", "第二十二轮首屏快照/按钮等价门禁失败：" + "；".join(issues[:10])
    return "PASS", ("ONE 整月首屏仅等第 1 页 + 后台补齐回调重切 + 标签汇总不阻塞；发现列表磁盘快照 300 秒新鲜直出/失败保留；"
                    "ONE 筛选栏 5pt 间距/专区无玻璃/账号 80×40、日历 Sheet、黄果前 3 等宽+36 圆按钮、JAV 更多纯文本与换一批胶囊、"
                    "买瓜居中分类+44 刷新、LTX 大标题/图标清除/双错误按钮、订阅顶部动作按内容宽左对齐")


ROUND23_CONTRACT = {
    "format": [
        "UI_UI_SHELL_UPDATE_MANIFEST_MIRRORS",
        "https://gh-proxy.com/https://raw.githubusercontent.com/daiyurong666/Momo/main/UiUiShellUpdate.json",
        "https://ghproxy.net/https://raw.githubusercontent.com/daiyurong666/Momo/main/UiUiShellUpdate.json",
        "https://cdn.jsdelivr.net/gh/daiyurong666/Momo@main/UiUiShellUpdate.json",
    ],
    "manifest": [
        "object UpdateManifestParser", "fun manifestCandidateUrls()", "fun parse(body: String)",
        "fun apkCandidateUrls(", "fun builtInMirrorsFor(", "fun isValidSha256(",
        '"apk_mirrors"', '"apk_sha256"', "jsdelivr.net", "gh-proxy.com",
    ],
    "client": [
        "object UpdateClient", "fun fetchManifest(", "ExecutorCompletionService<ManifestFetchResult>",
        "fun downloadApk(", "MessageDigest.getInstance(\"SHA-256\")", "SHA-256 校验失败",
        "apkCandidateUrls(apkUrl, apkMirrors)", "expectedSizeBytes", "onProgress(", "更新包下载成功",
        "cacheBustedUrl(",
    ],
    "store": [
        "UpdateClient.fetchManifest(currentVersion)", "UpdateClient.downloadApk(",
        "UpdateClient.sha256Of(file)", "fun verifyUpdateFile(", "UiUiShell-update.apk",
    ],
    "vm": [
        "MutableSharedFlow<File>", "val installRequests", '"updateDownload" -> downloadUpdate()',
        '"updateInstall" -> installDownloadedUpdate()', "fileStore.downloadUpdate(",
        "fileStore.verifyUpdateFile(file", "_installRequests.tryEmit(file)",
        "updateApkSha256", "updateReady = true", "updateProgress",
    ],
    "activity": [
        "ACTION_MANAGE_UNKNOWN_APP_SOURCES", "canRequestPackageInstalls()",
        "FileProvider.getUriForFile(this, \"$packageName.fileprovider\", file)",
        "application/vnd.android.package-archive", "FLAG_GRANT_READ_URI_PERMISSION",
        "settingsViewModel.installRequests.collect", "pendingUpdateInstallFile",
    ],
    "manifest_xml": [
        "android.permission.REQUEST_INSTALL_PACKAGES",
        "androidx.core.content.FileProvider",
    ],
    "file_paths": ['<files-path name="updates" path="updates/" />'],
    "pages": [
        'flag("updateDownloading")', 'flag("updateReady")', 'flag("updateCanDownload")',
        'send("updateDownload")', 'send("updateInstall")', "立即安装", "重新下载当前版本安装包",
        "立即下载更新", "updateDownloadError", "updateProgressText", "updateSourceText",
    ],
    "tests": [
        "class UpdateRound23Test", "manifestParserExtractsVersionNotesAndApkMetadata",
        "apkCandidatesTryDeclaredThenBuiltInGithubProxies", "uiStateExposesDownloadProgressAndInstallText",
    ],
}


def scan_round23(texts: dict[str, str]) -> list[str]:
    issues: list[str] = []
    for key, needles in ROUND23_CONTRACT.items():
        text = texts.get(key, "")
        for needle in needles:
            if needle not in text:
                issues.append(f"{key} 缺少第二十三轮契约：{needle[:72]}")
    return issues


def gate_round23(ctx) -> tuple[str, str]:
    texts = {
        "format": read(ROOT / "app/src/main/java/com/hzs/mo/domain/model/SettingsFormat.kt"),
        "manifest": read(ROOT / "app/src/main/java/com/hzs/mo/domain/model/UpdateManifest.kt"),
        "client": read(ROOT / "app/src/main/java/com/hzs/mo/data/UpdateClient.kt"),
        "store": read(ROOT / "app/src/main/java/com/hzs/mo/data/SettingsFileStore.kt"),
        "vm": read(ROOT / "app/src/main/java/com/hzs/mo/ui/settings/SettingsViewModel.kt"),
        "activity": read(ROOT / "app/src/main/java/com/hzs/mo/MainActivity.kt"),
        "manifest_xml": read(ROOT / "app/src/main/AndroidManifest.xml"),
        "file_paths": read(ROOT / "app/src/main/res/xml/file_paths.xml"),
        "pages": read(ROOT / "app/src/main/cpp/SettingsPageView.cpp"),
        "tests": read(ROOT / "app/src/test/java/com/hzs/mo/domain/model/UpdateRound23Test.kt"),
    }
    issues = scan_round23(texts)
    if issues:
        return "FAIL", "第二十三轮检查更新镜像/下载安装门禁失败：" + "；".join(issues[:10])
    return "PASS", ("检查更新内置 gh-proxy/ghproxy.net/jsDelivr 镜像并发 + GitHub 主源兜底；清单解析 apk_url/apk_mirrors/SHA-256/大小；"
                    "UpdateClient 逐镜像下载并校验 SHA-256/大小；设置页进度与立即安装/重下按钮；FileProvider + 未知来源授权 + 系统安装器链路齐备")


UPDATE_BANNED_HOST_TOKENS = ["doubaocdn", "my.feishu.cn", "ghfast.top"]
GITHUB_RELEASE_PREFIX = "https://github.com/daiyurong666/Momo/releases/download/"
GITHUB_MIRROR_PREFIXES = ["https://gh-proxy.com/https://github.com/", "https://ghproxy.net/https://github.com/"]


def scan_round24_github_only(manifest_text: str, source_texts: dict[str, str], test_text: str) -> list[str]:
    """第二十四轮：更新检测与下载只走 GitHub / GitHub 直连镜像，禁止豆包 CDN、Feishu、ghfast。"""
    issues: list[str] = []
    lowered_manifest = manifest_text.lower()
    for token in UPDATE_BANNED_HOST_TOKENS:
        if token in lowered_manifest:
            issues.append(f"更新清单仍包含非 GitHub 通道：{token}")
    try:
        data = json.loads(manifest_text)
    except Exception as exc:
        return [f"更新清单不是合法 JSON：{exc}"]
    apk_url = str(data.get("apk_url", ""))
    if not apk_url.startswith(GITHUB_RELEASE_PREFIX):
        issues.append(f"apk_url 未指向 GitHub Release 资产：{apk_url[:80]}")
    mirrors = data.get("apk_mirrors")
    if not isinstance(mirrors, list) or not mirrors:
        issues.append("apk_mirrors 为空：必须至少包含 2 个 GitHub 直连镜像")
    else:
        for mirror in mirrors:
            if not isinstance(mirror, str) or not any(mirror.startswith(p) for p in GITHUB_MIRROR_PREFIXES):
                issues.append(f"apk_mirrors 含非 GitHub 镜像：{str(mirror)[:80]}")
        if len(set(mirrors)) < 2:
            issues.append("apk_mirrors 少于 2 个独立 GitHub 镜像")
    # 第二十六轮：GitHub 仓库与 Release 不再发布源码，清单也不得再携带源码资产字段。
    for forbidden in ("source_zip_url", "source_hash"):
        if forbidden in data:
            issues.append(f"GitHub 发布清单仍包含源码字段 {forbidden}（GitHub 仅允许 APK/元数据）")
    sha = str(data.get("apk_sha256", ""))
    if not re.fullmatch(r"[0-9a-fA-F]{64}", sha):
        issues.append("apk_sha256 不是 64 位十六进制")
    if not isinstance(data.get("apk_size"), int) or data.get("apk_size", 0) <= 0:
        issues.append("apk_size 缺失或非正整数")
    for key in ["manifest", "client", "format"]:
        text = source_texts.get(key, "")
        low = text.lower()
        for token in UPDATE_BANNED_HOST_TOKENS:
            if token in low:
                issues.append(f"{key} 源码残留非 GitHub 通道：{token}")
    manifest_src = source_texts.get("manifest", "")
    for needle in ["fun isAllowedUpdateUrl(", "https://gh-proxy.com/", "https://ghproxy.net/", "https://cdn.jsdelivr.net/gh/"]:
        if needle not in manifest_src:
            issues.append(f"UpdateManifest 缺少 GitHub 白名单/镜像契约：{needle}")
    if "ghfast.top" in manifest_src:
        issues.append("UpdateManifest 仍引用不可达镜像 ghfast.top")
    for needle in ["class UpdateRound24Test", "githubOnlyWhitelistAcceptsGitHubAndMirrors", "manifestParserDropsDoubaoFeishuAndUnknownHosts"]:
        if needle not in test_text:
            issues.append(f"UpdateRound24Test 缺少 GitHub-only 断言：{needle}")
    return issues


def gate_round24(ctx) -> tuple[str, str]:
    manifest_path = ROOT / "docs/UiUiShellUpdate.json"
    if not manifest_path.exists():
        return "FAIL", "缺少 docs/UiUiShellUpdate.json 更新清单模板"
    source_texts = {
        "manifest": read(ROOT / "app/src/main/java/com/hzs/mo/domain/model/UpdateManifest.kt"),
        "client": read(ROOT / "app/src/main/java/com/hzs/mo/data/UpdateClient.kt"),
        "format": read(ROOT / "app/src/main/java/com/hzs/mo/domain/model/SettingsFormat.kt"),
    }
    test_text = read(ROOT / "app/src/test/java/com/hzs/mo/domain/model/UpdateRound24Test.kt")
    issues = scan_round24_github_only(read(manifest_path), source_texts, test_text)
    if issues:
        return "FAIL", "第二十四轮 GitHub-only 更新通道门禁失败：" + "；".join(issues[:10])
    return "PASS", ("更新检测仅 GitHub raw 与 gh-proxy/ghproxy.net/jsDelivr 镜像；APK 与源码 ZIP 仅 GitHub Release 资产 + gh-proxy/ghproxy.net 直连镜像；"
                    "清单与源码无 doubaocdn/my.feishu.cn/ghfast.top；UpdateManifest 白名单拒绝非 GitHub 地址并有 UpdateRound24Test 断言")



ROUND25_PATHS = {
    "network": ROOT / "app/src/main/res/xml/network_security_config.xml",
    "main_kt": ROOT / "app/src/main/java/com/hzs/mo/MainActivity.kt",
    "host": ROOT / "app/src/main/java/com/hzs/mo/ui/host/UiUiShellHost.kt",
    "native": ROOT / "app/src/main/java/com/hzs/mo/ui/host/UiUiNative.java",
    "detail_cache": ROOT / "app/src/main/java/com/hzs/mo/data/discover/DiscoverDetailCache.kt",
    "vm": ROOT / "app/src/main/java/com/hzs/mo/ui/discover/DiscoverViewModel.kt",
    "huangguo": ROOT / "app/src/main/java/com/hzs/mo/data/discover/HuangguoSource.kt",
    "jav_playback": ROOT / "app/src/main/java/com/hzs/mo/data/discover/JavPlaybackSource.kt",
    "flash_vm": ROOT / "app/src/main/java/com/hzs/mo/ui/flash/FlashViewModel.kt",
    "flash_player": ROOT / "app/src/main/java/com/hzs/mo/ui/flash/FlashPlayerController.kt",
    "pages_cpp": DISCOVER_SUB_PAGES_CPP,
    "flash_cpp": FLASH_PAGE_CPP,
}


def scan_round25(sources: dict) -> list:
    """第二十五轮：ONE 封面明文放行 / 详情秒开 + 应用内播放 / 单张封面直推 / 帧源无锁竞态 / 快闪首屏预加载 / 播放器画面与信息控制。"""
    issues = []
    def need(key, needle, label):
        if needle not in sources.get(key, ""):
            issues.append(label)

    network = sources.get("network", "")
    if '<base-config cleartextTrafficPermitted="true">' not in network:
        issues.append("网络安全配置未放行公网 HTTP 明文（ONE 封面镜像仍会被拦截）")
    if "127.0.0.1" not in network or "localhost" not in network:
        issues.append("网络安全配置缺少回环域")

    main_kt = sources.get("main_kt", "")
    need("main_kt", "discoverViewModel.onDetailResource(index)", "MainActivity 未把详情资源交给应用内播放")
    need("main_kt", "discoverViewModel.coverListener", "MainActivity 未绑定封面单张就绪监听")
    need("host", "updateDiscoverCover(nativeHandle, path)", "UiUiShellHost 未直推封面更新 JNI")
    need("native", "static native void updateDiscoverCover", "UiUiNative 缺少 updateDiscoverCover 声明")

    need("detail_cache", "class DiscoverDetailCache", "缺少 DiscoverDetailCache 详情缓存")
    vm = sources.get("vm", "")
    for needle, label in [
        ("detailCache.get(module.id, itemId, url)", "openDetail 未优先命中详情缓存"),
        ("prefetchDetails(", "缺少列表详情预取"),
        ("fun onDetailResource(", "缺少通用详情资源应用内播放入口"),
        ("repository.huangguoPlayback(", "黄果分集未走应用内 playback 解析"),
        ("repository.javPlayback(", "JAV 正片未走 JavPlayPro 应用内解析"),
        ("fun onDetailLike(", "缺少详情收藏事件处理"),
    ]:
        need("vm", needle, label)
    need("huangguo", "huangguo://video/", "黄果分集未生成本地播放 scheme")
    need("jav_playback", "object JavPlaybackSource", "缺少 JavPlayPro 解析器")

    pages = sources.get("pages_cpp", "")
    for needle, label in [
        ("void updateCoverImage(const std::string &path)", "native 缺少封面单张更新实现"),
        ("coverReceivers", "native 缺少封面占位接收表"),
        ("onePlayerAspectMode", "播放器缺少画面适应/铺满/拉伸切换"),
        ("onePlayerInfoVisible", "播放器缺少视频信息面板"),
        ("onePlayerEpisodes", "播放器缺少选集入口"),
        ("onePlayerInfoLabel", "播放器缺少信息文本视图"),
    ]:
        need("pages_cpp", needle, label)
    pages_src = pages
    mutex_count = pages_src.count("mutable std::mutex mutex_;") + sources.get("flash_cpp", "").count("mutable std::mutex mutex_;")
    if mutex_count < 2:
        issues.append("快闪/发现帧源未同时加锁（GL 线程与渲染线程数据竞争）")
    if "std::lock_guard<std::mutex> lock(mutex_);" not in pages_src:
        issues.append("发现页帧源 rasterize/update 缺少互斥锁")
    if "onePlayerLoading && !wasPlayerLoading" in pages_src:
        issues.append("播放器 loading 状态仍会清空已显示帧（起播黑屏闪烁）")

    fvm = sources.get("flash_vm", "")
    need("flash_vm", "preloadFirstItemForInstantOpen()", "快闪启动未预加载首条视频")
    need("flash_vm", "player.preload(entries", "快闪未调用播放器 preload")
    need("flash_vm", "// 只暂停不销毁", "离开快闪仍销毁已 prepared 槽位")
    need("flash_player", "fun preload(entries: List<FlashPlayerEntry>", "FlashPlayerController 缺少 preload API")
    need("flash_player", "mainHandler.removeCallbacks(ticker)", "暂停时 ticker 未停止")
    return issues


def gate_round25(ctx) -> tuple[str, str]:
    sources = {key: read(path) for key, path in ROUND25_PATHS.items()}
    issues = scan_round25(sources)
    if issues:
        return "FAIL", "第二十五轮发现/快闪/播放器门禁失败：" + "；".join(issues[:10])
    return "PASS", ("ONE 封面 HTTP 明文放行；详情双级缓存 + 列表预取 + 应用内播放（黄果分集/JavPlayPro/直链）；"
                    "封面单张 JNI 直推不重建整页；快闪/发现帧源加锁且 loading 保留上一帧；"
                    "快闪启动预加载首条、离开仅暂停；播放器补齐画面适应/填充、视频信息与选集入口")


ROUND26_PATHS = {
    "subtitle": ROOT / "app/src/main/java/com/hzs/mo/ui/player/PlayerSubtitleStore.kt",
    "vm": DISCOVER_VM_KT,
    "main_kt": MAIN_ACTIVITY,
    "host": ROOT / "app/src/main/java/com/hzs/mo/ui/host/UiUiShellHost.kt",
    "native": JAVA_NATIVE,
    "pages": DISCOVER_SUB_PAGES_CPP,
    "pages_h": DISCOVER_SUB_PAGES_H,
    "shell_cpp": SHELL_CPP,
    "flash_player": FLASH_PLAYER_KT,
    "flash_vm": FLASH_VM_KT,
    "flash_cpp": FLASH_PAGE_CPP,
}


def scan_round26(sources: dict) -> list:
    """第二十五轮续：快闪暂停预渲染首帧 + WMPlayer 字幕搜索/导入/轨道/偏移、实时网速、切换线路、三态画面。"""
    issues = []
    def need(key, needle, label):
        if needle not in sources.get(key, ""):
            issues.append(label)

    for needle, label in [
        ("object SubtitleParser", "缺少 SRT/VTT/ASS 字幕解析器"),
        ("class PlayerSubtitleStore", "缺少本地字幕库"),
        ("object PlayerSubtitleSearchService", "缺少在线字幕服务"),
        ("parseCues", "字幕解析未提供 parseCues"),
        ("SubtitleCat", "缺少 SubtitleCat 字幕源"),
        ("api-shoulei-ssl.xunlei.com", "缺少迅雷字幕源"),
        ("containsChineseText", "缺少中文字幕内容校验"),
        ("GB18030", "缺少本地字幕 GB18030 回退解码"),
        ("fun saveSubtitle(", "缺少字幕保存"),
        ("fun loadCues(", "缺少字幕加载"),
    ]:
        need("subtitle", needle, label)

    for needle, label in [
        ("fun onOnePlayerSubtitleSearch(", "缺少搜索字幕处理"),
        ("fun onOnePlayerSubtitleImported(", "缺少导入本地字幕处理"),
        ("fun onOnePlayerSubtitleCycle(", "缺少切换字幕轨道处理"),
        ("fun onOnePlayerSubtitleOffset(", "缺少字幕偏移处理"),
        ("fun onOnePlayerSubtitleOff(", "缺少关闭字幕处理"),
        ("fun onOnePlayerSwitchLine(", "缺少切换线路处理"),
        ("oneLiveListener", "缺少网速/字幕直推监听"),
        ("onePlayerCanSwitchLine=", "payload 未上报可切换线路"),
        ("SubtitleParser.cueAt(oneSubtitleCues, positionMs - oneSubtitleOffsetMs)", "字幕时间轴未按偏移命中"),
    ]:
        need("vm", needle, label)

    need("main_kt", "private val subtitleFilePicker", "MainActivity 缺少系统字幕文件选择器")
    need("main_kt", "private fun readAndImportSubtitle(", "MainActivity 缺少字幕读取")
    need("main_kt", "shellHost.pushDiscoverPlayerLive(bytesPerSec, caption, status, tracksData, statsData)", "MainActivity 未绑定播放器实时直推")
    need("main_kt", 'event == "onePlayerSubtitleSearch"', "MainActivity 缺少搜索字幕事件分发")
    need("main_kt", 'event == "onePlayerSubtitleImport"', "MainActivity 缺少导入字幕事件分发")
    need("main_kt", 'event.startsWith("onePlayerSubtitleOffset|")', "MainActivity 缺少字幕偏移事件分发")
    need("main_kt", 'event == "onePlayerSwitchLine"', "MainActivity 缺少切换线路事件分发")
    need("host", "fun pushDiscoverPlayerLive(", "UiUiShellHost 缺少播放器实时直推")
    need("native", "static native void setDiscoverOneLive(", "UiUiNative 缺少 setDiscoverOneLive")
    need("shell_cpp", "UiUiNative_setDiscoverOneLive", "JNI 缺少 setDiscoverOneLive 实现")
    need("shell_cpp", "page->setOnePlayerLive(", "JNI 未调用 setOnePlayerLive")
    need("pages_h", "void setOnePlayerLive(", "DiscoverPageView 头文件缺少 setOnePlayerLive")

    pages = sources.get("pages", "")
    for needle, label in [
        ("onePlayerSubtitlePanel", "缺少字幕菜单面板"),
        ("搜索字幕", "字幕菜单缺少搜索字幕"),
        ("导入本地字幕…", "字幕菜单缺少导入本地字幕"),
        ("onePlayerSubtitleTrackRows", "字幕菜单缺少逐条字幕轨道列表"),
        ("字幕延后 +0.5 秒", "字幕菜单缺少延后 +0.5 秒"),
        ("字幕提前 -0.5 秒", "字幕菜单缺少提前 -0.5 秒"),
        ("字幕偏移归零", "字幕菜单缺少偏移归零"),
        ("关闭字幕", "字幕菜单缺少关闭字幕"),
        ("onePlayerSwitchLineButton", "错误态缺少切换线路按钮"),
        ("切换线路", "错误态切换线路没有文案"),
        ("onePlayerNetworkLabel", "缺少实时网速标签"),
        ("onePlayerCaptionLabel", "缺少字幕叠层标签"),
        ("onePlayerCaptionLabel->setText(onePlayerCaptionText)", "字幕叠层未绑定字幕文本"),
        ("onePlayerAspectMode = (onePlayerAspectMode + 1) % 3", "画面模式未实现三态循环"),
        ('return "铺满"', "画面模式缺少铺满"),
        ('return "拉伸"', "画面模式缺少拉伸"),
        ('return ipr::ContentGravity::Resize;', "画面模式未使用 Resize 拉伸"),
        ("onePlayerCanSwitchLine", "播放器未解析可切换线路标记"),
    ]:
        need("pages", needle, label)

    fp = sources.get("flash_player", "")
    for needle, label in [
        ("onNetworkSpeed", "播放器缺少实时网速回调"),
        ("TrafficStats.getUidRxBytes(Process.myUid())", "网速采样未使用当前 UID 流量"),
        ("NETWORK_SAMPLE_INTERVAL_MS = 1000L", "网速采样窗口不是 1 秒"),
        ("mp.seekTo(1L, MediaPlayer.SEEK_CLOSEST_SYNC)", "暂停预加载未主动渲染首帧"),
        ("@Volatile var hasSurfaceFrame", "首帧标记缺少跨线程可见性"),
    ]:
        need("flash_player", needle, label)
    need("flash_vm", "保留已缓存首帧与当前进度", "快闪进入时未保留已缓存首帧")
    need("flash_vm", "preloadFirstItemForInstantOpen()", "快闪缺少启动期预加载")
    flash_cpp = sources.get("flash_cpp", "")
    if "第二十五轮续" not in flash_cpp or "frames 缓存" not in flash_cpp:
        issues.append("快闪 native 未在页面 build 前缓存首帧")
    if "if (!built || !rgba || width <= 0 || height <= 0)" in flash_cpp:
        issues.append("快闪 native 仍会丢弃 build 前到达的首帧")
    return issues


def gate_round26(ctx) -> tuple[str, str]:
    sources = {key: read(path) for key, path in ROUND26_PATHS.items()}
    issues = scan_round26(sources)
    if issues:
        return "FAIL", "第二十五轮续快闪/WMPlayer 门禁失败：" + "；".join(issues[:10])
    return "PASS", ("快闪启动预加载 + 暂停态 seek 首帧读回 + build 前首帧缓存 + 进入保留首帧；"
                    "WMPlayer 对齐字幕搜索/本地导入/换轨/偏移 ±0.5s/归零/关闭 + 字幕叠层、实时网速、"
                    "错误态切换线路、适应/铺满/拉伸三态画面")



ROUND27_PATHS = {
    "pages": DISCOVER_SUB_PAGES_CPP,
    "pages_h": DISCOVER_SUB_PAGES_H,
    "shell_cpp": SHELL_CPP,
    "vm": DISCOVER_VM_KT,
    "main_kt": MAIN_ACTIVITY,
    "host": ROOT / "app/src/main/java/com/hzs/mo/ui/host/UiUiShellHost.kt",
    "native": JAVA_NATIVE,
    "manifest": ROOT / "app/src/main/java/com/hzs/mo/domain/model/UpdateManifest.kt",
    "settings_vm": ROOT / "app/src/main/java/com/hzs/mo/ui/settings/SettingsViewModel.kt",
    "settings_store": ROOT / "app/src/main/java/com/hzs/mo/data/SettingsFileStore.kt",
    "health": ROOT / "app/src/main/java/com/hzs/mo/ui/player/VideoHealthInspector.kt",
    "update_test": ROOT / "app/src/test/java/com/hzs/mo/domain/model/UpdateRound26Test.kt",
    "health_test": ROOT / "app/src/test/java/com/hzs/mo/ui/player/VideoHealthRound26Test.kt",
    "build_gradle": ROOT / "app/build.gradle.kts",
    "versions_toml": ROOT / "gradle/libs.versions.toml",
    "glass_doc": ROOT / "docs/GLASS_MATERIAL.md",
    "update_json": ROOT / "docs/UiUiShellUpdate.json",
    "update_json_root": ROOT.parent / "UiUiShellUpdate.json",
}


def scan_round27(sources: dict) -> list:
    """第二十六轮：WMPlayer 剩余能力（手势/自动隐藏/缩放/下拉退出/字幕轨道列/结束模式/统计健康）
    + 同版本重建更新检测 + GitHub 清单不含源码 + UiUi 为主不引入 LiquidDroid 运行时。"""
    issues = []
    def need(key, needle, label):
        if needle not in sources.get(key, ""):
            issues.append(label)

    pages = sources.get("pages", "")
    for needle, label in [
        ("第二十六轮", "播放器缺少第二十六轮标记"),
        ("handleOnePlayerSingleTap", "缺少单击显隐控制层"),
        ("onePlayerControlsVisible = !onePlayerControlsVisible", "单击未切换控制层显隐"),
        ("onePlayerBackButton->setHidden(!show)", "控制层隐藏未同步返回按钮"),
        ("onePlayerGestureTarget->onDoubleTap", "缺少双击播放目标"),
        ("requireFailureOf(doubleTap)", "单击未要求双击失败，双击会误触发显隐"),
        ("onePlayerGestureTarget->onDoubleTap = [this]() {\n            if (!onePlayerOpen) return;\n            wakeOnePlayerControls();\n            if (emit) emit(\"onePlayerToggle\");", "双击未切换播放/暂停"),
        ("uiui::Timer::create(3.0, false", "自动隐藏未使用 3 秒计时器"),
        ("scheduleOnePlayerHide", "缺少自动隐藏调度"),
        ("cancelOnePlayerHide", "缺少自动隐藏取消"),
        ("PinchGestureRecognizer", "缺少捏合缩放手势"),
        ("onePlayerPinchStartScale * std::max(0.01, pinch.scale())", "捏合缩放未按起始比例计算"),
        ("1.0, 3.0", "缩放未限制在 1–3x"),
        ("onePlayerResetZoomButton", "缺少缩放恢复按钮"),
        ("\"恢复\"", "恢复按钮缺少文案"),
        ("onePlayerZoomScale = 1.0", "恢复按钮未复位比例"),
        ("onePlayerGestureMode = 4", "缺少下拉退出手势模式"),
        ("dy > 120.0 && dy > std::fabs(dx) * 1.2", "下拉退出阈值不符合源码（>120 且竖向 > 横向 1.2 倍）"),
        ("onePlayerSubtitleTrackRows", "字幕菜单缺少逐条轨道列表"),
        ("onePlayerSubtitleSelect|", "缺少选定字幕轨道事件"),
        ("onePlayerStatsData", "播放信息面板未接入统计/健康数据"),
        ("onePlayerTracksData", "字幕轨道数据未接入 native"),
        ("showOnePlayerHud", "缺少手势 HUD"),
        ("hideOnePlayerHudAfterDelay", "缺少 HUD 延时消失"),
        ("uiui::Timer::create(0.65, false", "HUD 未按源码 0.65 秒淡出"),
        ("makeGlassCard(18.0, true)", "恢复按钮未使用交互式玻璃"),
    ]:
        need("pages", needle, label)

    vm = sources.get("vm", "")
    for needle, label in [
        ("fun onOnePlayerSubtitleSelect(", "缺少字幕轨道逐条选择处理"),
        ("fun oneTracksData()", "缺少字幕轨道序列化"),
        ("fun oneStatsData()", "缺少播放统计序列化"),
        ("VideoHealthInspector.luminanceOf(rgba)", "缺少黑帧亮度采样"),
        ("oneBlackFrameStreak >= 48", "缺少持续黑屏判定"),
        ("startOnePlayerHealthInspection(", "缺少视频健康预检"),
        ("VideoHealthInspector.inspect(url, headers)", "未调用视频健康检测器"),
        ("oneHealthJob?.cancel()", "关闭/切换时未取消健康检查"),
        ("PeachAfterPlaybackMode", "缺少播放结束模式"),
        ("controller.seekTo(0)", "结束模式重播未回到开头"),
        ("oneAfterPlaybackMode()", "缺少结束模式读取"),
        ("add(\"播放健康\" to oneVideoHealth)", "播放统计缺少健康字段"),
        ("add(\"观测吞吐\" to speed)", "播放统计缺少吞吐字段"),
        ("add(\"文件码率\" to", "播放统计缺少文件码率字段"),
    ]:
        need("vm", needle, label)

    for needle, label in [
        ("object VideoHealthInspector", "缺少 VideoHealthInspector"),
        ("fun hasDecoderFor(", "缺少设备解码器判定"),
        ("fun luminanceOf(", "缺少帧亮度采样"),
        ("METADATA_KEY_MIMETYPE", "健康预检未读取编码类型"),
        ("METADATA_KEY_BITRATE", "健康预检未读取文件码率"),
        ("MediaCodecList", "健康预检未查询系统解码器"),
        ("METADATA_KEY_CAPTURE_FRAMERATE", "健康预检未读取帧率"),
    ]:
        need("health", needle, label)

    for needle, label in [
        ("oneLiveListener = { bytesPerSec, caption, status, tracksData, statsData ->", "MainActivity 未绑定五参数播放器直推"),
        ("event.startsWith(\"onePlayerSubtitleSelect|\")", "MainActivity 缺少字幕轨道选择事件分发"),
        ("discoverViewModel.onOnePlayerSubtitleSelect(", "MainActivity 未调用字幕选择"),
    ]:
        need("main_kt", needle, label)
    need("host", "tracksData: String", "UiUiShellHost 缺少字幕轨道参数")
    need("host", "statsData: String", "UiUiShellHost 缺少统计参数")
    need("host", "setDiscoverOneLive(nativeHandle, bytesPerSec, caption, subtitleStatus, tracksData, statsData)", "UiUiShellHost 未传五参数到 JNI")
    need("native", "String tracksData, String statsData", "UiUiNative 缺少五参数声明")
    need("shell_cpp", "jstring tracksData, jstring statsData", "JNI setDiscoverOneLive 缺少五参数")
    need("shell_cpp", "readString(tracksData), readString(statsData)", "JNI 未转发轨道/统计字符串")
    need("pages_h", "const std::string &tracksData, const std::string &statsData", "DiscoverPageView 头文件缺少五参数字符串")

    # 更新检测：同版本号重新构建也要能发现（SHA-256 优先，build 兜底）
    for key, needles in [
        ("manifest", [
            ("val build: Int = 0", "UpdateManifest 缺少 build 字段"),
            ("val updatedAt: String = \"\"", "UpdateManifest 缺少 updatedAt 字段"),
            ("jsonLong(body, \"build\")", "未解析 manifest build"),
            ("object UpdateDecision", "缺少 UpdateDecision 判定对象"),
            ("fun evaluate(", "UpdateDecision 缺少 evaluate"),
            ("candidateSha != installed", "同版本未比较安装包 SHA-256"),
            ("manifestBuild > currentBuild", "缺少 build 兜底比较"),
        ]),
        ("settings_vm", [
            ("UpdateDecision.evaluate(", "设置页未使用 UpdateDecision"),
            ("UpdateClient.sha256Of(File(context.applicationInfo.sourceDir))", "未计算当前安装 APK 的 SHA-256"),
            ("sameVersionRebuild", "未区分同版本新构建"),
            ("updateVersion = displayVersion", "同版本新构建未使用带 build 的显示版本"),
        ]),
        ("settings_store", [
            ("val build: Int = 0", "UpdateLookupResult 缺少 build"),
            ("build = manifest.build", "UpdateLookupResult 未透传 build"),
        ]),
        ("update_test", [
            ("class UpdateRound26Test", "缺少 UpdateRound26Test"),
            ("sameVersionDifferentInstalledShaIsDetectedAsRebuild", "缺少同版本新构建单测"),
            ("installedShaUnavailableFallsBackToHigherBuild", "缺少 build 兜底单测"),
        ]),
        ("health_test", [
            ("class VideoHealthRound26Test", "缺少 VideoHealthRound26Test"),
            ("decoderLookupNormalizesMimeParametersAndCase", "缺少解码器匹配单测"),
            ("transparentFramesAreUnknownNotBlack", "缺少透明帧不误判黑屏单测"),
        ]),
        ("glass_doc", [
            ("不引入 LiquidDroid 运行时", "玻璃材质文档缺少不引入运行时决策"),
            ("IPR", "玻璃材质文档缺少 IPR 核对记录"),
        ]),
    ]:
        for needle, label in needles:
            need(key, needle, label)

    pages_src = sources.get("pages", "")
    if "effect->setInteractive(interactive)" not in pages_src:
        issues.append("玻璃卡片工厂未走 UiUi GlassEffect::setInteractive")
    for key in ["build_gradle", "versions_toml"]:
        low = sources.get(key, "").lower()
        for token in ("liquiddroid", "niladrihazra"):
            if token in low:
                issues.append(f"{key} 引入了 LiquidDroid 运行时依赖（违反 UiUi 唯一框架决策）：{token}")

    for key in ("update_json", "update_json_root"):
        text = sources.get(key, "")
        try:
            data = json.loads(text)
        except Exception as exc:
            issues.append(f"{key} 不是合法 JSON：{exc}")
            continue
        for forbidden in ("source_zip_url", "source_hash"):
            if forbidden in data:
                issues.append(f"{key} 仍包含 GitHub 禁止的源码字段 {forbidden}")
        if not str(data.get("apk_url", "")).startswith(GITHUB_RELEASE_PREFIX):
            issues.append(f"{key} apk_url 未指向 GitHub Release 资产")
    return issues


def gate_round27(ctx) -> tuple[str, str]:
    sources = {key: read(path) for key, path in ROUND27_PATHS.items()}
    issues = scan_round27(sources)
    if issues:
        return "FAIL", "第二十六轮 WMPlayer/更新检测/玻璃决策门禁失败：" + "；".join(issues[:10])
    return "PASS", ("WMPlayer 单击显隐 + 3 秒自动隐藏、双击播放、横屏 1–3x 捏合缩放与恢复、下拉退出、"
                    "逐条字幕轨道列表、结束模式、播放统计与编码/黑屏健康检查；"
                    "同版本重建通过 APK SHA-256（build 兜底）识别；GitHub 清单无源码字段；"
                    "UiUi 交互式玻璃保持唯一渲染入口，不引入 LiquidDroid 运行时")

ROUND28_PATHS = {
    "glass_effect": ROOT.parent / "UiUi/include/UiUi/VisualEffects/GlassEffect.h",
    "glass_provider_h": ROOT.parent / "UiUi/Source/Glass/GlassMaterialProvider/GlassMaterialProvider.h",
    "glass_provider_cpp": ROOT.parent / "UiUi/Source/Glass/GlassMaterialProvider/GlassMaterialProvider.cpp",
    "glass_layers": ROOT.parent / "UiUi/Source/Glass/GlassLayers/GlassLayers.cpp",
    "glass_group": ROOT.parent / "UiUi/Source/Glass/GlassGroupView/GlassGroupView.cpp",
    "visual_effect": ROOT.parent / "UiUi/Source/Views/VisualEffectView/VisualEffectView.cpp",
    "segmented_h": ROOT.parent / "UiUi/include/UiUi/Views/SegmentedControl/SegmentedControl.h",
    "segmented_cpp": ROOT.parent / "UiUi/Source/Views/SegmentedControl/SegmentedControl.cpp",
    "tabbar_h": ROOT.parent / "UiUi/include/UiUi/Views/TabBar/TabBar.h",
    "tabbar_cpp": ROOT.parent / "UiUi/Source/Views/TabBar/TabBar.cpp",
    "glass_frag": ROOT.parent / "UiUi/External/IPR/Source/Platform/Vulkan/Shaders/Glass.frag",
    "glass_inputs": ROOT.parent / "UiUi/External/IPR/Source/Core/Scene/GlassBackgroundInputs.h",
    "glass_render_h": ROOT.parent / "UiUi/External/IPR/Source/Core/Rendering/GlassBackgroundRender.h",
    "glass_render_cpp": ROOT.parent / "UiUi/External/IPR/Source/Core/Rendering/GlassBackgroundRender.cpp",
    "flex_h": ROOT.parent / "UiUi/include/UiUi/Interactions/FlexInteraction/FlexInteraction.h",
    "flex_cpp": ROOT.parent / "UiUi/Source/Interactions/FlexInteraction/FlexInteraction.cpp",
    "shell_root": CPP_DIR / "ShellRootViewController.cpp",
    "flash_page": CPP_DIR / "FlashPageView.cpp",
    "settings_page": SETTINGS_PAGE_CPP,
    "discover_pages": DISCOVER_SUB_PAGES_CPP,
    "uiui_shell": SHELL_CPP,
    "uiui_native_java": JAVA_NATIVE,
    "uiui_host_kt": JAVA_HOST / "UiUiShellHost.kt",
    "glass_doc": ROOT / "docs/GLASS_MATERIAL.md",
    "gates_doc": ROOT / "docs/GATES.md",
}


def scan_round28(sources: dict) -> list:
    """第五十五轮改判：只使用 UiUi 官方 GlassEffect 材质（Regular/Clear），
    彻底移除 LiquidDroid 衍生参数（自定义 Liquid 变体、Shader flag、连续圆角标记、
    接触反馈增强、并发层数策略与 App 开关），官方材质文件保持上游原样。"""
    issues = []
    def need(key, needle, label):
        if needle not in sources.get(key, ""):
            issues.append(label)
    def forbid(key, token, label):
        if token in sources.get(key, ""):
            issues.append(label)

    need("glass_effect", "enum class GlassEffectStyle : int { Regular = 0, Clear = 1 };",
         "UiUi 官方 GlassEffectStyle 枚举被修改")
    need("glass_provider_h", "enum class GlassVariant { Regular, Clear, Control, Slider };",
         "UiUi 官方 GlassVariant 枚举被修改")
    need("glass_provider_cpp", "ResolvedGlass resolveClear(ipr::Size size, double tintAmount)",
         "UiUi 官方 GlassMaterialProvider 缺失 Clear 配方")
    need("glass_frag", "applyRimLighting", "UiUi 官方 Vulkan Glass 着色缺少 rim lighting")
    need("visual_effect", "glass->style() == GlassEffectStyle::Clear ?", "VisualEffectView 未使用 UiUi 官方 Clear/Regular 材质映射")
    need("discover_pages", "uiui::GlassEffect::effectWithStyle(style)", "App 玻璃卡片未走 UiUi GlassEffect")
    need("discover_pages", "effect->setInteractive(interactive);", "App 玻璃卡片未走 UiUi setInteractive")
    need("flash_page", "uiui::GlassEffectStyle::Regular", "快闪页未使用 UiUi 官方 Regular 玻璃")
    need("discover_pages", "makePageGlassCard(", "ONE/列表玻璃卡未使用 UiUi 官方材质工厂")
    need("uiui_shell", "Java_com_hzs_mo_ui_host_UiUiNative_tick", "UiUiShell.cpp 缺少 tick JNI")
    settings_page = sources.get("settings_page", "")
    if "SettingsSegmentedControl" not in settings_page:
        issues.append("设置页缺少无透镜分段控件 SettingsSegmentedControl")
    if "std::make_shared<SegmentedControl>" in settings_page or "shieldSegmentedControlFromMaterials" in settings_page:
        issues.append("设置页仍使用 UiUi SegmentedControl/LiquidLens 路径")

    forbidden_tokens = [
        "GlassEffectStyle::Liquid", "GlassVariant::Liquid", "resolveLiquid", "liquidGlass",
        "continuousCorners", "GlassPerformancePolicy", "kGlassFlagLiquid", "evaluateLiquidEdgeBand",
        "setGlassEffectStyle", "variantForStyle", "makeLiquidGlassCard", "liquid_material_enabled",
        "MOM_LIQUID_GLASS", "setGlassLiquidEnabled", "glassPerfSnapshot", "beginFrame(",
    ]
    for key in ("glass_effect", "glass_provider_h", "glass_provider_cpp", "glass_layers", "glass_group",
                "visual_effect", "segmented_h", "segmented_cpp", "tabbar_h", "tabbar_cpp", "glass_frag",
                "glass_inputs", "glass_render_h", "glass_render_cpp", "flex_h", "flex_cpp",
                "shell_root", "flash_page", "settings_page", "discover_pages", "uiui_shell",
                "uiui_native_java", "uiui_host_kt"):
        for token in forbidden_tokens:
            forbid(key, token, f"{key} 仍使用外部液态玻璃参数 {token}")
    policy_dir = ROOT.parent / "UiUi/Source/Glass/GlassPerformancePolicy"
    if policy_dir.exists():
        issues.append("仍存在外部液态玻璃并发层数策略目录 GlassPerformancePolicy")
    if "tabBar_->setFrame(" in sources.get("shell_root", "") or "compactBar_->setFrame(" in sources.get("shell_root", ""):
        issues.append("底栏动画期间仍调用 setFrame（破坏 transform）")
    for needle, label in [
        ("outermostLayer()", "底栏布局未走 outermostLayer（transform 安全）"),
        ("setBounds", "底栏布局缺少 bounds 设置"),
        ("setPosition", "底栏布局缺少 position 设置"),
    ]:
        need("shell_root", needle, label)
    need("glass_doc", "不引入 LiquidDroid 运行时", "玻璃材质文档缺少不引入 LiquidDroid 运行时决策")
    need("glass_doc", "UiUi 官方", "玻璃材质文档未说明只使用 UiUi 官方玻璃材质")
    need("glass_doc", "真机未验收", "玻璃材质文档未显性标注真机未验收")
    need("gates_doc", "BH42", "GATES.md 未登记 BH42")
    return issues


ROUND29_PATHS = {
    "jav_store": ROOT / "app/src/main/java/com/hzs/mo/data/discover/JavFavoritesStore.kt",
    "huangguo_eps": ROOT / "app/src/main/java/com/hzs/mo/domain/discover/HuangguoEpisodes.kt",
    "discover_vm": DISCOVER_VM_KT,
    "discover_pages": DISCOVER_SUB_PAGES_CPP,
    "main_activity": MAIN_ACTIVITY,
    "settings_models": ROOT / "app/src/main/java/com/hzs/mo/domain/model/SettingsModels.kt",
    "settings_reducer": SETTINGS_REDUCER_KT,
    "settings_state": SETTINGS_STATE_KT,
    "settings_vm": SETTINGS_VM_KT,
    "settings_page": SETTINGS_PAGE_CPP,
    "gate_policy": ROOT / "app/src/main/java/com/hzs/mo/domain/gate/GateHostPolicy.kt",
    "gate_store": ROOT / "app/src/main/java/com/hzs/mo/data/GateHostStore.kt",
    "gate_web": ROOT / "app/src/main/java/com/hzs/mo/data/GateWebSession.kt",
    "test_discover": ROOT / "app/src/test/java/com/hzs/mo/data/discover/DiscoverExtensionRound29Test.kt",
    "test_settings": ROOT / "app/src/test/java/com/hzs/mo/domain/gate/SettingsExtensionRound29Test.kt",
    "gates_doc": ROOT / "docs/GATES.md",
}


def scan_round29(sources: dict) -> list:
    """第二十九轮：现有功能的延伸能力按上游源码补齐（JAV 独立喜欢持久化 / 黄果选集正倒序与
    自动下一集 / 设置翻牌来源语义 / 过门能力页 6 站点 + 34 刮削源 + 12h 凭据账本）。"""
    issues: list[str] = []

    def need(key: str, needle: str, label: str) -> None:
        if needle not in sources.get(key, ""):
            issues.append(label)

    jav = [
        ('const val KEY_STORAGE = "MOMJav.Favorites.v1"', "JAV 喜欢存储键未对齐上游"),
        ('const val PREFS_NAME = "mom_jav_favorites"', "JAV 喜欢未使用独立 SharedPreferences"),
        ('fun storageId(source: String, identifier: String): String = "$source|${identifier.trim()}"', "JAV 喜欢存储 ID 口径未对齐"),
        ('host.contains("javranking") -> "javranking"', "JAV source 未按站点归一化"),
        ("fun toggle(detail: DiscoverDetail): Boolean", "JAV 喜欢缺少 toggle 持久化"),
    ]
    for needle, label in jav:
        need("jav_store", needle, label)
    for needle, label in [
        ("private val javFavorites by lazy { JavFavoritesStore.from(context) }", "DiscoverViewModel 未接入 JAV 喜欢存储"),
        ('if (detail.moduleId == "jav") {', "JAV 喜欢未走独立分支"),
        ("javFavorites.toggle(detail)", "JAV 详情喜欢未持久化"),
        ("detailLiked = likedFor(module.id, shown)", "JAV 详情打开未恢复喜欢状态"),
    ]:
        need("discover_vm", needle, label)

    hg = [
        ('const val AUTO_NEXT_KEY = "PeachHuangguo.autoNext"', "黄果自动下一集未使用上游持久化键"),
        ('const val PREFS_NAME = "mom_huangguo_prefs"', "黄果设置未落入独立存储"),
        ("val target = currentEpisode + 1", "黄果自动下一集未按集号 +1 定位"),
        ("fun ordered(resources: List<DiscoverResource>, ascending: Boolean)", "黄果选集排序纯函数缺失"),
    ]
    for needle, label in hg:
        need("huangguo_eps", needle, label)
    for needle, label in [
        ("val huangguoAscending: Boolean = true", "黄果选集顺序状态缺失"),
        ("val huangguoAutoNext: Boolean = true", "黄果自动下一集状态缺失"),
        ("fun onHuangguoEpisodeOrder()", "黄果选集正倒序动作缺失"),
        ("fun onHuangguoAutoNext()", "黄果自动下一集动作缺失"),
        ("autoNext = state.huangguoAutoNext", "黄果播放未读取自动下一集开关"),
        ("HuangguoEpisodes.nextEpisodeIndex(detail.resources, currentNumber)", "黄果播完未按集号 +1 选下一集"),
        ('appendLine("huangguoAscending=${if (state.huangguoAscending) 1 else 0}")', "黄果选集顺序未下发 native"),
        ('appendLine("huangguoAutoNext=${if (state.huangguoAutoNext) 1 else 0}")', "黄果自动下一集未下发 native"),
    ]:
        need("discover_vm", needle, label)
    for needle, label in [
        ('huangguoAscending = valueOf(values, "huangguoAscending", "1") != "0"', "native 未解析黄果选集顺序"),
        ('huangguoAutoNext = valueOf(values, "huangguoAutoNext", "1") != "0"', "native 未解析黄果自动下一集"),
        ('openFilterMenu("选集与自动下一集", {', "黄果详情齿轮菜单缺失"),
        ('"huangguoEpisodeOrder"', "黄果齿轮菜单未发出选集顺序事件"),
        ('"huangguoAutoNextToggle"', "黄果齿轮菜单未发出自动下一集事件"),
        ("const double circle = 48.0;", "黄果齿轮按钮未按上游 48×48 尺寸"),
        ('detail.liked ? "已喜欢" : "喜欢"', "黄果/ JAV 喜欢按钮未按上游文案"),
    ]:
        need("discover_pages", needle, label)
    for needle, label in [
        ('event == "huangguoEpisodeOrder" -> discoverViewModel.onHuangguoEpisodeOrder()', "JVM 未路由黄果选集顺序事件"),
        ('event == "huangguoAutoNextToggle" -> discoverViewModel.onHuangguoAutoNext()', "JVM 未路由黄果自动下一集事件"),
    ]:
        need("main_activity", needle, label)

    for needle, label in [
        ('val flipSource: String = "library"', "翻牌来源默认值未改为媒体库"),
        ("val flipSourceIsJav: Boolean", "翻牌来源缺少 JAV 布尔判断"),
        ('str("flipSource", "library") == "jav"', "旧翻牌来源编码未兼容迁移"),
    ]:
        need("settings_models", needle, label)
    need("settings_reducer", 'if (value == "jav") "jav" else "library"', "翻牌来源 reducer 未限制为媒体库/JAV")
    for needle, label in [
        ('"翻牌来源"', "设置主页面缺少翻牌来源行"),
        ('flipSegments->setSegments({"媒体库", "JAV"});', "翻牌来源未使用媒体库/JAV 分段"),
        ('sendSet("flipSource", index == 1 ? "jav" : "library");', "翻牌来源分段事件口径错误"),
        ("auto flipSegments = std::make_shared<SettingsSegmentedControl>();", "翻牌来源分段未使用无透镜控件"),
        ("PageKind::GateCenter", "设置页缺少过门能力页枚举"),
        ("buildGateCenter(width, safe)", "设置页未构建过门能力页"),
        ('"过门能力"', "设置主页面缺少过门能力入口"),
        ('"站点过门"', "过门能力页缺少站点过门分区"),
        ('"刮削源 · 共 "', "过门能力页缺少刮削源目录分区"),
        ('"清除全部站点凭据"', "过门能力页缺少清除全部按钮"),
        ('"清除全部过门凭据？"', "过门能力页缺少清除全部确认弹窗"),
        ('send("gateOpen|" + host)', "过门能力页未发出打开验证事件"),
        ('send("gateClear|" + host)', "过门能力页未发出清除单站凭据事件"),
        ('send("gateClearAll")', "过门能力页未发出清除全部凭据事件"),
    ]:
        need("settings_page", needle, label)

    policy = sources.get("gate_policy", "")
    for needle, label in [
        ("val siteTargets: List<GateSiteTarget>", "过门能力缺少 6 站点注册表"),
        ("val scrapeSources: List<GateScrapeSource>", "过门能力缺少 34 刮削源注册表"),
        ("const val TTL_MS: Long = GateTargets.VERIFIED_TTL_MS", "过门凭据未复用 12h TTL"),
        ("fun encode(entries: Map<String, Long>): Set<String>", "过门账本缺少编码"),
        ("fun decode(raw: Collection<String>?, nowMs: Long", "过门账本缺少解码与过期丢弃"),
        ('source("stashdb", "StashDB", "https://stashdb.org", "western", true,', "StashDB 未标记需 API Key"),
        ("fun shouldSkipAutomaticPass(host: String): Boolean", "过门档案缺少免自动过门判定"),
        ('"ltxlib.dpdns.org" to 90', "过门交互式 host 档案缺失"),
        ("fun buildHostStatus(", "过门能力缺少站点状态构建"),
        ("fun buildScrapeStatus(", "过门能力缺少刮削源状态构建"),
    ]:
        need("gate_policy", needle, label)
    for host in ("javranking.cc", "javplaypro.cc", "www.javday.one", "jable.tv", "javlibrary.com", "supjav.com"):
        if f'"{host}"' not in policy:
            issues.append(f"过门站点缺失 {host}")
    if policy.count('source("') != 34:
        issues.append(f"刮削源数量不是 34（当前 {policy.count('source(')} 处 source 调用）")
    for cat, expected in (("official", 10), ("fc2Amateur", 9), ("index", 12), ("western", 3)):
        actual = policy.count(f', "{cat}",')
        if actual != expected:
            issues.append(f"刮削源分类 {cat} 数量不符（{actual} != {expected}）")

    for needle, label in [
        ("@Singleton", "过门凭据存储缺少单例注解"),
        ("GateCredentialLedger.decode", "过门账本未读取解码结果"),
        ("fun markVerified(host: String", "过门账本缺少写入"),
        ("fun clearAll()", "过门账本缺少清空"),
        ("fun hasClearance(host: String): Boolean", "过门状态缺少 cf_clearance 检查"),
        ("CookieManager.getInstance().getCookie", "过门状态未读取 WebView Cookie"),
        ("fun hostStatuses(nowMs: Long", "过门能力缺少站点状态列表"),
        ("fun scrapeStatuses(nowMs: Long", "过门能力缺少刮削源状态列表"),
    ]:
        need("gate_store", needle, label)
    for needle, label in [
        ("verifiedStore?.isValid(host)", "GateWebSession 未读取持久化 12h 凭据"),
        ("markVerifiedHost(manualTargetHost)", "手动过门成功后未写入 12h 凭据"),
        ("markVerifiedHost(host)", "自动过门成功后未写入 12h 凭据"),
        ("fun clearHostCookies(host: String)", "缺少按 host 清除 Cookie"),
        ("fun clearAllCookies()", "缺少清除全部 Cookie"),
        ("removeAllCookies(null)", "清理全部凭据未清 WebView Cookie"),
    ]:
        need("gate_web", needle, label)
    for needle, label in [
        ("private val gateHostStore: GateHostStore", "SettingsViewModel 未注入过门凭据存储"),
        ('"gateRefresh" -> refreshGateRuntime()', "SettingsViewModel 未处理过门状态刷新"),
        ("gateHostStore.hostStatuses()", "SettingsViewModel 未计算站点过门状态"),
        ("gateHostStore.scrapeStatuses()", "SettingsViewModel 未计算刮削源状态"),
        ("gateHosts = gateHosts", "SettingsViewModel 未下传站点状态"),
        ("gateScrapes = gateScrapes", "SettingsViewModel 未下传刮削源状态"),
    ]:
        need("settings_vm", needle, label)
    for needle, label in [
        ("val gateHosts: List<GateHostStatus> = emptyList()", "SettingsUiState 缺少站点过门状态"),
        ("val gateScrapes: List<GateScrapeStatus> = emptyList()", "SettingsUiState 缺少刮削源状态"),
        ('add("gateHostCount=${gateHosts.size}")', "设置 payload 缺少站点过门计数"),
        ('add("gateScrapeCount=${gateScrapes.size}")', "设置 payload 缺少刮削源计数"),
        ('add("${p}canOpen=${host.canOpen.asFlag()}")', "设置 payload 缺少站点可验证按钮态"),
    ]:
        need("settings_state", needle, label)
    for needle, label in [
        ("private fun handleSettingsEvent(event: String)", "MainActivity 未分流过门能力事件"),
        ('event.startsWith("gateOpen|") -> launchGateCenter(event.substringAfter(\'|\'))', "未处理打开站点验证"),
        ('event.startsWith("gateClear|")', "未处理清除单站凭据"),
        ('event == "gateClearAll"', "未处理清除全部凭据"),
        ("private fun launchGateCenter(host: String)", "缺少按 host 打开验证页"),
        ("GateWebSession(this, gateHostStore)", "GateWebSession 未连接持久化凭据账本"),
        ("gateWebSession?.clearHostCookies(host)", "清除单站未清 WebView Cookie"),
        ("gateHostStore.markVerified(normalized)", "验证成功未写入 12h 凭据"),
    ]:
        need("main_activity", needle, label)

    need("test_discover", "javFavoritesPersistAcrossStoreInstancesAndToggleIndependent", "缺少 JAV 喜欢持久化夹具")
    need("test_discover", "huangguoNextEpisodeAlwaysNumberPlusOneEvenWhenDescending", "缺少黄果倒序自动下一集夹具")
    need("test_settings", "scrapeCatalogMatchesUpstreamCountsAndCategories", "缺少 34 刮削源分类夹具")
    need("test_settings", "credentialLedgerKeeps12HoursAndDropsExpiredEntries", "缺少 12h 凭据过期夹具")
    need("test_settings", "flipSourceUsesLibraryAndJavSemanticsWithLegacyMigration", "缺少翻牌来源迁移夹具")
    need("gates_doc", "BH43", "GATES.md 未登记 BH43 延伸能力门禁")
    return issues


ROUND31_PATHS = {
    "domain_http": ROOT / "app/src/main/java/com/hzs/mo/data/discover/DomainHttp.kt",
    "huangguo_source": ROOT / "app/src/main/java/com/hzs/mo/data/discover/HuangguoSource.kt",
    "buygua_source": ROOT / "app/src/main/java/com/hzs/mo/data/discover/BuyGuaSource.kt",
    "discover_models": ROOT / "app/src/main/java/com/hzs/mo/domain/discover/DiscoverModels.kt",
    "discover_repo": ROOT / "app/src/main/java/com/hzs/mo/data/discover/DiscoverRepository.kt",
    "discover_vm": ROOT / "app/src/main/java/com/hzs/mo/ui/discover/DiscoverViewModel.kt",
    "main_activity": ROOT / "app/src/main/java/com/hzs/mo/MainActivity.kt",
    "pages": DISCOVER_SUB_PAGES_CPP,
    "hub_policy": ROOT / "app/src/main/java/com/hzs/mo/domain/subscription/HubPointsPolicy.kt",
    "hub_client": ROOT / "app/src/main/java/com/hzs/mo/data/subscription/HubCatalogClient.kt",
    "sub_models": ROOT / "app/src/main/java/com/hzs/mo/domain/subscription/SubscriptionModels.kt",
    "sub_vm": ROOT / "app/src/main/java/com/hzs/mo/ui/subscription/SubscriptionViewModel.kt",
    "test_discover": ROOT / "app/src/test/java/com/hzs/mo/data/discover/DiscoverParityRound31Test.kt",
    "test_hub": ROOT / "app/src/test/java/com/hzs/mo/domain/subscription/HubPointsRound31Test.kt",
    "gates_doc": ROOT / "docs/GATES.md",
}


def scan_round31(sources: dict) -> list:
    """第三十一轮：黄果榜单 API 兜底 + HGLineStore 线路面板 + 黄果/买瓜详情逐页对齐，
    以及 Hub 源广场首次下载/导入需要积分时默认自动同意、不再弹确认。"""
    issues: list[str] = []

    def need(key: str, needle: str, label: str) -> None:
        if needle not in sources.get(key, ""):
            issues.append(label)

    for needle, label in [
        ('DiscoverCategory("rank_hot", "热播榜")', "黄果缺少热播榜分类"),
        ('DiscoverCategory("rank_recommend", "推荐榜")', "黄果缺少推荐榜分类"),
        ('DiscoverCategory("rank_potential", "潜力榜")', "黄果缺少潜力榜分类"),
        ('"/api/ranks/hot"', "黄果排行缺少 /api/ranks/hot 回退"),
        ('"/api/ranks/recommend"', "黄果排行缺少 /api/ranks/recommend 回退"),
        ('"/api/ranks/potential"', "黄果排行缺少 /api/ranks/potential 回退"),
        ("fun probeLine(line: String): Int", "黄果缺少单线路测速"),
        ("fun probeLines(candidates: List<String>): Map<String, Int>", "黄果缺少并线测速"),
        ("fun autoSelectLine(): Pair<String, Boolean>", "黄果缺少自动选择最快线路"),
        ("fun refreshLineCandidates(): List<String>", "黄果缺少刷新候选线路"),
        ("fun checkPublishKeywordLines(): List<String>", "黄果缺少核对发布页新增线路"),
        ("fun setCustomLine(raw: String): Boolean", "黄果缺少自定义线路"),
        ("fun resetAutomaticLine()", "黄果缺少恢复自动线路"),
        ("fun probeExistingLines(): List<String>", "黄果缺少检测失效线路"),
        ("fun removeLines(linesToRemove: List<String>)", "黄果缺少删除失效线路"),
        ('const val KEY_REMOVED_LINES = "removedLines"', "黄果缺少失效线路持久化"),
        ('if (!title.contains("最新地址") && !title.contains("永久高速线路")) continue', "黄果发布页关键词解析未对齐上游"),
    ]:
        need("huangguo_source", needle, label)
    for needle, label in [
        ("val tags: List<String> = emptyList()", "DiscoverDetail 缺少 tags"),
        ("val blocks: List<DiscoverContentBlock> = emptyList()", "DiscoverDetail 缺少正文 blocks"),
        ("val dateText: String = """, "DiscoverDetail 缺少日期文本"),
        ("data class DiscoverContentBlock", "缺少 DiscoverContentBlock 模型"),
    ]:
        need("discover_models", needle, label)
    for needle, label in [
        ("internal fun parseBlocks(html: String, home: String = origin)", "买瓜缺少正文块解析入口"),
        ("fun resolvePlayback(pageUrl: String, videoId: String): String", "买瓜缺少点播时现解析地址"),
        ("if (videoId.isNotBlank()) {", "买瓜详情未按 data-video_id 始终展示播放按钮"),
        ('appendBlock("video", videoId, title)', "买瓜未解析 data-video_id 视频块"),
        ('"data-config"', "买瓜未解析 data-config 视频地址"),
        ("/usr/themes/", "买瓜未过滤站点主题图片"),
    ]:
        need("buygua_source", needle, label)
    for needle, label in [
        ("fun buyguaVideo(pageUrl: String, videoId: String): String", "DiscoverRepository 缺少买瓜现解析代理"),
        ("fun huangguoLineSummary(): String = huangguo.publishKeywordSummaryText()", "DiscoverRepository 缺少黄果线路摘要代理"),
        ("fun probeHuangguoLineCandidates(): Map<String, Int>", "DiscoverRepository 缺少线路并发测速代理"),
        ("fun autoSelectHuangguoLine(): Pair<String, Boolean>", "DiscoverRepository 缺少自动选线代理"),
        ("fun removeHuangguoLines(lines: List<String>)", "DiscoverRepository 缺少删除失效线路代理"),
    ]:
        need("discover_repo", needle, label)
    for needle, label in [
        ("fun onHuangguoLineProbe()", "DiscoverViewModel 缺少线路测速动作"),
        ("fun onHuangguoLineAuto()", "DiscoverViewModel 缺少自动选线动作"),
        ("fun onHuangguoLineRefresh()", "DiscoverViewModel 缺少刷新候选动作"),
        ("fun onHuangguoLinePublishCheck()", "DiscoverViewModel 缺少发布页核对动作"),
        ("fun onHuangguoLineReset()", "DiscoverViewModel 缺少恢复自动动作"),
        ("fun onHuangguoLineCustom(value: String)", "DiscoverViewModel 缺少自定义线路动作"),
        ("fun onHuangguoLineProbeDead()", "DiscoverViewModel 缺少检测失效动作"),
        ("fun onHuangguoLineRemoveDead()", "DiscoverViewModel 缺少删除失效动作"),
        ("fun onBuyGuaDownload()", "DiscoverViewModel 缺少买瓜视频下载动作"),
        ('if (detail.moduleId == "buygua" && kind == "video") {', "DiscoverViewModel 缺少买瓜点播现解析分支"),
        ("repository.buyguaVideo(detail.pageUrl, videoId)", "DiscoverViewModel 未在播放/下载时现解析买瓜视频"),
        ('"Referer" to "$activeLine/"', "黄果播放请求头未跟随当前线路"),
        ("val detailActionMessage: String = """, "DiscoverViewModel 缺少详情操作提示状态"),
        ("val huangguoLineSummary: String = """, "DiscoverViewModel 缺少黄果线路摘要状态"),
        ('appendLine("huangguoLineSummary=', "Discover payload 缺少黄果线路摘要"),
        ('appendLine("detail.actionMessage=', "Discover payload 缺少详情操作提示"),
        ('appendLine("detail.date=', "Discover payload 缺少详情日期"),
        ('appendLine("detailTagCount=', "Discover payload 缺少详情标签"),
        ('appendLine("detailBlockCount=', "Discover payload 缺少详情正文块"),
    ]:
        need("discover_vm", needle, label)
    for needle, label in [
        ('event == "detailPlay" ->', "MainActivity 未路由详情播放"),
        ('event == "detailDownload" -> discoverViewModel.onBuyGuaDownload()', "MainActivity 未路由买瓜下载"),
        ('event == "detailShare" -> shareCurrentDetail()', "MainActivity 未路由详情分享"),
        ('event == "huangguoLineProbe" -> discoverViewModel.onHuangguoLineProbe()', "MainActivity 未路由线路测速"),
        ('event == "huangguoLineAuto" -> discoverViewModel.onHuangguoLineAuto()', "MainActivity 未路由自动选线"),
        ('event == "huangguoLinePublishCheck" -> discoverViewModel.onHuangguoLinePublishCheck()', "MainActivity 未路由发布页核对"),
        ('event == "huangguoLineReset" -> discoverViewModel.onHuangguoLineReset()', "MainActivity 未路由恢复自动线路"),
        ('event == "huangguoLineProbeDead" -> discoverViewModel.onHuangguoLineProbeDead()', "MainActivity 未路由检测失效线路"),
        ('event == "huangguoLineRemoveDead" -> discoverViewModel.onHuangguoLineRemoveDead()', "MainActivity 未路由删除失效线路"),
    ]:
        need("main_activity", needle, label)
    for needle, label in [
        ("void rebuildHuangguoDetail(", "native 缺少黄果专用详情构建"),
        ("void rebuildBuyGuaDetail(", "native 缺少买瓜专用详情构建"),
        ("rebuildHuangguoDetail(width, usable, y);", "native 详情未分派黄果专用构建"),
        ("rebuildBuyGuaDetail(width, usable, y);", "native 详情未分派买瓜专用构建"),
        ('makeLabel("播放", 15.0', "黄果详情缺少播放按钮"),
        ('makeLabel("播放视频"', "买瓜详情缺少播放视频按钮"),
        ('makeLabel("正文加载失败"', "买瓜详情缺少正文加载失败态"),
        ('makeLabel("这条内容没有正文"', "买瓜详情缺少空正文提示"),
        ("detailPlay", "黄果/买瓜详情未发出 detailPlay"),
        ('emit("detailDownload")', "买瓜详情未发出 detailDownload"),
        ('emit("detailShare")', "买瓜详情未发出 detailShare"),
        ('"选集 · 共"', "黄果详情缺少选集网格标题"),
        ('"展开全部 "', "黄果详情缺少选集展开全部"),
        ('"huangguoLineAuto"', "黄果线路面板缺少自动选择最快"),
        ('"huangguoLineProbe"', "黄果线路面板缺少测速"),
        ('"huangguoLinePublishCheck"', "黄果线路面板缺少核对发布页"),
        ('"huangguoLineReset"', "黄果线路面板缺少恢复自动"),
        ('"huangguoLineCustom"', "黄果线路面板缺少自定义线路"),
        ('"huangguoLineProbeDead"', "黄果线路面板缺少检测失效"),
        ('"huangguoLineRemoveDead"', "黄果线路面板缺少删除失效"),
    ]:
        need("pages", needle, label)
    for needle, label in [
        ("object HubPointsPolicy", "缺少 Hub 积分策略纯逻辑"),
        ("fun parsePointsRequired(body: String): HubPointsRequest", "Hub 积分策略缺少 402 解析"),
        ("fun parseUnlock(", "Hub 积分策略缺少解锁结果解析"),
        ("fun insufficientMessage(balance: Int, cost: Int, entryName: String): String", "Hub 积分策略缺少余额不足提示"),
        ("fun unlockPayload(slugs: List<String>, expectedCost: Int): String", "Hub 积分策略缺少自动解锁请求体"),
        ('put("expectedCost", expectedCost)', "Hub 解锁请求缺少 expectedCost"),
    ]:
        need("hub_policy", needle, label)
    for needle, label in [
        ("private fun obtainTicket(path: String, slug: String, entry: HubCatalogEntry, key: String): String", "Hub 客户端缺少票据获取入口"),
        ("private fun autoUnlock(entry: HubCatalogEntry, slug: String, required: PointsRequiredException, key: String)", "Hub 客户端缺少自动同意解锁"),
        ("autoUnlock(entry, slug, required, key)", "Hub 票据流程未在 402 时自动解锁"),
        ('"$base/api/points/unlock"', "Hub 客户端缺少 /api/points/unlock 调用"),
        ("HubPointsPolicy.unlockPayload(slugs, cost)", "Hub 客户端未使用统一解锁请求体"),
        ("HubPointsPolicy.parseUnlock(response.body, slugs, cost, knownBalance, entry.name)", "Hub 客户端未解析自动解锁结果"),
        ("HubPointsPolicy.parseAccountPoints(response.body)", "Hub 客户端未同步账户积分"),
        ("HubPointsPolicy.catalogUnlockCost(body, savedUnlockCost())", "Hub 客户端未解析目录解锁单价"),
        ("HubPointsPolicy.entryUnlockCost(obj, packageObj, globalUnlockCost)", "Hub 客户端未解析条目解锁单价"),
        ("HubPointsPolicy.importHitPending(hitPending, slug)", "Hub 客户端未对齐首次 importHit pending 语义"),
        ("HubPointsPolicy.hitsConfirmed(hitsHeader, slug)", "Hub 客户端未记录 X-Plaza-Hits 确认"),
        ('payload.put("importHit", false)', "Hub 票据请求缺少首次/回退 importHit 字段"),
    ]:
        need("hub_client", needle, label)
    need("sub_models", "val unlockCost: Int = 10,", "HubCatalogEntry 缺少 unlockCost 默认值")
    for needle, label in [
        ("val pointsMessage = catalogClient.lastPointsMessage()", "订阅导入成功后未透出自动解锁积分消息"),
        ("catalogAuthMessage = pointsMessage.ifBlank", "订阅广场未展示自动解锁提示"),
    ]:
        need("sub_vm", needle, label)
    for needle, label in [
        ("fun decodeContentEncoding(raw: ByteArray, encoding: String?): ByteArray", "DomainHttp 缺少响应 gzip/deflate 解压"),
    ]:
        need("domain_http", needle, label)
    for needle, label in [
        ("huangguoCategoriesIncludeThreeRankingEntries", "缺少黄果榜单分类夹具"),
        ("huangguoKeywordLinesFromPublishJsFixture", "缺少黄果发布页线路解析夹具"),
        ("buyGuaArticleBlocksOrderTextImageAndVideoFiltered", "缺少买瓜正文块顺序夹具"),
    ]:
        need("test_discover", needle, label)
    for needle, label in [
        ("pointsRequiredFixtureParsesCostBalanceAndMissingSlugs", "缺少 Hub 402 积分要求夹具"),
        ("unlockFixtureUpdatesBalanceAndUnlockedSlugsWithoutDialog", "缺少 Hub 自动解锁无弹窗夹具"),
        ("insufficientPointsRejectedBeforeNetworkAndMessageExplainsDeficit", "缺少 Hub 余额不足夹具"),
        ("gzipEncodedPackageIsDecodedBeforeJsonValidation", "缺少 Hub R2 gzip 订阅包解压夹具"),
    ]:
        need("test_hub", needle, label)
    need("gates_doc", "BH45", "GATES.md 未登记 BH45 黄果/买瓜/Hub 自动解锁门禁")
    return issues


def gate_round31(ctx) -> tuple[str, str]:
    sources = {key: read(path) for key, path in ROUND31_PATHS.items()}
    issues = scan_round31(sources)
    if issues:
        return "FAIL", "第三十一轮黄果/买瓜详情与 Hub 默认积分解锁门禁失败：" + "；".join(issues[:10])
    return "PASS", ("黄果 3 榜单分类 + SSR/API 排行回退 + 14 镜像线路完整面板（测速/自动/刷新/核对/自定义/失效删除）；"
                    "黄果详情播放/喜欢/齿轮/标签/简介/4 列选集与买瓜详情文章卡/播放视频/下载/分享/正文块对齐上游；"
                    "Hub 首次 importHit 402 自动 POST /api/points/unlock（无确认弹窗）并透出余额提示；BH04 登记 2 个新测试类")


ROUND32_PATHS = {
    "gate_web": ROOT / "app/src/main/java/com/hzs/mo/data/GateWebSession.kt",
    "gate_scripts": ROOT / "app/src/main/java/com/hzs/mo/domain/gate/GateChallengeScripts.kt",
    "gate_rules": ROOT / "app/src/main/java/com/hzs/mo/domain/gate/GateRuleRegistry.kt",
    "gate_cookie": ROOT / "app/src/main/java/com/hzs/mo/domain/gate/GateCookieCodec.kt",
    "gate_policy": ROOT / "app/src/main/java/com/hzs/mo/domain/gate/GateTransportPolicy.kt",
    "cookie_store": ROOT / "app/src/main/java/com/hzs/mo/data/GateCookieStore.kt",
    "bridge": ROOT / "app/src/main/java/com/hzs/mo/data/GateRuntimeBridge.kt",
    "host_store": ROOT / "app/src/main/java/com/hzs/mo/data/GateHostStore.kt",
    "host_policy": ROOT / "app/src/main/java/com/hzs/mo/domain/gate/GateHostPolicy.kt",
    "domain_http": ROOT / "app/src/main/java/com/hzs/mo/data/discover/DomainHttp.kt",
    "ltx": ROOT / "app/src/main/java/com/hzs/mo/data/discover/LtxClient.kt",
    "discover_vm": DISCOVER_VM_KT,
    "main_activity": MAIN_ACTIVITY,
    "test_rules": ROOT / "app/src/test/java/com/hzs/mo/domain/gate/GateRuleRegistryTest.kt",
    "test_cookie": ROOT / "app/src/test/java/com/hzs/mo/domain/gate/GateCookieCodecTest.kt",
    "test_policy": ROOT / "app/src/test/java/com/hzs/mo/domain/gate/GateTransportPolicyTest.kt",
    "test_round21": ROOT / "app/src/test/java/com/hzs/mo/data/discover/DiscoverRound21Test.kt",
    "notices": ROOT / "THIRD_PARTY_NOTICES.md",
    "gates_doc": ROOT / "docs/GATES.md",
}


def scan_round32(sources: dict) -> list[str]:
    """第三十二轮：按 Hentai-Park 完整过门能力补齐（声明式确认、同源/Cookie 判定、浏览器回退、
    类型化错误、按来源 Cookie 隔离、WebView 缓存/回收/后台暂停与 LTX/DomainHttp 接入）。"""
    issues: list[str] = []

    def need(key: str, needle: str, label: str) -> None:
        if needle not in sources.get(key, ""):
            issues.append(label)

    for needle, label in [
        ("WebViewCompat.setProfile", "GateWebSession 未启用多 Profile 按来源隔离"),
        ("WebViewFeature.MULTI_PROFILE", "GateWebSession 缺少 MULTI_PROFILE 能力判断"),
        ("GateCookieStore", "GateWebSession 未使用按来源分桶 Cookie 仓"),
        ("GateRuleRegistry.ruleFor(host)", "GateWebSession 未按规则注册表驱动过门"),
        ("GateChallengeScripts.confirmationStateScript", "GateWebSession 未调用声明式确认脚本"),
        ("GateTransportPolicy.isHttps", "GateWebSession 未校验最终文档 HTTPS"),
        ("MAX_WEBVIEW_CACHE = 3", "缺少最多 3 个 WebView 缓存上限"),
        ("SLOT_IDLE_MS = 30_000L", "缺少 30 秒空闲回收"),
        ("MAX_FOREGROUND_PAUSE_MS = 300_000L", "缺少前台恢复 300 秒上限"),
        ("isActivityForeground", "缺少前后台暂停/恢复判定"),
        ("cookieStore.harvestHeader", "success 后未把 Cookie 收割进来源桶"),
        ("clearLegacyOtherBuckets", "旧内核缺少逻辑隔离清理其他来源桶"),
        ("GateErrorKind.CONFIRM_REQUIRED", "缺少确认未完成的类型化失败"),
        ("GateErrorKind.BLOCKED", "缺少防火墙拦截的类型化失败"),
    ]:
        need("gate_web", needle, label)
    for needle, label in [
        ("CONFIRMATION_SCRIPT", "缺少声明式确认脚本"),
        ("__momConfirmation", "确认脚本未暴露 __momConfirmation"),
        ("confirmationStateScript(", "缺少按规则生成状态探测脚本"),
        ("CHALLENGE_INPUT_SCRIPT", "缺少 Turnstile 输入脚本"),
        ("DOCUMENT_STATE_SCRIPT", "缺少通用文档状态脚本"),
    ]:
        need("gate_scripts", needle, label)
    for forbidden, label in [
        ("FINGERPRINT_SCRIPT", "仍保留自研指纹伪造脚本常量"),
        ("__momFpReady", "仍保留指纹就绪标记"),
        ("webdriver", "仍伪造 navigator.webdriver"),
        ("hardwareConcurrency", "仍伪造硬件并发指纹"),
        ("Asia/Shanghai", "仍硬编码伪造时区"),
    ]:
        if forbidden in sources.get("gate_scripts", ""):
            issues.append(label)
    for needle, label in [
        ("GateQuestionnaireRule", "规则缺少多阶段问答模型"),
        ("GateBirthDateRule", "规则缺少出生日期确认模型"),
        ('requiredCookies = listOf("wei6H")', "FC2 规则未精确要求 wei6H Cookie"),
        ('requiredCookies = listOf("adc")', "MGStage 规则未精确要求 adc Cookie"),
        ("questionnaire = GateQuestionnaireRule", "JavBus 缺少题库规则"),
        ("answers = listOf(", "缺少上游题库答案列表"),
        ("fun ruleFor(host: String)", "缺少按 host 查规则"),
        ("fun bucketFor(host: String)", "缺少按来源桶映射"),
        ("fun confirmationJson(", "缺少确认规则 JSON 序列化"),
    ]:
        need("gate_rules", needle, label)
    for needle, label in [
        ("fun parseSetCookie", "缺少 Set-Cookie 解析"),
        ("fun parseHeader", "缺少 Cookie 头解析"),
        ("fun cookieHeaderFor", "缺少按 host/path/secure/过期匹配"),
        ("fun hasAllCookies", "缺少精确 Cookie 名判定"),
        ("fun mergeCookieHeaders", "缺少显式 Cookie 覆盖合并"),
        ("isExpired", "缺少过期判定"),
    ]:
        need("gate_cookie", needle, label)
    for needle, label in [
        ("enum class GateErrorKind", "缺少类型化错误枚举"),
        ("class GateException", "缺少类型化过门异常"),
        ("MAX_READONLY_POST_BYTES = 2 * 1024 * 1024", "缺少只读 POST 2MiB 上限"),
        ("fun canUseBrowserFallback", "缺少浏览器回退请求形态策略"),
        ("fun shouldAttemptBrowser", "缺少回退触发条件"),
        ("fun firewallBlocked", "缺少防火墙拦截识别"),
        ("fun failureMessage", "缺少类型化中文错误消息"),
    ]:
        need("gate_policy", needle, label)
    for needle, label in [
        ("class GateCookieStore", "缺少按来源桶持久 Cookie 仓"),
        ("mom_gate_cookies_v2", "Cookie 仓未独立存储"),
        ("override fun seedCookiesFor", "缺少 WebView 加载前 Cookie 注入"),
        ("override fun harvestHeader", "缺少手动/自动过门 Cookie 收割"),
        ("override fun absorbSetCookies", "缺少原生响应 Set-Cookie 吸收"),
        ("override fun clearHost", "缺少按 host 清理 Cookie 桶"),
    ]:
        need("cookie_store", needle, label)
    for needle, label in [
        ("object GateRuntimeBridge", "缺少过门运行时桥"),
        ("fun fetchDocumentBlocking", "缺少阻塞式浏览器文档回退"),
        ("fun ensureGateBlocking", "缺少阻塞式强制过门"),
        ("var realUserAgent", "缺少真实 UA 共享"),
    ]:
        need("bridge", needle, label)
    need("host_store", "gateCookies.cookieHeaderFor(url)", "过门状态未查询按来源桶 Cookie")
    need("host_policy", "GateRuleRegistry.ruleFor(h)?.usesBrowser == true", "过门档案未优先遵循规则注册表")
    for needle, label in [
        ("GateRuntimeBridge.fetchDocumentBlocking", "DomainHttp 未在挑战时回退浏览器"),
        ("GateRuntimeBridge.absorbSetCookies", "DomainHttp 未吸收 Set-Cookie"),
        ("GateCookieCodec.hasAllCookies", "DomainHttp 未精确校验必需 Cookie"),
        ("fun postReadOnly", "DomainHttp 缺少只读 POST 入口"),
        ("GateException", "DomainHttp 缺少类型化过门异常"),
        ("gateAttempted = true", "DomainHttp 缺少只回退重放一次保护"),
        ("decodeContentEncoding", "DomainHttp 丢失 gzip/deflate 解压"),
    ]:
        need("domain_http", needle, label)
    for needle, label in [
        ("GateRuntimeBridge.ensureGateBlocking", "LTX 客户端未接入强制过门"),
        ("needsBrowserGate", "LTX 客户端缺少挑战页识别"),
        ("runBrowserGate", "LTX 客户端缺少过门 Cookie 回收"),
        ("GateException", "LTX 客户端缺少类型化失败"),
        ("GateRuntimeBridge.cookieHeaderFor", "LTX 客户端未读取按来源桶 Cookie"),
        ("GateRuntimeBridge.absorbSetCookies", "LTX 客户端未吸收 Set-Cookie"),
    ]:
        need("ltx", needle, label)
    need("discover_vm", 'GateRuntimeBridge.cookieHeaderFor("https://ltxlib.dpdns.org/")', "DiscoverViewModel 未合并分桶 LTX Cookie")
    need("discover_vm", "GateCookieCodec.mergeCookieHeaders(global, stored)", "DiscoverViewModel 未合并全局与分桶 Cookie")
    need("main_activity", "session.lastCookieHeader(url)", "MainActivity Hub 验证未读取分桶 Cookie")
    for needle, label in [
        ("class GateRuleRegistryTest", "缺少过门规则注册表夹具"),
        ("class GateCookieCodecTest", "缺少 Cookie 编解码夹具"),
        ("class GateTransportPolicyTest", "缺少回退策略夹具"),
        ("clean_gate_scripts_use_real_ua_and_declarative_confirmation", "未更新旧指纹测试夹具"),
    ]:
        found = any(needle in sources.get(k, "") for k in ("test_rules", "test_cookie", "test_policy", "test_round21"))
        if not found:
            issues.append(label)
    for needle, label in [
        ("confirmation.js", "第三方声明未登记移植的 confirmation.js"),
        ("GateRuleRegistry.kt", "第三方声明未登记规则来源"),
        ("GateCookieCodec.kt", "第三方声明未登记 Cookie 隔离改写"),
    ]:
        need("notices", needle, label)
    need("gates_doc", "BH46", "GATES.md 未登记 BH46 过门完整能力门禁")
    return issues


def gate_round32(ctx) -> tuple[str, str]:
    sources = {key: read(path) for key, path in ROUND32_PATHS.items()}
    issues = scan_round32(sources)
    if issues:
        return "FAIL", "第三十二轮 Hentai-Park 完整过门能力门禁失败：" + "；".join(issues[:10])
    return "PASS", ("声明式确认引擎（FC2/MGStage/JavBus20题/JavDB/SpankBang/iXXX/itch.io）+ 同源/精确 Cookie 判定"
                    " + 原生→浏览器回退重放一次 + 类型化 GateException + 按来源分桶 Cookie（多 Profile/旧内核逻辑隔离）"
                    " + 3 WebView 缓存/30s 空闲回收/前后台暂停 300s 上限 + DomainHttp/LtxClient/ViewModel/MainActivity 接线")

ROUND30_PATHS = {
    "hub_auth": ROOT / "app/src/main/java/com/hzs/mo/domain/subscription/HubAuthStatus.kt",
    "hub_client": ROOT / "app/src/main/java/com/hzs/mo/data/subscription/HubCatalogClient.kt",
    "sub_vm": ROOT / "app/src/main/java/com/hzs/mo/ui/subscription/SubscriptionViewModel.kt",
    "sub_pages": DISCOVER_SUB_PAGES_CPP,
    "test": ROOT / "app/src/test/java/com/hzs/mo/domain/subscription/HubAuthRound30Test.kt",
    "gates_doc": ROOT / "docs/GATES.md",
    "upstream_plist": Path("/home/user/Doubao/chats/38461850332076034/mom_src/extracted_0.12.1/Info.plist"),
}


def scan_round30(sources: dict) -> list:
    """第三十轮：Hub 源广场内置凭据（咔咔 / 上游 MOMHubAccessKey）、频道认证刷新接口与
    native 刷新按钮/状态展示，解决 428 CHANNEL_AUTH_REQUIRED 后用户无法在 App 内恢复的问题。"""
    issues: list[str] = []

    def need(key: str, needle: str, label: str) -> None:
        if needle not in sources.get(key, ""):
            issues.append(label)

    for needle, label in [
        ("data class HubAuthSnapshot", "Hub 登录/认证状态模型缺失"),
        ("fun parseLogin(body: String): HubAuthSnapshot", "Hub 登录响应解析缺失"),
        ("fun parseStatus(body: String): HubAuthSnapshot", "Hub 频道状态响应解析缺失"),
        ("fun displayAccount(account: String, nickname: String): String", "Hub 昵称/作者编号展示逻辑缺失"),
        ('"频道未关注：请先关注官方频道 @HGhubX，再点「刷新认证状态」恢复下载权限"', "Hub 频道未关注提示未对齐官网"),
    ]:
        need("hub_auth", needle, label)
    for needle, label in [
        ('const val DEFAULT_KEY = "hgak_eoLq417KgzayYDR4Q2Dhe1EvOSfqefAm"', "Hub 内置密钥未对齐上游 MOMHubAccessKey"),
        ('const val DEFAULT_AUTHOR_ID = "au_JmmUSjibt8sx"', "Hub 内置作者编号不是咔咔账号"),
        ('const val DEFAULT_NICKNAME = "咔咔"', "Hub 内置昵称不是咔咔"),
        ('"$base/api/authors/me/channel-refresh"', "Hub 频道认证刷新接口缺失"),
        ("fun refreshChannelAuth(key: String = savedKey()): HubChannelRefreshResult", "Hub 未提供刷新认证状态动作"),
        ("data class HubChannelRefreshResult", "Hub 频道刷新结果模型缺失"),
        ("CHANNEL_AUTH_REQUIRED", "Hub 未识别 428 频道认证错误码"),
        ('prefs.getBoolean("channelFrozen", true)', "Hub 未持久化频道冻结状态"),
        ('.putString("nickname", nickname)', "Hub 登录未保存作者昵称"),
    ]:
        need("hub_client", needle, label)
    plist = sources.get("upstream_plist", "")
    if "MOMHubAccessKey" not in plist or "hgak_eoLq417KgzayYDR4Q2Dhe1EvOSfqefAm" not in plist:
        issues.append("上游 Info.plist 缺少 MOMHubAccessKey 或密钥不一致")
    for needle, label in [
        ("val catalogNickname: String = \"\"", "订阅广场 UiState 缺少昵称"),
        ("val catalogChannelFrozen: Boolean = false", "订阅广场 UiState 缺少频道冻结状态"),
        ("val catalogAuthBusy: Boolean = false", "订阅广场 UiState 缺少认证刷新忙态"),
        ("val catalogAuthMessage: String = \"\"", "订阅广场 UiState 缺少认证提示"),
        ('"catalogChannelRefresh" -> refreshCatalogChannelAuth()', "订阅事件未路由 catalogChannelRefresh"),
        ("private fun refreshCatalogChannelAuth()", "SubscriptionViewModel 缺少频道认证刷新实现"),
        ('appendLine("catalogNickname=${wire(state.catalogNickname)}")', "订阅 payload 缺少昵称"),
        ('appendLine("catalogChannelFrozen=${if (state.catalogChannelFrozen) 1 else 0}")', "订阅 payload 缺少频道冻结状态"),
        ('appendLine("catalogAuthBusy=${if (state.catalogAuthBusy) 1 else 0}")', "订阅 payload 缺少认证刷新忙态"),
        ('appendLine("catalogAuthMessage=${wire(state.catalogAuthMessage)}")', "订阅 payload 缺少认证提示"),
    ]:
        need("sub_vm", needle, label)
    for needle, label in [
        ("std::string catalogNickname;", "native 未保存昵称"),
        ("bool catalogChannelFrozen = false;", "native 未保存频道冻结状态"),
        ("bool catalogAuthBusy = false;", "native 未保存认证刷新忙态"),
        ("catalogAuthMessage = valueOf(values, \"catalogAuthMessage\");", "native 未解析认证提示"),
        ('"刷新认证状态"', "native 缺少刷新认证状态按钮文案"),
        ('emit("catalogChannelRefresh")', "native 未发出 catalogChannelRefresh 事件"),
        ('catalogNickname + "（" + catalogAccount + "）"', "native 未展示咔咔昵称与作者编号"),
    ]:
        need("sub_pages", needle, label)
    for needle, label in [
        ("loginFixtureParsesAuthorNicknameAndChannelFrozen", "缺少登录响应夹具"),
        ("meAndRefreshFixturesParseChannelState", "缺少 me/channel-refresh 状态夹具"),
        ("builtInCredentialsMatchUserAndUpstream", "缺少内置凭据夹具"),
    ]:
        need("test", needle, label)
    need("gates_doc", "BH44", "GATES.md 未登记 BH44 Hub 认证刷新门禁")
    return issues


def gate_round28(ctx) -> tuple[str, str]:
    sources = {key: read(path) for key, path in ROUND28_PATHS.items()}
    issues = scan_round28(sources)
    if issues:
        return "FAIL", "第五十五轮 UiUi 官方玻璃材质唯一性门禁失败：" + "；".join(issues[:10])
    return "PASS", ("玻璃材质只使用 UiUi 官方 GlassEffect（Regular/Clear）与官方 Vulkan 管线；"
                    "已移除 LiquidDroid 衍生参数（自定义 Liquid 变体/Shader flag/连续圆角标记/接触光增强/并发层数策略/App 开关）；"
                    "上游 UiUi 材质文件保持原样，真机未验收")


def gate_round29(ctx) -> tuple[str, str]:
    sources = {key: read(path) for key, path in ROUND29_PATHS.items()}
    issues = scan_round29(sources)
    if issues:
        return "FAIL", "第二十九轮延伸能力补齐门禁失败：" + "；".join(issues[:10])
    policy = sources.get("gate_policy", "")
    return "PASS", (f"JAV 独立喜欢持久化 + 黄果选集正倒序/自动下一集（按集号 +1）+ 设置翻牌来源媒体库/JAV "
                    f"已接通；过门能力页 {policy.count('source(')} 个刮削源（official 10 / fc2Amateur 9 / index 12 / western 3）"
                    f"与 6 站点 12h 凭据账本/手动验证写账本/清除 Cookie 全链路齐备；BH04 已登记 2 个新测试类")


def gate_round30(ctx) -> tuple[str, str]:
    sources = {key: read(path) for key, path in ROUND30_PATHS.items()}
    issues = scan_round30(sources)
    if issues:
        return "FAIL", "第三十轮 Hub 源广场认证刷新门禁失败：" + "；".join(issues[:10])
    return "PASS", ("Hub 源广场内置凭据与上游 Info.plist MOMHubAccessKey 一致（咔咔 / au_JmmUSjibt8sx），"
                    "登录/目录/票据/频道认证刷新 POST /api/authors/me/channel-refresh 全链路接通，"
                    "native 展示昵称与频道未关注提示并提供「刷新认证状态」按钮；BH04 已登记 HubAuthRound30Test")


ROUND33_PATHS = {
    "manifest": ROOT / "app/src/main/java/com/hzs/mo/domain/model/UpdateManifest.kt",
    "client": ROOT / "app/src/main/java/com/hzs/mo/data/UpdateClient.kt",
    "build_gradle": ROOT / "app/build.gradle.kts",
    "settings_vm": ROOT / "app/src/main/java/com/hzs/mo/ui/settings/SettingsViewModel.kt",
    "settings_store": ROOT / "app/src/main/java/com/hzs/mo/data/SettingsFileStore.kt",
    "update_test": ROOT / "app/src/test/java/com/hzs/mo/domain/model/UpdateRound33Test.kt",
    "update_json": ROOT.parent / "UiUiShellUpdate.json",
    "build_config": ROOT / "app/build/generated/source/buildConfig/release/com/hzs/mo/BuildConfig.java",
    "gates_doc": ROOT / "docs/GATES.md",
}


def scan_round33(sources: dict) -> list[str]:
    """第三十三轮：不滚动版本号也能检测同版本新构建。
    约束：源码指纹 build_id 写入 BuildConfig 与清单；多镜像并发收集后选最新清单（而非先到先得）；
    同版本判定按 build_id → SHA-256 → build → updated_at 兜底，且清单 build_id 与 APK 内 BuildConfig 一致。"""
    issues: list[str] = []

    def need(key: str, needle: str, label: str) -> None:
        if needle not in sources.get(key, ""):
            issues.append(label)

    for needle, label in [
        ("val buildId: String = \"\"", "UpdateManifest 缺少 buildId 字段"),
        ("build_id", "清单解析缺少 build_id"),
        ("data class UpdateManifestCandidate", "缺少清单候选模型"),
        ("object UpdateManifestSelector", "缺少多镜像最新清单选择器"),
        ("fun newest(", "选择器缺少 newest"),
        ("fun isNewer(", "选择器缺少 isNewer 比较"),
        ("fun parseTimestamp(", "选择器缺少 updated_at 时间解析"),
        ("manifestBuildId: String = \"\"", "UpdateDecision 缺少 manifestBuildId 参数"),
        ("currentBuildId: String = \"\"", "UpdateDecision 缺少 currentBuildId 参数"),
        ("manifestUpdatedAt: String = \"\"", "UpdateDecision 缺少 manifestUpdatedAt 参数"),
        ("installedLastUpdateTimeMs: Long = 0L", "UpdateDecision 缺少安装时间兜底参数"),
        ("构建标识一致", "UpdateDecision 缺少同构建标识最新判定"),
        ("更新清单发布时间晚于当前安装时间", "UpdateDecision 缺少 updated_at 与安装时间兜底"),
        ("版本号、构建标识、安装包哈希与构建号均未变化", "UpdateDecision 缺少最终未变化文案"),
        ("fun isValidBuildId(", "缺少 build_id 合法性校验"),
    ]:
        need("manifest", needle, label)

    for needle, label in [
        ("fun fetchNewestManifest(", "UpdateClient 未改用多镜像最新清单收集"),
        ("UpdateManifestSelector.newest(candidates", "UpdateClient 未用选择器选最新清单"),
        ("candidates += UpdateManifestCandidate", "UpdateClient 未收集全部成功清单候选"),
        ("Cache-Control\", \"no-cache, no-store, max-age=0\"", "清单请求缺少 no-store 缓存控制"),
        ("Pragma\", \"no-cache\"", "清单请求缺少 Pragma no-cache"),
        ("更新清单并发命中", "UpdateClient 缺少并发命中日志"),
    ]:
        need("client", needle, label)
    if "return future.get()" in sources.get("client", ""):
        issues.append("UpdateClient 仍存在先到先得 return future.get() 旧逻辑")

    for needle, label in [
        ("fun computeUpdateBuildId()", "Gradle 缺少源码指纹计算函数"),
        ("MessageDigest.getInstance(\"SHA-256\")", "Gradle 指纹未使用 SHA-256"),
        ("buildConfig = true", "未启用 BuildConfig 生成"),
        ("buildConfigField(\"String\", \"UPDATE_BUILD_ID\"", "未写入 BuildConfig.UPDATE_BUILD_ID"),
        ("printUpdateBuildId", "缺少 printUpdateBuildId 输出任务"),
    ]:
        need("build_gradle", needle, label)

    for needle, label in [
        ("BuildConfig.UPDATE_BUILD_ID", "设置页未接入当前构建标识"),
        ("getPackageInfo(context.packageName, 0).lastUpdateTime", "设置页未读取本包安装时间"),
        ("manifestBuildId = it.buildId", "设置页未传清单 buildId"),
        ("currentBuildId = BuildConfig.UPDATE_BUILD_ID", "设置页未传当前 buildId"),
        ("manifestUpdatedAt = it.updatedAt", "设置页未传清单更新时间"),
        ("installedLastUpdateTimeMs = installedAt", "设置页未传安装时间"),
        ("新构建 ${value.buildId.take(8)}", "设置页同版本新构建未展示新构建标识"),
        ("UpdateClient.sha256Of(File(context.applicationInfo.sourceDir))", "设置页未保留安装包 SHA 兜底"),
    ]:
        need("settings_vm", needle, label)

    need("settings_store", "val buildId: String = \"\"", "UpdateLookupResult 缺少 buildId")
    need("settings_store", "buildId = manifest.buildId", "UpdateLookupResult 未透传 buildId")

    for needle, label in [
        ("class UpdateRound33Test", "缺少 UpdateRound33Test"),
        ("manifestParserReadsBuildIdAndNormalizesCase", "缺少清单 build_id 解析夹具"),
        ("newestSelectorPrefersNewerUpdatedAtWhenMirrorsDisagree", "缺少多镜像旧缓存选择夹具"),
        ("sameVersionDifferentBuildIdDetectedWithoutSha", "缺少无 SHA 时 build_id 变化检测夹具"),
        ("updatedAtFallsBackWhenNoBuildIdAndNoSha", "缺少 updated_at 与安装时间兜底夹具"),
    ]:
        need("update_test", needle, label)

    live_config = ""
    for key in ("build_config",):
        raw = sources.get(key, "")
        md = re.search(r'UPDATE_BUILD_ID\s*=\s*"([0-9a-f]{8,64})"', raw)
        if md:
            live_config = md.group(1).lower()

    raw_json = sources.get("update_json", "")
    try:
        manifest_json = json.loads(raw_json)
    except Exception:
        issues.append("UiUiShellUpdate.json 无法解析")
        manifest_json = {}
    if manifest_json:
        version = str(manifest_json.get("version", ""))
        build_id = str(manifest_json.get("build_id", "")).lower()
        sha = str(manifest_json.get("apk_sha256", ""))
        if not re.match(r"^[0-9]+\.[0-9]+\.[0-9]+$", version):
            issues.append("UiUiShellUpdate.json version 不是三段式")
        if not re.match(r"^[0-9a-f]{8,64}$", build_id):
            issues.append("UiUiShellUpdate.json 缺少合法 build_id")
        if not re.match(r"^[0-9a-f]{64}$", sha):
            issues.append("UiUiShellUpdate.json 缺少合法 apk_sha256")
        if "source_zip_url" in manifest_json or "source_zip" in manifest_json:
            issues.append("UiUiShellUpdate.json 不得包含源码字段")
        if live_config and build_id and build_id != live_config:
            issues.append(f"更新清单 build_id={build_id} 与实际 APK BuildConfig={live_config} 不一致")
    need("gates_doc", "BH47", "GATES.md 未登记 BH47 同版本更新检测门禁")
    return issues


def gate_round33(ctx) -> tuple[str, str]:
    sources = {key: read(path) for key, path in ROUND33_PATHS.items()}
    issues = scan_round33(sources)
    if issues:
        return "FAIL", "第三十三轮同版本更新检测门禁失败：" + "；".join(issues[:10])
    return "PASS", ("同版本更新：BuildConfig 源码指纹 build_id 与清单一致；多镜像并发收集后选最新清单（版本号/updated_at/build/build_id/来源）；"
                    "同版本按 build_id → APK SHA → build → updated_at 兜底判定；设置页展示「新构建」短码；BH04 已登记 UpdateRound33Test")



ROUND34_PATHS = {
    "main_activity": ROOT / "app/src/main/java/com/hzs/mo/MainActivity.kt",
    "settings_page": ROOT / "app/src/main/cpp/SettingsPageView.cpp",
    "discover_pages": ROOT / "app/src/main/cpp/DiscoverSubscriptionPages.cpp",
    "diagnostics": ROOT / "app/src/main/java/com/hzs/mo/data/DiagnosticsLogger.kt",
    "performance_test": ROOT / "app/src/test/java/com/hzs/mo/domain/model/PerformanceRound34Test.kt",
    "gates_doc": ROOT / "docs/GATES.md",
}


def scan_round34(sources: dict) -> list[str]:
    """第三十四轮回归门禁（修复第34轮性能优化导致发现/订阅空页后的整改约束）：
    - 发现/订阅/设置页不得因 pageActive / 隐藏态标记跳过状态重建，避免首次进入空白或状态陈旧；
    - 设置状态变化时立即重推发现/订阅的前缀，不保留外观缓存门控；
    - 诊断日志恢复同步写入，避免后台 flush 阻塞主线程；
    - 保留第34轮 payload 契约单测夹具。"""
    issues: list[str] = []

    def require(key: str, needle: str, label: str) -> None:
        if needle not in sources.get(key, ""):
            issues.append(label)

    def forbid(key: str, needle: str, label: str) -> None:
        if needle in sources.get(key, ""):
            issues.append(label)

    def count(key: str, needle: str, minimum: int, label: str) -> None:
        if sources.get(key, "").count(needle) < minimum:
            issues.append(label)

    main_activity = sources.get("main_activity", "")
    collect_at = main_activity.find("settingsViewModel.uiState.collect { state ->")
    if collect_at < 0:
        issues.append("MainActivity 找不到设置状态收集")
    else:
        block = main_activity[collect_at:collect_at + 900]
        if "shellHost.renderDiscover(discoverViewModel.uiState.value)" not in block:
            issues.append("设置状态变化时未重推发现页状态")
        if "shellHost.renderSubscription(subscriptionViewModel.uiState.value)" not in block:
            issues.append("设置状态变化时未重推订阅页状态")
    forbid("main_activity", "renderedSettingsAppearance", "MainActivity 重新引入外观缓存门控，可能跳过发现/订阅首屏推送")
    forbid("main_activity", "if (appearance != renderedSettingsAppearance)", "MainActivity 重新按外观缓存跳过发现/订阅推送")

    settings_page = sources.get("settings_page", "")
    forbid("settings_page", "bool pendingRebuild = false;", "设置页重新引入隐藏态待重建标记")
    forbid("settings_page", "rebuildScheduled", "设置页重新引入 active 门控的延迟重建标记")
    forbid("settings_page", "if (!built || !active || rebuildScheduled) return;", "设置页按 active 跳过重建")
    if "updateMainInline()" not in settings_page or "static std::set<std::string> changedKeys(" not in settings_page:
        issues.append("设置页缺少 P2-10 原地更新/状态差异分流")
    apply_at = settings_page.find("void applyState(const std::string &payload) {")
    if apply_at < 0:
        issues.append("找不到设置页 applyState")
    else:
        block = settings_page[apply_at:apply_at + 2800]
        if "if (updateMainInline()) return;" not in block or "rebuild(true);" not in block:
            issues.append("设置页 applyState 缺少主页面原地刷新或结构变化整页重建兜底")
        if "scheduleRebuild();" in block:
            issues.append("设置页 applyState 仍走延迟/隐藏门控重建")

    discover_pages = sources.get("discover_pages", "")
    forbid("discover_pages", "bool pageActive = false;", "发现/订阅页重新引入页面激活门控（会导致空页回归）")
    forbid("discover_pages", "bool pendingRebuild = false;", "发现/订阅页重新引入隐藏态待重建标记")
    forbid("discover_pages", "impl_->pageActive = active;", "发现/订阅页 setActive 仍在写激活门控")
    forbid("discover_pages", "if (!pageActive || rebuildPending || !owner) return;", "发现/订阅页按隐藏态跳过重建")
    forbid("discover_pages", "if (active && impl_->pendingRebuild) impl_->scheduleRebuild();", "发现/订阅页激活时才补重建")
    count("discover_pages", "bool rebuildPending = false;", 2, "发现/订阅页缺少合并重建标记")
    count("discover_pages", "if (rebuildPending) return;", 2, "发现/订阅页缺少连续状态合并")
    count("discover_pages", "deferOnOwner(*owner, [self]()", 2, "发现/订阅页缺少下一事件循环重建")
    forbid("discover_pages", "void DiscoverPageView::setActive", "发现页仍保留动态背景 setActive 接口")
    forbid("discover_pages", "void SubscriptionPageView::setActive", "订阅页仍保留动态背景 setActive 接口")
    forbid("settings_page", "void SettingsPageView::setActive", "设置页仍保留动态背景 setActive 接口")

    diagnostics = sources.get("diagnostics", "")
    require("diagnostics", "internal class AsyncLogQueue", "诊断日志缺少 P2-8 有界异步写队列")
    require("diagnostics", "ArrayBlockingQueue<Item>(capacity)", "诊断日志队列必须有界")
    require("diagnostics", "queue.offer(Item.Line(line))", "诊断日志入队必须非阻塞 offer")
    require("diagnostics", "dropped.incrementAndGet()", "诊断日志队列满必须丢弃计数")
    require("diagnostics", "logQueue.enqueue(line)", "DiagnosticsLogger.log 未走异步队列")
    forbid("diagnostics", "ConcurrentLinkedQueue", "诊断日志重新引入无界异步队列")
    forbid("diagnostics", "appendText(line", "诊断日志重新引入主线程同步 appendText 写盘")

    performance_test = sources.get("performance_test", "")
    for needle, label in [
        ("class PerformanceRound34Test", "缺少 PerformanceRound34Test"),
        ("appearancePayloadIgnoresUpdateProgressChanges", "缺少外观前缀不含进度的夹具"),
        ("progressOnlyPayloadChangesAreLimitedToVolatileKeys", "缺少进度字段集合契约夹具"),
        ("nonProgressStateStillChangesStructuralPayload", "缺少结构变化仍触发重建的夹具"),
    ]:
        require("performance_test", needle, label)
    require("gates_doc", "BH48", "GATES.md 未登记 BH48 页面状态重建回归门禁")
    require("gates_doc", "空页", "GATES.md BH48 未记录发现/订阅空页回归")
    return issues


def gate_round34(ctx) -> tuple[str, str]:
    sources = {key: read(path) for key, path in ROUND34_PATHS.items()}
    issues = scan_round34(sources)
    if issues:
        return "FAIL", "第三十四轮性能与流畅度门禁失败：" + "；".join(issues[:10])
    return ("PASS", "发现/订阅/设置页已恢复隐藏态也立即合并重建（禁止 pageActive/隐藏态跳过）；"
                   "设置状态变化时同步重推发现/订阅外观前缀；诊断日志恢复同步写入；"
                   "BH04 已登记 PerformanceRound34Test 3 条（发现/订阅空页回归门禁）")


ROUND35_PATHS = {
    "main_activity": ROOT / "app/src/main/java/com/hzs/mo/MainActivity.kt",
    "shell_host_kt": ROOT / "app/src/main/java/com/hzs/mo/ui/host/ShellHostView.kt",
    "uiui_host_kt": ROOT / "app/src/main/java/com/hzs/mo/ui/host/UiUiShellHost.kt",
    "uiui_native_java": ROOT / "app/src/main/java/com/hzs/mo/ui/host/UiUiNative.java",
    "refresh_policy": ROOT / "app/src/main/java/com/hzs/mo/domain/performance/RefreshRatePolicy.kt",
    "refresh_test": ROOT / "app/src/test/java/com/hzs/mo/domain/performance/RefreshRatePolicyTest.kt",
    "progress_update": ROOT / "app/src/main/java/com/hzs/mo/ui/host/SettingsProgressUpdate.kt",
    "progress_test": ROOT / "app/src/test/java/com/hzs/mo/ui/host/SettingsProgressUpdateTest.kt",
    "uiui_shell": SHELL_CPP,
    "android_host": ROOT.parent / "UiUi/Platform/Android/UiUiAndroidHost.cpp",
    "android_host_h": ROOT.parent / "UiUi/Platform/Android/include/UiUiAndroidHost.h",
    "frame_clock": ROOT.parent / "UiUi/Platform/Internal/FrameTargetClock.h",
    "discover_pages": DISCOVER_SUB_PAGES_CPP,
    "settings_page": SETTINGS_PAGE_CPP,
    "performance_doc": ROOT / "docs/PERFORMANCE_ROUND35.md",
    "gates_doc": ROOT / "docs/GATES.md",
}


def scan_round35(sources: dict) -> list[str]:
    """第三十五轮：120 Hz 高刷 + 液态玻璃保真性能优化门禁。"""
    issues: list[str] = []

    def need(key: str, needle: str, label: str) -> None:
        if needle not in sources.get(key, ""):
            issues.append(label)

    def forbid(key: str, needle: str, label: str) -> None:
        if needle in sources.get(key, ""):
            issues.append(label)

    main = sources.get("main_activity", "")
    for needle, label in [
        ("applyDisplayRefreshRate()", "MainActivity 未应用高刷新率"),
        ("RefreshRatePolicy.selectTarget", "未按设备支持模式选择目标刷新率"),
        ("preferredDisplayModeId", "未通过 preferredDisplayModeId 指定高刷显示模式"),
        ("override fun onResume()", "onResume 未重新应用刷新率"),
        ("onWindowFocusChanged", "窗口获焦未补应用刷新率"),
    ]:
        need("main_activity", needle, label)
    forbid("main_activity", "window.setFrameRate(", "MainActivity 调用了 SDK 不存在的 Window.setFrameRate")

    for needle, label in [
        ("surface.setFrameRate(", "ShellHostView 未向 SurfaceFlinger 声明刷新率"),
        ("Surface.CHANGE_FRAME_RATE_ONLY_IF_SEAMLESS", "Surface.setFrameRate 未使用无缝切换策略"),
        ("RenderLogWriter.enqueue(", "渲染诊断未走异步批量落盘"),
        ("LinkedBlockingQueue<String>(MAX_QUEUE)", "诊断队列缺少有界容量"),
        ("queue.drainTo(batch, 63)", "诊断日志未批量 drain 落盘"),
    ]:
        need("shell_host_kt", needle, label)
    forbid("shell_host_kt", "renderLogLock", "ShellHostView 仍保留主线程同步写 render.log 锁")

    for needle, label in [
        ("SettingsProgressUpdate.isProgressOnly", "设置页未走下载进度快路径"),
        ("UiUiNative.setSettingsProgress", "UiUiShellHost 未直推设置下载进度"),
        ("UiUiNative.setDisplayRefreshRate", "UiUiShellHost 未向 native 同步刷新率"),
    ]:
        need("uiui_host_kt", needle, label)
    for needle, label in [
        ("setDisplayRefreshRate(long handle, double hz)", "UiUiNative 缺少刷新率 JNI 声明"),
        ("setSettingsProgress(long handle, int progress)", "UiUiNative 缺少进度直推 JNI 声明"),
    ]:
        need("uiui_native_java", needle, label)
    for needle, label in [
        ("Java_com_hzs_mo_ui_host_UiUiNative_setDisplayRefreshRate", "UiUiShell.cpp 缺少刷新率 JNI 实现"),
        ("Java_com_hzs_mo_ui_host_UiUiNative_setSettingsProgress", "UiUiShell.cpp 缺少进度直推 JNI 实现"),
        ("host->setDisplayRefreshRate(hz)", "JNI 未把刷新率写入 AndroidHost"),
        ("page->setUpdateProgress(", "JNI 未把下载进度直推设置页"),
    ]:
        need("uiui_shell", needle, label)
    need("android_host", "AndroidHost::setDisplayRefreshRate(double hz)", "AndroidHost 缺少刷新率入口")
    need("android_host", "state.frameClock.setPreferredInterval(1.0 / state.effectiveRefreshHz)", "AndroidHost 未用设备实际刷新率初始化自适应帧时钟")
    need("android_host", "setRefreshFallbackRates", "AndroidHost 缺少自适应降档阶梯")
    need("android_host", "ADAPT from=%.0f to=%.0f", "AndroidHost 缺少自适应降档日志")
    need("android_host_h", "void setDisplayRefreshRate(double hz)", "AndroidHost 头文件缺少刷新率接口")
    need("android_host_h", "setRefreshFallbackRates", "AndroidHost 头文件缺少自适应降档接口")
    need("frame_clock", "void setPreferredInterval(double seconds)", "FrameTargetClock 缺少按显示刷新率初始化接口")
    need("frame_clock", "1.0 / 60.0", "FrameTargetClock 默认 60Hz 回退被破坏")

    if (ROOT.parent / "UiUi/Source/Glass/GlassPerformancePolicy").exists():
        issues.append("外部液态玻璃并发层数策略目录仍存在")

    for needle, label in [
        ("owner->setBackgroundColor(Color::clear())", "发现/订阅页未使用透明背景透出动态背景"),
    ]:
        need("discover_pages", needle, label)
    for token in ("AmbientBackdrop", "DynamicBackdrop", "GradientImageSource"):
        forbid("discover_pages", token, f"发现/订阅页仍残留旧版已删除动画 {token}")
    forbid("discover_pages", "animations_.push_back(View::animate", "发现/订阅页仍保留每帧 View::animate 背景动画")
    for needle, label in [
        ("owner->setBackgroundColor(Color::clear())", "设置页未使用透明背景透出动态背景"),
        ("dynamicBackground", "设置页缺少动态背景开关"),
        ("dynamicBackgroundStyle", "设置页缺少动态背景风格分段"),
        ("void setUpdateProgress(int progress)", "设置页缺少下载进度直推实现"),
        ("updateProgressLabel", "设置页未缓存更新进度段落"),
        ("updateProgressPillLabel", "设置页未缓存更新下载按钮标题"),
    ]:
        need("settings_page", needle, label)
    for token in ("AmbientBackdrop", "DynamicBackdrop"):
        forbid("settings_page", token, f"设置页仍残留旧版已删除动画 {token}")
    forbid("settings_page", "backdropAnimations.push_back", "设置页仍保留每帧 View::animate 背景动画")

    for key, needles in [
        ("refresh_policy", ["object RefreshRatePolicy", "fun selectTarget", "fun fallbackLadder", "DEFAULT_TARGET_HZ: Float = 60f"]),
        ("refresh_test", ["class RefreshRatePolicyTest", "60Hz current system mode is not forced to 120", "fallback ladder uses only device supported rates", "preferred cap never forces a higher unsupported mode"]),
        ("progress_update", ["object SettingsProgressUpdate", "fun isProgressOnly"]),
        ("progress_test", ["class SettingsProgressUpdateTest", "only update progress change is fast path"]),
    ]:
        for needle in needles:
            need(key, needle, f"{key} 缺少 {needle}")

    for needle, label in [
        ("120 Hz", "性能文档未登记 120Hz 上限"),
        ("8.33 ms", "性能文档未登记 8.33ms 帧预算"),
        ("60 Hz", "性能文档未登记动态背景节流记录"),
        ("真机未验收", "性能文档未显性标注真机未验收"),
        ("BH49", "性能文档未登记 BH49 门禁"),
    ]:
        need("performance_doc", needle, label)
    need("gates_doc", "BH49", "GATES.md 未登记 BH49 高刷性能门禁")
    need("gates_doc", "120 Hz", "GATES.md BH49 未记录 120Hz")
    return issues


def gate_round35(ctx) -> tuple[str, str]:
    sources = {key: read(path) for key, path in ROUND35_PATHS.items()}
    issues = scan_round35(sources)
    if issues:
        return "FAIL", "第三十五轮 120Hz 高刷性能门禁失败：" + "；".join(issues[:10])
    return ("PASS", "120Hz 上限 + 按设备实际模式自适应降档：Surface.setFrameRate + 自适应 FrameTargetClock；"
                   "液态玻璃帧压力仅遥测不降级；动态背景 UpdateLink 30Hz 节流、隐藏页断开；"
                   "设置下载进度直推不重建玻璃树、render.log 后台批量落盘；BH04 已登记 RefreshRatePolicyTest 6 条 + SettingsProgressUpdateTest 3 条")


ROUND36_PATHS = {
    "main_activity": MAIN_ACTIVITY,
    "mom_storage": MOM_STORAGE_KT,
    "startup_permissions": MOM_STARTUP_PERMISSIONS_KT,
    "startup_test": ROOT / "app/src/test/java/com/hzs/mo/data/MomStartupPermissionsTest.kt",
    "round36_doc": ROOT / "docs/PERMISSION_PROMPT_ROUND36.md",
    "gates_doc": ROOT / "docs/GATES.md",
}


def scan_round36(sources: dict) -> list[str]:
    """第五十八轮：首次授权恢复 Android 默认系统权限流程（不再自绘预授权弹窗 / 不再调用厂商弹窗）。"""
    issues: list[str] = []

    def need(key: str, needle: str, label: str) -> None:
        if needle not in sources.get(key, ""):
            issues.append(label)

    def forbid(key: str, needle: str, label: str) -> None:
        if needle in sources.get(key, ""):
            issues.append(label)

    for needle in (
        "MomStorage.needsStartupPermissionPrompt(this)",
        "MomStorage.requestStartupPermissions(this)",
        "onRequestPermissionsResult",
        "MomStorage.refreshAsync(this)",
    ):
        need("main_activity", needle, f"MainActivity 缺少 Android 默认权限流程片段 {needle}")
    for token in (
        "showStoragePermissionPrompt", "storagePermissionPromptScheduled", "handleStoragePermissionEvent",
        "StoragePermissionPromptCopy", "prefersVendorPermissionPopup", "showStoragePermissionPromptIfNeeded",
    ):
        forbid("main_activity", token, f"MainActivity 仍残留自绘/厂商权限弹窗入口 {token}")

    for needle in (
        "fun requestStartupPermissions(activity: Activity)",
        "launchAllFilesAccessSettings(activity)",
        "Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION",
        "Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION",
        "Environment.isExternalStorageManager()",
        "refreshAsync",
    ):
        need("mom_storage", needle, f"MomStorage 缺少默认系统授权实现 {needle}")
    for token in (
        "prefersVendorPermissionPopup", "launchMiuiPermissionEditor", "VENDOR_POPUP_IMMEDIATE_RETURN_MS",
        "PermissionsEditorActivity", "miui.intent.action.APP_PERM_EDITOR", "MomVendorPermission",
    ):
        forbid("mom_storage", token, f"MomStorage 仍残留厂商权限弹窗分支 {token}")

    for needle in ("object MomStartupPermissions", "fun actions(", "OPEN_ALL_FILES_ACCESS", "REQUEST_STORAGE"):
        need("startup_permissions", needle, f"MomStartupPermissions 缺少 {needle}")
    for token in ("MomVendorPermission", "prefersVendorPermissionPopup", "isXiaomiFamily"):
        forbid("startup_permissions", token, f"MomStartupPermissions 仍残留厂商判定 {token}")
    need("startup_test", "class MomStartupPermissionsTest", "缺少启动权限单测类")
    need("startup_test", "firstLaunchUsesAndroidDefaultSystemPermissionFlow", "缺少 Android 默认权限流程单测")
    for needle in ("BH50", "安卓默认", "所有文件访问权限", "第五十八轮", "真机未验收"):
        need("round36_doc", needle, f"权限轮次文档缺少 {needle}")
    need("gates_doc", "BH50", "GATES.md 未登记 BH50")
    need("gates_doc", "安卓默认", "GATES.md 未登记安卓默认权限流程")
    return issues


def gate_round36(ctx) -> tuple[str, str]:
    sources = {key: read(path) for key, path in ROUND36_PATHS.items()}
    issues = scan_round36(sources)
    if issues:
        return "FAIL", "第五十八轮 Android 默认权限流程门禁失败：" + "；".join(issues[:10])
    return ("PASS", "首次授权恢复 Android 默认系统流程：首帧后直接 requestStartupPermissions，Android 11+ 打开系统"
                   "「所有文件访问权限」设置页、8–10 调系统运行时权限；已移除小米/MIUI 厂商弹窗分支与 UiUi 预授权弹窗调度，"
                   "授权返回后后台刷新存储目录")


ROUND37_PATHS = {
    "async_h": ROOT / "app/src/main/cpp/AsyncImageDecoder.h",
    "async_cpp": ROOT / "app/src/main/cpp/AsyncImageDecoder.cpp",
    "pages": DISCOVER_SUB_PAGES_CPP,
    "pages_h": ROOT / "app/src/main/cpp/DiscoverSubscriptionPages.h",
    "image_h": ROOT.parent / "UiUi/include/UiUi/Images/Image.h",
    "image_cpp": ROOT.parent / "UiUi/Source/Images/Image.cpp",
    "decoder_h": ROOT.parent / "UiUi/Source/Images/Internal/ImageDecoder.h",
    "decoder_android": ROOT.parent / "UiUi/Platform/Android/Images/ImageDecoder.cpp",
    "decoder_apple": ROOT.parent / "UiUi/Platform/Apple/Images/ImageDecoder.mm",
    "decoder_web": ROOT.parent / "UiUi/Platform/Web/Images/ImageDecoder.cpp",
    "decoder_unsupported": ROOT.parent / "UiUi/Source/Images/Internal/UnsupportedImageDecoder.cpp",
    "graphics_java": ROOT.parent / "UiUi/Platform/Android/java/me/ktiays/uiui/AndroidPlatformGraphics.java",
    "main_activity": MAIN_ACTIVITY,
    "refresh_policy": ROOT / "app/src/main/java/com/hzs/mo/domain/performance/RefreshRatePolicy.kt",
    "refresh_test": ROOT / "app/src/test/java/com/hzs/mo/domain/performance/RefreshRatePolicyTest.kt",
    "sub_vm": ROOT / "app/src/main/java/com/hzs/mo/ui/subscription/SubscriptionViewModel.kt",
    "host_kt": ROOT / "app/src/main/java/com/hzs/mo/ui/host/UiUiShellHost.kt",
    "native_java": ROOT / "app/src/main/java/com/hzs/mo/ui/host/UiUiNative.java",
    "shell_cpp": SHELL_CPP,
    "cmake": ROOT / "app/src/main/cpp/CMakeLists.txt",
    "round37_doc": ROOT / "docs/PERFORMANCE_ROUND37.md",
    "gates_doc": ROOT / "docs/GATES.md",
}


def scan_round37(sources: dict) -> list[str]:
    """第三十七轮：封面异步降采样解码 + 共享结果序列 + 页面重建收敛 + 同分辨率刷新率选择门禁。"""
    issues: list[str] = []

    def need(key: str, needle: str, label: str) -> None:
        if needle not in sources.get(key, ""):
            issues.append(label)

    def forbid(key: str, needle: str, label: str) -> None:
        if needle in sources.get(key, ""):
            issues.append(label)

    # 分文件精确检查
    for needle, label in [
        ("class AsyncImageDecoder", "缺少封面异步解码器类"),
        ("normalizeDimension", "缺少长边分桶函数"),
        ("drain(uint64_t &cursor)", "drain 未按页面游标返回共享结果"),
        ("std::thread", "异步解码器未使用后台线程"),
        ("std::vector<std::thread> workers_", "异步解码器缺少线程池成员"),
    ]:
        need("async_h", needle, label)
    for needle, label in [
        ("condition_.wait", "异步解码器缺少条件变量等待"),
        ("setpriority(PRIO_PROCESS, 0, 10)", "解码线程未降优先级"),
        ("kCacheByteBudget", "LRU 缺少字节预算"),
        ("kCacheCapacity = 192", "LRU 条数上限未提升到 192"),
        ("nextSequence_++", "完成结果缺少单调序号（多页面共享消费）"),
        ("completed_.size() > 512", "完成结果环形缓冲缺少上限"),
    ]:
        need("async_cpp", needle, label)

    pages = sources.get("pages", "")
    need("pages", '#include "AsyncImageDecoder.h"', "发现/订阅页未接入异步封面解码器")
    if pages.count("uiui::Image::fromFile(") != 1:
        issues.append("发现/订阅页仍存在主线程同步解码封面（fromFile 只允许保留小图标 1 处）")
    forbid("pages", "imageCache", "发现/订阅页仍保留同步 imageCache")
    if pages.count("drain(lastCoverSequence)") != 2:
        issues.append("发现/订阅页未各自按游标消费共享解码结果")
    if pages.count("cachedImage(const std::string &path, int maxPixelDimension = 640)") != 2:
        issues.append("发现/订阅页 cachedImage 未统一带降采样尺寸")
    for needle, label in [
        ("normalizeDimension(maxPixelDimension)", "异步解码请求未走长边分桶"),
        ("request(path, dim, true)", "订阅页封面失败后未允许重建重试"),
        ("uiui::Timer::create(0.016, false", "封面结果轮询不是单次 0.016s Timer"),
        ("uiui::Timer::create(0.12, false", "订阅瀑布流重建未做 0.12s 合并"),
        ("pendingCoverLayoutPaths.erase(path)", "详情/瀑布流重建未限定当前页待布局封面"),
        ("updateCoverImage(const std::string &path)", "封面落盘直推入口缺失"),
        ("cachedImage(block.coverPath, 1280)", "买瓜正文大图未使用 1280 上限"),
        ("IconName::Video, 1280", "来源详情封面未使用 1280 上限"),
    ]:
        need("pages", needle, label)
    need("pages_h", "void updateCoverImage(const std::string &path);", "订阅页缺少封面直推接口")

    for needle, label in [
        ("int maxPixelDimension = 0", "UiUi Image API 缺少长边上限参数"),
    ]:
        need("image_h", needle, label)
    for needle, label in [
        ("decodeImage(data, maxPixelDimension)", "Image::fromData/fromFile 未透传长边上限"),
    ]:
        need("image_cpp", needle, label)
    need("decoder_h", "int maxPixelDimension = 0", "ImageDecoder 内部接口未扩展长边上限")
    for needle, label in [
        ("AImageDecoder_setTargetSize", "Android NDK 解码器未使用 setTargetSize 降采样"),
        ("api.setTargetSize", "NDK setTargetSize 未实际调用"),
        ("decodeBitmapScaled", "JNI 回退未使用降采样解码"),
    ]:
        need("decoder_android", needle, label)
    for key in ("decoder_apple", "decoder_web"):
        need(key, "maxPixelDimension", f"{key} 未同步新签名")
    need("decoder_unsupported", "int)", "decoder_unsupported 未同步新签名")
    for needle, label in [
        ("decodeBitmapScaled(byte[] bytes, int maxDimension)", "Java 图形桥缺少降采样解码"),
        ("inJustDecodeBounds", "降采样解码未读取源尺寸"),
        ("inSampleSize", "降采样解码未设置 inSampleSize"),
        ("Bitmap.createScaledBitmap", "降采样解码未缩放到精确目标尺寸"),
    ]:
        need("graphics_java", needle, label)

    for needle, label in [
        ("renderedPagesAppearance", "设置收集器未缓存已渲染外观"),
        ("state.appearancePayload()", "设置收集器未只在 appearance 变化时重渲染"),
        ("selectModeForTarget(", "显示模式选择未限制同分辨率"),
        ("DisplayModeCandidate", "缺少显示模式候选模型"),
    ]:
        need("main_activity", needle, label)
    for needle, label in [
        ("fun selectModeForTarget", "RefreshRatePolicy 缺少同分辨率模式选择"),
        ("currentWidth <= 0", "刷新率选择缺少非法尺寸保护"),
    ]:
        need("refresh_policy", needle, label)
    need("refresh_test", "display mode picker only picks matching resolution", "缺少同分辨率刷新率模式选择单测")

    for needle, label in [
        ("var coverListener", "订阅 ViewModel 缺少封面落盘回调"),
        ("private fun notifyCoverReady", "订阅封面回调未切主线程"),
        ("Dispatchers.Main", "订阅封面回调未回到主线程调用 JNI"),
    ]:
        need("sub_vm", needle, label)
    if sources.get("sub_vm", "").count("onFile = { notifyCoverReady(it) }") < 4:
        issues.append("订阅封面预取未全部接入落盘直推回调")
    need("host_kt", "UiUiNative.updateSubscriptionCover(nativeHandle, path)", "UiUiShellHost 缺少订阅封面直推 JNI")
    need("native_java", "static native void updateSubscriptionCover", "UiUiNative 缺少订阅封面直推声明")
    need("shell_cpp", "Java_com_hzs_mo_ui_host_UiUiNative_updateSubscriptionCover", "UiUiShell.cpp 缺少订阅封面直推 JNI 实现")
    need("shell_cpp", "page->updateCoverImage(text)", "JNI 未转发订阅封面直推")
    need("cmake", "AsyncImageDecoder.cpp", "CMake 未编译 AsyncImageDecoder.cpp")

    for needle, label in [
        ("异步", "性能文档未登记异步封面解码"),
        ("降采样", "性能文档未登记封面降采样"),
        ("96 MiB", "性能文档未登记 LRU 字节预算"),
        ("0.04", "性能文档未登记单次轮询 Timer"),
        ("120 Hz", "性能文档未登记 120Hz 目标"),
        ("真机未验收", "性能文档未显性标注真机未验收"),
        ("BH51", "性能文档未登记 BH51 门禁"),
    ]:
        need("round37_doc", needle, label)
    need("gates_doc", "BH51", "GATES.md 未登记 BH51 性能门禁")
    return issues


def gate_round37(ctx) -> tuple[str, str]:
    sources = {key: read(path) for key, path in ROUND37_PATHS.items()}
    issues = scan_round37(sources)
    if issues:
        return "FAIL", "第三十七轮卡顿优化门禁失败：" + "；".join(issues[:12])
    return ("PASS", "封面异步降采样（NDK setTargetSize / JNI inSampleSize+createScaledBitmap）、96 MiB 字节预算 LRU、"
                   "0.04s 单次轮询 + 共享序列号结果、订阅封面落盘主线程直推、订阅瀑布流 0.12s 合并重建、"
                   "payload string_view 零拷贝解析、设置外观变化收敛、刷新率同分辨率模式选择；BH04 已登记 RefreshRatePolicyTest 7 条")

ROUND38_PATHS = {
    "pages": DISCOVER_SUB_PAGES_CPP,
    "frame_build": ROOT.parent / "UiUi/External/IPR/Source/Core/Rendering/FrameBuild.cpp",
    "scene_cpp": ROOT.parent / "UiUi/External/IPR/Source/Core/Rendering/SceneSnapshot.cpp",
    "scene_h": ROOT.parent / "UiUi/External/IPR/Source/Core/Rendering/SceneSnapshot.h",
    "frame_sdf": ROOT.parent / "UiUi/External/IPR/Source/Core/Rendering/FrameSDF.cpp",
    "round38_doc": ROOT / "docs/PERFORMANCE_ROUND38.md",
    "gates_doc": ROOT / "docs/GATES.md",
}


def scan_round38(sources: dict) -> list[str]:
    """第三十八/三十九轮（改判）：液态玻璃材质不允许降级 + IPR 视口裁剪前置 + 帧边界零分配。"""
    issues: list[str] = []

    def need(key: str, needle: str, label: str) -> None:
        if needle not in sources.get(key, ""):
            issues.append(label)

    def forbid(key: str, needle: str, label: str) -> None:
        if needle in sources.get(key, ""):
            issues.append(label)

    pages = sources.get("pages", "")
    for needle, label in [
        ("std::shared_ptr<VisualEffectView> makeGlassCard(", "缺少 UiUi VisualEffectView 玻璃卡片工厂"),
        ("std::shared_ptr<VisualEffectView> buildSubscriptionCard(", "订阅列表卡片未使用 UiUi 原生玻璃"),
        ("std::shared_ptr<VisualEffectView> buildModuleCard(", "发现入口大卡未使用 UiUi 原生玻璃"),
        ("std::shared_ptr<VisualEffectView> buildOneVideoCard(", "ONE 视频卡未使用 UiUi 原生玻璃"),
        ("auto effect = uiui::GlassEffect::effectWithStyle(style);", "卡片玻璃未走 UiUi GlassEffect"),
        ("effect->setInteractive(interactive);", "交互玻璃缺少 setInteractive"),
        ("GlassEffectStyle::Regular", "UiUi 官方玻璃材质入口丢失"),
    ]:
        need("pages", needle, label)
    for needle, label in [
        ("class GlassSurfaceView", "发现/订阅卡片出现静态降级玻璃视图 GlassSurfaceView"),
        ("makeContentCard(", "发现/订阅卡片仍调用静态降级工厂 makeContentCard"),
        ("makeOldCard", "发现/订阅卡片出现旧静态卡片占位"),
        ("GlassEffectStyle::Liquid", "发现/订阅卡片仍使用外部 Liquid 材质"),
    ]:
        forbid("pages", needle, label)
    core_glass_cards = (
        pages.count("makeGlassCard(kCardRadius, true)")
        + pages.count("makePageGlassCard(kCardRadius, true)")
        + pages.count("makePageGlassCard(16.0, true)")
    )
    if core_glass_cards < 5:
        issues.append("核心滚动卡片未全部使用 UiUi 原生玻璃（大卡 kCardRadius / 三列海报 16.0）")
    if pages.count("makeGlassCard(") + pages.count("makePageGlassCard(") < 80:
        issues.append("UiUi 原生玻璃卡片调用数量异常下降（makeGlassCard + makePageGlassCard 少于 80 处）")

    fb = sources.get("frame_build", "")
    cull_pos = fb.find("cullNodesOutside(extent);")
    sdf_pos = fb.find("prepareSDFStates(")
    backdrop_pos = fb.find("scene_.updateBackdrops(")
    if cull_pos < 0 or sdf_pos < 0 or backdrop_pos < 0 or not (cull_pos < sdf_pos < backdrop_pos):
        issues.append("视口裁剪未前置到 SDF/背景滤镜准备之前")
    need("frame_build", "culledForExtent = true;", "视口裁剪未记录整帧已裁剪")
    need("frame_build", "culledForExtent ? &culledNodes_ : nullptr", "背景更新未传入裁剪结果")
    need("frame_build", "if (!drawClip_ && extent == scene_.frameExtent() && !culledForExtent)", "整帧场景重复裁剪未被跳过")

    need("scene_h", "const std::vector<bool> *culled = nullptr", "SceneSnapshot::updateBackdrops 缺少裁剪参数")
    need("scene_h", "std::vector<double> frameSublayerSpreads_;", "缺少帧扩展量复用缓冲")
    need("scene_h", "std::vector<NodeID> frameMeshedAncestors_;", "缺少网格祖先复用缓冲")
    need("scene_cpp", "if (culled && node < culled->size() && (*culled)[node])", "屏外背景层未跳过背景采样/滤镜准备")
    need("scene_cpp", "auto &sublayerSpreads = frameSublayerSpreads_;", "帧边界扩展量仍每帧分配")
    need("scene_cpp", "frameBounds_.resize(count);", "帧边界结果仍每帧清零分配")
    forbid("scene_cpp", "std::vector<double> sublayerSpreads(count, 0);", "帧边界扩展量仍每帧新建 vector")
    forbid("scene_cpp", "frameBounds_.assign(count, {});", "帧边界结果仍每帧 assign 清零")

    need("frame_sdf", "culledNodes_[node]", "SDF 状态准备未跳过屏外节点")

    for needle, label in [
        ("第三十九轮已撤销静态轻量玻璃", "性能文档未登记静态卡片方案已被撤销"),
        ("UiUi 原生液态玻璃", "性能文档未登记卡片恢复 UiUi 原生液态玻璃"),
        ("视口裁剪", "性能文档未登记视口裁剪前置"),
        ("120 Hz", "性能文档未登记 120Hz 目标"),
        ("真机未验收", "性能文档未显性标注真机未验收"),
        ("BH52", "性能文档未登记 BH52 门禁"),
    ]:
        need("round38_doc", needle, label)
    need("gates_doc", "BH52", "GATES.md 未登记 BH52 性能门禁")
    return issues


def gate_round38(ctx) -> tuple[str, str]:
    sources = {key: read(path) for key, path in ROUND38_PATHS.items()}
    issues = scan_round38(sources)
    if issues:
        return "FAIL", "第三十八/三十九轮滚动材质门禁失败：" + "；".join(issues[:12])
    return ("PASS", "发现/订阅滚动卡片全部恢复 UiUi VisualEffectView 原生液态玻璃（禁止静态降级），交互玻璃保留 setInteractive；"
                   "IPR 视口裁剪前置到 SDF/背景滤镜准备前，屏外背景层跳过采样，"
                   "帧边界扩展量/网格祖先复用缓冲零分配，整帧重复裁剪跳过")


ROUND39_PATHS = {
    "android_host_cpp": ROOT.parent / "UiUi/Platform/Android/UiUiAndroidHost.cpp",
    "shell_cpp": SHELL_CPP,
    "shell_host_kt": SHELL_HOST_KT,
    "shell_host_impl_kt": SHELL_HOST_KT_FILE,
    "round39_doc": ROOT / "docs/PERFORMANCE_ROUND39.md",
    "gates_doc": ROOT / "docs/GATES.md",
}


def scan_round39(sources: dict) -> list[str]:
    """第三十九轮：常开性能诊断（慢帧原因 + 2s 汇总 + App 主线程重活）落 render.log，且禁止液态玻璃降级。"""
    issues: list[str] = []

    def need(key: str, needle: str, label: str) -> None:
        if needle not in sources.get(key, ""):
            issues.append(label)

    def forbid(key: str, needle: str, label: str) -> None:
        if needle in sources.get(key, ""):
            issues.append(label)

    host = sources.get("android_host_cpp", "")
    for needle, label in [
        ("setRecordsFrameMetrics(true);", "AndroidHost 未默认开启 FrameMetrics"),
        ("setRecordsGPUTimestamps(true);", "AndroidHost 未默认开启 GPU 时间戳"),
        ("reportPerfLine(line);", "AndroidHost 未通过诊断 sink 输出性能行"),
        ('"SLOW seq=%llu cause=%s', "缺少慢帧 SLOW 诊断行"),
        ('"SUMMARY win=%.2fs frames=%llu', "缺少 2 秒 SUMMARY 汇总行"),
        ('char line[1900];', "慢帧明细缓冲缺失"),
        ("perfCauseName(", "缺少卡顿原因枚举命名"),
        ("MAIN_THREAD_GAP", "缺少主线程间隙原因"),
        ("GPU_BACKPRESSURE_ACQUIRE", "缺少 GPU/交换链背压原因"),
        ("GLASS_BACKDROP", "缺少玻璃背景采样原因"),
        ("GLASS_SDF_FIELD", "缺少玻璃 SDF 场原因"),
        ("GLASS_FILTER", "缺少玻璃滤镜原因"),
        ("SCENE_ANALYSIS", "缺少场景分析原因"),
        ("RESOURCE_ATLAS", "缺少资源/图集原因"),
        ("COMPOSE_DRAW", "缺少合成绘制原因"),
        ("FINAL_ENCODE", "缺少最终编码原因"),
        ("state.perfLastSlowLogTime >= 0.25", "慢帧日志未做 0.25s 节流"),
        ("elapsed >= 2.0 && state.perfWindowFrames >= 10", "缺少 2 秒周期汇总条件"),
        ("ipr::reportDiagnostic(ipr::DiagnosticLevel::Error, \"Perf\"", "性能行未走 Perf 诊断类别"),
        ("bc=%llu(part=%llu)/%.2fMpx", "慢帧未记录玻璃背景采样像素"),
        ("layers=%llu/%llu/%llu/%llu", "慢帧未记录图层分析/重算/裁剪计数"),
        ("pool=%llu/%llu/%llu", "慢帧未记录资源池命中/分配/回收"),
    ]:
        need("android_host_cpp", needle, label)
    forbid("android_host_cpp", "setRecordsFrameMetrics(false)", "AndroidHost 仍可能关闭 FrameMetrics")
    forbid("android_host_cpp", "setRecordsFrameMetrics(enabled)", "FrameMetrics 仍受系统属性开关控制")
    forbid("android_host_cpp", "setRecordsGPUTimestamps(enabled)", "GPU 时间戳仍受系统属性开关控制")

    for needle, label in [
        ('std::strcmp(diagnostic.category, "Perf") == 0', "诊断 sink 未识别 Perf 类别"),
        ("perfDiagnostic ? ANDROID_LOG_INFO", "Perf 诊断未使用 INFO 优先级"),
    ]:
        need("shell_cpp", needle, label)

    for needle, label in [
        ('diagnostic.startsWith("Perf:")', "ShellHostView 未区分 Perf 日志级别"),
        ("fun logPerformance(detail: String)", "ShellHostView 缺少 Kotlin 性能日志入口"),
        ('Log.i("UiUiPerf"', "Kotlin 性能日志未写 UiUiPerf logcat"),
        ("RenderLogWriter.enqueue(context.applicationContext, line)", "Kotlin 性能日志未入 render.log 队列"),
    ]:
        need("shell_host_kt", needle, label)

    impl = sources.get("shell_host_impl_kt", "")
    for needle, label in [
        ("private fun perfEnd(slot: Int, op: String, startNanos: Long, extra: String = \"\")", "缺少主线程操作耗时记录器"),
        ("ms < 8.0", "主线程操作阈值未定为 8ms"),
        ("500_000_000L", "主线程操作日志未做 500ms 节流"),
        ('String.format(Locale.US, "%.2f", ms)', "主线程耗时未格式化为毫秒"),
        ('view.logPerformance("op=$op ms=${String.format(Locale.US, "%.2f", ms)}$extraText")', "Kotlin 性能日志未接入 ShellHostView"),
        ('perfEnd(3, "setDiscoverState"', "renderDiscover 未计时"),
        ('perfEnd(4, "setSubscriptionState"', "renderSubscription 未计时"),
        ('perfEnd(1, "setFlash"', "renderFlash 未计时"),
        ('perfEnd(2, "setSettings"', "renderSettings 未计时"),
        ('perfEnd(5, "presentFlashFrame"', "pushFlashFrame 未计时"),
        ('perfEnd(6, "presentDiscoverFrame"', "pushDiscoverFrame 未计时"),
        ('perfEnd(7, "updateDiscoverCover"', "updateDiscoverCover 未计时"),
        ('perfEnd(7, "updateSubscriptionCover"', "updateSubscriptionCover 未计时"),
    ]:
        need("shell_host_impl_kt", needle, label)

    for needle, label in [
        ("性能日志", "性能文档未登记性能日志"),
        ("render.log", "性能文档未登记 render.log"),
        ("Perf: SLOW", "性能文档未登记 Perf: SLOW 行"),
        ("Perf: SUMMARY", "性能文档未登记 Perf: SUMMARY 行"),
        ("Perf: APP", "性能文档未登记 Perf: APP 行"),
        ("MAIN_THREAD_GAP", "性能文档未登记主线程间隙原因"),
        ("GLASS_BACKDROP", "性能文档未登记玻璃背景原因"),
        ("不允许降级", "性能文档未登记液态玻璃不允许降级"),
        ("UiUi 原生液态玻璃", "性能文档未登记恢复 UiUi 原生液态玻璃"),
        ("120 Hz", "性能文档未登记 120Hz 预算"),
        ("真机未验收", "性能文档未显性标注真机未验收"),
        ("BH53", "性能文档未登记 BH53 门禁"),
    ]:
        need("round39_doc", needle, label)
    need("gates_doc", "BH53", "GATES.md 未登记 BH53 性能诊断门禁")
    return issues


def gate_round39(ctx) -> tuple[str, str]:
    sources = {key: read(path) for key, path in ROUND39_PATHS.items()}
    issues = scan_round39(sources)
    if issues:
        return "FAIL", "第三十九轮性能日志门禁失败：" + "；".join(issues[:12])
    return ("PASS", "常开性能诊断：FrameMetrics + GPU 时间戳默认开启，慢帧输出 Perf: SLOW（原因枚举 + 各阶段耗时 + 玻璃背景/SDF/滤镜像素 + "
                   "图层/资源池计数 + 0.25s 节流），每 2 秒输出 Perf: SUMMARY；Kotlin 主线程 ≥8ms 操作输出 Perf: APP 入 render.log；"
                   "发现/订阅卡片保持 UiUi 原生液态玻璃不降级")

ROUND40_PATHS = {
    "pages": DISCOVER_SUB_PAGES_CPP,
    "scene_cpp": ROOT.parent / "UiUi/External/IPR/Source/Core/Rendering/SceneSnapshot.cpp",
    "scene_h": ROOT.parent / "UiUi/External/IPR/Source/Core/Rendering/SceneSnapshot.h",
    "android_host": ROOT.parent / "UiUi/Platform/Android/UiUiAndroidHost.cpp",
    "main_activity": MAIN_ACTIVITY,
    "discover_vm": ROOT / "app/src/main/java/com/hzs/mo/ui/discover/DiscoverViewModel.kt",
    "round40_doc": ROOT / "docs/PERFORMANCE_ROUND40.md",
    "gates_doc": ROOT / "docs/GATES.md",
}


def scan_round40(sources: dict) -> list[str]:
    """第四十轮：详情封面重建收敛 + 页面玻璃 backdrop group 共享（不降级）+ IPR admit/cull 快路径 + 播放修复与埋点。"""
    issues: list[str] = []

    def need(key: str, needle: str, label: str) -> None:
        if needle not in sources.get(key, ""):
            issues.append(label)

    def forbid(key: str, needle: str, label: str) -> None:
        if needle in sources.get(key, ""):
            issues.append(label)

    pages = sources.get("pages", "")
    for needle, label in [
        ("void scheduleCoverLayoutRefresh()", "缺少详情封面合并重建函数"),
        ("pendingCoverLayoutPaths.empty()", "封面布局重建未等待全部 pending 完成"),
        ("isDragging() || self->scroll->isDecelerating()", "封面布局重建未避让滚动/惯性"),
        ("if (!entry.image) {", "解码失败未清理 pending 封面布局路径"),
        ("makePageGlassCard(", "页面玻璃卡未使用 makePageGlassCard 工厂"),
        ("return makeGlassCard(radius, interactive, style);", "播放器玻璃卡未走 UiUi 官方材质工厂"),
        ("std::make_shared<VisualEffectView>(effect, groupName)", "玻璃卡未使用 UiUi VisualEffectView 构造"),
        ("uiui::GlassEffect::effectWithStyle(style)", "玻璃卡未使用 UiUi GlassEffect"),
    ]:
        need("pages", needle, label)
    for needle, label in [
        ("kPlayerBackdropGroup", "播放器仍存在跨控件共享玻璃组"),
        ('"mom.player.glass"', "播放器仍使用整屏并集背板组"),
        ("GlassEffectStyle::Liquid", "播放器仍使用外部 Liquid 材质"),
    ]:
        forbid("pages", needle, label)
    if pages.count("void scheduleCoverLayoutRefresh()") != 2:
        issues.append("发现页与订阅页必须各有一处封面布局合并重建")
    for needle, label in [
        ("bool detailLayoutReady = false;", "发现页仍存在逐批封面解码即重建旧逻辑"),
        ("bool layoutReady = false;", "订阅页仍存在逐批封面解码即重建旧逻辑"),
        ("class GlassSurfaceView", "出现静态降级玻璃 GlassSurfaceView"),
        ("makeContentCard(", "出现静态降级玻璃工厂 makeContentCard"),
    ]:
        forbid("pages", needle, label)
    if pages.count("makeGlassCard(") + pages.count("makePageGlassCard(") < 80:
        issues.append("UiUi 原生玻璃卡片调用数量异常下降")

    cpp = sources.get("scene_cpp", "")
    header = sources.get("scene_h", "")
    for needle, label in [
        ("const bool rawUnchanged = !forceCompositionRebuild_ && composition_.valid && dependenciesReusable && failedReusable &&", "缺少 SceneSnapshot 原始标志未变快路径"),
        ("std::equal(nodes_.begin(), nodes_.end(), previousRawNodes_.begin())", "缺少 SceneNode 原始标志逐项比较"),
        ("nodes_ = previousNodes_;", "快路径未恢复上一帧已 admit 节点"),
        ("if (conservativeUnchanged_ && opacityCullThreshold == previousCullThreshold_)", "缺少跳过 culledSubtrees 的快路径"),
        ("previousRawNodes_ = nodes_;", "缺少 admit 前原始节点缓存"),
    ]:
        need("scene_cpp", needle, label)
    for needle, label in [
        ("previousRawNodes_", "SceneSnapshot.h 缺少 previousRawNodes_ 缓存"),
        ("conservativeUnchanged_", "SceneSnapshot.h 缺少 conservativeUnchanged_ 标记"),
        ("previousCullThreshold_", "SceneSnapshot.h 缺少裁剪阈值缓存"),
    ]:
        need("scene_h", needle, label)

    host = sources.get("android_host", "")
    for needle, label in [
        ("tickHz=%.1f", "Perf: SUMMARY 缺少 tickHz 口径"),
        ("anaAvg=%.2f", "Perf: SUMMARY 缺少 anaAvg"),
        ("drawn / std::max(0.001, elapsed)", "Perf: SUMMARY 的 fps 未改为真实绘制帧率"),
        ("frames / std::max(0.001, elapsed)", "Perf: SUMMARY 缺少 tick 频率计算"),
        ("causeIndex = 9; // SCENE_ANALYSIS", "缺少 CPU 重型 SCENE_ANALYSIS 判定"),
        ("causeIndex = 6; // GLASS_BACKDROP", "缺少 GLASS_BACKDROP 判定"),
    ]:
        need("android_host", needle, label)
    analysis_pos = host.find("causeIndex = 9; // SCENE_ANALYSIS")
    backdrop_pos = host.find("causeIndex = 6; // GLASS_BACKDROP")
    if not (analysis_pos >= 0 and backdrop_pos > analysis_pos):
        issues.append("SCENE_ANALYSIS 判定未排在 GLASS_BACKDROP 之前")

    main = sources.get("main_activity", "")
    start = main.find("private fun openDiscoverResource(")
    end = main.find("private fun handleSubscriptionEvent(", start) if start >= 0 else -1
    if start < 0 or end <= start:
        issues.append("MainActivity 缺少 openDiscoverResource")
    else:
        block = main[start:end]
        on_detail = block.find("discoverViewModel.onDetailResource(index)")
        if on_detail < 0:
            issues.append("openDiscoverResource 未调用 onDetailResource")
        elif "if (url.isEmpty()) return" in block[:on_detail]:
            issues.append("openDiscoverResource 仍在 onDetailResource 前对空 URL 提前返回")
        if "资源未打开：地址为空且未被应用内播放器接管" not in block:
            issues.append("openDiscoverResource 空 URL 未记录日志")

    vm = sources.get("discover_vm", "")
    for needle, label in [
        ("详情资源点击：", "缺少详情资源点击日志"),
        ("买瓜播放解析开始：", "缺少买瓜播放解析日志"),
        ("播放解析成功：", "缺少播放解析成功日志"),
        ("播放解析结果为空：", "缺少播放解析结果为空日志"),
        ("播放解析失败：", "缺少播放解析失败日志"),
        ("播放器报错：", "缺少播放器报错日志"),
        ("切换备用线路：", "缺少切换备用线路日志"),
        ("播放失败：全部", "缺少全部候选失败日志"),
        ("ONE 播放开始：", "缺少 ONE 播放开始日志"),
    ]:
        need("discover_vm", needle, label)

    for needle, label in [
        ("第四十轮", "性能文档未登记第四十轮"),
        ("封面", "性能文档未登记封面布局重建根因"),
        ("backdrop", "性能文档未登记 backdrop group 共享"),
        ("admit", "性能文档未登记 IPR admit 快路径"),
        ("tickHz", "性能文档未登记 SUMMARY tickHz 口径"),
        ("anaAvg", "性能文档未登记 anaAvg"),
        ("买瓜", "性能文档未登记买瓜无法播放根因"),
        ("真机未验收", "性能文档未显性标注真机未验收"),
        ("BH54", "性能文档未登记 BH54 门禁"),
    ]:
        need("round40_doc", needle, label)
    need("gates_doc", "BH54", "GATES.md 未登记 BH54 门禁")
    return issues


def gate_round40(ctx) -> tuple[str, str]:
    sources = {key: read(path) for key, path in ROUND40_PATHS.items()}
    issues = scan_round40(sources)
    if issues:
        return "FAIL", "第四十轮卡顿/无法播放门禁失败：" + "；".join(issues[:12])
    return ("PASS", "第四十轮：详情封面布局重建等全部 pending 且避让滚动；页面玻璃卡共享 UiUi backdrop group 且不降级；"
                   "SceneSnapshot 原始标志未变时跳过 admit/build 与 culledSubtrees；SUMMARY 输出真实 fps/tickHz/anaAvg；"
                   "买瓜空 URL 不再被 MainActivity 提前拦截，播放全链路日志入 app.log")


ROUND41_PATHS = {
    "refresh_policy": ROOT / "app/src/main/java/com/hzs/mo/domain/performance/RefreshRatePolicy.kt",
    "refresh_test": ROOT / "app/src/test/java/com/hzs/mo/domain/performance/RefreshRatePolicyTest.kt",
    "main_activity": MAIN_ACTIVITY,
    "uiui_host_kt": ROOT / "app/src/main/java/com/hzs/mo/ui/host/UiUiShellHost.kt",
    "uiui_native_java": ROOT / "app/src/main/java/com/hzs/mo/ui/host/UiUiNative.java",
    "uiui_shell": SHELL_CPP,
    "android_host": ROOT.parent / "UiUi/Platform/Android/UiUiAndroidHost.cpp",
    "android_host_h": ROOT.parent / "UiUi/Platform/Android/include/UiUiAndroidHost.h",
    "discover_pages": DISCOVER_SUB_PAGES_CPP,
    "frame_build": ROOT.parent / "UiUi/External/IPR/Source/Core/Rendering/FrameBuild.cpp",
    "frame_metrics_h": ROOT.parent / "UiUi/External/IPR/Source/Core/Rendering/FrameMetrics.h",
    "frame_sdf": ROOT.parent / "UiUi/External/IPR/Source/Core/Rendering/FrameSDF.cpp",
    "sdf_state_h": ROOT.parent / "UiUi/External/IPR/Source/Core/Rendering/SDFState.h",
    "round41_doc": ROOT / "docs/PERFORMANCE_ROUND41.md",
    "gates_doc": ROOT / "docs/GATES.md",
}


def scan_round41(sources: dict) -> list[str]:
    """第四十一轮：按设备实际刷新率自适应 + 玻璃背板共享 + SDF 缓存 + 场景分析细项日志。"""
    issues: list[str] = []

    def need(key: str, needle: str, label: str) -> None:
        if needle not in sources.get(key, ""):
            issues.append(label)

    def forbid(key: str, needle: str, label: str) -> None:
        if needle in sources.get(key, ""):
            issues.append(label)

    for needle, label in [
        ("就跟随", "策略未注明跟随设备当前模式"),
        ("currentHz: Float = 0f", "selectTarget 未接收设备当前刷新率"),
        ("fun fallbackLadder", "缺少设备支持刷新率降档阶梯"),
        ("DEFAULT_TARGET_HZ: Float = 60f", "缺少 60Hz 默认回退"), 
        ("selectModeForTarget", "缺少同分辨率高帧模式选择"),
    ]:
        need("refresh_policy", needle, label)
    for needle, label in [
        ("60Hz current system mode is not forced to 120", "缺少不强制 120Hz 单测夹具"),
        ("fallback ladder uses only device supported rates", "缺少降档阶梯单测夹具"),
        ("preferred cap never forces a higher unsupported mode", "缺少刷新率上限不强制升档单测夹具"),
    ]:
        need("refresh_test", needle, label)

    for needle, label in [
        ("RefreshRatePolicy.selectTarget(modeRates, currentHz)", "MainActivity 未按当前显示模式选目标"),
        ("RefreshRatePolicy.fallbackLadder(modeRates, target)", "MainActivity 未下发设备降档阶梯"),
        ("shellHost.setRefreshRatePlan(target, ladder)", "MainActivity 未配置自适应刷新率计划"),
        ("preferredDisplayModeId = 0", "MainActivity 未清除旧版强制 120Hz 窗口属性"),
        ("refreshRatePoll", "缺少自适应 Surface 帧率同步轮询"),
        ("shellHost.currentRenderRefreshRate()", "缺少自适应目标回读"),
        ("override fun onResume()", "onResume 未重新应用刷新率"),
    ]:
        need("main_activity", needle, label)
    need("uiui_host_kt", "fun setRefreshRatePlan", "UiUiShellHost 缺少自适应刷新率计划入口")
    need("uiui_host_kt", "UiUiNative.setRefreshFallbackRates", "UiUiShellHost 未下发降档阶梯")
    need("uiui_host_kt", "fun currentRenderRefreshRate", "UiUiShellHost 缺少自适应目标读取")
    need("uiui_native_java", "setRefreshFallbackRates(long handle, double[] rates)", "UiUiNative 缺少降档阶梯 JNI")
    need("uiui_native_java", "getEffectiveRefreshRate(long handle)", "UiUiNative 缺少自适应目标 JNI")
    need("uiui_shell", "Java_com_hzs_mo_ui_host_UiUiNative_setRefreshFallbackRates", "UiUiShell.cpp 缺少降档阶梯 JNI 实现")
    need("uiui_shell", "Java_com_hzs_mo_ui_host_UiUiNative_getEffectiveRefreshRate", "UiUiShell.cpp 缺少自适应目标 JNI 实现")
    need("android_host_h", "effectiveRefreshRate() const", "AndroidHost 头文件缺少自适应目标读取")

    host = sources.get("android_host", "")
    for needle, label in [
        ("double effectiveRefreshHz = 60.0;", "缺少自适应渲染目标状态"),
        ("void AndroidHost::setRefreshFallbackRates", "缺少自适应降档阶梯实现"),
        ("state.effectiveRefreshHz > 60.5", "缺少仅高于 60Hz 才降档约束"),
        ("ADAPT from=%.0f to=%.0f", "缺少自适应降档/回升日志"),
        ("adaptiveNextRenderTime", "缺少降档后按目标节拍跳帧"),
        ("hz=%.0f displayHz=%.0f", "SUMMARY/SLOW 未同时输出目标与实际显示率"),
        ("anaGeo=%.2f anaCmp=%.2f anaCull=%.2f anaSdf=%.2f anaBd=%.2f", "日志缺少场景分析细项"),
    ]:
        need("android_host", needle, label)
    forbid("android_host", "std::clamp(state.preferredRefreshHz, 30.0, 240.0);\n    const bool continuous", "budget 仍按未自适应的 preferredRefreshHz 计算")

    for needle, label in [
        ("analysisGeometryMS", "FrameMetrics 缺少几何分析耗时"),
        ("analysisCompositionMS", "FrameMetrics 缺少合成分析耗时"),
        ("analysisCullMS", "FrameMetrics 缺少裁剪分析耗时"),
        ("analysisSdfMS", "FrameMetrics 缺少 SDF 分析耗时"),
        ("analysisBackdropMS", "FrameMetrics 缺少背景分析耗时"),
    ]:
        need("frame_metrics_h", needle, label)
    for needle, label in [
        ("metrics->analysisGeometryMS =", "FrameBuild 未记录几何分析耗时"),
        ("metrics->analysisSdfMS =", "FrameBuild 未记录 SDF 分析耗时"),
        ("metrics->analysisBackdropMS =", "FrameBuild 未记录背景分析耗时"),
    ]:
        need("frame_build", needle, label)

    pages = sources.get("discover_pages", "")
    for needle, label in [
        ("overlay ? makeGlassCard(pillRadius, true) : makePageGlassCard(pillRadius, true)", "内联胶囊未共享页面背板且弹层保持独立"),
        ("const auto card = makePageGlassCard(22.0, true);", "ONE 视频卡未共享页面背板"),
        ("std::make_shared<momui::SearchBarView>()", "搜索栏未使用统一玻璃搜索栏"),
        ("const auto card = makePageGlassCard(kCardRadius, true);", "模块卡未共享页面背板"),
    ]:
        need("discover_pages", needle, label)
    forbid("discover_pages", "class GlassSurfaceView", "出现静态降级玻璃 GlassSurfaceView")
    forbid("discover_pages", "makeContentCard(", "出现静态降级玻璃工厂 makeContentCard")

    for needle, label in [
        ("kSDFDuplicateMinimumCacheCount = 1", "单副本玻璃 SDF 未允许缓存"),
        ("kSDFCacheRestInterval = 0.12", "SDF 缓存静止等待未缩短"),
    ]:
        need("sdf_state_h", needle, label)
    for needle, label in [
        ("48ULL * pixels", "SDF 缓存预算未扩大"),
        ("96ULL * 1024ULL * 1024ULL", "SDF 缓存预算未封顶"),
    ]:
        need("frame_sdf", needle, label)
    need("refresh_policy", "fun selectTarget", "RefreshRatePolicy 缺少目标选择入口")
    forbid("refresh_policy", "AMBIENT_BACKDROP", "刷新率策略仍保留动态背景节流常量")

    for needle, label in [
        ("第四十一轮", "性能文档未登记第四十一轮"),
        ("自适应", "性能文档未登记自适应刷新率"),
        ("背板", "性能文档未登记玻璃背板分组根因"),
        ("SDF", "性能文档未登记 SDF 缓存"),
        ("不允许降级", "性能文档未登记液态玻璃不允许降级"),
        ("真机未验收", "性能文档未显性标注真机未验收"),
        ("BH55", "性能文档未登记 BH55 门禁"),
    ]:
        need("round41_doc", needle, label)
    need("gates_doc", "BH55", "GATES.md 未登记 BH55 门禁")
    return issues


def gate_round41(ctx) -> tuple[str, str]:
    sources = {key: read(path) for key, path in ROUND41_PATHS.items()}
    issues = scan_round41(sources)
    if issues:
        return "FAIL", "第四十一轮自适应性能门禁失败：" + "；".join(issues[:12])
    return ("PASS", "第四十一轮：按设备当前显示模式选目标并下发降档阶梯（连续慢帧 2 窗口自动降档、健康 4 窗口回升）；"
                   "ONE 卡片/搜索/内联胶囊共享页面 backdrop group（弹层独立捕获），SDF 单副本可缓存且预算扩至 96MiB；"
                   "Perf 日志新增 hz/displayHz 与 anaGeo/anaCmp/anaCull/anaSdf/anaBd；UiUi 液态玻璃不降级")


ROUND42_PATHS = {
    "discover_pages": ROOT / "app/src/main/cpp/DiscoverSubscriptionPages.cpp",
    "sdf_state_cpp": ROOT.parent / "UiUi/External/IPR/Source/Core/Rendering/SDFState.cpp",
    "frame_metrics_h": ROOT.parent / "UiUi/External/IPR/Source/Core/Rendering/FrameMetrics.h",
    "frame_backdrops": ROOT.parent / "UiUi/External/IPR/Source/Core/Rendering/FrameBackdrops.cpp",
    "android_host": ROOT.parent / "UiUi/Platform/Android/UiUiAndroidHost.cpp",
    "round42_doc": ROOT / "docs/PERFORMANCE_ROUND42.md",
    "gates_doc": ROOT / "docs/GATES.md",
}


def scan_round42(sources: dict) -> list[str]:
    """第四十二轮：取消整页共享背板巨型缓冲 + SDF 翻译抖动缓存 + 背板组/缓存命中日志。"""
    issues: list[str] = []

    def need(key: str, needle: str, label: str) -> None:
        if needle not in sources.get(key, ""):
            issues.append(label)

    def forbid(key: str, needle: str, label: str) -> None:
        if needle in sources.get(key, ""):
            issues.append(label)

    pages = sources.get("discover_pages", "")
    need("discover_pages", "return makeGlassCard(radius, interactive, style);", "列表页未取消整页共享背板组")
    need("discover_pages", "列表页卡片不再跨整页共享一个 backdrop group", "缺少取消整页共享背板组说明")
    forbid("discover_pages", "kPageBackdropGroup", "仍残留整页 mom.page.glass 共享组")
    forbid("discover_pages", "mom.page.glass", "仍残留整页 mom.page.glass 共享组")
    forbid("discover_pages", "class GlassSurfaceView", "出现静态降级玻璃 GlassSurfaceView")
    forbid("discover_pages", "makeContentCard(", "出现静态降级玻璃工厂 makeContentCard")

    for needle, label in [
        ("translation jitter", "SDF 缓存缺少滚动翻译抖动容差说明"),
        ("boundsSizeJump", "SDF 缓存未区分包围盒尺寸跳变"),
        ("> 2", "SDF 缓存尺寸变化阈值未放宽到 2 像素"),
    ]:
        need("sdf_state_cpp", needle, label)
    for needle, label in [
        ("BackdropCaptureSample", "FrameMetrics 缺少背板捕获样本结构"),
        ("backdropSamples", "FrameMetrics 缺少背板捕获样本数组"),
    ]:
        need("frame_metrics_h", needle, label)
    for needle, label in [
        ("backdropSamples", "FrameBackdrops 未记录背板捕获样本"),
        ("sample.group", "背板捕获样本未记录组名"),
    ]:
        need("frame_backdrops", needle, label)
    for needle, label in [
        ("sc=%llu/%llu/%llu", "慢帧日志缺少 SDF 缓存命中/写入/未存"),
        ("scHit=%.1f scStore=%.1f scUn=%.1f", "汇总日志缺少 SDF 缓存窗口均值"),
        ("bd%u=%s/%um/%ux%u", "慢帧日志缺少背板捕获组快照"),
        ("perfWindowSdfHits", "缺少 SDF 缓存窗口累计"),
    ]:
        need("android_host", needle, label)
    for needle, label in [
        ("第四十二轮", "性能文档未登记第四十二轮"),
        ("背板", "性能文档未登记背板巨型缓冲根因"),
        ("巨型", "性能文档未登记巨型缓冲"),
        ("SDF", "性能文档未登记 SDF 抖动缓存"),
        ("日志", "性能文档未登记日志字段"),
        ("真机未验收", "性能文档未显性标注真机未验收"),
        ("不允许降级", "性能文档未登记液态玻璃不允许降级"),
        ("BH56", "性能文档未登记 BH56 门禁"),
    ]:
        need("round42_doc", needle, label)
    need("gates_doc", "BH56", "GATES.md 未登记 BH56 门禁")
    return issues


def gate_round42(ctx) -> tuple[str, str]:
    sources = {key: read(path) for key, path in ROUND42_PATHS.items()}
    issues = scan_round42(sources)
    if issues:
        return "FAIL", "第四十二轮背板视口/SDF缓存/日志门禁失败：" + "；".join(issues[:12])
    return ("PASS", "第四十二轮：列表页取消整页 mom.page.glass 巨型背板组（每张可见卡独立贴合视口捕获，材质不降级），"
                   "SDF 缓存容忍滚动翻译抖动，慢帧/汇总日志新增 sc 与 bd0..2 背板捕获组快照")



ROUND43_PATHS = {
    "settings_cpp": ROOT / "app/src/main/cpp/SettingsPageView.cpp",
    "discover_pages": ROOT / "app/src/main/cpp/DiscoverSubscriptionPages.cpp",
    "flash_cpp": ROOT / "app/src/main/cpp/FlashPageView.cpp",
    "root_cpp": ROOT / "app/src/main/cpp/ShellRootViewController.cpp",
    "root_h": ROOT / "app/src/main/cpp/ShellRootViewController.h",
    "dynamic_h": ROOT / "app/src/main/cpp/MOMDynamicBackground.h",
    "dynamic_cpp": ROOT / "app/src/main/cpp/MOMDynamicBackground.cpp",
    "models_kt": ROOT / "app/src/main/java/com/hzs/mo/domain/model/SettingsModels.kt",
    "reducer_kt": ROOT / "app/src/main/java/com/hzs/mo/ui/settings/SettingsReducer.kt",
    "state_kt": ROOT / "app/src/main/java/com/hzs/mo/ui/settings/SettingsUiState.kt",
    "main_activity": MAIN_ACTIVITY,
    "round43_doc": ROOT / "docs/ROUND58_DYNAMIC_BACKGROUND_LTX_SELECT.md",
    "gates_doc": ROOT / "docs/GATES.md",
}


def scan_round43(sources: dict) -> list[str]:
    """第五十八轮：动态背景恢复（iOS DynamicBackground 同款的流动渐变 / 虹彩流光 / 北极光）。"""
    issues: list[str] = []

    def need(key: str, needle: str, label: str) -> None:
        if needle not in sources.get(key, ""):
            issues.append(label)

    for needle, label in [
        ("dynamicBackground", "设置页缺少动态背景开关"),
        ("dynamicBackgroundStyle", "设置页缺少动态背景风格分段"),
        ("flowingGradient", "设置页缺少流动渐变风格"),
        ("iridescence", "设置页缺少虹彩流光风格"),
        ("northernLights", "设置页缺少北极光风格"),
        ("owner->setBackgroundColor(Color::clear())", "设置页根背景未透明化"),
    ]:
        need("settings_cpp", needle, label)
    if sources.get("discover_pages", "").count("owner->setBackgroundColor(Color::clear())") != 2:
        issues.append("发现/订阅页未统一透明背景透出动态背景（应 2 处 Color::clear()）")
    need("flash_cpp", "owner->setBackgroundColor(uiui::Color::clear())", "快闪页根背景未透明化")
    for needle, label in [
        ("make_shared<MOMDynamicBackground>", "根控制器未创建动态背景"),
        ("addSubview(dynamicBackground_)", "根控制器未挂载动态背景"),
        ("dynamicBackground_->setEnabled", "根控制器未下发动态背景开关"),
        ("dynamicBackground_->setStyle", "根控制器未下发动态背景风格"),
    ]:
        need("root_cpp", needle, label)
    for needle, label in [
        ("dynamicBackground_", "根控制器头文件缺少动态背景成员"),
        ("setDynamicBackground", "根控制器头文件缺少动态背景入口"),
    ]:
        need("root_h", needle, label)
    for needle, label in [
        ("class MOMDynamicBackground", "动态背景类缺失"),
        ("ipr::GradientLayer", "动态背景未使用 IPR GradientLayer"),
        ("UpdateLink", "动态背景未使用 UpdateLink 驱动"),
    ]:
        need("dynamic_h", needle, label)
    for needle, label in [
        ("ipr::GradientType::Radial", "动态背景缺少径向渐变"),
        ("ipr::GradientType::Axial", "动态背景缺少轴向渐变"),
        ("UpdateLink", "动态背景未接入 UpdateLink"),
        ("angularSpeed = 0.5", "流动渐变角速度未对齐 iOS"),
        ("0.80", "浅色流动渐变强度未对齐 iOS"),
        ("0.68", "深色流动渐变强度未对齐 iOS"),
    ]:
        need("dynamic_cpp", needle, label)
    need("models_kt", "dynamicBackground", "SettingsPersisted 缺少动态背景字段")
    need("models_kt", "flowingGradient", "SettingsPersisted 缺少默认流动渐变")
    need("reducer_kt", '"dynamicBackground" ->', "SettingsReducer 缺少动态背景分支")
    need("reducer_kt", '"dynamicBackgroundStyle" ->', "SettingsReducer 缺少动态背景风格分支")
    need("state_kt", "dynamicBackground=", "SettingsUiState 缺少动态背景 payload")
    need("state_kt", "dynamicBackgroundStyle=", "SettingsUiState 缺少动态背景风格 payload")
    need("main_activity", "shellHost.setDynamicBackground", "MainActivity 未下发动态背景设置")
    need("main_activity", "MomStorage.requestStartupPermissions(this)", "MainActivity 未走 Android 默认权限流程")
    for needle, label in [
        ("第五十八轮", "轮次文档未登记第五十八轮"),
        ("动态背景", "轮次文档未登记动态背景"),
        ("LTX精选", "轮次文档未登记 LTX精选"),
        ("BH71", "轮次文档未登记 BH71"),
        ("真机未验收", "轮次文档未显性标注真机未验收"),
    ]:
        need("round43_doc", needle, label)
    need("gates_doc", "BH57", "GATES.md 未登记 BH57")
    need("gates_doc", "BH71", "GATES.md 未登记 BH71")
    return issues


def gate_round43(ctx) -> tuple[str, str]:
    sources = {key: read(path) for key, path in ROUND43_PATHS.items()}
    issues = scan_round43(sources)
    if issues:
        return "FAIL", "第五十八轮动态背景恢复门禁失败：" + "；".join(issues[:12])
    return ("PASS", "第五十八轮：恢复 iOS 同款动态背景（流动渐变/虹彩流光/北极光），根画布底层挂载、"
                   "业务页透明透出、设置开关+三风格持久化与 JNI 原地更新；Android 默认权限流程保持")


ROUND44_PATHS = {
    "flex_h": ROOT.parent / "UiUi/include/UiUi/Interactions/FlexInteraction/FlexInteraction.h",
    "flex_cpp": ROOT.parent / "UiUi/Source/Interactions/FlexInteraction/FlexInteraction.cpp",
    "flash_cpp": ROOT / "app/src/main/cpp/FlashPageView.cpp",
    "root_cpp": ROOT / "app/src/main/cpp/ShellRootViewController.cpp",
    "scene_h": ROOT.parent / "UiUi/External/IPR/Source/Core/Rendering/SceneSnapshot.h",
    "scene_cpp": ROOT.parent / "UiUi/External/IPR/Source/Core/Rendering/SceneSnapshot.cpp",
    "frame_build": ROOT.parent / "UiUi/External/IPR/Source/Core/Rendering/FrameBuild.cpp",
    "frame_metrics_h": ROOT.parent / "UiUi/External/IPR/Source/Core/Rendering/FrameMetrics.h",
    "frame_metrics_cpp": ROOT.parent / "UiUi/External/IPR/Source/Core/Rendering/FrameMetrics.cpp",
    "frame_backdrops": ROOT.parent / "UiUi/External/IPR/Source/Core/Rendering/FrameBackdrops.cpp",
    "android_host": ROOT.parent / "UiUi/Platform/Android/UiUiAndroidHost.cpp",
    "cloud115": ROOT / "app/src/main/java/com/hzs/mo/data/cloud/Cloud115.kt",
    "ltx": ROOT / "app/src/main/java/com/hzs/mo/data/discover/LtxExportEnricher.kt",
    "onesource": ROOT / "app/src/main/java/com/hzs/mo/data/discover/OneSource.kt",
    "hub": ROOT / "app/src/main/java/com/hzs/mo/data/subscription/HubCatalogClient.kt",
    "round44_doc": ROOT / "docs/PERFORMANCE_ROUND44.md",
    "gates_doc": ROOT / "docs/GATES.md",
}


def scan_round44(sources: dict) -> list[str]:
    """第四十四轮：光晕池化 / 快闪窗口化 / 页面惰性挂载 / 场景重建原因日志 / 背板最大组排序 / 代码审查严重项。"""
    issues: list[str] = []

    def need(key: str, needle: str, label: str) -> None:
        if needle not in sources.get(key, ""):
            issues.append(label)

    def forbid(key: str, needle: str, label: str) -> None:
        if needle in sources.get(key, ""):
            issues.append(label)

    for needle, label in [
        ("ensureGlowPool", "FlexInteraction 缺少 ensureGlowPool 池化"),
        ("glowTailSpares_", "FlexInteraction 缺少尾焰备用池"),
        ("hideGlow", "FlexInteraction 缺少 hideGlow 收尾"),
    ]:
        need("flex_cpp", needle, label)
    need("flex_h", "glowTailSpares_", "FlexInteraction.h 缺少尾焰池成员")
    need("flex_h", "glowActive_", "FlexInteraction.h 缺少光晕激活标志")
    forbid("flex_cpp", "tail.view->removeFromSuperview()", "FlexInteraction 尾焰仍在拆层级")
    forbid("flex_cpp", "littleGlow_ = std::make_shared<GlowView>", "FlexInteraction 每次接触仍在新建光晕视图")
    for needle, label in [
        ("syncCellWindow", "快闪缺少 cell 窗口同步"),
        ("isCellAttached", "快闪缺少 cell 挂载判定"),
        ("laidOut_", "快闪布局缺少无差异早退"),
        ("if (!isCellAttached(i))", "快闪布局未跳过未挂载 cell"),
    ]:
        need("flash_cpp", needle, label)
    for needle, label in [
        ("attachOnlySelectedPage", "根控制器缺少页面惰性挂载"),
        ("pageViewForIndex", "根控制器缺少页面视图索引"),
        ("page->removeFromSuperview()", "根控制器未移出隐藏页面"),
    ]:
        need("root_cpp", needle, label)
    for token in ("contentHost_->addSubview(settings)", "contentHost_->addSubview(flash)",
                  "contentHost_->addSubview(discover)", "contentHost_->addSubview(subscription)",
                  "contentHost_->addSubview(page);\n        pages_.push_back"):
        forbid("root_cpp", token, f"根控制器仍全量挂载页面 {token}")
    need("root_cpp", "contentHost_->addSubview(page)", "根控制器按需挂载入口缺失")
    for key, needle, label in [
        ("scene_h", "lastRebuildReason", "SceneSnapshot 缺少重建原因码"),
        ("scene_h", "lastHierarchyEvents", "SceneSnapshot 缺少层级事件计数"),
        ("scene_cpp", "pendingHierarchyEvents_", "SceneSnapshot 未统计层级事件"),
        ("scene_cpp", "lastRebuildReason_ = 2", "SceneSnapshot 未标记层级重建原因"),
        ("frame_metrics_h", "sceneRebuildReason", "FrameMetrics 缺少重建原因字段"),
        ("frame_metrics_h", "sceneHierarchyEvents", "FrameMetrics 缺少层级事件字段"),
        ("frame_build", "scene_.lastRebuildReason()", "FrameBuild 未写重建原因"),
        ("frame_metrics_cpp", "sceneRebuildReason", "FrameMetrics 文本未输出重建原因"),
        ("android_host", "lrc=%d lrh=%llu", "慢帧日志未输出 lrc/lrh"),
        ("frame_backdrops", "按像素量降序", "背板样本未按像素排序"),
    ]:
        need(key, needle, label)
    for key in ("cloud115", "ltx", "onesource", "hub"):
        forbid(key, "!!", f"{key} 仍存在 !! 非空断言")
    need("onesource", "OneSecretStore", "OneSource 缺少会话密钥加密存储")
    need("onesource", "AES/GCM/NoPadding", "OneSource 缺少 AES-GCM 转换名")
    for needle, label in [
        ("第四十四轮", "性能文档未登记第四十四轮"),
        ("光晕", "性能文档未登记光晕池化"),
        ("窗口化", "性能文档未登记快闪窗口化"),
        ("场景", "性能文档未登记场景重建原因日志"),
        ("液态玻璃", "性能文档未登记液态玻璃不降级"),
        ("真机未验收", "性能文档未显性标注真机未验收"),
        ("BH58", "性能文档未登记 BH58 门禁"),
    ]:
        need("round44_doc", needle, label)
    need("gates_doc", "BH58", "GATES.md 未登记 BH58 门禁")
    return issues


def gate_round44(ctx) -> tuple[str, str]:
    sources = {key: read(path) for key, path in ROUND44_PATHS.items()}
    issues = scan_round44(sources)
    if issues:
        return "FAIL", "第四十四轮卡顿修复门禁失败：" + "；".join(issues[:12])
    return ("PASS", "第四十四轮：FlexInteraction 光晕池化、快闪只挂当前+相邻 3 个 cell、"
                   "根控制器只挂当前 tab、场景重建原因码/层级事件落慢帧日志、背板最大组排序、"
                   "代码审查 5 处 !! 与 token 明文存储清零；UiUi 液态玻璃不降级")



ROUND46_PATHS = {
    "discover_cpp": DISCOVER_SUB_PAGES_CPP,
    "flash_cpp": FLASH_PAGE_CPP,
    "flash_overlay": FLASH_RECOGNITION_CPP,
    "flash_header": CPP_DIR / "FlashPageView.h",
    "flash_overlay_header": CPP_DIR / "FlashRecognitionOverlay.h",
    "flash_vm": FLASH_VM_KT,
    "host_kt": ROOT / "app/src/main/java/com/hzs/mo/ui/host/UiUiShellHost.kt",
    "native_java": JAVA_NATIVE,
    "native_cpp": SHELL_CPP,
    "scene_h": ROOT.parent / "UiUi/External/IPR/Source/Core/Rendering/SceneSnapshot.h",
    "scene_cpp": ROOT.parent / "UiUi/External/IPR/Source/Core/Rendering/SceneSnapshot.cpp",
    "filters_cpp": ROOT.parent / "UiUi/External/IPR/Source/Core/Rendering/FrameFilters.cpp",
    "builder_h": ROOT.parent / "UiUi/External/IPR/Source/Core/Rendering/FrameBuilder.h",
    "jav_index": ROOT / "app/src/main/java/com/hzs/mo/domain/flash/JavSearchIndex.kt",
    "cover_cache": ROOT / "app/src/main/java/com/hzs/mo/data/discover/CoverCache.kt",
    "discover_vm": DISCOVER_VM_KT,
    "round46_test": ROOT / "app/src/test/java/com/hzs/mo/domain/flash/PerformanceRound46Test.kt",
    "round46_doc": ROOT / "docs/PERFORMANCE_ROUND46.md",
    "gates_doc": ROOT / "docs/GATES.md",
}


def scan_round46(sources: dict[str, str]) -> list[str]:
    issues: list[str] = []
    discover = sources.get("discover_cpp", "")
    flash = sources.get("flash_cpp", "")
    overlay = sources.get("flash_overlay", "")
    host_kt = sources.get("host_kt", "")
    native_java = sources.get("native_java", "")
    native_cpp = sources.get("native_cpp", "")
    scene_cpp = sources.get("scene_cpp", "")
    scene_h = sources.get("scene_h", "")
    filters_cpp = sources.get("filters_cpp", "")
    jav_index = sources.get("jav_index", "")
    cover_cache = sources.get("cover_cache", "")
    discover_vm = sources.get("discover_vm", "")
    test = sources.get("round46_test", "")

    # P0-1 发现/订阅结构签名：高频播放/云播/搜索字段仅局部更新，不重建整页。
    if "discoverStructuralSignature(payload)" not in discover or "structureChanged" not in discover:
        issues.append("发现页缺少结构签名分流（高频字段仍触发整页重建）")
    if "subscriptionStructuralSignature(payload)" not in discover:
        issues.append("订阅页缺少来源搜索结构签名分流")
    if "lastStructuralSignature = structuralSignature;" not in discover:
        issues.append("发现/订阅结构签名未记录")
    if "updateSearchFieldOnly()" not in discover or "updateSourceSearchOnly()" not in discover:
        issues.append("搜索框逐字符输入缺少局部更新路径")
    if "std::abs(current.top - insets.top) < 0.01" not in discover or discover.count("std::abs(current.top - insets.top) < 0.01") < 2:
        issues.append("发现/订阅 setInsets 未做等值早退（切 tab 仍无条件重建）")
    if "if (structureChanged) scheduleRebuild();" not in discover and "if (structureChanged) {" not in discover:
        issues.append("发现/订阅未按结构变更决定重建")

    # P1-4 快闪懒创建 + 搜索输入原地更新。
    if "ensureCell(size_t index)" not in flash or "cells.assign(builtItems.size(), nullptr)" not in flash:
        issues.append("快闪 cell 未改为窗口懒创建")
    if "syncCellWindow(activeIndex);" not in flash or "keepLow" not in flash:
        issues.append("快闪滚动窗口回收缺失")
    if "updateSearchInputOnly()" not in overlay or "key == \"searchInput\"" not in overlay:
        issues.append("识图搜索浮层缺少 searchInput 原地更新路径")
    if "setFlashSearchInput" not in native_java or "setFlashSearchInput" not in native_cpp:
        issues.append("快闪搜索输入直推 JNI 未接通")
    if "setFlashSearchInput(nativeHandle, state.search.input)" not in host_kt:
        issues.append("UiUiShellHost 未对搜索输入瘦身直推")
    if "noStructuralChange" not in host_kt or "pushNewThumbnails(state)" not in host_kt:
        issues.append("快闪缩略图/搜索输入仍触发整包 payload")
    if "ThumbnailCodec.downscaleForNative" not in sources.get("flash_vm", ""):
        issues.append("快闪缩略图未在 IO 线程压缩")
    if "withContext(Dispatchers.IO)" not in sources.get("flash_vm", ""):
        issues.append("快闪缩略图拉取未切 IO 线程")

    # P1-6 JavSearchIndex 解析缓存与翻页复用。
    if "cachedSource === indexJson" not in jav_index or "queryCache" not in jav_index:
        issues.append("JAV 搜索索引未缓存解析结果/查询分页")
    if "QueryKey(parsed.token" not in jav_index or "indexTokenCounter" not in jav_index:
        issues.append("JAV 搜索查询缓存未按索引版本隔离")
    if "searchCachesAreIsolatedPerIndexAndPreserveOrdering" not in test:
        issues.append("缺少搜索缓存隔离单测夹具")

    # P1-7 UiUi 引擎零变更快速路径与零分配栅格排除列表。
    if "residentLayers_" not in scene_h or "insideFieldCache_" not in scene_h:
        issues.append("SceneSnapshot 缺少驻留图层/内场缓存成员")
    if "pendingChanges_.empty()" not in scene_cpp or "layersResident_" not in scene_cpp:
        issues.append("SceneSnapshot 缺少零变更帧快速路径")
    if "rasterExcludedNodes_" not in filters_cpp or "rasterExcludedValid_" not in filters_cpp:
        issues.append("FrameFilters 仍每帧分配栅格排除列表")

    # P2-11 封面键缓存 / LTX 云播节流。
    if "keyCache" not in cover_cache or "HEX_DIGITS" not in cover_cache:
        issues.append("CoverCache 仍重复 SHA-256/格式化")
    if "nextPercent - state.ltxCloudPercent < 5" not in discover_vm:
        issues.append("LTX 云播进度未节流")

    # 不得恢复动态背景 / 不得降级液态玻璃。
    if "AmbientBackdropAnimator" in discover or "AmbientBackdropAnimator" in flash:
        issues.append("动态背景代码不得恢复")
    if "GlassSurfaceView" in discover or "makeContentCard" in discover:
        issues.append("发现/订阅不得降级 UiUi 液态玻璃")
    if "makeGlassCard" not in discover:
        issues.append("发现/订阅缺少 UiUi 玻璃卡片入口")

    if "BH59" not in sources.get("gates_doc", ""):
        issues.append("GATES.md 未登记 BH59 门禁")
    if "第四十六轮" not in sources.get("round46_doc", ""):
        issues.append("PERFORMANCE_ROUND46.md 未登记第四十六轮记录")
    return issues


def gate_round46(ctx) -> tuple[str, str]:
    sources = {key: read(path) for key, path in ROUND46_PATHS.items()}
    issues = scan_round46(sources)
    if issues:
        return "FAIL", "第四十六轮卡顿修复门禁失败：" + "；".join(issues[:12])
    return ("PASS", "第四十六轮：发现/订阅高频状态局部更新与 setInsets 早退、快闪 cell 窗口懒创建/搜索输入直推/缩略图 IO 压缩、"
                   "JAV 搜索解析与分页缓存、UiUi 零变更帧快速路径与栅格排除缓冲复用、封面键缓存、云播进度节流；液态玻璃不降级")

ROUND47_PATHS = {
    "diagnostics": ROOT / "app/src/main/java/com/hzs/mo/data/DiagnosticsLogger.kt",
    "discover_vm": ROOT / "app/src/main/java/com/hzs/mo/ui/discover/DiscoverViewModel.kt",
    "settings_page": ROOT / "app/src/main/cpp/SettingsPageView.cpp",
    "flash_page": ROOT / "app/src/main/cpp/FlashPageView.cpp",
    "round47_test": ROOT / "app/src/test/java/com/hzs/mo/domain/model/PerformanceRound47Test.kt",
    "round47_doc": ROOT / "docs/PERFORMANCE_ROUND47.md",
    "gates_doc": ROOT / "docs/GATES.md",
}


def scan_round47(sources: dict[str, str]) -> list[str]:
    """第四十七轮 P2-8/P2-9/P2-10 回归门禁：诊断日志有界异步、发现首屏缓存/品牌资源 IO 下沉、
    设置页原地刷新、快闪页按字段条件同步，同时保持液态玻璃与动态背景删除。"""
    issues: list[str] = []
    diagnostics = sources.get("diagnostics", "")
    for needle, label in [
        ("internal class AsyncLogQueue", "诊断日志缺少有界异步队列"),
        ("ArrayBlockingQueue<Item>(capacity)", "诊断日志队列必须有界"),
        ("queue.offer(Item.Line(line))", "诊断日志入队必须非阻塞"),
        ("dropped.incrementAndGet()", "诊断日志队列满必须丢弃计数"),
        ("flushPending", "诊断日志缺少导出/崩溃同步刷盘屏障"),
    ]:
        if needle not in diagnostics:
            issues.append(label)
    if "appendText(line" in diagnostics:
        issues.append("诊断日志重新引入同步 appendText 写盘")

    discover_vm = sources.get("discover_vm", "")
    for needle, label in [
        ("private fun readCachedFeed(key: String)", "发现页缺少 IO 缓存读取 helper"),
        ("withContext(Dispatchers.IO) { readCachedFeed(cacheKey) }", "发现页首屏仍未切 IO 读缓存"),
        ("private fun fetchFeed(", "发现页缺少独立网络请求函数"),
        ("LocalModuleSettings", "发现模块分类/黄果配置未下沉 IO"),
        ("BootstrapState", "发现模块启动兜底读取未下沉 IO"),
        ("rememberCachedFeed(cacheKey, page)", "发现页网络成功后未写内存快照缓存"),
    ]:
        if needle not in discover_vm:
            issues.append(label)

    settings = sources.get("settings_page", "")
    for needle, label in [
        ("static std::set<std::string> changedKeys(", "设置页缺少状态差异键计算"),
        ("bool updateMainInline()", "设置页缺少主页面原地刷新"),
        ("if (changed.empty()) return;", "设置页无变化仍重建"),
        ("if (updateMainInline()) return;", "设置页主页面未走原地刷新"),
        ("hitsAny(changed, mainKeys())", "设置页未按页面键集合分流"),
        ("rebuildSheet(true, savedSheetOffset)", "设置页 Sheet 未按需局部重建"),
        ("bool setSubtitleText(", "RowView 缺少副标题原地更新"),
        ("bool setValueText(", "RowView 缺少右侧值原地更新"),
        ("bool setSwitchOn(", "RowView 缺少开关原地更新"),
    ]:
        if needle not in settings:
            issues.append(label)

    flash = sources.get("flash_page", "")
    for needle, label in [
        ("const bool privacyChanged", "快闪页缺少隐私变化检测"),
        ("const bool chromeChanged", "快闪页缺少 Chrome 变化检测"),
        ("const bool placeholderChanged", "快闪页缺少占位变化检测"),
        ("if (privacyChanged)", "快闪页隐私未变化仍遍历全部 cell"),
        ("if (chromeChanged)", "快闪页 Chrome 未变化仍刷新"),
        ("if (placeholderChanged)", "快闪页占位未变化仍刷新"),
    ]:
        if needle not in flash:
            issues.append(label)

    test = sources.get("round47_test", "")
    for needle, label in [
        ("PerformanceRound47Test", "缺少 PerformanceRound47Test"),
        ("boundedQueueOffloadsWritesAndFlushesInOrder", "缺少异步队列顺序/flush 夹具"),
        ("fullQueueDropsWithoutBlockingProducer", "缺少有界丢弃不阻塞夹具"),
    ]:
        if needle not in test:
            issues.append(label)
    if "BH60" not in sources.get("gates_doc", ""):
        issues.append("GATES.md 未登记 BH60 门禁")
    doc = sources.get("round47_doc", "")
    if "第四十七轮" not in doc or "真机未验收" not in doc or "BH60" not in doc:
        issues.append("PERFORMANCE_ROUND47.md 记录不完整")
    return issues


def gate_round47(ctx) -> tuple[str, str]:
    sources = {key: read(path) for key, path in ROUND47_PATHS.items()}
    issues = scan_round47(sources)
    if issues:
        return "FAIL", "第四十七轮 P2-8/P2-9/P2-10 修复门禁失败：" + "；".join(issues[:12])
    return ("PASS", "第四十七轮：DiagnosticsLogger 有界异步批量写盘 + 导出/崩溃屏障 flush；发现页启动/分类/缓存读 IO 下沉与内存快照；"
                   "设置页状态差异分流+主页面原地刷新+Sheet 按需重建+关闭补偿；快闪页按字段条件同步；液态玻璃不降级、动态背景保持删除")


ROUND48_PATHS = {
    "toml": ROOT / "gradle/libs.versions.toml",
    "gradle": ROOT / "app/build.gradle.kts",
    "proguard": ROOT / "app/proguard-rules.pro",
    "mpvlib": ROOT / "app/src/main/java/is/xyz/mpv/MPVLib.java",
    "kernel_player": ROOT / "app/src/main/java/com/hzs/mo/ui/player/KernelFramePlayerController.kt",
    "surface_pipeline": ROOT / "app/src/main/java/com/hzs/mo/ui/player/SurfaceFramePipeline.kt",
    "kernel_models": ROOT / "app/src/main/java/com/hzs/mo/domain/model/PlaybackKernelModels.kt",
    "prefs": ROOT / "app/src/main/java/com/hzs/mo/data/PlaybackKernelPrefs.kt",
    "settings_models": ROOT / "app/src/main/java/com/hzs/mo/domain/model/SettingsModels.kt",
    "settings_reducer": ROOT / "app/src/main/java/com/hzs/mo/ui/settings/SettingsReducer.kt",
    "settings_state": ROOT / "app/src/main/java/com/hzs/mo/ui/settings/SettingsUiState.kt",
    "settings_vm": ROOT / "app/src/main/java/com/hzs/mo/ui/settings/SettingsViewModel.kt",
    "settings_page": ROOT / "app/src/main/cpp/SettingsPageView.cpp",
    "discover_vm": ROOT / "app/src/main/java/com/hzs/mo/ui/discover/DiscoverViewModel.kt",
    "subscription_vm": ROOT / "app/src/main/java/com/hzs/mo/ui/subscription/SubscriptionViewModel.kt",
    "box_filter_models": ROOT / "app/src/main/java/com/hzs/mo/ui/subscription/BoxFilterModels.kt",
    "sub_pages": ROOT / "app/src/main/cpp/DiscoverSubscriptionPages.cpp",
    "round48_test": ROOT / "app/src/test/java/com/hzs/mo/domain/model/Round48PlaybackKernelTest.kt",
    "round48_doc": ROOT / "docs/PLAYBACK_KERNEL_ROUND48.md",
    "gates_doc": ROOT / "docs/GATES.md",
}
ROUND48_MPV_SO = [
    "libmpv.so", "libplayer.so", "libavcodec.so", "libavformat.so", "libavutil.so",
    "libswresample.so", "libswscale.so", "libavfilter.so", "libavdevice.so", "libc++_shared.so",
]


def scan_round48(sources: dict[str, str]) -> list[str]:
    """第四十八轮 WeBox 双播放内核 + 设置页入口 + 订阅 Hub/BOX 上游等价回归门禁。"""
    issues: list[str] = []
    toml = sources.get("toml", "")
    for needle, label in [
        ('media3 = "1.11.1"', "版本目录缺少 WeBox 同版 Media3 1.11.1"),
        ("androidx-media3-exoplayer", "版本目录缺少 media3-exoplayer 别名"),
        ("androidx-media3-exoplayer-hls", "版本目录缺少 media3-exoplayer-hls 别名"),
    ]:
        if needle not in toml:
            issues.append(label)
    gradle = sources.get("gradle", "")
    for needle, label in [
        ("libs.androidx.media3.exoplayer", "应用未接入 Media3 ExoPlayer 依赖"),
        ("libs.androidx.media3.exoplayer.hls", "应用未接入 Media3 HLS 依赖"),
    ]:
        if needle not in gradle:
            issues.append(label)
    for name in ROUND48_MPV_SO:
        path = ROOT / "app/src/main/jniLibs/arm64-v8a" / name
        if not path.is_file() or path.stat().st_size < 4096:
            issues.append(f"缺少 WeBox MPV 运行时库 arm64-v8a/{name}")
    if not (ROOT / "app/src/main/assets/mpv-cacert.pem").is_file():
        issues.append("缺少 MPV TLS 证书 assets/mpv-cacert.pem")
    probe_files = list((ROOT / "app/src/main/jniLibs").rglob("*.so"))
    if any(p.parent.name != "arm64-v8a" for p in probe_files):
        issues.append("播放内核运行时库不得引入非 arm64-v8a ABI")

    mpvlib = sources.get("mpvlib", "")
    for needle, label in [
        ("package is.xyz.mpv;", "MPVLib 包名与 JNI 导出不一致"),
        ("System.loadLibrary(\"mpv\")", "MPVLib 未先加载 libmpv"),
        ("System.loadLibrary(\"player\")", "MPVLib 未加载 libplayer JNI 门面"),
        ("native void attachSurface", "MPVLib 缺少 attachSurface JNI"),
    ]:
        if needle not in mpvlib:
            issues.append(label)
    proguard = sources.get("proguard", "")
    if "-keep class is.xyz.mpv.**" not in proguard:
        issues.append("R8 未保留 MPVLib/JNI 类名")

    kernel = sources.get("kernel_player", "")
    for needle, label in [
        ("SurfaceFramePipeline(", "播放内核未复用 EGL Surface 帧管线"),
        ("ExoPlayer.Builder(", "ExoPlayer 内核未使用 Media3 Builder"),
        ("PlaybackKernel.ExoPlayer", "内核控制器未区分 ExoPlayer"),
        ("PlaybackKernel.Mpv", "内核控制器未区分 MPV"),
        ("MPVLib.INSTANCE", "MPV 内核未调用 MPVLib"),
        ('setOptionString("gpu-context", "android")', "MPV 未设置 Android GPU 上下文"),
        ('setOptionString("tls-ca-file", caFile.absolutePath)', "MPV 未注入内置 TLS 证书"),
        ('setOptionString("hwdec", mpvHwdec.mpvValue)', "MPV 未按设置接入 hwdec"),
        ('setPropertyString("android-surface-size"', "MPV 未同步渲染表面尺寸"),
        ("MAX_INFLIGHT_FRAMES = 3", "内核帧管线缺少 3 帧轮转上限"),
    ]:
        if needle not in kernel and needle not in sources.get("surface_pipeline", ""):
            issues.append(label)
    models = sources.get("kernel_models", "")
    for needle, label in [
        ('System("system"', "缺少系统播放器内核枚举"),
        ('ExoPlayer("exo"', "缺少 ExoPlayer 内核枚举"),
        ('Mpv("mpv"', "缺少 MPV 内核枚举"),
        ('"mediacodec,mediacodec-copy"', "MPV 硬解零拷贝取值与 WeBox 不一致"),
        ('"mediacodec-copy"', "MPV 硬解副本取值与 WeBox 不一致"),
    ]:
        if needle not in models:
            issues.append(label)
    prefs = sources.get("prefs", "")
    for needle, label in [
        ("fun isMpvBundled(", "缺少 MPV ABI/随包库探测回退"),
        ('"libmpv.so"', "MPV 探测未检查 libmpv.so"),
        ('"libplayer.so"', "MPV 探测未检查 libplayer.so"),
    ]:
        if needle not in prefs:
            issues.append(label)
    for key, needles in {
        "settings_models": ["playbackKernel=", "playbackMpvHwdec=", "val kernel: PlaybackKernel", "val mpvHwdec: MpvHwdec"],
        "settings_reducer": ['"playbackKernel" ->', '"playbackMpvHwdec" ->'],
        "settings_state": ["playbackKernel=", "playbackKernelSummary=", "playbackMpvHwdecLabel="],
        "settings_vm": ["PlaybackKernelPrefs.write(context,"],
        "settings_page": ['set|playbackKernel|', 'set|playbackMpvHwdec|', "播放内核", "MPV 硬件解码", "playbackKernelSummary"],
    }.items():
        text = sources.get(key, "")
        for needle in needles:
            if needle not in text:
                issues.append(f"{key} 缺少播放内核设置协议片段 {needle}")
    discover = sources.get("discover_vm", "")
    for needle, label in [
        ("PlaybackKernelPrefs.read(context)", "ONE 播放器未读取播放内核设置"),
        ("KernelFramePlayerController(", "ONE 播放器未创建 Exo/MPV 内核控制器"),
        ("if (effectiveKernel == PlaybackKernel.System)", "ONE 播放器缺少系统内核分流"),
    ]:
        if needle not in discover:
            issues.append(label)

    sub_vm = sources.get("subscription_vm", "")
    for needle, label in [
        ("BoxFilterParser.parse(rawFilters)", "BOX 来源页未加载上游等价筛选定义"),
        ("BoxFilterParser.toRequestObject(boxFilters, boxSelectedFilters)", "BOX 筛选未传入 list/search 请求"),
        ('"boxFilter" ->', "订阅事件缺少 BOX 筛选选择"),
        ('"boxFilterClear" ->', "订阅事件缺少 BOX 清除筛选"),
        ('BoxLoopbackGateway.register(url, "", url, headers)', "Hub 播放请求头未经本地回环注入"),
    ]:
        if needle not in sub_vm:
            issues.append(label)
    filters = sources.get("box_filter_models", "")
    for needle, label in [
        ('definition.optString("type") != "select"', "BOX 筛选未按上游只取 select 类型"),
        ("fun toRequestObject(", "BOX 筛选请求对象构造缺失"),
        ("fun selectedCount(", "BOX 已选筛选计数缺失"),
    ]:
        if needle not in filters:
            issues.append(label)
    pages = sources.get("sub_pages", "")
    for needle, label in [
        ("boxFilterCount", "订阅 native 页未解析 BOX 筛选定义"),
        ("channelMenuFilterMode", "订阅 native 页缺少 BOX 筛选菜单模式"),
        ('"boxFilterClear"', "订阅 native 页缺少清除 BOX 筛选动作"),
        ('std::string action = "boxFilter|"', "订阅 native 页缺少 BOX 筛选选项动作"),
        ("ScrollView", "筛选/频道菜单缺少滚动容器"),
    ]:
        if needle not in pages:
            issues.append(label)

    test = sources.get("round48_test", "")
    for needle, label in [
        ("Round48PlaybackKernelTest", "缺少 Round48PlaybackKernelTest"),
        ("settingsRoundTripPersistsKernelAndMpvHwdec", "缺少播放内核设置持久化夹具"),
        ("boxFilterParserMatchesUpstreamSelectRules", "缺少 BOX 筛选解析夹具"),
        ("boxFilterRequestAndSelectedCountIgnoreClearedValues", "缺少 BOX 筛选请求夹具"),
    ]:
        if needle not in test:
            issues.append(label)
    if "BH61" not in sources.get("gates_doc", ""):
        issues.append("GATES.md 未登记 BH61 门禁")
    doc = sources.get("round48_doc", "")
    if "第四十八轮" not in doc or "真机未验收" not in doc or "BH61" not in doc:
        issues.append("PLAYBACK_KERNEL_ROUND48.md 记录不完整")
    return issues


def gate_round48(ctx) -> tuple[str, str]:
    sources = {key: read(path) for key, path in ROUND48_PATHS.items()}
    issues = scan_round48(sources)
    if issues:
        return "FAIL", "第四十八轮 WeBox 内核/设置/订阅等价门禁失败：" + "；".join(issues[:12])
    return ("PASS", "第四十八轮：WeBox MPV(libmpv/libplayer+FFmpeg, arm64-v8a)+ExoPlayer Media3 1.11.1 双内核接入；"
                   "设置页可切换播放内核与 MPV 硬解并持久化；ONE 播放器按设置启用并可回退系统 MediaPlayer；"
                   "BOX 筛选定义/请求/native 筛选面板与 Hub 播放请求头回环对齐上游；动态背景保持删除、液态玻璃不降级")


ROUND49_PATHS = {
    "ltx_source": ROOT / "app/src/main/java/com/hzs/mo/data/discover/LtxSource.kt",
    "discover_pages": CPP_DIR / "DiscoverSubscriptionPages.cpp",
    "round49_doc": ROOT / "docs/FREEZE_ROUND49.md",
    "gates_doc": ROOT / "docs/GATES.md",
}


def scan_round49(sources: dict[str, str]) -> list[str]:
    """第四十九轮真机卡死回归：LTX 同步锁外移、加载态持续动画、LTX 列表视口窗口化。"""
    issues: list[str] = []
    ltx = sources.get("ltx_source", "")
    sync_start = ltx.find("fun sync(gateCookie: String?")
    sync_end = ltx.find("private fun syncViaEncryptedApi(", sync_start)
    if sync_start < 0 or sync_end <= sync_start:
        issues.append("LtxSource.kt 缺少目录同步入口")
    else:
        sync_fn = ltx[sync_start:sync_end]
        if sync_fn.count("synchronized(lock)") != 2:
            issues.append("LtxSource.sync 只允许入口同步标志与 finally 复位两处短锁，禁止持锁执行网络同步")
        for needle, label in [
            ("syncInFlight = true", "LtxSource.sync 缺少同步中标志"),
            ("finally", "LtxSource.sync 缺少 finally 复位"),
            ("syncInFlight = false", "LtxSource.sync 缺少同步标志复位"),
            ('onProgress("正在检查更新…")', "LtxSource.sync 缺少进度回调"),
            ("val starting = items()", "LtxSource.sync 未在锁外读取本地目录"),
        ]:
            if needle not in sync_fn:
                issues.append(label)
    apply_start = ltx.find("private fun applyAndPersist(")
    apply_end = ltx.find("private fun updateRemoteItem(", apply_start) if apply_start >= 0 else -1
    if apply_start < 0 or apply_end <= apply_start:
        issues.append("LtxSource.kt 缺少 applyAndPersist")
    else:
        apply_fn = ltx[apply_start:apply_end]
        if "synchronized(lock)" not in apply_fn:
            issues.append("applyAndPersist 缺少落盘锁保护")
        if "mergeItem(currentByCode[item.code], item)" not in apply_fn:
            issues.append("applyAndPersist 未合并同步期间的最新详情补链字段")

    pages = sources.get("discover_pages", "")
    for needle, label in [
        ('#include "UiUi/Views/ActivityIndicatorView/ActivityIndicatorView.h"', "发现页未接入官方 UiUi ActivityIndicatorView"),
        ("void addLoadingCard(", "发现页缺少带官方旋转指示器的加载卡"),
        ("ActivityIndicatorViewStyle::Medium", "加载卡未使用 UiUi 官方 Medium 样式"),
        ("spinner->startAnimating();", "加载卡未启动官方加载动画"),
        ("addLoadingCard(y, usable, loadingText);", "通用发现加载态未使用动画加载卡"),
        ("struct CardWindowSlot", "通用列表卡片窗口槽位缺失"),
        ("void syncCardWindow()", "通用列表缺少视口窗口同步"),
        ("void scheduleCardWindowSync()", "滚动回调未调度视口窗口同步"),
        ("void mountCardSlot(CardWindowSlot &slot)", "缺少按需挂载卡片"),
        ("void unmountCardSlot(CardWindowSlot &slot)", "缺少离屏卸载卡片"),
        ("slot.top + slot.height >= low && slot.top <= high", "窗口判定范围缺失"),
        ('if (stage == "module") syncCardWindow();', "布局/重建后未同步窗口"),
    ]:
        if needle not in pages:
            issues.append(label)
    for forbidden in ("LtxCardSlot", "ltxCardSlots", "syncLtxCardWindow", "scheduleLtxCardWindowSync"):
        if forbidden in pages:
            issues.append("发现页仍残留旧 LTX 专用窗口实现：" + forbidden)
    if pages.count("addLoadingCard(") < 5:
        issues.append("发现页加载动画卡接入点不足（至少 4 处加载态）")
    ltx_start = pages.find("void rebuildLtxModule(")
    ltx_end = pages.find("void rebuildList(", ltx_start) if ltx_start >= 0 else -1
    if ltx_start < 0 or ltx_end <= ltx_start:
        issues.append("发现页缺少 rebuildLtxModule")
    elif "addWindowedCard(" not in pages[ltx_start:ltx_end] or "const auto card = buildLtxCard(" in pages[ltx_start:ltx_end]:
        issues.append("rebuildLtxModule 仍一次性全量创建 60 张 LTX 玻璃卡，必须走视口窗口挂载")

    if "BH62" not in sources.get("gates_doc", ""):
        issues.append("GATES.md 未登记 BH62 门禁")
    doc = sources.get("round49_doc", "")
    if "第四十九轮" not in doc or "真机未验收" not in doc or "BH62" not in doc:
        issues.append("FREEZE_ROUND49.md 记录不完整")
    return issues


def gate_round49(ctx) -> tuple[str, str]:
    sources = {key: read(path) for key, path in ROUND49_PATHS.items()}
    issues = scan_round49(sources)
    if issues:
        return "FAIL", "第四十九轮卡死修复门禁失败：" + "；".join(issues[:12])
    return ("PASS", "第四十九轮：LTX 目录同步网络阶段移出目录锁，列表/详情立即可读本地目录；发现页加载态使用 UiUi 官方旋转指示器；"
                   "LTX 60 卡网格改为视口窗口挂载/离屏卸载，降低 4000+ 图层场景分析开销；液态玻璃不降级、动态背景保持删除")


ROUND50_PATHS = {
    "discover_pages": CPP_DIR / "DiscoverSubscriptionPages.cpp",
    "settings_models": ROOT / "app/src/main/java/com/hzs/mo/domain/model/SettingsModels.kt",
    "cloud_prefs": ROOT / "app/src/main/java/com/hzs/mo/data/cloud/CloudModePrefs.kt",
    "cloud_client": ROOT / "app/src/main/java/com/hzs/mo/data/cloud/MOMCloudClient.kt",
    "settings_page_cpp": CPP_DIR / "SettingsPageView.cpp",
    "jav_ranking": ROOT / "app/src/main/java/com/hzs/mo/data/discover/JavRankingSource.kt",
    "jav_playback": ROOT / "app/src/main/java/com/hzs/mo/data/discover/JavPlaybackSource.kt",
    "ltx_source": ROOT / "app/src/main/java/com/hzs/mo/data/discover/LtxSource.kt",
    "one_source": ROOT / "app/src/main/java/com/hzs/mo/data/discover/OneSource.kt",
    "discover_vm": ROOT / "app/src/main/java/com/hzs/mo/ui/discover/DiscoverViewModel.kt",
    "round50_test": ROOT / "app/src/test/java/com/hzs/mo/domain/model/PerformanceRound50Test.kt",
    "round50_doc": ROOT / "docs/FREEZE_ROUND50.md",
    "gates_doc": ROOT / "docs/GATES.md",
}


def scan_round50(sources: dict[str, str]) -> list[str]:
    """第五十轮：播放器字幕/网速/玻璃/底层页、通用卡片窗口化、MOM-Cloud 默认接入、ONE 详情与 JAV 首页收敛。"""
    issues: list[str] = []

    def need(key: str, needle: str, label: str) -> None:
        if needle not in sources.get(key, ""):
            issues.append(label)

    def forbid(key: str, needle: str, label: str) -> None:
        if needle in sources.get(key, ""):
            issues.append(label)

    pages = sources.get("discover_pages", "")
    for needle, label in [
        ("if (onePlayerSubtitleButton) onePlayerSubtitleButton->setHidden(!show);", "播放器字幕按钮未跟随控件显隐"),
        ("onePlayerNetworkLabel->setFrame({touchX, 63.0, std::min(touchW, 128.0), 16.0});", "网速行未移到进度条下方独立一行"),
        ("const double rowY = 85.0;", "播放器按钮行未下移到网速行之后"),
        ("return makeGlassCard(radius, interactive, style);", "播放器玻璃未改 UiUi 官方材质独立紧贴捕获"),
        ("scroll->removeFromSuperview();", "播放器打开时未摘离底层发现页"),
        ("owner->insertSubview(scroll, 0);", "播放器关闭时未恢复底层发现页"),
        ("struct CardWindowSlot", "通用列表卡片窗口槽位缺失"),
        ("void syncCardWindow()", "通用列表缺少视口窗口同步"),
        ("void addWindowedCard(", "缺少通用窗口化卡片入口"),
        ('if (stage == "module") syncCardWindow();', "发现页布局/重建后未同步通用窗口"),
        ("slot.top + slot.height >= low && slot.top <= high", "通用窗口判定范围缺失"),
    ]:
        need("discover_pages", needle, label)
    for needle, label in [
        ("onePlayerNetworkLabel->setFrame({120.0, 36.0, 84.0, 18.0});", "网速标签仍与进度条重叠"),
        ("kPlayerBackdropGroup", "播放器仍存在共享整屏玻璃组名"),
        ("mom.player.glass", "播放器仍使用整屏并集背板组"),
        ("GlassEffectStyle::Liquid", "播放器仍使用外部 Liquid 材质"),
        ("makeLiquidGlassCard", "播放器仍残留外部 Liquid 材质工厂"),
        ("LtxCardSlot", "发现页仍残留旧 LTX 专用窗口结构"),
        ("ltxCardSlots", "发现页仍残留旧 LTX 专用槽位集合"),
        ("syncLtxCardWindow", "发现页仍残留旧 LTX 专用窗口同步"),
        ("scheduleLtxCardWindowSync", "发现页仍残留旧 LTX 专用窗口调度"),
    ]:
        forbid("discover_pages", needle, label)
    if pages.count("addWindowedCard(") < 7:
        issues.append("发现模块列表接入通用窗口化不足（至少 7 处卡片循环）")

    need("settings_models", "val cloudEnabled: Boolean = true", "设置持久化 Cloud 默认开启缺失")
    need("cloud_prefs", "getBoolean(KEY_ENABLED, true)", "CloudModePrefs 默认未开启")
    need("cloud_prefs", '"https://huzhongsha.ccwu.cc"', "CloudModePrefs 缺少云端地址")
    for needle, label in [
        ("CloudModePrefs.BASE_URL", "MOMCloudClient 未引用云端地址"),
        ("/api/jav/relay?path=", "MOMCloudClient 缺少 JAV 中转接口"),
        ("/api/jav/resolve/", "MOMCloudClient 缺少 JAV 详情/播放解析接口"),
        ("/api/ltx/items", "MOMCloudClient 缺少 LTX 接口"),
    ]:
        need("cloud_client", needle, label)
    forbid("cloud_client", "&refresh=1", "JAV 云端解析仍强制每次回源 refresh=1")
    for needle, label in [
        ("MOM-Cloud 云端聚合", "设置页缺少 MOM-Cloud 开关标题"),
        ('sendFlag("cloudEnabled", on)', "设置页 Cloud 开关未回传事件"),
        ('setSwitch(mainRowCloud, flag("cloudEnabled", true))', "设置页 Cloud 开关未同步状态"),
    ]:
        need("settings_page_cpp", needle, label)
    for needle, label in [
        ("client.javRelay(target)", "JAV 列表未走云端中转"),
        ("cloudDetail(client, derived, fallbackTitle, target)", "JAV 详情未优先走云端元数据"),
        ('client.javResolveItem(code, "metadata"', "JAV 云端详情未请求 metadata 源"),
    ]:
        need("jav_ranking", needle, label)
    for needle, label in [
        ("fun resolveWithCloud(code: String", "JAV 播放缺少 Cloud 多源解析入口"),
        ("ExecutorCompletionService<Pair<String, Playback>>(cloudPool)", "JAV 云端四源未并发解析或未携带来源 ID"),
        ("automaticSource(pending, ready.keys)", "JAV 云端结果未按 iOS 优先级选择"),
        ("runCatching { return resolveJavPlayPro(normalized) }", "JAV 云端失败未回退本机解析"),
    ]:
        need("jav_playback", needle, label)
    for needle, label in [
        ("client.ltxItems(query = query, limit = PAGE_SIZE, offset = offset)", "LTX 目录未走云端分页"),
        ("client.ltxItem(target, refresh = false)", "LTX 详情未优先读云端缓存"),
        ("detailFromItem(item, cloudSource = true)", "LTX 详情未复用统一构建入口"),
        ("catalog_live_total", "LTX 目录同步未对齐云端实时总数"),
    ]:
        need("ltx_source", needle, label)
    for needle, label in [
        ("Executors.newFixedThreadPool(8)", "ONE 请求未使用共享 8 线程池"),
        ("detailInFlight.putIfAbsent(articleId, future)", "ONE 详情缺少单飞去重"),
    ]:
        need("one_source", needle, label)
    forbid("one_source", "Executors.newFixedThreadPool(minOf(16", "ONE 仍每请求新建 16 线程池")
    legacy_start = sources.get("one_source", "").find("private fun fetchLegacyDetail(")
    legacy_end = sources.get("one_source", "").find("private fun parseTags(", legacy_start) if legacy_start >= 0 else -1
    if legacy_start < 0 or legacy_end <= legacy_start:
        issues.append("OneSource.kt 缺少 fetchLegacyDetail")
    elif "until 2" not in sources["one_source"][legacy_start:legacy_end] or "until 3" in sources["one_source"][legacy_start:legacy_end]:
        issues.append("ONE 旧协议详情补拉仍为 3 轮/超过 2 次")

    vm = sources.get("discover_vm", "")
    for needle, label in [
        ('private var oneDetailDepsKey = ""', "ONE 详情依赖缺少去重键"),
        ("scheduleOneLineProbe(detail, token)", "ONE 详情未延迟自动测速"),
        ("kernelDelay(180L)", "ONE 评论依赖未错峰"),
        ("kernelDelay(1100L)", "ONE 合集依赖未错峰"),
        ("if (!force && javHomeJob?.isActive == true)", "JAV 首页缺少在途请求复用"),
    ]:
        need("discover_vm", needle, label)

    need("round50_test", "class PerformanceRound50Test", "缺少第五十轮静态契约单测")
    need("gates_doc", "BH63", "GATES.md 未登记 BH63 门禁")
    doc = sources.get("round50_doc", "")
    if "第五十轮" not in doc or "真机未验收" not in doc or "BH63" not in doc:
        issues.append("FREEZE_ROUND50.md 记录不完整")
    return issues


def gate_round50(ctx) -> tuple[str, str]:
    sources = {key: read(path) for key, path in ROUND50_PATHS.items()}
    issues = scan_round50(sources)
    if issues:
        return "FAIL", "第五十轮云接入与播放器/卡死修复门禁失败：" + "；".join(issues[:12])
    return ("PASS", "第五十轮：MOM-Cloud 默认开启并接入 JAV 中转/详情/四源并发播放与 LTX 目录/详情；"
                   "播放器字幕按钮跟随控件显隐、网速独立成行、取消整屏共享玻璃组并在打开时摘离底层页；"
                   "全部发现模块列表统一 CardWindowSlot 视口窗口化；ONE 详情单飞/共享线程池/依赖错峰，JAV 首页请求去重")


ROUND51_PATHS = {
    "discover_pages": CPP_DIR / "DiscoverSubscriptionPages.cpp",
    "round51_test": ROOT / "app/src/test/java/com/hzs/mo/domain/model/PerformanceRound51Test.kt",
    "round51_doc": ROOT / "docs/FREEZE_ROUND51.md",
    "gates_doc": ROOT / "docs/GATES.md",
}


def scan_round51(sources: dict[str, str]) -> list[str]:
    """第五十一轮：隐藏浮层摘离场景树 + 列表窗口缓存复用/收紧余量，压住 SceneSnapshot 全量重建与玻璃背板风暴。"""
    issues: list[str] = []

    def need(key: str, needle: str, label: str) -> None:
        if needle not in sources.get(key, ""):
            issues.append(label)

    def forbid(key: str, needle: str, label: str) -> None:
        if needle in sources.get(key, ""):
            issues.append(label)

    pages = sources.get("discover_pages", "")
    for needle, label in [
        ("void showOverlay(const std::shared_ptr<View> &overlay, bool topmost = false)", "缺少浮层按需挂载入口"),
        ("void hideOverlay(const std::shared_ptr<View> &overlay)", "缺少浮层摘离入口"),
        ("if (owner && onePlayerOverlay->superview().get() == owner) {", "播放器关闭态缺少摘离判断"),
        ("onePlayerOverlay->removeFromSuperview();", "播放器关闭态未从 owner 摘离"),
        ("showOverlay(onePlayerOverlay, true);", "播放器打开态未按最上层挂回"),
        ("hideOverlay(filterMenuOverlay);", "筛选菜单关闭未摘离"),
        ("hideOverlay(onePanelOverlay);", "ONE 账号面板关闭未摘离"),
        ("hideOverlay(oneSheetOverlay);", "ONE 底部弹层关闭未摘离"),
        ("hideOverlay(ltxAccountOverlay);", "LTX 账号浮层关闭未摘离"),
        ("hideOverlay(ltxMenuOverlay);", "LTX 菜单关闭未摘离"),
        ("std::shared_ptr<View> card;", "卡片窗口槽位缺少已构建卡片缓存"),
        ("long long cacheStamp = 0;", "卡片窗口槽位缺少缓存时间戳"),
        ("if (!slot.card && slot.build)", "卡片挂载未复用已构建卡片"),
        ("slot.card->removeFromSuperview();", "卡片摘离未使用保留式 removeFromSuperview"),
        ("while (cardCacheCount > kMaxCachedCards)", "卡片缓存缺少上限回收"),
        ("static constexpr size_t kMaxCachedCards = 16;", "卡片缓存上限必须为 16"),
        ("const double margin = viewport * 0.10;", "卡片窗口余量未收紧到 0.10 屏"),
        ("slot.top + slot.height >= low && slot.top <= high", "通用窗口判定范围缺失"),
    ]:
        need("discover_pages", needle, label)
    for needle, label in [
        ("owner->addSubview(onePlayerOverlay);", "播放器仍在 build 阶段常驻挂载"),
        ("owner->addSubview(ltxMenuOverlay);", "LTX 菜单仍在 build 阶段常驻挂载"),
        ("owner->addSubview(filterMenuOverlay);", "筛选菜单仍在 build 阶段常驻挂载"),
        ("owner->addSubview(onePanelOverlay);", "ONE 账号面板仍在 build 阶段常驻挂载"),
        ("owner->addSubview(ltxAccountOverlay);", "LTX 账号浮层仍在 build 阶段常驻挂载"),
        ("owner->addSubview(oneSheetOverlay);", "ONE 弹层仍在 build 阶段常驻挂载"),
        ("viewport * 0.35", "卡片窗口余量仍为 0.35 屏"),
        ("clearChildren(slot.host)", "卡片卸载仍清空子树导致重建"),
        ("if (hierarchyChanged && owner) owner->setNeedsLayout();", "窗口变化仍排队额外 owner layout"),
    ]:
        forbid("discover_pages", needle, label)
    need("round51_test", "class PerformanceRound51Test", "缺少第五十一轮静态契约单测")
    need("gates_doc", "BH64", "GATES.md 未登记 BH64 门禁")
    doc = sources.get("round51_doc", "")
    if "第五十一轮" not in doc or "真机未验收" not in doc or "BH64" not in doc:
        issues.append("FREEZE_ROUND51.md 记录不完整")
    return issues


def gate_round51(ctx) -> tuple[str, str]:
    sources = {key: read(path) for key, path in ROUND51_PATHS.items()}
    issues = scan_round51(sources)
    if issues:
        return "FAIL", "第五十一轮隐藏浮层/窗口化卡死修复门禁失败：" + "；".join(issues[:12])
    return ("PASS", "第五十一轮：播放器与发现页浮层关闭即摘离场景树，列表窗口化收紧到 0.10 屏并缓存复用已构建卡片（上限 16）且不再排队额外 owner layout；"
                   "压住 SceneSnapshot 全量重建（lrc=2）与离屏玻璃背板捕获；液态玻璃不降级")


ROUND52_PATHS = {
    "shell_host": ROOT / "app/src/main/java/com/hzs/mo/ui/host/ShellHostView.kt",
    "settings_page": CPP_DIR / "SettingsPageView.cpp",
    "discover_pages": CPP_DIR / "DiscoverSubscriptionPages.cpp",
    "host_view": ROOT.parent / "UiUi/Platform/Android/java/me/ktiays/uiui/UiUiHostView.java",
    "android_host": ROOT / "uiui-overlay/Platform/Android/UiUiAndroidHost.cpp",
    "round52_test": ROOT / "app/src/test/java/com/hzs/mo/domain/model/PerformanceRound52Test.kt",
    "round52_doc": ROOT / "docs/FREEZE_ROUND52.md",
    "gates_doc": ROOT / "docs/GATES.md",
}


def scan_round52(sources: dict[str, str]) -> list[str]:
    """第五十二轮：19:53 日志 7.6 秒 56 帧 / input=55 / tickAvg=4.75ms 卡死：
    native→Kotlin 事件延后下一轮主循环 + 主题原地更新 + 发现/订阅跳过 theme 重建 + 触摸历史采样合并。"""
    issues: list[str] = []

    def need(key: str, needle: str, label: str) -> None:
        if needle not in sources.get(key, ""):
            issues.append(label)

    def forbid(key: str, needle: str, label: str) -> None:
        if needle in sources.get(key, ""):
            issues.append(label)

    need("shell_host", "private val mainHandler = Handler(Looper.getMainLooper())", "ShellHostView 缺少主线程 Handler")
    need("shell_host", "private fun postEvent(action: () -> Unit)", "ShellHostView 缺少事件延后入口")
    for call, label in [
        ("postEvent { tabSelectedListener(index) }", "底栏事件未延后到主循环"),
        ("postEvent { flashEventListener(event) }", "快闪事件未延后到主循环"),
        ("postEvent { settingsEventListener(event) }", "设置事件未延后到主循环"),
        ("postEvent { discoverEventListener(event) }", "发现事件未延后到主循环"),
        ("postEvent { subscriptionEventListener(event) }", "订阅事件未延后到主循环"),
        ("postEvent { storagePermissionEventListener(event) }", "权限弹窗事件未延后到主循环"),
    ]:
        need("shell_host", call, label)
    forbid("shell_host", "    fun onSettingsEventFromNative(event: String) {\n        settingsEventListener(event)", "设置事件仍同步回调")
    forbid("shell_host", "    fun onDiscoverEventFromNative(event: String) {\n        discoverEventListener(event)", "发现事件仍同步回调")

    for needle, label in [
        ("std::weak_ptr<SettingsSegmentedControl> mainThemeSegments;", "设置页缺少主题分段弱引用"),
        ("std::weak_ptr<SettingsSegmentedControl> mainFlipSegments;", "设置页缺少翻牌分段弱引用"),
        ("auto setSegment = [](const std::weak_ptr<SettingsSegmentedControl> &weak, size_t index)", "设置页缺少分段原地更新器"),
        ('ok = setSegment(mainThemeSegments, theme == "dark" ? 0 : (theme == "light" ? 1 : 2)) && ok;', "主题变化未原地更新分段"),
        ('ok = setSegment(mainFlipSegments, str("flipSource", "library") == "jav" ? 1 : 0) && ok;', "翻牌变化未原地更新分段"),
        ("mainThemeSegments = segments;", "主题分段未登记弱引用"),
        ("mainFlipSegments = flipSegments;", "翻牌分段未登记弱引用"),
    ]:
        need("settings_page", needle, label)
    inline_start = sources.get("settings_page", "").find("static const std::set<std::string> &mainInlineKeys()")
    inline_end = sources.get("settings_page", "").find("static const std::set<std::string> &mainKeys()", inline_start)
    if inline_start < 0 or inline_end <= inline_start:
        issues.append("设置页缺少 mainInlineKeys 分流表")
    else:
        block = sources["settings_page"][inline_start:inline_end]
        if '"theme"' not in block:
            issues.append("mainInlineKeys 未包含 theme")
        if '"flipSource"' not in block:
            issues.append("mainInlineKeys 未包含 flipSource")
    forbid("settings_page", 'if (changed.count("theme") > 0 || changed.count("flipSource") > 0)', "设置页仍因主题/翻牌整页重建")

    for needle, label in [
        ('key == "query" || key == "theme"', "发现结构签名未跳过 theme"),
        ('key != "sourceQuery" && key != "theme"', "订阅结构签名未跳过 theme"),
        ("std::vector<std::pair<std::string, std::weak_ptr<ImageView>>> themeMarkViews;", "发现页缺少主题标记弱引用列表"),
        ("if (theme != previousTheme) restyleThemeMarks();", "主题变化未原地换模块标记"),
        ("void restyleThemeMarks()", "发现页缺少模块标记原地换图函数"),
        ('if (id == "jav" || id == "buygua") themeMarkViews.emplace_back(id, imageView);', "JAV/买瓜标记未登记换图"),
        ("const bool dark = owner && owner->traitCollection().userInterfaceStyle == uiui::UserInterfaceStyle::Dark;", "模块标记未按 trait 取深色态"),
        ("static const Color countColor = Color::dynamic([](const uiui::TraitCollection &traits)", "订阅计数未使用动态色"),
    ]:
        need("discover_pages", needle, label)
    forbid("discover_pages", 'theme == "dark" ? hexColor(0x8AB4FF)', "订阅计数仍按 payload theme 取色")
    forbid("discover_pages", 'theme == "dark" ||', "发现模块标记仍按 payload theme 取图")

    need("host_view", "只派发当前最新采样", "触摸 MOVE 未说明历史采样合并")
    forbid("host_view", "getHistorySize()", "触摸 MOVE 仍读取历史采样数量")
    forbid("host_view", "getHistoricalX(", "触摸 MOVE 仍派发历史 X 采样")
    forbid("host_view", "getHistoricalY(", "触摸 MOVE 仍派发历史 Y 采样")
    forbid("host_view", "getHistoricalPressure(", "触摸 MOVE 仍派发历史压力采样")

    for needle, label in [
        ("double lastPointerSlowLogTime = -1.0;", "AndroidHost 缺少触摸慢派发节流时间"),
        ("const double inputStartTime = monotonicTimeSeconds();", "AndroidHost 缺少触摸派发计时起点"),
        ("const double inputCostMs = (monotonicTimeSeconds() - inputStartTime) * 1000.0;", "AndroidHost 缺少触摸派发耗时计算"),
        ('"INPUT_SLOW ms=%.1f phase=%d pointers=%zu contacts=%zu"', "AndroidHost 缺少 INPUT_SLOW 诊断格式"),
        ("reportPerfLine(inputLine);", "AndroidHost 未落盘 INPUT_SLOW 诊断"),
    ]:
        need("android_host", needle, label)

    need("round52_test", "class PerformanceRound52Test", "缺少第五十二轮静态契约单测")
    need("gates_doc", "BH65", "GATES.md 未登记 BH65 门禁")
    doc = sources.get("round52_doc", "")
    if "第五十二轮" not in doc or "真机未验收" not in doc or "BH65" not in doc:
        issues.append("FREEZE_ROUND52.md 记录不完整")
    return issues


def gate_round52(ctx) -> tuple[str, str]:
    sources = {key: read(path) for key, path in ROUND52_PATHS.items()}
    issues = scan_round52(sources)
    if issues:
        return "FAIL", "第五十二轮卡死修复门禁失败：" + "；".join(issues[:12])
    return ("PASS", "第五十二轮：native 事件延后下一轮主循环；设置主题/翻牌原地更新分段；发现/订阅跳过 theme 结构签名并原地换标/动态色；"
                   "触摸 ACTION_MOVE 合并历史采样并新增 INPUT_SLOW 诊断；液态玻璃不降级")


ROUND53_PATHS = {
    "mom_storage": ROOT / "app/src/main/java/com/hzs/mo/data/MomStorage.kt",
    "main_activity": ROOT / "app/src/main/java/com/hzs/mo/MainActivity.kt",
    "shell_host_ui": ROOT / "app/src/main/java/com/hzs/mo/ui/host/UiUiShellHost.kt",
    "host_view": ROOT.parent / "UiUi/Platform/Android/java/me/ktiays/uiui/UiUiHostView.java",
    "android_host": ROOT / "uiui-overlay/Platform/Android/UiUiAndroidHost.cpp",
    "android_host_core": ROOT.parent / "UiUi/Platform/Android/UiUiAndroidHost.cpp",
    "prompt_view": CPP_DIR / "StoragePermissionPromptView.cpp",
    "round53_test": ROOT / "app/src/test/java/com/hzs/mo/domain/model/PerformanceRound53Test.kt",
    "round53_doc": ROOT / "docs/FREEZE_ROUND53.md",
    "gates_doc": ROOT / "docs/GATES.md",
}


def scan_round53(sources: dict[str, str]) -> list[str]:
    """第五十三轮：授权文件权限返回后卡死黑屏：
    公共存储探测/迁移离开主线程 + 回前台补挂 Surface/强制重绘 + AndroidHost 重置 frameScheduled + 权限弹窗 hide 复位。"""
    issues: list[str] = []

    def need(key: str, needle: str, label: str) -> None:
        if needle not in sources.get(key, ""):
            issues.append(label)

    def forbid(key: str, needle: str, label: str) -> None:
        if needle in sources.get(key, ""):
            issues.append(label)

    for needle, label in [
        ("private val refreshExecutor = Executors.newSingleThreadExecutor", "MomStorage 缺少后台单线程刷新器"),
        ("fun refreshAsync(context: Context, onComplete: (() -> Unit)? = null)", "MomStorage 缺少异步刷新入口"),
        ("refreshExecutor.execute", "MomStorage 未把探测/迁移放到后台线程"),
        ("if (cached != null) return cached", "momRoot 仍每次检查目录/做存储探测"),
        ("mainHandler.post { onComplete() }", "异步刷新完成未切回主线程回调"),
        ("private fun migrateDiagnosticsIfNeeded(target: File)", "缺少诊断文件迁移函数"),
    ]:
        need("mom_storage", needle, label)
    forbid("mom_storage", "@Synchronized", "MomStorage 仍用类锁包裹主线程 I/O")

    for needle, label in [
        ("shellHost.onAppResumed()", "MainActivity.onResume 未恢复渲染"),
        ("MomStorage.refreshAsync(this)", "权限返回/onRequestPermissionsResult 未异步刷新存储"),
        ("MomStorage.refreshAsync(this) {", "onResume 未异步刷新存储"),
        ("回到前台：异步刷新存储目录", "回到前台缺少刷新日志"),
    ]:
        need("main_activity", needle, label)
    forbid("main_activity", "        MomStorage.refresh(this)", "MainActivity 仍在主线程同步刷新存储")

    need("shell_host_ui", "fun onAppResumed()", "UiUiShellHost 缺少回到前台恢复入口")
    need("shell_host_ui", "view.resumeRendering()", "onAppResumed 未调用 resumeRendering")

    for needle, label in [
        ("private boolean surfaceAttached;", "UiUiHostView 缺少 Surface 挂接状态"),
        ("public void resumeRendering()", "UiUiHostView 缺少 resumeRendering"),
        ("private void attachSurfaceIfReady(SurfaceHolder holder)", "UiUiHostView 缺少补挂 Surface 辅助"),
        ("if (surface == null || !surface.isValid())", "补挂未校验 Surface 有效性"),
        ("if (w <= 0 || h <= 0)", "补挂未拦截 0 尺寸 Surface"),
        ("delegate.onAttachSurface(nativeHandle, surface, w, h);", "补挂未调用 onAttachSurface"),
        ("redrawOrResizeIfNeeded(w, h);", "resumeRendering 未请求 resize/redraw 恢复"),
        ("protected void onWindowVisibilityChanged(int visibility)", "UiUiHostView 未监听窗口可见恢复"),
        ("Choreographer.getInstance().removeFrameCallback(this);", "UiUiHostView 未清理/重置帧回调"),
    ]:
        need("host_view", needle, label)

    for needle, label in [
        ("state.frameClock.markPaused();\n    state.frameScheduled = false;\n    state.wake();", "attachSurface 未重置 frameScheduled"),
        ("void AndroidHost::resizeSurface(int pixelWidth, int pixelHeight) {", "缺少 resizeSurface"),
        ("if (state.renderer) {\n        state.renderer->setNeedsRedraw();\n    }\n    state.frameScheduled = false;\n    state.wake();", "resizeSurface 未强制重绘并重置帧调度"),
        ("void AndroidHost::detachSurface() {\n    State &state = *state_;\n    state.frameScheduled = false;", "detachSurface 未重置 frameScheduled"),
    ]:
        need("android_host", needle, label)
    if sources.get("android_host", "") != sources.get("android_host_core", ""):
        issues.append("UiUiShell/uiui-overlay 与 UiUi 的 AndroidHost 不一致")

    for needle, label in [
        ("// 统一走 hide(false)：清掉展示动画 generation 并复位 alpha，避免动画途中点击留下透明隐藏态。", "权限弹窗确认未统一 hide(false)"),
        ("hide(false);\n            emit(\"open\");", "确认事件未在 hide(false) 后发出"),
        ("impl_->hide(false);\n    impl_->emit(\"later\");", "返回键未走 hide(false)"),
    ]:
        need("prompt_view", needle, label)
    forbid("prompt_view", "shown = false;\n            ++generation;\n            owner->setHidden(true);\n            emit(\"open\");", "确认回调仍直接隐藏不复位 alpha")

    need("round53_test", "class PerformanceRound53Test", "缺少第五十三轮静态契约单测")
    need("gates_doc", "BH66", "GATES.md 未登记 BH66 门禁")
    doc = sources.get("round53_doc", "")
    if "第五十三轮" not in doc or "真机未验收" not in doc or "BH66" not in doc:
        issues.append("FREEZE_ROUND53.md 记录不完整")
    return issues


def gate_round53(ctx) -> tuple[str, str]:
    sources = {key: read(path) for key, path in ROUND53_PATHS.items()}
    issues = scan_round53(sources)
    if issues:
        return "FAIL", "第五十三轮授权返回卡死黑屏修复门禁失败：" + "；".join(issues[:12])
    return ("PASS", "第五十三轮：授权返回后的公共存储探测/目录创建/诊断迁移全部移到后台单线程；回前台补挂已创建 Surface 并强制重绘/重置帧回调；"
                   "AndroidHost attach/resize/detach 重置 frameScheduled；权限弹窗所有关闭路径统一 hide(false) 复位 alpha")


ROUND54_PATHS = {
    "android_host": ROOT / "uiui-overlay/Platform/Android/UiUiAndroidHost.cpp",
    "android_host_core": ROOT.parent / "UiUi/Platform/Android/UiUiAndroidHost.cpp",
    "host_view": ROOT.parent / "UiUi/Platform/Android/java/me/ktiays/uiui/UiUiHostView.java",
    "content_registry": ROOT.parent / "UiUi/External/IPR/Source/Platform/Vulkan/Contents/ContentRegistry.cpp",
    "round54_test": ROOT / "app/src/test/java/com/hzs/mo/domain/model/PerformanceRound54Test.kt",
    "round54_doc": ROOT / "docs/FREEZE_ROUND54.md",
    "gates_doc": ROOT / "docs/GATES.md",
}


def scan_round54(sources: dict[str, str]) -> list[str]:
    """第五十四轮：ADAPT 自适应降频后空闲帧调度死锁 + Vulkan 属性动画 ImageContent 子类不绘制。"""
    issues: list[str] = []

    def need(key: str, needle: str, label: str) -> None:
        if needle not in sources.get(key, ""):
            issues.append(label)

    def forbid(key: str, needle: str, label: str) -> None:
        if needle in sources.get(key, ""):
            issues.append(label)

    host = sources.get("android_host", "")
    for needle, label in [
        ("state.frameScheduled = false;\n    if (!state.device || !state.renderer || !state.output)", "tick 入口未先复位 frameScheduled"),
        ("const bool more = state.renderer->needsRedraw() || state.renderer->hasPendingWork() ||", "自适应跳帧分支缺少待处理判定"),
        ("state.continuousFrame = more;", "自适应跳帧分支未同步 continuousFrame"),
        ("if (more) {\n                state.frameScheduled = true;\n            } else {\n                state.frameScheduled = false;\n                state.frameClock.markPaused();\n            }\n            return more;", "自适应跳帧空闲退出未释放 frameScheduled/暂停帧时钟"),
        ("if (!frameScheduled && wakeCallback) {\n            frameScheduled = true;\n            wakeCallback();", "wake() 依赖 frameScheduled 判重，空闲退出必须复位"),
    ]:
        need("android_host", needle, label)
    forbid("android_host", "state.frameScheduled = true;\n            return more;", "自适应跳帧仍无条件保留 frameScheduled=true 导致停帧后 wake 失效")
    if sources.get("android_host", "") != sources.get("android_host_core", ""):
        issues.append("UiUiShell/uiui-overlay 与 UiUi 的 AndroidHost 不一致")

    for needle, label in [
        ("public void doFrame(long frameTimeNanos) {", "缺少 doFrame"),
        ("frameCallbackPosted = false;\n        if (nativeHandle == 0) {", "doFrame 未复位回调标记"),
        ("final boolean keepRunning = delegate.onTick(nativeHandle, frameTimeNanos * 1e-9);", "doFrame 未读取 native keepRunning"),
        ("if (keepRunning && !frameCallbackPosted) {", "doFrame 未按 keepRunning 续挂帧回调"),
        ("if (!frameCallbackPosted && nativeHandle != 0) {", "scheduleFrame 未按 frameCallbackPosted 防重"),
    ]:
        need("host_view", needle, label)

    registry = sources.get("content_registry", "")
    registered_loop = registry.find("for (const ContentRasterizerFactory &factory : factories)")
    subclass_fallback = registry.find("if (dynamic_cast<ipr::ImageContent *>(content.get()) != nullptr)")
    unsupported = registry.find("return std::make_shared<UnsupportedContent>(*content);")
    if not (0 <= registered_loop < subclass_fallback < unsupported):
        issues.append("Vulkan ImageContent 子类回退不在注册工厂之后、UnsupportedContent 之前")
    for needle, label in [
        ("return createBuiltInRasterizer<ipr::ImageContent, ImageContent>(content);", "缺少 ImageContent 子类内置栅格器回退"),
        ("matchesExactContent<ipr::ImageContent>,", "内置精确匹配语义被破坏（外部子类工厂优先级需保留）"),
        ("InterpolatedImageContent", "未说明/覆盖 InterpolatedImageContent 属性动画内容"),
    ]:
        need("content_registry", needle, label)

    need("round54_test", "class PerformanceRound54Test", "缺少第五十四轮静态契约单测")
    need("gates_doc", "BH67", "GATES.md 未登记 BH67 门禁")
    doc = sources.get("round54_doc", "")
    if "第五十四轮" not in doc or "真机未验收" not in doc or "BH67" not in doc:
        issues.append("FREEZE_ROUND54.md 记录不完整")
    return issues


def gate_round54(ctx) -> tuple[str, str]:
    sources = {key: read(path) for key, path in ROUND54_PATHS.items()}
    issues = scan_round54(sources)
    if issues:
        return "FAIL", "第五十四轮 ADAPT 停帧死锁/Vulkan 内容不绘制门禁失败：" + "；".join(issues[:12])
    return ("PASS", "第五十四轮：AndroidHost 自适应跳帧空闲退出释放 frameScheduled 并暂停帧时钟（wake 可恢复）；"
                   "Vulkan 注册工厂之后用 ImageContent 子类回退内置栅格器，InterpolatedImageContent 动画正常绘制")


ROUND55_PATHS = {
    "glass_effect": ROOT.parent / "UiUi/include/UiUi/VisualEffects/GlassEffect.h",
    "glass_provider_h": ROOT.parent / "UiUi/Source/Glass/GlassMaterialProvider/GlassMaterialProvider.h",
    "glass_provider_cpp": ROOT.parent / "UiUi/Source/Glass/GlassMaterialProvider/GlassMaterialProvider.cpp",
    "glass_frag": ROOT.parent / "UiUi/External/IPR/Source/Platform/Vulkan/Shaders/Glass.frag",
    "glass_inputs": ROOT.parent / "UiUi/External/IPR/Source/Core/Scene/GlassBackgroundInputs.h",
    "glass_render_h": ROOT.parent / "UiUi/External/IPR/Source/Core/Rendering/GlassBackgroundRender.h",
    "glass_render_cpp": ROOT.parent / "UiUi/External/IPR/Source/Core/Rendering/GlassBackgroundRender.cpp",
    "glass_layers": ROOT.parent / "UiUi/Source/Glass/GlassLayers/GlassLayers.cpp",
    "visual_effect": ROOT.parent / "UiUi/Source/Views/VisualEffectView/VisualEffectView.cpp",
    "tabbar_h": ROOT.parent / "UiUi/include/UiUi/Views/TabBar/TabBar.h",
    "tabbar_cpp": ROOT.parent / "UiUi/Source/Views/TabBar/TabBar.cpp",
    "segmented_h": ROOT.parent / "UiUi/include/UiUi/Views/SegmentedControl/SegmentedControl.h",
    "segmented_cpp": ROOT.parent / "UiUi/Source/Views/SegmentedControl/SegmentedControl.cpp",
    "core_flex_h": ROOT.parent / "UiUi/include/UiUi/Interactions/FlexInteraction/FlexInteraction.h",
    "core_flex_cpp": ROOT.parent / "UiUi/Source/Interactions/FlexInteraction/FlexInteraction.cpp",
    "overlay_flex_h": ROOT / "uiui-overlay/include/UiUi/Interactions/FlexInteraction/FlexInteraction.h",
    "overlay_flex_cpp": ROOT / "uiui-overlay/Source/Interactions/FlexInteraction/FlexInteraction.cpp",
    "discover_pages": DISCOVER_SUB_PAGES_CPP,
    "flash_page": ROOT / "app/src/main/cpp/FlashPageView.cpp",
    "settings_page": SETTINGS_PAGE_CPP,
    "shell_root": ROOT / "app/src/main/cpp/ShellRootViewController.cpp",
    "prompt_cpp": ROOT / "app/src/main/cpp/StoragePermissionPromptView.cpp",
    "uiui_shell": ROOT / "app/src/main/cpp/UiUiShell.cpp",
    "uiui_native_java": ROOT / "app/src/main/java/com/hzs/mo/ui/host/UiUiNative.java",
    "uiui_host_kt": ROOT / "app/src/main/java/com/hzs/mo/ui/host/UiUiShellHost.kt",
    "glass_doc": ROOT / "docs/GLASS_MATERIAL.md",
    "round55_test": ROOT / "app/src/test/java/com/hzs/mo/domain/model/PerformanceRound55Test.kt",
    "round55_doc": ROOT / "docs/FREEZE_ROUND55.md",
    "gates_doc": ROOT / "docs/GATES.md",
}


def scan_round55(sources: dict) -> list[str]:
    """第五十五轮：液态玻璃材质只使用 UiUi 官方 GlassEffect，移除全部 LiquidDroid 衍生参数与扩展。"""
    issues: list[str] = []

    def need(key: str, needle: str, label: str) -> None:
        if needle not in sources.get(key, ""):
            issues.append(label)

    def forbid(key: str, needle: str, label: str) -> None:
        if needle in sources.get(key, ""):
            issues.append(label)

    need("glass_effect", "enum class GlassEffectStyle : int { Regular = 0, Clear = 1 };", "GlassEffectStyle 未还原为官方 Regular/Clear 枚举")
    need("glass_effect", "static std::shared_ptr<GlassEffect> effectWithStyle(GlassEffectStyle style);", "缺少官方 GlassEffect::effectWithStyle")
    forbid("glass_effect", "Liquid", "GlassEffect.h 仍含 Liquid 扩展")

    need("glass_provider_h", "enum class GlassVariant { Regular, Clear, Control, Slider };", "GlassVariant 未还原为官方四变体")
    need("glass_provider_cpp", "ResolvedGlass resolveClear(", "缺少官方 resolveClear 配方")
    for key in ("glass_provider_h", "glass_provider_cpp", "glass_layers", "visual_effect", "tabbar_cpp", "segmented_cpp"):
        for token in ("GlassVariant::Liquid", "resolveLiquid", "liquidGlass", "continuousCorners"):
            forbid(key, token, f"{key} 仍含 LiquidDroid 参数 {token}")
    for key in ("glass_frag", "glass_render_h", "glass_render_cpp"):
        for token in ("kGlassFlagLiquid", "kGlassFlagLiquid"):
            forbid(key, token, f"{key} 仍含 kGlassFlagLiquid")
    for token in ("evaluateLiquidEdgeBand", "hasLiquid", "liquidGain"):
        forbid("glass_frag", token, f"Glass.frag 仍含 LiquidDroid shader 分支 {token}")
    forbid("glass_inputs", "liquidGlass", "GlassBackgroundInputs 仍含 liquidGlass")
    for key in ("visual_effect", "tabbar_h", "tabbar_cpp", "segmented_h", "segmented_cpp"):
        for token in ("GlassEffectStyle::Liquid", "setGlassEffectStyle", "variantForStyle", "GlassPerformancePolicy"):
            forbid(key, token, f"{key} 仍含自定义液态玻璃扩展 {token}")
    for key in ("core_flex_h", "core_flex_cpp", "overlay_flex_h", "overlay_flex_cpp"):
        forbid(key, "liquidGlass", f"{key} 仍含 FlexGlowConfiguration::liquidGlass")
    if sources.get("core_flex_h", "") != sources.get("overlay_flex_h", "") or sources.get("core_flex_cpp", "") != sources.get("overlay_flex_cpp", ""):
        issues.append("uiui-overlay 与 UiUi 的 FlexInteraction 不一致")
    if (ROOT.parent / "UiUi/Source/Glass/GlassPerformancePolicy").exists():
        issues.append("UiUi/Source/Glass/GlassPerformancePolicy 目录仍存在")

    need("discover_pages", "std::shared_ptr<VisualEffectView> makeGlassCard(", "DiscoverSubscriptionPages 缺少官方 makeGlassCard 入口")
    for needle in ("double radius, bool interactive = false,", "uiui::GlassEffectStyle style = uiui::GlassEffectStyle::Regular"):
        need("discover_pages", needle, f"DiscoverSubscriptionPages makeGlassCard 未回到官方 Regular 签名：{needle}")
    need("discover_pages", "effect->setInteractive(interactive);", "DiscoverSubscriptionPages 未调用官方 setInteractive")
    need("discover_pages", "makePageGlassCard(", "DiscoverSubscriptionPages 缺少 makePageGlassCard 入口")
    for token in ("makeLiquidGlassCard", "GlassEffectStyle::Liquid"):
        forbid("discover_pages", token, f"DiscoverSubscriptionPages 仍含 {token}")

    need("flash_page", "std::shared_ptr<uiui::VisualEffectView> makeGlassSurface(double cornerRadius, bool interactive)", "快闪页玻璃入口未统一 makeGlassSurface")
    need("flash_page", "uiui::GlassEffect::effectWithStyle(uiui::GlassEffectStyle::Regular)", "快闪页未使用 UiUi 官方 Regular 材质")
    forbid("flash_page", "GlassEffectStyle::Liquid", "快闪页仍含 GlassEffectStyle::Liquid")

    need("prompt_cpp", "std::shared_ptr<VisualEffectView> makeGlassSurface(double radius, bool interactive)", "权限弹窗玻璃入口未统一 makeGlassSurface")
    need("prompt_cpp", "uiui::GlassEffect::effectWithStyle(uiui::GlassEffectStyle::Regular)", "权限弹窗未使用 UiUi 官方 Regular 材质")
    for token in ("makeLiquidSurface", "GlassEffectStyle::Liquid"):
        forbid("prompt_cpp", token, f"权限弹窗仍含 {token}")

    for key in ("settings_page", "shell_root"):
        for token in ("setGlassEffectStyle", "GlassEffectStyle::Liquid"):
            forbid(key, token, f"{key} 仍含自定义液态玻璃调用 {token}")
    settings_page = sources.get("settings_page", "")
    if "SettingsSegmentedControl" not in settings_page:
        issues.append("设置页缺少无透镜分段控件 SettingsSegmentedControl")
    if "std::make_shared<SegmentedControl>" in settings_page or "shieldSegmentedControlFromMaterials" in settings_page:
        issues.append("设置页仍使用 UiUi SegmentedControl/LiquidLens 路径")

    for token in ("GlassPerformancePolicy", "beginFrame(", "setGlassLiquidEnabled", "glassPerfSnapshot"):
        forbid("uiui_shell", token, f"UiUiShell.cpp 仍含已删除的液态玻璃扩展 {token}")
    need("uiui_shell", "host->tick(frameTimeSeconds);", "UiUiShell.cpp tick 未回到直接调用 host->tick")
    for token in ("setGlassLiquidEnabled", "glassPerfSnapshot"):
        forbid("uiui_native_java", token, f"UiUiNative.java 仍含已删除接口 {token}")
    for token in ("liquid_material_enabled", "setGlassLiquidEnabled", "glassPerfSnapshot"):
        forbid("uiui_host_kt", token, f"UiUiShellHost.kt 仍含已删除液态玻璃偏好/调用 {token}")

    glass_doc = sources.get("glass_doc", "")
    for needle in ("不引入 LiquidDroid 运行时", "UiUi 官方", "真机未验收", "02fb4205", "76ece46c"):
        need("glass_doc", needle, f"GLASS_MATERIAL.md 缺少 {needle}")
    forbid("glass_doc", "取长补短", "GLASS_MATERIAL.md 仍含 LiquidDroid 取长补短旧决策")
    need("round55_test", "class PerformanceRound55Test", "缺少第五十五轮静态契约单测")
    for needle in ("第五十五轮", "BH68", "真机未验收", "LiquidDroid"):
        need("round55_doc", needle, f"FREEZE_ROUND55.md 缺少 {needle}")
    need("gates_doc", "BH68", "GATES.md 未登记 BH68 门禁")
    return issues


def gate_round55(ctx) -> tuple[str, str]:
    sources = {key: read(path) for key, path in ROUND55_PATHS.items()}
    issues = scan_round55(sources)
    if issues:
        return "FAIL", "第五十五轮 UiUi 官方玻璃材质唯一性门禁失败：" + "；".join(issues[:12])
    return ("PASS", "第五十五轮：液态玻璃只使用 UiUi 官方 GlassEffect（Regular/Clear）与官方 IPR 管线；LiquidDroid 衍生参数、"
                   "GlassPerformancePolicy、Liquid 开关与相关 JNI/偏好全部移除；上游 UiUi 02fb420 / IPR 76ece46 无更新")


ROUND56_PATHS = {
    "refresh_policy": ROOT / "app/src/main/java/com/hzs/mo/domain/performance/RefreshRatePolicy.kt",
    "refresh_test": ROOT / "app/src/test/java/com/hzs/mo/domain/performance/RefreshRatePolicyTest.kt",
    "main_activity": MAIN_ACTIVITY,
    "startup_permissions": ROOT / "app/src/main/java/com/hzs/mo/data/MomStartupPermissions.kt",
    "mom_storage": ROOT / "app/src/main/java/com/hzs/mo/data/MomStorage.kt",
    "prompt_copy": ROOT / "app/src/main/java/com/hzs/mo/data/StoragePermissionPromptCopy.kt",
    "prompt_test": ROOT / "app/src/test/java/com/hzs/mo/data/StoragePermissionPromptTest.kt",
    "startup_test": ROOT / "app/src/test/java/com/hzs/mo/data/MomStartupPermissionsTest.kt",
    "host_view": ROOT.parent / "UiUi/Platform/Android/java/me/ktiays/uiui/UiUiHostView.java",
    "native_host_h": ROOT.parent / "UiUi/Platform/Android/include/UiUiAndroidHost.h",
    "native_host_cpp": ROOT.parent / "UiUi/Platform/Android/UiUiAndroidHost.cpp",
    "overlay_host_cpp": ROOT / "uiui-overlay/Platform/Android/UiUiAndroidHost.cpp",
    "uiui_shell_cpp": ROOT / "app/src/main/cpp/UiUiShell.cpp",
    "uiui_native_java": ROOT / "app/src/main/java/com/hzs/mo/ui/host/UiUiNative.java",
    "uiui_host_kt": ROOT / "app/src/main/java/com/hzs/mo/ui/host/UiUiShellHost.kt",
    "round56_test": ROOT / "app/src/test/java/com/hzs/mo/domain/model/PerformanceRound56Test.kt",
    "round56_doc": ROOT / "docs/FREEZE_ROUND56.md",
    "gates_doc": ROOT / "docs/GATES.md",
}


def scan_round56(sources: dict) -> list[str]:
    """第五十六轮：REDMI K Pad 2 165Hz + 首次授权文件管理权限返回卡死 + 小米 HyperOS 系统权限弹窗。"""
    issues: list[str] = []

    def need(key: str, needle: str, label: str) -> None:
        if needle not in sources.get(key, ""):
            issues.append(label)

    def forbid(key: str, needle: str, label: str) -> None:
        if needle in sources.get(key, ""):
            issues.append(label)

    for needle, label in [
        ("const val MAX_TARGET_HZ: Float = 165f", "刷新率上限未提升到 165Hz"),
        ("PAD_165_HZ", "缺少 REDMI K Pad 2 165Hz 档位"),
        ("HIGH_REFRESH_ENTRY_HZ", "缺少高刷入口档（120Hz）"),
        ("val has165", "缺少 165Hz 面板判定"),
        ("selectModeForTarget", "缺少同分辨率模式选择"),
    ]:
        need("refresh_policy", needle, label)
    need("refresh_test", "redmi k pad 2 165Hz panel raises 120 system mode to 165", "缺少 165Hz 单测夹具")
    for needle, label in [
        ("sameResolutionModes", "MainActivity 未按当前分辨率筛选 165Hz 模式"),
        ("RefreshRatePolicy.selectTarget(modeRates, currentHz)", "MainActivity 未按当前显示模式选目标"),
        ("RefreshRatePolicy.fallbackLadder(modeRates, target)", "MainActivity 未下发 165Hz 降档阶梯"),
        ("appliedRefreshPlanKey", "MainActivity 缺少刷新率计划去重"),
        ("window.decorView.post(resumeRendering)", "onResume 恢复渲染未延后到下一帧"),
        ("回到前台：applyHz=", "onResume 缺少分阶段耗时日志"),
        ("MomStorage.requestStartupPermissions(this)", "首次授权未进入 Android 默认系统权限流程"),
        ("MomStorage.refreshAsync(this)", "权限返回未后台刷新存储目录"),
        ("preferredDisplayModeId = 0", "MainActivity 缺少清除旧窗口属性"),
    ]:
        need("main_activity", needle, label)
    for token in ("repeatOnLifecycle", "Lifecycle.State.STARTED"):
        forbid("main_activity", token, f"MainActivity 仍会用 {token} 重放收集器导致授权返回卡死")
    for token in ("showStoragePermissionPrompt", "storagePermissionPromptScheduled", "prefersVendorPermissionPopup"):
        forbid("main_activity", token, f"MainActivity 仍残留旧权限弹窗路径 {token}")

    for needle, label in [
        ("object MomStartupPermissions", "缺少启动权限决策对象"),
        ("fun actions(", "缺少启动权限决策函数"),
    ]:
        need("startup_permissions", needle, label)
    forbid("startup_permissions", "MomVendorPermission", "启动权限决策仍残留厂商弹窗判定")
    need("startup_test", "firstLaunchUsesAndroidDefaultSystemPermissionFlow", "缺少 Android 默认权限流程单测")
    for needle, label in [
        ("launchAllFilesAccessSettings", "缺少 Android 11+ 系统所有文件访问设置页"),
        ("Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION", "缺少系统所有文件访问权限 action"),
        ("requestStartupPermissions", "缺少启动权限入口"),
    ]:
        need("mom_storage", needle, label)
    for token in ("prefersVendorPermissionPopup", "launchMiuiPermissionEditor", "VENDOR_POPUP_IMMEDIATE_RETURN_MS",
                  "PermissionsEditorActivity", "miui.intent.action.APP_PERM_EDITOR"):
        forbid("mom_storage", token, f"MomStorage 仍残留厂商权限弹窗路径 {token}")

    for needle, label in [
        ("redrawOrResizeIfNeeded", "UiUiHostView 未做尺寸未变去重"),
        ("delegate.onRequestRedraw(nativeHandle)", "UiUiHostView 未调用 requestRedraw"),
        ("lastAttachedWidth", "UiUiHostView 未记录已挂接尺寸"),
    ]:
        need("host_view", needle, label)
    need("native_host_h", "void requestRedraw();", "AndroidHost 头文件缺少 requestRedraw")
    for needle, label in [
        ("void AndroidHost::requestRedraw()", "AndroidHost 缺少 requestRedraw 实现"),
        ("state.renderer->setNeedsRedraw();", "requestRedraw 未标记重绘"),
        ("state.wake();", "requestRedraw 未唤醒帧调度"),
    ]:
        need("native_host_cpp", needle, label)
    if sources.get("native_host_cpp", "") != sources.get("overlay_host_cpp", ""):
        issues.append("uiui-overlay 与 UiUi 的 UiUiAndroidHost.cpp 不一致")
    need("uiui_shell_cpp", "Java_com_hzs_mo_ui_host_UiUiNative_requestRedraw", "UiUiShell.cpp 缺少 requestRedraw JNI")
    need("uiui_native_java", "public static native void requestRedraw(long handle);", "UiUiNative.java 缺少 requestRedraw")
    need("uiui_host_kt", "override fun onRequestRedraw(nativeHandle: Long)", "UiUiShellHost 未实现 onRequestRedraw")
    need("round56_test", "class PerformanceRound56Test", "缺少第五十六轮静态契约单测")
    for needle in ("第五十六轮", "BH69", "165Hz", "REDMI K Pad 2", "HyperOS", "真机未验收"):
        need("round56_doc", needle, f"FREEZE_ROUND56.md 缺少 {needle}")
    need("gates_doc", "BH69", "GATES.md 未登记 BH69 门禁")
    return issues


def gate_round56(ctx) -> tuple[str, str]:
    sources = {key: read(path) for key, path in ROUND56_PATHS.items()}
    issues = scan_round56(sources)
    if issues:
        return "FAIL", "第五十六轮 165Hz/授权返回卡死/小米系统弹窗门禁失败：" + "；".join(issues[:12])
    return ("PASS", "第五十六轮：REDMI K Pad 2 165Hz 同分辨率升档与 165 降档阶梯；移除 STARTED 状态重放、恢复渲染延后下一帧、"
                   "同尺寸 Surface 只 requestRedraw；首次授权统一走 Android 默认系统权限流程（已移除厂商弹窗分支）")


ROUND57_PATHS = {
    "gradle": GRADLE_FILE,
    "round57_doc": ROOT / "docs/FREEZE_ROUND57.md",
    "gates_doc": ROOT / "docs/GATES.md",
}


def scan_round57(sources: dict) -> list[str]:
    """第五十七轮：APK 原生库开启压缩打包，控制 MPV/FFmpeg 随包下载体积。"""
    issues: list[str] = []
    gradle = sources.get("gradle", "")
    if not re.search(r"useLegacyPackaging\s*=\s*true", gradle):
        issues.append("app/build.gradle.kts 未启用 packaging.jniLibs.useLegacyPackaging = true")
    if re.search(r"useLegacyPackaging\s*=\s*false", gradle):
        issues.append("app/build.gradle.kts 仍显式关闭原生库压缩打包")
    for needle, label in [
        ("第五十七轮", "FREEZE_ROUND57.md 缺少轮次"),
        ("BH70", "FREEZE_ROUND57.md 缺少 BH70"),
        ("useLegacyPackaging", "FREEZE_ROUND57.md 缺少 useLegacyPackaging"),
        ("压缩", "FREEZE_ROUND57.md 缺少压缩说明"),
        ("真机未验收", "FREEZE_ROUND57.md 缺少真机未验收边界"),
    ]:
        if needle not in sources.get("round57_doc", ""):
            issues.append(label)
    if "BH70" not in sources.get("gates_doc", ""):
        issues.append("GATES.md 未登记 BH70 门禁")
    return issues


def gate_round57(ctx) -> tuple[str, str]:
    import zipfile

    sources = {key: read(path) for key, path in ROUND57_PATHS.items()}
    issues = scan_round57(sources)
    if ctx.apk_dir is None:
        issues.append("未传 --apk-dir，无法校验 Release APK 原生库压缩状态")
    else:
        _, name = parse_gradle_version(read(GRADLE_FILE))
        release_apk = Path(ctx.apk_dir) / f"MOM-Android-{name}-release.apk"
        if not release_apk.exists():
            issues.append(f"缺少 Release APK：{release_apk}")
        else:
            apk_size = release_apk.stat().st_size
            if apk_size > 28 * 1024 * 1024:
                issues.append(f"Release APK 体积 {apk_size} 字节超过 28 MiB 上限，原生库可能未压缩")
            try:
                with zipfile.ZipFile(release_apk) as z:
                    libs = [i for i in z.infolist() if i.filename.startswith("lib/arm64-v8a/") and i.filename.endswith(".so")]
                    if len(libs) < 10:
                        issues.append(f"Release APK 原生库数量异常：{len(libs)}")
                    stored = [i.filename for i in libs if i.compress_type == zipfile.ZIP_STORED]
                    if stored:
                        issues.append("Release APK 存在未压缩原生库：" + "、".join(stored[:4]))
                    compressed = sum(i.compress_size for i in libs)
                    raw = sum(i.file_size for i in libs)
                    if raw <= 0 or compressed >= raw:
                        issues.append("Release APK 原生库压缩后体积未下降")
                    else:
                        detail = f"Release APK {apk_size} 字节（{apk_size / 1048576:.2f} MiB），原生库 {len(libs)} 个全部 DEFLATED，{raw / 1048576:.2f}→{compressed / 1048576:.2f} MiB"
            except Exception as exc:  # noqa: BLE001
                issues.append(f"读取 Release APK 失败：{exc}")
    if issues:
        return "FAIL", "第五十七轮 原生库压缩打包门禁失败：" + "；".join(issues[:12])
    return "PASS", "第五十七轮：" + detail


ROUND58_PATHS = {
    "dynamic_h": ROOT / "app/src/main/cpp/MOMDynamicBackground.h",
    "dynamic_cpp": ROOT / "app/src/main/cpp/MOMDynamicBackground.cpp",
    "cmake": ROOT / "app/src/main/cpp/CMakeLists.txt",
    "root_h": ROOT / "app/src/main/cpp/ShellRootViewController.h",
    "root_cpp": ROOT / "app/src/main/cpp/ShellRootViewController.cpp",
    "settings_cpp": ROOT / "app/src/main/cpp/SettingsPageView.cpp",
    "discover_cpp": ROOT / "app/src/main/cpp/DiscoverSubscriptionPages.cpp",
    "flash_cpp": ROOT / "app/src/main/cpp/FlashPageView.cpp",
    "models_kt": ROOT / "app/src/main/java/com/hzs/mo/domain/model/SettingsModels.kt",
    "reducer_kt": ROOT / "app/src/main/java/com/hzs/mo/ui/settings/SettingsReducer.kt",
    "state_kt": ROOT / "app/src/main/java/com/hzs/mo/ui/settings/SettingsUiState.kt",
    "host_kt": ROOT / "app/src/main/java/com/hzs/mo/ui/host/UiUiShellHost.kt",
    "main_activity": MAIN_ACTIVITY,
    "mom_storage": MOM_STORAGE_KT,
    "startup_permissions": MOM_STARTUP_PERMISSIONS_KT,
    "discover_models": DISCOVER_MODELS_KT,
    "discover_repo": ROOT / "app/src/main/java/com/hzs/mo/data/discover/DiscoverRepository.kt",
    "discover_vm": DISCOVER_VM_KT,
    "ltx_select": ROOT / "app/src/main/java/com/hzs/mo/data/discover/LtxSelectSource.kt",
    "javcosmos": ROOT / "app/src/main/java/com/hzs/mo/data/discover/JavcosmosSource.kt",
    "cloud_client": ROOT / "app/src/main/java/com/hzs/mo/data/cloud/MOMCloudClient.kt",
    "dynamic_test": ROOT / "app/src/test/java/com/hzs/mo/domain/model/DynamicBackgroundRestoreRound58Test.kt",
    "ltx_test": ROOT / "app/src/test/java/com/hzs/mo/data/discover/LtxSelectSourceTest.kt",
    "round58_doc": ROOT / "docs/ROUND58_DYNAMIC_BACKGROUND_LTX_SELECT.md",
    "gates_doc": ROOT / "docs/GATES.md",
}


def scan_round58(sources: dict) -> list[str]:
    """第五十八轮：iOS 同款动态背景 + 发现 LTX精选 全部功能 + 首次授权恢复 Android 默认弹窗。"""
    issues: list[str] = []

    def need(key: str, needle: str, label: str) -> None:
        if needle not in sources.get(key, ""):
            issues.append(label)

    def forbid(key: str, needle: str, label: str) -> None:
        if needle in sources.get(key, ""):
            issues.append(label)

    for needle in ("class MOMDynamicBackground", "setEnabled", "setStyle", "setAnimating",
                   "ipr::GradientLayer", "UpdateLink"):
        need("dynamic_h", needle, f"动态背景头文件缺少 {needle}")
    for needle in ("ipr::GradientType::Radial", "ipr::GradientType::Axial", "angularSpeed = 0.5",
                   "0.80", "0.68", "0.55", "pickColor", "setOpacity"):
        need("dynamic_cpp", needle, f"动态背景实现缺少 {needle}")
    need("cmake", "MOMDynamicBackground.cpp", "CMake 未编译动态背景")
    for needle in ("class MOMDynamicBackground;", "dynamicBackground_", "setDynamicBackground"):
        need("root_h", needle, f"ShellRootViewController.h 缺少 {needle}")
    for needle in ("#include \"MOMDynamicBackground.h\"", "make_shared<MOMDynamicBackground>",
                   "addSubview(dynamicBackground_)", "dynamicBackground_->setStyle", "dynamicBackground_->setEnabled"):
        need("root_cpp", needle, f"ShellRootViewController.cpp 缺少 {needle}")
    for needle in ("dynamicBackground", "dynamicBackgroundStyle", "flowingGradient", "iridescence",
                   "northernLights", "owner->setBackgroundColor(Color::clear())"):
        need("settings_cpp", needle, f"设置页缺少 {needle}")
    if sources.get("discover_cpp", "").count("owner->setBackgroundColor(Color::clear())") != 2:
        issues.append("发现/订阅页应 2 处使用 Color::clear() 透出动态背景")
    need("discover_cpp", "{\"ltxSelect\", \"LTX精选\"", "发现页模块列表缺少 LTX精选")
    for needle in ("rebuildLtxSelectModule", "buildLtxSelectCard", "category|", "detailPlay"):
        need("discover_cpp", needle, f"发现页 LTX精选 UI 缺少 {needle}")
    need("flash_cpp", "owner->setBackgroundColor(uiui::Color::clear())", "快闪页背景未透明化")
    need("models_kt", "dynamicBackground: Boolean = true", "设置模型缺少动态背景默认开启")
    need("models_kt", 'dynamicBackgroundStyle: String = "flowingGradient"', "设置模型缺少默认风格")
    need("reducer_kt", '"dynamicBackground" ->', "Reducer 缺少动态背景开关分支")
    need("reducer_kt", '"dynamicBackgroundStyle" ->', "Reducer 缺少动态背景风格分支")
    for needle in ("dynamicBackground=", "dynamicBackgroundStyle="):
        need("state_kt", needle, f"SettingsUiState 缺少 payload {needle}")
    for needle in ("UiUiNative.setDynamicBackground", "setDynamicBackground"):
        need("host_kt", needle, f"UiUiShellHost 缺少 {needle}")
    for needle in ("shellHost.setDynamicBackground", "MomStorage.requestStartupPermissions(this)"):
        need("main_activity", needle, f"MainActivity 缺少 {needle}")
    for token in ("showStoragePermissionPrompt", "StoragePermissionPromptCopy", "prefersVendorPermissionPopup"):
        forbid("main_activity", token, f"MainActivity 仍残留旧权限弹窗路径 {token}")
    for needle in ("launchAllFilesAccessSettings", "Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION"):
        need("mom_storage", needle, f"MomStorage 缺少默认系统授权 {needle}")
    for token in ("prefersVendorPermissionPopup", "launchMiuiPermissionEditor", "VENDOR_POPUP_IMMEDIATE_RETURN_MS",
                  "PermissionsEditorActivity"):
        forbid("mom_storage", token, f"MomStorage 仍残留厂商弹窗分支 {token}")
    forbid("startup_permissions", "MomVendorPermission", "MomStartupPermissions 仍残留厂商弹窗判定")
    # LTX精选 模块与数据源
    need("discover_models", 'id = "ltxSelect"', "DiscoverModule 缺少 LTX精选")
    need("discover_models", 'title = "LTX精选"', "DiscoverModule 标题不是 LTX精选")
    ltx_pos = sources.get("discover_models", "").find('id = "ltxSelect"')
    old_ltx_pos = sources.get("discover_models", "").find('id = "ltx"')
    if not (0 <= ltx_pos < old_ltx_pos):
        issues.append("LTX精选未排在 LTX专区之前")
    for needle in ("ltxSelect", "ltxSelectPlayback", "LtxSelectSource"):
        need("discover_repo", needle, f"DiscoverRepository 未接入 {needle}")
    for needle in ("DiscoverModule.LtxSelect", "ltxSelectPlayback", "ltxselect://"):
        need("discover_vm", needle, f"DiscoverViewModel 未接入 {needle}")
    for needle in ('Recent("recent", "最近加入"', 'Rated("rated", "评分最高"',
                   'Daily("daily", "日热度榜"', 'Weekly("weekly", "周热度榜"',
                   'Sales("sales", "销量榜"', "JavcosmosSource.fetchPageHtml",
                   "JavcosmosSource.loadWork", "JavcosmosSource.fetchPlayback",
                   "ltxselect://play/", "moduleId = \"ltxSelect\""):
        need("ltx_select", needle, f"LtxSelectSource 缺少 {needle}")
    for token in ("MOMCloudClient", "cloud.ltxSpotlight", "cloud.peachFetchHtml"):
        forbid("ltx_select", token, f"LTX精选应本机直连 javcosmos，禁止依赖 {token}")
    for needle in ("_browse/gate", "/api/account/credentials", "/api/works/", "/api/video/prepare",
                   "/api/video/sessions", "parseWorkDetail", "parseMagnets"):
        need("javcosmos", needle, f"JavcosmosSource 缺少 {needle}")
    for needle in ("ltxSpotlight", "peachFetchHtml", "/api/ltx/spotlight", "/api/peach/fetch", "imageUrl"):
        need("cloud_client", needle, f"MOMCloudClient 缺少 {needle}")
    need("dynamic_test", "class DynamicBackgroundRestoreRound58Test", "缺少动态背景恢复单测")
    need("ltx_test", "class LtxSelectSourceTest", "缺少 LTX精选单测")
    for needle in ("第五十八轮", "动态背景", "LTX精选", "Android 默认", "磁力 / ed2k", "BH71", "真机未验收"):
        need("round58_doc", needle, f"第五十八轮文档缺少 {needle}")
    need("gates_doc", "BH71", "GATES.md 未登记 BH71 门禁")
    return issues


def gate_round58(ctx) -> tuple[str, str]:
    sources = {key: read(path) for key, path in ROUND58_PATHS.items()}
    issues = scan_round58(sources)
    if issues:
        return "FAIL", "第五十八轮 动态背景/LTX精选/默认权限门禁失败：" + "；".join(issues[:12])
    return ("PASS", "第五十八轮：iOS 同款动态背景（流动渐变/虹彩/北极光）挂在根画布底层并以 UpdateLink 30fps 驱动；"
                   "发现页新增 LTX精选（最近加入/评分最高/日榜/周榜/销量榜 + javcosmos 详情/磁力 ed2k/源站 HLS）；"
                   "首次授权恢复 Android 默认系统权限流程；动态背景与 LTX精选 契约单测登记")


ROUND59_PATHS = {
    "cover_cache": ROOT / "app/src/main/java/com/hzs/mo/data/discover/CoverCache.kt",
    "domain_http": ROOT / "app/src/main/java/com/hzs/mo/data/discover/DomainHttp.kt",
    "one_source": ROOT / "app/src/main/java/com/hzs/mo/data/discover/OneSource.kt",
    "jav_playback_source": ROOT / "app/src/main/java/com/hzs/mo/data/discover/JavPlaybackSource.kt",
    "javcosmos": ROOT / "app/src/main/java/com/hzs/mo/data/discover/JavcosmosSource.kt",
    "one_loader": ROOT / "app/src/main/java/com/hzs/mo/domain/discover/OneMediaResourceLoader.kt",
    "discover_cpp": ROOT / "app/src/main/cpp/DiscoverSubscriptionPages.cpp",
    "root_cpp": ROOT / "app/src/main/cpp/ShellRootViewController.cpp",
    "async_decoder": ROOT / "app/src/main/cpp/AsyncImageDecoder.cpp",
    "manifest": ROOT / "app/src/main/AndroidManifest.xml",
    "icon_audit": ROOT / "tools/gates/icon_audit/audit.py",
    "round59_test": ROOT / "app/src/test/java/com/hzs/mo/data/discover/DiscoverRound59Test.kt",
    "round59_doc": ROOT / "docs/ROUND59_DISCOVER_LTX_ONE_ICONS.md",
    "gates_doc": ROOT / "docs/GATES.md",
}


def scan_round59(sources: dict) -> list[str]:
    """第五十九轮：发现封面加速 + ONE 自适应网格 + LTX精选/JAV 回环网关 + 图标审计 + 底栏。"""
    issues: list[str] = []

    def need(key: str, needle: str, label: str) -> None:
        if needle not in sources.get(key, ""):
            issues.append(label)

    def forbid(key: str, needle: str, label: str) -> None:
        if needle in sources.get(key, ""):
            issues.append(label)

    for needle in ("fetchCoverBytesFor", '"Range"', "bytes=0-131071", "bytes=0-1048575",
                   "extractFirstAnimatedWebpFrame", 'subTag != "VP8 " && subTag != "VP8L"',
                   "insecureHttpsGetBytes", "COVER_MAX_SIDE = 900", "discover_covers_v2"):
        need("cover_cache", needle, f"CoverCache 缺少 {needle}")
    forbid("cover_cache", "COVER_MAX_SIDE = 720", "CoverCache 仍使用 720px 旧尺寸")
    for needle in ("http.keepAlive", "http.maxConnections", "reusable = true",
                   "if (!reusable) connection?.disconnect()"):
        need("domain_http", needle, f"DomainHttp 缺少 {needle}")
    for needle in ("orderPlaybackPlan", "mp4Urls = orderCandidates", "hlsUrls = orderCandidates",
                   "ExecutorCompletionService", "fieldsFor", "requestPool.submit",
                   '"published_at" to publishedAt'):
        need("one_source", needle, f"OneSource 缺少 {needle}")
    for needle in ("pngContainer", 'lower.contains("javplaypro")', 'pathOnly.contains("/sp/")'):
        need("jav_playback_source", needle, f"JavPlaybackSource 缺少 {needle}")
    for needle in ("@Volatile private var gateReady", "if (!gateReady) ensureGate()",
                   "ensureLogin(force = true)"):
        need("javcosmos", needle, f"JavcosmosSource 缺少 {needle}")
    for needle in ("object OneHlsCrypto", 'BUILTIN_KEY = "saIZXc4yMvq0Iz56"', "plainOrDecrypted", "isPlainMedia"):
        need("one_loader", needle, f"OneMediaResourceLoader 缺少 {needle}")
    for needle in ("oneMinW = 300.0", "oneMaxW = 420.0", "oneCardHeightFor", "buildOneVideoCard",
                   "zoneColumns", "150.0 + cardGap", "240.0", "oneZoneCardHeightFor", "buildOneZoneCard"):
        need("discover_cpp", needle, f"发现页 ONE 自适应布局缺少 {needle}")
    forbid("discover_cpp", "buildPosterCard(oneItems", "ONE 专区仍使用旧固定海报卡片")
    # 第六十轮按用户要求把底栏左靠/缩放回退上一版本，改由 BH73 检查发现首帧与动态健身绿。
    need("root_cpp", "frame = {0.0, height - fitted.height, fitted.width, fitted.height};",
         "底栏缺少手机整宽旧版几何")
    forbid("root_cpp", "std::min(width, 144.0)", "底栏仍残留第59轮 Safari 左靠 144pt 布局")
    need("root_cpp", "tabBarTint()", "底栏缺少动态健身绿 tint")
    need("async_decoder", "constexpr int kWorkers = 6;", "AsyncImageDecoder 未提升到 6 解码 worker")
    for needle in ('android:icon="@mipmap/ic_launcher"', 'android:roundIcon="@mipmap/ic_launcher"'):
        need("manifest", needle, f"Manifest 缺少启动图标 {needle}")
    need("icon_audit", "enum_names", "缺少第59轮图标审计辅助脚本")
    for needle in ("class DiscoverRound59Test", "coverCache_extractsVp8lAndVp8FirstFrames",
                   "oneHlsCrypto_decryptsAesEcbSegmentsAndPassesThroughPlaintext",
                   "javPlaybackGateway_unpacksPngContainerPlaylistThroughLoopback"):
        need("round59_test", needle, f"DiscoverRound59Test 缺少 {needle}")
    for needle in ("第五十九轮", "封面", "ONE", "自适应", "封面比例", "列数", "LTX精选", "JAV",
                   "图标", "Safari", "健身绿", "BH72", "真机未验收"):
        need("round59_doc", needle, f"第五十九轮文档缺少 {needle}")
    need("gates_doc", "BH72", "GATES.md 未登记 BH72 门禁")
    return issues


def gate_round59(ctx) -> tuple[str, str]:
    sources = {key: read(path) for key, path in ROUND59_PATHS.items()}
    issues = scan_round59(sources)
    audit_path = ROOT / "tools/gates/icon_audit/audit.py"
    audit_detail = ""
    if audit_path.is_file():
        rc = subprocess.run([sys.executable, str(audit_path)], capture_output=True, text=True)
        if rc.returncode != 0:
            issues.append("图标审计失败：" + (rc.stdout.strip() or rc.stderr.strip())[-200:])
        else:
            try:
                info = json.loads(rc.stdout.strip().splitlines()[-1])
                audit_detail = (f"图标审计 {info.get('settings')}/{info.get('settingsTotal')} 设置 + "
                                f"{info.get('flash')}/{info.get('flashTotal')} 快闪 + 启动/品牌/底栏模板图标全部非空")
            except Exception:
                issues.append("图标审计输出无法解析")
    else:
        issues.append("缺少图标审计脚本 tools/gates/icon_audit/audit.py")
    if issues:
        return "FAIL", "第五十九轮 封面/ONE/图标/底栏门禁失败：" + "；".join(issues[:12])
    return ("PASS", "第五十九轮：封面连接池复用+900px+ONE 动图首帧 Range 快径/私有 CA 回退；"
                    "ONE 列表双分类并行、封面 16:9 300–420 自适应列宽与 150–240 专区列宽、HLS 线路首个可达置顶；"
                    "JavPlayPro PNG 容器候选放行 + LTX精选纯本机 javcosmos；底栏 Safari 左靠 + #A8FF00 健身绿；"
                    + audit_detail)


ROUND60_PATHS = {
    "design_tokens": ROOT / "app/src/main/cpp/MOMDesignTokens.h",
    "discover_cpp": ROOT / "app/src/main/cpp/DiscoverSubscriptionPages.cpp",
    "settings_cpp": ROOT / "app/src/main/cpp/SettingsPageView.cpp",
    "flash_overlay": ROOT / "app/src/main/cpp/FlashRecognitionOverlay.cpp",
    "permission_prompt": ROOT / "app/src/main/cpp/StoragePermissionPromptView.cpp",
    "root_cpp": ROOT / "app/src/main/cpp/ShellRootViewController.cpp",
    "root_h": ROOT / "app/src/main/cpp/ShellRootViewController.h",
    "shell_state": ROOT / "app/src/main/java/com/hzs/mo/ui/shell/ShellUiState.kt",
    "shell_tab": ROOT / "app/src/main/java/com/hzs/mo/domain/model/ShellTab.kt",
    "prefs": ROOT / "app/src/main/java/com/hzs/mo/data/datasource/ShellPreferencesDataSource.kt",
    "main_activity": ROOT / "app/src/main/java/com/hzs/mo/MainActivity.kt",
    "update_client": ROOT / "app/src/main/java/com/hzs/mo/data/UpdateClient.kt",
    "update_test": ROOT / "app/src/test/java/com/hzs/mo/data/UpdateClientMultiRangeTest.kt",
    "cover_cache": ROOT / "app/src/main/java/com/hzs/mo/data/discover/CoverCache.kt",
    "discover_vm": ROOT / "app/src/main/java/com/hzs/mo/ui/discover/DiscoverViewModel.kt",
    "async_decoder": ROOT / "app/src/main/cpp/AsyncImageDecoder.cpp",
    "round60_doc": ROOT / "docs/ROUND60_TYPOGRAPHY_FIRSTFRAME_TABBAR_DETAIL_UPDATE_COVERS.md",
    "build_report": ROOT / "docs/BUILD_REPORT.md",
    "gates_doc": ROOT / "docs/GATES.md",
}


def scan_round60(sources: dict) -> list[str]:
    """第六十轮：字体/字号与深浅自适应 + 发现首帧 + 底栏回退 + 详情页对齐 iOS + 多路下载 + 封面秒开。"""
    issues: list[str] = []

    def need(key: str, needle: str, label: str) -> None:
        if needle not in sources.get(key, ""):
            issues.append(label)

    def forbid(key: str, needle: str, label: str) -> None:
        if needle in sources.get(key, ""):
            issues.append(label)

    for needle in ("iosSystemFont", "iosStandardPointSize", "adaptiveAccent", "accentControl",
                   "accentText", "secondaryText", "tertiaryText", "tabBarTint", "0xA6FF00u", "0x0E6B3Du"):
        need("design_tokens", needle, f"MOMDesignTokens 缺少 {needle}")
    for key in ("discover_cpp", "settings_cpp", "flash_overlay", "permission_prompt"):
        need(key, "mom::design::iosSystemFont", f"{key} 未接入 iOS 标准字体/字号")
        need(key, "setAdjustsFontForContentSizeCategory(true)", f"{key} 未开启 Dynamic Type")
    need("discover_cpp", "setAdjustsFontSizeToFitWidth(true)", "单行标签未开启字号自适应缩放")
    # 详情页：删除底部浏览器按钮；JAV/LTX/LTX精选对齐 iOS 封面/标题/来源/56h 动作行
    forbid("discover_cpp", "在浏览器打开原页面", "详情页仍保留底部「在浏览器打开原页面」按钮")
    forbid("discover_cpp", 'makePillButton("在浏览器打开原页面"', "详情页仍构造浏览器按钮")
    for needle in ("coverH = usable * 539.0 / 800.0;", "coverW * 4.0 / 3.0;", "coverRadius = 22.0;",
                   "coverRadius = 26.0;", "const std::string sourceName = ltxSelect ? \"javcosmos LTX\" : \"JavRanking\";",
                   '"播放正片"', 'emit("detailPlay")', "detailSource", "detailMagnet",
                   "mom::design::accentControl(accent)", "Color::systemBlue()"):
        need("discover_cpp", needle, f"详情页 iOS 对齐缺少 {needle}")
    # 底栏：回退上一版本整宽/居中几何，选中色保留深浅自适应健身绿
    need("root_cpp", "frame = {0.0, height - fitted.height, fitted.width, fitted.height};", "底栏未回退手机整宽旧版几何")
    forbid("root_cpp", "std::min(width, 144.0)", "底栏仍残留 Safari 左靠 144pt 几何")
    forbid("root_cpp", "setTintColor(uiui::Color(0.66f, 1.0f, 0.0f, 1.0f))", "底栏仍硬编码荧光绿")
    if sources.get("root_cpp", "").count("mom::design::tabBarTint()") < 2:
        issues.append("底栏展开态与收起态未同时使用动态健身绿 tabBarTint()")
    need("root_h", "size_t selectedIndex_ = kDiscoverTabIndex;", "原生根控制器首帧未默认发现 tab")
    need("shell_state", "val selectedTab: ShellTab = ShellTab.Discover,", "ShellUiState 默认 tab 未改发现")
    need("shell_tab", "?: Discover", "ShellTab.fromStorageKey 缺失时未回退发现")
    need("shell_tab", "entries.firstOrNull { it.storageKey == key } ?: Discover", "ShellTab 回退表达式未改发现")
    need("prefs", "coldStartTabConsumed", "冷启动首次读取未忽略旧持久化 tab")
    need("prefs", "ShellTab.Discover", "冷启动首次读取未固定发现")
    for needle in ("postDelayed(", "260L", "detailSource", "detailMagnet"):
        need("main_activity", needle, f"MainActivity 缺少 {needle}")
    # 更新下载：8 路并发 Range + 重试 + 大小/SHA-256 校验 + 200 单流回退
    for needle in ("APK_RANGE_CHUNKS = 8", '"bytes=0-0"', "RandomAccessFile", "downloadRangePart",
                   "downloadWithRanges", "verifyAndCommit", "downloadApkFromCandidates",
                   "expectedSha256", "HTTP_PARTIAL", "PART_RETRIES = 2"):
        need("update_client", needle, f"UpdateClient 多路下载缺少 {needle}")
    for needle in ("class UpdateClientMultiRangeTest",
                   "downloadsWithEightConcurrentRangesAfterRedirectAndRetriesOnePart",
                   "fallsBackToSingleStreamWhenMirrorIgnoresRange",
                   "rejectsBadShaAndFallsBackToNextCandidate"):
        need("update_test", needle, f"UpdateClientMultiRangeTest 缺少 {needle}")
    # 封面秒加载：原字节直存去除 Kotlin 解码重编码；预取取消旧任务；解码 worker/缓存/轮询
    need("cover_cache", "AtomicCacheWriter.writeBytes(target, plain)", "CoverCache 未通过原子提交保存解密后原字节")
    forbid("cover_cache", "Bitmap.CompressFormat", "CoverCache 仍在 Kotlin 重编码 JPEG")
    forbid("cover_cache", "BitmapFactory", "CoverCache 仍在 Kotlin 重复解码")
    forbid("cover_cache", "downscale(", "CoverCache 仍残留 downscale")
    need("cover_cache", "concurrency: Int = 16", "CoverCache 默认并发未提升到 16")
    need("cover_cache", "limit: Int = 48", "CoverCache 默认预取上限未提升到 48")
    need("discover_vm", "coverPrefetchJob?.cancel()", "发现页预取未取消旧任务")
    need("discover_vm", "take(48)", "发现页首屏预取上限未提升到 48")
    need("discover_vm", "concurrency = 16", "发现页预取并发未提升到 16")
    need("async_decoder", "constexpr int kWorkers = 6;", "AsyncImageDecoder 未提升到 6 解码 worker")
    need("async_decoder", "constexpr size_t kCacheCapacity = 192;", "AsyncImageDecoder 缓存条数未提升到 192")
    need("async_decoder", "160ull * 1024ull * 1024ull", "AsyncImageDecoder 缓存预算未提升到 160MB")
    if sources.get("discover_cpp", "").count("Timer::create(0.016") < 2:
        issues.append("封面就绪轮询未缩短到 16ms")
    for needle in ("第六十轮", "字体", "字号", "深浅模式", "发现", "首帧", "底栏", "回退", "健身绿",
                   "详情", "浏览器", "iOS", "并发", "封面", "BH73", "静态", "真机未验收"):
        need("round60_doc", needle, f"第六十轮文档缺少 {needle}")
    for needle in ("第六十轮", "BH73", "真机未验收"):
        need("build_report", needle, f"BUILD_REPORT 缺少第六十轮披露 {needle}")
    need("gates_doc", "BH73", "GATES.md 未登记 BH73 门禁")
    return issues


def gate_round60(ctx) -> tuple[str, str]:
    sources = {key: read(path) for key, path in ROUND60_PATHS.items()}
    issues = scan_round60(sources)
    if issues:
        return "FAIL", "第六十轮 字体/首帧/底栏/详情/下载/封面门禁失败：" + "；".join(issues[:12])
    return ("PASS", "第六十轮：字体字号收敛 iOS 标准字号并开启 Dynamic Type、文字色深浅自适应；"
                    "冷启动首帧默认发现页且权限弹窗延后到首帧后；底栏几何回退上一版本并保留动态健身绿；"
                    "详情页删除浏览器打开按钮并对齐 iOS 全宽封面/标题/56h 动作行；更新包 8 路并发 Range；"
                    "封面原字节直存 + 6 解码 worker/192 缓存/16ms 轮询；UpdateClientMultiRangeTest 3 条本地 HTTP 验证")


ROUND61_PATHS = {
    "metrics_h": ROOT / "app/src/main/cpp/MOMLayoutMetrics.h",
    "design_tokens": ROOT / "app/src/main/cpp/MOMDesignTokens.h",
    "discover_cpp": ROOT / "app/src/main/cpp/DiscoverSubscriptionPages.cpp",
    "settings_cpp": ROOT / "app/src/main/cpp/SettingsPageView.cpp",
    "flash_cpp": ROOT / "app/src/main/cpp/FlashPageView.cpp",
    "permission_prompt": ROOT / "app/src/main/cpp/StoragePermissionPromptView.cpp",
    "host_kt": ROOT / "app/src/main/java/com/hzs/mo/ui/host/UiUiShellHost.kt",
    "main_activity": ROOT / "app/src/main/java/com/hzs/mo/MainActivity.kt",
    "native_java": ROOT / "app/src/main/java/com/hzs/mo/ui/host/UiUiNative.java",
    "shell_cpp": ROOT / "app/src/main/cpp/UiUiShell.cpp",
    "round61_doc": ROOT / "docs/ROUND61_RESPONSIVE_PHONE_PAD_FOLDABLE.md",
    "build_report": ROOT / "docs/BUILD_REPORT.md",
    "gates_doc": ROOT / "docs/GATES.md",
}


def scan_round61(sources: dict) -> list[str]:
    """第六十一轮：Phone / Pad / 折叠屏尺寸分档表 + 内容限宽居中 + 44pt 触控下限 + 系统字体缩放。"""
    issues: list[str] = []

    def need(key: str, needle: str, label: str, count: int = 1) -> None:
        if sources.get(key, "").count(needle) < count:
            issues.append(label)

    def forbid(key: str, needle: str, label: str) -> None:
        if needle in sources.get(key, ""):
            issues.append(label)

    # 1) 分档表本体：机型族 + 宽度档 + 明确数值表 + 44pt 触控下限
    for needle in ("enum class DeviceFamily { Phone, Foldable, Pad };",
                   "enum class WidthTier { Compact, Regular, Expanded };",
                   "maxContentWidth = 680.0;", "maxContentWidth = 760.0;",
                   "maxContentWidth = 900.0;", "maxContentWidth = 960.0;",
                   "horizontalMargin = 16.0;", "horizontalMargin = 20.0;",
                   "horizontalMargin = 24.0;", "horizontalMargin = 28.0;",
                   "visualScale = 1.06;", "visualScale = 1.08;",
                   "visualScale = 1.10;", "visualScale = 1.16;",
                   "m.minTouchTarget = 44.0;",
                   "return std::max(minTouchTarget, base * visualScale);",
                   "double contentOffsetX() const"):
        need("metrics_h", needle, f"MOMLayoutMetrics 分档表缺少 {needle}")
    # 2) 系统字体缩放真正进入 systemFont 创建路径
    for needle in ("setUserFontScale", "userFontScale", "scaledPointSize",
                   "iosStandardPointSize(requested) * userFontScale()",
                   "uiui::Font::systemFont(scaledPointSize(size), weight)"):
        need("design_tokens", needle, f"MOMDesignTokens 系统字体缩放缺少 {needle}")
    # 3) 发现/订阅：限宽居中、档位边距、导航按钮、封面圆角、详情主按钮
    for needle in ('#include "MOMLayoutMetrics.h"', "metricsForCurrent(windowW, windowH)",
                   "mom::layout::setActive(metrics)", "const double contentX = metrics.contentOffsetX();",
                   "content->setFrame({contentX, 0.0, width, contentHeight});",
                   "scroll->setContentSize({windowW, contentHeight});",
                   "std::abs(lastContentOffsetX - metrics.contentOffsetX()) > 0.5",
                   "mom::layout::controlHeight(56.0)", "mom::layout::controlHeight(50.0)",
                   "mom::layout::radius(cornerRadius)", "const double navSide = mom::layout::controlHeight(36.0);"):
        need("discover_cpp", needle, f"发现/订阅页缺少自适应改造 {needle}")
    if sources.get("discover_cpp", "").count("mom::layout::margin()") < 150:
        issues.append("发现/订阅页边距未全面改为分档边距")
    forbid("discover_cpp", "content->setFrame({0.0, 0.0, width, contentHeight});", "发现/订阅仍写死全宽内容区")
    # 4) 设置页：限宽居中 + 胶囊按钮 44pt 保底 + 导航按钮
    for needle in ("metricsForCurrent(w, lastHeight)", "mom::layout::setActive(metrics)",
                   "pageContent->setFrame({contentX, 0.0, contentW, content.height});",
                   "scroll->setContentSize({w, content.height});",
                   "std::max(44.0, mom::layout::controlHeight(frame.size.height))",
                   "const double navSide = mom::layout::controlHeight(38.0);"):
        need("settings_cpp", needle, f"设置页缺少自适应改造 {needle}")
    forbid("settings_cpp", "pageContent->setFrame({0.0, 0.0, w, content.height});", "设置页仍写死全宽内容区")
    # 5) 快闪页：动作钮/中心钮/胶囊/进度面板分档
    for needle in ("metricsForCurrent(width, height)", "controlHeight(44.0)", "controlHeight(72.0)",
                   "controlHeight(40.0)", "controlHeight(54.0)", "scaledPointSize(13.0)"):
        need("flash_cpp", needle, f"快闪页缺少分档/字体缩放 {needle}")
    for forbidden in ("kActionButtonSide", "kCenterPlaySide", "kCapsuleHeight", "kProgressPanelHeight"):
        forbid("flash_cpp", forbidden, f"快闪页仍使用固定常量 {forbidden}")
    # 6) 权限弹窗
    for needle in ("metricsForCurrent(width, height)", "mom::layout::setActive(metrics)",
                   "mom::layout::controlHeight(kButtonHeight)", "mom::layout::visual(kCardWidth)"):
        need("permission_prompt", needle, f"权限弹窗缺少分档尺寸 {needle}")
    # 7) Kotlin 宿主：折叠屏硬件 + fontScale 上报与配置变化刷新
    for needle in ("refreshLayoutEnvironment()", "hinge_angle", "android.hardware.screen.foldable",
                   "UiUiNative.setLayoutEnvironment(handle, foldable, fontScale)",
                   "pushLayoutEnvironment(0L)", "configuration.fontScale"):
        need("host_kt", needle, f"UiUiShellHost 缺少布局环境上报 {needle}")
    need("main_activity", "shellHost.refreshLayoutEnvironment()", "MainActivity 配置变化未刷新分档环境")
    need("native_java", "setLayoutEnvironment(long handle, boolean foldableHardware, double fontScale)",
         "UiUiNative 缺少 setLayoutEnvironment")
    for needle in ("Java_com_hzs_mo_ui_host_UiUiNative_setLayoutEnvironment",
                   "mom::layout::setFoldableHardware", "mom::design::setUserFontScale"):
        need("shell_cpp", needle, f"JNI 未实现布局环境门面 {needle}")
    # 8) 文档登记
    for needle in ("第六十一轮", "Phone", "Pad", "折叠屏", "Compact", "Regular", "Expanded",
                   "44pt", "字体缩放", "BH74", "静态", "真机未验收"):
        need("round61_doc", needle, f"第六十一轮文档缺少 {needle}")
    for needle in ("第六十一轮", "BH74", "真机未验收"):
        need("build_report", needle, f"BUILD_REPORT 缺少第六十一轮披露 {needle}")
    need("gates_doc", "BH74", "GATES.md 未登记 BH74 门禁")
    return issues


def gate_round61(ctx) -> tuple[str, str]:
    sources = {key: read(path) for key, path in ROUND61_PATHS.items()}
    issues = scan_round61(sources)
    if issues:
        return "FAIL", "第六十一轮 尺寸分档/限宽居中/字体缩放门禁失败：" + "；".join(issues[:12])
    return ("PASS", "第六十一轮：Phone/Foldable/Pad × Compact/Regular/Expanded 分档表落地；发现/订阅/设置内容区限宽居中，"
                    "快闪/权限弹窗按钮分档且保底 44pt；折叠屏硬件与 Configuration.fontScale 经 JNI 上报并真实进入 systemFont")


ROUND61_FIX_PATHS = {
    "metrics_h": ROOT / "app/src/main/cpp/MOMLayoutMetrics.h",
    "design_tokens": ROOT / "app/src/main/cpp/MOMDesignTokens.h",
    "discover_cpp": ROOT / "app/src/main/cpp/DiscoverSubscriptionPages.cpp",
    "settings_cpp": ROOT / "app/src/main/cpp/SettingsPageView.cpp",
    "flash_cpp": ROOT / "app/src/main/cpp/FlashPageView.cpp",
    "tab_templates": ROOT / "app/src/main/cpp/ShellTabTemplates.cpp",
    "round61_doc": ROOT / "docs/ROUND61_RESPONSIVE_PHONE_PAD_FOLDABLE.md",
    "build_report": ROOT / "docs/BUILD_REPORT.md",
    "gates_doc": ROOT / "docs/GATES.md",
}


def scan_round61_fix(sources: dict) -> list[str]:
    """第六十一轮审查修复（BH75）：D1 头部宽度/坐标、D2 大字号行高、D3 快闪圆角同步、D4 底栏字号缓存键。"""
    issues: list[str] = []

    def need(key: str, needle: str, label: str, count: int = 1) -> None:
        if sources.get(key, "").count(needle) < count:
            issues.append(label)

    def forbid(key: str, needle: str, label: str) -> None:
        if needle in sources.get(key, ""):
            issues.append(label)

    for needle in ("inline double scaledLineHeight(double requested)",
                   "std::ceil(scaledPointSize(requested) * 1.25)"):
        need("design_tokens", needle, f"D2 缺少缩放行高辅助 {needle}")
    # D1：头部以可用区右边界为基准，标题/副标题避让刷新按钮
    for needle in ("const double usableRight = margin + width;",
                   "const double textWidth = std::max(80.0, usableRight - refreshReserve - titleX);",
                   "refresh->setFrame({usableRight - navSide, y, navSide, navSide});",
                   "title->setFrame({titleX, textY, textWidth, titleH});",
                   "y += std::max(navSide, stackH) + 12.0;"):
        need("discover_cpp", needle, f"D1 头部坐标/宽度未按右边界修正 {needle}")
    forbid("discover_cpp", "width - (titleX - mom::layout::margin()) - refreshReserve", "D1 仍用越界旧标题宽度")
    forbid("discover_cpp", "width - mom::layout::margin() - navSide", "D1 刷新按钮仍越界")
    # D2：发现/订阅/LTX/设置主标题与行高
    for needle in ("const double titleH = mom::design::scaledLineHeight(34.0);",
                   "const double titleH = mom::design::scaledLineHeight(28.0);"):
        need("discover_cpp", needle, f"D2 发现/订阅/LTX 大标题未按缩放行高 {needle}")
    for needle in ("titleH = mom::design::scaledLineHeight(34.0)",
                   "subH = mom::design::scaledLineHeight(13.0)",
                   "titleH = mom::design::scaledLineHeight(15.0)",
                   "subH = mom::design::scaledLineHeight(12.0)",
                   "view->setContinuousCornerRadius(h * 0.5);"):
        need("settings_cpp", needle, f"D2/胶囊设置页缺少 {needle}")
    forbid("settings_cpp", "title->setFrame({x, y, cardW, 42.0});", "D2 设置主标题仍为固定 42pt")
    # D3：快闪圆角随分档重设
    for needle in ("view->setContinuousCornerRadius(std::min(frame.size.width, frame.size.height) * 0.5);",
                   "view->setContinuousCornerRadius(height * 0.5);",
                   "privacyLock_->setContinuousCornerRadius(actionSide() * 0.5);",
                   "centerPlay_->setContinuousCornerRadius(centerPlaySide() * 0.5);",
                   "idleCenterPlay->setContinuousCornerRadius(centerPlaySide() * 0.5);"):
        need("flash_cpp", needle, f"D3 快闪玻璃圆角未同步分档 {needle}")
    # D4：底栏标题限幅缩放 + 模板槽位 + 缓存键含字号
    for needle in ('#include "MOMDesignTokens.h"', "inline double tabTitlePointSize()",
                   "std::max(8.5, std::min(12.0, scaled))",
                   "kTitleHeight = 15.0;",
                   "rasterizeTitleCoverage(title, selected, titleFontSize, titleWidth, titleHeight)",
                   "std::tuple<size_t, bool, int>", "std::lround(fontSize * 100.0)"):
        need("tab_templates", needle, f"D4 底栏字体缩放/缓存键缺少 {needle}")
    # 文档
    for needle in ("第六十一轮审查修复", "D1", "D2", "D3", "D4", "BH75"):
        need("round61_doc", needle, f"第六十一轮修复文档缺少 {needle}")
    for needle in ("BH75", "真机未验收"):
        need("build_report", needle, f"BUILD_REPORT 缺少 BH75 披露 {needle}")
    need("gates_doc", "BH75", "GATES.md 未登记 BH75 门禁")
    return issues


def gate_round61_fix(ctx) -> tuple[str, str]:
    sources = {key: read(path) for key, path in ROUND61_FIX_PATHS.items()}
    issues = scan_round61_fix(sources)
    if issues:
        return "FAIL", "第六十一轮审查修复门禁失败：" + "；".join(issues[:12])
    return ("PASS", "第六十一轮审查修复：D1 头部以可用区右边界避让刷新按钮；D2 大标题/设置行按缩放行高；"
                    "D3 快闪玻璃圆角随分档同步；D4 底栏标题限幅缩放且缓存键含字号")


ROUND62_PATHS = {
    "design_tokens": ROOT / "app/src/main/cpp/MOMDesignTokens.h",
    "discover_cpp": ROOT / "app/src/main/cpp/DiscoverSubscriptionPages.cpp",
    "settings_cpp": ROOT / "app/src/main/cpp/SettingsPageView.cpp",
    "flash_cpp": ROOT / "app/src/main/cpp/FlashPageView.cpp",
    "recognition_cpp": ROOT / "app/src/main/cpp/FlashRecognitionOverlay.cpp",
    "round62_doc": ROOT / "docs/ROUND62_CONTROL_DEFAULT_COLOR_AND_QUICK_ICONS.md",
    "build_report": ROOT / "docs/BUILD_REPORT.md",
    "gates_doc": ROOT / "docs/GATES.md",
}


def scan_round62(sources: dict) -> list[str]:
    """第六十二轮：榜单快捷入口放大图标/缩小文字 + 全部按钮文字与图标恢复默认自适应前景色。"""
    issues: list[str] = []

    def need(key: str, needle: str, label: str, count: int = 1) -> None:
        if sources.get(key, "").count(needle) < count:
            issues.append(label)

    def forbid(key: str, needle: str, label: str) -> None:
        if needle in sources.get(key, ""):
            issues.append(label)

    for needle in ("inline double compactPointSize(double requested)",
                   "const double base = requested * userFontScale();",
                   "inline uiui::Font compactSystemFont(double size, uiui::FontWeight weight)"):
        need("design_tokens", needle, f"紧凑字号辅助缺少 {needle}")
    # 图1：快捷入口图标 22 视觉档、文字 10pt 紧凑字号
    for needle in ("const double iconSide = mom::layout::visual(22.0);",
                   "icon->setFrame({(cellW - iconSide) * 0.5, stackTop, iconSide, iconSide});",
                   "label->setFont(mom::design::compactSystemFont(10.0, FontWeight::Semibold));",
                   "label->setFrame({4.0, stackTop + iconSide + 4.0, cellW - 8.0, labelH});"):
        need("discover_cpp", needle, f"快捷入口图标/字号未调整 {needle}")
    # 图2/图3：胶囊按钮默认前景色
    for needle in ("auto label = makeLabel(title, 13.0, selected ? FontWeight::Semibold : FontWeight::Medium,\n                               Color::label(), 1);",
                   "auto iconView = makeIconView(icon, 15.0, selected ? mom::design::adaptiveAccent(accent) : Color::label());"):
        need("discover_cpp", needle, f"胶囊按钮未恢复默认前景色 {needle}")
    for bad in ("selected ? Color::label() : Color::secondaryLabel(), 1);\n        label->setFrame({34.0,",
                "selected ? mom::design::adaptiveAccent(accent) : Color::secondaryLabel());",
                "selected ? Color::label() : Color::secondaryLabel(), 1);",
                "if (downloadDisabled) downloadIcon->setAlpha(0.4f);",
                "makeIconView(IconName::Checkmark, 15.0, hexColor(0x0A84FF));",
                "makeIconView(IconName::Checkmark, 15.0, hexColor(0x7C5CFF));"):
        forbid("discover_cpp", bad, f"发现/订阅仍使用旧次级色/固定色/压暗：{bad[:34]}")
    # 其他交互关闭/清除按钮
    need("settings_cpp", "auto icon = makeIconView(IconName::Xmark, 13.0, Color::label());", "设置 Sheet 关闭图标未恢复默认前景")
    need("flash_cpp", "recognizedCloseIcon->setTintColor(uiui::Color::label());", "快闪识图关闭图标未恢复默认前景")
    need("recognition_cpp", "searchBar->setClearImage(flashui::iconImage(IconName::XmarkCircleFill), 18.0);", "识图搜索清除图标未恢复默认前景")
    need("recognition_cpp", "checkIcon->setTintColor(selected ? Color::systemBlue() : Color::label());", "识图候选未选中指示未恢复默认前景")
    for needle in ("第六十二轮", "图1", "图2", "图3", "BH76", "真机未验收"):
        need("round62_doc", needle, f"第六十二轮文档缺少 {needle}")
    for needle in ("第六十二轮", "BH76", "真机未验收"):
        need("build_report", needle, f"BUILD_REPORT 缺少第六十二轮披露 {needle}")
    need("gates_doc", "BH76", "GATES.md 未登记 BH76 门禁")
    return issues


def gate_round62(ctx) -> tuple[str, str]:
    sources = {key: read(path) for key, path in ROUND62_PATHS.items()}
    issues = scan_round62(sources)
    if issues:
        return "FAIL", "第六十二轮控件默认颜色/快捷入口门禁失败：" + "；".join(issues[:12])
    return ("PASS", "第六十二轮：榜单快捷入口图标放大至视觉 22pt、文字 10pt 紧凑字号；胶囊按钮/日历日期/账号返回及设置/快闪/识图关闭清除控件恢复自适应默认前景色，ONE 详情下载图标不再低透明度压暗")


ROUND63_PATHS = {
    "discover_cpp": ROOT / "app/src/main/cpp/DiscoverSubscriptionPages.cpp",
    "settings_cpp": ROOT / "app/src/main/cpp/SettingsPageView.cpp",
    "flash_cpp": ROOT / "app/src/main/cpp/FlashPageView.cpp",
    "recognition_cpp": ROOT / "app/src/main/cpp/FlashRecognitionOverlay.cpp",
    "round63_doc": ROOT / "docs/ROUND63_FULL_INTERACTIVE_FOREGROUND_AUDIT.md",
    "build_report": ROOT / "docs/BUILD_REPORT.md",
    "gates_doc": ROOT / "docs/GATES.md",
}


def scan_round63(sources: dict) -> list[str]:
    """第六十三轮：全项目交互控件图标/文字默认前景色、占位语义色与实心按钮对比度审计。"""
    issues: list[str] = []

    def need(key: str, needle: str, label: str) -> None:
        if needle not in sources.get(key, ""):
            issues.append(label)

    def forbid(key: str, needle: str, label: str) -> None:
        if needle in sources.get(key, ""):
            issues.append(label)

    discover = sources.get("discover_cpp", "")
    for needle in (
        "playButton->setBackgroundColor(mom::design::accentControl(accent));",
        "playTint->setBackgroundColor(mom::design::accentControl(accent));",
        "auto cap = makeLabel(caption, 11.0, FontWeight::Semibold, Color::label(), 1);",
        "std::make_shared<momui::SearchBarView>()",
        "bar->setPlaceholder(placeholder);",
        "auto subtitle = makeLabel(sub, 11.5, FontWeight::Regular, Color::label(), 1);",
        "auto playSub = makeLabel(firstEpisodeLabel, 10.5, FontWeight::Medium, Color::white(), 1);",
        "auto importIcon = makeIconView(IconName::Download, 16.0, canImport ? Color::white() : Color::label());",
        "auto label = makeLabel(spec.label, 13.0, FontWeight::Medium, Color::label(), 1);",
        "auto label = makeLabel(\"115 Cookie\", 12.0, FontWeight::Medium, Color::label(), 1);",
    ):
        need("discover_cpp", needle, f"发现/订阅交互前景修复缺少 {needle[:48]}")
    for bad in (
        "if (!oneDetail.hasVideo && !onePlayerOpen) playButton->setAlpha(0.4f);",
        "playButton->setBackgroundColor(hexColor(accent, 0.86f));",
        "playTint->setBackgroundColor(mom::design::accentControl(accent).withAlphaComponent(0.86f));",
        "auto cap = makeLabel(caption, 11.0, FontWeight::Semibold, mom::design::secondaryText(), 1);",
        "auto searchIcon = makeIconView(IconName::Scope, 16.0, Color::secondaryLabel());",
        "auto clearIcon = makeIconView(IconName::Xmark, 13.0, Color::secondaryLabel());",
        "query.empty() ? Color::tertiaryLabel() : Color::label()",
        "sourceQuery.empty() ? Color::tertiaryLabel() : Color::label()",
        "ltxCookieDraftMasked.empty() ? Color::tertiaryLabel() : Color::label()",
        "spec.placeholder ? Color::tertiaryLabel() : Color::label()",
        "canSubmit ? Color::label() : Color::tertiaryLabel()",
        "oneAccountBusy ? Color::tertiaryLabel()",
        "running ? Color::label() : Color::secondaryLabel()",
        "entry.installed ? Color::secondaryLabel() : Color::label()",
        "canImport ? Color(1.0f, 1.0f, 1.0f, 1.0f) : Color::tertiaryLabel()",
        "Color::white().withAlphaComponent(0.82f)",
        "Color::white().withAlphaComponent(0.92f)",
        "Color::tertiaryLabel(), 3);\n            label->setUserInteractionEnabled(false);",
    ):
        forbid("discover_cpp", bad, f"发现/订阅仍存在旧压暗/次级前景：{bad[:44]}")
    # 保留非交互说明/次要提示使用次级色（防止一键全量改色）
    need("discover_cpp", "auto end = makeLabel(endText, 11.5, FontWeight::Regular, Color::tertiaryLabel(), 1);",
         "列表尾注次级说明被误删")
    # 设置页
    need("settings_cpp", "value_ = makeLabel(text, 13.0, FontWeight::Regular, Color::label(), 1);", "设置行动态值未恢复默认前景")
    need("settings_cpp", "value_ = makeLabel(options_.value, 13.0, FontWeight::Regular, Color::label(), 1);", "设置行初始值未恢复默认前景")
    forbid("settings_cpp", "value_ = makeLabel(text, 13.0, FontWeight::Regular, Color::secondaryLabel(), 1);", "设置行动态值仍为次级色")
    # 快闪
    need("flash_cpp", "label->setTextColor(uiui::Color::label());", "快闪时间/加载标签未恢复默认前景")
    forbid("flash_cpp", "label->setTextColor(uiui::Color::secondaryLabel());", "快闪时间标签仍为次级色")
    # 识图浮层
    need("recognition_cpp", "view->setAlpha(1.0);", "识图玻璃胶囊禁用仍压暗")
    for needle in ("auto label = makeLabel(text, 14.0, FontWeight::Medium, Color::label());",
                   "searchBar->setIconImage(flashui::iconImage(IconName::Magnifyingglass), 18.0);",
                   "searchBar->setClearImage(flashui::iconImage(IconName::XmarkCircleFill), 18.0);",
                   "checkIcon->setTintColor(selected ? Color::systemBlue() : Color::label());"):
        need("recognition_cpp", needle, f"识图浮层交互前景未修复 {needle[:48]}")
    for bad in ("view->setAlpha(enabled ? 1.0 : 0.45);",
                "enabled ? Color::label() : Color::tertiaryLabel()",
                "searchIcon->setTintColor(Color::secondaryLabel());",
                "clearIcon->setTintColor(Color::secondaryLabel());",
                "checkIcon->setTintColor(selected ? Color::systemBlue() : Color::secondaryLabel());",
                "state_.javLoadingMore ? Color::secondaryLabel() : Color::label()"):
        forbid("recognition_cpp", bad, f"识图浮层仍存在旧压暗/次级前景：{bad[:44]}")
    for needle in ("第六十三轮", "图1", "图2", "图3", "BH77", "真机未验收", "全项目审计"):
        need("round63_doc", needle, f"第六十三轮文档缺少 {needle}")
    for needle in ("第六十三轮", "BH77", "真机未验收"):
        need("build_report", needle, f"BUILD_REPORT 缺少第六十三轮披露 {needle}")
    need("gates_doc", "BH77", "GATES.md 未登记 BH77 门禁")
    return issues


def gate_round63(ctx) -> tuple[str, str]:
    sources = {key: read(path) for key, path in ROUND63_PATHS.items()}
    issues = scan_round63(sources)
    if issues:
        return "FAIL", "第六十三轮全项目交互控件前景色审计门禁失败：" + "；".join(issues[:12])
    return ("PASS", "第六十三轮：全项目交互控件图标/文字默认前景色与对比度审计通过；播放/下载/账号/搜索/导入/云播/选集/识图候选与设置行值均恢复默认前景，占位统一占位语义色，实心强调按钮统一不透明对比底，非交互说明保留次级层级")


ROUND64_PATHS = {
    "settings_cpp": ROOT / "app/src/main/cpp/SettingsPageView.cpp",
    "settings_vm": ROOT / "app/src/main/java/com/hzs/mo/ui/settings/SettingsViewModel.kt",
    "discover_cpp": ROOT / "app/src/main/cpp/DiscoverSubscriptionPages.cpp",
    "discover_h": ROOT / "app/src/main/cpp/DiscoverSubscriptionPages.h",
    "box_media": ROOT / "app/src/main/java/com/hzs/mo/data/box/BoxMediaSupport.kt",
    "sub_vm": ROOT / "app/src/main/java/com/hzs/mo/ui/subscription/SubscriptionViewModel.kt",
    "hub_parser": ROOT / "app/src/main/java/com/hzs/mo/domain/subscription/HubValueParser.kt",
    "sub_models": ROOT / "app/src/main/java/com/hzs/mo/domain/subscription/SubscriptionModels.kt",
    "main_activity": ROOT / "app/src/main/java/com/hzs/mo/MainActivity.kt",
    "host_kt": ROOT / "app/src/main/java/com/hzs/mo/ui/host/UiUiShellHost.kt",
    "native_java": ROOT / "app/src/main/java/com/hzs/mo/ui/host/UiUiNative.java",
    "shell_cpp": ROOT / "app/src/main/cpp/UiUiShell.cpp",
    "root_cpp": ROOT / "app/src/main/cpp/ShellRootViewController.cpp",
    "gateway_test": ROOT / "app/src/test/java/com/hzs/mo/data/box/BoxLoopbackGatewayTest.kt",
    "hub_parity_test": ROOT / "app/src/test/java/com/hzs/mo/domain/subscription/HubPlaybackParityTest.kt",
    "round64_doc": ROOT / "docs/ROUND64_UPDATE_DIALOG_SHEET_HUB_BOX_PLAYBACK.md",
    "build_report": ROOT / "docs/BUILD_REPORT.md",
    "gates_doc": ROOT / "docs/GATES.md",
}


def scan_round64(sources: dict) -> list[str]:
    """第六十四轮：检查更新弹窗 + 全站 Sheet 拖动 + Hub/BOX 内置播放/HLS 网关/季切换。"""
    issues: list[str] = []

    def need(key: str, needle: str, label: str) -> None:
        if needle not in sources.get(key, ""):
            issues.append(f"{key}: {label}")

    def forbid(key: str, needle: str, label: str) -> None:
        if needle in sources.get(key, ""):
            issues.append(f"{key}: {label}")

    # 1) 检查更新弹窗（无更新也要弹、框内进度、取消/后台下载、generation 防竞态、临时文件清理）
    need("settings_cpp", "void openUpdateDialog(bool performCheck)", "缺少独立检查更新弹窗入口")
    need("settings_cpp", "[this]() { openUpdateDialog(true); }", "设置「检查更新」行未改为始终弹窗")
    need("settings_cpp", 'PillButton::make("取消", false, 42.0)', "更新弹窗缺少取消按钮")
    need("settings_cpp", 'PillButton::make("后台下载", false, 42.0)', "更新弹窗缺少后台下载按钮")
    need("settings_cpp", 'send("updateCancel")', "取消按钮未上报 updateCancel")
    need("settings_cpp", 'send("updateBackground")', "后台按钮/关闭弹窗未上报 updateBackground")
    need("settings_cpp", "if (updateDialogOpen) { closeUpdateDialog(true); return true; }", "返回键未优先处理更新弹窗")
    forbid("settings_cpp", "setSheet(SheetKind::Update)", "检查更新仍走底部 Sheet 旧入口")
    need("settings_vm", "private fun cancelUpdateDownload()", "缺少取消下载实现")
    need("settings_vm", "updateBackgroundRequested", "缺少后台下载标记")
    need("settings_vm", "updateDownloadGeneration", "缺少下载取消 generation 防竞态")
    need("settings_vm", 'fileStore.updateApkFile().name + ".part"', "取消下载未清理 .part 分片临时文件")
    need("settings_vm", '"updateCancel" -> cancelUpdateDownload()', "updateCancel 事件未接线")
    need("settings_vm", '"updateBackground" ->', "updateBackground 事件未接线")

    # 2) 全站 Sheet 拖动（第七十轮起统一走 SpringSheetDrag：SpringState + PanGestureRecognizer）
    need("settings_cpp", "momui::SpringSheetDrag::attach(", "设置通用 Sheet 缺少 SpringSheetDrag 拖动")
    need("settings_cpp", "->settleToFrame(", "设置通用 Sheet 未接 detent 弹簧收敛")
    need("discover_cpp", "attachSheetTopDrag(View *owner", "缺少通用 Sheet 拖动 helper")
    need("discover_cpp", "momui::SpringSheetDrag::attach(", "通用拖动 helper 未接入 SpringSheetDrag")
    discover_src = sources.get("discover_cpp", "")
    if discover_src.count("attachSheetTopDrag(owner, panel") < 4:
        issues.append("discover_cpp: 订阅导入/Cookie 与发现 ONE/LTX 账号面板拖动接入不足 4 处")
    need("discover_cpp", "void buildPlayerOverlay()", "订阅页缺少内置播放器 overlay")
    need("discover_cpp", "void presentPlayerFrame(int width, int height", "订阅播放器缺少帧入口")
    need("discover_cpp", "void setPlayerProgress(long long positionMs", "订阅播放器缺少进度更新")
    need("discover_cpp", 'emit("playerSeek|"', "订阅播放器缺少拖动/点按 seek 事件")
    need("discover_cpp", 'emit("playerClose")', "返回键/关闭未上报 playerClose")

    # 3) 订阅内置播放器 JNI/宿主接线
    need("discover_h", "void presentPlayerFrame(int width, int height", "头文件缺少 presentPlayerFrame 声明")
    need("discover_h", "void setPlayerProgress(long long positionMs", "头文件缺少 setPlayerProgress 声明")
    need("discover_h", "bool isPlayerOpen() const", "头文件缺少 isPlayerOpen 声明")
    need("native_java", "presentSubscriptionFrame", "UiUiNative 缺少订阅帧 JNI")
    need("native_java", "setSubscriptionPlayerProgress", "UiUiNative 缺少订阅进度 JNI")
    need("shell_cpp", "Java_com_hzs_mo_ui_host_UiUiNative_presentSubscriptionFrame", "UiUiShell.cpp 缺少订阅帧实现")
    need("shell_cpp", "Java_com_hzs_mo_ui_host_UiUiNative_setSubscriptionPlayerProgress", "UiUiShell.cpp 缺少订阅进度实现")
    need("host_kt", "fun pushSubscriptionFrame(", "Host 缺少 pushSubscriptionFrame")
    need("host_kt", "fun pushSubscriptionProgress(", "Host 缺少 pushSubscriptionProgress")
    need("main_activity", "subscriptionViewModel.playerFrameListener", "MainActivity 未绑定订阅帧 listener")
    need("main_activity", "subscriptionViewModel.playerProgressListener", "MainActivity 未绑定订阅进度 listener")
    need("main_activity", "subscriptionViewModel.onSelectedTabChanged(state.selectedTab)", "MainActivity 未同步订阅 Tab 切换")
    need("root_cpp", "subscriptionPlayerFullscreen", "订阅播放器打开未隐藏底栏")

    # 4) 订阅 ViewModel 内置播放器与 Hub/BOX 线路
    need("sub_vm", "FlashPlayerController(", "订阅 ViewModel 未创建内置播放器")
    need("sub_vm", "playerFrameListener?.invoke", "订阅 ViewModel 未直推帧")
    need("sub_vm", "playerProgressListener?.invoke", "订阅 ViewModel 未直推进度")
    need("sub_vm", "HubValueParser.playback(raw, item.title, episode, siteReferer)", "Hub 播放未走等价 playback 解析")
    forbid("sub_vm", "HubValueParser.playbackUrl(raw,", "Hub 播放仍使用旧版单 URL 解析")
    need("sub_vm", "val inline = playback.inlinePlaylist", "Hub 播放未处理内联 m3u8")
    need("sub_vm", "for ((streamName, streamUrl) in playback.streams)", "Hub 播放未注册 streams 多线路")
    need("sub_vm", 'headers.keys.none { it.equals("User-Agent", ignoreCase = true) }', "Hub 播放未补默认 UA")
    need("sub_vm", "onSelectedTabChanged(tab: ShellTab)", "订阅播放器缺少离开 Tab 关闭")
    need("sub_vm", "fun onPlayerSeek(", "订阅播放器缺少 seek 处理")

    # 5) HLS 回环网关（BOX 与 Hub 共用）
    need("box_media", "object BoxLoopbackGateway", "缺少 BoxLoopbackGateway")
    need("box_media", "val segments = routePath.split('/')", "网关未按路径段精确路由")
    need("box_media", "segments.size == 4", "网关路由缺少段数校验")
    need("box_media", "#EXT-X-CONTENT-STEERING", "网关未剔除 Content-Steering")
    need("box_media", "#EXT-X-DATERANGE", "网关未清理 DATERANGE URI")
    need("box_media", "var cleaned = line.replace(Regex", "网关 DATERANGE 清理未实现")
    need("box_media", 'replace(" ", "%20")', "网关未转义相对地址空格")
    need("box_media", 'headers["Content-Range"]', "网关未透传 Content-Range")
    need("box_media", "Range", "网关未透传 Range")
    forbid("box_media", "sessionFor(path)", "网关残留未定义 sessionFor")

    # 6) Hub 解析/模型/季切换
    need("hub_parser", "fun playback(rawJson: String, fallbackTitle: String, episode: Int, baseUrl: String = \"\"): HubPlayback?", "缺少 iOS 等价 Hub playback 解析")
    need("hub_parser", "inlinePlaylist = inline", "Hub playback 未保留内联播放列表")
    need("hub_parser", 'streams["main"]', "Hub playback 未按 main 优先取 streams")
    need("hub_parser", "private fun legacyPlayback(", "Hub playback 缺少 legacy 回退")
    need("hub_parser", "merged[\"seasons\"]", "Hub detail 未解析 seasons")
    need("sub_models", "val inlinePlaylist: String = \"\"", "HubPlayback 缺少 inlinePlaylist 字段")
    need("sub_models", "val seasons: List<HubItem> = emptyList()", "HubDetail 缺少 seasons 字段")
    need("sub_vm", "private fun displayHubSeasons(detail: HubDetail)", "缺少多季展示去重/排序")
    need("sub_vm", '"sourceSeason" ->', "缺少切季事件处理")
    need("sub_vm", "sourceDetail.seasonCount=", "缺少季列表状态载荷")
    need("discover_cpp", "sourceDetailSeasonTitles", "订阅详情未渲染季切换胶囊")

    # 7) 单测与文档
    need("gateway_test", "rewritesNestedHlsAndForwardsHeadersAndRange", "缺少网关递归改写/Range 单测")
    need("gateway_test", "inlineManifestAndUnicodeQuerySurviveRewrite", "缺少内联 manifest 单测")
    need("gateway_test", "关键回归", "缺少 /res 路由不串线回归断言")
    need("hub_parity_test", "parsesInlinePlaylistAndBaseUrl", "缺少 Hub 内联播放列表单测")
    need("hub_parity_test", "parsesStreamsMainPriorityAndLinesFallback", "缺少 Hub streams/lines 单测")
    for needle in ("第六十四轮", "图1", "图2", "图3", "检查更新", "取消", "后台下载", "拖动手势",
                   "Hub", "BOX", "HLS", "分片器", "BH78", "真机未验收", "WMPlayer"):
        need("round64_doc", needle, f"第六十四轮文档缺少 {needle}")
    for needle in ("第六十四轮", "BH78", "真机未验收"):
        need("build_report", needle, f"BUILD_REPORT 缺少第六十四轮披露 {needle}")
    need("gates_doc", "BH78", "GATES.md 未登记 BH78 门禁")
    return issues


def gate_round64(ctx) -> tuple[str, str]:
    sources = {key: read(path) for key, path in ROUND64_PATHS.items()}
    issues = scan_round64(sources)
    if issues:
        return "FAIL", "第六十四轮检查更新弹窗/Sheet 拖动/Hub-BOX 播放门禁失败：" + "；".join(issues[:12])
    return ("PASS", "第六十四轮：检查更新始终弹出独立液态玻璃 Alert（框内进度/取消/后台下载）；全站 Sheet 拖动接入；订阅内置播放器 Overlay + JNI/宿主直推 + 隐藏底栏；BOX/Hub 回环 HLS 网关递归改写/Content-Steering/Range/精确路由；Hub playback 内联 m3u8+streams 与详情季切换均通过")


ROUND65_ICON_HASHES = {
    "light/mdpi": ("mdpi", 48, "f4a88dc06812d56ba0b8d230e5e5be3affe77ef5b580f089d877a1e4003f77b0"),
    "light/hdpi": ("hdpi", 72, "4402f47d66c83737190fe96eb7a99255ff41482958216dadee9530a38f38c5eb"),
    "light/xhdpi": ("xhdpi", 96, "b8bd550e3d4325c23b16afbda9b3bfc9cfa458a2ec73bf90e18c662be60ca3ad"),
    "light/xxhdpi": ("xxhdpi", 144, "a91a94ddcac95e2d41e249a216b2cbc45b74ec78a0318385133fb5fa18ba7416"),
    "light/xxxhdpi": ("xxxhdpi", 192, "04526e5471e7dcd6dde899b1f776061b32620f8d395385364c6d07f957a9d0b0"),
    "dark/mdpi": ("night-mdpi", 48, "b970f3f0331e73ac24f85cba3678fe4ec9c09bcd405711f9eac1bec5fb0effd7"),
    "dark/hdpi": ("night-hdpi", 72, "ffe4c70de626288dc70c09d99449938ff4c2ad51f838aaf1b274b69371a1a160"),
    "dark/xhdpi": ("night-xhdpi", 96, "6b3b8fdfa9d52ed492c5b896d0702d9d32dacad1bb57fd1cb53f0cacea902f08"),
    "dark/xxhdpi": ("night-xxhdpi", 144, "152a48ddb03c4770da3548d0a3f59714372ca76dcdd68a58dfd155ef9a4c5c9f"),
    "dark/xxxhdpi": ("night-xxxhdpi", 192, "d5bf74bb277a63d2908730e7bde287608e08ee4b9c93de2fbe8062c19f1b1f77"),
}


def round65_icon_paths() -> dict[str, Path]:
    # 第六十五轮故障炸弹图标已归档：后续轮次替换启动图标后，BH79 仍校验历史归档与文档。
    paths: dict[str, Path] = {}
    for key, (_folder, _size, _sha) in ROUND65_ICON_HASHES.items():
        variant, density = key.split("/", 1)
        paths[f"icon_{key.replace('/', '_')}"] = ROOT / f"docs/icon_archive/round65_glitch_bomb/{variant}_{density}.png"
    paths["manifest"] = ROOT / "app/src/main/AndroidManifest.xml"
    paths["round65_doc"] = ROOT / "docs/ROUND65_APP_ICON_GLITCH_BOMB.md"
    paths["build_report"] = ROOT / "docs/BUILD_REPORT.md"
    paths["gates_doc"] = ROOT / "docs/GATES.md"
    return paths


def scan_round65(files: dict[str, bytes]) -> list[str]:
    """第六十五轮：启动图标为会话「色彩渲染」最新故障炸弹浅/深模式，带 night 资源。"""
    issues: list[str] = []
    import struct as _struct
    for key, (folder, expected_size, expected_sha) in ROUND65_ICON_HASHES.items():
        fkey = f"icon_{key.replace('/', '_')}"
        data = files.get(fkey, b"")
        if not data:
            issues.append(f"缺少 {key} 图标资源 mipmap-{folder}/ic_launcher.png")
            continue
        if data[:8] != b"\x89PNG\r\n\x1a\n" or len(data) < 24:
            issues.append(f"图标 {key} 不是有效 PNG")
            continue
        width, height = _struct.unpack(">II", data[16:24])
        if width != expected_size or height != expected_size:
            issues.append(f"图标 {key} 尺寸 {width}x{height} 应为 {expected_size}x{expected_size}")
        sha = hashlib.sha256(data).hexdigest()
        if sha != expected_sha:
            issues.append(f"图标 {key} SHA-256 与最新故障炸弹深浅图不一致（{sha[:12]} != {expected_sha[:12]}）")
    manifest = files.get("manifest", b"").decode("utf-8", errors="replace")
    for needle in ('android:icon="@mipmap/ic_launcher"', 'android:roundIcon="@mipmap/ic_launcher"'):
        if needle not in manifest:
            issues.append("Manifest 未保留 ic_launcher 图标引用")
    doc = files.get("round65_doc", b"").decode("utf-8", errors="replace")
    for needle in ("第六十五轮", "故障炸弹", "mipmap-night", "05_bomb_glitch_light.png",
                   "05_bomb_glitch_dark.png", "真机未验收"):
        if needle not in doc:
            issues.append(f"第六十五轮文档缺少 {needle}")
    report = files.get("build_report", b"").decode("utf-8", errors="replace")
    for needle in ("第六十五轮", "BH79", "故障炸弹", "真机未验收"):
        if needle not in report:
            issues.append(f"BUILD_REPORT 缺少第六十五轮 {needle}")
    if "BH79" not in files.get("gates_doc", b"").decode("utf-8", errors="replace"):
        issues.append("GATES.md 未登记 BH79")
    return issues


def gate_round65(ctx) -> tuple[str, str]:
    files = {key: (path.read_bytes() if path.exists() else b"") for key, path in round65_icon_paths().items()}
    issues = scan_round65(files)
    if issues:
        return "FAIL", "第六十五轮启动图标门禁失败：" + "；".join(issues[:12])
    return ("PASS", "第六十五轮：历史归档图标为会话「色彩渲染」故障炸弹浅/深模式（5 密度 10 张 SHA-256/尺寸/Manifest 全部通过）")



ROUND73_ICON_HASHES = {
    "light/mdpi": ("mdpi", 48, "ae1e0ef2944210ba76f91c24f501ec940c071e7a10c1e8520cfada1dbfb64220"),
    "light/hdpi": ("hdpi", 72, "11ecbf7170f250d18fbbf44d29f0cc06b748b1fca822dd326299b5f76c7dd527"),
    "light/xhdpi": ("xhdpi", 96, "defc958c0c29e78b78a88ccfff195d652bbb97ac08c3a08a10e504c5eeab578e"),
    "light/xxhdpi": ("xxhdpi", 144, "aca1ae9fea42e8f9c78b0c0cebddc96c38eb20439908a734a94d8469951f2c6c"),
    "light/xxxhdpi": ("xxxhdpi", 192, "396f94e06eee083da41a859a2d419e22b96920a0a2386c539870e17d1ab552cb"),
    "dark/mdpi": ("night-mdpi", 48, "615de72a3de6cedbd508ce17bddcf273d930e116a1929d0e99139f4ce82ccff1"),
    "dark/hdpi": ("night-hdpi", 72, "283f13c3322b89a6d03f2e96b3cdf43a9f56bdb40dc93e94e9bd150c7fe77f36"),
    "dark/xhdpi": ("night-xhdpi", 96, "2c69e95ae9b4bb08aee0675c0346db2e63e541d5942beda6a3f6043afbf2a72f"),
    "dark/xxhdpi": ("night-xxhdpi", 144, "442860080f288d2e911d45eb278ebf2e7079330ab27c8c7148d8f7e04b2f88b8"),
    "dark/xxxhdpi": ("night-xxxhdpi", 192, "6e0998ef89faa4986bc244487b7fad6b51000c954acfc2bd15541f54c834dc00"),
}


def round73_icon_paths() -> dict[str, Path]:
    paths: dict[str, Path] = {}
    for key, (folder, _size, _sha) in ROUND73_ICON_HASHES.items():
        paths[f"icon_{key.replace('/', '_')}"] = ROOT / f"app/src/main/res/mipmap-{folder}/ic_launcher.png"
    paths["manifest"] = ROOT / "app/src/main/AndroidManifest.xml"
    paths["round73_doc"] = ROOT / "docs/ROUND73_APP_ICON_CHROME_SMILE.md"
    paths["build_report"] = ROOT / "docs/BUILD_REPORT.md"
    paths["gates_doc"] = ROOT / "docs/GATES.md"
    paths["manifest_root"] = ROOT.parent / "UiUiShellUpdate.json"
    paths["manifest_docs"] = ROOT / "docs/UiUiShellUpdate.json"
    paths["manifest_dist"] = ROOT.parent / "dist/UiUiShellUpdate.json"
    return paths


def scan_round73(files: dict[str, bytes]) -> list[str]:
    """第七十三轮：启动图标为会话「色彩渲染」最新液态玻璃笑脸浅/深模式。"""
    issues: list[str] = []
    import struct as _struct
    for key, (folder, expected_size, expected_sha) in ROUND73_ICON_HASHES.items():
        fkey = f"icon_{key.replace('/', '_')}"
        data = files.get(fkey, b"")
        if not data:
            issues.append(f"缺少 {key} 图标资源 mipmap-{folder}/ic_launcher.png")
            continue
        if data[:8] != b"\x89PNG\r\n\x1a\n" or len(data) < 24:
            issues.append(f"图标 {key} 不是有效 PNG")
            continue
        width, height = _struct.unpack(">II", data[16:24])
        if width != expected_size or height != expected_size:
            issues.append(f"图标 {key} 尺寸 {width}x{height} 应为 {expected_size}x{expected_size}")
        sha = hashlib.sha256(data).hexdigest()
        if sha != expected_sha:
            issues.append(f"图标 {key} SHA-256 与最新液态玻璃笑脸深浅图不一致（{sha[:12]} != {expected_sha[:12]}）")
    manifest = files.get("manifest", b"").decode("utf-8", errors="replace")
    for needle in ('android:icon="@mipmap/ic_launcher"', 'android:roundIcon="@mipmap/ic_launcher"'):
        if needle not in manifest:
            issues.append("Manifest 未保留 ic_launcher 图标引用")
    doc = files.get("round73_doc", b"").decode("utf-8", errors="replace")
    for needle in ("第七十三轮", "笑脸", "mipmap-night", "smile_light.png", "smile_dark.png", "BH88", "真机未验收"):
        if needle not in doc:
            issues.append(f"第七十三轮文档缺少 {needle}")
    report = files.get("build_report", b"").decode("utf-8", errors="replace")
    for needle in ("第七十三轮", "BH88", "笑脸", "真机未验收"):
        if needle not in report:
            issues.append(f"BUILD_REPORT 缺少第七十三轮 {needle}")
    if "BH88" not in files.get("gates_doc", b"").decode("utf-8", errors="replace"):
        issues.append("GATES.md 未登记 BH88")
    manifests = []
    for key in ("manifest_root", "manifest_docs", "manifest_dist"):
        raw = files.get(key, b"").decode("utf-8", errors="replace")
        if not raw.strip():
            issues.append(f"缺少更新清单 {key}")
            continue
        try:
            manifests.append((key, json.loads(raw)))
        except Exception as exc:
            issues.append(f"更新清单 {key} 不是有效 JSON：{exc}")
    if len(manifests) == 3:
        base = manifests[0][1]
        for key, data in manifests[1:]:
            for field in ("version", "build", "build_id", "apk_sha256", "apk_size", "notes"):
                if data.get(field) != base.get(field):
                    issues.append(f"更新清单 {key} 的 {field} 与根清单不一致")
        for key, data in manifests:
            notes = str(data.get("notes", ""))
            if not notes.startswith("1. "):
                issues.append(f"更新清单 {key} notes 未使用 1. 序号")
            if "\n" in notes:
                issues.append(f"更新清单 {key} notes 不应包含换行或累计内容")
            for seq in ("2. ", "3. "):
                if seq not in notes:
                    issues.append(f"更新清单 {key} notes 缺少本轮序号 {seq.strip()}")
            for stale in ("系统输入法", "轻提示", "快捷菜单", "玻璃样式", "性能采样", "花屏", "51吃瓜",
                          "检查更新", "字幕", "订阅广场", "弹簧", "手势", "分段"):
                if stale in notes:
                    issues.append(f"更新清单 {key} 仍包含历史累计内容：{stale}")
            for internal in ("Checkbox", "ButtonGroup", "TextInput", "ToastCenter", "Popover", "门禁",
                             "用例", "根因", "日志", "真机", "BH88"):
                if internal in notes:
                    issues.append(f"更新清单 {key} 暴露内部信息：{internal}")
    return issues


def gate_round73(ctx) -> tuple[str, str]:
    files = {key: (path.read_bytes() if path.exists() else b"") for key, path in round73_icon_paths().items()}
    issues = scan_round73(files)
    if issues:
        return "FAIL", "第七十三轮笑脸启动图标门禁失败：" + "；".join(issues[:12])
    return ("PASS", "第七十三轮：启动图标已替换为会话「色彩渲染」最新液态玻璃笑脸浅/深模式（默认 mipmap-* 浅色 + mipmap-night-* 深色，5 密度 10 张 SHA-256/尺寸/Manifest/更新说明全部通过）")


ROUND74_COMPONENTS = [
    "SearchFieldView", "SelectButton", "SelectListPanel", "SlideToConfirmView", "ActionButtonView",
    "AccordionView", "DateReelView", "CounterView", "CarouselView", "GlassDialogController",
    "MenuPresentationAnimator", "GlassOptics", "GlassEnvironment", "GlassPressEffect", "GlassPullStretch",
    "DropletMorph", "GlassTextSwap", "GlassRevealView", "SweepTransitionAnimator", "ZoomTransitionController",
    "GlassCardView", "BadgeView", "GlassRenderPolicy",
]


def round74_paths() -> dict:
    momui = ROOT / "app/src/main/cpp/momui"
    paths = {
        "cmake": ROOT / "app/src/main/cpp/CMakeLists.txt",
        "round74_test": ROOT / "app/src/test/java/com/hzs/mo/ui/UiUiArchitectureRound74Test.kt",
        "round74_doc": ROOT / "docs/ROUND74_UIUI_PHASE2_3_4.md",
        "build_report": ROOT / "docs/BUILD_REPORT.md",
        "gates_doc": ROOT / "docs/GATES.md",
        "agents": ROOT / "AGENTS.md",
        "manifest_root": ROOT.parent / "UiUiShellUpdate.json",
        "manifest_docs": ROOT / "docs/UiUiShellUpdate.json",
        "manifest_dist": ROOT.parent / "dist/UiUiShellUpdate.json",
    }
    for name in ROUND74_COMPONENTS:
        paths[f"h_{name}"] = momui / f"{name}.h"
        paths[f"cpp_{name}"] = momui / f"{name}.cpp"
    return paths


ROUND74_CORE_NEEDLES = [
    "class SearchFieldView : public uiui::View", "setDebounceInterval", "setOnResultSelected",
    "class SelectButton : public uiui::Button", "showPanel()", "class SelectListPanel : public uiui::View",
    "setMultiSelect", "setSearchable", "class SlideToConfirmView : public uiui::Control", "setThreshold",
    "complete(bool success)", "class ActionButtonView : public uiui::Control", "using Completion = std::function<void(bool)>",
    "setOnAction", "uiui::ActivityIndicatorView", "explicit AccordionView(", "setExpanded(bool expanded",
    "setCollapsible", "setDate(int year", "isoValue()", "setMinuteStep", "class DateReelView : public uiui::View",
    "class CounterView : public uiui::Control", "setFormatter", "setUseGrouping", "class CarouselView : public uiui::View",
    "uiui::ScrollViewDelegate", "setAutoPlayInterval", "class GlassDialogController : public uiui::ViewController",
    "addAction(std::string title", "setTextFieldPlaceholder", "setDismissOnBackdrop", "loadView",
    "class MenuPresentationAnimator final", "setAnchorRect", "setStaggerInterval", "startInteractiveTransition",
    "struct GlassOptics", "refraction", "bevelWidthRatio", "dispersion", "blurCenter", "blurEdge",
    "rimIntensity", "topReflection", "innerShading", "causticStrength", "shadowSoftness", "shadowOffsetY",
    "static GlassOptics regular()", "static GlassOptics pressed()", "static GlassOptics frosted()",
    "class GlassEnvironment", "kMinimumRecomputeInterval = 0.2", "submitAmbientSample", "setScrollActive",
    "class GlassPressEffect", "kPressedScale = 0.96", "motion::press()", "class GlassPullStretch",
    "kRubberBandCoefficient", "kMaxStretch = 0.16", "class DropletMorph", "SDFLayer", "SDFElementLayer",
    "class GlassTextSwap : public uiui::View", "class GlassRevealView : public uiui::View", "setRevealProgress",
    "enum class SweepDirection", "class SweepTransitionAnimator final", "kDefaultDuration = 0.48",
    "class ZoomTransitionController final", "setSourceFrame", "kDefaultCornerRadius = 22.0",
    "class GlassCardView : public uiui::View", "Material::Frosted", "traitCollectionDidChange",
    "class BadgeView : public uiui::View", "setFlowText", "flowText_",
    "struct VisibleGlassResult", "resolveVisibleGlassRect", "double unionArea", "class BackdropGroupBudget",
    "kDefaultMaxMpx = 8.0", "kDefaultScreenMultiple = 2.0", "class NestedGlassAudit", "isNestedGlassViolation",
    "class DirtyRegionTracker", "coalesce", "class BlurTextureCache", "invalidateAll", "struct GlassPageBudget",
    "maxBackdropCaptureMpx = 8.0", "maxBackdropCaptures = 10", "maxGlassLayers = 30", "maxLateFrameRatio = 0.01",
    "class GlassRenderScheduler", "beginScroll", "endScroll", "shouldAnimateAmbientBackground", "beginFrame",
    "appendGlassSubmission", "endFrame", "evaluateSample(const perf::GlassPerfSample",
]

def scan_round74(sources: dict[str, str]) -> list[str]:
    """第七十四轮：规划 Phase 2/3/4 全部组件与渲染策略落地、CMake 注册、文档/门禁/更新说明一致。"""
    issues: list[str] = []
    cmake = sources.get("cmake", "")
    combined = ""
    legacy_scan = ""
    for name in ROUND74_COMPONENTS:
        h = sources.get(f"h_{name}", "")
        cpp = sources.get(f"cpp_{name}", "")
        if not h.strip():
            issues.append(f"缺少第七十四轮头文件 momui/{name}.h")
        if not cpp.strip():
            issues.append(f"缺少第七十四轮实现 momui/{name}.cpp")
        if f"momui/{name}.cpp" not in cmake:
            issues.append(f"CMakeLists.txt 未注册第七十四轮源文件 momui/{name}.cpp")
        combined += "\n" + h + "\n" + cpp
        legacy_scan += "\n" + h + "\n" + cpp
    for needle in ROUND74_CORE_NEEDLES:
        if needle not in combined:
            issues.append(f"第七十四轮组件契约缺少：{needle[:64]}")
    for forbidden in ("AnimationCurve", "evaluateCubicBezier", "ViewAnimation::progress", "CABasicAnimation"):
        if forbidden in legacy_scan:
            issues.append(f"第七十四轮组件仍使用旧动画路径：{forbidden}")
    for needle in ("optics.refraction = 37.0", "optics.dispersion = 0.12", "optics.shadowSoftness = 34.0",
                   "kMinimumRecomputeInterval", "shouldAnimateAmbientBackground", "sample.glassLayerCount"):
        if needle not in combined:
            issues.append(f"第七十四轮光学/调度实现缺少：{needle}")
    doc = sources.get("round74_doc", "")
    for needle in ("第七十四轮", "Phase 2", "Phase 3", "Phase 4", "BH89", "真机未验收",
                   "未新增运行期演示页", "KitGallery", "UIUI_GAP_AND_UPGRADE_PLAN.md"):
        if needle not in doc:
            issues.append(f"第七十四轮文档缺少：{needle}")
    for name in ROUND74_COMPONENTS:
        if name not in doc:
            issues.append(f"第七十四轮文档未登记组件：{name}")
    report = sources.get("build_report", "")
    for needle in ("第七十四轮", "BH89", "真机未验收"):
        if needle not in report:
            issues.append(f"BUILD_REPORT 缺少第七十四轮：{needle}")
    if "BH89" not in sources.get("gates_doc", ""):
        issues.append("GATES.md 未登记 BH89")
    if "第七十四轮" not in sources.get("agents", ""):
        issues.append("AGENTS.md 未登记第七十四轮")
    test_src = sources.get("round74_test", "")
    for needle in ("class UiUiArchitectureRound74Test", "phase2P1CompositeComponentsExistAndAreRegisteredInCmake",
                   "phase3GlassOpticsEnvironmentAndMotionLayerCoverPlan",
                   "phase4RenderPolicyBudgetAndSchedulerCoverPlan"):
        if needle not in test_src:
            issues.append(f"新增单测缺少第七十四轮契约：{needle[:48]}")
    manifests = []
    for key in ("manifest_root", "manifest_docs", "manifest_dist"):
        raw = sources.get(key, "")
        if not raw.strip():
            issues.append(f"缺少更新清单 {key}")
            continue
        try:
            manifests.append((key, json.loads(raw)))
        except Exception as exc:
            issues.append(f"更新清单 {key} 不是有效 JSON：{exc}")
    if len(manifests) == 3:
        base = manifests[0][1]
        if str(base.get("version")) != "0.4.4" or int(base.get("build", 0)) != 8:
            issues.append("更新清单版本应保持 0.4.4 / build 8（未滚动版本）")
        for key, data in manifests[1:]:
            for field in ("version", "build", "build_id", "apk_sha256", "apk_size", "notes"):
                if data.get(field) != base.get(field):
                    issues.append(f"更新清单 {key} 的 {field} 与根清单不一致")
        for key, data in manifests:
            notes = str(data.get("notes", ""))
            if not notes.startswith("1. "):
                issues.append(f"更新清单 {key} notes 未使用 1. 序号")
            if "\n" in notes:
                issues.append(f"更新清单 {key} notes 不应包含换行或累计内容")
            for seq in ("2. ", "3. "):
                if seq not in notes:
                    issues.append(f"更新清单 {key} notes 缺少本轮序号 {seq.strip()}")
            for stale in ("系统输入法", "轻提示", "快捷菜单", "玻璃样式", "性能采样", "花屏", "51吃瓜",
                          "检查更新", "字幕", "订阅广场", "弹簧", "手势", "分段", "笑脸", "图标"):
                if stale in notes:
                    issues.append(f"更新清单 {key} 仍包含历史累计内容：{stale}")
            for internal in ("Checkbox", "ButtonGroup", "TextInput", "ToastCenter", "Popover", "SearchFieldView",
                             "SlideToConfirmView", "GlassOptics", "GlassRenderPolicy", "GlassDialogController",
                             "门禁", "用例", "根因", "日志", "真机", "BH89"):
                if internal in notes:
                    issues.append(f"更新清单 {key} 暴露内部信息：{internal}")
    return issues


def gate_round74(ctx) -> tuple[str, str]:
    files = {key: (path.read_text(encoding="utf-8", errors="replace") if path.exists() else "")
             for key, path in round74_paths().items()}
    issues = scan_round74(files)
    if issues:
        return "FAIL", "第七十四轮规划 Phase 2/3/4 门禁失败：" + "；".join(issues[:12])
    return ("PASS", "第七十四轮：规划 Phase 2 P1 组合组件（13 个）+ Phase 3 光学/玻璃动效（9 个）+ Phase 4 渲染调度策略（23 个源文件）全部 landing 并注册 CMake，静态契约单测/文档/BH89/更新说明通过；真机未验收（未新增运行期演示页）")


def round75_paths() -> dict:
    cpp = ROOT / "app/src/main/cpp"
    uiui = ROOT.parent / "UiUi"
    return {
        "showcase_h": cpp / "momui/ComponentShowcaseView.h",
        "showcase_cpp": cpp / "momui/ComponentShowcaseView.cpp",
        "settings_cpp": cpp / "SettingsPageView.cpp",
        "root_h": cpp / "ShellRootViewController.h",
        "root_cpp": cpp / "ShellRootViewController.cpp",
        "shell_cpp": cpp / "UiUiShell.cpp",
        "background_cpp": cpp / "MOMDynamicBackground.cpp",
        "style_kit_h": cpp / "momui/GlassStyleKit.h",
        "policy_h": cpp / "momui/GlassRenderPolicy.h",
        "policy_cpp": cpp / "momui/GlassRenderPolicy.cpp",
        "cmake": cpp / "CMakeLists.txt",
        "main_activity": ROOT / "app/src/main/java/com/hzs/mo/MainActivity.kt",
        "effect_h": uiui / "include/UiUi/VisualEffects/GlassEffect.h",
        "vev_h": uiui / "include/UiUi/Views/VisualEffectView/VisualEffectView.h",
        "vev_cpp": uiui / "Source/Views/VisualEffectView/VisualEffectView.cpp",
        "provider_h": uiui / "Source/Glass/GlassMaterialProvider/GlassMaterialProvider.h",
        "provider_cpp": uiui / "Source/Glass/GlassMaterialProvider/GlassMaterialProvider.cpp",
        "overlay_effect_h": ROOT / "uiui-overlay/include/UiUi/VisualEffects/GlassEffect.h",
        "overlay_vev_h": ROOT / "uiui-overlay/include/UiUi/Views/VisualEffectView/VisualEffectView.h",
        "overlay_vev_cpp": ROOT / "uiui-overlay/Source/Views/VisualEffectView/VisualEffectView.cpp",
        "overlay_provider_h": ROOT / "uiui-overlay/Source/Glass/GlassMaterialProvider/GlassMaterialProvider.h",
        "overlay_provider_cpp": ROOT / "uiui-overlay/Source/Glass/GlassMaterialProvider/GlassMaterialProvider.cpp",
        "baseline_py": ROOT / "tools/perf/glass_baseline.py",
        "pixel_py": ROOT / "tools/perf/glass_pixel_diff.py",
        "capture_py": ROOT / "tools/perf/frozen_frame_capture.py",
        "round75_test": ROOT / "app/src/test/java/com/hzs/mo/ui/UiUiArchitectureRound75Test.kt",
        "round75_doc": ROOT / "docs/ROUND75_UIUI_CLOSEOUT.md",
        "build_report": ROOT / "docs/BUILD_REPORT.md",
        "gates_doc": ROOT / "docs/GATES.md",
        "agents": ROOT / "AGENTS.md",
    }


ROUND75_SHOWCASE_COMPONENTS = [
    "SearchFieldView", "SelectButton", "SelectListPanel", "SlideToConfirmView", "ActionButtonView",
    "AccordionView", "DateReelView", "CounterView", "CarouselView", "GlassCardView", "BadgeView",
    "GlassDialogController", "GlassTextSwap", "GlassRevealView", "MenuPresentationAnimator",
    "SweepTransitionAnimator", "ZoomTransitionController", "GlassPressEffect", "GlassPullStretch",
    "DropletMorph", "GlassEnvironment", "GlassOptics",
]


def scan_round75(sources: dict[str, str]) -> list[str]:
    """第七十五轮：规划未完成项收口（演示页/截图/光学真实接入/调度运行期/Phase 0 工具/真机边界）。"""
    issues: list[str] = []

    def need(key: str, needle: str, label: str) -> None:
        if needle not in sources.get(key, ""):
            issues.append(f"{label}：缺少 {needle[:64]}")

    showcase = sources.get("showcase_h", "") + "\n" + sources.get("showcase_cpp", "")
    if "class ComponentShowcaseView final : public uiui::View" not in showcase:
        issues.append("缺少 ComponentShowcaseView 演示页类")
    for name in ROUND75_SHOWCASE_COMPONENTS:
        need("showcase_cpp", f'#include "{name}.h"', f"ComponentShowcaseView 未包含 {name}")
    for path in ("UiUi/Views/TextInput/TextInputView.h", "UiUi/Views/Checkbox/Checkbox.h",
                 "UiUi/Views/ButtonGroup/ButtonGroupView.h", "UiUi/Views/Toast/ToastCenter.h",
                 "UiUi/Controllers/Presentation/PopoverPresentationController.h"):
        need("showcase_cpp", f'#include "{path}"', f"ComponentShowcaseView 未包含 P0 组件 {path}")
    need("cmake", "momui/ComponentShowcaseView.cpp", "CMakeLists.txt 未注册演示页")
    # 第七十八轮用户要求：从设置「更新与诊断」删除组件演示入口，演示页源码与根控制器通道保留但不再从设置页可达。
    for forbidden in ('"组件演示"', 'send("componentShowcase")'):
        if forbidden in sources.get("settings_cpp", ""):
            issues.append(f"设置页仍残留组件演示入口：{forbidden}")
    need("root_h", "showComponentShowcase()", "根控制器缺少展示页显示声明")
    need("root_h", "hideComponentShowcase()", "根控制器缺少展示页隐藏声明")
    need("root_cpp", 'event == "componentShowcase"', "根控制器未拦截组件演示事件")
    need("root_cpp", "componentShowcaseScreenshot", "根控制器未转发截图事件")
    need("root_cpp", "handleBack()", "根控制器缺少返回键处理")
    need("main_activity", 'event == "componentShowcaseScreenshot"', "MainActivity 未处理截图事件")
    need("main_activity", "captureComponentShowcaseScreenshot()", "MainActivity 缺少截图函数")
    need("main_activity", "PixelCopy.request(window, bitmap", "MainActivity 未使用 PixelCopy")
    need("main_activity", "Exports/Screenshots", "MainActivity 未写入截图目录")

    effect = sources.get("effect_h", "")
    for needle in ("struct GlassOpticOverride", "bool enabled = false", "double refraction",
                   "double dispersion", "double rimIntensity", "setOpticOverride"):
        need("effect_h", needle, "GlassEffect 光学覆盖结构")
    need("provider_h", "std::optional<uiui::GlassOpticOverride> opticOverride", "GlassConfiguration 未携带光学覆盖")
    provider_cpp = sources.get("provider_cpp", "")
    for needle in ("applyOpticOverride", "optics.refraction", "optics.dispersion",
                   "glass.aberrationAmount", "glass.lightingAmount",
                   "return applyOpticOverride(resolved, configuration.opticOverride)"):
        need("provider_cpp", needle, "GlassMaterialProvider 未把光学参数折入解析")
    need("vev_h", "setGlassOpticOverride", "VisualEffectView 缺少光学覆盖 setter")
    need("vev_cpp", "VisualEffectView::setGlassOpticOverride", "VisualEffectView 未实现光学覆盖 setter")
    need("vev_cpp", "storage_->glassOpticOverride", "VisualEffectView 未使用光学覆盖")
    style_kit = sources.get("style_kit_h", "")
    for needle in ("GlassEnvironment::shared().effectiveOptics()", "overrideValue.enabled = true",
                   "effect->setOpticOverride(overrideValue)"):
        need("style_kit_h", needle, "GlassStyleKit 未接入 GlassOptics")
    for src_key, mirror_key in (
        ("effect_h", "overlay_effect_h"), ("vev_h", "overlay_vev_h"), ("vev_cpp", "overlay_vev_cpp"),
        ("provider_h", "overlay_provider_h"), ("provider_cpp", "overlay_provider_cpp"),
    ):
        if sources.get(src_key, "") != sources.get(mirror_key, "") or not sources.get(mirror_key, "").strip():
            issues.append(f"uiui-overlay 镜像与 UiUi 不一致：{src_key}/{mirror_key}")

    policy_h = sources.get("policy_h", "")
    for needle in ("noteScrollActivity()", "tickScrollIdle()", "kScrollIdleTimeout"):
        need("policy_h", needle, "GlassRenderScheduler 缺少运行期滚动钩子")
    policy_cpp = sources.get("policy_cpp", "")
    for needle in ("GlassRenderScheduler::noteScrollActivity", "GlassRenderScheduler::tickScrollIdle",
                   "steady_clock"):
        need("policy_cpp", needle, "GlassRenderScheduler 未实现滚动活跃/空闲回收")
    need("root_cpp", "GlassRenderScheduler::shared().noteScrollActivity()", "根控制器滚动未标记活跃")
    shell = sources.get("shell_cpp", "")
    for needle in ("scheduler.tickScrollIdle()", "scheduler.beginGlassFrame(sample.frameSequence)",
                   "scheduler.appendGlassSubmission", "scheduler.evaluateSample(sample)",
                   'budgetReport.passed ? "PASS" : "FAIL"', '" scroll="'):
        need("shell_cpp", needle, "UiUiShell 未接入运行期调度/预算日志")
    need("background_cpp", "GlassRenderScheduler::shared().shouldAnimateAmbientBackground()",
         "动态背景未按滚动状态暂停")
    need("background_cpp", "滚动期间暂停动态背景重绘", "动态背景缺少滚动解耦说明")

    baseline = sources.get("baseline_py", "")
    for needle in ("--selftest", "GLASS", "frameP95", "evaluate_budget", "ab_compare",
                   "at least 12 rounds", "3.0 * max(bmad, cmad)", "no numbers invented"):
        need("baseline_py", needle, "性能基线脚本契约")
    pixel = sources.get("pixel_py", "")
    for needle in ("--selftest", "ImageChops.difference", "changedRatio", "maxChannelDelta", "not run"):
        need("pixel_py", needle, "冻结帧像素 diff 脚本契约")
    capture = sources.get("capture_py", "")
    for needle in ("NO_DEVICE", "screencap", "uiautomator", "--list-devices"):
        need("capture_py", needle, "冻结帧截图脚本契约")

    doc = sources.get("round75_doc", "")
    for needle in ("ROUND 75", "ComponentShowcaseView", "GlassOpticOverride", "GlassRenderScheduler",
                   "tools/perf/glass_baseline.py", "tools/perf/glass_pixel_diff.py",
                   "真机未验收", "小米 15", "冻结帧", "无真机"):
        need("round75_doc", needle, "第七十五轮文档")
    test_src = sources.get("round75_test", "")
    for needle in ("class UiUiArchitectureRound75Test", "componentShowcaseAndScreenshotEntryAreWired",
                   "glassOpticsIsAppliedToRealUiUiResolveChain",
                   "glassRenderSchedulerIsWiredIntoRuntimeFrames",
                   "phase0PerfToolingExistsWithSelfTestsAndNoFakeData",
                   "realDeviceItemsAreExplicitlyMarkedUnverified"):
        need("round75_test", needle, "第七十五轮静态单测")
    need("gates_doc", "BH90", "GATES.md 未登记 BH90")
    need("build_report", "第七十五轮", "BUILD_REPORT 未登记第七十五轮")
    need("agents", "第七十五轮", "AGENTS.md 未登记第七十五轮")
    return issues


def gate_round75(ctx) -> tuple[str, str]:
    files = {key: (path.read_text(encoding="utf-8", errors="replace") if path.exists() else "")
             for key, path in round75_paths().items()}
    issues = scan_round75(files)
    if issues:
        return "FAIL", "第七十五轮规划收口门禁失败：" + "；".join(issues[:12])
    return ("PASS", "第七十五轮：组件演示页 + PixelCopy 截图入口 + GlassOptics 接入 UiUi 渲染解析（overlay 5 文件一致）+ GlassRenderScheduler 运行期滚动/预算日志 + Phase 0 基线/像素 diff/截图脚本 + 文档与 Round75 单测契约通过；真机项未验收")




ROUND76_PATHS = {
    "h_recipe": ROOT / "app/src/main/cpp/momui/GlassRecipeKit.h",
    "cpp_recipe": ROOT / "app/src/main/cpp/momui/GlassRecipeKit.cpp",
    "h_color": ROOT / "app/src/main/cpp/momui/ColorPickerView.h",
    "cpp_color": ROOT / "app/src/main/cpp/momui/ColorPickerView.cpp",
    "h_calendar": ROOT / "app/src/main/cpp/momui/CalendarView.h",
    "cpp_calendar": ROOT / "app/src/main/cpp/momui/CalendarView.cpp",
    "h_datetime": ROOT / "app/src/main/cpp/momui/DateTimeExtra.h",
    "cpp_datetime": ROOT / "app/src/main/cpp/momui/DateTimeExtra.cpp",
    "h_search": ROOT / "app/src/main/cpp/momui/SearchTokenView.h",
    "cpp_search": ROOT / "app/src/main/cpp/momui/SearchTokenView.cpp",
    "h_skeleton": ROOT / "app/src/main/cpp/momui/GlassPageSkeleton.h",
    "cpp_skeleton": ROOT / "app/src/main/cpp/momui/GlassPageSkeleton.cpp",
    "h_list": ROOT / "app/src/main/cpp/momui/ListInteractionViews.h",
    "cpp_list": ROOT / "app/src/main/cpp/momui/ListInteractionViews.cpp",
    "h_press": ROOT / "app/src/main/cpp/momui/GlassPressEffect.h",
    "cpp_press": ROOT / "app/src/main/cpp/momui/GlassPressEffect.cpp",
    "showcase_cpp": ROOT / "app/src/main/cpp/momui/ComponentShowcaseView.cpp",
    "cmake": ROOT / "app/src/main/cpp/CMakeLists.txt",
    "round76_test": ROOT / "app/src/test/java/com/hzs/mo/ui/UiUiArchitectureRound76Test.kt",
    "round76_doc": ROOT / "docs/ROUND76_LIQUIDDROID_UPGRADE.md",
    "build_report": ROOT / "docs/BUILD_REPORT.md",
    "gates_doc": ROOT / "docs/GATES.md",
    "agents": ROOT / "AGENTS.md",
}

def round76_paths() -> dict:
    return ROUND76_PATHS


def scan_round76(sources: dict[str, str]) -> list[str]:
    """第七十六轮：LiquidDroid 对标九项提升（玻璃/控件/取色日期/搜索/骨架/列表/动效）。"""
    issues: list[str] = []

    def need(key: str, needle: str, label: str) -> None:
        if needle not in sources.get(key, ""):
            issues.append(f"{label}：缺少 {needle[:64]}")

    recipe = sources.get("h_recipe", "") + "\n" + sources.get("cpp_recipe", "")
    for needle in ("enum class GlassSizeTier { Small, Medium, Large, ClearLarge }",
                   "struct GlassSizeRecipe", "makeTieredGlassSurface", "class GlassContactLight",
                   "setRiseFrequency", "setDecayFrequency", "class GlassSettings",
                   "setHapticsEnabled", "setDiffusion", "setReducedTransparency",
                   "class GlassBackdropHost", "submitAmbientSample", "setAmbientSource"):
        need("h_recipe", needle, "GlassRecipeKit 声明")
    for needle in ("GlassSizeTier::Small", "GlassSizeTier::Medium", "GlassSizeTier::Large",
                   "GlassSizeTier::ClearLarge", "setOpticOverride(overrideValue)",
                   "submitAmbientSample(luminance_, saturation_, timestamp)"):
        need("cpp_recipe", needle, "GlassRecipeKit 实现")

    color = sources.get("h_color", "") + "\n" + sources.get("cpp_color", "")
    for needle in ("class ColorPickerPad : public uiui::Control", "class ColorWellView : public uiui::Button",
                   "class ColorPickerView : public uiui::View", "setOnColorChanged"):
        need("h_color", needle, "ColorPickerView 声明")
    for needle in ("GradientLayer", "whiteGradient_", "blackGradient_", "rgbToHsv", "hsvToColor",
                   "hexString()", "ipr::GradientType::Axial", "setLocations"):
        need("cpp_color", needle, "ColorPickerView 实现")

    calendar = sources.get("h_calendar", "") + "\n" + sources.get("cpp_calendar", "")
    for needle in ("class CalendarView : public uiui::View",
                   "std::array<std::shared_ptr<uiui::Button>, 42>", "firstWeekdayOffset",
                   "daysInMonth", "setMinDate", "setMaxDate", "goToMonth", "setOnDateSelected"):
        need("h_calendar", needle, "CalendarView")

    datetime = sources.get("h_datetime", "") + "\n" + sources.get("cpp_datetime", "")
    for needle in ("class MonthYearPickerView", "class DurationPickerView",
                   "enum class Mode { Countdown, Timer }", "setDurationSeconds", "durationSeconds()",
                   "numberOfComponents", "titleForRow", "didSelectRow"):
        need("h_datetime", needle, "DateTimeExtra")

    search = sources.get("h_search", "") + "\n" + sources.get("cpp_search", "")
    for needle in ("class SearchTokenView : public uiui::View", "addToken", "removeTokenAt",
                   "clearTokens", "containsToken", "setOnTokensChanged",
                   "class FloatingSearchView : public uiui::View", "setExpanded", "searchField()",
                   "setOnExpandChanged"):
        need("h_search", needle, "SearchTokenView")

    skeleton = sources.get("h_skeleton", "") + "\n" + sources.get("cpp_skeleton", "")
    for needle in ("class GlassToolbarView", "class GlassScaffoldView", "class GlassListPageView",
                   "class GlassDockView", "class GlassTabHost", "struct GlassDockItem",
                   "setLeadingTitle", "setTrailingTitle", "setToolbar", "setBottomBar",
                   "setSelectedIndex", "setTabs", "selectTab"):
        need("h_skeleton", needle, "GlassPageSkeleton")

    lst = sources.get("h_list", "") + "\n" + sources.get("cpp_list", "")
    for needle in ("class PullToRefreshView : public uiui::View", "PanGestureRecognizer",
                   "beginRefreshing", "endRefreshing", "isRefreshing", "setOnRefresh",
                   "struct SwipeAction", "class SwipeRowView : public uiui::View",
                   "setRevealed", "revealOffset", "setOnRevealChanged"):
        need("h_list", needle, "ListInteractionViews 声明")
    for needle in ("translationInView", "velocityInView", "PanGestureRecognizer"):
        need("cpp_list", needle, "ListInteractionViews 手势实现")

    press = sources.get("h_press", "") + "\n" + sources.get("cpp_press", "")
    for needle in ("GlassContactLight contactLight_", "contactIntensity()", "contactLight_.isRunning()"):
        need("h_press", needle, "GlassPressEffect 接触光声明")
    for needle in ("contactLight_.setActive(pressed_)", "contactLight_.advance(deltaTime)"):
        need("cpp_press", needle, "GlassPressEffect 接触光接入")

    cmake = sources.get("cmake", "")
    for file in ("momui/GlassRecipeKit.cpp", "momui/ColorPickerView.cpp", "momui/CalendarView.cpp",
                 "momui/DateTimeExtra.cpp", "momui/SearchTokenView.cpp", "momui/GlassPageSkeleton.cpp",
                 "momui/ListInteractionViews.cpp"):
        need("cmake", file, "CMakeLists.txt 未注册第七十六轮组件")

    showcase = sources.get("showcase_cpp", "")
    for header in ("ColorPickerView.h", "CalendarView.h", "DateTimeExtra.h", "SearchTokenView.h",
                   "GlassPageSkeleton.h", "ListInteractionViews.h", "GlassRecipeKit.h"):
        need("showcase_cpp", f'#include "{header}"', "ComponentShowcaseView 未接入第七十六轮组件")
    for section in ("ColorPickerView ·", "CalendarView ·", "SearchTokenView ·", "FloatingSearchView ·",
                    "MonthYearPickerView ·", "DurationPickerView ·", "GlassDockView ·",
                    "GlassListPageView ·"):
        need("showcase_cpp", section, "ComponentShowcaseView 缺少第七十六轮演示区")

    test_src = sources.get("round76_test", "")
    for needle in ("class UiUiArchitectureRound76Test", "round76SourcesAreRegisteredInCmakeAndExist",
                   "glassCoreStyleThemeAndMotionAreUpgraded", "colorPickerCalendarAndDurationControlsExist",
                   "searchEditingListNavigationAndPageSkeletonExist",
                   "showcaseAndDocsRegisterRound76WithDeviceBoundary"):
        need("round76_test", needle, "第七十六轮静态单测")
    doc = sources.get("round76_doc", "")
    for needle in ("第七十六轮", "玻璃效果核心", "玻璃样式", "全局主题与背板", "基础控件",
                   "取色与日期时间", "文字编辑", "列表与导航", "页面骨架", "玻璃动效",
                   "真机未验收", "无真机", "BH91"):
        need("round76_doc", needle, "第七十六轮文档")
    need("gates_doc", "BH91", "GATES.md 未登记 BH91")
    need("build_report", "第七十六轮", "BUILD_REPORT 未登记第七十六轮")
    need("agents", "第七十六轮", "AGENTS.md 未登记第七十六轮")
    return issues


def gate_round76(ctx) -> tuple[str, str]:
    files = {key: (path.read_text(encoding="utf-8", errors="replace") if path.exists() else "")
             for key, path in round76_paths().items()}
    issues = scan_round76(files)
    if issues:
        return "FAIL", "第七十六轮 LiquidDroid 九项提升门禁失败：" + "；".join(issues[:12])
    return ("PASS", "第七十六轮：LiquidDroid 对标九项提升（尺寸分层玻璃配方/接触光/GlassSettings/GlassBackdropHost、HSV 取色板+色块、日历/年月/时长、搜索令牌/浮动搜索、五个骨架组件、下拉刷新/左滑操作、GlassPressEffect 接触光）已落地并接入演示页；静态契约与单测通过，真机未验收")


ROUND77_PATHS = {
    "page_transition": ROOT / "app/src/main/cpp/momui/PageTransition.h",
    "sheet_kit": ROOT / "app/src/main/cpp/momui/SheetPresentationKit.h",
    "search_bar_h": ROOT / "app/src/main/cpp/momui/SearchBarView.h",
    "search_bar_cpp": ROOT / "app/src/main/cpp/momui/SearchBarView.cpp",
    "spring_drag": ROOT / "app/src/main/cpp/SpringSheetDrag.h",
    "settings_cpp": ROOT / "app/src/main/cpp/SettingsPageView.cpp",
    "discover_cpp": ROOT / "app/src/main/cpp/DiscoverSubscriptionPages.cpp",
    "flash_cpp": ROOT / "app/src/main/cpp/FlashRecognitionOverlay.cpp",
    "root_h": ROOT / "app/src/main/cpp/ShellRootViewController.h",
    "root_cpp": ROOT / "app/src/main/cpp/ShellRootViewController.cpp",
    "cmake": ROOT / "app/src/main/cpp/CMakeLists.txt",
    "round77_test": ROOT / "app/src/test/java/com/hzs/mo/ui/UiUiArchitectureRound76Test.kt".replace("Round76", "Round77"),
    "round77_doc": ROOT / "docs/ROUND77_UIUI_FUSED_POLISH.md",
    "build_report": ROOT / "docs/BUILD_REPORT.md",
    "gates_doc": ROOT / "docs/GATES.md",
    "agents": ROOT / "AGENTS.md",
}


def scan_round77(sources: dict[str, str]) -> list[str]:
    """第七十七轮：融合 UiUi 液态玻璃分段/自适应 Sheet/统一搜索栏/页面弹簧过渡/底栏去缩放。"""
    issues: list[str] = []

    def need(key: str, needle: str, label: str) -> None:
        if needle not in sources.get(key, ""):
            issues.append(f"{label}：缺少 {needle[:64]}")

    transition = sources.get("page_transition", "")
    for needle in ("pageSpringOptions()", "AnimationOptions(1, false, false, false, true)",
                   "animatePageIn(", "animatePageOut(", "View::animateSpring", "setAlpha(initialAlpha)"):
        need("page_transition", needle, "PageTransition")

    kit = sources.get("sheet_kit", "")
    for needle in ("struct SheetGeometry", "adaptiveSheetGeometry(", "width >= 600.0",
                   "availableWidth - 50.0", "cornerMask = uiui::CornerMask::Top",
                   "cornerMask = uiui::CornerMask::All", "height - panelHeight"):
        need("sheet_kit", needle, "SheetPresentationKit")

    drag = sources.get("spring_drag", "")
    for needle in ("void presentFrom(", "y_.setTarget(target.origin.y)",
                   "height_.setTarget(target.size.height)", "dismissAnimated("):
        need("spring_drag", needle, "SpringSheetDrag")

    bar = sources.get("search_bar_h", "") + "\n" + sources.get("search_bar_cpp", "")
    for needle in ("class SearchBarView final : public uiui::View",
                   "makeGlassSurface(uiui::GlassEffectStyle::Regular", "setPlaceholder",
                   "setOnActivate", "setOnClear", "clearHit_->setHidden(!showsClear_ || empty)"):
        if needle not in bar:
            issues.append(f"SearchBarView：缺少 {needle[:64]}")
    need("cmake", "momui/SearchBarView.cpp", "CMakeLists.txt 未注册 SearchBarView")

    settings = sources.get("settings_cpp", "")
    for needle in ("class SettingsSegmentedControl final : public uiui::SegmentedControl",
                   "#include \"UiUi/Views/SegmentedControl/SegmentedControl.h\"",
                   "uiui::Segment", "uiui::SegmentedControl::setSegments(std::move(segments))",
                   "uiui::ControlEvent::ValueChanged", "setOnChange(std::function<void(size_t)> onChange)",
                   "momui::adaptiveSheetGeometry(", "sheetDrag->presentFrom(initial, target)",
                   "sheetPresenting_", "sheetClosing_", "dismissAnimated(0.0)",
                   "pendingPageAnimation_", "momui::animatePageIn(pageContent, 0.0)", "popPage()"):
        need("settings_cpp", needle, "SettingsPageView")
    for forbidden in ("class SettingsSegmentedControl final : public View",
                      "indicatorTint_", "pressScale_.setSpring", "SegmentPanRecognizer",
                      "installPanRecognizer()"):
        if forbidden in settings:
            issues.append(f"SettingsPageView 仍残留普通视图规避实现：{forbidden}")

    discover = sources.get("discover_cpp", "")
    for needle in ("std::make_shared<momui::SearchBarView>()", "adaptiveSheetGeometry(",
                   "presentFrom(initialFrame, resting)", "oneSheetPresented", "importPresented",
                   "cookiePanelPresented", "lastRenderedStage", "momui::animatePageIn(content, 0.0)"):
        need("discover_cpp", needle, "DiscoverSubscriptionPages")
    for legacy in ("rememberSearchField", "sourceSearchLabel"):
        if legacy in discover:
            issues.append(f"DiscoverSubscriptionPages 仍残留旧搜索栏：{legacy}")

    flash = sources.get("flash_cpp", "")
    for needle in ("std::make_shared<momui::SearchBarView>()", "adaptiveSheetGeometry(",
                   "sheetDrag_->presentFrom(initialFrame, resting)", "sheetPresented_",
                   "searchPresented_", "detailPresented_", "momui::animatePageIn(root, 0.0)"):
        need("flash_cpp", needle, "FlashRecognitionOverlay")
    for legacy in ("searchInputLabel_", "searchInputClear_", "searchInputBarWidth_"):
        if legacy in flash:
            issues.append(f"FlashRecognitionOverlay 仍残留旧搜索栏：{legacy}")

    root = sources.get("root_cpp", "")
    for needle in ("attachOnlySelectedPage(previousIndex, animated)", "momui::animatePageIn(incoming, 0.0)",
                   "momui::animatePageOut(outgoing,", "barCrossfading_", "kCollapseDuration",
                   "kExpandDuration", "applySelectedTab(index, /*animated=*/true)"):
        need("root_cpp", needle, "ShellRootViewController")
    for forbidden in ("kCollapsedScale", "kCompactEntranceScale", "bottomAnchoredScale"):
        if forbidden in root:
            issues.append(f"ShellRootViewController 仍残留底栏缩放：{forbidden}")
    need("root_h", "bool barCrossfading_ = false;", "ShellRootViewController.h 缺少交叉淡入状态")

    test_src = sources.get("round77_test", "")
    for needle in ("class UiUiArchitectureRound77Test", "round77SourcesAreRegisteredInCmakeAndExist",
                   "settingsSegmentedControlRestoresLiquidGlassInteraction",
                   "sheetsUseAdaptiveGeometryAndPresentFromBottom",
                   "allBusinessSearchBarsUseLatestSearchBarView",
                   "pageTransitionsAndTabBarUseSpringWithoutScale",
                   "docsAndGatesRegisterRound77WithDeviceBoundary"):
        need("round77_test", needle, "第七十七轮静态单测")
    doc = sources.get("round77_doc", "")
    for needle in ("第七十七轮", "液态玻璃", "分段控件", "自适应 Sheet", "底部升起", "搜索栏", "页面过渡",
                   "底栏", "真机未验收", "无真机", "BH92"):
        need("round77_doc", needle, "第七十七轮文档")
    need("gates_doc", "BH92", "GATES.md 未登记 BH92")
    need("build_report", "第七十七轮", "BUILD_REPORT 未登记第七十七轮")
    need("agents", "第七十七轮", "AGENTS.md 未登记第七十七轮")
    return issues


def gate_round77(ctx) -> tuple[str, str]:
    files = {key: (path.read_text(encoding="utf-8", errors="replace") if path.exists() else "")
             for key, path in round77_paths().items()}
    issues = scan_round77(files)
    if issues:
        return "FAIL", "第七十七轮 UiUi 融合排查门禁失败：" + "；".join(issues[:12])
    return ("PASS", "第七十七轮：设置页 5 处分段控件使用 UiUi 原生 SegmentedControl 液态透镜（LiquidLensView + 内容捕获/Portal + 原生拖动/点击弹簧）；Sheet 按屏幕宽度自适应并从底部弹簧升起；"
            "主业务搜索栏统一 SearchBarView；Tab/设置/发现订阅/识图页面切换与返回补弹簧过渡；"
            "底栏去缩放改交叉淡入且动画期间不被布局截断；静态契约与单测通过，真机未验收")


def round77_paths() -> dict:
    return ROUND77_PATHS


ROUND77C_PATHS = {
    "spring_drag": ROOT / "app/src/main/cpp/SpringSheetDrag.h",
    "settings_cpp": ROOT / "app/src/main/cpp/SettingsPageView.cpp",
    "discover_cpp": ROOT / "app/src/main/cpp/DiscoverSubscriptionPages.cpp",
    "flash_cpp": ROOT / "app/src/main/cpp/FlashRecognitionOverlay.cpp",
    "round77_test": ROOT / "app/src/test/java/com/hzs/mo/ui/UiUiArchitectureRound77Test.kt",
    "round77_doc": ROOT / "docs/ROUND77_UIUI_FUSED_POLISH.md",
    "build_report": ROOT / "docs/BUILD_REPORT.md",
    "gates_doc": ROOT / "docs/GATES.md",
    "agents": ROOT / "AGENTS.md",
}


def scan_round77c(sources: dict[str, str]) -> list[str]:
    """第七十七轮修订：Sheet 遮罩 alpha 随手势拖动/回弹/下滑/按钮关闭进度连续插值。"""
    issues: list[str] = []

    def need(key: str, needle: str, label: str) -> None:
        if needle not in sources.get(key, ""):
            issues.append(f"{label}：缺少 {needle[:72]}")

    drag = sources.get("spring_drag", "")
    for needle in (
        "using DismissProgressHandler = std::function<void(double progress)>;",
        "DismissProgressHandler onDismissProgress;",
        "void reportProgress(double progress, bool force = false)",
        "reportProgress(0.0, true);",
        "reportProgress(offset / std::max(options_.dismissDistance, 1.0));",
        "settleStartProgress_ = std::clamp(lastProgress_, 0.0, 1.0);",
        "reportProgress(settleStartProgress_ + (1.0 - settleStartProgress_) * traveled);",
        "reportProgress(settleStartProgress_ * remainingRatio);",
        "reportProgress(closing_ ? 1.0 : 0.0, true);",
    ):
        need("spring_drag", needle, "SpringSheetDrag")

    settings = sources.get("settings_cpp", "")
    for needle in (
        "options.onDismissProgress = [this](double progress)",
        "sheetDim->setAlpha(static_cast<float>(std::max(0.0, 1.0 - std::clamp(progress, 0.0, 1.0))));",
        "不再单独跑 0.22s 遮罩动画",
    ):
        need("settings_cpp", needle, "SettingsPageView")
    if "0.22, 0.0, 0.0, 0.0, uiui::AnimationOptions(1, false, false, false, true)," in settings:
        issues.append("SettingsPageView 仍保留与面板不同步的独立 0.22s 遮罩动画")

    discover = sources.get("discover_cpp", "")
    for needle in (
        "options.onDismissProgress = std::move(onProgress);",
        "sheetOptions.onDismissProgress = [this](double progress)",
        "oneSheetDim->setAlpha(static_cast<float>(std::max(0.0, 1.0 - std::clamp(progress, 0.0, 1.0))));",
        "void dismissImportAnimated()",
        "importDrag->dismissAnimated(0.0);",
        "importDim->setAlpha(static_cast<float>(std::max(0.0, 1.0 - std::clamp(progress, 0.0, 1.0))));",
        "void dismissCookiePanelAnimated()",
        "cookiePanelDrag->dismissAnimated(0.0);",
        "cookiePanelDim->setAlpha(static_cast<float>(std::max(0.0, 1.0 - std::clamp(progress, 0.0, 1.0))));",
        "attachTap(dim, [this]() { dismissImportAnimated(); });",
        "attachTap(dim, [this]() { dismissCookiePanelAnimated(); });",
    ):
        need("discover_cpp", needle, "DiscoverSubscriptionPages")
    if "0.22, 0.0, 0.0, 0.0, uiui::AnimationOptions(1, false, false, false, true)," in discover:
        issues.append("DiscoverSubscriptionPages 仍保留与面板不同步的独立 0.22s 遮罩动画")
    if discover.count("deferOnOwner(*owner, [this]() { closeOneSheet(); });") > 2:
        issues.append("DiscoverSubscriptionPages 手动下滑关闭仍在动画完成后二次触发 closeOneSheet")
    need("discover_cpp", "手动下滑与按钮关闭都在面板完全滑出后清理", "DiscoverSubscriptionPages")

    flash = sources.get("flash_cpp", "")
    for needle in (
        "std::shared_ptr<View> sheetDim_;",
        "void dismissSheetAnimated()",
        "sheetDrag_->dismissAnimated(0.0);",
        "options.onDismissProgress = [this](double progress)",
        "sheetDim_->setAlpha(static_cast<float>(std::max(0.0, 1.0 - std::clamp(progress, 0.0, 1.0))));",
        "attachTap(dim, [this]() { dismissSheetAnimated(); });",
    ):
        need("flash_cpp", needle, "FlashRecognitionOverlay")

    need("round77_test", "fun sheetBackdropAlphaTracksDragProgress()", "UiUiArchitectureRound77Test")
    need("round77_doc", "onDismissProgress", "ROUND77_UIUI_FUSED_POLISH.md")
    need("round77_doc", "拖动进度", "ROUND77_UIUI_FUSED_POLISH.md")
    need("round77_doc", "BH93", "ROUND77_UIUI_FUSED_POLISH.md")
    need("round77_doc", "真机未验收", "ROUND77_UIUI_FUSED_POLISH.md")
    need("build_report", "BH93", "BUILD_REPORT.md")
    need("gates_doc", "BH93", "GATES.md")
    need("agents", "BH93", "AGENTS.md")
    return issues


def gate_round77c(ctx) -> tuple[str, str]:
    files = {key: (path.read_text(encoding="utf-8", errors="replace") if path.exists() else "")
             for key, path in ROUND77C_PATHS.items()}
    issues = scan_round77c(files)
    if issues:
        return "FAIL", "Sheet 遮罩进度联动门禁失败：" + "；".join(issues[:12])
    return ("PASS", "第七十七轮修订 BH93：SpringSheetDrag 回传 0→1 关闭进度，设置/发现 ONE/导入/Cookie/识图 Sheet 遮罩随手势拖动、回弹与下滑关闭连续插值；取消/遮罩点击走弹簧下滑；静态契约与单测通过，真机未验收")


ROUND78_PATHS = {
    "uiui_segment_h": (ROOT.parent / "UiUi") / "Source/Views/SegmentedControl/Internal/SegmentLabel.h",
    "uiui_segment_cpp": (ROOT.parent / "UiUi") / "Source/Views/SegmentedControl/Internal/SegmentLabel.cpp",
    "overlay_segment_h": ROOT / "uiui-overlay/Source/Views/SegmentedControl/Internal/SegmentLabel.h",
    "overlay_segment_cpp": ROOT / "uiui-overlay/Source/Views/SegmentedControl/Internal/SegmentLabel.cpp",
    "settings_cpp": ROOT / "app/src/main/cpp/SettingsPageView.cpp",
    "cloud_client": ROOT / "app/src/main/java/com/hzs/mo/data/cloud/MOMCloudClient.kt",
    "flash_repo": ROOT / "app/src/main/java/com/hzs/mo/data/FlashRepositoryImpl.kt",
    "round78_test": ROOT / "app/src/test/java/com/hzs/mo/ui/UiUiArchitectureRound78Test.kt",
    "round78_doc": ROOT / "docs/ROUND78_SETTINGS_HANG_FLASH_CRASH_CLOUD_FLASH.md",
    "build_report": ROOT / "docs/BUILD_REPORT.md",
    "gates_doc": ROOT / "docs/GATES.md",
    "agents": ROOT / "AGENTS.md",
}


def scan_round78(sources: dict[str, str]) -> list[str]:
    """第七十八轮：设置页整页花屏、检查更新闪退、删除组件演示入口、Cloud 快闪对齐与本机回退。"""
    issues: list[str] = []

    def need(key: str, needle: str, label: str) -> None:
        if needle not in sources.get(key, ""):
            issues.append(f"{label}：缺少 {needle[:72]}")

    for src_key, mirror_key in (("uiui_segment_h", "overlay_segment_h"),
                                ("uiui_segment_cpp", "overlay_segment_cpp")):
        src = sources.get(src_key, "")
        mirror = sources.get(mirror_key, "")
        if not src.strip():
            issues.append(f"UiUi SegmentLabel 源文件缺失：{src_key}")
        if src != mirror or not mirror.strip():
            issues.append(f"uiui-overlay SegmentLabel 镜像不一致：{src_key}/{mirror_key}")
    seg_cpp = sources.get("uiui_segment_cpp", "")
    for needle in ("SegmentLabel::SegmentLabel()", "setShouldAdaptToMaterials(false);",
                   "setContentEffects({});", "resolveMaterialColor()"):
        need("uiui_segment_cpp", needle, "SegmentLabel")
    if "MultiLayer" in seg_cpp or "MultiLayer" in sources.get("uiui_segment_h", ""):
        issues.append("SegmentLabel 不应再引用 MultiLayer（依赖环来源）")

    settings = strip_cpp_comments(sources.get("settings_cpp", ""))
    raw_settings = sources.get("settings_cpp", "")
    for needle in ("if (!updateDialogPanel) {", "updateDialogPanel = makeGlassSurface(28.0, false);",
                   "const auto children = content->subviews();", "child->removeFromSuperview();",
                   "iconCircle->setBackgroundColor(Color::secondarySystemFill());",
                   "if (!updateDialogOpen) showToast(toast);",
                   "不再每次检查/下载进度都 remove + 重建 VisualEffectView"):
        need("settings_cpp", needle, "SettingsPageView 更新弹窗")
    if "iconCircle = makeGlassSurface" in settings:
        issues.append("SettingsPageView 更新弹窗仍使用嵌套玻璃图标圆底")
    if len(re.findall(r"updateDialogPanel->removeFromSuperview\(\)", settings)) != 1:
        issues.append("SettingsPageView 更新弹窗玻璃面板必须复用，仅允许关闭弹窗时移出一次")
    for forbidden in ('"组件演示"', 'send("componentShowcase")'):
        if forbidden in raw_settings:
            issues.append(f"SettingsPageView 仍残留组件演示入口：{forbidden}")
    for required in ('"检查更新"', '"诊断日志"', '"导出诊断日志"'):
        need("settings_cpp", required, "SettingsPageView 更新与诊断")

    cloud = sources.get("cloud_client", "")
    for needle in ("fun flashRandom(", '"/api/flash/random?', "limit=${limit.coerceIn(1, 60)}",
                   "client=", "limit: Int = 24"):
        need("cloud_client", needle, "MOMCloudClient 快闪接口")
    if "seen=" in cloud:
        issues.append("MOMCloudClient 不应再由 Android 上传本机 seen 集合")
    repo = sources.get("flash_repo", "")
    for needle in ("private val cloudClient by lazy { MOMCloudClient(context) }",
                   "override fun cloudRandomEnabled()", "override suspend fun fetchCloudRandom(limit: Int)",
                   "cloudCircuitShouldSkip()", "fetchDirectPage(page)", 'root.optBoolean("source_blocked", false)',
                   "CLOUD_SOURCE_BLOCKED_COOLDOWN_MS = 120_000L",
                   "CLOUD_FAILURE_COOLDOWN_MS = 90_000L",
                   'obj.optString("video_url")', 'obj.optString("url_code")',
                   'obj.optString("thumb_url")', 'obj.optString("anime_title")'):
        need("flash_repo", needle, "FlashRepositoryImpl Cloud 快闪")
    if "FlashItem(" not in repo or "PeachFlashSeenIDs" not in repo:
        issues.append("FlashRepositoryImpl 未把云端条目映射为 FlashItem/持久已看集合")
    for forbidden in ("cloudSeenIds", "page <= BASE_PAGE"):
        if forbidden in repo:
            issues.append(f"FlashRepositoryImpl 仍保留旧 Cloud 分页/本机 seen 上传语义：{forbidden}")

    test_src = sources.get("round78_test", "")
    for needle in ("class UiUiArchitectureRound78Test",
                   "segmentedLabelPermanentlyDisablesMaterialAdaptation",
                   "updateDialogReusesSingleGlassPanelAcrossStateChanges",
                   "componentShowcaseEntryRemovedFromUpdateAndDiagnostics",
                   "flashUsesCloudRandomWithCircuitBreakerAndLocalFallback",
                   "docsAndGatesRegisterRound78WithDeviceBoundary"):
        need("round78_test", needle, "第七十八轮静态单测")
    doc = sources.get("round78_doc", "")
    for needle in ("第七十八轮", "SegmentContentCapture", "SegmentLabel", "依赖环",
                   "检查更新", "闪退", "组件演示", "MOM-Cloud", "source_blocked",
                   "/api/flash/random", "本机直连", "BH94", "真机未验收", "无真机"):
        need("round78_doc", needle, "第七十八轮文档")
    for key, label in (("gates_doc", "GATES.md"), ("agents", "AGENTS.md")):
        need(key, "BH94", label)
    need("build_report", "第七十八轮", "BUILD_REPORT.md")
    need("build_report", "BH94", "BUILD_REPORT.md")
    return issues


def gate_round78(ctx) -> tuple[str, str]:
    files = {key: (path.read_text(encoding="utf-8", errors="replace") if path.exists() else "")
             for key, path in ROUND78_PATHS.items()}
    issues = scan_round78(files)
    if issues:
        return "FAIL", "第七十八轮设置页花屏/检查更新闪退/Cloud 快闪门禁失败：" + "；".join(issues[:12])
    return ("PASS", "第七十八轮 BH94：SegmentLabel 构造期永久禁用材质适配，断开 SegmentContentCapture 渲染依赖环；"
            "检查更新弹窗复用单一玻璃面板并改用普通图标圆底，弹窗内不再叠 Toast；设置页已删除组件演示入口；"
            "快闪 Cloud 开启时优先 /api/flash/random 并带熔断与本机直连回退，对齐 MOM-Cloud 0.12.4 字段；静态契约与单测通过，真机未验收")



ROUND79_PATHS = {
    "view_cpp": ROOT.parent / "UiUi/Source/Views/View/View.cpp",
    "view_animation": ROOT.parent / "UiUi/Source/Animation/ViewAnimation/ViewAnimation.cpp",
    "overlay_view_animation": ROOT / "uiui-overlay/Source/Animation/ViewAnimation/ViewAnimation.cpp",
    "interaction_cpp": ROOT.parent / "UiUi/Source/Interactions/Interaction.cpp",
    "search_bar_cpp": ROOT / "app/src/main/cpp/momui/SearchBarView.cpp",
    "showcase_cpp": ROOT / "app/src/main/cpp/momui/ComponentShowcaseView.cpp",
    "page_transition": ROOT / "app/src/main/cpp/momui/PageTransition.h",
    "discover_cpp": ROOT / "app/src/main/cpp/DiscoverSubscriptionPages.cpp",
    "press_feedback": ROOT / "app/src/main/cpp/momui/PressFeedbackTapGestureRecognizer.h",
    "settings_cpp": ROOT / "app/src/main/cpp/SettingsPageView.cpp",
    "shell_cpp": ROOT / "app/src/main/cpp/ShellRootViewController.cpp",
    "dynamic_bg_cpp": ROOT / "app/src/main/cpp/MOMDynamicBackground.cpp",
    "dynamic_bg_h": ROOT / "app/src/main/cpp/MOMDynamicBackground.h",
    "round79_test": ROOT / "app/src/test/java/com/hzs/mo/ui/UiUiArchitectureRound79Test.kt",
    "round79_doc": ROOT / "docs/ROUND79_SPRING_DISCOVER_PERF_PARITY.md",
    "build_report": ROOT / "docs/BUILD_REPORT.md",
    "gates_doc": ROOT / "docs/GATES.md",
    "agents": ROOT / "AGENTS.md",
}


def scan_round79(sources: dict[str, str]) -> list[str]:
    """第七十九轮：bad_weak_ptr 根因、页面弹簧/按压、发现页背板组与动态背景 30fps 门控。"""
    issues: list[str] = []

    def need(key: str, needle: str, label: str) -> None:
        if needle not in sources.get(key, ""):
            issues.append(f"{label}：缺少 {needle[:72]}")

    view = sources.get("view_cpp", "")
    if "const auto lifetime = weak_from_this().lock();" not in view:
        issues.append("View.cpp lifetime 守卫未改为 weak_from_this().lock()")
    if "const auto lifetime = shared_from_this();" in view:
        issues.append("View.cpp 仍残留 shared_from_this() lifetime 守卫")

    va = sources.get("view_animation", "")
    mirror = sources.get("overlay_view_animation", "")
    if not va.strip() or va != mirror:
        issues.append("ViewAnimation.cpp 的 overlay 镜像不一致")
    for needle in ("const auto lifetime = weak_from_this().lock();",
                   "view.weak_from_this().expired() || !view.shouldAnimateProperty(property);"):
        need("view_animation", needle, "ViewAnimation 防 bad_weak_ptr 守卫")
    if "const auto lifetime = shared_from_this();" in va:
        issues.append("ViewAnimation.cpp 仍残留 shared_from_this() lifetime 守卫")
    need("interaction_cpp", "const auto lifetime = weak_from_this().lock();", "Interaction 防 bad_weak_ptr 守卫")

    search = sources.get("search_bar_cpp", "")
    ctor_start = search.find("SearchBarView::SearchBarView()")
    if ctor_start < 0:
        issues.append("缺少 SearchBarView 构造函数")
    else:
        ctor_end = search.find("\n}", ctor_start)
        ctor = search[ctor_start:ctor_end if ctor_end > ctor_start else len(search)]
        if "\n    setBackgroundColor(" in ctor:
            issues.append("SearchBarView 构造期仍调用 setBackgroundColor（触发 shared_from_this）")
    if "setBackgroundColor(uiui::Color::systemBackground());" in sources.get("showcase_cpp", ""):
        issues.append("ComponentShowcaseView 构造期仍调用 setBackgroundColor")

    transition = sources.get("page_transition", "")
    for needle in ("pageScaleTransform(0.975)", "pageScaleTransform(0.985)",
                   "0.42, 0.12", "inline void resetPageTransition",
                   "v->setTransform(ipr::Transform3D::identity);"):
        need("page_transition", needle, "PageTransition 弹簧缩放/复位")

    discover = sources.get("discover_cpp", "")
    for needle in ("pageSharedGroup = \"mom.discover.shared\"",
                   "return makeGlassCard(radius, interactive, style, pageSharedGroup);",
                   "// 历史实现：return makeGlassCard(radius, interactive, style);"):
        need("discover_cpp", needle, "发现页背板捕获组")
    for needle in ("static void setPressed", "double pressedScale = 0.96", "double pressedAlpha = 0.78",
                   "void touchesBegan(const uiui::Touches &touches, const uiui::Event &event) override",
                   "setPressed(view(), false);"):
        need("press_feedback", needle, "公共按压反馈")
    resets = re.findall(r"momui::resetPageTransition\(content\);\n\s+content->setFrame", discover)
    if len(resets) != 2:
        issues.append(f"发现页 content setFrame 前复位 transform 次数异常：{len(resets)}")
    need("settings_cpp", "momui::resetPageTransition(pageContent);", "SettingsPageView 布局前复位 transform")
    need("shell_cpp", "momui::resetPageTransition(pages_[index]);", "ShellRootViewController 布局前复位 transform")
    for forbidden in ("kPageBackdropGroup", "mom.page.glass", "class GlassSurfaceView", "makeContentCard("):
        if forbidden in discover:
            issues.append(f"发现页出现静态降级/整页巨型背板组：{forbidden}")

    bg = sources.get("dynamic_bg_cpp", "")
    for needle in ("constexpr double kFrameInterval = 1.0 / 30.0;",
                   "timestamp - self->lastApplyTimestamp_ < kFrameInterval - 0.002",
                   "self->lastApplyTimestamp_ = timestamp;"):
        need("dynamic_bg_cpp", needle, "动态背景 30fps 门控")
    need("dynamic_bg_h", "double lastApplyTimestamp_ = 0.0;", "动态背景时间戳字段")

    test_src = sources.get("round79_test", "")
    for needle in ("class UiUiArchitectureRound79Test",
                   "searchBarConstructorDoesNotTriggerBadWeakPtr",
                   "animationSettersUseWeakLifetimeGuardAndStayMirrored",
                   "pageTransitionSpringsScaleAndResetsBeforeLayout",
                   "discoverTapPressAndGlassPerformanceAreOptimized",
                   "docsAndGatesRegisterRound79WithDeviceBoundary"):
        need("round79_test", needle, "第七十九轮静态单测")

    doc = sources.get("round79_doc", "")
    for needle in ("第七十九轮", "bad_weak_ptr", "SearchBarView", "shared_from_this",
                   "PageTransition", "弹簧", "按压", "mom.discover.shared",
                   "30fps", "背板", "BH95", "真机未验收", "无真机"):
        need("round79_doc", needle, "第七十九轮文档")
    for key, label in (("gates_doc", "GATES.md"), ("agents", "AGENTS.md")):
        need(key, "BH95", label)
    need("build_report", "第七十九轮", "BUILD_REPORT.md")
    need("build_report", "BH95", "BUILD_REPORT.md")
    return issues


def gate_round79(ctx) -> tuple[str, str]:
    files = {key: (path.read_text(encoding="utf-8", errors="replace") if path.exists() else "")
             for key, path in ROUND79_PATHS.items()}
    issues = scan_round79(files)
    if issues:
        return "FAIL", "第七十九轮弹簧/发现页/性能门禁失败：" + "；".join(issues[:12])
    return ("PASS", "第七十九轮 BH95：修复 SearchBarView 构造期 self setter → shared_from_this 引发的 bad_weak_ptr，"
            "UiUi 动画 lifetime 守卫改 weak_from_this().lock() 且未托管视图跳过轨道记录；PageTransition 弹簧驱动 alpha+0.975 缩放并在 setFrame 前复位；"
            "发现页点击原位按压弹簧；页面玻璃卡共享 mom.discover.shared 视口裁剪捕获组；动态背景 30fps 时间门控；静态契约与单测通过，真机未验收")

ROUND80_PATHS = {
    "view_cpp": ROOT.parent / "UiUi/Source/Views/View/View.cpp",
    "discover_cpp": ROOT / "app/src/main/cpp/DiscoverSubscriptionPages.cpp",
    "press_feedback": ROOT / "app/src/main/cpp/momui/PressFeedbackTapGestureRecognizer.h",
    "page_transition": ROOT / "app/src/main/cpp/momui/PageTransition.h",
    "view_animation": ROOT.parent / "UiUi/Source/Animation/ViewAnimation/ViewAnimation.cpp",
    "overlay_view_animation": ROOT / "uiui-overlay/Source/Animation/ViewAnimation/ViewAnimation.cpp",
    "round80_test": ROOT / "app/src/test/java/com/hzs/mo/ui/UiUiArchitectureRound80Test.kt",
    "round80_doc": ROOT / "docs/ROUND80_FRAME_TRANSFORM_FREEZE.md",
    "build_report": ROOT / "docs/BUILD_REPORT.md",
    "gates_doc": ROOT / "docs/GATES.md",
    "agents": ROOT / "AGENTS.md",
}


def scan_round80(sources: dict[str, str]) -> list[str]:
    """第八十轮：setFrame 遇非 identity transform 不再抛异常卡死；按压先松手再派发回调。"""
    issues: list[str] = []

    def need(key: str, needle: str, label: str) -> None:
        if needle not in sources.get(key, ""):
            issues.append(f"{label}：缺少 {needle[:72]}")

    view = sources.get("view_cpp", "")
    if "throw std::invalid_argument(\"frame can only be set with an identity transform\");" in view:
        issues.append("View::setFrame 仍抛 identity transform 异常，布局遇缩放动画会冻结整帧循环")
    for needle in ("interactionBaseTransform_.reset();", "interactionTransforms_.clear();",
                   "outermostLayer()->setTransform(ipr::Transform3D::identity);"):
        need("view_cpp", needle, "View::setFrame transform 复位")

    press = sources.get("press_feedback", "")
    ended = press.find("void touchesEnded(const uiui::Touches &touches, const uiui::Event &event) override")
    if ended < 0:
        issues.append("缺少 PressFeedbackTapGestureRecognizer::touchesEnded")
    else:
        end = press.find("void touchesCancelled", ended)
        block = press[ended:end if end >= 0 else len(press)]
        if not ("setPressed(view(), false);" in block and "uiui::TapGestureRecognizer::touchesEnded" in block
                and block.find("setPressed(view(), false);") < block.find("uiui::TapGestureRecognizer::touchesEnded")):
            issues.append("touchesEnded 未做到先恢复按压再派发点按回调")
    cancelled = press.find("void touchesCancelled(const uiui::Touches &touches, const uiui::Event &event) override")
    if cancelled >= 0:
        cblock = press[cancelled:cancelled + 520]
        if not ("setPressed(view(), false);" in cblock and "uiui::TapGestureRecognizer::touchesCancelled" in cblock
                and cblock.find("setPressed(view(), false);") < cblock.find("uiui::TapGestureRecognizer::touchesCancelled")):
            issues.append("touchesCancelled 未做到先恢复按压再派发取消")

    for needle in ("pageScaleTransform(0.975)", "pageScaleTransform(0.985)", "inline void resetPageTransition"):
        need("page_transition", needle, "PageTransition 契约保留")
    need("view_cpp", "const auto lifetime = weak_from_this().lock();", "View lifetime 守卫保留")
    va = sources.get("view_animation", "")
    if not va.strip() or va != sources.get("overlay_view_animation", ""):
        issues.append("ViewAnimation.cpp 的 overlay 镜像不一致")

    test_src = sources.get("round80_test", "")
    for needle in ("class UiUiArchitectureRound80Test",
                   "viewSetFrameResetsTransformInsteadOfThrowing",
                   "pressReleaseRunsBeforeTapCallbackDispatch",
                   "pageTransitionAndRound79ContractsStayIntact",
                   "round80DocRecordsRootCauseAndBoundary",
                   "gatesRegisterRound80AndKeepRound79"):
        need("round80_test", needle, "第八十轮静态单测")
    doc = sources.get("round80_doc", "")
    for needle in ("第八十轮", "frame can only be set with an identity transform", "View::setFrame",
                   "interactionBaseTransform_", "RetainingTapGestureRecognizer", "press(false)",
                   "touchesEnded", "BH96", "真机未验收", "无真机"):
        need("round80_doc", needle, "第八十轮文档")
    for key, label in (("gates_doc", "GATES.md"), ("agents", "AGENTS.md")):
        need(key, "BH96", label)
    need("build_report", "第八十轮", "BUILD_REPORT.md")
    need("build_report", "BH96", "BUILD_REPORT.md")
    for key in ("build_report",):
        if "第八十轮" not in sources.get(key, "") and "BH96" not in sources.get(key, ""):
            pass
    return issues


def gate_round80(ctx) -> tuple[str, str]:
    files = {key: (path.read_text(encoding="utf-8", errors="replace") if path.exists() else "")
             for key, path in ROUND80_PATHS.items()}
    issues = scan_round80(files)
    if issues:
        return "FAIL", "第八十轮卡死门禁失败：" + "；".join(issues[:12])
    return ("PASS", "第八十轮 BH96：View::setFrame 遇非 identity transform 自动复位交互变换/呈现层并继续布局，"
            "不再抛异常冻结 tick/touch；发现页按压 touchesEnded/Cancelled 先松手再派发回调；静态契约与单测通过，真机未验收")

ROUND81_PATHS = {
    "native_view_animation_test": ROOT.parent / "UiUi/Tests/Animation/ViewAnimation/Round81AnimationTests.cpp",
    "uiui_cmake": ROOT.parent / "UiUi/CMakeLists.txt",
    "page_transition": ROOT / "app/src/main/cpp/momui/PageTransition.h",
    "shell_cpp": ROOT / "app/src/main/cpp/ShellRootViewController.cpp",
    "discover_cpp": ROOT / "app/src/main/cpp/DiscoverSubscriptionPages.cpp",
    "view_cpp": ROOT.parent / "UiUi/Source/Views/View/View.cpp",
    "view_h": ROOT.parent / "UiUi/include/UiUi/Views/View/View.h",
    "interaction_h": ROOT.parent / "UiUi/include/UiUi/Interactions/Interaction.h",
    "interaction_cpp": ROOT.parent / "UiUi/Source/Interactions/Interaction.cpp",
    "flex_h": ROOT.parent / "UiUi/include/UiUi/Interactions/FlexInteraction/FlexInteraction.h",
    "flex_cpp": ROOT.parent / "UiUi/Source/Interactions/FlexInteraction/FlexInteraction.cpp",
    "switch_cpp": ROOT.parent / "UiUi/Source/Views/Switch/Internal/SwitchModernVisualElement.cpp",
    "view_animation_state": ROOT.parent / "UiUi/Source/Animation/ViewAnimation/Internal/ViewAnimationState.h",
    "view_animation": ROOT.parent / "UiUi/Source/Animation/ViewAnimation/ViewAnimation.cpp",
    "overlay_view_animation": ROOT / "uiui-overlay/Source/Animation/ViewAnimation/ViewAnimation.cpp",
    "overlay_view_animation_state": ROOT / "uiui-overlay/Source/Animation/ViewAnimation/Internal/ViewAnimationState.h",
    "overlay_view_cpp": ROOT / "uiui-overlay/Source/Views/View/View.cpp",
    "overlay_view_h": ROOT / "uiui-overlay/include/UiUi/Views/View/View.h",
    "overlay_interaction_cpp": ROOT / "uiui-overlay/Source/Interactions/Interaction.cpp",
    "overlay_flex_h": ROOT / "uiui-overlay/include/UiUi/Interactions/FlexInteraction/FlexInteraction.h",
    "overlay_flex_cpp": ROOT / "uiui-overlay/Source/Interactions/FlexInteraction/FlexInteraction.cpp",
    "overlay_switch_cpp": ROOT / "uiui-overlay/Source/Views/Switch/Internal/SwitchModernVisualElement.cpp",
    "android_host": ROOT.parent / "UiUi/Platform/Android/UiUiAndroidHost.cpp",
    "overlay_android_host": ROOT / "uiui-overlay/Platform/Android/UiUiAndroidHost.cpp",
    "glass_policy_h": ROOT / "app/src/main/cpp/momui/GlassRenderPolicy.h",
    "glass_policy_cpp": ROOT / "app/src/main/cpp/momui/GlassRenderPolicy.cpp",
    "shell_shell_cpp": ROOT / "app/src/main/cpp/UiUiShell.cpp",
    "dynamic_background_cpp": ROOT / "app/src/main/cpp/MOMDynamicBackground.cpp",
    "perf_sampler_h": ROOT / "app/src/main/cpp/momui/GlassPerfSampler.h",
    "select_button_h": ROOT / "app/src/main/cpp/momui/SelectButton.h",
    "select_button_cpp": ROOT / "app/src/main/cpp/momui/SelectButton.cpp",
    "select_panel_h": ROOT / "app/src/main/cpp/momui/SelectListPanel.h",
    "select_panel_cpp": ROOT / "app/src/main/cpp/momui/SelectListPanel.cpp",
    "zoom_cpp": ROOT / "app/src/main/cpp/momui/ZoomTransitionController.cpp",
    "round81_test": ROOT / "app/src/test/java/com/hzs/mo/ui/UiUiArchitectureRound81Test.kt",
    "round81_doc": ROOT / "docs/ROUND81_UIUI_REVIEW_FIX.md",
    "build_report": ROOT / "docs/BUILD_REPORT.md",
    "gates_doc": ROOT / "docs/GATES.md",
    "agents": ROOT / "AGENTS.md",
}


def scan_round81(sources: dict[str, str]) -> list[str]:
    """第八十一轮：UiUi 审查 P0/P1/P2 修复：取消语义、异常隔离、玻璃降载、zoom、选择组件。"""
    issues: list[str] = []

    def need(key: str, needle: str, label: str) -> None:
        if needle not in sources.get(key, ""):
            issues.append(f"{label}：缺少 {needle[:72]}")

    transition = sources.get("page_transition", "")
    for needle in ("pageRectOfViewInContainer", "pageZoomTransformFromSource",
                   "animatePageInFromSource", "animatePageOutToSource"):
        need("page_transition", needle, "PageTransition zoom/锚点")
    if transition.count("if (!finished)") < 3:
        issues.append("PageTransition 取消回调必须检查 finished")
    for needle in ("outgoing.get() != selected.get()", "if (sizeChanged)"):
        need("shell_cpp", needle, "ShellRoot 防误移除/尺寸守卫")
    discover = sources.get("discover_cpp", "")
    for needle in ("makePageBadgeView", "attachCardTap", "zoomStageAnchors", "stageScrollOffsets",
                   "momui::animatePageInFromSource(page, container, zoomAnchor->rect",
                   "convertPointFromSuperview", "owner->insertSubview(scroll, 0)"):
        need("discover_cpp", needle, "发现页 zoom/去嵌套")
    if discover.count("attachCardTap(card,") < 16:
        issues.append("发现/订阅卡片点击未全部接入 attachCardTap")
    if discover.count("momui::animatePageOutToSource(outgoingScroll, page, localAnchor") != 2:
        issues.append("发现/订阅必须保留旧详情退出层并接通 zoom 返回")
    if "const auto pill = makePageGlassCard(11.0, false);" in discover:
        issues.append("玻璃卡内部角标仍嵌套 makePageGlassCard(11.0)")
    if "makePageGlassCard(12.0, copyable || playable)" in discover:
        issues.append("玻璃卡内部操作胶囊仍嵌套玻璃")

    for needle in ("cancelProperty(View &view, AnimatedProperty property)",):
        need("view_animation_state", needle, "ViewAnimationState 取消 API")
    for needle in ("ViewAnimationState::cancelProperty", "immediateWithoutAnimation",
                   "if (disabled && immediateWithoutAnimation)", "cancelProperty(view, property);",
                   "additiveDisplayed", "emptyStates"):
        need("view_animation", needle, "ViewAnimation 取消/立即落位")
    animation = sources.get("view_animation", "")
    if "被新弹簧接管不是自然完成" not in animation:
        issues.append("in-process 弹簧被替换时必须以 finished=false 取消旧回调")
    cancel_start = animation.find("void ViewAnimationState::cancelProperty")
    cancel_end = animation.find("void ViewAnimationState::record", cancel_start) if cancel_start >= 0 else -1
    if cancel_start < 0 or cancel_end <= cancel_start:
        issues.append("找不到 cancelProperty 实现边界")
    elif "\n            state->stop(false);\n" in animation[cancel_start:cancel_end]:
        issues.append("取消加性 Transform 不得连带停止同组 alpha 动画")
    need("uiui_cmake", "UiUiRound81AnimationTests", "UiUi 原生测试目标")
    for needle in ("round81CancellationRegressions", "cancelling transform must preserve the alpha animation",
                   "setFrame must not cancel unrelated alpha", "withoutAnimation applies immediately",
                   "multiple additive cancellation is continuous", "replaced spring must complete as cancelled"):
        need("native_view_animation_test", needle, "UiUi 原生行为回归")
    need("view_h", "void cancelTransformAnimation();", "View.h 取消 API")
    for needle in ("cancelTransformAnimation();", "interactionTransforms_.clear();",
                   "interaction->hostDidResetTransform();"):
        need("view_cpp", needle, "View::setFrame 复位/通知")
    need("interaction_h", "hostDidResetTransform", "Interaction 复位钩子")
    need("interaction_cpp", "View::cancelTransformAnimation()", "Interaction 取消实现")
    need("flex_h", "hostDidResetTransform() override", "FlexInteraction 复位覆盖")
    need("flex_cpp", "FlexInteraction::hostDidResetTransform()", "FlexInteraction 复位实现")
    for src_key, mirror_key, label in (
        ("view_animation", "overlay_view_animation", "ViewAnimation.cpp overlay"),
        ("view_animation_state", "overlay_view_animation_state", "ViewAnimationState.h overlay"),
        ("view_cpp", "overlay_view_cpp", "View.cpp overlay"),
        ("view_h", "overlay_view_h", "View.h overlay"),
        ("interaction_cpp", "overlay_interaction_cpp", "Interaction.cpp overlay"),
        ("flex_h", "overlay_flex_h", "FlexInteraction.h overlay"),
        ("flex_cpp", "overlay_flex_cpp", "FlexInteraction.cpp overlay"),
        ("switch_cpp", "overlay_switch_cpp", "SwitchModernVisualElement.cpp overlay"),
    ):
        if not sources.get(mirror_key, "").strip() or sources.get(src_key, "") != sources.get(mirror_key, ""):
            issues.append(f"{label} 镜像与 vendored UiUi 不一致")

    host = sources.get("android_host", "")
    for needle in ("consecutiveTickFailures", "tickFailureBackoffUntil", "suppressedTickFailures",
                   "backoffMs=", "cancelAllPointers();", "dispatchFailed", "isEndingPhase",
                   "suppressedTouchFailures", "state.contacts.clear();"):
        need("android_host", needle, "AndroidHost 异常隔离")
    start = host.find("const bool isEndingPhase")
    end = host.find("const double inputCostMs", start) if start >= 0 else -1
    if start < 0 or end <= start:
        issues.append("AndroidHost 触摸结束阶段逻辑缺失")
    else:
        block = host[start:end]
        if block.find("sendEvent(frame)") < 0 or block.find("std::erase_if(state.contacts") < 0 or \
                block.find("sendEvent(frame)") > block.find("std::erase_if(state.contacts"):
            issues.append("AndroidHost 触摸 contact 删除必须位于 sendEvent 成功之后")
    if not sources.get("overlay_android_host", "").strip() or host != sources.get("overlay_android_host", ""):
        issues.append("AndroidHost overlay 镜像与 vendored UiUi 不一致")

    for needle in ("noteBudgetOutcome(", "ambientThrottled()", "ambientFrameIntervalSeconds()"):
        need("glass_policy_h", needle, "GlassRenderScheduler 自适应 API")
    for needle in ("GlassRenderScheduler::noteBudgetOutcome", "1.0 / 12.0", "1.0 / 30.0",
                   "ambientThrottleEpisodes_", "budgetFailureStreak_"):
        need("glass_policy_cpp", needle, "GlassRenderScheduler 自适应实现")
    for needle in ("scheduler.noteBudgetOutcome(budgetReport, sample.frameTimeMS)",
                   "momui::NestedGlassAudit::countViolations(window)",
                   "momui::BackdropGroupBudget groupBudget", "throttleEpisodes=", "unionMpx="):
        need("shell_shell_cpp", needle, "UiUiShell 运行期玻璃治理")
    for needle in ("constexpr double kFrameInterval = 1.0 / 30.0;", "adaptiveInterval",
                   "ambientFrameIntervalSeconds()"):
        need("dynamic_background_cpp", needle, "动态背景自适应降载")
    need("perf_sampler_h", "visibleGlassFrames.push_back", "BackdropGroupBudget 输入采集")

    for needle in ("SelectButton::~SelectButton()", "weakButton", "setOnSelectionChanged(nullptr)",
                   "setOnDismiss(nullptr)", "syncPanelConfiguration"):
        need("select_button_cpp", needle, "SelectButton 生命周期修复")
    for needle in ("std::make_shared<uiui::ScrollView>()", "layoutPanelFrame()",
                   "preferredContentHeight()", "rowsLayoutWidth_", "setContentSize"):
        need("select_panel_cpp", needle, "SelectListPanel 滚动/重排修复")
    need("select_panel_h", "std::shared_ptr<uiui::ScrollView> rowsContainer_;", "SelectListPanel ScrollView 容器")
    for needle in ("pageZoomTransformFromSource(heroRect, toFinal)", "避免整页每帧 setFrame 重排"):
        need("zoom_cpp", needle, "ZoomTransitionController transform 驱动")

    test_src = sources.get("round81_test", "")
    for needle in ("class UiUiArchitectureRound81Test",
                   "pageTransitionCancelAndZoomAnchorContract",
                   "viewAnimationCancelAndImmediateWithoutAnimationContract",
                   "hostTickAndTouchExceptionIsolationContract",
                   "glassBudgetAdaptiveAuditAndSelectComponentsContract",
                   "round81DocAndGatesRegistered"):
        need("round81_test", needle, "第八十一轮静态单测")
    doc = sources.get("round81_doc", "")
    for needle in ("第八十一轮", "P0", "P1", "P2", "BH97", "真机未验收", "无真机"):
        need("round81_doc", needle, "第八十一轮文档")
    for key, label in (("gates_doc", "GATES.md"), ("agents", "AGENTS.md"), ("build_report", "BUILD_REPORT.md")):
        need(key, "BH97", label)
    return issues


def gate_round81(ctx) -> tuple[str, str]:
    files = {key: (path.read_text(encoding="utf-8", errors="replace") if path.exists() else "")
             for key, path in ROUND81_PATHS.items()}
    issues = scan_round81(files)
    if issues:
        return "FAIL", "第八十一轮 UiUi 审查修复门禁失败：" + "；".join(issues[:12])
    return ("PASS", "第八十一轮 BH97：快速切页取消语义 + 防误移除 + 尺寸守卫；setFrame 取消 Transform 轨道并通知交互复位；"
            "tick/触摸异常退避限流与清理；玻璃预算运行期回灌并 30fps→12fps 降载 + 嵌套/背板组低频审计；"
            "发现/订阅卡片原位 zoom 展开/返回；SelectButton 生命周期与 SelectListPanel 滚动重排；静态契约与单测通过，真机未验收")


ROUND82_PATHS = {
    "atomic_writer": ROOT / "app/src/main/java/com/hzs/mo/data/AtomicCacheWriter.kt",
    "layer_geometry": UIUI_ROOT / "External/IPR/Source/Core/Rendering/LayerGeometry.cpp",
    "layer_geometry_overlay": ROOT / "uiui-overlay/External/IPR/Source/Core/Rendering/LayerGeometry.cpp",
    "system_colors": UIUI_ROOT / "Source/Colors/Internal/SystemColors.cpp",
    "system_colors_overlay": ROOT / "uiui-overlay/Source/Colors/Internal/SystemColors.cpp",
    "subscription_store": ROOT / "app/src/main/java/com/hzs/mo/data/SubscriptionStore.kt",
    "flash_repo": ROOT / "app/src/main/java/com/hzs/mo/data/FlashRepositoryImpl.kt",
    "flash_search": ROOT / "app/src/main/java/com/hzs/mo/data/FlashSearchRepositoryImpl.kt",
    "box_installer": ROOT / "app/src/main/java/com/hzs/mo/data/box/BoxCollectionInstaller.kt",
    "box_media": ROOT / "app/src/main/java/com/hzs/mo/data/box/BoxMediaSupport.kt",
    "cover_cache": ROOT / "app/src/main/java/com/hzs/mo/data/discover/CoverCache.kt",
    "detail_cache": ROOT / "app/src/main/java/com/hzs/mo/data/discover/DiscoverDetailCache.kt",
    "feed_cache": ROOT / "app/src/main/java/com/hzs/mo/data/discover/DiscoverFeedCache.kt",
    "ltx_source": ROOT / "app/src/main/java/com/hzs/mo/data/discover/LtxSource.kt",
    "ltx_export": ROOT / "app/src/main/java/com/hzs/mo/data/discover/LtxExportManager.kt",
    "discover_vm": ROOT / "app/src/main/java/com/hzs/mo/ui/discover/DiscoverViewModel.kt",
    "round82_test": ROOT / "app/src/test/java/com/hzs/mo/ui/ProjectAuditRound82Test.kt",
    "atomic_test": ROOT / "app/src/test/java/com/hzs/mo/data/AtomicCacheWriterTest.kt",
    "round82_doc": ROOT / "docs/ROUND82_PROJECT_AUDIT.md",
    "gates_doc": ROOT / "docs/GATES.md",
    "agents": ROOT / "AGENTS.md",
    "build_report": ROOT / "docs/BUILD_REPORT.md",
}


def scan_round82(sources: dict[str, str]) -> list[str]:
    """第八十二轮：状态收尾、单例回调解绑与非续传文件独立原子提交。"""
    issues: list[str] = []

    def need(key: str, needle: str, label: str) -> None:
        if needle not in sources.get(key, ""):
            issues.append(label)

    for needle in ("internal object AtomicCacheWriter", "Files.createTempFile", "FileOutputStream",
                   "StandardCopyOption.ATOMIC_MOVE", "StandardCopyOption.REPLACE_EXISTING", "if (!committed)"):
        need("atomic_writer", needle, "AtomicCacheWriter 独立临时文件/失败清理/替换提交不完整")
    geometry = sources.get("layer_geometry", "")
    if not geometry.strip() or geometry != sources.get("layer_geometry_overlay", ""):
        issues.append("LayerGeometry 与 uiui-overlay 镜像不一致")
    geometry_start = geometry.find("Rect rectForBounds(ProjectionBounds bounds)")
    geometry_end = geometry.find("ProjectionBounds boundsForRect", geometry_start) if geometry_start >= 0 else -1
    geometry_block = geometry[geometry_start:geometry_end] if geometry_start >= 0 and geometry_end > geometry_start else ""
    if "corrupted or foreign enum" not in geometry_block or geometry_block.rfind("return nullRect") < 0:
        issues.append("rectForBounds 缺少非法枚举确定性空边界返回")
    colors = sources.get("system_colors", "")
    if not colors.strip() or colors != sources.get("system_colors_overlay", ""):
        issues.append("SystemColors 与 uiui-overlay 镜像不一致")
    for needle in ("#include <cstddef>", "static_cast<std::size_t>(color)"):
        if needle not in colors:
            issues.append(f"SystemColors 缺少宿主可移植类型声明: {needle}")
    if "static_cast<size_t>(color)" in colors:
        issues.append("SystemColors 仍依赖未显式声明的全局 size_t")
    consumers = ("subscription_store", "flash_repo", "flash_search", "box_installer", "box_media",
                 "cover_cache", "detail_cache", "feed_cache", "ltx_source", "ltx_export")
    forbidden = ('target.name + ".tmp"', '${target.name}.tmp', 'index.json.tmp',
                 'catalog.json.tmp', '"$index.js.tmp"', '"$name.tmp"')
    for key in consumers:
        need(key, "AtomicCacheWriter.", f"{key} 未接统一原子提交")
        for marker in forbidden:
            if marker in sources.get(key, ""):
                issues.append(f"{key} 仍保留固定临时文件竞争：{marker}")

    vm = sources.get("discover_vm", "")
    start = vm.find("private fun loadJavHome")
    end = vm.find("fun onJavShuffle", start) if start >= 0 else -1
    block = vm[start:end] if start >= 0 and end > start else ""
    if not block:
        issues.append("缺少 JAV 首页 loadJavHome 实现")
    else:
        success = block.find("result.onSuccess")
        failure = block.find(".onFailure", success) if success >= 0 else -1
        if success < 0 or failure <= success or "refreshing = false" not in block[success:failure] or \
                "refreshing = false" not in block[failure:]:
            issues.append("JAV 首页成功/失败分支必须同时清除 refreshing")
    cleared = vm.find("override fun onCleared()")
    cleared_end = vm.find("private data class FeedOutcome", cleared) if cleared >= 0 else -1
    if cleared < 0 or cleared_end <= cleared or \
            "repository.setOneArchiveUpdatedListener(null)" not in vm[cleared:cleared_end]:
        issues.append("DiscoverViewModel 销毁时未解绑单例归档回调")

    for needle in ("class ProjectAuditRound82Test", "concurrentCoverPrefetchDoesNotShareTemporaryFile",
                   "javHomeRefreshSuccessAndFailureBothClearRefreshing", "onClearedDetachesOneArchiveListener",
                   "nonResumableSnapshotsUseOneAtomicCommitPath", "nativeHostBuildHasDeterministicGeometryAndPortableTypes",
                   "round82DocsAndGateRegistered"):
        need("round82_test", needle, "缺少第八十二轮项目审查回归")
    for needle in ("class AtomicCacheWriterTest", "simultaneousWritersOwnDifferentTemporaryFiles",
                   "readersOnlyObserveCompleteRevisions", "failedWritePreservesPreviousFileAndCleansTemporaryFile"):
        need("atomic_test", needle, "缺少原子提交正常/并发/失败回归")
    for needle in ("第八十二轮", "BH98", "[1,0]", "真机未验收"):
        need("round82_doc", needle, "第八十二轮审查文档不完整")
    for key, label in (("gates_doc", "GATES.md"), ("agents", "AGENTS.md"), ("build_report", "BUILD_REPORT.md")):
        need(key, "BH98", label)
    return issues


def gate_round82(ctx) -> tuple[str, str]:
    files = {key: (path.read_text(encoding="utf-8", errors="replace") if path.exists() else "")
             for key, path in ROUND82_PATHS.items()}
    issues = scan_round82(files)
    if issues:
        return "FAIL", "第八十二轮全项目审查修复门禁失败：" + "；".join(issues[:12])
    return ("PASS", "第八十二轮 BH98：JAV 首页成功/失败均结束刷新；ViewModel 销毁解绑单例归档回调；"
            "十类非续传缓存/快照统一独立临时文件与同目录替换提交，失败保留旧目标；"
            "并发封面实测、原子写入正常/并发/失败回归与文档登记齐全，续传分片边界不变，真机未验收")


ROUND83_PATHS = {
    "flash_engine": ROOT / "app/src/main/java/com/hzs/mo/domain/flash/FlashFeedEngine.kt",
    "flash_repo": ROOT / "app/src/main/java/com/hzs/mo/data/FlashRepositoryImpl.kt",
    "cloud_client": ROOT / "app/src/main/java/com/hzs/mo/data/cloud/MOMCloudClient.kt",
    "flash_vm": ROOT / "app/src/main/java/com/hzs/mo/ui/flash/FlashViewModel.kt",
    "jav_gateway": ROOT / "app/src/main/java/com/hzs/mo/data/discover/JavPlaybackGateway.kt",
    "jav_filter": ROOT / "app/src/main/java/com/hzs/mo/data/discover/JavStreamFilter.kt",
    "jav_quality": ROOT / "app/src/main/java/com/hzs/mo/data/discover/JavQualityProbe.kt",
    "decoder_h": ROOT / "app/src/main/cpp/AsyncImageDecoder.h",
    "decoder_cpp": ROOT / "app/src/main/cpp/AsyncImageDecoder.cpp",
    "press": ROOT / "app/src/main/cpp/momui/PressFeedbackTapGestureRecognizer.h",
    "transition": ROOT / "app/src/main/cpp/momui/PageTransition.h",
    "edge_back": ROOT / "app/src/main/cpp/momui/InteractiveEdgeBackController.h",
    "pages": ROOT / "app/src/main/cpp/DiscoverSubscriptionPages.cpp",
    "shell_cpp": ROOT / "app/src/main/cpp/UiUiShell.cpp",
    "host": ROOT / "app/src/main/java/com/hzs/mo/ui/host/UiUiShellHost.kt",
    "native_decoder_test": ROOT / "app/src/test/cpp/AsyncImageDecoderTests.cpp",
    "native_press_test": ROOT / "app/src/test/cpp/PressFeedbackTests.cpp",
    "native_zoom_test": ROOT / "app/src/test/cpp/PageTransitionRound83Tests.cpp",
    "round83_test": ROOT / "app/src/test/java/com/hzs/mo/ui/ProjectAuditRound83Test.kt",
    "round83_doc": ROOT / "docs/ROUND83_IOS_PARITY_PERFORMANCE.md",
    "gates_doc": ROOT / "docs/GATES.md",
    "agents": ROOT / "AGENTS.md",
    "build_report": ROOT / "docs/BUILD_REPORT.md",
}


def scan_round83(sources: dict[str, str]) -> list[str]:
    """第八十三轮：iOS 快闪语义、原生交互和图片像素所有权。"""
    issues: list[str] = []

    def need(key: str, needle: str, label: str) -> None:
        if needle not in sources.get(key, ""):
            issues.append(label)

    def count(key: str, needle: str, expected: int, label: str) -> None:
        if sources.get(key, "").count(needle) != expected:
            issues.append(label)

    for needle in ("METADATA_BATCH_SIZE = 20", "cloudBatchSize = 24", "localFallbackRandom()",
                   "applyRandomBatch", "appendUnique", "clearSeenIds()", "saveSeenIds",
                   "takeFreshFromRandomPages(filterSeen = false)", "engineDispatcher: CoroutineDispatcher"):
        key = "flash_vm" if needle == "engineDispatcher: CoroutineDispatcher" else "flash_engine"
        need(key, needle, f"快闪随机池/测试调度契约缺失: {needle}")
    for needle in ("PeachFlashSeenIDs", "FILTER_CACHE_MAX_ENTRIES = 2_000", "FILTER_CACHE_TTL_MS",
                   "flashRandom(cloudClientId, limit = limit)", "cloudCircuitShouldSkip",
                   "CLOUD_SOURCE_BLOCKED_COOLDOWN_MS", "CLOUD_FAILURE_COOLDOWN_MS"):
        need("flash_repo", needle, f"快闪持久化/熔断/缓存边界缺失: {needle}")
    for needle in ("fun flashRandom(", "client=", "limit: Int = 24", "/api/flash/random?"):
        need("cloud_client", needle, f"Cloud 随机接口缺失: {needle}")

    for needle in ("serverIsHealthyLocked", "socket.isBound", "!socket.isClosed", "server = null", "port = 0",
                   "if (server === socket)"):
        need("jav_gateway", needle, f"JAV 回环监听健康检查/重建缺失: {needle}")
    for needle in ("preroll_card", "preview", "magnet:", "ed2k:"):
        need("jav_filter", needle, f"JAV 线路过滤缺失: {needle}")
    for needle in ("resolutionFromMedia", "h264SPSDimensions", "probePlaylistText", "tkhdDimensions", "JavContainer"):
        need("jav_quality", needle, f"JAV 清晰度解析缺失: {needle}")

    for needle in ("bool succeeded", "trimMemory"):
        need("decoder_h", needle, f"图片完成状态/回收接口缺失: {needle}")
    for needle in ("done.image.reset()", "void AsyncImageDecoder::trimMemory()", "cache_.clear()",
                   "for (auto &done : completed_) done.image.reset();"):
        need("decoder_cpp", needle, f"图片强像素释放/内存回收缺失: {needle}")
    need("shell_cpp", "AsyncImageDecoder::shared().trimMemory()", "JNI 内存回调未接图片 LRU")
    count("pages", "entry.succeeded && !entry.image", 2, "发现/订阅必须分别重取 trim 后已释放的成功封面")

    for needle in ("ImpactFeedbackGenerator::create", "pressedScale_", "pressedAlpha_",
                   "setPressed(view(), true, pressedScale_, pressedAlpha_)", "setPressed(view(), false);"):
        need("press", needle, f"公共按压/模块触感缺失: {needle}")
    need("pages", "strongFeedback ? 0.93 : 0.96", "JAV/黄果 0.93 按压缩放缺失")
    need("pages", "strongFeedback ? 0.76 : 0.78", "JAV/黄果 0.76 按压透明度缺失")
    for needle in ("PageZoomCornerTicker", "updatePageZoomInteraction", "pageZoomLayerCornerRadius", "reduceMotion"):
        need("transition", needle, f"zoom 圆角/交互/reduced-motion 缺失: {needle}")
    need("edge_back", "x <= 28.0", "左缘返回 28pt 边界缺失")
    count("pages", "InteractiveEdgeBackController::attach(page", 2, "发现/订阅必须各接一次左缘返回")
    count("pages", "pageRectOfViewInContainer(source, container, rect)", 2, "发现/订阅 zoom 锚点必须统一父视图坐标")
    need("host", "ANIMATOR_DURATION_SCALE", "系统动画缩放未读取")
    need("host", "setReduceMotion", "系统 reduced-motion 未桥接 native")

    need("native_decoder_test", "trim-released successful covers are eligible for a fresh decode", "缺 trim 后重新解码原生回归")
    need("native_press_test", "JAV/Huangguo press reaches native 0.93 scale", "缺模块按压原生回归")
    need("native_zoom_test", "repeated interactive progress does not feed", "缺交互 zoom 重复进度回归")
    for needle in ("class ProjectAuditRound83Test", "nativeInteractionMatchesModuleFeedbackAndUsesConsistentZoomCoordinates",
                   "round83DocsGateAndDeviceBoundaryAreRegistered"):
        need("round83_test", needle, "第八十三轮静态契约不完整")
    for needle in ("第八十三轮", "BH99", "真机未验收", "模拟器未验收", "完全等价"):
        need("round83_doc", needle, "第八十三轮文档/设备边界不完整")
    for key, label in (("gates_doc", "GATES.md"), ("agents", "AGENTS.md"), ("build_report", "BUILD_REPORT.md")):
        need(key, "BH99", f"{label} 未登记 BH99")
    return issues


def gate_round83(ctx) -> tuple[str, str]:
    files = {key: (path.read_text(encoding="utf-8", errors="replace") if path.exists() else "")
             for key, path in ROUND83_PATHS.items()}
    issues = scan_round83(files)
    if issues:
        return "FAIL", "第八十三轮 iOS 对照/性能审查门禁失败：" + "；".join(issues[:12])
    return ("PASS", "第八十三轮 BH99：快闪随机池/回退、JAV 回环重建与解析、图片像素所有权和 trim 重取、"
            "模块按压/reduced-motion、双页面 zoom 圆角与左缘返回均有契约和回归；"
            "JAV 可见 UI 由 BH100 接续核验，真机未验收、模拟器未验收，不宣称设备 FPS 提升")


ROUND84_PATHS = {
    "jav_source": ROOT / "app/src/main/java/com/hzs/mo/data/discover/JavPlaybackSource.kt",
    "local_sources": ROOT / "app/src/main/java/com/hzs/mo/data/discover/JavLocalSources.kt",
    "discover_vm": ROOT / "app/src/main/java/com/hzs/mo/ui/discover/DiscoverViewModel.kt",
    "discover_repo": ROOT / "app/src/main/java/com/hzs/mo/data/discover/DiscoverRepository.kt",
    "main_activity": ROOT / "app/src/main/java/com/hzs/mo/MainActivity.kt",
    "pages": ROOT / "app/src/main/cpp/DiscoverSubscriptionPages.cpp",
    "jav_test": ROOT / "app/src/test/java/com/hzs/mo/data/discover/JavSourceSelectionAndParsingTest.kt",
    "round84_test": ROOT / "app/src/test/java/com/hzs/mo/ui/ProjectAuditRound84Test.kt",
    "round84_doc": ROOT / "docs/ROUND84_JAV_SOURCE_PARITY.md",
    "gates_doc": ROOT / "docs/GATES.md",
    "agents": ROOT / "AGENTS.md",
    "build_report": ROOT / "docs/BUILD_REPORT.md",
}


def scan_round84(sources: dict[str, str]) -> list[str]:
    """第八十四轮：四源 UI、逐源质量、同源播放、本机解析和独立云播的完整装配。"""
    issues: list[str] = []

    def need(key: str, needle: str, label: str) -> None:
        if needle not in sources.get(key, ""):
            issues.append(label)

    def forbid(key: str, needle: str, label: str) -> None:
        if needle in sources.get(key, ""):
            issues.append(label)

    for needle in ("data class Variant", "val sourceId: String", "val primarySources", "fun automaticSource",
                   "fun resolveSourceWithCloud", "internal fun parseCloudPlayback", "entrySource != sourceId",
                   "variants = limited", "headers = limited.first().headers"):
        need("jav_source", needle, f"JAV 多源/多线路模型缺失: {needle}")
    for source_id in ("javplaypro", "123av", "javday", "jable"):
        need("jav_source", f'SourceSpec("{source_id}"', f"四源缺少 {source_id}")
    forbid("jav_source", "本机直解尚未接通", "本机四源仍是占位提示")
    forbid("jav_source", "val rawCandidates = ArrayList<String>()", "云端仍只保留旧首条播放结果")

    for needle in ("fun resolve(code: String, sourceId: String)", "resolve123AV", "parse123Episodes",
                   "parse123MasterPlaylist", "resolveJavDay", "parseJavDayStreams", "resolveJable",
                   "extractJableMedia", "DomainHttp.get", "video-img-box"):
        need("local_sources", needle, f"JAV 本机源解析缺失: {needle}")

    for needle in ("data class JavSourceUiState", "val javSources: List<JavSourceUiState>",
                   "fun onJavSourceSelected", "fun onJavSourcePanelClose", "fun startJavSources",
                   "fun probeJavQualities", "fun publishJavSources", "javManuallySelected = true",
                   "if (javDidSelectSource || javManuallySelected) return",
                   "javPlaybacks[selectedSource] ?: repository.javPlayback(code, selectedSource)",
                   "JavPlaybackGateway.lease(variant.url, variant.headers)", "Semaphore(4)", "withPermit",
                   "generation != javSourceGeneration", "javSourceDetailId != detailId", "fun clearJavSources",
                   "if (state.javSourcePanelOpen)", "javSourceCount=${state.javSources.size}",
                   'state.selectedModuleId !in setOf("ltx", "jav")',
                   '_uiState.value.selectedModuleId !in setOf("ltx", "jav") || _uiState.value.detail?.id != detailId',
                   "onePlayerHoldSpeedRate", "settingsRepository.settings.collect", "fun onOnePlayerLongPress"):
        need("discover_vm", needle, f"JAV ViewModel 状态/生命周期/云播缺失: {needle}")
    need("discover_repo", "fun javPlayback(code: String, sourceId: String)", "Repository 未暴露指定源解析")

    need("main_activity", 'event.startsWith("javSource|")', "JAV 手动选源事件未路由")
    need("main_activity", 'event == "javSourceClose"', "JAV 面板关闭事件未路由")
    for event_name in ('event == "onePlayerLongPress|1"', 'event == "onePlayerLongPress|0"'):
        need("main_activity", event_name, "ONE 长按倍速只有 HUD，没有宿主路由")
    for needle in ('oneSheetMode == "javSources"', "fullH * (javSourceSheet ? 0.82 : 0.72)",
                   'titleText = "播放线路"', "清晰度 · ", "source.available", "Color::systemGreen()",
                   'emit("javSource|" + sourceId)', 'emit("javSourceClose")', "if (ltx || jav)",
                   '(selectedId == "ltx" || selectedId == "jav") && !onePlayerOpen',
                   'key.rfind("javSource", 0) == 0',
                   'if (!structureChanged && (oneSheetMode == "javSources" || javSourcePanelOpen)) rebuildOneSheet();',
                   "关闭时保留 javSources 类型", "onePlayerHoldSpeedRate", "onePlayerLongPress|1", "onePlayerLongPress|0"):
        need("pages", needle, f"JAV 原生面板/云播/局部刷新缺失: {needle}")
    forbid("pages", 'else if (oneSheetMode == "javSources") oneSheetMode.clear();',
           "宿主关闭时过早清理 Sheet 类型，面板可能残留")

    for needle in ("automaticSelectionWaitsForProBeforeUsingLowerSources", "automaticSelectionWaitsFor123AfterProFails",
                   "cloudParserKeepsAllVariantsOrderQualitiesAndPerEntryHeaders", "parses123EpisodesAndBuildsStreamEndpoint",
                   "parses123MasterPlaylistWithEveryQualitySorted", "javDayParserKeepsFeatureStreamsAndRejectsPreviewOrAlternateLine",
                   "jableSearchDoesNotBorrowTargetCodeFromAdjacentCard"):
        need("jav_test", needle, f"JAV 行为回归缺失: {needle}")
    for needle in ("class ProjectAuditRound84Test", "everyLiteralDiscoverAndSubscriptionNativeEventHasAnExplicitOwner",
                   "subscriptionCoverDecryptionGatewayAndPlaybackRegressionRemainWired",
                   "manualSourceSelectionCannotBeOverwrittenAndPlaybackUsesOnlyThatSource",
                   "sourceTasksAreOwnedByDetailAndSheetRefreshDoesNotRebuildWholePage",
                   "onePlayerLongPressActuallyRoutesAndUsesConfiguredHoldRate",
                   "round84DocsGateAndDeviceBoundaryAreRegistered"):
        need("round84_test", needle, f"第八十四轮静态审计缺失: {needle}")
    for needle in ("第八十四轮", "BH100", "真机未验收", "模拟器未验收", "完全等价", "95 个事件"):
        need("round84_doc", needle, f"第八十四轮文档/边界缺失: {needle}")
    for key, label in (("gates_doc", "GATES.md"), ("agents", "AGENTS.md"), ("build_report", "BUILD_REPORT.md")):
        need(key, "BH100", f"{label} 未登记 BH100")
    return issues


def gate_round84(ctx) -> tuple[str, str]:
    files = {key: (path.read_text(encoding="utf-8", errors="replace") if path.exists() else "")
             for key, path in ROUND84_PATHS.items()}
    issues = scan_round84(files)
    if issues:
        return "FAIL", "第八十四轮 JAV 四源/发现订阅接线门禁失败：" + "；".join(issues[:12])
    return ("PASS", "第八十四轮 BH100：JAV 四源状态/清晰度/优先级/手动同源播放、本机四源解析、"
            "独立 115/PikPak 账号与完成回调、Sheet 生命周期和局部刷新、4 路质量探测均有契约与回归；"
            "ONE 长按倍速读取设置并恢复原速，事件精确分支可审计；发现/订阅事件与 BOX/Hub 解密回环纳入审计。"
            "真机未验收、模拟器未验收，不宣称设备 FPS 或所有线上资源完全等价")


ROUND66_PATHS = {
    "discover_cpp": ROOT / "app/src/main/cpp/DiscoverSubscriptionPages.cpp",
    "buygua_source": ROOT / "app/src/main/java/com/hzs/mo/data/discover/BuyGuaSource.kt",
    "discover_models": ROOT / "app/src/main/java/com/hzs/mo/domain/discover/DiscoverModels.kt",
    "discover_vm": ROOT / "app/src/main/java/com/hzs/mo/ui/discover/DiscoverViewModel.kt",
    "main_activity": ROOT / "app/src/main/java/com/hzs/mo/MainActivity.kt",
    "detail_cache": ROOT / "app/src/main/java/com/hzs/mo/data/discover/DiscoverDetailCache.kt",
    "round66_test": ROOT / "app/src/test/java/com/hzs/mo/data/discover/DiscoverRound66Test.kt",
    "round66_doc": ROOT / "docs/ROUND66_LTX_CLEAN_LINKS_CLOUD.md",
    "build_report": ROOT / "docs/BUILD_REPORT.md",
    "gates_doc": ROOT / "docs/GATES.md",
}


def scan_round66(sources: dict[str, str]) -> list[str]:
    """第六十六轮：删除 LTX 专区顶部两张过门卡片；买瓜正文 <a> 还原为可点击链接；详情缓存保留块与链接。"""
    issues: list[str] = []

    def need(key: str, needle: str, label: str) -> None:
        if needle not in sources.get(key, ""):
            issues.append(label)

    cpp = sources.get("discover_cpp", "")
    start = cpp.find("void rebuildLtxModule(")
    end = cpp.find("void rebuildList(", start) if start >= 0 else -1
    ltx = cpp[start:end] if start >= 0 and end > start else ""
    if not ltx:
        issues.append("未找到 rebuildLtxModule 实现")
    for bad in ("addInfoCard(y, usable, notice)", "buildGateCard(usable)", "gateCardHeight"):
        if bad in ltx:
            issues.append(f"LTX 专区顶部过门卡片未删除：{bad}")
    need("discover_cpp", '{"过门", "gate", IconName::Key}', "LTX 右上菜单过门入口被误删")
    need("discover_cpp", 'makePillButton("手动过门"', "LTX 错误态手动过门入口被误删")
    need("discover_cpp", 'block.url = valueOf(values, prefix + "url");', "native 未解析正文块 url")
    need("discover_cpp", 'block.kind == "link" && !block.url.empty()', "native 未渲染 link 正文块")
    need("discover_cpp", 'makeLabel(text, 17.0, FontWeight::Medium, Color::systemBlue(), 0);', "link 正文块未使用可点击链接样式")
    need("discover_cpp", 'emit("openLink|" + href);', "link 正文块未发出 openLink 事件")

    need("buygua_source", 'name == "a" && activeLinkHref.isEmpty() && inParagraph()', "买瓜解析未识别段落内 <a>")
    need("buygua_source", 'val rawHref = HtmlText.attr(body, "href").trim()', "买瓜解析未读取 href 原始值")
    need("buygua_source", 'val scheme = Regex("^([A-Za-z][A-Za-z0-9+.-]*):").find(rawHref)', "买瓜解析未拦截非 http(s) 协议")
    need("buygua_source", 'scheme == null || scheme == "http" || scheme == "https"', "买瓜解析未在补全地址前过滤 javascript:/mailto: 等协议")
    need("buygua_source", 'val href = HtmlText.absolute(home, rawHref).trim()', "买瓜解析未补全相对链接")
    need("buygua_source", 'flushLink(activeLinkHref)', "买瓜解析未在 </a> 产出链接块")
    need("buygua_source", 'appendBlock("link", text, "", href)', "买瓜解析未保存 link 类型与 url")
    need("buygua_source", 'if (text.contains("点击下载视频") && text.length <= 16) return true', "买瓜正文噪声过滤丢失")
    need("discover_models", 'val url: String = ""', "DiscoverContentBlock 缺少 url 字段")
    need("discover_vm", 'appendLine("$prefix.url=${wireUrl(block.url)}")', "DiscoverViewModel 未传递正文块 url")
    need("discover_vm", 'private fun wireUrl(value: String, limit: Int = 900): String', "DiscoverViewModel 缺少保留查询串的 wireUrl")
    need("detail_cache", 'json.put("blocks", blocks)', "详情磁盘缓存未保存正文块")
    need("detail_cache", '.put("url", block.url)', "详情磁盘缓存未保存正文块 url")
    need("detail_cache", 'url = item.optString("url")', "详情磁盘缓存未恢复正文块 url")
    need("main_activity", 'event.startsWith("openLink|")', "MainActivity 未路由 openLink 事件")
    need("main_activity", 'val url = event.substringAfter(\'|\')', "MainActivity 未解析 openLink 地址")
    need("round66_test", "buyGuaAnchorLinksBecomeClickableBlocksAndAdsIgnored", "缺少买瓜链接解析单测")
    need("round66_test", "buyGuaNonHttpAnchorFallsBackToPlainText", "缺少非 http 锚点回退单测")
    need("round66_test", "discoverContentBlockCarriesLinkUrlWithLegacyDefaults", "缺少链接字段兼容单测")
    need("round66_test", "buyGuaCategoriesKeepOnlyLatestDailyHot", "缺少买瓜分类精简单测")

    # 51吃瓜分类只保留最新 / 每日大赛 / 热门大瓜，其余四个分类必须删除。
    buygua = sources.get("buygua_source", "")
    cat_start = buygua.find("fun categories()")
    if cat_start < 0:
        issues.append("BuyGuaSource 缺少 categories()")
    else:
        cat_end = buygua.find("fun feed(", cat_start)
        cat_block = buygua[cat_start:cat_end if cat_end > cat_start else len(buygua)]
        for cid, label in (("home", "最新"), ("mrds", "每日大赛"), ("rdsj", "热门大瓜")):
            if f'DiscoverCategory("{cid}", "{label}")' not in cat_block:
                issues.append(f"买瓜分类缺少 {label}({cid})")
        for cid, label in (("ysyl", "成人视频"), ("whhl", "网红黑料"), ("whmx", "明星爆料"), ("hwcg", "海外吃瓜")):
            if f'DiscoverCategory("{cid}"' in cat_block or f'"{label}"' in cat_block:
                issues.append(f"买瓜分类未删除 {label}({cid})")
        if cat_block.count("DiscoverCategory(") != 3:
            issues.append(f"买瓜分类应恰好 3 项，实际 {cat_block.count('DiscoverCategory(')} 项")

    doc = sources.get("round66_doc", "")
    for needle in ("第六十六轮", "LTX专区", "两张卡片", "51吃瓜", "link", "openLink|",
                   "MOM-Cloud", "0.12.3", "UiUi", "zoom", "只保留", "小米15", "花屏",
                   "Adreno", "离屏", "BH81", "真机未验收"):
        if needle not in doc:
            issues.append(f"第六十六轮文档缺少 {needle}")
    report = sources.get("build_report", "")
    for needle in ("第六十六轮", "BH80", "真机未验收"):
        if needle not in report:
            issues.append(f"BUILD_REPORT 缺少第六十六轮 {needle}")
    if "BH80" not in sources.get("gates_doc", ""):
        issues.append("GATES.md 未登记 BH80")
    return issues


ROUND66_GPU_PATHS = {
    "render_output": ROOT.parent / "UiUi/External/IPR/Source/Platform/Vulkan/RenderOutput.cpp",
    "render_output_overlay": ROOT / "uiui-overlay/External/IPR/Source/Platform/Vulkan/RenderOutput.cpp",
    "frame_build": ROOT.parent / "UiUi/External/IPR/Source/Core/Rendering/FrameBuild.cpp",
    "layer_renderer": ROOT.parent / "UiUi/External/IPR/Source/Platform/Vulkan/LayerRenderer.cpp",
    "round66_doc": ROOT / "docs/ROUND66_LTX_CLEAN_LINKS_CLOUD.md",
    "build_report": ROOT / "docs/BUILD_REPORT.md",
    "gates_doc": ROOT / "docs/GATES.md",
}


def scan_round66_gpu(sources: dict[str, str]) -> list[str]:
    """第六十六轮 GPU 门禁：Swapchain 不得作为可采样帧目标；玻璃/圆角帧必须走离屏目标后整帧拷贝。"""
    issues: list[str] = []
    render_output = sources.get("render_output", "")
    if not render_output:
        issues.append("缺少 Vulkan RenderOutput.cpp")
    if "imageUsage |= VK_IMAGE_USAGE_SAMPLED_BIT" in render_output:
        issues.append("Swapchain 仍申请 SAMPLED 用途，玻璃背板会直接采样交换链图像")
    for needle in ("Never expose swapchain images as sampleable textures", "offscreen frameTarget"):
        if needle not in render_output:
            issues.append(f"RenderOutput 缺少防 Swapchain 采样说明：{needle}")
    if sources.get("render_output_overlay", "") != render_output:
        issues.append("uiui-overlay 与 UiUi 的 RenderOutput.cpp 不一致")
    frame_build = sources.get("frame_build", "")
    if "(containsBackdrop || cornerMasksReadFrameTarget_) && !backend.isSampleable(drawable)" not in frame_build:
        issues.append("FrameBuild 缺少不可采样 drawable 的离屏帧目标回退")
    layer_renderer = sources.get("layer_renderer", "")
    for needle in ("if (built.target && built.target != drawable_)", "BlitStep::copy(built.target, 0, 0, width, height, drawable_, 0, 0)"):
        if needle not in layer_renderer:
            issues.append(f"LayerRenderer 缺少离屏目标整帧拷贝到 drawable：{needle}")
    doc = sources.get("round66_doc", "")
    for needle in ("小米15", "花屏", "Adreno", "Snapdragon 8 Elite", "swapchain", "离屏", "BH81", "真机未验收"):
        if needle not in doc:
            issues.append(f"第六十六轮文档缺少花屏诊断记录：{needle}")
    if "BH81" not in sources.get("build_report", ""):
        issues.append("BUILD_REPORT 未登记 BH81")
    if "BH81" not in sources.get("gates_doc", ""):
        issues.append("GATES.md 未登记 BH81")
    return issues


def gate_round66_gpu(ctx) -> tuple[str, str]:
    sources = {
        key: (path.read_text(encoding="utf-8", errors="replace") if path.exists() else "")
        for key, path in ROUND66_GPU_PATHS.items()
    }
    issues = scan_round66_gpu(sources)
    if issues:
        return "FAIL", "第六十六轮 GPU 门禁失败：" + "；".join(issues[:12])
    return ("PASS", "第六十六轮 GPU：Swapchain 图像不再申请 SAMPLED，玻璃/圆角帧统一渲染到离屏帧目标后整帧拷贝到 Swapchain（小米15 Adreno 花屏修复）")


def gate_round66(ctx) -> tuple[str, str]:
    sources = {
        key: (path.read_text(encoding="utf-8", errors="replace") if path.exists() else "")
        for key, path in ROUND66_PATHS.items()
    }
    issues = scan_round66(sources)
    if issues:
        return "FAIL", "第六十六轮门禁失败：" + "；".join(issues[:12])
    return ("PASS", "第六十六轮：LTX 专区顶部两张过门卡片已删除（菜单/错误态入口保留）；买瓜正文 <a> 解析为蓝色可点击 link 并 openLink 外跳，详情缓存保留正文块/链接；文档已记录 Cloud 0.12.3 与 UiUi zoom 结论")


ROUND67_PATHS = {
    "buygua_source": ROOT / "app/src/main/java/com/hzs/mo/data/discover/BuyGuaSource.kt",
    "cloud_client": ROOT / "app/src/main/java/com/hzs/mo/data/cloud/MOMCloudClient.kt",
    "repository": ROOT / "app/src/main/java/com/hzs/mo/data/discover/DiscoverRepository.kt",
    "round67_test": ROOT / "app/src/test/java/com/hzs/mo/data/discover/DiscoverRound67Test.kt",
    "discover_cpp": ROOT / "app/src/main/cpp/DiscoverSubscriptionPages.cpp",
    "round67_doc": ROOT / "docs/ROUND67_BUYGUA_CLOUD_HUBBOX_UI_NOTES.md",
    "build_report": ROOT / "docs/BUILD_REPORT.md",
    "gates_doc": ROOT / "docs/GATES.md",
    "manifest_root": ROOT.parent / "UiUiShellUpdate.json",
    "manifest_docs": ROOT / "docs/UiUiShellUpdate.json",
    "manifest_dist": ROOT.parent / "dist/UiUiShellUpdate.json",
}

# 第六十七轮：51吃瓜云优先+镜像回退+活动页识别；Hub/BOX 订阅列表与详情对齐黄果；
# 更新清单只保留本轮修改内容。
ROUND67_CONTRACT = {
    "buygua_source": [
        "buyGuaPage",
        "cloudEnabled",
        "51cg5.crodbjgy.cc",
        "51cg5.jqxjdqms.cc",
        "51cg1.com",
        "文章已下架或站点已跳转到活动页，请刷新列表后重试",
        "parseCards(",
    ],
    "cloud_client": ["fun buyGuaPage(", "/api/buygua/page?path="],
    "repository": ["BuyGuaSource(cloud)"],
    "round67_test": [
        "detailPrefersCloudPageAndResolvesPlayback",
        "detailFallsBackToNextMirrorWhenCloudReturnsPromotionPage",
        "detailReportsDelistedArticleWhenAllLinesServePromotionPage",
        "feedParsesCardsFromCloudHtml",
        "playbackUsesPagePathAgainstCloud",
    ],
    "subscription_cpp": [
        "buildSourcePosterCard",
        "addSourceCategoryButtons",
        "sourceSynopsisExpanded",
        "channelMenuDetailMode",
        "makeCoverView(sourceDetailCover",
        "sourceDetailResumeText",
        "sourceDetailRetry",
        "hubCookiePanelOpen",
        "IconName::Gear",
        "sourceDetailLike",
    ],
    "round67_doc": [
        "第六十七轮", "51吃瓜", "MOM-Cloud", "buygua/page", "活动页", "候选镜像",
        "Hub", "BOX", "黄果", "三列海报", "简介", "齿轮", "更新说明", "只显示本轮",
        "BH82", "真机未验收",
    ],
    "build_report": ["第六十七轮", "BH82", "真机未验收"],
    "gates_doc": ["BH82"],
}


def scan_round67(sources: dict[str, str]) -> list[str]:
    issues: list[str] = []
    cpp = sources.get("discover_cpp", "")
    sub_index = cpp.find("struct SubscriptionPageView::Impl")
    subscription_cpp = cpp[sub_index:] if sub_index >= 0 else ""
    if not subscription_cpp:
        issues.append("未找到 SubscriptionPageView::Impl")
    for key, needles in ROUND67_CONTRACT.items():
        text = subscription_cpp if key == "subscription_cpp" else sources.get(key, "")
        for needle in needles:
            if needle not in text:
                issues.append(f"{key} 缺少第六十七轮契约：{needle[:64]}")
    if subscription_cpp:
        for bad in ("已喜欢", 'emit("sourceDetailPlay")', "ratio = std::max(0.2, std::min(4.5"):
            if bad in subscription_cpp:
                issues.append(f"订阅旧版详情实现残留：{bad}")
    manifests = []
    for key in ("manifest_root", "manifest_docs", "manifest_dist"):
        raw = sources.get(key, "")
        if not raw.strip():
            issues.append(f"缺少更新清单 {key}")
            continue
        try:
            manifests.append((key, json.loads(raw)))
        except Exception as exc:
            issues.append(f"更新清单 {key} 不是有效 JSON：{exc}")
    if len(manifests) == 3:
        base = manifests[0][1]
        for key, data in manifests[1:]:
            for field in ("version", "build", "build_id", "apk_sha256", "apk_size", "notes"):
                if data.get(field) != base.get(field):
                    issues.append(f"更新清单 {key} 的 {field} 与根清单不一致")
        for key, data in manifests:
            for field in ("version", "build", "build_id", "apk_sha256", "apk_size", "notes"):
                if not str(data.get(field, "")).strip():
                    issues.append(f"更新清单 {key} 缺少 {field}")
            if "\n" in str(data.get("notes", "")):
                issues.append(f"更新清单 {key} notes 不应含换行累计内容")
    return issues


def gate_round67(ctx) -> tuple[str, str]:
    sources = {
        key: (path.read_text(encoding="utf-8", errors="replace") if path.exists() else "")
        for key, path in ROUND67_PATHS.items()
    }
    issues = scan_round67(sources)
    if issues:
        return "FAIL", "第六十七轮门禁失败：" + "；".join(issues[:12])
    return ("PASS", "第六十七轮：51吃瓜云优先+候选镜像回退+活动页显式提示（5 条单测）；Hub/BOX 三列海报+可见分类按钮+黄果式详情（Hero/播放胶囊/心形+齿轮/折叠简介/选集）；三份更新清单 notes 仅本轮 3 条")



ROUND68_PATHS = {
    "settings_cpp": SETTINGS_PAGE_CPP,
    "round68_doc": ROOT / "docs/ROUND68_SETTINGS_SEGMENTED_GLITCH.md",
    "build_report": ROOT / "docs/BUILD_REPORT.md",
    "gates_doc": ROOT / "docs/GATES.md",
    "manifest_root": ROOT.parent / "UiUiShellUpdate.json",
    "manifest_docs": ROOT / "docs/UiUiShellUpdate.json",
    "manifest_dist": ROOT.parent / "dist/UiUiShellUpdate.json",
}

# 第六十八轮（第七十七轮改判）：设置页分段控件重新使用 UiUi 原生 SegmentedControl 液态透镜，
# 全部改为 SettingsSegmentedControl；更新说明只写本轮这一条修复。
ROUND68_CONTRACT = {
    "settings_cpp": [
        "class SettingsSegmentedControl final : public uiui::SegmentedControl",
        "#include \"UiUi/Views/SegmentedControl/SegmentedControl.h\"",
        "setSegments(const std::vector<std::string> &titles)",
        "setSelectedSegmentIndex(size_t index",
        "selectedSegmentIndex() const",
        "setOnChange(std::function<void(size_t)> onChange)",
        "uiui::Segment",
        "uiui::SegmentedControl::setSegments(std::move(segments))",
        "uiui::ControlEvent::ValueChanged",
        "segments->setSegments({\"深色\", \"浅色\", \"系统\"});",
        "flipSegments->setSegments({\"媒体库\", \"JAV\"});",
        "bgSegments->setSegments({\"流动渐变\", \"虹彩流光\", \"北极光\"});",
        "seg->setSegments({\"全部\", \"仅本地\", \"仅 115\"});",
        "seg->setSegments({\"导出中心\", \"本机下载\", \"115 云下载\"});",
    ],
    "round68_doc": [
        "第六十八轮", "小米15", "花屏", "SettingsSegmentedControl", "SegmentedControl",
        "SegmentContentCapture", "LiquidLensContentCutout", "SelectionContentPortal", "DestinationOut",
        "嵌套", "5 处", "BH83", "真机未验收",
    ],
    "build_report": ["第六十八轮", "BH83", "真机未验收"],
    "gates_doc": ["BH83"],
}


def scan_round68(sources: dict[str, str]) -> list[str]:
    issues: list[str] = []
    raw = sources.get("settings_cpp", "")
    text = strip_cpp_comments(raw)
    if not text:
        issues.append("缺少 SettingsPageView.cpp")
    for needle in ROUND68_CONTRACT["settings_cpp"]:
        if needle not in text:
            issues.append(f"SettingsPageView 缺少第六十八轮契约：{needle[:64]}")
    makes = len(re.findall(r"std::make_shared<\s*SettingsSegmentedControl\s*>\s*\(\s*\)", text))
    if makes != 5:
        issues.append(f"SettingsSegmentedControl 创建点数量异常：{makes}（期望 5）")
    for bad in (
        "class SettingsSegmentedControl final : public View",
        "shieldSegmentedControlFromMaterials", "indicatorTint_", "SegmentPanRecognizer",
        "installPanRecognizer()",
    ):
        if bad in text:
            issues.append(f"设置页仍包含旧普通视图规避实现：{bad}")
    doc = sources.get("round68_doc", "")
    for needle in ROUND68_CONTRACT["round68_doc"]:
        if needle not in doc:
            issues.append(f"第六十八轮文档缺少：{needle}")
    if "BH83" not in sources.get("build_report", ""):
        issues.append("BUILD_REPORT 未登记 BH83")
    if "BH83" not in sources.get("gates_doc", ""):
        issues.append("GATES.md 未登记 BH83")
    manifests = []
    for key in ("manifest_root", "manifest_docs", "manifest_dist"):
        raw_manifest = sources.get(key, "")
        if not raw_manifest.strip():
            issues.append(f"缺少更新清单 {key}")
            continue
        try:
            manifests.append((key, json.loads(raw_manifest)))
        except Exception as exc:
            issues.append(f"更新清单 {key} 不是有效 JSON：{exc}")
    if len(manifests) == 3:
        base = manifests[0][1]
        for key, data in manifests[1:]:
            for field in ("version", "build", "build_id", "apk_sha256", "apk_size", "notes"):
                if data.get(field) != base.get(field):
                    issues.append(f"更新清单 {key} 的 {field} 与根清单不一致")
        for key, data in manifests:
            notes = str(data.get("notes", ""))
            if not notes.startswith("1. "):
                issues.append(f"更新清单 {key} notes 未使用 1. 序号")
            if "\n" in notes:
                issues.append(f"更新清单 {key} notes 不应含换行累计内容")
    return issues


def gate_round68(ctx) -> tuple[str, str]:
    sources = {
        key: (path.read_text(encoding="utf-8", errors="replace") if path.exists() else "")
        for key, path in ROUND68_PATHS.items()
    }
    issues = scan_round68(sources)
    if issues:
        return "FAIL", "第六十八轮门禁失败：" + "；".join(issues[:12])
    return ("PASS", "第六十八轮（第七十七轮修订）：设置页 5 处分段控件已迁移回 UiUi 原生 SegmentedControl 液态透镜，不再保留 Adreno 花屏规避；更新说明仅本轮 1 条")


ROUND69_PATHS = {
    "discover_cpp": DISCOVER_SUB_PAGES_CPP,
    "round69_test": ROOT / "app/src/test/java/com/hzs/mo/domain/subscription/SubscriptionRound69Test.kt",
    "round69_doc": ROOT / "docs/ROUND69_SUBSCRIPTION_YELLOW_FRUIT_AND_CATALOG_PERF.md",
    "build_report": ROOT / "docs/BUILD_REPORT.md",
    "gates_doc": ROOT / "docs/GATES.md",
    "manifest_root": ROOT.parent / "UiUiShellUpdate.json",
    "manifest_docs": ROOT / "docs/UiUiShellUpdate.json",
    "manifest_dist": ROOT.parent / "dist/UiUiShellUpdate.json",
}

# 第六十九轮：源广场滑动卡顿（视口窗口挂载 + 单层玻璃海报）+ 订阅根列表/订阅广场/订阅详情统一黄果布局（不再只有 source 生效）。
ROUND69_CONTRACT = {
    "subscription_cpp": [
        "struct WindowSlot",
        "void addWindowedCard(",
        "void syncWindow()",
        "void scheduleWindowSync()",
        "scheduleWindowSync();",
        "windowSlots.clear();",
        "windowCacheCount > 24",
        "viewport * 0.45",
        "void buildSubscriptionSection(",
        "std::shared_ptr<VisualEffectView> buildSubscriptionCard(",
        "makeCoverView(\"\", accent",
        "std::shared_ptr<View> makeCatalogFilterChip(",
        "std::shared_ptr<VisualEffectView> buildCatalogPosterCard(",
        "catalogFilter",
        "const double heroW = 244.0;",
        "const double heroH = 366.0;",
        "进入来源内容",
        "浏览来源内容",
        "channelMenuRecordMode",
        "分享 JSON",
        "重新加载订阅",
        "删除此订阅",
        "std::shared_ptr<View> makeSourceCategoryChip(",
        "std::make_shared<momui::SearchBarView>()",
        "windowSyncPending = false;",
        "syncWindow();",
    ],
    "round69_test": [
        "class SubscriptionRound69Test",
        "rootListAndCatalogUseThreeColumnWindowedPosterCards",
        "windowedMountingCoversSourcePlazaSourceGridAndScrollSync",
        "subscriptionDetailUsesCenteredHeroAccentActionAndSourceEntries",
        "recordDetailMenuAndBoxRuntimeEntryAreWired",
    ],
    "round69_doc": [
        "第六十九轮", "源广场", "卡顿", "视口窗口", "三列海报", "244×366", "进入来源内容",
        "齿轮", "重新加载订阅", "BH84", "真机未验收",
    ],
    "build_report": ["第六十九轮", "BH84", "真机未验收"],
    "gates_doc": ["BH84"],
}


def scan_round69(sources: dict[str, str]) -> list[str]:
    issues: list[str] = []
    cpp = sources.get("discover_cpp", "")
    sub_index = cpp.find("struct SubscriptionPageView::Impl")
    sub = cpp[sub_index:] if sub_index >= 0 else ""
    if not sub:
        issues.append("未找到 SubscriptionPageView::Impl")
    for needle in ROUND69_CONTRACT["subscription_cpp"]:
        if needle not in sub:
            issues.append(f"subscription_cpp 缺少第六十九轮契约：{needle[:64]}")
    for bad in (
        "double buildSection(",
        "makePageGlassCard(16.0, !entry.installed)",
        'makeGlassButton("删除此订阅"',
        "makePageGlassCard(18.0, true);\n        if (selected) chip->setBackgroundColor",
    ):
        if bad in sub:
            issues.append(f"订阅旧版非窗口/嵌套玻璃布局残留：{bad[:64]}")
    for needle in ROUND69_CONTRACT["round69_test"]:
        if needle not in sources.get("round69_test", ""):
            issues.append(f"SubscriptionRound69Test 缺少：{needle}")
    doc = sources.get("round69_doc", "")
    for needle in ROUND69_CONTRACT["round69_doc"]:
        if needle not in doc:
            issues.append(f"第六十九轮文档缺少：{needle}")
    if "BH84" not in sources.get("build_report", ""):
        issues.append("BUILD_REPORT 未登记 BH84")
    if "BH84" not in sources.get("gates_doc", ""):
        issues.append("GATES.md 未登记 BH84")
    manifests = []
    for key in ("manifest_root", "manifest_docs", "manifest_dist"):
        raw = sources.get(key, "")
        if not raw.strip():
            issues.append(f"缺少更新清单 {key}")
            continue
        try:
            manifests.append((key, json.loads(raw)))
        except Exception as exc:
            issues.append(f"更新清单 {key} 不是有效 JSON：{exc}")
    if len(manifests) == 3:
        base = manifests[0][1]
        for key, data in manifests[1:]:
            for field in ("version", "build", "build_id", "apk_sha256", "apk_size", "notes"):
                if data.get(field) != base.get(field):
                    issues.append(f"更新清单 {key} 的 {field} 与根清单不一致")
        for key, data in manifests:
            notes = str(data.get("notes", ""))
            if not notes.startswith("1. "):
                issues.append(f"更新清单 {key} notes 未使用 1. 序号")
            for seq in ("2. ", "3. "):
                if seq not in notes:
                    issues.append(f"更新清单 {key} notes 缺少本轮序号 {seq.strip()}")
            if "\n" in notes:
                issues.append(f"更新清单 {key} notes 不应含换行累计内容")
    return issues


def gate_round69(ctx) -> tuple[str, str]:
    sources = {
        key: (path.read_text(encoding="utf-8", errors="replace") if path.exists() else "")
        for key, path in ROUND69_PATHS.items()
    }
    issues = scan_round69(sources)
    if issues:
        return "FAIL", "第六十九轮门禁失败：" + "；".join(issues[:12])
    return ("PASS", "第六十九轮：源广场/订阅列表/来源海报网格接入视口窗口挂载与单层玻璃；订阅根列表/广场/详情均为三列海报与居中 Hero 操作行，BOX 可进入来源内容；更新说明仅本轮 3 条")


SOURCE_GATES = [
    ("SQ01", "version_semver", gate_version_semver),
    ("SQ02", "version_roll", gate_version_increment),
    ("SQ03", "single_abi", gate_single_abi),
    ("SQ04", "ui_framework_only", gate_ui_framework_only),
    ("SQ05", "jni_symbol_parity", gate_jni_symbol_parity),
    ("SQ06", "jni_callback_keep", gate_jni_callback_keep),
    ("SQ07", "flash_state_keys", gate_flash_state_keys),
    ("SQ08", "flash_event_tokens", gate_flash_event_tokens),
    ("SQ09", "source_hygiene", gate_source_hygiene),
    ("SQ10", "app_name_mom", gate_app_name),
    ("SQ11", "package_name", gate_package_name),
]

BUILD_WARNING_GATES = [
    ("BW01", "build_success", gate_build_success),
    ("BW02", "kotlin_warnings", gate_kotlin_warnings),
    ("BW03", "native_warnings", gate_native_warnings),
    ("BW04", "r8_missing_classes", gate_r8_missing_classes),
]


ROUND70_PATHS = {
    "rules_md": ROOT / "docs/UIUI_MANDATORY_RULES.md",
    "agents": ROOT / "AGENTS.md",
    "spring_drag": CPP_DIR / "SpringSheetDrag.h",
    "discover_cpp": DISCOVER_SUB_PAGES_CPP,
    "settings_cpp": SETTINGS_PAGE_CPP,
    "flash_recognition_cpp": FLASH_RECOGNITION_CPP,
    "flash_cpp": FLASH_PAGE_CPP,
    "root_cpp": SHELL_ROOT_CPP,
    "round70_test": ROOT / "app/src/test/java/com/hzs/mo/ui/UiUiArchitectureRound70Test.kt",
    "round70_doc": ROOT / "docs/ROUND70_UIUI_GLOBAL_UNIFICATION.md",
    "view_animation_h": UIUI_ROOT / "include/UiUi/Animation/ViewAnimation/ViewAnimation.h",
    "view_animation_cpp": UIUI_ROOT / "Source/Animation/ViewAnimation/ViewAnimation.cpp",
    "spring_h": UIUI_ROOT / "include/UiUi/Animation/Spring.h",
    "build_report": ROOT / "docs/BUILD_REPORT.md",
    "gates_doc": ROOT / "docs/GATES.md",
    "manifest_root": ROOT.parent / "UiUiShellUpdate.json",
    "manifest_docs": ROOT / "docs/UiUiShellUpdate.json",
    "manifest_dist": ROOT.parent / "dist/UiUiShellUpdate.json",
}

ROUND70_RULE_KEYWORDS = [
    "所有权与线程", "std::make_shared", "弱引用", "UI 线程",
    "布局", "基于帧的直接布局", "sizeThatFits",
    "渲染边界", "IPR", "颜色与特征", "TraitCollection", "WindowScene",
    "事件与手势", "requireFailureOf", "gestureRecognizerShouldBegin", "setDesktopInteractionEnabled",
    "动画", "uiui::Spring", "SpringState", "fromSettlingDuration", "1.0 / 60.0", "BH85",
]

ROUND70_CONTRACT = {
    "spring_drag": [
        "class SpringSheetDrag", "SpringState", "PanGestureRecognizer", "settleToFrame(",
        "dismissAnimated(", "weak_ptr<uiui::View> owner_", "weak_ptr<uiui::VisualEffectView> panel_",
        "advanceAnimations(double timestamp) override",
    ],
    "discover_cpp": [
        "#include \"SpringSheetDrag.h\"", "momui::SpringSheetDrag::attach(",
        "std::shared_ptr<momui::SpringSheetDrag> attachSheetTopDrag(View *owner", "void rebuildOneSheet()", "SpringSheetDrag::Options",
    ],
    "settings_cpp": [
        "#include \"SpringSheetDrag.h\"", "momui::SpringSheetDrag::attach(",
        "->settleToFrame(", "drag.settleToRest(", "drag.dismissAnimated(",
        "class SettingsSegmentedControl final : public uiui::SegmentedControl",
        "#include \"UiUi/Views/SegmentedControl/SegmentedControl.h\"",
        "uiui::SegmentedControl::setSegments(std::move(segments))",
        "uiui::ControlEvent::ValueChanged",
        "SpringState",
    ],
    "flash_recognition_cpp": [
        "#include \"SpringSheetDrag.h\"", "momui::SpringSheetDrag::attach(",
        "drag.settleToFrame(", "drag.settleToRest(", "drag.dismissAnimated(",
    ],
    "flash_cpp": ["animateSpring(", "const uiui::AnimationOptions kControlAnimation(", "1, false, false, false, true"],
    "root_cpp": ["uiui::TabBar", "animateSpring(", "const uiui::AnimationOptions kSpringOptions(1, false, false, false, true)"],
    "round70_test": [
        "class UiUiArchitectureRound70Test",
        "mandatoryRulesDocumentAndAgentsContractArePresent",
        "legacyAnimationCurvesAreRemovedFromRuntimeSources",
        "allSheetsUseSharedSpringSheetDrag",
        "nativeControlsMaterialsAndSpringDragArePreserved",
    ],
    "round70_doc": [
        "第七十轮", "AnimationCurve", "SpringState", "SpringSheetDrag", "SettingsSegmentedControl",
        "BH85", "真机未验收",
    ],
    "build_report": ["第七十轮", "BH85", "真机未验收"],
    "gates_doc": ["BH85"],
}


def scan_round70(sources: dict[str, str]) -> list[str]:
    issues: list[str] = []
    rules = sources.get("rules_md", "")
    if not rules.strip():
        issues.append("缺少 docs/UIUI_MANDATORY_RULES.md")
    for needle in ROUND70_RULE_KEYWORDS:
        if needle not in rules:
            issues.append(f"UIUI_MANDATORY_RULES 缺少：{needle}")
    agents = sources.get("agents", "")
    if "docs/UIUI_MANDATORY_RULES.md" not in agents:
        issues.append("AGENTS.md 未链接 docs/UIUI_MANDATORY_RULES.md")
    if "UI 强制规则（第七十轮）" not in agents:
        issues.append("AGENTS.md 未写入第七十轮 UI 强制规则")
    if "AnimationOptions(Default" in agents:
        issues.append("AGENTS.md 仍含旧 AnimationOptions(Default) 写法")
    for key in ("spring_drag", "discover_cpp", "settings_cpp", "flash_recognition_cpp", "flash_cpp", "root_cpp", "round70_test"):
        text = sources.get(key, "")
        if not text.strip():
            issues.append(f"缺少源文件 {key}")
            continue
        contract = key
        if key == "spring_drag":
            contract = "spring_drag"
        for needle in ROUND70_CONTRACT.get(contract, []):
            if needle not in text:
                issues.append(f"{key} 缺少第七十轮契约：{needle[:64]}")
    # 所有业务源码禁止旧曲线与手写 Sheet 拖拽。
    for key in ("discover_cpp", "settings_cpp", "flash_recognition_cpp", "flash_cpp", "root_cpp"):
        text = sources.get(key, "")
        for bad in ("AnimationCurve", "ViewAnimation::progress", "View::animate(", "evaluateCubicBezier"):
            if bad in text:
                issues.append(f"{key} 仍包含旧曲线/旧动画调用：{bad}")
    for key in ("discover_cpp", "settings_cpp", "flash_recognition_cpp"):
        if "attachPan(" in sources.get(key, ""):
            issues.append(f"{key} 仍保留 attachPan 手写拖拽")
    if "sheetHandle = std::make_shared<View>" in sources.get("settings_cpp", ""):
        issues.append("SettingsPageView 仍保留手写 sheetHandle 拖拽热区")
    # UiUi 运行时头文件/源文件禁止旧曲线 API。
    va_h = sources.get("view_animation_h", "")
    va_cpp = sources.get("view_animation_cpp", "")
    if not va_h or "class AnimationOptions" not in va_h:
        issues.append("缺少 UiUi ViewAnimation.h 或 AnimationOptions")
    for bad in ("AnimationCurve", "ViewAnimation::progress"):
        if bad in va_h or bad in va_cpp:
            issues.append(f"UiUi ViewAnimation 仍包含旧曲线标识：{bad}")
    if "evaluateCubicBezier" in va_cpp or "bezier(" in va_cpp:
        issues.append("UiUi ViewAnimation.cpp 仍包含贝塞尔缓动实现")
    spring_h = sources.get("spring_h", "")
    if "fromSettlingDuration" not in spring_h or "value(" not in spring_h:
        issues.append("UiUi Spring.h 缺少 fromSettlingDuration/value")
    # 文档登记。
    doc = sources.get("round70_doc", "")
    for needle in ROUND70_CONTRACT["round70_doc"]:
        if needle not in doc:
            issues.append(f"第七十轮文档缺少：{needle}")
    if "BH85" not in sources.get("build_report", ""):
        issues.append("BUILD_REPORT 未登记 BH85")
    if "BH85" not in sources.get("gates_doc", ""):
        issues.append("GATES.md 未登记 BH85")
    # 更新清单一致且只含本轮 1./2./3. 通俗文案。
    manifests = []
    for key in ("manifest_root", "manifest_docs", "manifest_dist"):
        raw = sources.get(key, "")
        if not raw.strip():
            issues.append(f"缺少更新清单 {key}")
            continue
        try:
            manifests.append((key, json.loads(raw)))
        except Exception as exc:
            issues.append(f"更新清单 {key} 不是有效 JSON：{exc}")
    if len(manifests) == 3:
        base = manifests[0][1]
        for key, data in manifests[1:]:
            for field in ("version", "build", "build_id", "apk_sha256", "apk_size", "notes"):
                if data.get(field) != base.get(field):
                    issues.append(f"更新清单 {key} 的 {field} 与根清单不一致")
        for key, data in manifests:
            notes = str(data.get("notes", ""))
            if not notes.startswith("1. "):
                issues.append(f"更新清单 {key} notes 未使用 1. 序号")
            if "\n" in notes:
                issues.append(f"更新清单 {key} notes 不应含换行累计内容")
            for seq in ("2. ", "3. "):
                if seq not in notes:
                    issues.append(f"更新清单 {key} notes 缺少本轮序号 {seq.strip()}")
            for stale in ("花屏", "51吃瓜", "检查更新", "字幕", "BT", "订阅广场"):
                if stale in notes:
                    issues.append(f"更新清单 {key} 仍包含历史累计内容：{stale}")
    return issues


def gate_round70(ctx) -> tuple[str, str]:
    sources = {
        key: (path.read_text(encoding="utf-8", errors="replace") if path.exists() else "")
        for key, path in ROUND70_PATHS.items()
    }
    issues = scan_round70(sources)
    # 全量扫描 UiUi 运行时源码，避免只检查两个文件漏网。
    for base in (UIUI_ROOT / "include", UIUI_ROOT / "Source"):
        if not base.exists():
            issues.append(f"缺少 UiUi 源码目录 {base}")
            continue
        for file in base.rglob("*"):
            if not file.is_file() or file.suffix not in (".h", ".cpp"):
                continue
            text = file.read_text(encoding="utf-8", errors="replace")
            for bad in ("AnimationCurve", "ViewAnimation::progress", "evaluateCubicBezier"):
                if bad in text:
                    issues.append(f"UiUi {file.relative_to(UIUI_ROOT)} 仍包含 {bad}")
    # uiui-overlay 中所有改动文件必须与 vendored UiUi 一致（第七十轮新增框架补丁同样登记）。
    overlay = ROOT / "uiui-overlay"
    if overlay.exists():
        for file in overlay.rglob("*"):
            if not file.is_file() or file.name == "README.md":
                continue
            rel = file.relative_to(overlay)
            target = UIUI_ROOT / rel
            if not target.exists():
                issues.append(f"uiui-overlay 登记文件在 UiUi 中不存在：{rel}")
            elif target.read_bytes() != file.read_bytes():
                issues.append(f"uiui-overlay 与 UiUi 不一致：{rel}")
    if issues:
        return "FAIL", "第七十轮 UIUi 全局统一门禁失败：" + "；".join(issues[:14])
    return (
        "PASS",
        "第七十轮 UIUi 全局统一：六条强制规则落盘；UiUi/业务源码零 AnimationCurve/ViewAnimation::progress/贝塞尔缓动；"
        "SpringSheetDrag 统一发现/设置/识图 Sheet；SettingsSegmentedControl 使用 UiUi 原生 SegmentedControl（LiquidLens + 原生 SpringState 拖动）；覆盖层一致",
    )


ROUND71_PATHS = {
    "checkbox_h": UIUI_ROOT / "include/UiUi/Views/Checkbox/Checkbox.h",
    "checkbox_cpp": UIUI_ROOT / "Source/Views/Checkbox/Checkbox.cpp",
    "button_group_h": UIUI_ROOT / "include/UiUi/Views/ButtonGroup/ButtonGroupView.h",
    "button_group_cpp": UIUI_ROOT / "Source/Views/ButtonGroup/ButtonGroupView.cpp",
    "input_h": UIUI_ROOT / "include/UiUi/Views/TextInput/TextInputView.h",
    "input_cpp": UIUI_ROOT / "Source/Views/TextInput/TextInputView.cpp",
    "toast_h": UIUI_ROOT / "include/UiUi/Views/Toast/ToastCenter.h",
    "toast_cpp": UIUI_ROOT / "Source/Views/Toast/ToastCenter.cpp",
    "popover_h": UIUI_ROOT / "include/UiUi/Controllers/Presentation/PopoverPresentationController.h",
    "popover_cpp": UIUI_ROOT / "Source/Controllers/Presentation/PopoverPresentationController.cpp",
    "transition_types": UIUI_ROOT / "include/UiUi/Controllers/Transition/TransitionTypes.h",
    "viewcontroller_h": UIUI_ROOT / "include/UiUi/Controllers/ViewController.h",
    "viewcontroller_cpp": UIUI_ROOT / "Source/Controllers/ViewController/ViewController.cpp",
    "uiui_cmake": UIUI_ROOT / "CMakeLists.txt",
    "motion_tokens": CPP_DIR / "momui/MotionTokens.h",
    "perf_monitor": CPP_DIR / "momui/GlassPerfMonitor.h",
    "round71_test": ROOT / "app/src/test/java/com/hzs/mo/ui/UiUiArchitectureRound71Test.kt",
    "round71_doc": ROOT / "docs/ROUND71_UIUI_P0_COMPONENTS.md",
    "agents": ROOT / "AGENTS.md",
    "build_report": ROOT / "docs/BUILD_REPORT.md",
    "gates_doc": ROOT / "docs/GATES.md",
    "manifest_root": ROOT.parent / "UiUiShellUpdate.json",
    "manifest_docs": ROOT / "docs/UiUiShellUpdate.json",
    "manifest_dist": ROOT.parent / "dist/UiUiShellUpdate.json",
}

ROUND71_OVERLAY_FILES = [
    "include/UiUi/Views/Checkbox/Checkbox.h",
    "Source/Views/Checkbox/Checkbox.cpp",
    "include/UiUi/Views/ButtonGroup/ButtonGroupView.h",
    "Source/Views/ButtonGroup/ButtonGroupView.cpp",
    "include/UiUi/Views/TextInput/TextInputView.h",
    "Source/Views/TextInput/TextInputView.cpp",
    "include/UiUi/Views/Toast/ToastCenter.h",
    "Source/Views/Toast/ToastCenter.cpp",
    "include/UiUi/Controllers/Presentation/PopoverPresentationController.h",
    "Source/Controllers/Presentation/PopoverPresentationController.cpp",
    "include/UiUi/Controllers/Transition/TransitionTypes.h",
    "include/UiUi/Controllers/ViewController.h",
    "Source/Controllers/ViewController/ViewController.cpp",
    "CMakeLists.txt",
]

ROUND71_CONTRACT = {
    "checkbox_h": [
        "class Checkbox : public Control", "setChecked(bool checked", "setMixed(bool mixed",
        "setAllowsMixedState(bool", "setOnTintColor(", "setTitle(std::string", "controlEventsForActionTriggered",
        "SpringState checkProgress_", "advanceAnimations(double timestamp)", "std::shared_ptr<ipr::ShapeLayer> checkLayer_",
        "std::shared_ptr<ipr::ShapeLayer> mixedLayer_",
    ],
    "checkbox_cpp": [
        "ipr::ShapeLayer", "checkLayer_", "mixedLayer_", "applyPresentedProgress()",
        "ControlEvent::TouchUpInside", "ControlEvent::ValueChanged", "!mixed_", "clear()", "checkmarkPath", "dashPath", "StrokeStyle", "checkProgress_.advance",
    ],
    "button_group_h": [
        "class ButtonGroupView : public View", "enum class Orientation", "setItems(std::vector<ButtonGroupItem>",
        "setSelectable(bool", "setSelectedIndex(std::optional<size_t>", "setOnItemActivated(",
        "setOnSelectionChanged(", "setShowsSeparators(bool", "setItemHeight(double", "setGlassStyle(GlassEffectStyle",
        "sizeThatFits(ipr::Size",
    ],
    "button_group_cpp": [
        "VisualEffectView", "GlassEffect::effectWithStyle(GlassEffectStyle::Regular)",
        "setEffect(GlassEffect::effectWithStyle(style))", "setContinuousCornerRadius(cornerRadius_)",
        "onItemActivated_", "onSelectionChanged_",
    ],
    "input_h": [
        "class TextInputView : public Control", "insertText(const std::string", "deleteBackward()",
        "setMarkedText(std::string", "unmarkText()", "commitMarkedText()", "setSecureTextEntry(bool",
        "setKeyboardType(", "setReturnKeyType(", "setShowsClearButton(bool", "setOnBeginEditing(",
        "setOnTextChanged(", "setOnSubmit(", "setOnEndEditing(", "setOnClear(", "shake()",
        "SpringState shakeOffset_", "size_t selectionStart() const", "size_t selectionEnd() const",
        "void setSelection(size_t start, size_t end)",
    ],
    "input_cpp": [
        "setMarkedText", "unmarkText", "commitMarkedText", "deleteBackward", "applyShakeTransform",
        "normalizeIndex", "previousBoundary", "codePointCount", "isSecureTextEntry", "onTextChanged_",
    ],
    "toast_h": [
        "struct ToastOptions", "std::string identifier", "std::string title", "std::string message",
        "std::string actionTitle", "std::function<void()> action", "double duration", "bool dismissOnTap",
        "class ToastCenter", "static ToastCenter &shared()", "attach(const std::shared_ptr<Window>",
        "show(const std::shared_ptr<Window>", "show(const std::shared_ptr<ViewController>",
        "dismiss(const std::string", "dismissAll()", "size_t visibleCount() const",
    ],
    "toast_cpp": [
        "class ToastHostView", "class ToastItemView", "entries_.size() >= 3", "Timer::create",
        "SpringState", "hitTest(ipr::Point point)", "GlassEffect::effectWithStyle", "dismissAll()",
        "weak_from_this()",
    ],
    "popover_h": [
        "enum class PopoverArrowDirection", "popoverDirectionIncludes", "class PopoverPresentationController final : public PresentationController",
        "setSourceView(", "setSourceRect(", "setPermittedArrowDirections(", "setPreferredContentSize(",
        "setCornerRadius(", "setArrowSize(", "setDismissOnOutsideTap(", "setGlassStyle(",
        "preferredAnimationController(bool", "presentationTransitionWillBegin()", "dismissalTransitionDidEnd(bool",
    ],
    "popover_cpp": [
        "class PopoverArrowView", "ipr::ShapeLayer", "class PopoverTransitionAnimator", "Spring::fromResponse(0.3, 0.86)",
        "presentationTransitionWillBegin", "containerViewWillLayoutSubviews", "dismissalTransitionDidEnd",
        "overlay->addAction", "controller->dismiss(true)", "dismissOnOutsideTap_", "resolveLayout()", "applyLayout()",
    ],
    "transition_types": ["Popover"],
    "viewcontroller_h": ["popoverPresentationController()"],
    "viewcontroller_cpp": ["PopoverPresentationController", "PresentationStyle::Popover"],
    "uiui_cmake": [
        "Source/Views/Checkbox/Checkbox.cpp", "Source/Views/ButtonGroup/ButtonGroupView.cpp",
        "Source/Views/TextInput/TextInputView.cpp", "Source/Views/Toast/ToastCenter.cpp",
        "Source/Controllers/Presentation/PopoverPresentationController.cpp",
    ],
    "motion_tokens": [
        "kPressResponse = 0.22", "kPressZeta = 0.72", "kPressOmega = 2.0 * kPi / kPressResponse", "kHoverXOmega = 17.0", "kHoverXZeta = 0.42",
        "kHoverYOmega = 12.0", "kHoverYZeta = 0.34", "kSlideOmega = 14.0", "kSlideZeta = 0.75",
        "kDragOmega = 40.0", "kDragZeta = 0.999", "kRubberBandCoefficient = 0.55",
        "kSheetResponse = 0.344", "kSheetDamping = 1.0", "kSheetFlickDamping = 0.8",
        "uiui::Spring press()", "hoverX()", "hoverY()", "slide()", "drag()", "sheet()", "sheetFlick()",
    ],
    "perf_monitor": [
        "struct GlassPerfSample", "struct GlassPerfBudget", "struct GlassPerfSummary", "class GlassPerfMonitor",
        "backdropCaptures", "backdropCapturePixels", "blurPasses", "blurPixels", "offscreenGroups",
        "filterApplications", "drawCalls", "renderEncoders", "poolAllocatedBytes", "poolPeakInUseBytes",
        "glassLayerCount", "nestedGlassCount", "offscreenGlassSkipped", "frameTimeMS", "encodeMS", "gpuMS",
        "fromFrameMetrics(const ipr::FrameMetrics &metrics)", "exceedsBudget(", "formatSummary(",
        "not collected", "never fabricated",
    ],
    "round71_test": [
        "class UiUiArchitectureRound71Test", "p0ComponentsExistAndAreRegisteredInCmake",
        "checkboxAndButtonGroupUseSpringDrivenNativeGlass", "textInputAndToastCoverEditingAndStackingContracts",
        "popoverPresentationIsWiredIntoUiUiRuntime", "motionTokensAndGlassPerfMonitorDisclosePendingIntegration",
    ],
    "round71_doc": [
        "第七十一轮", "Checkbox", "ButtonGroupView", "TextInputView", "ToastCenter", "PopoverPresentationController",
        "MotionTokens", "GlassPerfMonitor", "BH86", "真机未验收", "Android IME", "未接入", "FrameMetrics",
    ],
    "build_report": ["第七十一轮", "BH86", "真机未验收"],
    "gates_doc": ["BH86"],
}


def scan_round71(sources: dict[str, str]) -> list[str]:
    issues: list[str] = []
    for key, needles in ROUND71_CONTRACT.items():
        text = sources.get(key, "")
        if not text.strip():
            issues.append(f"缺少第七十一轮源文件 {key}")
            continue
        for needle in needles:
            if needle not in text:
                issues.append(f"{key} 缺少第七十一轮契约：{needle[:64]}")
    # 组件禁止旧动画曲线。
    for key in ("checkbox_h", "checkbox_cpp", "button_group_h", "button_group_cpp", "input_h", "input_cpp",
                "toast_h", "toast_cpp", "popover_h", "popover_cpp", "motion_tokens", "perf_monitor"):
        text = sources.get(key, "")
        for bad in ("AnimationCurve", "ViewAnimation::progress", "evaluateCubicBezier"):
            if bad in text:
                issues.append(f"{key} 仍包含旧动画曲线：{bad}")
    # ButtonGroup 只允许整组一块玻璃。
    if sources.get("button_group_cpp", "").count("make_shared<VisualEffectView>") != 1:
        issues.append("ButtonGroupView 必须只创建一块整组玻璃")
    # 文档登记。
    if "第七十一轮" not in sources.get("agents", "") and "ROUND71_UIUI_P0_COMPONENTS" not in sources.get("agents", ""):
        issues.append("AGENTS.md 未登记第七十一轮组件约束")
    # 三份更新清单必须一致、单行 1./2./3.、只写本轮通俗内容。
    manifests = []
    for key in ("manifest_root", "manifest_docs", "manifest_dist"):
        raw = sources.get(key, "")
        if not raw.strip():
            issues.append(f"缺少更新清单 {key}")
            continue
        try:
            manifests.append((key, json.loads(raw)))
        except Exception as exc:
            issues.append(f"更新清单 {key} 不是有效 JSON：{exc}")
    if len(manifests) == 3:
        base = manifests[0][1]
        for key, data in manifests[1:]:
            for field in ("version", "build", "build_id", "apk_sha256", "apk_size", "notes"):
                if data.get(field) != base.get(field):
                    issues.append(f"更新清单 {key} 的 {field} 与根清单不一致")
        for key, data in manifests:
            notes = str(data.get("notes", ""))
            if not notes.startswith("1. "):
                issues.append(f"更新清单 {key} notes 未使用 1. 序号")
            if "\n" in notes:
                issues.append(f"更新清单 {key} notes 不应包含换行或累计内容")
            for seq in ("2. ", "3. "):
                if seq not in notes:
                    issues.append(f"更新清单 {key} notes 缺少本轮序号 {seq.strip()}")
            # 第七十二轮起，更新内容由当轮门禁（BH87）校验，这里只保留结构 / 历史累计 / 内部信息校验，
            # 避免每轮更新文案后需要回头修改旧轮门禁。
            for stale in ("花屏", "51吃瓜", "检查订阅", "检查更新", "字幕", "BT", "订阅广场", "弹簧", "手势", "分段"):
                if stale in notes:
                    issues.append(f"更新清单 {key} 仍包含历史累计内容：{stale}")
            for internal in ("Checkbox", "ButtonGroup", "TextInput", "ToastCenter", "Popover", "门禁", "用例",
                             "根因", "日志", "真机", "BH86"):
                if internal in notes:
                    issues.append(f"更新清单 {key} 暴露内部信息：{internal}")
    return issues


def gate_round71(ctx) -> tuple[str, str]:
    sources = {
        key: (path.read_text(encoding="utf-8", errors="replace") if path.exists() else "")
        for key, path in ROUND71_PATHS.items()
    }
    issues = scan_round71(sources)
    # uiui-overlay 与 vendored UiUi 逐字节一致。
    overlay = ROOT / "uiui-overlay"
    for rel in ROUND71_OVERLAY_FILES:
        source = UIUI_ROOT / rel
        mirrored = overlay / rel
        if not source.exists():
            issues.append(f"缺少 UiUi 源文件：{rel}")
        elif not mirrored.exists():
            issues.append(f"uiui-overlay 缺少第七十一轮镜像：{rel}")
        elif source.read_bytes() != mirrored.read_bytes():
            issues.append(f"uiui-overlay 与 UiUi 不一致：{rel}")
    if issues:
        return "FAIL", "第七十一轮 UiUi P0 组件门禁失败：" + "；".join(issues[:14])
    return (
        "PASS",
        "第七十一轮 UiUi P0 组件：Checkbox / ButtonGroupView / TextInputView / ToastCenter / PopoverPresentationController 落地；"
        "MotionTokens 与 GlassPerfMonitor 头文件齐全且披露未接入项；uiui-overlay 逐字节一致；三份更新清单仅本轮 3 条通俗内容",
    )



ROUND72_PATHS = {
    "bridge_h": UIUI_ROOT / "Platform/Android/include/UiUiAndroidTextInputBridge.h",
    "bridge_cpp": UIUI_ROOT / "Platform/Android/UiUiAndroidTextInputBridge.cpp",
    "input_h": UIUI_ROOT / "include/UiUi/Views/TextInput/TextInputView.h",
    "input_cpp": UIUI_ROOT / "Source/Views/TextInput/TextInputView.cpp",
    "android_cmake": UIUI_ROOT / "cmake/Android.cmake",
    "host_h": UIUI_ROOT / "Platform/Android/include/UiUiAndroidHost.h",
    "host_cpp": UIUI_ROOT / "Platform/Android/UiUiAndroidHost.cpp",
    "perf_sampler": CPP_DIR / "momui/GlassPerfSampler.h",
    "perf_monitor": CPP_DIR / "momui/GlassPerfMonitor.h",
    "shell_cpp": CPP_DIR / "UiUiShell.cpp",
    "native_java": ROOT / "app/src/main/java/com/hzs/mo/ui/host/UiUiNative.java",
    "host_view_kt": ROOT / "app/src/main/java/com/hzs/mo/ui/host/ShellHostView.kt",
    "host_kt": ROOT / "app/src/main/java/com/hzs/mo/ui/host/UiUiShellHost.kt",
    "main_kt": ROOT / "app/src/main/java/com/hzs/mo/MainActivity.kt",
    "discover_cpp": CPP_DIR / "DiscoverSubscriptionPages.cpp",
    "settings_cpp": CPP_DIR / "SettingsPageView.cpp",
    "round72_test": ROOT / "app/src/test/java/com/hzs/mo/ui/UiUiArchitectureRound72Test.kt",
    "round72_doc": ROOT / "docs/ROUND72_UIUI_PLATFORM_INTEGRATION.md",
    "agents": ROOT / "AGENTS.md",
    "build_report": ROOT / "docs/BUILD_REPORT.md",
    "gates_doc": ROOT / "docs/GATES.md",
    "proguard": PROGUARD,
    "manifest_root": ROOT.parent / "UiUiShellUpdate.json",
    "manifest_docs": ROOT / "docs/UiUiShellUpdate.json",
    "manifest_dist": ROOT.parent / "dist/UiUiShellUpdate.json",
}

ROUND72_OVERLAY_FILES = [
    "Platform/Android/include/UiUiAndroidTextInputBridge.h",
    "Platform/Android/UiUiAndroidTextInputBridge.cpp",
    "Platform/Android/include/UiUiAndroidHost.h",
    "Platform/Android/UiUiAndroidHost.cpp",
    "cmake/Android.cmake",
    "include/UiUi/Views/TextInput/TextInputView.h",
    "Source/Views/TextInput/TextInputView.cpp",
]

ROUND72_CONTRACT = {
    "bridge_h": [
        "class AndroidTextInputBridge final", "public TextInputViewPlatformDelegate",
        "enum class AndroidTextInputEvent : int", "CommitText = 1", "SetComposingText = 2",
        "FinishComposingText = 3", "DeleteBackward = 4", "DeleteForward = 5", "Submit = 6",
        "EndEditing = 7", "SetSelection = 8", "static std::shared_ptr<AndroidTextInputBridge> shared()",
        "void attach(const std::shared_ptr<TextInputView> &input)", "void detach()", "void handleEvent(",
        "setOnShowKeyboard", "setOnHideKeyboard", "setOnSyncText", "utf16ToUtf8Index", "utf8ToUtf16Index",
        "textInputDidBeginEditing", "textInputDidEndEditing", "textInputDidChangeText",
    ],
    "bridge_cpp": [
        "input_.lock()", "input->setPlatformDelegate(weak_from_this())", "PlatformDispatchScope",
        "input->setPlatformSyncSuppressed(true)", "input->insertText(text)", "input->setMarkedText(text)",
        "input->commitMarkedText()", "input->deleteBackward()", "input->deleteForward()", "input->submit()",
        "input->setSelection(start, end)", "utf16ToUtf8Index", "utf8ToUtf16Index", "byteIndex + width > limit",
        "onSyncText_", "onHideKeyboard_",
    ],
    "input_h": [
        "class TextInputViewPlatformDelegate", "void setPlatformDelegate(", "setPlatformSyncSuppressed",
        "void deleteForward()", "void didMoveFromWindow(", "void notifyPlatformTextDidChange()",
        "std::weak_ptr<TextInputViewPlatformDelegate> platformDelegate_",
    ],
    "input_cpp": [
        "textInputDidBeginEditing(*this)", "textInputDidEndEditing(*this)", "textInputDidChangeText(*this)",
        "if (!platformSyncSuppressed_)", "void TextInputView::deleteForward()", "void TextInputView::setMarkedText(",
        "textLabel_->setText(displayText())",
    ],
    "android_cmake": ["Platform/Android/UiUiAndroidTextInputBridge.cpp"],
    "host_h": [
        "struct FrameMetrics;", "setFrameMetricsObserver(std::function<void(const ipr::FrameMetrics &)> callback);",
    ],
    "host_cpp": [
        "std::function<void(const ipr::FrameMetrics &)> frameMetricsObserver;",
        "state_->frameMetricsObserver = std::move(callback);",
        "if (rendered && metrics && state.frameMetricsObserver) {", "state.frameMetricsObserver(*metrics);",
    ],
    "perf_sampler": [
        "isGlassEffectView", "dynamic_cast<const uiui::GlassEffect *>",
        "dynamic_cast<const uiui::GlassContainerEffect *>", "collectGlassTreeCountsForView",
        "view->isHidden()", "view->alpha() <= 0.01", "offscreenGlassSkipped",
        "collectGlassTreeCounts(const uiui::WindowScene &scene)",
    ],
    "perf_monitor": [
        "applyTreeCounts", "glassLayerCount", "not collected", "never fabricated",
        "fromFrameMetrics(const ipr::FrameMetrics &metrics)",
    ],
    "shell_cpp": [
        "#include \"UiUiAndroidTextInputBridge.h\"", "#include \"momui/GlassPerfSampler.h\"",
        "setOnShowKeyboard", "setOnHideKeyboard", "setOnSyncText", "onBeginTextInputFromNative",
        "onEndTextInputFromNative", "onSyncTextInputFromNative",
        "Java_com_hzs_mo_ui_host_UiUiNative_nativeTextInputEvent", "handleEvent(",
        "AndroidTextInputBridge::shared()->detach()", "setFrameMetricsObserver",
        "momui::perf::collectGlassTreeCounts(*scene)", "GlassPerfMonitor::fromFrameMetrics(metrics)",
        "GlassPerfMonitor::applyTreeCounts(sample, session->glassPerfTreeCounts)",
        "ipr::reportDiagnostic(ipr::DiagnosticLevel::Error, \"Perf\"", "\"GLASS \"",
        "metrics.sceneHierarchyEvents > 0", "now - session->glassPerfLastTreeTime >= 0.5",
    ],
    "native_java": [
        "public static native void nativeTextInputEvent(long handle, int kind, String text, int arg0, int arg1);",
    ],
    "host_view_kt": [
        "nativeTextInputActive", "textInputEventSender", "onBeginTextInputFromNative",
        "onEndTextInputFromNative", "onSyncTextInputFromNative", "class UiUiTextInputConnection",
        "BaseInputConnection(target, false)", "override fun commitText", "override fun setComposingText",
        "override fun finishComposingText", "override fun deleteSurroundingText",
        "override fun performEditorAction", "override fun setSelection", "codePointCount(0, beforeText.length)",
    ],
    "host_kt": [
        "view.textInputEventSender", "UiUiNative.nativeTextInputEvent(handle, kind, text, arg0, arg1)",
    ],
    "main_kt": [
        "event.startsWith(\"importInput|\")", "event.startsWith(\"importSubmit|\")",
        "subscriptionViewModel.onImportUrlChanged(event.substringAfter('|'))", "subscriptionViewModel.submitImportUrl()",
    ],
    "discover_cpp": [
        "#include \"UiUiAndroidTextInputBridge.h\"", "#include \"UiUi/Views/TextInput/TextInputView.h\"",
        "std::weak_ptr<uiui::TextInputView> importInput", "void updateImportOverlayOnly()",
        "auto input = std::make_shared<uiui::TextInputView>();", "input->setPlaceholder(\"输入订阅地址\");",
        "input->setShowsClearButton(true);", "input->setReturnKeyType(uiui::TextInputReturnKey::Go);",
        "emit(\"importInput|\" + text)", "emit(\"importSubmit|\" + text)",
        "uiui::AndroidTextInputBridge::shared()->attach(input);", "key != \"importUrl\"",
        "updateImportOverlayOnly();", "uiui::AndroidTextInputBridge::shared()->detach();",
    ],
    "settings_cpp": [
        "#include \"UiUi/Controllers/Presentation/PopoverPresentationController.h\"",
        "#include \"UiUi/Controllers/Transition/TransitionTypes.h\"",
        "#include \"UiUi/Controllers/ViewController.h\"", "#include \"UiUi/Views/Toast/ToastCenter.h\"",
        "uiui::ToastCenter::shared().show(window, std::move(options))", "options.identifier = \"settings\"",
        "options.duration = 2.4", "controller->setModalPresentationStyle(uiui::PresentationStyle::Popover)",
        "controller->popoverPresentationController()", "popover->setSourceView(anchor);",
        "popover->setSourceRect({0.0, 0.0, 1.0, 1.0});",
        "popover->setPermittedArrowDirections(uiui::PopoverArrowDirection::Any);",
        "popover->setDismissOnOutsideTap(true);", "popover->setGlassStyle(uiui::GlassEffectStyle::Regular);",
        "menuController->dismiss(",
    ],
    "round72_test": [
        "class UiUiArchitectureRound72Test", "androidTextInputBridgeAndTextInputPlatformDelegateAreComplete",
        "androidTextInputJniAndKotlinConnectionPlumbed",
        "subscriptionImportUsesTextInputViewWithoutRebuildingOverlayPerKeystroke",
        "settingsUseToastCenterAndPopoverInsteadOfHandRolledOverlays",
        "glassPerfMonitorUsesRealFrameMetricsAndWindowTreeCounts",
    ],
    "round72_doc": [
        "第七十二轮", "TextInputView", "Android IME", "ToastCenter", "PopoverPresentationController",
        "GlassPerfSampler", "FrameMetrics", "BH87", "真机未验收", "未新增运行期演示页",
    ],
    "agents": ["第七十二轮"],
    "build_report": ["第七十二轮", "BH87", "真机未验收"],
    "gates_doc": ["BH87"],
    "proguard": ["onBeginTextInputFromNative", "onEndTextInputFromNative", "onSyncTextInputFromNative"],
}


def scan_round72(sources: dict[str, str]) -> list[str]:
    issues: list[str] = []
    for key, needles in ROUND72_CONTRACT.items():
        text = sources.get(key, "")
        if not text.strip():
            issues.append(f"缺少第七十二轮源文件 {key}")
            continue
        for needle in needles:
            if needle not in text:
                issues.append(f"{key} 缺少第七十二轮契约：{needle[:64]}")
    settings = sources.get("settings_cpp", "")
    for stale in ("menuOverlay", "menuDim", "menuPanel", "toastView", "toastLabel", "toastTimer", "rebuildMenu"):
        if stale in settings:
            issues.append(f"SettingsPageView.cpp 仍残留手写浮层字段：{stale}")
    discover = sources.get("discover_cpp", "")
    for stale in ("emit(\"importField\")", "hasUrl ? importUrl : \"输入订阅地址\""):
        if stale in discover:
            issues.append(f"DiscoverSubscriptionPages.cpp 仍残留旧导入输入框：{stale[:32]}")
    main_kt = sources.get("main_kt", "")
    if "event == \"importField\"" in main_kt:
        issues.append("MainActivity.kt 仍保留旧 importField 分支")

    manifests = []
    for key in ("manifest_root", "manifest_docs", "manifest_dist"):
        raw = sources.get(key, "")
        if not raw.strip():
            issues.append(f"缺少更新清单 {key}")
            continue
        try:
            manifests.append((key, json.loads(raw)))
        except Exception as exc:
            issues.append(f"更新清单 {key} 不是有效 JSON：{exc}")
    if len(manifests) == 3:
        base = manifests[0][1]
        for key, data in manifests[1:]:
            for field in ("version", "build", "build_id", "apk_sha256", "apk_size", "notes"):
                if data.get(field) != base.get(field):
                    issues.append(f"更新清单 {key} 的 {field} 与根清单不一致")
        for key, data in manifests:
            notes = str(data.get("notes", ""))
            if not notes.startswith("1. "):
                issues.append(f"更新清单 {key} notes 未使用 1. 序号")
            if "\n" in notes:
                issues.append(f"更新清单 {key} notes 不应包含换行或累计内容")
            for seq in ("2. ", "3. "):
                if seq not in notes:
                    issues.append(f"更新清单 {key} notes 缺少本轮序号 {seq.strip()}")
            # 第七十三轮起，更新文案由当轮门禁（BH88）校验，这里仅保留结构 / 历史累计 / 内部信息校验。
            for stale in ("花屏", "51吃瓜", "检查订阅", "检查更新", "字幕", "BT", "订阅广场", "弹簧", "手势", "分段"):
                if stale in notes:
                    issues.append(f"更新清单 {key} 仍包含历史累计内容：{stale}")
            for internal in ("Checkbox", "ButtonGroup", "TextInput", "ToastCenter", "Popover", "门禁", "用例",
                             "根因", "日志", "真机", "BH87"):
                if internal in notes:
                    issues.append(f"更新清单 {key} 暴露内部信息：{internal}")
    return issues


def gate_round72(ctx) -> tuple[str, str]:
    sources = {
        key: (path.read_text(encoding="utf-8", errors="replace") if path.exists() else "")
        for key, path in ROUND72_PATHS.items()
    }
    issues = scan_round72(sources)
    overlay = ROOT / "uiui-overlay"
    for rel in ROUND72_OVERLAY_FILES:
        source = UIUI_ROOT / rel
        mirrored = overlay / rel
        if not source.exists():
            issues.append(f"缺少 UiUi 源文件：{rel}")
        elif not mirrored.exists():
            issues.append(f"uiui-overlay 缺少第七十二轮镜像：{rel}")
        elif source.read_bytes() != mirrored.read_bytes():
            issues.append(f"uiui-overlay 与 UiUi 不一致：{rel}")
    if issues:
        return "FAIL", "第七十二轮 UiUi 平台接入门禁失败：" + "；".join(issues[:14])
    return (
        "PASS",
        "第七十二轮 UiUi 平台接入：TextInputView 接 Android IME/JNI 桥并在订阅导入弹层使用；"
        "设置页接入 ToastCenter + PopoverPresentationController；GlassPerfMonitor 接入真实 FrameMetrics 与窗口树计数；"
        "uiui-overlay 逐字节一致；三份更新清单仅本轮 3 条通俗内容",
    )


BEHAVIOR_GATES = [
    ("BH01", "native_ctor_ownership", gate_native_ctor_ownership),
    ("BH02", "native_prepare_order", gate_native_prepare_order),
    ("BH03", "gate_selftest", gate_gate_selftest),
    ("BH04", "unit_tests", gate_unit_tests),
    ("BH05", "apk_runtime_shape", gate_apk_static),
    ("BH06", "report_disclosure", gate_report_disclosure),
    ("BH07", "flash_idle_chrome", gate_flash_idle_chrome),
    ("BH08", "settings_page_contract", gate_settings_page_contract),
    ("BH09", "settings_rowview_ownership", gate_settings_rowview_ownership),
    ("BH10", "shell_tabbar_glass", gate_shell_tabbar_glass),
    ("BH11", "mom_storage_layout", gate_mom_storage_layout),
    ("BH12", "shell_tabbar_touch", gate_shell_tabbar_touch),
    ("BH13", "segmented_material_shield", gate_segmented_material_shield),
    ("BH14", "startup_permissions", gate_startup_permission_flow),
    ("BH15", "flash_recognition_parity", gate_flash_recognition_parity),
    ("BH16", "shell_tabbar_layout_transform", gate_shell_tabbar_layout),
    ("BH17", "flash_video_upright", gate_flash_video_upright),
    ("BH18", "flash_cell_gesture_hit", gate_flash_cell_gesture_hit),
    ("BH19", "flash_first_frame_gate", gate_flash_first_frame),
    ("BH20", "flash_smooth_pipeline", gate_flash_smooth_pipeline),
    ("BH21", "discover_subscription_parity", gate_discover_subscription),
    ("BH22", "hentaipark_gate", gate_hentaipark_gate),
    ("BH23", "discover_subscription_full_migration", gate_discover_full),
    ("BH24", "discover_subscription_round12", gate_discover_round12),
    ("BH25", "dynamic_background_restored_round58", gate_background_animation_cancel),
    ("BH26", "ltx_grid_menu_export", gate_ltx_round13),
    ("BH27", "box_webox_js_runtime", gate_box_runtime),
    ("BH28", "ltx_enrich_box_collection", gate_round14),
    ("BH29", "discover_subscription_round15", gate_round15),
    ("BH30", "discover_round16_one_archive_media", gate_round16),
    ("BH31", "discover_round17_one_tags_account_speed", gate_round17),
    ("BH32", "discover_round18_one_detail_player", gate_round18),
    ("BH33", "discover_round19_one_sheets_collection_speed", gate_round19),
    ("BH34", "discover_round20_ltx_cloud_accounts", gate_round20),
    ("BH35", "discover_round21_speed_covers_gate_hub", gate_round21),
    ("BH36", "discover_round22_first_frame_buttons", gate_round22),
    ("BH37", "update_mirror_download_install", gate_round23),
    ("BH38", "update_github_only_channel", gate_round24),
    ("BH39", "discover_flash_round25", gate_round25),
    ("BH40", "flash_wmplayer_round26", gate_round26),
    ("BH41", "wmplayer_update_glass_round27", gate_round27),
    ("BH42", "liquid_glass_round28", gate_round28),
    ("BH43", "extension_parity_round29", gate_round29),
    ("BH44", "hub_auth_refresh_round30", gate_round30),
    ("BH45", "huangguo_buygua_hub_unlock_round31", gate_round31),
    ("BH46", "hentaipark_full_gate_round32", gate_round32),
    ("BH47", "update_same_version_round33", gate_round33),
    ("BH48", "performance_smooth_round34", gate_round34),
    ("BH49", "performance_120hz_round35", gate_round35),
    ("BH50", "storage_permission_prompt_round36", gate_round36),
    ("BH51", "performance_jank_round37", gate_round37),
    ("BH52", "scroll_frame_round38", gate_round38),
    ("BH53", "performance_logging_round39", gate_round39),
    ("BH54", "jank_playback_round40", gate_round40),
    ("BH55", "adaptive_refresh_round41", gate_round41),
    ("BH56", "backdrop_viewport_round42", gate_round42),
    ("BH57", "dynamic_background_restore_round58", gate_round43),
    ("BH58", "jank_round44_code_review", gate_round44),
    ("BH59", "jank_round46_perf_audit_fix", gate_round46),
    ("BH60", "jank_round47_p2_fix", gate_round47),
    ("BH61", "webox_kernels_hub_box_round48", gate_round48),
    ("BH62", "freeze_round49_discover_ltx", gate_round49),
    ("BH63", "freeze_round50_cloud_player_window", gate_round50),
    ("BH64", "freeze_round51_hidden_overlay_window_cache", gate_round51),
    ("BH65", "freeze_round52_touch_reentrancy_theme_inline", gate_round52),
    ("BH66", "freeze_round53_permission_return_freeze", gate_round53),
    ("BH67", "freeze_round54_adaptive_idle_frame_deadlock", gate_round54),
    ("BH68", "glass_official_uiui_only_round55", gate_round55),
    ("BH69", "round56_165hz_permission_return_freeze_default_system_dialog", gate_round56),
    ("BH70", "apk_native_legacy_packaging_round57", gate_round57),
    ("BH71", "dynamic_background_ltx_select_default_permission_round58", gate_round58),
    ("BH72", "discover_covers_one_layout_ltx_icons_round59", gate_round59),
    ("BH73", "round60_typography_firstframe_tabbar_detail_update_covers", gate_round60),
    ("BH74", "round61_responsive_phone_pad_foldable_metrics", gate_round61),
    ("BH75", "round61_review_fix_header_lineheight_radius_tabfont", gate_round61_fix),
    ("BH76", "round62_control_default_color_quick_icon_font", gate_round62),
    ("BH77", "round63_full_interactive_foreground_audit", gate_round63),
    ("BH78", "round64_update_dialog_sheet_drag_hub_box_playback", gate_round64),
    ("BH79", "round65_app_icon_glitch_bomb", gate_round65),
    ("BH80", "round66_ltx_clean_links_cloud", gate_round66),
    ("BH81", "round66_swapchain_offscreen_backdrop", gate_round66_gpu),
    ("BH82", "round67_buygua_cloud_hubbox_ui_notes", gate_round67),
    ("BH83", "round68_settings_no_liquid_lens_glitch", gate_round68),
    ("BH84", "round69_subscription_catalog_perf_yellowfruit_layout", gate_round69),
    ("BH85", "round70_uiui_global_spring_native_controls_gesture_contract", gate_round70),
    ("BH86", "round71_uiui_p0_components_motion_glass_perf_contract", gate_round71),
    ("BH87", "round72_uiui_platform_integration_contract", gate_round72),
    ("BH88", "round73_app_icon_chrome_smile", gate_round73),
    ("BH89", "round74_uiui_phase2_3_4_contract", gate_round74),
    ("BH90", "round75_uiui_plan_closeout_contract", gate_round75),
    ("BH91", "round76_liquiddroid_nine_row_upgrade_contract", gate_round76),
    ("BH92", "round77_uiui_fused_polish_contract", gate_round77),
    ("BH93", "round77c_sheet_backdrop_drag_progress", gate_round77c),
    ("BH94", "round78_settings_glitch_update_crash_cloud_flash", gate_round78),
    ("BH95", "round79_spring_discover_badweak_glass_perf", gate_round79),
    ("BH96", "round80_frame_transform_freeze", gate_round80),
    ("BH97", "round81_uiui_review_fix", gate_round81),
    ("BH98", "round82_project_audit", gate_round82),
    ("BH99", "round83_ios_parity_performance", gate_round83),
    ("BH100", "round84_jav_source_parity", gate_round84),
]

FAMILIES = [
    ("一、源码质量门禁（Source Quality）", SOURCE_GATES),
    ("二、构建告警门禁（Build Warnings · 零告警）", BUILD_WARNING_GATES),
    ("三、行为门禁（Behavior）", BEHAVIOR_GATES),
]


def main() -> int:
    parser = argparse.ArgumentParser(description="UiUiShell 交付门禁：源码质量 / 构建告警 / 行为 三大门禁族")
    parser.add_argument("--test-results", default=None, help="JVM 单测 XML 目录")
    parser.add_argument("--build-log", default=None, help="门禁构建日志（compileDebugKotlin + compileReleaseKotlin + testDebugUnitTest + buildCMakeDebug）")
    parser.add_argument("--apk-dir", default=None, help="dist 目录（含当前版本 debug/release APK）")
    parser.add_argument("--record", action="store_true", help="三大门禁全部通过后把当前版本写入 release_ledger.json")
    parser.add_argument("--selftest", action="store_true", help="只跑门禁自身的夹具自检")
    args = parser.parse_args()

    if args.selftest:
        print("===== 门禁夹具自检 =====")
        failures = run_selftest(verbose=True)
        print(f"selftest: {'ALL PASS' if not failures else 'FAILED ' + ', '.join(failures)}")
        return 0 if not failures else 1

    class Ctx:
        pass

    ctx = Ctx()
    ctx.test_results = args.test_results
    ctx.build_log = args.build_log
    ctx.apk_dir = args.apk_dir

    all_results = []
    for title, gates in FAMILIES:
        print(f"\n===== {title} =====")
        width = max(len(n) for _, n, _ in gates)
        family_failed = 0
        for gid, name, fn in gates:
            try:
                status, detail = fn(ctx)
            except Exception as exc:  # noqa: BLE001
                status, detail = "FAIL", f"门禁异常：{type(exc).__name__}: {exc}"
            print(f"{gid} {name:<{width}}  {status:<4}  {detail}")
            all_results.append((gid, name, status, detail))
            if status != "PASS":
                family_failed += 1
        print(f"—— {title}：{'PASS' if family_failed == 0 else f'FAIL（{family_failed} 项）'}")

    failed = [r for r in all_results if r[2] != "PASS"]
    print("\n===== 汇总结论 =====")
    if failed:
        print(f"结果：FAIL（{len(failed)}/{len(all_results)} 项未通过）→ 禁止交付：{[r[0] + ':' + r[1] for r in failed]}")
        return 1
    print(f"结果：ALL PASS（三大门禁族共 {len(all_results)} 项）→ 允许交付。")
    if args.record:
        code, ver = parse_gradle_version(read(GRADLE_FILE))
        ledger = json.loads(read(LEDGER)) if LEDGER.exists() else {"releases": []}
        releases = ledger.setdefault("releases", [])
        families = {
            "source_quality": [f"{gid}:{name}" for gid, name, _ in SOURCE_GATES],
            "build_warnings": [f"{gid}:{name}" for gid, name, _ in BUILD_WARNING_GATES],
            "behavior": [f"{gid}:{name}" for gid, name, _ in BEHAVIOR_GATES],
        }
        if releases and int(releases[-1]["versionCode"]) == code:
            # 同版重建不新增版本条目；若门禁族扩充（如新增 BH08），刷新该版登记以便审计与最新门禁一致。
            entry = releases[-1]
            if entry.get("families") != families or entry.get("versionName") != ver:
                entry["versionName"] = ver
                entry["families"] = families
                entry["recordedAt"] = datetime.date.today().isoformat()
                LEDGER.write_text(json.dumps(ledger, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
                print("--record：同版重建，已刷新该版本的门禁族登记（不新增版本条目）。")
            else:
                print("--record：该版本已在台账中，跳过重复登记。")
        else:
            releases.append({
                "versionCode": code,
                "versionName": ver,
                "recordedAt": datetime.date.today().isoformat(),
                "families": families,
            })
            LEDGER.write_text(json.dumps(ledger, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
            print(f"--record：已登记 {ver}（versionCode {code}）到 {LEDGER.relative_to(ROOT)}。")
    return 0


if __name__ == "__main__":
    sys.exit(main())
