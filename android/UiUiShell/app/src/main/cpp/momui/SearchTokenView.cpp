#include "SearchTokenView.h"

#include "GlassRecipeKit.h"
#include <algorithm>

namespace momui {

SearchTokenView::SearchTokenView() {
    tokensRow_ = std::make_shared<uiui::View>();
    tokensRow_->setClipsToBounds(true);
    addSubview(tokensRow_);

    input_ = std::make_shared<uiui::TextInputView>();
    input_->setShowsClearButton(true);
    input_->setReturnKeyType(uiui::TextInputReturnKey::Search);
    input_->setPlaceholder("搜索");
    input_->setOnTextChanged([this](const std::string &text) {
        query_ = text;
        if (onQueryChanged_) {
            onQueryChanged_(query_);
        }
    });
    input_->setOnClear([this]() {
        query_.clear();
        if (onQueryChanged_) {
            onQueryChanged_(query_);
        }
    });
    addSubview(input_);
}

void SearchTokenView::setPlaceholder(std::string placeholder) {
    input_->setPlaceholder(std::move(placeholder));
}

void SearchTokenView::addToken(std::string token) {
    if (token.empty() || containsToken(token)) {
        return;
    }
    tokens_.push_back(std::move(token));
    rebuildTokenButtons();
    notifyTokensChanged();
}

bool SearchTokenView::removeToken(const std::string &token) {
    auto it = std::find(tokens_.begin(), tokens_.end(), token);
    if (it == tokens_.end()) {
        return false;
    }
    tokens_.erase(it);
    rebuildTokenButtons();
    notifyTokensChanged();
    return true;
}

void SearchTokenView::removeTokenAt(size_t index) {
    if (index >= tokens_.size()) {
        return;
    }
    tokens_.erase(tokens_.begin() + static_cast<std::ptrdiff_t>(index));
    rebuildTokenButtons();
    notifyTokensChanged();
}

void SearchTokenView::clearTokens() {
    if (tokens_.empty()) {
        return;
    }
    tokens_.clear();
    rebuildTokenButtons();
    notifyTokensChanged();
}

bool SearchTokenView::containsToken(const std::string &token) const {
    return std::find(tokens_.begin(), tokens_.end(), token) != tokens_.end();
}

std::string SearchTokenView::query() const {
    return query_;
}

void SearchTokenView::setQuery(const std::string &query, bool notify) {
    query_ = query;
    input_->setText(query);
    if (notify && onQueryChanged_) {
        onQueryChanged_(query_);
    }
}

void SearchTokenView::setOnTokensChanged(std::function<void(const std::vector<std::string> &)> callback) {
    onTokensChanged_ = std::move(callback);
}

void SearchTokenView::setOnQueryChanged(std::function<void(const std::string &)> callback) {
    onQueryChanged_ = std::move(callback);
}

void SearchTokenView::rebuildTokenButtons() {
    for (auto &button : tokenButtons_) {
        if (button && button->superview() == tokensRow_) {
            button->removeFromSuperview();
        }
    }
    tokenButtons_.clear();
    for (size_t index = 0; index < tokens_.size(); ++index) {
        auto button = std::make_shared<uiui::Button>(uiui::ButtonType::Custom);
        uiui::ButtonConfiguration config;
        config.style = uiui::ButtonConfiguration::Style::Gray;
        config.title = tokens_[index] + " ×";
        config.fontSize = 13.0;
        config.cornerRadius = 13.0;
        config.contentInsets = {4.0, 8.0, 4.0, 8.0};
        button->setConfiguration(config);
        button->addAction([this, index](std::shared_ptr<uiui::Control>) {
            removeTokenAt(index);
        }, uiui::ControlEvent::TouchUpInside);
        tokenButtons_.push_back(button);
        tokensRow_->addSubview(button);
    }
    setNeedsLayout();
}

void SearchTokenView::layoutTokenButtons() {
    const auto rowBounds = tokensRow_->bounds();
    double x = 4.0;
    for (auto &button : tokenButtons_) {
        const double width = std::min(140.0, std::max(48.0, button->sizeThatFits({140.0, 26.0}).width));
        button->setFrame({x, 1.0, width, 26.0});
        x += width + 6.0;
    }
    if (tokensRow_) {
        (void)rowBounds;
    }
}

void SearchTokenView::notifyTokensChanged() {
    setNeedsLayout();
    if (onTokensChanged_) {
        onTokensChanged_(tokens_);
    }
}

ipr::Size SearchTokenView::sizeThatFits(ipr::Size availableSize) const {
    return {availableSize.width, tokens_.empty() ? 48.0 : 82.0};
}

void SearchTokenView::layoutSubviews() {
    const auto bounds = this->bounds();
    const double width = bounds.size.width;
    const double height = bounds.size.height;
    if (tokens_.empty()) {
        tokensRow_->setFrame({0.0, 0.0, width, 0.0});
        input_->setFrame({0.0, 0.0, width, std::max(40.0, height)});
    } else {
        tokensRow_->setFrame({0.0, 0.0, width, 30.0});
        layoutTokenButtons();
        input_->setFrame({0.0, 34.0, width, std::max(40.0, height - 34.0)});
    }
}

FloatingSearchView::FloatingSearchView() {
    collapsedSurface_ = makeTieredGlassSurface(GlassSizeTier::Small, true);
    collapsedSurface_->setContinuousCornerRadius(22.0);
    addSubview(collapsedSurface_);

    collapsedButton_ = std::make_shared<uiui::Button>(uiui::ButtonType::Custom);
    uiui::ButtonConfiguration config;
    config.style = uiui::ButtonConfiguration::Style::Plain;
    config.title = "⌕  " + placeholder_;
    config.fontSize = 15.0;
    config.cornerRadius = 22.0;
    config.foregroundColor = uiui::Color::secondaryLabel();
    config.backgroundColor = uiui::Color::clear();
    config.contentInsets = {0.0, 16.0, 0.0, 16.0};
    collapsedButton_->setConfiguration(config);
    collapsedButton_->addAction([this](std::shared_ptr<uiui::Control>) {
        setExpanded(true, true);
    }, uiui::ControlEvent::TouchUpInside);
    addSubview(collapsedButton_);

    searchField_ = std::make_shared<SearchFieldView>();
    searchField_->setPlaceholder(placeholder_);
    searchField_->setShowCancelButton(true);
    searchField_->setOnCancel([this]() {
        setExpanded(false, false);
        if (onCancel_) {
            onCancel_();
        }
    });
    addSubview(searchField_);
    applyExpandedState();
}

void FloatingSearchView::setPlaceholder(std::string placeholder) {
    placeholder_ = std::move(placeholder);
    searchField_->setPlaceholder(placeholder_);
    if (collapsedButton_) {
        uiui::ButtonConfiguration config;
        config.style = uiui::ButtonConfiguration::Style::Plain;
        config.title = "⌕  " + placeholder_;
        config.fontSize = 15.0;
        config.cornerRadius = 22.0;
        config.foregroundColor = uiui::Color::secondaryLabel();
        config.backgroundColor = uiui::Color::clear();
        config.contentInsets = {0.0, 16.0, 0.0, 16.0};
        collapsedButton_->setConfiguration(config);
    }
}

void FloatingSearchView::setExpanded(bool expanded, bool focus) {
    if (expanded_ == expanded) {
        if (expanded && focus && searchField_ && searchField_->inputView()) {
            searchField_->inputView()->beginEditing();
        }
        return;
    }
    expanded_ = expanded;
    if (expanded_) {
        searchField_->setExpanded(true);
    }
    applyExpandedState();
    if (expanded_ && focus && searchField_ && searchField_->inputView()) {
        searchField_->inputView()->beginEditing();
    }
    if (onExpandChanged_) {
        onExpandChanged_(expanded_);
    }
}

void FloatingSearchView::applyExpandedState() {
    collapsedSurface_->setHidden(expanded_);
    collapsedButton_->setHidden(expanded_);
    searchField_->setHidden(!expanded_);
    setNeedsLayout();
}

std::string FloatingSearchView::query() const {
    return searchField_->query();
}

void FloatingSearchView::setQuery(const std::string &query, bool notify) {
    searchField_->setQuery(query, notify);
}

void FloatingSearchView::setShowCancelButton(bool shows) {
    searchField_->setShowCancelButton(shows);
}

void FloatingSearchView::setOnExpandChanged(std::function<void(bool)> callback) {
    onExpandChanged_ = std::move(callback);
}

void FloatingSearchView::setOnCancel(std::function<void()> callback) {
    onCancel_ = std::move(callback);
}

ipr::Size FloatingSearchView::sizeThatFits(ipr::Size availableSize) const {
    if (expanded_) {
        return searchField_->sizeThatFits(availableSize);
    }
    return {availableSize.width, 44.0};
}

void FloatingSearchView::layoutSubviews() {
    const auto bounds = this->bounds();
    collapsedSurface_->setFrame({0.0, 0.0, bounds.size.width, std::min(44.0, bounds.size.height)});
    collapsedButton_->setFrame({0.0, 0.0, bounds.size.width, std::min(44.0, bounds.size.height)});
    searchField_->setFrame({0.0, 0.0, bounds.size.width, bounds.size.height});
}

} // namespace momui
