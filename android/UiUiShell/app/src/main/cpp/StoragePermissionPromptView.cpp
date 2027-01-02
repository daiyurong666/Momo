// StoragePermissionPromptView.cpp — UiUi Liquid Glass 文件夹权限弹窗（iOS alert 样式）。
//
// 布局：全屏遮罩（0.28 浅色 / 0.46 深色）之上居中 320pt 圆角 34 的 UiUi 官方玻璃卡片；
// 卡片内为 52pt 文件夹图标圆底 + 17pt Semibold 标题 + 14pt 说明；
// 底部两个 48pt 高胶囊按钮与卡片同为 UiUi 官方玻璃（非嵌套：按钮是卡片同层兄弟，避免嵌套回退 Regular），
// 主按钮「开启权限」采用 systemBlue 实心胶囊 + 白色文字（iOS alert 的 preferred action 样式）。

#include "StoragePermissionPromptView.h"

#include "SettingsIcons.h"
#include "MOMDesignTokens.h"
#include "MOMLayoutMetrics.h"
#include "momui/PressFeedbackTapGestureRecognizer.h"

#include "UiUi/Animation/ViewAnimation/ViewAnimation.h"
#include "UiUi/Colors/Color.h"
#include "UiUi/Events/EventDispatcher.h"
#include "UiUi/Events/Timer/Timer.h"
#include "UiUi/Gestures/TapGestureRecognizer/TapGestureRecognizer.h"
#include "UiUi/Text/Font/Font.h"
#include "UiUi/Traits/TraitCollection.h"
#include "UiUi/Views/ImageView/ImageView.h"
#include "UiUi/Views/Label/Label.h"
#include "UiUi/Views/View/View.h"
#include "UiUi/Views/VisualEffectView/VisualEffectView.h"
#include "UiUi/VisualEffects/GlassEffect.h"

#include <algorithm>
#include <cmath>
#include <functional>
#include <memory>
#include <string>
#include <utility>

namespace {

using settingsui::IconName;
using uiui::Color;
using uiui::Font;
using uiui::FontWeight;
using uiui::ImageView;
using uiui::Label;
using uiui::View;
using uiui::VisualEffectView;

constexpr double kCardWidth = 320.0;
constexpr double kCardSideMargin = 44.0;
constexpr double kCardRadius = 34.0;
constexpr double kCardInset = 24.0;
constexpr double kIconSide = 52.0;
constexpr double kButtonHeight = 48.0;
constexpr double kButtonSpacing = 10.0;
constexpr double kCardBottomInset = 16.0;
constexpr double kShowDuration = 0.34;
const uiui::AnimationOptions kSpringOptions(1, false, false, false, true);

class TapTarget {
    public:
    std::function<void()> onTap;
    void fire() {
        if (onTap) onTap();
    }
};

// UiUi 手势 target 是 weak_ptr；由手势自身强持有回调 target，避免局部 shared_ptr 析构后点击失效。
class RetainingTapGestureRecognizer final : public momui::PressFeedbackTapGestureRecognizer {
    public:
    RetainingTapGestureRecognizer() : momui::PressFeedbackTapGestureRecognizer() {}
    void holdTarget(const std::shared_ptr<TapTarget> &target) { target_ = target; }

    private:
    std::shared_ptr<TapTarget> target_;
};

void addTap(const std::shared_ptr<View> &view, std::function<void()> onTap) {
    auto target = std::make_shared<TapTarget>();
    target->onTap = std::move(onTap);
    auto tap = std::make_shared<RetainingTapGestureRecognizer>();
    tap->holdTarget(target);
    tap->addTarget(target, &TapTarget::fire);
    view->addGestureRecognizer(tap);
}

std::shared_ptr<Label> makeLabel(
    const std::string &text, double size, FontWeight weight, Color color, size_t lines
) {
    auto label = std::make_shared<Label>();
    label->setText(text);
    label->setFont(mom::design::iosSystemFont(size, weight));
    label->setTextColor(color);
    label->setNumberOfLines(lines);
    label->setAdjustsFontForContentSizeCategory(true);
    if (lines == 1) {
        label->setAdjustsFontSizeToFitWidth(true);
        label->setMinimumScaleFactor(0.80);
    }
    if (lines > 1) {
        label->setLineBreakMode(uiui::LineBreakMode::WordWrapping);
        label->setTextAlignment(uiui::TextAlignment::Natural);
    } else {
        label->setTextAlignment(uiui::TextAlignment::Center);
    }
    label->setUserInteractionEnabled(false);
    return label;
}

std::shared_ptr<VisualEffectView> makeGlassSurface(double radius, bool interactive) {
    auto effect = uiui::GlassEffect::effectWithStyle(uiui::GlassEffectStyle::Regular);
    effect->setInteractive(interactive);
    auto view = std::make_shared<VisualEffectView>(effect);
    view->setContinuousCornerRadius(radius);
    return view;
}

std::string payloadValue(const std::string &payload, const std::string &key, const std::string &fallback) {
    const std::string prefix = key + "=";
    size_t start = 0;
    while (start <= payload.size()) {
        const size_t end = payload.find('\n', start);
        const std::string line = payload.substr(start, end == std::string::npos ? std::string::npos : end - start);
        if (line.rfind(prefix, 0) == 0) {
            return line.substr(prefix.size());
        }
        if (end == std::string::npos) break;
        start = end + 1;
    }
    return fallback;
}

} // namespace

