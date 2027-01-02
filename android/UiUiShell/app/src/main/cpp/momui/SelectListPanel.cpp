#include "SelectListPanel.h"
#include <algorithm>
#include <cmath>

namespace momui {

SelectListPanel::SelectListPanel() {
    setClipsToBounds(false);
    glass_ = makeGlassSurface(uiui::GlassEffectStyle::Regular, 20.0, false);
    addSubview(glass_);
    auto content = glass_->contentView();

    searchField_ = std::make_shared<uiui::TextInputView>();
    searchField_->setPlaceholder("Search");
    searchField_->setShowsClearButton(true);
    searchField_->setOnTextChanged([this](const std::string &text) {
        query_ = text;
        applyFilter();
    });
    searchField_->setHidden(true);
    content->addSubview(searchField_);

    rowsContainer_ = std::make_shared<uiui::ScrollView>();
    rowsContainer_->setClipsToBounds(true);
    rowsContainer_->setShowsVerticalScrollIndicator(false);
    rowsContainer_->setShowsHorizontalScrollIndicator(false);
    rowsContainer_->setAlwaysBounceVertical(true);
    rowsContainer_->setContentInsetAdjustmentBehavior(
        uiui::ScrollViewContentInsetAdjustmentBehavior::Never
    );
    content->addSubview(rowsContainer_);

    emptyLabel_ = makeLabel(emptyText_, 14.0, uiui::FontWeight::Regular, uiui::Color::secondaryLabel());
    emptyLabel_->setTextAlignment(uiui::TextAlignment::Center);
    content->addSubview(emptyLabel_);
}

void SelectListPanel::setOptions(std::vector<SelectOption> options) {
    options_ = std::move(options);
    selectedIndex_ = std::clamp(selectedIndex_, -1, static_cast<int>(options_.size()) - 1);
    selectedIndexes_.erase(
        std::remove_if(selectedIndexes_.begin(), selectedIndexes_.end(), [this](int index) {
            return index < 0 || index >= static_cast<int>(options_.size());
        }),
        selectedIndexes_.end()
    );
    applyFilter();
}

void SelectListPanel::setSelectedIndex(int index) {
    selectedIndex_ = std::clamp(index, -1, static_cast<int>(options_.size()) - 1);
    selectedIndexes_.clear();
    if (selectedIndex_ >= 0) {
        selectedIndexes_.push_back(selectedIndex_);
    }
    rebuildRows();
}

void SelectListPanel::setSelectedIndexes(std::vector<int> indexes) {
    selectedIndexes_.clear();
    for (int index : indexes) {
        if (index >= 0 && index < static_cast<int>(options_.size())) {
            selectedIndexes_.push_back(index);
        }
    }
    selectedIndex_ = selectedIndexes_.empty() ? -1 : selectedIndexes_.front();
    rebuildRows();
}

void SelectListPanel::setMultiSelect(bool multi) {
    multi_ = multi;
    rebuildRows();
}

void SelectListPanel::setSearchable(bool searchable) {
    if (searchable_ == searchable) {
        return;
    }
    searchable_ = searchable;
    searchField_->setHidden(!searchable_);
    if (isShown()) {
        layoutPanelFrame();
    } else {
        setNeedsLayout();
    }
}

void SelectListPanel::setEmptyText(std::string text) {
    emptyText_ = std::move(text);
    emptyLabel_->setText(emptyText_);
}

void SelectListPanel::setOnSelectionChanged(std::function<void(const std::vector<int> &)> callback) {
    onSelectionChanged_ = std::move(callback);
}

void SelectListPanel::setOnDismiss(std::function<void()> callback) {
    onDismiss_ = std::move(callback);
}

double SelectListPanel::preferredContentHeight() const {
    // 过滤后的行数才决定高度；先 applyFilter 再布局，避免按旧 visibleIndexes_ 算高度。
    const double searchHeight = searchable_ ? 52.0 : 0.0;
    const double rowCount = static_cast<double>(visibleIndexes_.size());
    const double contentHeight = std::max(52.0, rowCount * 46.0 + 16.0 + searchHeight);
    return std::min(maxHeight_, contentHeight);
}

void SelectListPanel::layoutPanelFrame() {
    auto container = container_.lock();
    if (!container) {
        return;
    }
    const auto bounds = container->bounds();
    const double width = std::min(preferredWidth_, std::max(160.0, bounds.size.width - 16.0));
    const double height = std::max(52.0, preferredContentHeight());
    double x = std::clamp(anchorFrame_.origin.x, 8.0, std::max(8.0, bounds.size.width - width - 8.0));
    double y = anchorFrame_.origin.y + anchorFrame_.size.height + 6.0;
    if (y + height > bounds.size.height - 8.0) {
        y = std::max(8.0, anchorFrame_.origin.y - height - 6.0);
    }
    setFrame({x, y, width, height});
    setNeedsLayout();
}

void SelectListPanel::showInView(
    const std::shared_ptr<uiui::View> &container,
    ipr::Rect anchorFrame,
    double preferredWidth,
    double maxHeight
) {
    if (!container) {
        return;
    }
    container_ = container;
    anchorFrame_ = anchorFrame;
    preferredWidth_ = std::max(180.0, preferredWidth);
    maxHeight_ = std::max(120.0, maxHeight);
    auto self = std::static_pointer_cast<uiui::View>(shared_from_this());
    if (superview() != container) {
        removeFromSuperview();
        container->addSubview(self);
    }
    applyFilter();
    layoutPanelFrame();
}

void SelectListPanel::dismiss() {
    const bool wasShown = superview() != nullptr;
    if (wasShown) {
        removeFromSuperview();
    }
    if (wasShown && onDismiss_) {
        onDismiss_();
    }
}

ipr::Size SelectListPanel::sizeThatFits(ipr::Size availableSize) const {
    return {
        std::min(availableSize.width, preferredWidth_),
        std::min(availableSize.height, preferredContentHeight())
    };
}

void SelectListPanel::layoutSubviews() {
    glass_->setFrame(bounds());
    auto content = glass_->contentView();
    double cursor = 8.0;
    const double searchHeight = searchable_ ? 44.0 : 0.0;
    if (searchable_) {
        searchField_->setFrame({10.0, cursor, std::max(0.0, bounds().size.width - 20.0), searchHeight});
        cursor += searchHeight + 8.0;
    }
    const double rowsHeight = std::max(0.0, bounds().size.height - cursor - 8.0);
    const double width = std::max(0.0, bounds().size.width);
    rowsContainer_->setFrame({0.0, cursor, width, rowsHeight});
    if (std::abs(rowsLayoutWidth_ - width) > 0.5) {
        rowsLayoutWidth_ = width;
        rebuildRows();
    }
    rowsContainer_->setContentSize({width, std::max(rowsContentHeight_, rowsHeight)});
    emptyLabel_->setFrame({16.0, cursor, std::max(0.0, width - 32.0), 44.0});
}

void SelectListPanel::rebuildRows() {
    for (const auto &child : rowsContainer_->subviews()) {
        if (child) {
            child->removeFromSuperview();
        }
    }
    const double width = bounds().size.width > 0.0
        ? bounds().size.width
        : (rowsContainer_->bounds().size.width > 0.0 ? rowsContainer_->bounds().size.width : preferredWidth_);
    double y = 0.0;
    std::string lastGroup;
    for (int index : visibleIndexes_) {
        if (index < 0 || index >= static_cast<int>(options_.size())) {
            continue;
        }
        const auto &option = options_[static_cast<size_t>(index)];
        if (!option.group.empty() && option.group != lastGroup) {
            lastGroup = option.group;
            auto group = makeLabel(option.group, 11.0, uiui::FontWeight::Semibold, uiui::Color::secondaryLabel());
            group->setFrame({14.0, y + 4.0, width - 28.0, 18.0});
            rowsContainer_->addSubview(group);
            y += 22.0;
        }
        auto button = std::make_shared<uiui::Button>(uiui::ButtonType::Custom);
        uiui::ButtonConfiguration config;
        const bool selected = multi_
            ? std::find(selectedIndexes_.begin(), selectedIndexes_.end(), index) != selectedIndexes_.end()
            : index == selectedIndex_;
        config.title = (selected ? "✓ " : "") + option.title;
        config.style = uiui::ButtonConfiguration::Style::Plain;
        config.foregroundColor = option.disabled
            ? uiui::Color::tertiaryLabel()
            : (selected ? uiui::Color::tintColor() : uiui::Color::label());
        config.titleAlignment = uiui::ButtonTitleAlignment::Leading;
        config.fontSize = 15.0;
        config.cornerRadius = 10.0;
        button->setConfiguration(config);
        button->setEnabled(!option.disabled);
        button->setFrame({8.0, y, std::max(0.0, width - 16.0), 44.0});
        button->addAction([this, index, selected](std::shared_ptr<uiui::Control>) {
            if (multi_) {
                auto it = std::find(selectedIndexes_.begin(), selectedIndexes_.end(), index);
                if (it != selectedIndexes_.end()) {
                    selectedIndexes_.erase(it);
                } else {
                    selectedIndexes_.push_back(index);
                }
                selectedIndex_ = selectedIndexes_.empty() ? -1 : selectedIndexes_.front();
                rebuildRows();
                if (onSelectionChanged_) {
                    onSelectionChanged_(selectedIndexes_);
                }
            } else {
                selectedIndex_ = index;
                selectedIndexes_ = {index};
                rebuildRows();
                if (onSelectionChanged_) {
                    onSelectionChanged_(selectedIndexes_);
                }
                dismiss();
            }
            (void)selected;
        }, uiui::ControlEvent::TouchUpInside);
        rowsContainer_->addSubview(button);
        y += 46.0;
    }
    rowsContentHeight_ = y;
    const double contentWidth = rowsContainer_->bounds().size.width > 0.0
        ? rowsContainer_->bounds().size.width
        : width;
    rowsContainer_->setContentSize({contentWidth, std::max(y, rowsContainer_->bounds().size.height)});
    emptyLabel_->setHidden(!visibleIndexes_.empty());
    emptyLabel_->setText(emptyText_);
}

void SelectListPanel::applyFilter() {
    visibleIndexes_.clear();
    const std::string needle = query_;
    for (size_t i = 0; i < options_.size(); ++i) {
        const auto &option = options_[i];
        if (needle.empty() || option.title.find(needle) != std::string::npos ||
            option.group.find(needle) != std::string::npos) {
            visibleIndexes_.push_back(static_cast<int>(i));
        }
    }
    rebuildRows();
    if (isShown()) {
        layoutPanelFrame();
    } else {
        setNeedsLayout();
    }
}

} // namespace momui
