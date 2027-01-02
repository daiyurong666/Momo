package com.hzs.mo.ui

import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * 第七十六轮静态契约单测（LiquidDroid 九项对标增强）：
 *  - 玻璃核心/样式/主题背板：尺寸分层配方、接触光、GlassSettings、GlassBackdropHost；
 *  - 取色与日期时间：ColorWellView / ColorPickerView / CalendarView / MonthYearPickerView / DurationPickerView；
 *  - 文字编辑与搜索：SearchTokenView / FloatingSearchView；
 *  - 列表导航与页面骨架：GlassToolbarView / GlassScaffoldView / GlassListPageView / GlassDockView / GlassTabHost /
 *    PullToRefreshView / SwipeRowView；
 *  - GlassPressEffect 接入接触光；组件演示页已接入新一轮组件。
 * 真机视觉/手势验收项不在本单测范围，文档中显式标注未验收。
 */
class UiUiArchitectureRound76Test {

    private fun projectRoot(): File {
        val candidates = listOf("../..", "..", ".")
        for (candidate in candidates) {
            val dir = File(candidate)
            if (File(dir, "UiUiShell").exists() || File(dir, "UiUi").exists()) return dir
        }
        return File(candidates.last())
    }

    private fun rootFile(relative: String): File = File(projectRoot(), "UiUiShell/$relative")
    private fun momui(name: String): String = momuiSource(name).readText()

    private fun momuiSource(name: String): File = File(projectRoot(), "UiUiShell/app/src/main/cpp/momui/$name")

    private fun assertContains(scope: String, needle: String, text: String) {
        assertTrue("$scope 缺少：$needle", text.contains(needle))
    }

    @Test
    fun round76SourcesAreRegisteredInCmakeAndExist() {
        val cmake = rootFile("app/src/main/cpp/CMakeLists.txt").readText()
        for (file in listOf(
            "momui/GlassRecipeKit.cpp", "momui/ColorPickerView.cpp", "momui/CalendarView.cpp",
            "momui/DateTimeExtra.cpp", "momui/SearchTokenView.cpp", "momui/GlassPageSkeleton.cpp",
            "momui/ListInteractionViews.cpp"
        )) {
            assertContains("CMakeLists.txt", file, cmake)
            assertTrue("缺少源文件：$file", momuiSource(file.removePrefix("momui/")).exists())
        }
        for (header in listOf(
            "GlassRecipeKit.h", "ColorPickerView.h", "CalendarView.h", "DateTimeExtra.h",
            "SearchTokenView.h", "GlassPageSkeleton.h", "ListInteractionViews.h"
        )) {
            assertTrue("缺少头文件：$header", momuiSource(header).exists())
        }
    }

    @Test
    fun glassCoreStyleThemeAndMotionAreUpgraded() {
        val recipe = momui("GlassRecipeKit.h") + momui("GlassRecipeKit.cpp")
        for (needle in listOf(
            "enum class GlassSizeTier { Small, Medium, Large, ClearLarge }",
            "struct GlassSizeRecipe", "glassSizeRecipe(GlassSizeTier tier)", "makeTieredGlassSurface",
            "class GlassContactLight", "setRiseFrequency", "setDecayFrequency",
            "class GlassSettings", "setHapticsEnabled", "setDiffusion", "setReducedTransparency",
            "class GlassBackdropHost", "submitAmbientSample", "setAmbientSource"
        )) {
            assertContains("GlassRecipeKit", needle, recipe)
        }
        for (tier in listOf("GlassSizeTier::Small", "GlassSizeTier::Medium", "GlassSizeTier::Large",
            "GlassSizeTier::ClearLarge")) {
            assertContains("GlassRecipeKit.cpp", tier, recipe)
        }
        assertContains("GlassRecipeKit.cpp", "setOpticOverride(overrideValue)", recipe)
        val press = momui("GlassPressEffect.h") + momui("GlassPressEffect.cpp")
        for (needle in listOf("GlassContactLight contactLight_", "contactLight_.setActive(pressed_)",
            "contactLight_.advance(deltaTime)", "contactIntensity()", "contactLight_.isRunning()")) {
            assertContains("GlassPressEffect", needle, press)
        }
    }

