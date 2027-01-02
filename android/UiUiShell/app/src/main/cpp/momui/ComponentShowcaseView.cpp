#include "ComponentShowcaseView.h"

#include "AccordionView.h"
#include "ActionButtonView.h"
#include "BadgeView.h"
#include "CalendarView.h"
#include "CarouselView.h"
#include "ColorPickerView.h"
#include "CounterView.h"
#include "DateReelView.h"
#include "DateTimeExtra.h"
#include "DropletMorph.h"
#include "GlassCardView.h"
#include "GlassDialogController.h"
#include "GlassEnvironment.h"
#include "GlassOptics.h"
#include "GlassPageSkeleton.h"
#include "GlassPressEffect.h"
#include "GlassPullStretch.h"
#include "GlassRecipeKit.h"
#include "GlassRevealView.h"
#include "GlassStyleKit.h"
#include "GlassTextSwap.h"
#include "ListInteractionViews.h"
#include "MenuPresentationAnimator.h"
#include "SearchFieldView.h"
#include "SearchTokenView.h"
#include "SelectButton.h"
#include "SelectListPanel.h"
#include "SlideToConfirmView.h"
#include "SweepTransitionAnimator.h"
#include "ZoomTransitionController.h"

#include "UiUi/Controllers/Presentation/PopoverPresentationController.h"
#include "UiUi/Controllers/ViewController.h"
#include "UiUi/Views/ButtonGroup/ButtonGroupView.h"
#include "UiUi/Views/Checkbox/Checkbox.h"
#include "UiUi/Views/TextInput/TextInputView.h"
#include "UiUi/Views/Toast/ToastCenter.h"

#include "UiUi/Colors/Color.h"
#include "UiUi/Text/Font/Font.h"

#include <algorithm>
#include <cmath>

namespace momui {
namespace {

class CenteredLabelView final : public uiui::View {
    public:
    explicit CenteredLabelView(std::string text) {
        setBackgroundColor(uiui::Color::secondarySystemBackground());
        setClipsToBounds(true);
        label_ = makeLabel(std::move(text), 16.0, uiui::FontWeight::Semibold);
        label_->setTextAlignment(uiui::TextAlignment::Center);
        addSubview(label_);
    }

    protected:
    void layoutSubviews() override {
        uiui::View::layoutSubviews();
        const auto bounds = this->bounds();
        label_->setFrame({12.0, 0.0, std::max(0.0, bounds.size.width - 24.0), bounds.size.height});
    }

    private:
    std::shared_ptr<uiui::Label> label_;
};

class GlassCardDemo final : public uiui::View {
    public:
    GlassCardDemo() {
        setClipsToBounds(false);
        card_ = std::make_shared<GlassCardView>(GlassCardView::Material::Regular);
        card_->setCornerRadius(22.0);
        addSubview(card_);

        title_ = makeLabel("GlassCardView · 自适应玻璃卡片", 15.0, uiui::FontWeight::Semibold);
        badge_ = std::make_shared<BadgeView>(BadgeView::Size::Small);
        badge_->setText("LIVE");
        badge_->setFlowText(true);
        auto &content = card_->contentView();
        content->addSubview(title_);
        content->addSubview(badge_);
    }

    protected:
    void layoutSubviews() override {
        uiui::View::layoutSubviews();
        const auto bounds = this->bounds();
        card_->setFrame({0.0, 0.0, bounds.size.width, bounds.size.height});
        title_->setFrame({16.0, 18.0, std::max(0.0, bounds.size.width - 104.0), 22.0});
        badge_->setFrame({std::max(16.0, bounds.size.width - 76.0), 16.0, 60.0, 26.0});
    }

    private:
    std::shared_ptr<GlassCardView> card_;
    std::shared_ptr<uiui::Label> title_;
    std::shared_ptr<BadgeView> badge_;
};

class RevealDemo final : public uiui::View {
    public:
    RevealDemo() {
        setClipsToBounds(false);
        reveal_ = std::make_shared<GlassRevealView>();
        auto content = std::make_shared<CenteredLabelView>("GlassRevealView · 顶部揭示内容");
        reveal_->setContentView(content);
        addSubview(reveal_);

        toggle_ = makeButton("展开 / 收起揭示", [this]() {
            reveal_->setRevealed(!reveal_->isRevealed(), true);
        });
        addSubview(toggle_);
    }

