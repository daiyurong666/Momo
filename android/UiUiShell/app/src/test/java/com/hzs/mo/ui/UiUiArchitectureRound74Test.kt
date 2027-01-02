package com.hzs.mo.ui

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * 第七十四轮静态契约单测：
 *  - 规划 Phase 2 P1 组合组件全部存在并在 CMake 注册；
 *  - Phase 3 光学预设、玻璃环境限频、按压/拉出/水滴/文字替换/揭示与 Sweep/Zoom 转场落地；
 *  - Phase 4 渲染调度策略（可见裁剪/并集预算/嵌套审计/脏区/纹理复用/滚动解耦/单线程提交/页面预算）落地；
 *  - 新组件不引入 AnimationCurve / evaluateCubicBezier / ViewAnimation::progress 等旧动画路径；
 *  - 文档、门禁 BH89 与三份更新清单如实披露静态检查与真机未验收边界。
 */
class UiUiArchitectureRound74Test {

    private fun projectRoot(): File {
        val candidates = listOf("../..", "..", ".")
        for (candidate in candidates) {
            val dir = File(candidate)
            if (File(dir, "UiUiShell").exists() || File(dir, "UiUi").exists()) return dir
        }
        return File(candidates.last())
    }

    private fun momui(name: String): File = File(projectRoot(), "UiUiShell/app/src/main/cpp/momui/$name")

    private fun rootFile(relative: String): File = File(projectRoot(), "UiUiShell/$relative")

    private fun assertContains(scope: String, needle: String, text: String) {
        assertTrue("$scope 缺少：$needle", text.contains(needle))
    }

