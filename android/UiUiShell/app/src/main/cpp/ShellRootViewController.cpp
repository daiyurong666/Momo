// ShellRootViewController.cpp — 四个空白页 + 快闪页 + Safari 式自缩放底栏（UiUi 官方 TabBar）。

#include "ShellRootViewController.h"
#include "MOMDynamicBackground.h"
#include "MOMDesignTokens.h"

#include "momui/ComponentShowcaseView.h"
#include "FlashPageView.h"
#include "momui/GlassRenderPolicy.h"
#include "momui/PageTransition.h"
#include "SettingsPageView.h"
#include "StoragePermissionPromptView.h"
#include "DiscoverSubscriptionPages.h"
#include "ShellTabTemplates.h"

#include "Scene/Transform3D.h"
#include "UiUi/Animation/ViewAnimation/ViewAnimation.h"
#include "UiUi/Colors/Color.h"
#include "UiUi/Views/ScrollView/ScrollView.h"
#include "UiUi/Views/TabBar/TabBar.h"
#include "UiUi/Views/View/View.h"

#include <algorithm>
#include <cmath>
#include <utility>

namespace {

// Safari 式底栏（iOS 26 标签栏 minimize-on-scroll）阈值。
// 第七十七轮：收起/展开只做两套官方 TabBar 的弹簧交叉淡入淡出，不再给官方 TabBar 叠加
// 0.86 / 0.62 非单位缩放 transform——缩放会把整条底栏（含玻璃折射层与透镜）一起压扁，
// 造成双玻璃叠影、药丸弹入位置漂移以及 layout 期间的 identity-transform 隐患。
constexpr double kCollapseThreshold = 14.0;   // 持续向下滚动累计超过该位移（pt）→ 收起
constexpr double kExpandThreshold = 12.0;     // 向上滚动累计超过该位移（pt）→ 展开
constexpr double kScrollJumpLimit = 160.0;    // 单次回调的位移超过该值视为程序化跳转，不参与累计
constexpr double kMaxScrollAccumulation = 64.0;
constexpr double kTopLockOffset = 4.0;        // 离顶部不足 4pt 时（回弹/回顶）不触发收起

constexpr double kCollapseDuration = 0.34;
constexpr double kCollapseBounce = 0.10;
constexpr double kExpandDuration = 0.38;
constexpr double kExpandBounce = 0.12;

// 从当前呈现值继续动画：滚动方向中途反转时不会跳回起点。
const uiui::AnimationOptions kSpringOptions(1, false, false, false, true);

class PageScrollDelegate final : public uiui::ScrollViewDelegate {
    public:
    PageScrollDelegate(size_t index, std::function<void(size_t, uiui::ScrollView &)> handler)
        : index_(index), handler_(std::move(handler)) {}

    void scrollViewDidScroll(uiui::ScrollView &scrollView) override {
        if (handler_) {
            handler_(index_, scrollView);
        }
    }

    private:
    size_t index_;
    std::function<void(size_t, uiui::ScrollView &)> handler_;
};

} // namespace

ShellRootViewController::ShellRootViewController(
    TabSelectedCallback onTabSelected,
    FlashEventCallback onFlashEvent,
    SettingsEventCallback onSettingsEvent,
    DiscoverEventCallback onDiscoverEvent,
    SubscriptionEventCallback onSubscriptionEvent,
    StoragePermissionEventCallback onStoragePermissionEvent
)
    : onTabSelected_(std::move(onTabSelected)),
      onFlashEvent_(std::move(onFlashEvent)),
      onSettingsEvent_(std::move(onSettingsEvent)),
      onDiscoverEvent_(std::move(onDiscoverEvent)),
      onSubscriptionEvent_(std::move(onSubscriptionEvent)),
      onStoragePermissionEvent_(std::move(onStoragePermissionEvent)) {}

ShellRootViewController::~ShellRootViewController() = default;

