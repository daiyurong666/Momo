package com.hzs.mo.ui

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * 第七十七轮静态契约单测（融合升级后的 UiUi 全面排查）：
 *  - 设置页分段控件使用 UiUi 原生 SegmentedControl 液态透镜（LiquidLens + 内容捕获/Portal + 原生弹簧）；
 *  - Sheet 统一 iOS 自适应宽度并从底部弹簧升起；
 *  - 主业务搜索栏统一为 momui::SearchBarView；
 *  - 页面切换/进入/返回统一弹簧过渡；
 *  - 底栏移除缩放 transform，交叉淡入淡出不被布局中途截断；
 *  - 文档与门禁登记。
 * 真机视觉/手势/性能验收项不在本单测范围，文档中显式标注未验收。
 */
class UiUiArchitectureRound77Test {

    private fun projectRoot(): File {
        val candidates = listOf("../..", "..", ".")
        for (candidate in candidates) {
            val dir = File(candidate)
            if (File(dir, "UiUiShell").exists() || File(dir, "UiUi").exists()) return dir
        }
        return File(candidates.last())
    }

    private fun rootFile(relative: String): File = File(projectRoot(), "UiUiShell/$relative")
    private fun cpp(name: String): String = File(projectRoot(), "UiUiShell/app/src/main/cpp/$name").readText()
    private fun momui(name: String): String = cpp("momui/$name")

    private fun assertContains(scope: String, needle: String, text: String) {
        assertTrue("$scope 缺少：$needle", text.contains(needle))
    }

    @Test
    fun round77SourcesAreRegisteredInCmakeAndExist() {
        val cmake = cpp("CMakeLists.txt")
        assertContains("CMakeLists.txt", "momui/SearchBarView.cpp", cmake)
        for (header in listOf("PageTransition.h", "SheetPresentationKit.h", "SearchBarView.h")) {
            assertTrue("缺少头文件：$header", File(projectRoot(), "UiUiShell/app/src/main/cpp/momui/$header").exists())
        }
        assertTrue("缺少源文件：SearchBarView.cpp",
            File(projectRoot(), "UiUiShell/app/src/main/cpp/momui/SearchBarView.cpp").exists())
    }

    @Test
    fun settingsSegmentedControlRestoresLiquidGlassInteraction() {
        val settings = cpp("SettingsPageView.cpp")
        for (needle in listOf(
            "class SettingsSegmentedControl final : public uiui::SegmentedControl",
            "#include \"UiUi/Views/SegmentedControl/SegmentedControl.h\"",
            "uiui::Segment", "uiui::SegmentedControl::setSegments(std::move(segments))",
            "uiui::ControlEvent::ValueChanged", "setOnChange(std::function<void(size_t)> onChange)",
            "selectedSegmentIndex() const"
        )) {
            assertContains("SettingsPageView.cpp", needle, settings)
        }
        for (forbidden in listOf("class SettingsSegmentedControl final : public View",
            "indicatorTint_", "pressScale_.setSpring", "SegmentPanRecognizer",
            "installPanRecognizer()")) {
            assertFalse("SettingsPageView.cpp 不应保留旧普通视图规避：$forbidden", settings.contains(forbidden))
        }
        assertTrue("设置页仍应保持 5 处分段控件创建点",
            Regex("std::make_shared<SettingsSegmentedControl>\\(\\)").findAll(settings).count() == 5)
    }