    @Test
    fun phase2P1CompositeComponentsExistAndAreRegisteredInCmake() {
        val cmake = rootFile("app/src/main/cpp/CMakeLists.txt").readText()
        val phase2 = listOf(
            "SearchFieldView", "SelectButton", "SelectListPanel", "SlideToConfirmView",
            "ActionButtonView", "AccordionView", "DateReelView", "CounterView", "CarouselView",
            "GlassDialogController", "MenuPresentationAnimator", "GlassCardView", "BadgeView"
        )
        for (name in phase2) {
            val header = momui("$name.h")
            val source = momui("$name.cpp")
            assertTrue("缺少 Phase 2 头文件：$name.h", header.exists())
            assertTrue("缺少 Phase 2 实现：$name.cpp", source.exists())
            assertContains("CMakeLists.txt", "momui/$name.cpp", cmake)
        }
        for (needle in listOf(
            "class SearchFieldView : public uiui::View", "setDebounceInterval", "setScopes",
            "setLoading(bool loading)", "setError(std::string message)", "setOnResultSelected",
            "rebuildScopes", "advanceAnimations"
        )) {
            assertContains("SearchFieldView.h", needle, momui("SearchFieldView.h").readText())
        }
        for (needle in listOf("uiui::Timer::create", "weak_from_this()", "debounceTimer_->invalidate()")) {
            assertContains("SearchFieldView.cpp", needle, momui("SearchFieldView.cpp").readText())
        }
        for (needle in listOf(
            "class SelectListPanel : public uiui::View", "setMultiSelect", "setSearchable",
            "setEmptyText", "showInView(", "selectedIndexes", "applyFilter"
        )) {
            assertContains("SelectListPanel.h", needle, momui("SelectListPanel.h").readText())
        }
        for (needle in listOf(
            "class SelectButton : public uiui::Button", "setSelectedIndex", "setOnSelectionChanged",
            "showPanel()", "dismissPanel()", "updateTitle"
        )) {
            assertContains("SelectButton.h", needle, momui("SelectButton.h").readText())
        }
        for (needle in listOf(
            "class SlideToConfirmView : public uiui::Control", "setThreshold", "setOnConfirm",
            "complete(bool success)", "beginTracking", "continueTracking", "endTracking", "cancelTracking"
        )) {
            assertContains("SlideToConfirmView.h", needle, momui("SlideToConfirmView.h").readText())
        }
        for (needle in listOf("weak_from_this()", "SpringTolerance::precise", "advanceAnimations")) {
            assertContains("SlideToConfirmView.cpp", needle, momui("SlideToConfirmView.cpp").readText())
        }
        for (needle in listOf(
            "class ActionButtonView : public uiui::Control", "using Completion = std::function<void(bool)>",
            "setOnAction", "setOnStateChanged", "setIconFlow", "setAutoResetOnSuccess", "trigger()"
        )) {
            assertContains("ActionButtonView.h", needle, momui("ActionButtonView.h").readText())
        }
        for (needle in listOf("uiui::ActivityIndicatorView", "droplet_", "weak_from_this()")) {
            assertContains("ActionButtonView.cpp", needle, momui("ActionButtonView.cpp").readText())
        }
        for (needle in listOf("#include \"DropletMorph.h\"", "DropletMorph droplet_")) {
            assertContains("ActionButtonView.h", needle, momui("ActionButtonView.h").readText())
        }
        for (needle in listOf(
            "explicit AccordionView(", "setExpanded(bool expanded, bool animated = true)", "setCollapsible",
            "sizeThatFits", "uiui::SpringState expansion_"
        )) {
            assertContains("AccordionView.h", needle, momui("AccordionView.h").readText())
        }
        for (needle in listOf("setDate(int year", "setTime(int hour", "isoValue()", "setMinValue",
            "setMinuteStep", "setHourCycle", "setYearRange")) {
            assertContains("DateReelView.h", needle, momui("DateReelView.h").readText())
        }
        for (needle in listOf("class DateReelView : public uiui::View", "setOnValueChanged")) {
            assertContains("DateReelView.h", needle, momui("DateReelView.h").readText())
        }
        for (needle in listOf(
            "class CounterView : public uiui::Control", "setRange", "setStep", "setFormatter",
            "setDecimals", "setUseGrouping", "displayText", "sizeThatFits"
        )) {
            assertContains("CounterView.h", needle, momui("CounterView.h").readText())
        }
        for (needle in listOf(
            "class CarouselView : public uiui::View", "uiui::ScrollViewDelegate", "setPages",
            "setLooping", "setAutoPlayInterval", "scrollViewWillBeginDragging", "startAutoPlay"
        )) {
            assertContains("CarouselView.h", needle, momui("CarouselView.h").readText())
        }
        for (needle in listOf("uiui::Timer::create", "weak_from_this()", "scheduleAutoPlayTimer")) {
            assertContains("CarouselView.cpp", needle, momui("CarouselView.cpp").readText())
        }
        for (needle in listOf(
            "class GlassDialogController : public uiui::ViewController", "static std::shared_ptr<GlassDialogController> create",
            "addAction(std::string title", "setContentView", "setTextFieldPlaceholder",
            "setDismissOnBackdrop", "loadView", "dismissDialog"
        )) {
            assertContains("GlassDialogController.h", needle, momui("GlassDialogController.h").readText())
        }
        for (needle in listOf("class MenuPresentationAnimator final", "setAnchorRect", "setStaggerInterval",
            "animateTransition", "startInteractiveTransition", "updateInteractiveProgress", "cancelInteractive")) {
            assertContains("MenuPresentationAnimator.h", needle, momui("MenuPresentationAnimator.h").readText())
        }
        for (needle in listOf(
            "class GlassCardView : public uiui::View", "Material material", "setTint", "setCornerRadius",
            "setInteractive", "setAdaptive", "traitCollectionDidChange", "uiui::VisualEffectView"
        )) {
            assertContains("GlassCardView.h", needle, momui("GlassCardView.h").readText())
        }
        for (needle in listOf(
            "class BadgeView : public uiui::View", "setTone", "setFlowText", "bool flowText() const", "tone_"
        )) {
            assertContains("BadgeView.h", needle, momui("BadgeView.h").readText())
        }
        for (needle in listOf("flowText_", "phase_", "advanceAnimations")) {
            assertContains("BadgeView.cpp", needle, momui("BadgeView.cpp").readText())
        }
    }

