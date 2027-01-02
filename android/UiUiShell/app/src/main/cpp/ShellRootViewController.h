// ShellRootViewController.h — UiUiShell 的根控制器：媒体库/发现/订阅/设置四个空白滚动页 +
// 快闪页（FlashPageView，MOM 0.12.1 FlashSection 的等价移植）+ Safari 式自缩放底栏。
//
// 结构（自下而上）：
//   root view（systemBackground）
//     ├─ contentHost_：铺满全屏，装 5 个页面（当前选中页可见）
//     │    ├─ index 0/2/3/4：空白 ScrollView（空壳占位页；index 4 为 SettingsPageView）
//     │    └─ index 1：FlashPageView（整屏分页视频流 + 液态玻璃控件，见 FlashPageView.h）
//     ├─ tabBar_：UiUi 官方 `uiui::TabBar`（Liquid Glass platter + LiquidLens 选中透镜 +
//     │            Flex 接触按压形变 + 按住滑动切换手势；items 由 ShellTabTemplates 提供）
//     └─ compactBar_：最小化态的「选中项药丸」——只含当前选中 tab 的 1 项 `uiui::TabBar`
//
// 0.4.3 第四轮（2026-12-26）：按 UiUi KitGallery `TabBarDemoScene` 的标准用法直接使用
// `uiui::TabBar`，不再自定义底栏视图或自绘玻璃。platter 玻璃、按压反馈、选中透镜和滑动
// 切换全部由 UiUi 官方实现承载；`ShellTabTemplates` 只按 `TabBarItem` 约定生成 94×54 模板。
//
// Safari 式自缩放（iOS 26 标签栏的 minimize-on-scroll 语义：
// 向下滚动 → 自动缩小；向上滚动 / 回到顶部 / 点按药丸 → 展开）：
//   - 页面滚动由每页 ScrollView（以及快闪页的整屏分页 ScrollView）的 delegate 回传；
//     按滚动方向累计位移越过阈值后切换状态；
//   - 收起：整条 5 项底栏以 platter 底边为锚点缩到 86% 并淡出，同时「选中项药丸」从 62% 弹到 100%；
//   - 展开：反向弹簧动画；动效均为 UiUi View::animateSpring（弹簧、可中途反向）。
//
// 0.4.3 第八轮（2026-12-26）：UiUi 的 `View::setFrame` 明确要求当前 view 的 transform 必须为单位
// 矩阵（`frame can only be set with an identity transform`）。底栏收起/展开动画会给 TabBar 设置
// 非单位缩放 transform，若布局阶段继续对同一 TabBar 调 `setFrame`，会抛异常并中断整棵视图树的
// layout，导致每帧 frame tick / 触摸分发持续失败（卡顿掉帧、点击无响应、播放器控件无法显示）。
// 因此 `layoutBar` 改为直接设置 bounds 与 center（保留当前 transform），禁止对底栏调用 setFrame。
//
// 状态归属（UDF）：本控制器不保存「当前 tab」这一业务状态——用户点按/滑动底栏时只通过
// TabSelectedCallback 上报下标（→ JNI → Kotlin ShellViewModel → DataStore → StateFlow）；
// 真正的选中态由 Kotlin 侧经 UiUiNative.setSelectedTab → selectTab() 下发回来。
// 快闪页的用户操作同理：只通过 FlashEventCallback 上报事件字符串（→ JNI →
// ShellHostView.onFlashEventFromNative → FlashViewModel），页面内容全部由状态层经
// UiUiNative.setFlashState 下发。

#pragma once

#include "UiUi/Controllers/ViewController.h"

#include <cstddef>
#include <cstdint>
#include <functional>
#include <memory>
#include <string>
#include <vector>

namespace uiui {
class ScrollView;
class ScrollViewDelegate;
class TabBar;
class View;
} // namespace uiui
namespace momui {
class ComponentShowcaseView;
} // namespace momui

class FlashPageView;
class SettingsPageView;
class DiscoverPageView;
class SubscriptionPageView;
class StoragePermissionPromptView;
class MOMDynamicBackground;

class ShellRootViewController final : public uiui::ViewController {
    public:
    static constexpr size_t kTabCount = 5;
    static constexpr size_t kFlashTabIndex = 1;
    static constexpr size_t kDiscoverTabIndex = 2;
    static constexpr size_t kSubscriptionTabIndex = 3;
    static constexpr size_t kSettingsTabIndex = 4;

    // 用户点按/滑动底栏 tab（0..4）时回调；只在用户手势触发时回调，selectTab() 下发不会回调。
    using TabSelectedCallback = std::function<void(size_t)>;
    // 快闪页用户事件（active|i / refresh / mute / favorite / download / recognize / playPause /
    // scrubBegan / scrub|ms / scrubEnded / seek|ms / rotate|landscape|portrait / retry /
    // recognizeClose）。只在用户手势触发时回调。
    using FlashEventCallback = std::function<void(const std::string &)>;
    // 设置页用户事件（set|key|value / taskScan / taskImport / ... / backupExport / ...）。
    using SettingsEventCallback = std::function<void(const std::string &)>;
    using DiscoverEventCallback = std::function<void(const std::string &)>;
    using SubscriptionEventCallback = std::function<void(const std::string &)>;
    // 启动文件夹权限弹窗事件：open（去系统授权）/ later（稍后再说）。
    using StoragePermissionEventCallback = std::function<void(const std::string &)>;

