//
//  Created by MOM on 2027/01/01.
//

#include "UiUi/Views/ButtonGroup/ButtonGroupView.h"
#include "UiUi/Views/Button/Button.h"
#include "UiUi/Views/VisualEffectView/VisualEffectView.h"
#include "UiUi/VisualEffects/GlassEffect.h"

#include <algorithm>
#include <cmath>

namespace uiui {

namespace {
constexpr double kSeparatorThickness = 0.5;
}

ButtonGroupView::ButtonGroupView(Orientation orientation) : orientation_(orientation) {
    glass_ = std::make_shared<VisualEffectView>(GlassEffect::effectWithStyle(GlassEffectStyle::Regular));
    glass_->setUserInteractionEnabled(false);
    addSubview(glass_);
}

ButtonGroupView::~ButtonGroupView() = default;

void ButtonGroupView::setItems(std::vector<ButtonGroupItem> items) {
    items_ = std::move(items);
    if (selectedIndex_ && *selectedIndex_ >= items_.size()) {
        selectedIndex_.reset();
    }
    rebuildItems();
}

void ButtonGroupView::setItemEnabled(size_t index, bool enabled) {
    if (index >= items_.size() || items_[index].enabled == enabled) {
        return;
    }
    items_[index].enabled = enabled;
    if (index < buttons_.size() && buttons_[index]) {
        buttons_[index]->setEnabled(enabled);
    }
}

void ButtonGroupView::setSelectable(bool selectable) {
    if (selectable_ == selectable) {
        return;
    }
    selectable_ = selectable;
    if (!selectable_) {
        selectedIndex_.reset();
    } else if (!selectedIndex_ && !items_.empty()) {
        selectedIndex_ = 0;
    }
    applyColors();
}

void ButtonGroupView::setSelectedIndex(std::optional<size_t> index) {
    if (index && *index >= items_.size()) {
        index.reset();
    }
    if (selectedIndex_ == index) {
        return;
    }
    selectedIndex_ = index;
    applyColors();
}

void ButtonGroupView::setOnItemActivated(std::function<void(size_t)> callback) {
    onItemActivated_ = std::move(callback);
}

void ButtonGroupView::setOnSelectionChanged(std::function<void(size_t)> callback) {
    onSelectionChanged_ = std::move(callback);
}

void ButtonGroupView::setShowsSeparators(bool shows) {
    if (showsSeparators_ == shows) {
        return;
    }
    showsSeparators_ = shows;
    setNeedsLayout();
}

void ButtonGroupView::setItemHeight(double height) {
    const double clamped = std::max(44.0, height);
    if (itemHeight_ == clamped) {
        return;
    }
    itemHeight_ = clamped;
    setNeedsLayout();
}

void ButtonGroupView::setCornerRadius(double radius) {
    const double clamped = std::max(0.0, radius);
    if (cornerRadius_ == clamped) {
        return;
    }
    cornerRadius_ = clamped;
    setNeedsLayout();
}

void ButtonGroupView::setGlassStyle(GlassEffectStyle style) {
    if (glassStyle_ == style) {
        return;
    }
    glassStyle_ = style;
    glass_->setEffect(GlassEffect::effectWithStyle(style));
}

void ButtonGroupView::rebuildItems() {
    for (auto &button : buttons_) {
        if (button) {
            button->removeFromSuperview();
        }
    }
    for (auto &separator : separators_) {
        if (separator) {
            separator->removeFromSuperview();
        }
    }
    buttons_.clear();
    separators_.clear();

    if (showsSeparators_ && items_.size() > 1) {
        separators_.reserve(items_.size() - 1);
        for (size_t i = 0; i + 1 < items_.size(); ++i) {
            auto separator = std::make_shared<View>();
            separator->setBackgroundColor(Color::separator());
            separator->setUserInteractionEnabled(false);
            addSubview(separator);
            separators_.push_back(separator);
        }
    }

    buttons_.reserve(items_.size());
    const std::weak_ptr<View> weak = weak_from_this();
    for (size_t i = 0; i < items_.size(); ++i) {
        auto button = std::make_shared<Button>(ButtonType::Custom);
        button->setEnabled(items_[i].enabled);
        button->addAction([weak, i](std::shared_ptr<Control>) {
            if (auto self = std::static_pointer_cast<ButtonGroupView>(weak.lock())) {
                self->handleItemTap(i);
            }
        }, ControlEvent::TouchUpInside);
        addSubview(button);
        buttons_.push_back(button);
        applyItemConfiguration(i);
    }
    setNeedsLayout();
}

void ButtonGroupView::applyItemConfiguration(size_t index) {
    if (index >= buttons_.size() || index >= items_.size()) {
        return;
    }
    const bool selected = selectedIndex_ && *selectedIndex_ == index;
    ButtonConfiguration configuration;
    configuration.style = ButtonConfiguration::Style::Plain;
    configuration.title = items_[index].title;
    configuration.foregroundColor = selected ? tintColor() : Color::label();
    configuration.backgroundColor = selected ? Color::tintColor().withAlphaComponent(0.16f) : Color::clear();
    configuration.contentInsets = {8.0, 10.0, 8.0, 10.0};
    configuration.cornerRadius = 0.0;
    configuration.titleFont = Font::systemFont(16.0, selected ? FontWeight::Medium : FontWeight::Regular);
    configuration.titleAlignment = ButtonTitleAlignment::Center;
    buttons_[index]->setConfiguration(configuration);
    buttons_[index]->setEnabled(items_[index].enabled);
}

void ButtonGroupView::applyColors() {
    for (size_t i = 0; i < buttons_.size(); ++i) {
        applyItemConfiguration(i);
    }
}

void ButtonGroupView::handleItemTap(size_t index) {
    if (index >= items_.size() || !items_[index].enabled) {
        return;
    }
    if (selectable_) {
        selectedIndex_ = index;
        applyColors();
        if (onSelectionChanged_) {
            onSelectionChanged_(index);
        }
    }
    if (onItemActivated_) {
        onItemActivated_(index);
    }
}

ipr::Size ButtonGroupView::sizeThatFits(ipr::Size availableSize) const {
    const double count = static_cast<double>(items_.size());
    const double separator = (showsSeparators_ && items_.size() > 1)
        ? kSeparatorThickness * static_cast<double>(items_.size() - 1)
        : 0.0;
    if (orientation_ == Orientation::Horizontal) {
        const double fallbackWidth = std::max(1.0, count) * 88.0 + separator;
        const double width = availableSize.width > 0.0 ? availableSize.width : fallbackWidth;
        return {width, std::max(itemHeight_, count > 0.0 ? itemHeight_ : 0.0)};
    }
    const double fallbackWidth = 240.0;
    const double width = availableSize.width > 0.0 ? availableSize.width : fallbackWidth;
    const double height = count > 0.0 ? count * itemHeight_ + separator : itemHeight_;
    return {width, height};
}

void ButtonGroupView::layoutSubviews() {
    View::layoutSubviews();
    const auto bounds = this->bounds();
    glass_->setFrame({0.0, 0.0, bounds.size.width, bounds.size.height});
    glass_->setContinuousCornerRadius(cornerRadius_);

    const size_t count = items_.size();
    if (count == 0) {
        return;
    }
    const double width = bounds.size.width;
    const double height = bounds.size.height;
    const bool hasSeparators = showsSeparators_ && count > 1;
    const double sep = hasSeparators ? kSeparatorThickness : 0.0;
    const bool reversed = shouldReverseLayoutDirection() && orientation_ == Orientation::Horizontal;

    if (orientation_ == Orientation::Horizontal) {
        const double itemWidth = std::max(0.0, (width - sep * static_cast<double>(count - 1)) / static_cast<double>(count));
        for (size_t i = 0; i < buttons_.size(); ++i) {
            const size_t slot = reversed ? count - 1 - i : i;
            const double x = static_cast<double>(slot) * (itemWidth + sep);
            buttons_[i]->setFrame({x, 0.0, itemWidth, height});
        }
        for (size_t slot = 0; slot + 1 < count; ++slot) {
            if (slot < separators_.size() && separators_[slot]) {
                const double x = static_cast<double>(slot + 1) * itemWidth + static_cast<double>(slot) * sep;
                separators_[slot]->setFrame({x, 8.0, sep, std::max(0.0, height - 16.0)});
            }
        }
    } else {
        const double itemHeight = std::max(0.0, (height - sep * static_cast<double>(count - 1)) / static_cast<double>(count));
        for (size_t i = 0; i < buttons_.size(); ++i) {
            const double y = static_cast<double>(i) * (itemHeight + sep);
            buttons_[i]->setFrame({0.0, y, width, itemHeight});
        }
        for (size_t slot = 0; slot + 1 < count; ++slot) {
            if (slot < separators_.size() && separators_[slot]) {
                const double y = static_cast<double>(slot + 1) * itemHeight + static_cast<double>(slot) * sep;
                separators_[slot]->setFrame({10.0, y, std::max(0.0, width - 20.0), sep});
            }
        }
    }
}

void ButtonGroupView::tintColorDidChange() {
    View::tintColorDidChange();
    applyColors();
}

void ButtonGroupView::setSemanticContentAttribute(SemanticContentAttribute attribute) {
    View::setSemanticContentAttribute(attribute);
    for (auto &button : buttons_) {
        if (button) {
            button->setSemanticContentAttribute(attribute);
        }
    }
    setNeedsLayout();
}

} // namespace uiui