    @Test
    fun phase3GlassOpticsEnvironmentAndMotionLayerCoverPlan() {
        val opticsH = momui("GlassOptics.h").readText()
        val opticsCpp = momui("GlassOptics.cpp").readText()
        for (needle in listOf(
            "struct GlassOptics", "refraction", "bevelWidthRatio", "cornerRadius", "dispersion",
            "blurCenter", "blurEdge", "rimIntensity", "topReflection", "innerShading", "causticStrength",
            "shadowOpacity", "shadowSoftness", "shadowOffsetY", "static GlassOptics regular()",
            "static GlassOptics clear()", "static GlassOptics pressed()", "static GlassOptics pressedClear()",
            "static GlassOptics frosted()", "scaledRefraction", "scaledBevelWidth", "scaledShadowSoftness",
            "scaledShadowOffset", "usesDispersion"
        )) {
            assertContains("GlassOptics.h", needle, opticsH)
        }
        for (needle in listOf(
            "optics.refraction = 37.0", "optics.bevelWidthRatio = 0.62", "optics.dispersion = 0.12",
            "optics.blurCenter = 0.35", "optics.blurEdge = 2.2", "optics.rimIntensity = 0.55",
            "optics.topReflection = 0.3", "optics.innerShading = 0.1", "optics.causticStrength = 0.08",
            "optics.shadowOpacity = 0.12", "optics.shadowSoftness = 34.0", "optics.shadowOffsetY = 22.0"
        )) {
            assertContains("GlassOptics.cpp", needle, opticsCpp)
        }
        val envH = momui("GlassEnvironment.h").readText()
        val envCpp = momui("GlassEnvironment.cpp").readText()
        for (needle in listOf(
            "class GlassEnvironment", "static GlassEnvironment &shared()", "kMinimumRecomputeInterval = 0.2",
            "submitAmbientSample", "setScrollActive", "setAnimationActive", "setReduceMotion",
            "setReduceTransparency", "effectiveOptics()", "addObserver"
        )) {
            assertContains("GlassEnvironment.h", needle, envH)
        }
        for (needle in listOf("kMinimumRecomputeInterval", "scrollActive_", "animationActive_", "generation_")) {
            assertContains("GlassEnvironment.cpp", needle, envCpp)
        }
        for (needle in listOf("class GlassPressEffect", "kPressedScale = 0.965", "kRestScale = 1.0",
            "motion::press()", "void setPressed", "void reset()")) {
            assertContains("GlassPressEffect.h", needle, momui("GlassPressEffect.h").readText())
        }
        for (needle in listOf("kPressedScale", "scale_.setTarget", "SpringTolerance::precise")) {
            assertContains("GlassPressEffect.cpp", needle, momui("GlassPressEffect.cpp").readText())
        }
        for (needle in listOf("class GlassPullStretch", "kRubberBandCoefficient", "kMaxStretch = 0.16",
            "void setPull", "void release", "motion::drag()")) {
            assertContains("GlassPullStretch.h", needle, momui("GlassPullStretch.h").readText())
        }
        for (needle in listOf("class DropletMorph", "setGeometry", "setProgress", "setMerged",
            "std::shared_ptr<ipr::SDFLayer> layer()", "motion::slide()")) {
            assertContains("DropletMorph.h", needle, momui("DropletMorph.h").readText())
        }
        for (needle in listOf("SDFElementLayer", "progress_.setTarget", "setSmoothness")) {
            assertContains("DropletMorph.cpp", needle, momui("DropletMorph.cpp").readText())
        }
        for (needle in listOf("class GlassTextSwap : public uiui::View", "setText(const std::string &text, bool animated",
            "uiui::SpringState progress_", "motion::hoverY()")) {
            assertContains("GlassTextSwap.h", needle, momui("GlassTextSwap.h").readText())
        }
        for (needle in listOf("reduceMotion()", "progress_.setTarget", "SpringTolerance::precise")) {
            assertContains("GlassTextSwap.cpp", needle, momui("GlassTextSwap.cpp").readText())
        }
        for (needle in listOf("class GlassRevealView : public uiui::View", "setContentView",
            "setRevealProgress", "setRevealed", "motion::hoverY()")) {
            assertContains("GlassRevealView.h", needle, momui("GlassRevealView.h").readText())
        }
        for (needle in listOf("reduceMotion()", "applyReveal")) {
            assertContains("GlassRevealView.cpp", needle, momui("GlassRevealView.cpp").readText())
        }
        for (needle in listOf("enum class SweepDirection", "class SweepTransitionAnimator final",
            "kDefaultDuration = 0.48", "kDefaultBandFraction = 0.72", "startInteractiveTransition",
            "updateInteractiveProgress", "cancelInteractive")) {
            assertContains("SweepTransitionAnimator.h", needle, momui("SweepTransitionAnimator.h").readText())
        }
        for (needle in listOf("reduceMotion()", "teardownBand", "applyProgress")) {
            assertContains("SweepTransitionAnimator.cpp", needle, momui("SweepTransitionAnimator.cpp").readText())
        }
        for (needle in listOf("class ZoomTransitionController final", "setSourceView", "setSourceFrame",
            "setSourceCornerRadius", "kDefaultDuration = 0.42", "kDefaultCornerRadius = 22.0",
            "startInteractiveTransition", "updateInteractiveProgress")) {
            assertContains("ZoomTransitionController.h", needle, momui("ZoomTransitionController.h").readText())
        }
        for (needle in listOf("reduceMotion()", "applyProgress", "interactiveProgress_")) {
            assertContains("ZoomTransitionController.cpp", needle, momui("ZoomTransitionController.cpp").readText())
        }
    }