    protected:
    void layoutSubviews() override {
        uiui::View::layoutSubviews();
        const auto bounds = this->bounds();
        const double buttonWidth = 132.0;
        reveal_->setFrame({0.0, 0.0, std::max(0.0, bounds.size.width - buttonWidth - 8.0), bounds.size.height});
        toggle_->setFrame({std::max(0.0, bounds.size.width - buttonWidth), 12.0, buttonWidth, 40.0});
    }

    private:
    static std::shared_ptr<uiui::Button> makeButton(std::string title, std::function<void()> action) {
        auto button = std::make_shared<uiui::Button>(uiui::ButtonType::Custom);
        uiui::ButtonConfiguration config;
        config.title = std::move(title);
        config.style = uiui::ButtonConfiguration::Style::Tinted;
        config.fontSize = 13.0;
        config.cornerRadius = 12.0;
        button->setConfiguration(config);
        button->addAction([action](std::shared_ptr<uiui::Control>) {
            if (action) {
                action();
            }
        }, uiui::ControlEvent::TouchUpInside);
        return button;
    }

    std::shared_ptr<GlassRevealView> reveal_;
    std::shared_ptr<uiui::Button> toggle_;
};


class P0ActionsDemo final : public uiui::View {
    public:
    P0ActionsDemo() {
        auto button = [](std::string title, std::function<void()> action) {
            auto result = std::make_shared<uiui::Button>(uiui::ButtonType::Custom);
            uiui::ButtonConfiguration config;
            config.title = std::move(title);
            config.style = uiui::ButtonConfiguration::Style::Tinted;
            config.fontSize = 13.0;
            config.cornerRadius = 14.0;
            result->setConfiguration(config);
            result->addAction([action](std::shared_ptr<uiui::Control>) {
                if (action) {
                    action();
                }
            }, uiui::ControlEvent::TouchUpInside);
            return result;
        };
        toastButton_ = button("显示 Toast", [this]() {
            auto host = window();
            if (!host) {
                return;
            }
            uiui::ToastOptions options;
            options.title = "ToastCenter";
            options.message = "玻璃轻提示已弹出，可撤销";
            options.actionTitle = "撤销";
            options.action = [] {};
            uiui::ToastCenter::shared().show(host, std::move(options));
        });
        popoverButton_ = button("显示 Popover", [this]() {
            presentPopover();
        });
        addSubview(toastButton_);
        addSubview(popoverButton_);
    }

    protected:
    void layoutSubviews() override {
        uiui::View::layoutSubviews();
        const auto bounds = this->bounds();
        const double gap = 10.0;
        const double columnWidth = std::max(0.0, (bounds.size.width - gap) / 2.0);
        toastButton_->setFrame({0.0, 0.0, columnWidth, bounds.size.height});
        popoverButton_->setFrame({columnWidth + gap, 0.0, columnWidth, bounds.size.height});
    }

    private:
    void presentPopover() {
        const auto presenter = viewControllerForAncestor();
        if (!presenter) {
            return;
        }
        auto root = std::make_shared<uiui::View>();
        root->setBackgroundColor(uiui::Color::clear());
        auto label = makeLabel("PopoverPresentationController 锚定玻璃浮层", 13.0, uiui::FontWeight::Medium);
        label->setFrame({12.0, 20.0, 216.0, 24.0});
        root->addSubview(label);
        auto controller = std::make_shared<uiui::ViewController>();
        controller->setView(root);
        controller->setModalPresentationStyle(uiui::PresentationStyle::Popover);
        controller->setPreferredContentSize({240.0, 64.0});
        auto popover = controller->popoverPresentationController();
        if (!popover) {
            return;
        }
        popover->setSourceView(popoverButton_);
        popover->setSourceRect({0.0, 0.0, std::max(1.0, popoverButton_->bounds().size.width), std::max(1.0, popoverButton_->bounds().size.height)});
        popover->setPermittedArrowDirections(uiui::PopoverArrowDirection::Any);
        popover->setPreferredContentSize({240.0, 64.0});
        popover->setCornerRadius(16.0);
        popover->setDismissOnOutsideTap(true);
        popover->setGlassStyle(uiui::GlassEffectStyle::Regular);
        popoverController_ = controller;
        popover_ = popover;
        try {
            presenter->present(controller, true, {});
        } catch (...) {
            popoverController_.reset();
            popover_.reset();
        }
    }