// ---------------------------------------------------------------------------------------------
// StoragePermissionPromptView::Impl
// ---------------------------------------------------------------------------------------------

struct StoragePermissionPromptView::Impl {
    StoragePermissionPromptView *owner = nullptr;
    EventCallback onEvent;
    bool prepared = false;
    bool shown = false;
    uint64_t generation = 0;

    std::string title = "开启文件夹权限";
    std::string message = "允许 MOM 访问内部存储中的 mom 文件夹，用于保存日志、下载与备份文件。";
    std::string confirmTitle = "开启权限";
    std::string cancelTitle = "稍后再说";

    std::shared_ptr<VisualEffectView> card;
    std::shared_ptr<View> iconDisc;
    std::shared_ptr<ImageView> icon;
    std::shared_ptr<Label> titleLabel;
    std::shared_ptr<Label> messageLabel;
    std::shared_ptr<VisualEffectView> cancelButton;
    std::shared_ptr<Label> cancelLabel;
    std::shared_ptr<View> confirmButton;
    std::shared_ptr<Label> confirmLabel;

    // 最近一次 layout 结果，供 show() 在首帧 layout 前立即定位。
    double cardX = 0.0;
    double cardY = 0.0;
    double cardW = 0.0;
    double cardH = 0.0;

    void emit(const std::string &event) {
        if (onEvent) onEvent(event);
    }

    void prepare() {
        if (prepared || !owner) return;
        prepared = true;

        owner->setBackgroundColor(Color(0.0f, 0.0f, 0.0f, 0.28f));
        owner->setUserInteractionEnabled(false);

        // 背景遮罩点击 = 稍后再说。
        auto dimTarget = std::make_shared<TapTarget>();
        dimTarget->onTap = [this]() {
            if (!shown) return;
            hide(false);
            emit("later");
        };
        auto dimTap = std::make_shared<RetainingTapGestureRecognizer>();
        dimTap->holdTarget(dimTarget);
        dimTap->addTarget(dimTarget, &TapTarget::fire);
        owner->addGestureRecognizer(dimTap);

        card = makeGlassSurface(kCardRadius, false);
        card->setClipsToBounds(false);
        owner->addSubview(card);

        iconDisc = std::make_shared<View>();
        iconDisc->setBackgroundColor(Color::secondarySystemFill());
        iconDisc->setUserInteractionEnabled(false);
        iconDisc->layer()->setCornerRadius(kIconSide * 0.5);
        iconDisc->layer()->setCornerCurve(ipr::CornerCurve::Continuous);
        card->contentView()->addSubview(iconDisc);

        icon = std::make_shared<ImageView>(settingsui::iconImage(IconName::Folder));
        icon->setContentGravity(ipr::ContentGravity::ResizeAspect);
        icon->setTintColor(Color::systemBlue());
        icon->setUserInteractionEnabled(false);
        iconDisc->addSubview(icon);

        titleLabel = makeLabel(title, 17.0, FontWeight::Semibold, Color::label(), 0);
        card->contentView()->addSubview(titleLabel);

        messageLabel = makeLabel(message, 14.0, FontWeight::Regular, Color::secondaryLabel(), 0);
        card->contentView()->addSubview(messageLabel);

        // 取消：UiUi 官方玻璃胶囊（与卡片同层，不嵌套）。
        cancelButton = makeGlassSurface(kButtonHeight * 0.5, true);
        owner->addSubview(cancelButton);
        cancelLabel = makeLabel(cancelTitle, 15.0, FontWeight::Semibold, Color::label(), 1);
        cancelButton->contentView()->addSubview(cancelLabel);
        addTap(cancelButton, [this]() {
            if (!shown) return;
            hide(false);
            emit("later");
        });

        // 确认：iOS 主操作 systemBlue 实心胶囊 + 白色文字。
        confirmButton = std::make_shared<View>();
        confirmButton->setBackgroundColor(Color::systemBlue());
        confirmButton->setClipsToBounds(true);
        confirmButton->layer()->setCornerRadius(kButtonHeight * 0.5);
        confirmButton->layer()->setCornerCurve(ipr::CornerCurve::Continuous);
        owner->addSubview(confirmButton);
        confirmLabel = makeLabel(confirmTitle, 15.0, FontWeight::Semibold, Color::white(), 1);
        confirmButton->addSubview(confirmLabel);
        addTap(confirmButton, [this]() {
            if (!shown) return;
            // 统一走 hide(false)：清掉展示动画 generation 并复位 alpha，避免动画途中点击留下透明隐藏态。
            hide(false);
            emit("open");
        });
    }