void ShellRootViewController::viewDidLoad() {
    ViewController::viewDidLoad();
    const auto root = view();
    root->setBackgroundColor(uiui::Color::systemBackground());

    dynamicBackground_ = std::make_shared<MOMDynamicBackground>();
    dynamicBackground_->setFrame({0.0, 0.0, root->bounds().size.width, root->bounds().size.height});
    root->addSubview(dynamicBackground_);

    contentHost_ = std::make_shared<uiui::View>();
    contentHost_->setBackgroundColor(uiui::Color::clear());
    root->addSubview(contentHost_);

    pages_.reserve(kTabCount);
    pageContents_.reserve(kTabCount);
    scrollDelegates_.reserve(kTabCount);
    pageLastOffsets_.assign(kTabCount, 0.0);

    for (size_t index = 0; index < kTabCount; ++index) {
        if (index == kSettingsTabIndex) {
            // 设置页：UiUi 自绘（系统纯色背景 + 持久 ScrollView + 固定返回栏 + 玻璃 Sheet / UIMenu / Alert）。
            auto settings = std::make_shared<SettingsPageView>(
                [this](const std::string &event) {
                    // 第七十五轮：设置 → 更新与诊断 → 组件演示，打开 Phase 1/2/3 在线演示页。
                    if (event == "componentShowcase") {
                        showComponentShowcase();
                        return;
                    }
                    if (onSettingsEvent_) {
                        onSettingsEvent_(event);
                    }
                }
            );
            // make_shared 已返回：enable_shared_from_this 生效，可安全构建子视图。
            settings->prepare();
            settings->setHidden(index != selectedIndex_);
            settings->setScrollObserver([this](uiui::ScrollView &scrollView) {
                handlePageScrolled(kSettingsTabIndex, scrollView);
            });
            settingsPage_ = std::move(settings);
            pages_.push_back(nullptr);
            pageContents_.push_back(nullptr);
            scrollDelegates_.push_back(nullptr);
            continue;
        }
        if (index == kFlashTabIndex) {
            // 快闪页：自带的整屏分页 ScrollView + 液态玻璃控件（MOM 0.11.9 FlashSection 移植）。
            auto flash = std::make_shared<FlashPageView>(
                [this](const std::string &event) {
                    if (onFlashEvent_) {
                        onFlashEvent_(event);
                    }
                }
            );
            // make_shared 已返回：此刻 enable_shared_from_this 生效，可以安全构建子视图（见 FlashPageView.h）。
            flash->prepare();
            flash->setHidden(index != selectedIndex_);
            flash->setScrollObserver([this](uiui::ScrollView &scrollView) {
                handlePageScrolled(kFlashTabIndex, scrollView);
            });
            flashPage_ = std::move(flash);
            pages_.push_back(nullptr);
            pageContents_.push_back(nullptr);
            scrollDelegates_.push_back(nullptr);
            continue;
        }
        if (index == kDiscoverTabIndex) {
            auto discover = std::make_shared<DiscoverPageView>(
                [this](const std::string &event) {
                    if (onDiscoverEvent_) onDiscoverEvent_(event);
                }
            );
            discover->prepare();
            discover->setHidden(index != selectedIndex_);
            discover->setScrollObserver([this](uiui::ScrollView &scrollView) {
                handlePageScrolled(kDiscoverTabIndex, scrollView);
            });
            discoverPage_ = std::move(discover);
            pages_.push_back(nullptr);
            pageContents_.push_back(nullptr);
            scrollDelegates_.push_back(nullptr);
            continue;
        }
        if (index == kSubscriptionTabIndex) {
            auto subscription = std::make_shared<SubscriptionPageView>(
                [this](const std::string &event) {
                    if (onSubscriptionEvent_) onSubscriptionEvent_(event);
                }
            );
            subscription->prepare();
            subscription->setHidden(index != selectedIndex_);
            subscription->setScrollObserver([this](uiui::ScrollView &scrollView) {
                handlePageScrolled(kSubscriptionTabIndex, scrollView);
            });
            subscriptionPage_ = std::move(subscription);
            pages_.push_back(nullptr);
            pageContents_.push_back(nullptr);
            scrollDelegates_.push_back(nullptr);
            continue;
        }
        auto page = std::make_shared<uiui::ScrollView>();
        page->setBackgroundColor(uiui::Color::clear());
        page->setContentInsetAdjustmentBehavior(uiui::ScrollViewContentInsetAdjustmentBehavior::Never);
        page->setAlwaysBounceVertical(true);
        page->setShowsVerticalScrollIndicator(true);
        page->setHidden(index != selectedIndex_);

        // 空壳页面内容：与页面同色的空白 View（无任何可见元素），由页面布局撑到 2 屏高，
        // 让「向下滚动收起 / 向上滚动展开」有真实可滚动的内容。
        auto content = std::make_shared<uiui::View>();
        content->setBackgroundColor(uiui::Color::clear());
        content->setUserInteractionEnabled(false);
        page->addSubview(content);

        auto delegate = std::make_shared<PageScrollDelegate>(
            index, [this](size_t pageIndex, uiui::ScrollView &scrollView) {
                handlePageScrolled(pageIndex, scrollView);
            }
        );
        page->setDelegate(delegate);
        scrollDelegates_.push_back(std::move(delegate));

        pages_.push_back(std::move(page));
        pageContents_.push_back(std::move(content));
    }
    attachOnlySelectedPage();

    // 完整 5 项底栏：直接使用 UiUi 官方 uiui::TabBar（与 KitGallery TabBarDemoScene 相同用法）。
    // GlassGroupView 液态玻璃 platter、LiquidLens 选中透镜、FlexInteraction 接触按压形变、
    // ContinuousSelectionGestureRecognizer 点按/按住滑动切换，全部由 UiUi 自己实现。
    tabBar_ = std::make_shared<uiui::TabBar>();
    // 选中色对齐 iOS Brand.tabBarTint：深色健身绿 #A6FF00，浅色自动换同色系深一档 #0E6B3D，保证浅底可读。
    tabBar_->setTintColor(mom::design::tabBarTint());
    tabBar_->setItems(shellTabBarItems({0, 1, 2, 3, 4}));
    tabBar_->setSelectedIndex(selectedIndex_, false);
    tabBar_->setSelectionChanged([this](std::shared_ptr<uiui::TabBar>, size_t index) {
        handleTabBarSelection(index);
    });
    root->addSubview(tabBar_);

    // 最小化态：只含当前选中 tab 的单药丸（同样使用官方 uiui::TabBar，尺寸公式与展开态一致）。
    // 初始隐藏，不参与命中测试。
    compactBar_ = std::make_shared<uiui::TabBar>();
    compactBar_->setTintColor(mom::design::tabBarTint());
    compactBar_->setItems(shellTabBarItems({selectedIndex_}));
    compactBar_->setSelectedIndex(0, false);
    compactBar_->setSelectionChanged([this](std::shared_ptr<uiui::TabBar>, size_t) {
        if (minimized_) {
            expandBar(true);
        }
    });
    compactBar_->setAlpha(0.0);
    compactBar_->setUserInteractionEnabled(false);
    compactBar_->setHidden(true);
    root->addSubview(compactBar_);

    // 首次启动「开启文件夹权限」弹窗：挂在最顶层，盖住页面与底栏；显示前先隐藏且不参与命中测试。
    storagePermissionPrompt_ = std::make_shared<StoragePermissionPromptView>([this](const std::string &event) {
        if (onStoragePermissionEvent_) onStoragePermissionEvent_(event);
    });
    storagePermissionPrompt_->prepare();
    storagePermissionPrompt_->setHidden(true);
    storagePermissionPrompt_->setUserInteractionEnabled(false);
    root->addSubview(storagePermissionPrompt_);
}