    @Test
    fun sheetsUseAdaptiveGeometryAndPresentFromBottom() {
        val kit = momui("SheetPresentationKit.h")
        for (needle in listOf("struct SheetGeometry", "adaptiveSheetGeometry(", "width >= 600.0",
            "availableWidth - 50.0", "cornerMask = uiui::CornerMask::Top",
            "cornerMask = uiui::CornerMask::All", "height - panelHeight")) {
            assertContains("SheetPresentationKit.h", needle, kit)
        }
        val drag = cpp("SpringSheetDrag.h")
        for (needle in listOf("void presentFrom(", "y_.setTarget(target.origin.y)",
            "height_.setTarget(target.size.height)", "initial.origin.y", "dismissAnimated(")) {
            assertContains("SpringSheetDrag.h", needle, drag)
        }
        val settings = cpp("SettingsPageView.cpp")
        for (needle in listOf("momui::adaptiveSheetGeometry(", "sheetDrag->presentFrom(initial, target)",
            "sheetPresenting_", "sheetClosing_", "dismissAnimated(0.0)")) {
            assertContains("SettingsPageView.cpp", needle, settings)
        }
        val discover = cpp("DiscoverSubscriptionPages.cpp")
        for (needle in listOf("adaptiveSheetGeometry(", "presentFrom(initialFrame, resting)",
            "oneSheetPresented", "importPresented", "cookiePanelPresented")) {
            assertContains("DiscoverSubscriptionPages.cpp", needle, discover)
        }
        val flash = cpp("FlashRecognitionOverlay.cpp")
        for (needle in listOf("adaptiveSheetGeometry(", "sheetDrag_->presentFrom(initialFrame, resting)",
            "sheetPresented_")) {
            assertContains("FlashRecognitionOverlay.cpp", needle, flash)
        }
    }

    @Test
    fun allBusinessSearchBarsUseLatestSearchBarView() {
        assertTrue("SearchBarView 源文件存在", File(projectRoot(),
            "UiUiShell/app/src/main/cpp/momui/SearchBarView.cpp").exists())
        val bar = momui("SearchBarView.h") + momui("SearchBarView.cpp")
        for (needle in listOf("class SearchBarView final : public uiui::View",
            "makeGlassSurface(uiui::GlassEffectStyle::Regular", "setPlaceholder",
            "setOnActivate", "setOnClear", "clearHit_->setHidden(!showsClear_ || empty)")) {
            assertContains("SearchBarView", needle, bar)
        }
        val discover = cpp("DiscoverSubscriptionPages.cpp")
        assertContains("Discover", "std::make_shared<momui::SearchBarView>()", discover)
        for (legacy in listOf("rememberSearchField", "sourceSearchLabel")) {
            assertFalse("Discover 仍残留旧搜索栏：$legacy", discover.contains(legacy))
        }
        val flash = cpp("FlashRecognitionOverlay.cpp")
        assertContains("FlashRecognitionOverlay.cpp", "std::make_shared<momui::SearchBarView>()", flash)
        for (legacy in listOf("searchInputLabel_", "searchInputClear_", "searchInputBarWidth_")) {
            assertFalse("Flash 仍残留旧搜索栏：$legacy", flash.contains(legacy))
        }
    }

    @Test
    fun pageTransitionsAndTabBarUseSpringWithoutScale() {
        val transition = momui("PageTransition.h")
        for (needle in listOf("pageSpringOptions()", "AnimationOptions(1, false, false, false, true)",
            "animatePageIn(", "animatePageOut(", "View::animateSpring", "setAlpha(initialAlpha)")) {
            assertContains("PageTransition.h", needle, transition)
        }
        val root = cpp("ShellRootViewController.cpp")
        for (needle in listOf("attachOnlySelectedPage(previousIndex, animated)",
            "momui::animatePageIn(incoming, 0.0)", "momui::animatePageOut(outgoing,",
            "barCrossfading_", "kCollapseDuration", "kExpandDuration", "applySelectedTab(index, /*animated=*/true)")) {
            assertContains("ShellRootViewController.cpp", needle, root)
        }
        for (forbidden in listOf("kCollapsedScale", "kCompactEntranceScale", "bottomAnchoredScale")) {
            assertFalse("底栏仍残留缩放逻辑：$forbidden", root.contains(forbidden))
        }
        val settings = cpp("SettingsPageView.cpp")
        for (needle in listOf("pendingPageAnimation_", "momui::animatePageIn(pageContent, 0.0)", "popPage()")) {
            assertContains("SettingsPageView.cpp", needle, settings)
        }
        val discover = cpp("DiscoverSubscriptionPages.cpp")
        assertContains("DiscoverSubscriptionPages.cpp", "lastRenderedStage", discover)
        assertContains("DiscoverSubscriptionPages.cpp", "momui::animatePageIn(content, 0.0)", discover)
        val flash = cpp("FlashRecognitionOverlay.cpp")
        for (needle in listOf("searchPresented_", "detailPresented_", "momui::animatePageIn(root, 0.0)")) {
            assertContains("FlashRecognitionOverlay.cpp", needle, flash)
        }
    }

