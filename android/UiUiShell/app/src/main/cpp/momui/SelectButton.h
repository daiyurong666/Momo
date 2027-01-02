#pragma once

#include "SelectListPanel.h"
#include "UiUi/Views/Button/Button.h"
#include <functional>
#include <memory>
#include <string>
#include <vector>

namespace momui {

// Trigger button that shows the selected option title and opens a SelectListPanel on tap.
class SelectButton : public uiui::Button {
    public:
    SelectButton();
    ~SelectButton() override;

    void setOptions(std::vector<SelectOption> options);
    const std::vector<SelectOption> &options() const {
        return options_;
    }
    void setSelectedIndex(int index);
    int selectedIndex() const {
        return selectedIndex_;
    }
    const SelectOption *selectedOption() const;
    void setPlaceholder(std::string placeholder);
    void setMultiSelect(bool multi);
    bool isMultiSelect() const {
        return multi_;
    }
    void setSearchable(bool searchable);
    void setPreferredPanelWidth(double width);
    void setOnSelectionChanged(std::function<void(const std::vector<int> &)> callback);
    void setOnRequestPanel(std::function<void(SelectButton &)> callback);
    void setOnPanelDismissed(std::function<void()> callback);

    std::shared_ptr<SelectListPanel> showPanel();
    void dismissPanel();
    bool isPanelShown() const;

    private:
    void updateTitle();
    void syncPanelConfiguration();

    std::vector<SelectOption> options_;
    std::vector<int> selectedIndexes_;
    int selectedIndex_ = -1;
    bool multi_ = false;
    bool searchable_ = false;
    double preferredPanelWidth_ = 280.0;
    std::string placeholder_ = "Select";
    std::shared_ptr<SelectListPanel> panel_;
    std::function<void(const std::vector<int> &)> onSelectionChanged_;
    std::function<void(SelectButton &)> onRequestPanel_;
    std::function<void()> onPanelDismissed_;
};

} // namespace momui