std::shared_ptr<uiui::View> ShellRootViewController::pageViewForIndex(size_t index) const {
    if (index < pages_.size() && pages_[index]) {
        return pages_[index];
    }
    if (index == kFlashTabIndex && flashPage_) {
        return flashPage_;
    }
    if (index == kSettingsTabIndex && settingsPage_) {
        return settingsPage_;
    }
    if (index == kDiscoverTabIndex && discoverPage_) {
        return discoverPage_;
    }
    if (index == kSubscriptionTabIndex && subscriptionPage_) {
        return subscriptionPage_;
    }
    return nullptr;
}

void ShellRootViewController::attachOnlySelectedPage(size_t previousIndex, bool animated) {
    if (!contentHost_) {
        return;
    }
    const auto hostBounds = contentHost_->bounds();
    const ipr::Rect full{0.0, 0.0, hostBounds.size.width, hostBounds.size.height};
    auto root = view();
    const auto safe = root ? root->safeAreaInsets() : uiui::EdgeInsets{};
    std::shared_ptr<uiui::View> outgoing;
    if (animated && previousIndex < kTabCount && previousIndex != selectedIndex_) {
        auto previous = pageViewForIndex(previousIndex);
        if (previous && previous->superview().get() == contentHost_.get() && !previous->isHidden()) {
            outgoing = previous;
        }
    }
    std::shared_ptr<uiui::View> incoming;
    for (size_t i = 0; i < kTabCount; ++i) {
        const auto page = pageViewForIndex(i);
        if (!page) {
            continue;
        }
        const bool selected = i == selectedIndex_;
        if (!selected) {
            if (outgoing && page.get() == outgoing.get()) {
                continue;
            }
            if (page->superview().get() == contentHost_.get()) {
                page->setHidden(true);
                page->removeFromSuperview();
            }
            continue;
        }
        if (page->superview().get() != contentHost_.get()) {
            contentHost_->addSubview(page);
        }
        if (hostBounds.size.width > 0.0 && hostBounds.size.height > 0.0) {
            momui::resetPageTransition(page);
            page->setFrame(full);
        }
        page->setHidden(false);
        page->setUserInteractionEnabled(true);
        page->setNeedsLayout();
        incoming = page;
        if (i == kFlashTabIndex && flashPage_) {
            flashPage_->setInsets(safe);
        } else if (i == kDiscoverTabIndex && discoverPage_) {
            discoverInsetTop_ = safe.top;
            discoverInsetBottom_ = safe.bottom;
            discoverPage_->setInsets(safe);
        } else if (i == kSubscriptionTabIndex && subscriptionPage_) {
            subscriptionInsetTop_ = safe.top;
            subscriptionInsetBottom_ = safe.bottom;
            subscriptionPage_->setInsets(safe);
        }
    }
    if (outgoing && incoming && outgoing.get() != incoming.get()) {
        outgoing->setUserInteractionEnabled(false);
        momui::animatePageIn(incoming, 0.0);
        momui::animatePageOut(outgoing, [this, outgoing]() {
            // 取消的退出动画不会走到这里；正常完成后若用户已快速切回该页，也不能再把当前页隐藏/移除。
            const auto selected = pageViewForIndex(selectedIndex_);
            if (contentHost_ && outgoing.get() != selected.get() &&
                outgoing->superview().get() == contentHost_.get()) {
                outgoing->setHidden(true);
                outgoing->removeFromSuperview();
            }
            outgoing->setUserInteractionEnabled(true);
        });
    }
}

