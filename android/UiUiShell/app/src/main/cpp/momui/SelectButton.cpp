#include "SelectButton.h"
#include <algorithm>
#include <cmath>

namespace momui {

SelectButton::SelectButton() : uiui::Button(uiui::ButtonType::Custom) {
    uiui::ButtonConfiguration config;
    config.title = placeholder_;
    config.style = uiui::ButtonConfiguration::Style::Gray;
    config.cornerRadius = 14.0;
    config.fontSize = 15.0;
    config.titleAlignment = uiui::ButtonTitleAlignment::Center;
    setConfiguration(config);
    addAction([this](std::shared_ptr<uiui::Control>) {
        if (onRequestPanel_) {
            onRequestPanel_(*this);
            return;
        }
        if (isPanelShown()) {
            dismissPanel();
        } else {
            showPanel();
        }
    }, uiui::ControlEvent::TouchUpInside);
}

SelectButton::~SelectButton() {
    if (panel_) {
        // 第八十一轮：外部 container 可能仍持有 panel；按钮销毁前先切断捕获 this 的回调并移除面板，
        // 避免面板行点击/关闭时回调悬空指针。
        panel_->setOnSelectionChanged(nullptr);
        panel_->setOnDismiss(nullptr);
        panel_->dismiss();
        panel_.reset();
    }
}

void SelectButton::setOptions(std::vector<SelectOption> options) {
    options_ = std::move(options);
    if (selectedIndex_ >= static_cast<int>(options_.size())) {
        selectedIndex_ = options_.empty() ? -1 : static_cast<int>(options_.size()) - 1;
    }
    selectedIndexes_.erase(
        std::remove_if(selectedIndexes_.begin(), selectedIndexes_.end(), [this](int index) {
            return index < 0 || index >= static_cast<int>(options_.size());
        }),
        selectedIndexes_.end()
    );
    if (selectedIndexes_.empty() && selectedIndex_ >= 0) {
        selectedIndexes_.push_back(selectedIndex_);
    }
    syncPanelConfiguration();
    updateTitle();
}

void SelectButton::setSelectedIndex(int index) {
    selectedIndex_ = std::clamp(index, -1, static_cast<int>(options_.size()) - 1);
    selectedIndexes_.clear();
    if (selectedIndex_ >= 0) {
        selectedIndexes_.push_back(selectedIndex_);
    }
    if (panel_) {
        panel_->setSelectedIndexes(selectedIndexes_);
    }
    updateTitle();
}

const SelectOption *SelectButton::selectedOption() const {
    if (selectedIndex_ < 0 || selectedIndex_ >= static_cast<int>(options_.size())) {
        return nullptr;
    }
    return &options_[static_cast<size_t>(selectedIndex_)];
}

void SelectButton::setPlaceholder(std::string placeholder) {
    placeholder_ = std::move(placeholder);
    updateTitle();
}

void SelectButton::setMultiSelect(bool multi) {
    multi_ = multi;
    syncPanelConfiguration();
}

void SelectButton::setSearchable(bool searchable) {
    searchable_ = searchable;
    syncPanelConfiguration();
}

void SelectButton::setPreferredPanelWidth(double width) {
    preferredPanelWidth_ = std::max(180.0, width);
}

void SelectButton::setOnSelectionChanged(std::function<void(const std::vector<int> &)> callback) {
    onSelectionChanged_ = std::move(callback);
}

void SelectButton::setOnRequestPanel(std::function<void(SelectButton &)> callback) {
    onRequestPanel_ = std::move(callback);
}

void SelectButton::setOnPanelDismissed(std::function<void()> callback) {
    onPanelDismissed_ = std::move(callback);
}

void SelectButton::syncPanelConfiguration() {
    if (!panel_) {
        return;
    }
    panel_->setOptions(options_);
    panel_->setMultiSelect(multi_);
    panel_->setSearchable(searchable_);
    panel_->setSelectedIndexes(selectedIndexes_);
}

std::shared_ptr<SelectListPanel> SelectButton::showPanel() {
    auto container = superview();
    if (!container) {
        return nullptr;
    }
    if (!panel_) {
        panel_ = std::make_shared<SelectListPanel>();
        std::weak_ptr<SelectButton> weakButton = std::weak_ptr<SelectButton>(
            std::static_pointer_cast<SelectButton>(shared_from_this())
        );
        panel_->setOnSelectionChanged([weakButton](const std::vector<int> &indexes) {
            if (auto button = weakButton.lock()) {
                button->selectedIndexes_ = indexes;
                button->selectedIndex_ = indexes.empty() ? -1 : indexes.front();
                button->updateTitle();
                if (button->onSelectionChanged_) {
                    button->onSelectionChanged_(indexes);
                }
            }
        });
        panel_->setOnDismiss([weakButton]() {
            if (auto button = weakButton.lock()) {
                if (button->onPanelDismissed_) {
                    button->onPanelDismissed_();
                }
            }
        });
    }
    syncPanelConfiguration();
    auto containerPtr = std::static_pointer_cast<uiui::View>(container);
    panel_->showInView(containerPtr, viewFrame(*this), preferredPanelWidth_);
    return panel_;
}

void SelectButton::dismissPanel() {
    if (panel_) {
        panel_->dismiss();
    }
}

bool SelectButton::isPanelShown() const {
    return panel_ && panel_->isShown();
}

void SelectButton::updateTitle() {
    uiui::ButtonConfiguration config = configuration().value_or(uiui::ButtonConfiguration{});
    if (multi_ && selectedIndexes_.size() > 1) {
        config.title = std::to_string(selectedIndexes_.size()) + " selected";
    } else if (const auto *option = selectedOption()) {
        config.title = option->title;
    } else {
        config.title = placeholder_;
    }
    setConfiguration(config);
}

} // namespace momui
