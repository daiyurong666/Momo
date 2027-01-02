cmake_minimum_required(VERSION 3.22)
project(UiUiShell LANGUAGES CXX)

# UiUi 源码目录：默认取本工程同级的 UiUi 仓库，可通过 -DUIUI_ROOT_DIR=<path> 覆盖。
if(NOT DEFINED UIUI_ROOT_DIR)
    set(UIUI_ROOT_DIR "${CMAKE_CURRENT_LIST_DIR}/../../../../../UiUi")
endif()
get_filename_component(UIUI_ROOT_DIR "${UIUI_ROOT_DIR}" ABSOLUTE)
if(NOT EXISTS "${UIUI_ROOT_DIR}/CMakeLists.txt")
    message(FATAL_ERROR "UiUi source not found at ${UIUI_ROOT_DIR}. Pass -DUIUI_ROOT_DIR=/path/to/UiUi")
endif()

# 引入 UiUi（内部会用同级 External/IPR 或自动拉取 IPR），其 Android 目标为 UiUi::Android。
# 注意：UiUi 顶层 CMake 在 UIUI_BUILD_ANDROID=ON 时还会定义 KitGalleryAndroid（画廊 + 27MB 资源）；
# 本工程不链接它，并在 app/build.gradle.kts 的 packaging.jniLibs.excludes 里把它挡在 APK 之外。
add_subdirectory("${UIUI_ROOT_DIR}" "${CMAKE_CURRENT_BINARY_DIR}/UiUi")

add_library(UiUiShell SHARED
    UiUiShell.cpp
    ShellRootViewController.cpp
    ShellTabTemplates.cpp
    FlashPageView.cpp
    FlashRecognitionOverlay.cpp
    FlashIcons.cpp
    DiscoverSubscriptionPages.cpp
    SettingsPageView.cpp
    SettingsIcons.cpp
    MOMDynamicBackground.cpp
        StoragePermissionPromptView.cpp
    AsyncImageDecoder.cpp
    momui/AccordionView.cpp
    momui/ActionButtonView.cpp
    momui/BadgeView.cpp
    momui/CalendarView.cpp
    momui/CarouselView.cpp
    momui/ColorPickerView.cpp
    momui/ComponentShowcaseView.cpp
    momui/CounterView.cpp
    momui/DateReelView.cpp
    momui/DateTimeExtra.cpp
    momui/DropletMorph.cpp
    momui/GlassCardView.cpp
    momui/GlassDialogController.cpp
    momui/GlassEnvironment.cpp
    momui/GlassOptics.cpp
    momui/GlassPageSkeleton.cpp
    momui/GlassPressEffect.cpp
    momui/GlassPullStretch.cpp
    momui/GlassRecipeKit.cpp
    momui/GlassRenderPolicy.cpp
    momui/GlassRevealView.cpp
    momui/GlassTextSwap.cpp
    momui/ListInteractionViews.cpp
    momui/MenuPresentationAnimator.cpp
    momui/SearchBarView.cpp
    momui/SearchFieldView.cpp
    momui/SearchTokenView.cpp
    momui/SelectButton.cpp
    momui/SelectListPanel.cpp
    momui/SlideToConfirmView.cpp
    momui/SweepTransitionAnimator.cpp
    momui/ZoomTransitionController.cpp
)
target_include_directories(UiUiShell PRIVATE "${UIUI_ROOT_DIR}")
target_link_libraries(UiUiShell PRIVATE UiUi::Android)
set_target_properties(UiUiShell PROPERTIES
    CXX_EXTENSIONS OFF
    POSITION_INDEPENDENT_CODE ON
)
# Android 15+ 的 16 KB ELF 页对齐要求。
target_link_options(UiUiShell PRIVATE "-Wl,-z,max-page-size=16384")