void ShellRootViewController::showComponentShowcase() {
    const auto root = view();
    if (!root) {
        return;
    }
    if (!componentShowcase_) {
        auto showcase = std::make_shared<momui::ComponentShowcaseView>();
        showcase->setFrame(root->bounds());
        showcase->setOnEvent([this](const std::string &event) {
            if (event == "componentShowcaseClose") {
                hideComponentShowcase();
                return;
            }
            if (event == "componentShowcaseScreenshot") {
                if (onSettingsEvent_) {
                    onSettingsEvent_(event);
                }
            }
        });
        componentShowcase_ = std::move(showcase);
    }
    if (componentShowcase_->superview().get() != root.get()) {
        root->addSubview(componentShowcase_);
    }
    componentShowcase_->setFrame({0.0, 0.0, root->bounds().size.width, root->bounds().size.height});
    componentShowcase_->setHidden(false);
    componentShowcase_->setUserInteractionEnabled(true);
    componentShowcase_->setNeedsLayout();
}

void ShellRootViewController::hideComponentShowcase() {
    if (componentShowcase_) {
        componentShowcase_->setHidden(true);
        componentShowcase_->setUserInteractionEnabled(false);
    }
}

void ShellRootViewController::viewDidLayoutSubviews() {
    ViewController::viewDidLayoutSubviews();
    const auto root = view();
    if (!contentHost_ || pages_.size() != kTabCount || !tabBar_ || !compactBar_) {
        return;
    }
    const auto bounds = root->bounds();
    const double width = bounds.size.width;
    const double height = bounds.size.height;
    if (!(width > 0.0) || !(height > 0.0)) {
        return;
    }

    const ipr::Rect full{0.0, 0.0, width, height};
    if (dynamicBackground_) {
        dynamicBackground_->setFrame(full);
    }
    contentHost_->setFrame(full);
    if (storagePermissionPrompt_) {
        storagePermissionPrompt_->setFrame(full);
    }
    if (componentShowcase_) {
        componentShowcase_->setFrame(full);
    }

    const bool sizeChanged = laidOutWidth_ != width || laidOutHeight_ != height;
    for (size_t index = 0; index < pages_.size(); ++index) {
        if (!pages_[index] || pages_[index]->superview().get() != contentHost_.get()) {
            continue;
        }
        if (sizeChanged) {
            momui::resetPageTransition(pages_[index]);
            pages_[index]->setFrame(full);
            const double contentHeight = std::max(height * 2.0, height + 600.0);
            pageContents_[index]->setFrame({0.0, 0.0, width, contentHeight});
            pages_[index]->setContentSize({width, contentHeight});
        }
    }
    if (flashPage_ && flashPage_->superview().get() == contentHost_.get()) {
        if (sizeChanged) {
            momui::resetPageTransition(flashPage_);
            flashPage_->setFrame(full);
        }
        // 页面安全区：顶部避让状态栏，底部为系统手势条安全区（底栏占位由页面内部另行加上）。
        flashPage_->setInsets(root->safeAreaInsets());
    }
    if (settingsPage_ && settingsPage_->superview().get() == contentHost_.get()) {
        if (sizeChanged) {
            momui::resetPageTransition(settingsPage_);
            settingsPage_->setFrame(full);
            settingsPage_->setNeedsLayout();
        }
    }
    if (discoverPage_ && discoverPage_->superview().get() == contentHost_.get()) {
        if (sizeChanged) {
            momui::resetPageTransition(discoverPage_);
            discoverPage_->setFrame(full);
        }
        const double top = root->safeAreaInsets().top;
        const double bottom = root->safeAreaInsets().bottom;
        if (sizeChanged || std::abs(discoverInsetTop_ - top) > 0.01 || std::abs(discoverInsetBottom_ - bottom) > 0.01) {
            discoverInsetTop_ = top;
            discoverInsetBottom_ = bottom;
            discoverPage_->setInsets(root->safeAreaInsets());
        }
    }
    if (subscriptionPage_ && subscriptionPage_->superview().get() == contentHost_.get()) {
        if (sizeChanged) {
            momui::resetPageTransition(subscriptionPage_);
            subscriptionPage_->setFrame(full);
        }
        const double top = root->safeAreaInsets().top;
        const double bottom = root->safeAreaInsets().bottom;
        if (sizeChanged || std::abs(subscriptionInsetTop_ - top) > 0.01 || std::abs(subscriptionInsetBottom_ - bottom) > 0.01) {
            subscriptionInsetTop_ = top;
            subscriptionInsetBottom_ = bottom;
            subscriptionPage_->setInsets(root->safeAreaInsets());
        }
    }
    laidOutWidth_ = width;
    laidOutHeight_ = height;

    layoutBar(tabBar_);
    layoutBar(compactBar_);
    if (sizeChanged) {
        applyBarTransformsForSizeChange();
    }

    // 发现页 ONE / 订阅页内置全屏播放器：与 Swift 隐藏 tab bar 一致，避免悬浮底栏压住进度条/按钮。
    const bool discoverPlayerFullscreen = selectedIndex_ == kDiscoverTabIndex && discoverPage_ &&
                                          discoverPage_->isOnePlayerOpen();
    const bool subscriptionPlayerFullscreen = selectedIndex_ == kSubscriptionTabIndex && subscriptionPage_ &&
                                              subscriptionPage_->isPlayerOpen();
    auto hideAllBars = [&]() {
        tabBar_->setHidden(true);
        tabBar_->setUserInteractionEnabled(false);
        compactBar_->setHidden(true);
        compactBar_->setUserInteractionEnabled(false);
    };
    // MOM 0.12.1 FlashSection：横屏（compact 高度）隐藏底栏与最小化药丸，控件沉到屏幕底部。
    if (discoverPlayerFullscreen || (selectedIndex_ == kFlashTabIndex && width > height)) {
        barCrossfading_ = false;
        hideAllBars();
    } else if (subscriptionPlayerFullscreen) {
        barCrossfading_ = false;
        hideAllBars();
    } else if (barCrossfading_) {
        // 交叉淡入淡出进行中：两套官方底栏都留在场景树里，由弹簧透明度决定视觉；
        // 仅按目标状态收放命中，避免 layout 途中提前 setHidden 截断动画。
        tabBar_->setHidden(false);
        compactBar_->setHidden(false);
        tabBar_->setUserInteractionEnabled(!minimized_);
        compactBar_->setUserInteractionEnabled(minimized_);
    } else if (minimized_) {
        tabBar_->setHidden(true);
        tabBar_->setUserInteractionEnabled(false);
        compactBar_->setHidden(false);
        compactBar_->setUserInteractionEnabled(true);
    } else {
        tabBar_->setHidden(false);
        tabBar_->setUserInteractionEnabled(true);
        compactBar_->setHidden(true);
        compactBar_->setUserInteractionEnabled(false);
    }
}