    @Test
    fun phase4RenderPolicyBudgetAndSchedulerCoverPlan() {
        val h = momui("GlassRenderPolicy.h").readText()
        val cpp = momui("GlassRenderPolicy.cpp").readText()
        for (needle in listOf(
            "struct VisibleGlassResult", "resolveVisibleGlassRect", "double unionArea",
            "void clipRectsTo", "class BackdropGroupBudget", "kDefaultMaxMpx = 8.0",
            "kDefaultScreenMultiple = 2.0", "class NestedGlassAudit", "isNestedGlassViolation",
            "countViolations", "class DirtyRegionTracker", "coalesce", "struct BlurTextureKey",
            "class BlurTextureCache", "acquire", "invalidateAll", "struct GlassPageBudget",
            "maxBackdropCaptureMpx = 8.0", "maxBackdropCaptures = 10", "maxDrawCalls = 220",
            "maxEncoders = 48", "maxPoolPeakBytes", "maxGlassLayers = 30", "maxLateFrameRatio = 0.01",
            "struct GlassBudgetReport", "class GlassRenderScheduler", "beginScroll", "endScroll",
            "shouldAnimateAmbientBackground", "beginFrame", "appendGlassSubmission", "endFrame",
            "evaluate(const perf::GlassPerfSummary", "evaluateSample(const perf::GlassPerfSample"
        )) {
            assertContains("GlassRenderPolicy.h", needle, h)
        }
        for (needle in listOf(
            "skipped = true", "result.visible = true", "GlassPerfSampler.h", "isGlassEffectView",
            "parentGlass", "unionArea", "shouldSplit", "BlurTextureCache::acquire", "evictIfNeeded",
            "setScrollActive", "shouldAnimateAmbientBackground", "frameOpen_", "submissions_",
            "summary.lateFrameRatio", "sample.glassLayerCount"
        )) {
            assertContains("GlassRenderPolicy.cpp", needle, cpp)
        }
        for (needle in listOf("struct GlassPerfSummary", "struct GlassPerfSample", "lateFrameRatio", "avgGlassLayers")) {
            val haystack = momui("GlassPerfMonitor.h").readText()
            assertContains("GlassPerfMonitor.h", needle, haystack)
        }
    }

    @Test
    fun newComponentsAvoidLegacyAnimationPathsAndUseOfficialMaterials() {
        val names = listOf(
            "SearchFieldView", "SelectButton", "SelectListPanel", "SlideToConfirmView", "ActionButtonView",
            "AccordionView", "DateReelView", "CounterView", "CarouselView", "GlassDialogController",
            "MenuPresentationAnimator", "GlassOptics", "GlassEnvironment", "GlassPressEffect", "GlassPullStretch",
            "DropletMorph", "GlassTextSwap", "GlassRevealView", "SweepTransitionAnimator", "ZoomTransitionController",
            "GlassCardView", "BadgeView", "GlassRenderPolicy"
        )
        for (name in names) {
            val text = momui("$name.h").readText() + "\n" + momui("$name.cpp").readText()
            for (forbidden in listOf("AnimationCurve", "evaluateCubicBezier", "ViewAnimation::progress", "CABasicAnimation"))
                assertFalse("$name 不应再使用旧动画路径：$forbidden", text.contains(forbidden))
            for (forbidden in listOf("new uiui::View", "new uiui::Control", "new uiui::VisualEffectView"))
                assertFalse("$name 不应使用裸 new 创建视图：$forbidden", text.contains(forbidden))
        }
        val card = momui("GlassCardView.cpp").readText()
        for (needle in listOf("uiui::GlassEffectStyle::Regular", "uiui::GlassEffectStyle::Clear",
            "material_ == Material::Frosted", "makeGlassSurface", "setGlassTintAmountOverride",
            "uiui::TraitCollection", "dynamic_pointer_cast<uiui::GlassEffect>")) {
            assertContains("GlassCardView.cpp", needle, card)
        }
        val dialog = momui("GlassDialogController.cpp").readText()
        for (needle in listOf("makeGlassSurface", "PresentationStyle::OverFullScreen", "uiui::TextInputView")) {
            assertContains("GlassDialogController.cpp", needle, dialog)
        }
    }