    void applyPayload(const std::string &payload) {
        title = payloadValue(payload, "title", title);
        message = payloadValue(payload, "message", message);
        confirmTitle = payloadValue(payload, "confirm", confirmTitle);
        cancelTitle = payloadValue(payload, "cancel", cancelTitle);
        if (titleLabel) titleLabel->setText(title);
        if (messageLabel) messageLabel->setText(message);
        if (confirmLabel) confirmLabel->setText(confirmTitle);
        if (cancelLabel) cancelLabel->setText(cancelTitle);
    }

    void layoutPrompt() {
        if (!prepared || !owner) return;
        const auto bounds = owner->bounds();
        const double width = bounds.size.width;
        const double height = bounds.size.height;
        if (!(width > 0.0) || !(height > 0.0)) return;

        const bool dark = owner->traitCollection().userInterfaceStyle == uiui::UserInterfaceStyle::Dark;
        owner->setBackgroundColor(Color(0.0f, 0.0f, 0.0f, dark ? 0.46f : 0.28f));

        // 第六十一轮：权限弹窗按 Phone/Foldable/Pad 分档缩放内边距、图标与按钮，按钮高度保底 44pt。
        const auto metrics = mom::layout::metricsForCurrent(width, height);
        mom::layout::setActive(metrics);
        const double sideMargin = mom::layout::visual(kCardSideMargin);
        const double inset = mom::layout::visual(kCardInset);
        const double iconSide = mom::layout::visual(kIconSide);
        const double buttonHeight = mom::layout::controlHeight(kButtonHeight);
        const double buttonSpacing = mom::layout::visual(kButtonSpacing);
        const double bottomInset = mom::layout::visual(kCardBottomInset);
        const double panelW = std::min(mom::layout::visual(kCardWidth), std::max(240.0, width - sideMargin));
        const double innerW = std::max(1.0, panelW - inset * 2.0);
        const auto safe = owner->safeAreaInsets();

        const ipr::Size titleFitted = titleLabel->sizeThatFits({innerW, 400.0});
        const double titleH = std::max(22.0, std::ceil(titleFitted.height));
        const ipr::Size messageFitted = messageLabel->sizeThatFits({innerW, 1200.0});
        const double messageH = std::max(20.0, std::ceil(messageFitted.height));
        const double headerTop = mom::layout::visual(22.0);
        const double titleTop = headerTop + iconSide + mom::layout::visual(12.0);
        const double messageTop = titleTop + titleH + mom::layout::visual(8.0);
        const double buttonsTop = messageTop + messageH + mom::layout::visual(18.0);
        const double panelH = buttonsTop + buttonHeight + bottomInset;

        cardW = panelW;
        cardH = panelH;
        cardX = (width - panelW) * 0.5;
        const double minY = safe.top + 20.0;
        const double maxY = std::max(minY, height - safe.bottom - panelH - 20.0);
        cardY = std::clamp((height - panelH) * 0.5, minY, maxY);

        card->setFrame({cardX, cardY, cardW, cardH});
        card->setContinuousCornerRadius(mom::layout::radius(kCardRadius));
        cancelButton->setContinuousCornerRadius(buttonHeight * 0.5);
        confirmButton->layer()->setCornerRadius(buttonHeight * 0.5);

        iconDisc->setFrame({(cardW - iconSide) * 0.5, headerTop, iconSide, iconSide});
        const double glyphInset = iconSide * (15.0 / kIconSide);
        icon->setFrame({glyphInset, glyphInset, iconSide - glyphInset * 2.0, iconSide - glyphInset * 2.0});

        titleLabel->setFrame({inset, titleTop, innerW, titleH});
        messageLabel->setFrame({inset, messageTop, innerW, messageH});

        const double buttonW = std::max(1.0, (innerW - buttonSpacing) * 0.5);
        const double cancelX = cardX + inset;
        const double confirmX = cancelX + buttonW + buttonSpacing;
        const double buttonsY = cardY + buttonsTop;
        cancelButton->setFrame({cancelX, buttonsY, buttonW, buttonHeight});
        cancelLabel->setFrame({0.0, 0.0, buttonW, buttonHeight});
        confirmButton->setFrame({confirmX, buttonsY, buttonW, buttonHeight});
        confirmLabel->setFrame({0.0, 0.0, buttonW, buttonHeight});
    }