void ShellRootViewController::layoutBar(const std::shared_ptr<uiui::TabBar> &bar) {
    if (!bar) {
        return;
    }
    const auto root = view();
    const auto bounds = root->bounds();
    const double width = bounds.size.width;
    const double height = bounds.size.height;
    const auto safe = root->safeAreaInsets();
    const auto fitted = bar->sizeThatFits({width, height});
    ipr::Rect frame;
    if (bar->traitCollection().userInterfaceIdiom == uiui::UserInterfaceIdiom::Phone) {
        // 手机紧凑布局：底栏横跨整屏底部，高度含底部安全区（与 UiUi 官方 TabBarDemo 相同）。
        // 第六十轮按用户要求把收起态缩放/左靠几何回退到上一版本：不再裁剪 144pt 贴左下，恢复整宽居中。
        frame = {0.0, height - fitted.height, fitted.width, fitted.height};
    } else {
        // Pad：platter 居中、浮在底部安全区之上（展开态与收起态同一几何）。
        const double safeWidth = std::max(0.0, width - safe.left - safe.right);
        frame = {
            safe.left + (safeWidth - fitted.width) * 0.5,
            height - fitted.height - safe.bottom,
            fitted.width,
            fitted.height,
        };
    }

    // 关键：TabBar 在 Safari 式收起/展开动画期间带有非单位缩放 transform，UiUi 的
    // View::setFrame 在 transform 非单位矩阵时会抛 invalid_argument 并中断整棵视图树 layout
    // （render.log: "frame can only be set with an identity transform" 每帧刷屏、触摸分发失败）。
    // 这里完全镜像 setFrame 的几何语义，但直接写 outermostLayer 的 bounds/position：
    // 只更新尺寸与中心，不改动当前 transform，也不触发 setFrame 的 identity 断言。
    const auto outer = bar->outermostLayer();
    const auto anchor = outer->anchorPoint();
    auto outerBounds = outer->bounds();
    outerBounds.size = frame.size;
    outer->setBounds(outerBounds);
    outer->setPosition({
        frame.origin.x + frame.size.width * anchor.x,
        frame.origin.y + frame.size.height * anchor.y,
    });
}

