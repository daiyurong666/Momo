#include "SearchBarView.h"
#include "GlassStyleKit.h"
#include "PressFeedbackTapGestureRecognizer.h"
#include "../SettingsIcons.h"

#include "UiUi/Gestures/TapGestureRecognizer/TapGestureRecognizer.h"

#include <algorithm>
#include <cmath>
#include <utility>

namespace momui {

class SearchBarView::TapTarget {
    public:
    std::function<void()> onTap;
    void fire() {
        if (onTap) onTap();
    }
};

class SearchBarView::RetainingTapGestureRecognizer final : public PressFeedbackTapGestureRecognizer {
    public:
    RetainingTapGestureRecognizer() : PressFeedbackTapGestureRecognizer() {}
    void holdTarget(const std::shared_ptr<TapTarget> &target) { target_ = target; }

    private:
    std::shared_ptr<TapTarget> target_;
};

SearchBarView::SearchBarView() {
    surface_ = makeGlassSurface(uiui::GlassEffectStyle::Regular, cornerRadius_, true);
    surface_->setClipsToBounds(true);
    addSubview(surface_);

    iconView_ = std::make_shared<uiui::ImageView>(settingsui::iconImage(settingsui::IconName::Scope));
    iconView_->setContentGravity(ipr::ContentGravity::ResizeAspect);
    iconView_->setTintColor(uiui::Color::label());
    iconView_->setUserInteractionEnabled(false);
    surface_->contentView()->addSubview(iconView_);

    label_ = makeLabel("", 14.0, uiui::FontWeight::Regular, uiui::Color::placeholderText());
    label_->setNumberOfLines(1);
    label_->setLineBreakMode(uiui::LineBreakMode::TruncatingTail);
    label_->setUserInteractionEnabled(false);
    surface_->contentView()->addSubview(label_);

    clearHit_ = std::make_shared<uiui::View>();
    clearHit_->setBackgroundColor(uiui::Color());
    clearIcon_ = std::make_shared<uiui::ImageView>(settingsui::iconImage(settingsui::IconName::Xmark));
    clearIcon_->setContentGravity(ipr::ContentGravity::ResizeAspect);
    clearIcon_->setTintColor(uiui::Color::label());
    clearIcon_->setUserInteractionEnabled(false);
    clearHit_->addSubview(clearIcon_);
    surface_->contentView()->addSubview(clearHit_);

    installTap(surface_, [this]() {
        if (onActivate_) onActivate_();
    });
    installTap(clearHit_, [this]() {
        if (onClear_) onClear_();
    });
    refreshAppearance();
}

void SearchBarView::installTap(const std::shared_ptr<uiui::View> &view, std::function<void()> callback) {
    if (!view) return;
    auto target = std::make_shared<TapTarget>();
    target->onTap = std::move(callback);
    auto tap = std::make_shared<RetainingTapGestureRecognizer>();
    tap->holdTarget(target);
    tap->addTarget(target, &TapTarget::fire);
    view->addGestureRecognizer(tap);
}

void SearchBarView::setPlaceholder(std::string placeholder) {
    placeholder_ = std::move(placeholder);
    refreshAppearance();
}

void SearchBarView::setText(std::string text) {
    text_ = std::move(text);
    refreshAppearance();
}

void SearchBarView::setIconImage(std::shared_ptr<const uiui::Image> image, double side) {
    if (!image) return;
    iconView_->setImage(std::move(image));
    iconSide_ = side;
    setNeedsLayout();
}

void SearchBarView::setClearImage(std::shared_ptr<const uiui::Image> image, double side) {
    if (!image) return;
    clearIcon_->setImage(std::move(image));
    clearSide_ = side;
    setNeedsLayout();
}

void SearchBarView::setCornerRadius(double radius) {
    cornerRadius_ = std::max(0.0, radius);
    surface_->setContinuousCornerRadius(cornerRadius_);
}

void SearchBarView::setShowsClearButton(bool shows) {
    showsClear_ = shows;
    refreshAppearance();
}

void SearchBarView::setOnActivate(std::function<void()> callback) {
    onActivate_ = std::move(callback);
}

void SearchBarView::setOnClear(std::function<void()> callback) {
    onClear_ = std::move(callback);
}

void SearchBarView::refreshAppearance() {
    if (!label_ || !clearHit_) return;
    const bool empty = text_.empty();
    label_->setText(empty ? placeholder_ : text_);
    label_->setTextColor(empty ? uiui::Color::placeholderText() : uiui::Color::label());
    clearHit_->setHidden(!showsClear_ || empty);
    setNeedsLayout();
}

ipr::Size SearchBarView::sizeThatFits(ipr::Size availableSize) const {
    return {std::max(0.0, availableSize.width), 44.0};
}

void SearchBarView::layoutSubviews() {
    const auto rect = bounds();
    const double width = std::max(0.0, rect.size.width);
    const double height = std::max(0.0, rect.size.height);
    if (surface_) {
        surface_->setFrame({0.0, 0.0, width, height});
        surface_->setContinuousCornerRadius(std::min(cornerRadius_, height * 0.5));
    }
    const double iconY = (height - iconSide_) * 0.5;
    if (iconView_) {
        iconView_->setFrame({14.0, iconY, iconSide_, iconSide_});
    }
    const bool hasClear = showsClear_ && !text_.empty();
    const double clearHitSize = 32.0;
    const double textLeft = 14.0 + iconSide_ + 10.0;
    const double textRight = 12.0 + (hasClear ? clearHitSize : 0.0);
    if (label_) {
        label_->setFrame({textLeft, 0.0, std::max(0.0, width - textLeft - textRight), height});
    }
    if (clearHit_) {
        clearHit_->setFrame({width - clearHitSize - 6.0, (height - clearHitSize) * 0.5, clearHitSize, clearHitSize});
    }
    if (clearIcon_) {
        clearIcon_->setFrame({
            (clearHitSize - clearSide_) * 0.5,
            (clearHitSize - clearSide_) * 0.5,
            clearSide_,
            clearSide_,
        });
    }
}

} // namespace momui