    ShellRootViewController(
        TabSelectedCallback onTabSelected,
        FlashEventCallback onFlashEvent,
        SettingsEventCallback onSettingsEvent = {},
        DiscoverEventCallback onDiscoverEvent = {},
        SubscriptionEventCallback onSubscriptionEvent = {},
        StoragePermissionEventCallback onStoragePermissionEvent = {}
    );
    ~ShellRootViewController() override;

    // 状态层下发当前选中的 tab（切页、同步药丸，不回传 Kotlin，避免回环）。
    void selectTab(size_t index);
    size_t selectedTab() const {
        return selectedIndex_;
    }
    bool isBarMinimized() const {
        return minimized_;
    }

    // 快闪页视图（JNI 层用于下发状态 / 缩略图 / 视频帧 / 视频尺寸）。
    std::shared_ptr<FlashPageView> flashPage() const {
        return flashPage_;
    }

    // 设置页视图（JNI 层用于下发 SettingsUiState）。
    std::shared_ptr<SettingsPageView> settingsPage() const {
        return settingsPage_;
    }

    // 发现页 / 订阅页视图（JNI 层用于下发 setDiscoverState / setSubscriptionState）。
    std::shared_ptr<DiscoverPageView> discoverPage() const {
        return discoverPage_;
    }
    std::shared_ptr<SubscriptionPageView> subscriptionPage() const {
        return subscriptionPage_;
    }

    // 启动文件夹权限 UiUi 液态玻璃弹窗：由 Kotlin 侧在首帧后下发显示 / 授权完成后隐藏。
    void showStoragePermissionPrompt(const std::string &payload);
    void hideStoragePermissionPrompt(bool animated = true);

    // iOS DynamicBackground 同款根画布：0 流动渐变 / 1 虹彩流光 / 2 北极光。
    void setDynamicBackground(bool enabled, int style);

    // 返回键：优先交给权限弹窗（消费并上报 later），再交给设置页（弹层/二级/三级）等页面。
    bool handleBack();

    protected:
    void viewDidLoad() override;
    void viewDidLayoutSubviews() override;

    private:
    void handleTabBarSelection(size_t index);
    void showComponentShowcase();
    void hideComponentShowcase();
    void applySelectedTab(size_t index, bool animated);
    void handlePageScrolled(size_t index, uiui::ScrollView &scrollView);
    void minimizeBar(bool animated);
    void expandBar(bool animated);
    void updateCompactBar(size_t index);
    void layoutBar(const std::shared_ptr<uiui::TabBar> &bar);
    void applyBarTransformsForSizeChange();
    // 第四十四轮：只把当前选中的页面挂在 contentHost_ 下，其他页面保留对象与状态但移出场景树，
    // 避免隐藏页面的全部子视图参与每帧场景分析与层级重建。
    std::shared_ptr<uiui::View> pageViewForIndex(size_t index) const;
    void attachOnlySelectedPage(size_t previousIndex = kTabCount, bool animated = false);

    TabSelectedCallback onTabSelected_;
    FlashEventCallback onFlashEvent_;
    SettingsEventCallback onSettingsEvent_;
    DiscoverEventCallback onDiscoverEvent_;
    SubscriptionEventCallback onSubscriptionEvent_;
    StoragePermissionEventCallback onStoragePermissionEvent_;
    std::shared_ptr<MOMDynamicBackground> dynamicBackground_;
    std::shared_ptr<uiui::View> contentHost_;
    // 空白页（index 1 为 nullptr，由 flashPage_ 承担）。
    std::vector<std::shared_ptr<uiui::ScrollView>> pages_;
    std::vector<std::shared_ptr<uiui::View>> pageContents_;
    std::vector<std::shared_ptr<uiui::ScrollViewDelegate>> scrollDelegates_;
    std::shared_ptr<FlashPageView> flashPage_;
    std::shared_ptr<SettingsPageView> settingsPage_;
    std::shared_ptr<momui::ComponentShowcaseView> componentShowcase_;
    std::shared_ptr<DiscoverPageView> discoverPage_;
    std::shared_ptr<SubscriptionPageView> subscriptionPage_;
    double discoverInsetTop_ = -1.0;
    double discoverInsetBottom_ = -1.0;
    double subscriptionInsetTop_ = -1.0;
    double subscriptionInsetBottom_ = -1.0;
    std::shared_ptr<uiui::TabBar> tabBar_;
    std::shared_ptr<uiui::TabBar> compactBar_;
    std::shared_ptr<StoragePermissionPromptView> storagePermissionPrompt_;
    std::vector<double> pageLastOffsets_;
    // 第六十轮：冷启动首帧默认发现 tab（index 2），与 Kotlin ShellUiState / ShellTab 回退默认保持一致。
    size_t selectedIndex_ = kDiscoverTabIndex;
    bool minimized_ = false;
    // 第七十七轮：底栏交叉淡入淡出期间保持双栏可见，避免滚动引发的 layout 中途把目标栏提前隐藏。
    bool barCrossfading_ = false;
    double scrollAccumulation_ = 0.0;
    uint64_t animationGeneration_ = 0;
    double laidOutWidth_ = 0.0;
    double laidOutHeight_ = 0.0;
};