void ShellRootViewController::applyBarTransformsForSizeChange() {
    if (!tabBar_ || !compactBar_) {
        return;
    }
    // 第七十七轮：底栏不再使用缩放 transform，尺寸变化后两套官方 TabBar 均保持单位矩阵，
    // 由 outermostLayer 布局更新几何即可，避免任何 transform 与 setFrame 冲突。
    tabBar_->setTransform(ipr::Transform3D::identity);
    compactBar_->setTransform(ipr::Transform3D::identity);
}

void ShellRootViewController::selectTab(size_t index) {
    (void)view(); // 正常情况下 createSession 阶段已加载；这里兜底懒加载。
    if (index >= kTabCount || index == selectedIndex_) {
        return;
    }
    applySelectedTab(index, /*animated=*/true);
}

void ShellRootViewController::handleTabBarSelection(size_t index) {
    if (index >= kTabCount || index == selectedIndex_) {
        return;
    }
    applySelectedTab(index, /*animated=*/true);
    if (onTabSelected_) {
        onTabSelected_(index);
    }
}

void ShellRootViewController::applySelectedTab(size_t index, bool animated) {
    if (index >= kTabCount || pages_.size() != kTabCount) {
        return;
    }
    const size_t previousIndex = selectedIndex_;
    selectedIndex_ = index;
    hideComponentShowcase();
    if (previousIndex == kSettingsTabIndex && index != kSettingsTabIndex && settingsPage_) {
        // 离开设置 tab：关闭 Sheet / 菜单 / Alert 并回到主设置页，符合 MOM 的 tab 重置语义。
        settingsPage_->resetToRoot();
    }
    // 同步完整底栏的选中态（状态层下发时底栏自身还停在旧下标；用户手势点按时底栏
    // 已在回调前自行更新，这里相等即跳过）。setSelectedIndex 不触发用户回调。
    if (tabBar_) {
        const auto current = tabBar_->selectedIndex();
        if (!current || *current != index) {
            tabBar_->setSelectedIndex(index, false);
        }
    }
    // 第四十四轮：切页时只把当前页挂在 contentHost_ 下，旧页移出场景树（对象和状态保留），
    // 这样隐藏页面的数千节点不再参与每帧场景分析与任何层级重建。
    attachOnlySelectedPage(previousIndex, animated);
    if (index < pages_.size() && pages_[index]) {
        pageLastOffsets_[index] = pages_[index]->contentOffset().y;
    } else if (index == kFlashTabIndex && flashPage_) {
        if (const auto flashScroll = flashPage_->scrollView()) {
            pageLastOffsets_[index] = flashScroll->contentOffset().y;
        }
    } else if (index == kSettingsTabIndex && settingsPage_) {
        if (const auto settingsScroll = settingsPage_->scrollView()) {
            pageLastOffsets_[index] = settingsScroll->contentOffset().y;
        }
    }
    scrollAccumulation_ = 0.0;

    // 最小化态的药丸始终显示当前选中 tab。
    if (compactBar_) {
        updateCompactBar(index);
    }
    if (minimized_) {
        expandBar(animated);
    }
    if ((index == kFlashTabIndex || previousIndex == kFlashTabIndex) && view()) {
        view()->setNeedsLayout();
    }
}