    @Test
    fun round74DocumentationAndGatesDisclosed() {
        val doc = rootFile("docs/ROUND74_UIUI_PHASE2_3_4.md").readText()
        for (needle in listOf(
            "第七十四轮", "Phase 2", "Phase 3", "Phase 4", "SearchFieldView", "SlideToConfirmView",
            "ActionButtonView", "AccordionView", "DateReelView", "CounterView", "CarouselView",
            "GlassDialogController", "MenuPresentationAnimator", "GlassCardView", "BadgeView",
            "GlassOptics", "GlassEnvironment", "GlassPressEffect", "GlassPullStretch", "DropletMorph",
            "GlassTextSwap", "GlassRevealView", "SweepTransitionAnimator", "ZoomTransitionController",
            "GlassRenderPolicy", "BH89", "真机未验收", "未新增运行期演示页", "KitGallery"
        )) {
            assertContains("ROUND74 文档", needle, doc)
        }
        val gatesDoc = rootFile("docs/GATES.md").readText()
        assertContains("GATES.md", "BH89", gatesDoc)
        assertContains("GATES.md", "round74_uiui_phase2_3_4_contract", gatesDoc)
        val report = rootFile("docs/BUILD_REPORT.md").readText()
        for (needle in listOf("第七十四轮", "BH89", "真机未验收")) {
            assertContains("BUILD_REPORT.md", needle, report)
        }
        val agents = rootFile("AGENTS.md").readText()
        assertContains("AGENTS.md", "第七十四轮", agents)
        val gatePy = rootFile("tools/gates/run_gates.py").readText()
        for (needle in listOf(
            "def scan_round74(", "def gate_round74(", "(\"BH89\", \"round74_uiui_phase2_3_4_contract\", gate_round74)",
            "com.hzs.mo.ui.UiUiArchitectureRound74Test\": 6"
        )) {
            assertContains("run_gates.py", needle, gatePy)
        }
        for (needle in listOf("真机未验收", "静态契约", "native 编译")) {
            assertContains("ROUND74 文档", needle, doc)
        }
    }

    @Test
    fun updateManifestsHoldSingleRoundConciseNotesAndNoVersionRoll() {
        val root = projectRoot()
        val manifests = listOf(
            File(root, "UiUiShellUpdate.json"),
            File(root, "UiUiShell/docs/UiUiShellUpdate.json"),
            File(root, "dist/UiUiShellUpdate.json")
        )
        val contents = manifests.map { file ->
            assertTrue("缺少更新清单：${file.path}", file.exists())
            file.readText()
        }
        for (content in contents) {
            assertTrue("三份更新清单必须一致", content == contents.first())
            assertContains("更新清单", "\"version\": \"0.4.4\"", content)
            assertContains("更新清单", "\"build\": 8", content)
        }
        val notes = Regex("\"notes\"\\s*:\\s*\"([^\"]*)\"").find(contents.first())?.groupValues?.get(1) ?: ""
        assertTrue("更新说明必须以 1. 开头", notes.startsWith("1. "))
        for (seq in listOf("2. ", "3. ")) assertContains("更新说明", seq, notes)
        assertFalse("更新说明不应换行累计", notes.contains("\n"))
        for (internal in listOf(
            "门禁", "用例", "根因", "日志", "真机", "BH89", "GlassOptics", "GlassRenderPolicy",
            "SearchFieldView", "SlideToConfirmView", "GlassDialogController"
        )) {
            assertFalse("更新说明不应暴露内部信息：$internal", notes.contains(internal))
        }
        val gradle = rootFile("app/build.gradle.kts").readText()
        assertContains("build.gradle.kts", "versionCode = 8", gradle)
        assertContains("build.gradle.kts", "versionName = \"0.4.4\"", gradle)
    }
}
