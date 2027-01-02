#include "GlassEnvironment.h"
#include "SearchFieldView.h"
#include <algorithm>
#include <cmath>

namespace momui {

SearchFieldView::SearchFieldView() {
    setClipsToBounds(false);
    fieldSurface_ = makeGlassSurface(uiui::GlassEffectStyle::Regular, 16.0, true);
    addSubview(fieldSurface_);

    input_ = std::make_shared<uiui::TextInputView>();
    input_->setPlaceholder("Search");
    input_->setShowsClearButton(true);
    input_->setReturnKeyType(uiui::TextInputReturnKey::Search);
    input_->setOnTextChanged([this](const std::string &text) {
        query_ = text;
        scheduleQuery();
    });
    input_->setOnSubmit([this](const std::string &text) {
        query_ = text;
        if (debounceTimer_) {
            debounceTimer_->invalidate();
        }
        ++generation_;
        fireQuery();
    });
    input_->setOnClear([this]() {
        query_.clear();
        scheduleQuery();
    });
    fieldSurface_->contentView()->addSubview(input_);

    cancelButton_ = std::make_shared<uiui::Button>(uiui::ButtonType::Custom);
    uiui::ButtonConfiguration cancelConfig;
    cancelConfig.title = "Cancel";
    cancelConfig.style = uiui::ButtonConfiguration::Style::Plain;
    cancelConfig.foregroundColor = uiui::Color::tintColor();
    cancelConfig.fontSize = 15.0;
    cancelButton_->setConfiguration(cancelConfig);
    cancelButton_->addAction([this](std::shared_ptr<uiui::Control>) {
        input_->endEditing();
        if (onCancel_) {
            onCancel_();
        }
    }, uiui::ControlEvent::TouchUpInside);
    addSubview(cancelButton_);

    scopeRow_ = std::make_shared<uiui::View>();
    addSubview(scopeRow_);

    resultsSurface_ = std::make_shared<uiui::View>();
    resultsSurface_->setClipsToBounds(true);
    addSubview(resultsSurface_);

    stateLabel_ = makeLabel("", 14.0, uiui::FontWeight::Regular, uiui::Color::secondaryLabel());
    stateLabel_->setTextAlignment(uiui::TextAlignment::Center);
    resultsSurface_->addSubview(stateLabel_);

    spinner_ = std::make_shared<uiui::ActivityIndicatorView>();
    spinner_->setHidesWhenStopped(true);
    spinner_->setColor(uiui::Color::secondaryLabel());
    resultsSurface_->addSubview(spinner_);
}

void SearchFieldView::setPlaceholder(std::string placeholder) {
    input_->setPlaceholder(std::move(placeholder));
}

void SearchFieldView::setDebounceInterval(double seconds) {
    debounceInterval_ = std::max(0.0, seconds);
}

void SearchFieldView::setScopes(std::vector<std::string> scopes) {
    scopes_ = std::move(scopes);
    if (selectedScope_ >= scopes_.size()) {
        selectedScope_ = scopes_.empty() ? 0 : scopes_.size() - 1;
    }
    rebuildScopes();
    setNeedsLayout();
}

void SearchFieldView::setSelectedScope(size_t index) {
    if (index >= scopes_.size() || index == selectedScope_) {
        return;
    }
    selectedScope_ = index;
    for (size_t i = 0; i < scopeButtons_.size(); ++i) {
        scopeButtons_[i]->setTitleColor(
            i == selectedScope_ ? uiui::Color::tintColor() : uiui::Color::secondaryLabel(),
            uiui::ControlState::Normal
        );
    }
    if (onScopeChanged_) {
        onScopeChanged_(selectedScope_);
    }
}

std::string SearchFieldView::query() const {
    return query_;
}

void SearchFieldView::setQuery(const std::string &query, bool notify) {
    query_ = query;
    input_->setText(query);
    if (notify) {
        scheduleQuery();
    }
}

void SearchFieldView::setResults(std::vector<SearchResultItem> results) {
    results_ = std::move(results);
    loading_ = false;
    errorMessage_.clear();
    rebuildResults();
    setNeedsLayout();
}

void SearchFieldView::setLoading(bool loading) {
    loading_ = loading;
    if (loading) {
        errorMessage_.clear();
    }
    updateStateLabel();
    setNeedsLayout();
}

void SearchFieldView::setError(std::string message) {
    errorMessage_ = std::move(message);
    loading_ = false;
    updateStateLabel();
    setNeedsLayout();
}

void SearchFieldView::setEmptyText(std::string emptyText) {
    emptyText_ = std::move(emptyText);
    updateStateLabel();
    setNeedsLayout();
}

void SearchFieldView::setExpanded(bool expanded) {
    if (expanded_ == expanded) {
        return;
    }
    expanded_ = expanded;
    reveal_.setTarget(expanded_ ? 1.0 : 0.0);
    if (GlassEnvironment::shared().reduceMotion()) {
        reveal_.snap(expanded_ ? 1.0 : 0.0);
    } else {
        animatingReveal_ = true;
        lastTimestamp_ = 0.0;
        setNeedsAnimationUpdate();
    }
    setNeedsLayout();
}

void SearchFieldView::setOnQueryChanged(std::function<void(const std::string &, size_t)> callback) {
    onQueryChanged_ = std::move(callback);
}

void SearchFieldView::setOnScopeChanged(std::function<void(size_t)> callback) {
    onScopeChanged_ = std::move(callback);
}

void SearchFieldView::setOnResultSelected(std::function<void(const SearchResultItem &, size_t)> callback) {
    onResultSelected_ = std::move(callback);
}

void SearchFieldView::setOnCancel(std::function<void()> callback) {
    onCancel_ = std::move(callback);
}

void SearchFieldView::setShowCancelButton(bool shows) {
    showCancel_ = shows;
    cancelButton_->setHidden(!showCancel_);
    setNeedsLayout();
}

ipr::Size SearchFieldView::sizeThatFits(ipr::Size availableSize) const {
    const double visibleRows = std::min<double>(4.0, static_cast<double>(results_.size()));
    const double resultsHeight = expanded_ ? (results_.empty() ? 52.0 : visibleRows * 48.0 + 8.0) : 0.0;
    return {availableSize.width, contentTop() + resultsHeight};
}

void SearchFieldView::layoutSubviews() {
    const auto bounds = this->bounds();
    const double cancelWidth = showCancel_ ? 68.0 : 0.0;
    const double fieldWidth = std::max(0.0, bounds.size.width - cancelWidth - (showCancel_ ? 8.0 : 0.0));
    fieldSurface_->setFrame({0.0, 0.0, fieldWidth, fieldHeight()});
    cancelButton_->setFrame({fieldWidth + 8.0, 0.0, cancelWidth, fieldHeight()});
    input_->setFrame({14.0, 0.0, std::max(0.0, fieldWidth - 28.0), fieldHeight()});

    scopeRow_->setFrame({0.0, fieldHeight(), bounds.size.width, scopeRowHeight()});
    double scopeX = 0.0;
    for (auto &button : scopeButtons_) {
        const double width = std::min(112.0, std::max(64.0, static_cast<double>(button->titleForState(uiui::ControlState::Normal).value_or("").size()) * 14.0 + 24.0));
        button->setFrame({scopeX, 4.0, width, 28.0});
        scopeX += width + 6.0;
    }

    const double fullResultsHeight = std::max(0.0, bounds.size.height - contentTop());
    const double visibleHeight = fullResultsHeight * std::clamp(reveal_.value(), 0.0, 1.0);
    resultsSurface_->setFrame({0.0, contentTop(), bounds.size.width, visibleHeight});
    resultsSurface_->setHidden(!expanded_ && visibleHeight <= 0.5);

    const double stateHeight = 52.0;
    stateLabel_->setFrame({16.0, 0.0, std::max(0.0, bounds.size.width - 32.0), stateHeight});
    const auto spinnerSize = spinner_->sizeThatFits({44.0, 44.0});
    spinner_->setFrame({(bounds.size.width - spinnerSize.width) * 0.5, (stateHeight - spinnerSize.height) * 0.5, spinnerSize.width, spinnerSize.height});
    for (size_t i = 0; i < resultRows_.size(); ++i) {
        resultRows_[i]->setFrame({8.0, 6.0 + static_cast<double>(i) * 48.0, std::max(0.0, bounds.size.width - 16.0), 44.0});
    }
}

bool SearchFieldView::advanceAnimations(double timestamp) {
    if (!animatingReveal_) {
        return false;
    }
    const double dt = lastTimestamp_ > 0.0 ? timestamp - lastTimestamp_ : 1.0 / 60.0;
    lastTimestamp_ = timestamp;
    if (dt > 0.0) {
        reveal_.advance(dt, uiui::SpringTolerance::precise());
    }
    setNeedsLayout();
    if (!reveal_.isRunning()) {
        animatingReveal_ = false;
        return false;
    }
    return true;
}

void SearchFieldView::rebuildScopes() {
    for (auto &button : scopeButtons_) {
        button->removeFromSuperview();
    }
    scopeButtons_.clear();
    for (size_t i = 0; i < scopes_.size(); ++i) {
        auto button = std::make_shared<uiui::Button>(uiui::ButtonType::Custom);
        uiui::ButtonConfiguration config;
        config.title = scopes_[i];
        config.style = uiui::ButtonConfiguration::Style::Plain;
        config.fontSize = 14.0;
        config.cornerRadius = 14.0;
        config.foregroundColor = i == selectedScope_ ? uiui::Color::tintColor() : uiui::Color::secondaryLabel();
        button->setConfiguration(config);
        const size_t index = i;
        button->addAction([this, index](std::shared_ptr<uiui::Control>) {
            setSelectedScope(index);
        }, uiui::ControlEvent::TouchUpInside);
        scopeRow_->addSubview(button);
        scopeButtons_.push_back(button);
    }
}

void SearchFieldView::rebuildResults() {
    for (auto &row : resultRows_) {
        row->removeFromSuperview();
    }
    resultRows_.clear();
    for (size_t i = 0; i < results_.size(); ++i) {
        const auto item = results_[i];
        auto row = std::make_shared<uiui::Button>(uiui::ButtonType::Custom);
        uiui::ButtonConfiguration config;
        config.title = item.badge.empty() ? item.title : item.title + " · " + item.badge;
        config.subtitle = item.subtitle;
        config.style = uiui::ButtonConfiguration::Style::Plain;
        config.fontSize = 15.0;
        config.subtitleFontSize = 12.0;
        config.cornerRadius = 12.0;
        config.titleAlignment = uiui::ButtonTitleAlignment::Leading;
        row->setConfiguration(config);
        const size_t index = i;
        row->addAction([this, index](std::shared_ptr<uiui::Control>) {
            if (index < results_.size() && onResultSelected_) {
                onResultSelected_(results_[index], selectedScope_);
            }
        }, uiui::ControlEvent::TouchUpInside);
        resultsSurface_->addSubview(row);
        resultRows_.push_back(row);
    }
    updateStateLabel();
}

void SearchFieldView::scheduleQuery() {
    ++generation_;
    if (debounceTimer_) {
        debounceTimer_->invalidate();
        debounceTimer_.reset();
    }
    if (debounceInterval_ <= 0.0) {
        fireQuery();
        return;
    }
    const uint64_t expected = generation_;
    const auto dispatcher = uiui::EventDispatcher::eventDispatcherForView(*this);
    if (!dispatcher) {
        fireQuery();
        return;
    }
    auto weakSelf = weak_from_this();
    debounceTimer_ = uiui::Timer::create(debounceInterval_, false, [weakSelf, expected](uiui::Timer &) {
        auto self = std::static_pointer_cast<SearchFieldView>(weakSelf.lock());
        if (self && self->generation_ == expected) {
            self->fireQuery();
        }
    });
    dispatcher->addTimer(debounceTimer_);
}

void SearchFieldView::fireQuery() {
    if (onQueryChanged_) {
        onQueryChanged_(query_, selectedScope_);
    }
}

void SearchFieldView::updateStateLabel() {
    if (loading_) {
        stateLabel_->setText("");
        spinner_->startAnimating();
    } else {
        spinner_->stopAnimating();
        if (!errorMessage_.empty()) {
            stateLabel_->setText(errorMessage_);
            stateLabel_->setTextColor(uiui::Color::systemRed());
        } else if (results_.empty() && !query_.empty()) {
            stateLabel_->setText(emptyText_);
            stateLabel_->setTextColor(uiui::Color::secondaryLabel());
        } else {
            stateLabel_->setText("");
        }
    }
    stateLabel_->setHidden(loading_ && results_.empty());
    stateLabel_->setHidden(!loading_ && (results_.size() > 0 || (errorMessage_.empty() && query_.empty())));
    spinner_->setHidden(!loading_);
}

} // namespace momui