void ShellRootViewController::updateCompactBar(size_t index) {
    if (!compactBar_) {
        return;
    }
    // uiui::TabBar 没有原地替换 item 的接口：按官方 setItems 约定重建单 item 列表并选中它。
    // 调用方只会在非药丸手势回调中调用（初始创建 / 切页 / 状态下发），不会在药丸自身的
    // 手势回调栈内移除它的手势识别器。
    compactBar_->setItems(shellTabBarItems({index}));
    compactBar_->setSelectedIndex(0, false);
}

void ShellRootViewController::showStoragePermissionPrompt(const std::string &payload) {
    (void)view(); // 确保 viewDidLoad 已创建弹窗
    if (storagePermissionPrompt_) {
        storagePermissionPrompt_->show(payload);
    }
}

void ShellRootViewController::hideStoragePermissionPrompt(bool animated) {
    if (storagePermissionPrompt_) {
        storagePermissionPrompt_->hide(animated);
    }
}

void ShellRootViewController::setDynamicBackground(bool enabled, int style) {
    if (!dynamicBackground_) return;
    dynamicBackground_->setStyle(style);
    dynamicBackground_->setEnabled(enabled);
}

bool ShellRootViewController::handleBack() {
    if (componentShowcase_ && !componentShowcase_->isHidden()) {
        hideComponentShowcase();
        return true;
    }
    if (storagePermissionPrompt_ && storagePermissionPrompt_->isShown()) {
        return storagePermissionPrompt_->handleBack();
    }
    if (selectedIndex_ == kFlashTabIndex && flashPage_) {
        // 快闪详情 / 搜索 / 识图 Sheet 逐级返回，未打开覆盖层时返回 false 交还系统。
        if (flashPage_->handleBack()) {
            return true;
        }
    }
    if (selectedIndex_ == kDiscoverTabIndex && discoverPage_) {
        return discoverPage_->handleBack();
    }
    if (selectedIndex_ == kSubscriptionTabIndex && subscriptionPage_) {
        return subscriptionPage_->handleBack();
    }
    if (selectedIndex_ == kSettingsTabIndex && settingsPage_) {
        return settingsPage_->handleBack();
    }
    return false;
}

void ShellRootViewController::handlePageScrolled(size_t index, uiui::ScrollView &scrollView) {
    if (index >= pages_.size() || index != selectedIndex_) {
        return;
    }
    momui::GlassRenderScheduler::shared().noteScrollActivity();
    if (selectedIndex_ == kFlashTabIndex && view() && view()->bounds().size.width > view()->bounds().size.height) {
        // 快闪横屏：底栏与最小化药丸都隐藏，页面翻页/滚动不得触发 minimize/expand 把底栏重新唤出。
        pageLastOffsets_[index] = scrollView.contentOffset().y;
        scrollAccumulation_ = 0.0;
        return;
    }
    const double offsetY = scrollView.contentOffset().y;
    const double minimumY = scrollView.minimumContentOffset().y;
    const double delta = offsetY - pageLastOffsets_[index];
    pageLastOffsets_[index] = offsetY;

    if (std::abs(delta) > kScrollJumpLimit) {
        // 程序化跳转（例如回到顶部）：不参与方向累计，只刷新基准。
        scrollAccumulation_ = 0.0;
        return;
    }
    scrollAccumulation_ = std::clamp(scrollAccumulation_ + delta, -kMaxScrollAccumulation, kMaxScrollAccumulation);

    if (!minimized_) {
        // 向下滚动（contentOffset.y 增大）累计越过阈值，且已离开顶部 → 收起成选中项药丸。
        if (scrollAccumulation_ >= kCollapseThreshold && offsetY > minimumY + kTopLockOffset) {
            minimizeBar(true);
        }
    } else if (scrollAccumulation_ <= -kExpandThreshold || offsetY <= minimumY + 0.5) {
        // 向上滚动累计越过阈值，或滚回到顶部 → 展开成完整 5 项底栏。
        expandBar(true);
    }
}

