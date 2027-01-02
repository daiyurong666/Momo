#include "GlassPageSkeleton.h"

#include "GlassRecipeKit.h"
#include "UiUi/Colors/Color.h"
#include "UiUi/VisualEffects/GlassEffect.h"
#include <algorithm>

namespace momui {

namespace {
void configurePlainButton(const std::shared_ptr<uiui::Button> &button,
                          const std::string &title,
                          double fontSize,
                          uiui::Color color,
                          double cornerRadius = 12.0) {
    uiui::ButtonConfiguration config;
    config.style = uiui::ButtonConfiguration::Style::Plain;
    config.title = title;
    config.fontSize = fontSize;
    config.cornerRadius = cornerRadius;
    config.foregroundColor = color;
    config.backgroundColor = uiui::Color::clear();
    config.contentInsets = {6.0, 10.0, 6.0, 10.0};
    button->setConfiguration(config);
}
} // namespace

GlassToolbarView::GlassToolbarView() {
    glass_ = makeTieredGlassSurface(GlassSizeTier::Small, false);
    glass_->setContinuousCornerRadius(cornerRadius_);
    addSubview(glass_);

    titleLabel_ = makeLabel("", 17.0, uiui::FontWeight::Semibold, uiui::Color::label());
    addSubview(titleLabel_);
    subtitleLabel_ = makeLabel("", 12.0, uiui::FontWeight::Regular, uiui::Color::secondaryLabel());
    addSubview(subtitleLabel_);

    leadingButton_ = std::make_shared<uiui::Button>(uiui::ButtonType::Custom);
    trailingButton_ = std::make_shared<uiui::Button>(uiui::ButtonType::Custom);
    leadingButton_->addAction([this](std::shared_ptr<uiui::Control>) {
        if (onLeading_) onLeading_();
    }, uiui::ControlEvent::TouchUpInside);
    trailingButton_->addAction([this](std::shared_ptr<uiui::Control>) {
        if (onTrailing_) onTrailing_();
    }, uiui::ControlEvent::TouchUpInside);
    addSubview(leadingButton_);
    addSubview(trailingButton_);
    refreshButtons();
}

void GlassToolbarView::setTitle(std::string title) {
    title_ = std::move(title);
    titleLabel_->setText(title_);
    setNeedsLayout();
}

void GlassToolbarView::setSubtitle(std::string subtitle) {
    subtitle_ = std::move(subtitle);
    subtitleLabel_->setText(subtitle_);
    setNeedsLayout();
}

void GlassToolbarView::setLeadingTitle(std::string title) {
    leadingTitle_ = std::move(title);
    refreshButtons();
}

void GlassToolbarView::setTrailingTitle(std::string title) {
    trailingTitle_ = std::move(title);
    refreshButtons();
}

void GlassToolbarView::setOnLeading(std::function<void()> callback) {
    onLeading_ = std::move(callback);
}

void GlassToolbarView::setOnTrailing(std::function<void()> callback) {
    onTrailing_ = std::move(callback);
}

void GlassToolbarView::setCornerRadius(double radius) {
    cornerRadius_ = std::max(0.0, radius);
    glass_->setContinuousCornerRadius(cornerRadius_);
    setNeedsLayout();
}

void GlassToolbarView::setShowsGlass(bool shows) {
    showsGlass_ = shows;
    glass_->setHidden(!shows);
}

void GlassToolbarView::refreshButtons() {
    configurePlainButton(leadingButton_, leadingTitle_, 15.0, uiui::Color::systemBlue());
    configurePlainButton(trailingButton_, trailingTitle_, 15.0, uiui::Color::systemBlue());
    leadingButton_->setHidden(leadingTitle_.empty());
    trailingButton_->setHidden(trailingTitle_.empty());
    setNeedsLayout();
}

ipr::Size GlassToolbarView::sizeThatFits(ipr::Size availableSize) const {
    return {availableSize.width, 56.0};
}

void GlassToolbarView::layoutSubviews() {
    const auto bounds = this->bounds();
    const double width = bounds.size.width;
    const double height = bounds.size.height;
    glass_->setFrame({0.0, 0.0, width, height});
    leadingButton_->setFrame({8.0, (height - 36.0) * 0.5, 55.0, 36.0});
    trailingButton_->setFrame({width - 63.0, (height - 36.0) * 0.5, 55.0, 36.0});
    const double left = leadingTitle_.empty() ? 16.0 : 68.0;
    const double right = trailingTitle_.empty() ? 16.0 : 68.0;
    const double titleWidth = std::max(0.0, width - left - right);
    if (subtitle_.empty()) {
        titleLabel_->setFrame({left, (height - 22.0) * 0.5, titleWidth, 22.0});
        subtitleLabel_->setFrame({left, height, titleWidth, 0.0});
    } else {
        titleLabel_->setFrame({left, 8.0, titleWidth, 22.0});
        subtitleLabel_->setFrame({left, 30.0, titleWidth, 16.0});
    }
}

GlassScaffoldView::GlassScaffoldView() = default;

void GlassScaffoldView::setToolbar(std::shared_ptr<GlassToolbarView> toolbar) {
    if (toolbar_ && toolbar_->superview().get() == this) {
        toolbar_->removeFromSuperview();
    }
    toolbar_ = std::move(toolbar);
    if (toolbar_) {
        addSubview(toolbar_);
    }
    setNeedsLayout();
}

void GlassScaffoldView::setContentView(std::shared_ptr<uiui::View> content) {
    if (content_ && content_->superview().get() == this) {
        content_->removeFromSuperview();
    }
    content_ = std::move(content);
    if (content_) {
        addSubview(content_);
    }
    setNeedsLayout();
}

void GlassScaffoldView::setBottomBar(std::shared_ptr<uiui::View> bottomBar) {
    if (bottomBar_ && bottomBar_->superview().get() == this) {
        bottomBar_->removeFromSuperview();
    }
    bottomBar_ = std::move(bottomBar);
    if (bottomBar_) {
        addSubview(bottomBar_);
    }
    setNeedsLayout();
}

void GlassScaffoldView::setToolbarHeight(double height) {
    toolbarHeight_ = std::max(0.0, height);
    setNeedsLayout();
}

ipr::Size GlassScaffoldView::sizeThatFits(ipr::Size availableSize) const {
    double height = toolbar_ ? toolbarHeight_ : 0.0;
    if (content_) {
        height += content_->sizeThatFits(availableSize).height;
    }
    if (bottomBar_) {
        height += 64.0;
    }
    return {availableSize.width, height};
}

void GlassScaffoldView::layoutSubviews() {
    const auto bounds = this->bounds();
    const double width = bounds.size.width;
    const double height = bounds.size.height;
    double top = 0.0;
    if (toolbar_) {
        toolbar_->setFrame({0.0, 0.0, width, toolbarHeight_});
        top = toolbarHeight_;
    }
    const double bottom = bottomBar_ ? 64.0 : 0.0;
    if (content_) {
        content_->setFrame({0.0, top, width, std::max(0.0, height - top - bottom)});
    }
    if (bottomBar_) {
        bottomBar_->setFrame({0.0, height - 64.0, width, 64.0});
    }
}

GlassListPageView::GlassListPageView() {
    glass_ = makeTieredGlassSurface(GlassSizeTier::Medium, false);
    glass_->setContinuousCornerRadius(22.0);
    addSubview(glass_);
    toolbar_ = std::make_shared<GlassToolbarView>();
    toolbar_->setShowsGlass(false);
    addSubview(toolbar_);
}

void GlassListPageView::setTitle(std::string title) {
    toolbar_->setTitle(std::move(title));
}

void GlassListPageView::setSubtitle(std::string subtitle) {
    toolbar_->setSubtitle(std::move(subtitle));
}

void GlassListPageView::setItems(std::vector<std::string> items) {
    items_ = std::move(items);
    rebuildRows();
}

void GlassListPageView::setOnItemSelected(std::function<void(size_t, const std::string &)> callback) {
    onItemSelected_ = std::move(callback);
}

void GlassListPageView::rebuildRows() {
    for (auto &button : rowButtons_) {
        if (button && button->superview().get() == this) {
            button->removeFromSuperview();
        }
    }
    rowButtons_.clear();
    for (size_t index = 0; index < items_.size(); ++index) {
        auto button = std::make_shared<uiui::Button>(uiui::ButtonType::Custom);
        uiui::ButtonConfiguration config;
        config.style = uiui::ButtonConfiguration::Style::Plain;
        config.title = items_[index];
        config.fontSize = 16.0;
        config.cornerRadius = 0.0;
        config.foregroundColor = uiui::Color::label();
        config.titleAlignment = uiui::ButtonTitleAlignment::Leading;
        config.contentInsets = {8.0, 18.0, 8.0, 18.0};
        button->setConfiguration(config);
        button->addAction([this, index](std::shared_ptr<uiui::Control>) {
            if (onItemSelected_ && index < items_.size()) {
                onItemSelected_(index, items_[index]);
            }
        }, uiui::ControlEvent::TouchUpInside);
        rowButtons_.push_back(button);
        addSubview(button);
    }
    setNeedsLayout();
}

ipr::Size GlassListPageView::sizeThatFits(ipr::Size availableSize) const {
    return {availableSize.width, 56.0 + static_cast<double>(items_.size()) * 52.0 + 8.0};
}

void GlassListPageView::layoutSubviews() {
    const auto bounds = this->bounds();
    const double width = bounds.size.width;
    const double height = bounds.size.height;
    glass_->setFrame({0.0, 0.0, width, height});
    toolbar_->setFrame({0.0, 0.0, width, 56.0});
    for (size_t index = 0; index < rowButtons_.size(); ++index) {
        rowButtons_[index]->setFrame({0.0, 56.0 + 52.0 * static_cast<double>(index), width, 52.0});
    }
}

GlassDockView::GlassDockView() {
    glass_ = makeTieredGlassSurface(GlassSizeTier::Medium, true);
    glass_->setContinuousCornerRadius(28.0);
    addSubview(glass_);
    indicator_ = std::make_shared<uiui::View>();
    indicator_->setBackgroundColor(uiui::Color::systemBlue().withAlphaComponent(0.18f));
    indicator_->setUserInteractionEnabled(false);
    addSubview(indicator_);
}

void GlassDockView::setItems(std::vector<GlassDockItem> items) {
    items_ = std::move(items);
    selectedIndex_ = items_.empty() ? 0 : std::clamp(selectedIndex_, 0, static_cast<int>(items_.size()) - 1);
    rebuildItems();
}

void GlassDockView::setSelectedIndex(int index) {
    if (items_.empty()) {
        selectedIndex_ = 0;
        return;
    }
    const int clamped = std::clamp(index, 0, static_cast<int>(items_.size()) - 1);
    if (selectedIndex_ == clamped) {
        applySelection();
        return;
    }
    selectedIndex_ = clamped;
    applySelection();
    if (onSelectionChanged_) {
        onSelectionChanged_(selectedIndex_);
    }
}

void GlassDockView::setOnSelectionChanged(std::function<void(int)> callback) {
    onSelectionChanged_ = std::move(callback);
}

void GlassDockView::setGlassStyle(uiui::GlassEffectStyle style) {
    auto effect = uiui::GlassEffect::effectWithStyle(style);
    effect->setInteractive(true);
    glass_->setEffect(effect);
}

void GlassDockView::rebuildItems() {
    for (auto &button : itemButtons_) {
        if (button && button->superview().get() == this) {
            button->removeFromSuperview();
        }
    }
    itemButtons_.clear();
    for (size_t index = 0; index < items_.size(); ++index) {
        auto button = std::make_shared<uiui::Button>(uiui::ButtonType::Custom);
        configurePlainButton(button, items_[index].symbol + " " + items_[index].title, 13.0,
                             uiui::Color::label(), 18.0);
        button->addAction([this, index](std::shared_ptr<uiui::Control>) {
            setSelectedIndex(static_cast<int>(index));
        }, uiui::ControlEvent::TouchUpInside);
        itemButtons_.push_back(button);
        addSubview(button);
    }
    applySelection();
    setNeedsLayout();
}

void GlassDockView::applySelection() {
    for (size_t index = 0; index < itemButtons_.size(); ++index) {
        const bool selected = static_cast<int>(index) == selectedIndex_;
        itemButtons_[index]->setTitleColor(selected ? uiui::Color::systemBlue() : uiui::Color::secondaryLabel(),
                                           uiui::ControlState::Normal);
    }
    setNeedsLayout();
}

ipr::Size GlassDockView::sizeThatFits(ipr::Size availableSize) const {
    return {availableSize.width, 66.0};
}

void GlassDockView::layoutSubviews() {
    const auto bounds = this->bounds();
    const double width = bounds.size.width;
    const double height = bounds.size.height;
    glass_->setFrame({0.0, 0.0, width, height});
    if (itemButtons_.empty()) {
        indicator_->setFrame({0.0, 0.0, 0.0, 0.0});
        return;
    }
    const double itemWidth = width / static_cast<double>(itemButtons_.size());
    for (size_t index = 0; index < itemButtons_.size(); ++index) {
        itemButtons_[index]->setFrame({itemWidth * static_cast<double>(index) + 4.0, 6.0,
                                       std::max(0.0, itemWidth - 8.0), std::max(0.0, height - 12.0)});
    }
    const int selected = std::clamp(selectedIndex_, 0, static_cast<int>(itemButtons_.size()) - 1);
    indicator_->setFrame({itemWidth * static_cast<double>(selected) + 6.0, 6.0,
                          std::max(0.0, itemWidth - 12.0), std::max(0.0, height - 12.0)});
}

GlassTabHost::GlassTabHost() {
    tabBarSurface_ = makeTieredGlassSurface(GlassSizeTier::Small, false);
    tabBarSurface_->setContinuousCornerRadius(tabBarHeight_ * 0.5);
    addSubview(tabBarSurface_);
}

void GlassTabHost::setTabs(std::vector<std::string> titles, std::vector<std::shared_ptr<uiui::View>> tabs) {
    for (auto &tab : tabs_) {
        if (tab && tab->superview().get() == this) {
            tab->removeFromSuperview();
        }
    }
    for (auto &button : tabButtons_) {
        if (button && button->superview().get() == this) {
            button->removeFromSuperview();
        }
    }
    tabButtons_.clear();
    titles_ = std::move(titles);
    tabs_ = std::move(tabs);
    if (tabs_.size() > titles_.size()) {
        titles_.resize(tabs_.size());
    }
    if (tabs_.size() < titles_.size()) {
        tabs_.resize(titles_.size());
    }
    for (auto &tab : tabs_) {
        if (tab) {
            tab->setHidden(true);
            addSubview(tab);
        }
    }
    selectedIndex_ = tabs_.empty() ? 0 : std::clamp(selectedIndex_, 0, static_cast<int>(tabs_.size()) - 1);
    rebuildTabBar();
    applySelection();
    setNeedsLayout();
}

void GlassTabHost::selectTab(int index, bool notify) {
    if (tabs_.empty() || index < 0 || index >= static_cast<int>(tabs_.size())) {
        return;
    }
    if (selectedIndex_ == index) {
        applySelection();
        return;
    }
    selectedIndex_ = index;
    applySelection();
    if (notify && onSelectionChanged_) {
        onSelectionChanged_(selectedIndex_);
    }
}

void GlassTabHost::setOnSelectionChanged(std::function<void(int)> callback) {
    onSelectionChanged_ = std::move(callback);
}

void GlassTabHost::setTabBarHeight(double height) {
    tabBarHeight_ = std::clamp(height, 28.0, 56.0);
    tabBarSurface_->setContinuousCornerRadius(tabBarHeight_ * 0.5);
    setNeedsLayout();
}

void GlassTabHost::rebuildTabBar() {
    for (size_t index = 0; index < titles_.size(); ++index) {
        auto button = std::make_shared<uiui::Button>(uiui::ButtonType::Custom);
        configurePlainButton(button, titles_[index], 14.0, uiui::Color::secondaryLabel(), 14.0);
        button->addAction([this, index](std::shared_ptr<uiui::Control>) {
            selectTab(static_cast<int>(index));
        }, uiui::ControlEvent::TouchUpInside);
        tabButtons_.push_back(button);
        addSubview(button);
    }
}

void GlassTabHost::applySelection() {
    for (size_t index = 0; index < tabButtons_.size(); ++index) {
        const bool selected = static_cast<int>(index) == selectedIndex_;
        configurePlainButton(tabButtons_[index], titles_[index], 14.0,
                             selected ? uiui::Color::label() : uiui::Color::secondaryLabel(), 14.0);
        tabButtons_[index]->setBackgroundColor(selected ? uiui::Color::systemBlue().withAlphaComponent(0.16f)
                                                       : uiui::Color::clear());
    }
    for (size_t index = 0; index < tabs_.size(); ++index) {
        if (tabs_[index]) {
            tabs_[index]->setHidden(static_cast<int>(index) != selectedIndex_);
        }
    }
    setNeedsLayout();
}

ipr::Size GlassTabHost::sizeThatFits(ipr::Size availableSize) const {
    double contentHeight = 0.0;
    for (const auto &tab : tabs_) {
        if (tab) {
            contentHeight = std::max(contentHeight, tab->sizeThatFits(availableSize).height);
        }
    }
    return {availableSize.width, tabBarHeight_ + contentHeight};
}

void GlassTabHost::layoutSubviews() {
    const auto bounds = this->bounds();
    const double width = bounds.size.width;
    const double height = bounds.size.height;
    tabBarSurface_->setFrame({0.0, 0.0, width, tabBarHeight_});
    if (!tabButtons_.empty()) {
        const double tabWidth = width / static_cast<double>(tabButtons_.size());
        for (size_t index = 0; index < tabButtons_.size(); ++index) {
            tabButtons_[index]->setFrame({tabWidth * static_cast<double>(index), 0.0, tabWidth, tabBarHeight_});
        }
    }
    for (auto &tab : tabs_) {
        if (tab) {
            tab->setFrame({0.0, tabBarHeight_, width, std::max(0.0, height - tabBarHeight_)});
        }
    }
}

} // namespace momui