    void show(const std::string &payload) {
        if (!prepared) return;
        applyPayload(payload);
        layoutPrompt();
        if (shown) {
            owner->setNeedsLayout();
            return;
        }
        shown = true;
        const uint64_t token = ++generation;
        owner->setHidden(false);
        owner->setUserInteractionEnabled(true);
        owner->setAlpha(0.0);
        card->setAlpha(0.0);
        cancelButton->setAlpha(0.0);
        confirmButton->setAlpha(0.0);

        const std::weak_ptr<View> weakOwner = owner->weak_from_this();
        const auto cardRef = card;
        const auto cancelRef = cancelButton;
        const auto confirmRef = confirmButton;
        uiui::View::animateSpring(
            kShowDuration,
            0.16,
            0.0,
            0.0,
            kSpringOptions,
            [cardRef, cancelRef, confirmRef, weakOwner]() {
                if (const auto strong = weakOwner.lock()) strong->setAlpha(1.0);
                cardRef->setAlpha(1.0);
                cancelRef->setAlpha(1.0);
                confirmRef->setAlpha(1.0);
            },
            [weakOwner, token](bool) {
                const auto strong = weakOwner.lock();
                if (!strong) return;
                if (const auto prompt = std::dynamic_pointer_cast<StoragePermissionPromptView>(strong)) {
                    if (!prompt->impl_ || token != prompt->impl_->generation || !prompt->impl_->shown) return;
                    prompt->setNeedsLayout();
                }
            }
        );
    }

    void hide(bool animated) {
        if (!prepared || !shown) return;
        shown = false;
        const uint64_t token = ++generation;
        owner->setUserInteractionEnabled(false);
        if (!animated) {
            owner->setHidden(true);
            owner->setAlpha(1.0);
            card->setAlpha(1.0);
            cancelButton->setAlpha(1.0);
            confirmButton->setAlpha(1.0);
            return;
        }
        const std::weak_ptr<View> weakOwner = owner->weak_from_this();
        const auto cardRef = card;
        const auto cancelRef = cancelButton;
        const auto confirmRef = confirmButton;
        uiui::View::animateSpring(
            0.22,
            0.04,
            0.0,
            0.0,
            kSpringOptions,
            [weakOwner, cardRef, cancelRef, confirmRef]() {
                if (const auto strong = weakOwner.lock()) strong->setAlpha(0.0);
                cardRef->setAlpha(0.0);
                cancelRef->setAlpha(0.0);
                confirmRef->setAlpha(0.0);
            },
            [weakOwner, token](bool) {
                const auto strong = weakOwner.lock();
                if (!strong) return;
                if (const auto prompt = std::dynamic_pointer_cast<StoragePermissionPromptView>(strong)) {
                    if (!prompt->impl_ || token != prompt->impl_->generation || prompt->impl_->shown) return;
                    prompt->setHidden(true);
                    prompt->setAlpha(1.0);
                    prompt->impl_->card->setAlpha(1.0);
                    prompt->impl_->cancelButton->setAlpha(1.0);
                    prompt->impl_->confirmButton->setAlpha(1.0);
                }
            }
        );
    }
};

StoragePermissionPromptView::StoragePermissionPromptView(EventCallback onEvent)
    : impl_(std::make_unique<Impl>()) {
    impl_->owner = this;
    impl_->onEvent = std::move(onEvent);
}

StoragePermissionPromptView::~StoragePermissionPromptView() = default;

void StoragePermissionPromptView::prepare() {
    impl_->prepare();
}

void StoragePermissionPromptView::show(const std::string &payload) {
    impl_->show(payload);
}

void StoragePermissionPromptView::hide(bool animated) {
    impl_->hide(animated);
}

bool StoragePermissionPromptView::isShown() const {
    return impl_ && impl_->shown;
}

bool StoragePermissionPromptView::handleBack() {
    if (!impl_ || !impl_->shown) return false;
    impl_->hide(false);
    impl_->emit("later");
    return true;
}

void StoragePermissionPromptView::layoutSubviews() {
    View::layoutSubviews();
    impl_->layoutPrompt();
}