void ShellRootViewController::minimizeBar(bool animated) {
    if (minimized_ || !tabBar_ || !compactBar_) {
        return;
    }
    if (selectedIndex_ == kFlashTabIndex && view() && view()->bounds().size.width > view()->bounds().size.height) {
        scrollAccumulation_ = 0.0;
        return;
    }
    minimized_ = true;
    scrollAccumulation_ = 0.0;
    const uint64_t generation = ++animationGeneration_;

    compactBar_->setHidden(false);
    compactBar_->setUserInteractionEnabled(true);
    compactBar_->setTransform(ipr::Transform3D::identity);
    tabBar_->setTransform(ipr::Transform3D::identity);
    if (!animated) {
        barCrossfading_ = false;
        tabBar_->setAlpha(0.0);
        tabBar_->setUserInteractionEnabled(false);
        tabBar_->setHidden(true);
        compactBar_->setAlpha(1.0);
        return;
    }

    // 只做 alpha 的 UiUi 弹簧交叉淡入淡出；官方 TabBar 的玻璃 platter 与选中透镜始终保持 1:1，
    // 不再出现双玻璃叠影或药丸被压扁/偏位。完成回调才切换命中与隐藏状态。
    barCrossfading_ = true;
    tabBar_->setUserInteractionEnabled(false);
    compactBar_->setAlpha(0.0);
    uiui::View::animateSpring(
        kCollapseDuration,
        kCollapseBounce,
        0.0,
        0.0,
        kSpringOptions,
        [this] {
            tabBar_->setAlpha(0.0);
            compactBar_->setAlpha(1.0);
        },
        [this, generation](bool) {
            if (generation != animationGeneration_ || !minimized_ || !barCrossfading_) {
                return;
            }
            barCrossfading_ = false;
            tabBar_->setUserInteractionEnabled(false);
            tabBar_->setHidden(true);
            compactBar_->setHidden(false);
            compactBar_->setAlpha(1.0);
        }
    );
}

void ShellRootViewController::expandBar(bool animated) {
    if (!minimized_ || !tabBar_ || !compactBar_) {
        return;
    }
    if (selectedIndex_ == kFlashTabIndex && view() && view()->bounds().size.width > view()->bounds().size.height) {
        // 切进快闪横屏或横屏下离开最小化：直接回到「双栏均隐藏」，并把 minimized_ 复位，
        // 这样转回竖屏时恢复完整 5 项底栏而不是残留药丸。
        minimized_ = false;
        scrollAccumulation_ = 0.0;
        ++animationGeneration_;
        tabBar_->setHidden(true);
        tabBar_->setUserInteractionEnabled(false);
        compactBar_->setHidden(true);
        compactBar_->setUserInteractionEnabled(false);
        return;
    }
    minimized_ = false;
    scrollAccumulation_ = 0.0;
    const uint64_t generation = ++animationGeneration_;

    tabBar_->setHidden(false);
    tabBar_->setUserInteractionEnabled(true);
    tabBar_->setTransform(ipr::Transform3D::identity);
    compactBar_->setTransform(ipr::Transform3D::identity);
    if (!animated) {
        barCrossfading_ = false;
        tabBar_->setAlpha(1.0);
        compactBar_->setAlpha(0.0);
        compactBar_->setUserInteractionEnabled(false);
        compactBar_->setHidden(true);
        return;
    }

    barCrossfading_ = true;
    compactBar_->setUserInteractionEnabled(false);
    tabBar_->setAlpha(0.0);
    uiui::View::animateSpring(
        kExpandDuration,
        kExpandBounce,
        0.0,
        0.0,
        kSpringOptions,
        [this] {
            tabBar_->setAlpha(1.0);
            compactBar_->setAlpha(0.0);
        },
        [this, generation](bool) {
            if (generation != animationGeneration_ || minimized_ || !barCrossfading_) {
                return;
            }
            barCrossfading_ = false;
            compactBar_->setUserInteractionEnabled(false);
            compactBar_->setHidden(true);
            tabBar_->setHidden(false);
            tabBar_->setAlpha(1.0);
        }
    );
}