    @Test
    fun docsAndGatesRegisterRound77WithDeviceBoundary() {
        val doc = rootFile("docs/ROUND77_UIUI_FUSED_POLISH.md")
        assertTrue("缺少 Round77 文档", doc.exists())
        val text = doc.readText()
        for (needle in listOf("第七十七轮", "液态玻璃", "分段控件", "自适应 Sheet", "底部升起",
            "搜索栏", "页面过渡", "底栏", "真机未验收", "无真机", "BH92")) {
            assertContains("ROUND77_UIUI_FUSED_POLISH.md", needle, text)
        }
        val gates = rootFile("docs/GATES.md").readText()
        assertContains("GATES.md", "BH92", gates)
    }

    @Test
    fun sheetBackdropAlphaTracksDragProgress() {
        val drag = cpp("SpringSheetDrag.h")
        for (needle in listOf(
            "using DismissProgressHandler = std::function<void(double progress)>;",
            "DismissProgressHandler onDismissProgress;",
            "void reportProgress(double progress, bool force = false)",
            "reportProgress(0.0, true);",
            "reportProgress(offset / std::max(options_.dismissDistance, 1.0));",
            "settleStartProgress_ = std::clamp(lastProgress_, 0.0, 1.0);",
            "reportProgress(settleStartProgress_ + (1.0 - settleStartProgress_) * traveled);",
            "reportProgress(settleStartProgress_ * remainingRatio);",
            "reportProgress(closing_ ? 1.0 : 0.0, true);"
        )) {
            assertContains("SpringSheetDrag.h", needle, drag)
        }
        val settings = cpp("SettingsPageView.cpp")
        for (needle in listOf(
            "options.onDismissProgress = [this](double progress)",
            "sheetDim->setAlpha(static_cast<float>(std::max(0.0, 1.0 - std::clamp(progress, 0.0, 1.0))));",
            "不再单独跑 0.22s 遮罩动画"
        )) {
            assertContains("SettingsPageView.cpp", needle, settings)
        }
        assertFalse("SettingsPageView 仍保留独立 0.22s 遮罩动画",
            settings.contains("0.22, 0.0, 0.0, 0.0, uiui::AnimationOptions(1, false, false, false, true),"))
        val discover = cpp("DiscoverSubscriptionPages.cpp")
        for (needle in listOf(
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
            "attachTap(dim, [this]() { dismissCookiePanelAnimated(); });"
        )) {
            assertContains("DiscoverSubscriptionPages.cpp", needle, discover)
        }
        assertFalse("DiscoverSubscriptionPages 仍保留独立 0.22s 遮罩动画",
            discover.contains("0.22, 0.0, 0.0, 0.0, uiui::AnimationOptions(1, false, false, false, true),"))
        assertTrue("DiscoverSubscriptionPages 手动下滑关闭仍二次触发 closeOneSheet",
            discover.split("deferOnOwner(*owner, [this]() { closeOneSheet(); });").size - 1 <= 2)
        assertContains("DiscoverSubscriptionPages.cpp", "手动下滑与按钮关闭都在面板完全滑出后清理", discover)
        val flash = cpp("FlashRecognitionOverlay.cpp")
        for (needle in listOf(
            "std::shared_ptr<View> sheetDim_;",
            "void dismissSheetAnimated()",
            "sheetDrag_->dismissAnimated(0.0);",
            "options.onDismissProgress = [this](double progress)",
            "sheetDim_->setAlpha(static_cast<float>(std::max(0.0, 1.0 - std::clamp(progress, 0.0, 1.0))));",
            "attachTap(dim, [this]() { dismissSheetAnimated(); });"
        )) {
            assertContains("FlashRecognitionOverlay.cpp", needle, flash)
        }
    }
}