    @Test
    fun colorPickerCalendarAndDurationControlsExist() {
        val color = momui("ColorPickerView.h") + momui("ColorPickerView.cpp")
        for (needle in listOf(
            "class ColorPickerPad : public uiui::Control", "class ColorWellView : public uiui::Button",
            "class ColorPickerView : public uiui::View", "GradientLayer", "whiteGradient_", "blackGradient_",
            "setHSV", "rgbToHsv", "hsvToColor", "hexString()", "setOnColorChanged"
        )) {
            assertContains("ColorPickerView", needle, color)
        }
        val calendar = momui("CalendarView.h") + momui("CalendarView.cpp")
        for (needle in listOf(
            "class CalendarView : public uiui::View", "std::array<std::shared_ptr<uiui::Button>, 42>",
            "firstWeekdayOffset", "daysInMonth", "setMinDate", "setMaxDate", "goToMonth", "setOnDateSelected",
            "isSelectable", "refreshDayButtons"
        )) {
            assertContains("CalendarView", needle, calendar)
        }
        val dateTime = momui("DateTimeExtra.h") + momui("DateTimeExtra.cpp")
        for (needle in listOf(
            "class MonthYearPickerView", "class DurationPickerView",
            "enum class Mode { Countdown, Timer }", "setDurationSeconds", "durationSeconds()",
            "numberOfComponents", "titleForRow", "didSelectRow", "syncPickerSelection"
        )) {
            assertContains("DateTimeExtra", needle, dateTime)
        }
    }

    @Test
    fun searchEditingListNavigationAndPageSkeletonExist() {
        val search = momui("SearchTokenView.h") + momui("SearchTokenView.cpp")
        for (needle in listOf(
            "class SearchTokenView : public uiui::View", "addToken", "removeTokenAt", "clearTokens",
            "containsToken", "setOnTokensChanged", "class FloatingSearchView : public uiui::View",
            "setExpanded", "searchField()", "setOnExpandChanged"
        )) {
            assertContains("SearchTokenView", needle, search)
        }
        val skeleton = momui("GlassPageSkeleton.h") + momui("GlassPageSkeleton.cpp")
        for (needle in listOf(
            "class GlassToolbarView", "class GlassScaffoldView", "class GlassListPageView",
            "class GlassDockView", "class GlassTabHost", "struct GlassDockItem",
            "setLeadingTitle", "setTrailingTitle", "setToolbar", "setBottomBar",
            "setItems", "setSelectedIndex", "setTabs", "selectTab", "sizeThatFits"
        )) {
            assertContains("GlassPageSkeleton", needle, skeleton)
        }
        val list = momui("ListInteractionViews.h") + momui("ListInteractionViews.cpp")
        for (needle in listOf(
            "class PullToRefreshView : public uiui::View", "PanGestureRecognizer", "beginRefreshing",
            "endRefreshing", "isRefreshing", "setOnRefresh", "struct SwipeAction",
            "class SwipeRowView : public uiui::View", "setRevealed", "revealOffset", "setOnRevealChanged",
            "translationInView", "velocityInView"
        )) {
            assertContains("ListInteractionViews", needle, list)
        }
    }

    @Test
    fun showcaseAndDocsRegisterRound76WithDeviceBoundary() {
        val showcase = momui("ComponentShowcaseView.cpp")
        for (include in listOf(
            "ColorPickerView.h", "CalendarView.h", "DateTimeExtra.h", "SearchTokenView.h",
            "GlassPageSkeleton.h", "ListInteractionViews.h", "GlassRecipeKit.h"
        )) {
            assertContains("ComponentShowcaseView.cpp", "#include \"$include\"", showcase)
        }
        for (section in listOf("ColorPickerView ·", "CalendarView ·", "SearchTokenView ·",
            "FloatingSearchView ·", "MonthYearPickerView ·", "DurationPickerView ·",
            "GlassDockView ·", "GlassListPageView ·")) {
            assertContains("ComponentShowcaseView.cpp", section, showcase)
        }
        val doc = rootFile("docs/ROUND76_LIQUIDDROID_UPGRADE.md")
        assertTrue("缺少 Round76 文档", doc.exists())
        val text = doc.readText()
        for (needle in listOf("第七十六轮", "玻璃效果核心", "玻璃样式", "全局主题与背板", "取色与日期时间",
            "文字编辑", "列表与导航", "页面骨架", "玻璃动效", "真机未验收", "BH91")) {
            assertContains("ROUND76_LIQUIDDROID_UPGRADE.md", needle, text)
        }
        val gates = rootFile("docs/GATES.md").readText()
        assertContains("GATES.md", "BH91", gates)
    }
}