    std::shared_ptr<uiui::Button> toastButton_;
    std::shared_ptr<uiui::Button> popoverButton_;
    std::shared_ptr<uiui::ViewController> popoverController_;
    std::shared_ptr<uiui::PopoverPresentationController> popover_;
};

} // namespace

ComponentShowcaseView::ComponentShowcaseView() {
    setClipsToBounds(true);

    headerTitle_ = makeLabel("组件演示 · KitGallery", 20.0, uiui::FontWeight::Bold);
    headerSubtitle_ = makeLabel("Phase 1 / 2 / 3 · 液态玻璃组件在线演示与截图入口", 12.0, uiui::FontWeight::Regular, uiui::Color::secondaryLabel());
    addSubview(headerTitle_);
    addSubview(headerSubtitle_);

    screenshotButton_ = makeHeaderButton("截图", [this]() {
        if (onEvent_) {
            onEvent_("componentShowcaseScreenshot");
        }
    });
    closeButton_ = makeHeaderButton("关闭", [this]() {
        if (onEvent_) {
            onEvent_("componentShowcaseClose");
        }
    });
    addSubview(screenshotButton_);
    addSubview(closeButton_);

    scroll_ = std::make_shared<uiui::ScrollView>();
    scroll_->setBackgroundColor(uiui::Color::clear());
    scroll_->setAlwaysBounceVertical(true);
    scroll_->setShowsVerticalScrollIndicator(true);
    scroll_->setContentInsetAdjustmentBehavior(uiui::ScrollViewContentInsetAdjustmentBehavior::Never);
    addSubview(scroll_);

    content_ = std::make_shared<uiui::View>();
    content_->setBackgroundColor(uiui::Color::clear());
    scroll_->addSubview(content_);

    // 0. P0 interactive controls (text input / checkbox / shared-glass button group / toast / popover).
    auto input = std::make_shared<uiui::TextInputView>();
    input->setPlaceholder("TextInputView · 输入文本或校验提示");
    input->setShowsClearButton(true);
    std::weak_ptr<uiui::TextInputView> weakInput = input;
    input->setOnTextChanged([weakInput](const std::string &text) {
        if (auto view = weakInput.lock()) {
            view->setValidationMessage(text.size() > 32 ? "最多 32 个字节（演示校验抖动）" : "");
        }
    });
    addSection("TextInputView · 清除按钮 / 输入事件 / 校验提示", input, 72.0);

    auto checkbox = std::make_shared<uiui::Checkbox>();
    checkbox->setTitle("Checkbox · 勾选 / 混合态 / 禁用态");
    checkbox->setAllowsMixedState(true);
    checkbox->setChecked(false, false);
    addSection("Checkbox · 玻璃勾选盖帽与三态", checkbox, 44.0);

    auto group = std::make_shared<uiui::ButtonGroupView>(uiui::ButtonGroupView::Orientation::Horizontal);
    group->setItems({{"收藏", true}, {"分享", true}, {"更多", true}});
    group->setItemHeight(44.0);
    group->setCornerRadius(16.0);
    group->setOnItemActivated([](size_t) {});
    addSection("ButtonGroupView · 单层共享玻璃动作组", group, 48.0);

    addSection("ToastCenter / PopoverPresentationController · 顶层轻提示与锚定浮层", std::make_shared<P0ActionsDemo>(), 44.0);

    // 1. SearchFieldView: live query/result state.
    auto search = std::make_shared<SearchFieldView>();
    search->setPlaceholder("搜索组件、设置项或作品");
    search->setScopes({"全部", "视频", "订阅"});
    search->setDebounceInterval(0.15);
    search->setEmptyText("输入关键词查看结果列表");
    search->setExpanded(false);
    std::weak_ptr<SearchFieldView> weakSearch = search;
    search->setOnQueryChanged([weakSearch](const std::string &text, size_t scope) {
        if (auto view = weakSearch.lock()) {
            if (text.empty()) {
                view->setResults({});
                return;
            }
            std::vector<SearchResultItem> items;
            items.push_back({"demo-" + text, "搜索演示：" + text, scope == 0 ? "全部范围" : "限定范围", "演示", ""});
            view->setResults(std::move(items));
            view->setExpanded(true);
        }
    });
    addSection("SearchFieldView · 多范围搜索 / 防抖 / 加载 / 空态", search, 110.0);

    // 2. SelectButton + SelectListPanel.
    auto select = std::make_shared<SelectButton>();
    select->setOptions({
        {"all", "全部来源", "分组 A", false},
        {"local", "本地媒体", "分组 A", false},
        {"cloud", "订阅云端", "分组 B", false},
        {"disabled", "不可用项", "分组 B", true},
    });
    select->setSelectedIndex(0);
    select->setSearchable(true);
    select->setPlaceholder("选择来源");
    addSection("SelectButton / SelectListPanel · 单选 / 多选 / 搜索 / 禁用项", select, 54.0);

    // 3. SlideToConfirmView (async confirm completes immediately in demo).
    auto slide = std::make_shared<SlideToConfirmView>("滑动确认执行操作");
    slide->setOnConfirm([](std::function<void(bool)> completion) {
        if (completion) {
            completion(true);
        }
    });
    addSection("SlideToConfirmView · 拖拽阈值 / 回弹 / 异步成功态", slide, 64.0);

    // 4. ActionButtonView.
    auto action = std::make_shared<ActionButtonView>("异步操作按钮");
    action->setIconFlow(true);
    action->setAutoResetOnSuccess(true);
    action->setOnAction([](ActionButtonView::Completion completion) {
        if (completion) {
            completion(true);
        }
    });
    addSection("ActionButtonView · 待处理 / 成功 / 错误与防重复提交", action, 56.0);

    // 5. AccordionView.
    auto accordion = std::make_shared<AccordionView>("AccordionView · 折叠面板");
    accordion->setSubtitle("点击标题展开或收起");
    auto accordionContent = makeLabel("内容区域随 SpringState 高度展开，快速切换会重定向同一弹簧。", 13.0, uiui::FontWeight::Regular, uiui::Color::secondaryLabel());
    accordionContent->setNumberOfLines(2);
    accordion->setContentView(accordionContent);
    addSection("AccordionView · 受 Spring 驱动的展开 / 收起", accordion, 118.0);

    // 6. DateReelView.
    auto date = std::make_shared<DateReelView>(DateReelView::Mode::Date);
    date->setYearRange(2000, 2035);
    date->setDate(2027, 1, 1, false);
    addSection("DateReelView · 闰年 / 月份天数 / 范围钳制语义", date, 126.0);

    // 7. CounterView.
    auto counter = std::make_shared<CounterView>(3.0);
    counter->setRange(0.0, 99.0);
    counter->setStep(1.0);
    addSection("CounterView · 加减步进与滚动数值动画", counter, 52.0);

    // 8. CarouselView.
    auto carousel = std::make_shared<CarouselView>();
    carousel->setPages({
        std::make_shared<CenteredLabelView>("Carousel 1 / 3"),
        std::make_shared<CenteredLabelView>("Carousel 2 / 3"),
        std::make_shared<CenteredLabelView>("Carousel 3 / 3"),
    });
    carousel->setShowsPageControl(true);
    carousel->setShowsArrows(true);
    addSection("CarouselView · 横向分页 / 循环 / 自动播放 / 页控", carousel, 160.0);

    // 9. GlassCardView + BadgeView + GlassEnvironment optics.
    addSection("GlassCardView / BadgeView · Regular 玻璃与流光徽章", std::make_shared<GlassCardDemo>(), 104.0);

    // 10. GlassTextSwap.
    auto swap = std::make_shared<GlassTextSwap>();
    swap->setText("GlassTextSwap · 标题切换即刻生效");
    addSection("GlassTextSwap · 旧标签上浮淡出 / 新标签下方上浮", swap, 44.0);

    // 11. GlassRevealView.
    addSection("GlassRevealView · 顶部揭示与遮罩展开", std::make_shared<RevealDemo>(), 86.0);

    // 12. GlassDialogController.
    auto dialogButton = makeHeaderButton("打开 GlassDialogController", [this]() {
        presentInteractiveDialog();
    });
    addSection("GlassDialogController · Alert / ActionSheet 与文本输入", dialogButton, 48.0);

    // 12.5 第七十六轮：LiquidDroid 对标增强组件（取色 / 日历 / 时长 / 搜索令牌 / 页面骨架）。
    auto colorPicker = std::make_shared<ColorPickerView>();
    colorPicker->setColor(uiui::Color(0.04f, 0.52f, 1.0f, 1.0f));
    addSection("ColorPickerView · HSV 二维取色板 / 色相滑杆 / Hex 预览", colorPicker, 236.0);

    auto calendar = std::make_shared<CalendarView>();
    calendar->setSelectedDate(DateValue{2027, 1, 1, 0, 0});
    addSection("CalendarView · 7×6 月历网格 / 闰年与日期钳制", calendar, 326.0);

    auto tokenSearch = std::make_shared<SearchTokenView>();
    tokenSearch->setPlaceholder("输入关键词，令牌在输入框上方");
    tokenSearch->addToken("4K");
    tokenSearch->addToken("2026");
    addSection("SearchTokenView · 可移除搜索令牌与输入框", tokenSearch, 82.0);

    auto floatingSearch = std::make_shared<FloatingSearchView>();
    floatingSearch->setPlaceholder("浮动搜索（点击展开）");
    addSection("FloatingSearchView · 玻璃胶囊 / 点击展开 SearchFieldView", floatingSearch, 46.0);

    auto monthPicker = std::make_shared<MonthYearPickerView>();
    monthPicker->setValue(2027, 1, false);
    addSection("MonthYearPickerView · 年/月双列滚轮", monthPicker, 180.0);

    auto durationPicker = std::make_shared<DurationPickerView>(DurationPickerView::Mode::Countdown);
    durationPicker->setDurationSeconds(3660, false);
    addSection("DurationPickerView · 倒计时(时/分) / 计时器(时/分/秒)", durationPicker, 180.0);

    auto dock = std::make_shared<GlassDockView>();
    dock->setItems({{"⌂", "首页"}, {"▦", "分类"}, {"★", "收藏"}, {"☰", "设置"}});
    dock->setSelectedIndex(0);
    addSection("GlassDockView · 单层玻璃浮动 Dock / 选中指示", dock, 66.0);

    auto listPage = std::make_shared<GlassListPageView>();
    listPage->setTitle("GlassListPageView");
    listPage->setSubtitle("GlassToolbar + 列表行骨架");
    listPage->setItems({"取色与画板", "日历与时长", "搜索与令牌"});
    addSection("GlassListPageView · 工具栏 / 玻璃列表页骨架", listPage, 220.0);

    // 13. Static capability rows for the remaining animators/effects (all compiled and unit-tested;
    //     transitions are driven by controller transitions, press/pull/droplet by gesture playback).
    auto motionNote = makeLabel(
        "GlassPressEffect 0.965 · GlassPullStretch 0.16 · DropletMorph SDF · "
        "MenuPresentationAnimator 0.24s · SweepTransitionAnimator 0.48s · ZoomTransitionController 0.42s",
        12.0,
        uiui::FontWeight::Regular,
        uiui::Color::secondaryLabel()
    );
    motionNote->setNumberOfLines(3);
    addSection("玻璃动效与转场族 · 参数与状态机已接入组件库", motionNote, 62.0);

    auto opticsNote = makeLabel(
        "GlassOptics：regular refraction 6 / pressed 37 · dispersion 0.12 · rim 0.55 · "
        "GlassEnvironment 语义：常规 / Clear / 按压 / 磨砂，DPR 缩放与 5Hz 低频自适应",
        12.0,
        uiui::FontWeight::Regular,
        uiui::Color::secondaryLabel()
    );
    opticsNote->setNumberOfLines(3);
    addSection("GlassOptics / GlassEnvironment · 光学微调参数源", opticsNote, 62.0);

    didBuild_ = true;
}

std::shared_ptr<uiui::Button> ComponentShowcaseView::makeHeaderButton(
    const std::string &title,
    std::function<void()> action
) {
    auto button = std::make_shared<uiui::Button>(uiui::ButtonType::Custom);
    uiui::ButtonConfiguration config;
    config.title = title;
    config.style = uiui::ButtonConfiguration::Style::Tinted;
    config.fontSize = 13.0;
    config.cornerRadius = 14.0;
    button->setConfiguration(config);
    button->addAction([action](std::shared_ptr<uiui::Control>) {
        if (action) {
            action();
        }
    }, uiui::ControlEvent::TouchUpInside);
    return button;
}

void ComponentShowcaseView::addSection(
    std::string title,
    std::shared_ptr<uiui::View> demo,
    double height
) {
    auto titleLabel = makeLabel(std::move(title), 12.0, uiui::FontWeight::Medium, uiui::Color::secondaryLabel());
    content_->addSubview(titleLabel);
    if (demo) {
        content_->addSubview(demo);
    }
    sections_.push_back(Section{std::move(title), std::move(demo), std::move(titleLabel), height});
}

double ComponentShowcaseView::contentHeight() const {
    double total = 12.0;
    for (const auto &section : sections_) {
        total += 22.0 + section.height + 18.0;
    }
    return total + 24.0;
}

void ComponentShowcaseView::presentInteractiveDialog() {
    const auto presenter = viewControllerForAncestor();
    if (!presenter) {
        return;
    }
    auto dialog = GlassDialogController::create(
        "GlassDialogController",
        "Alert 样式玻璃弹窗，带文本输入与默认 / 取消 / 破坏性按钮。",
        GlassDialogController::Style::Alert
    );
    dialog->setTextFieldPlaceholder("输入演示文本", "MOM");
    dialog->addAction("取消", GlassDialogController::ButtonRole::Cancel);
    dialog->addAction("确定", GlassDialogController::ButtonRole::Default, [] {});
    dialog->addAction("破坏性操作", GlassDialogController::ButtonRole::Destructive, [] {});
    presenter->present(dialog, true, {});
}

void ComponentShowcaseView::didMoveToWindow() {
    uiui::View::didMoveToWindow();
    if (window()) {
        setNeedsLayout();
    }
}

void ComponentShowcaseView::layoutSubviews() {
    uiui::View::layoutSubviews();
    const auto bounds = this->bounds();
    const double width = bounds.size.width;
    const double height = bounds.size.height;
    const auto safe = safeAreaInsets();
    const double top = safe.top + 10.0;
    const double margin = 16.0;

    headerTitle_->setFrame({margin, top, std::max(0.0, width - 200.0), 26.0});
    headerSubtitle_->setFrame({margin, top + 26.0, std::max(0.0, width - 200.0), 18.0});
    const double buttonY = top + 4.0;
    const double closeWidth = 58.0;
    const double screenshotWidth = 58.0;
    screenshotButton_->setFrame({width - margin - closeWidth - screenshotWidth - 8.0, buttonY, screenshotWidth, 34.0});
    closeButton_->setFrame({width - margin - closeWidth, buttonY, closeWidth, 34.0});

    const double scrollTop = top + 52.0;
    const double scrollHeight = std::max(0.0, height - scrollTop - safe.bottom);
    scroll_->setFrame({0.0, scrollTop, width, scrollHeight});
    const double pageHeight = contentHeight();
    content_->setFrame({0.0, 0.0, width, pageHeight});
    scroll_->setContentSize({width, pageHeight});

    double y = 12.0;
    for (auto &section : sections_) {
        const double innerWidth = std::max(0.0, width - margin * 2.0);
        if (section.titleLabel) {
            section.titleLabel->setFrame({margin, y, innerWidth, 18.0});
        }
        y += 22.0;
        if (section.demo) {
            section.demo->setFrame({margin, y, innerWidth, section.height});
        }
        y += section.height + 18.0;
    }
}

} // namespace momui
