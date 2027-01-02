#pragma once

#include "GlassStyleKit.h"
#include "UiUi/Views/Button/Button.h"
#include "UiUi/Views/ScrollView/ScrollView.h"
#include "UiUi/Views/TextInput/TextInputView.h"
#include "UiUi/Views/View/View.h"
#include <functional>
#include <memory>
#include <string>
#include <vector>

namespace momui {

struct SelectOption {
    std::string identifier;
    std::string title;
    std::string group;
    bool disabled = false;
};

// Glass selection panel anchored below/above a trigger button. Supports single/multi selection,
// disabled rows, grouping labels, live search filtering and empty state.
class SelectListPanel : public uiui::View {
    public:
    SelectListPanel();

    void setOptions(std::vector<SelectOption> options);
    const std::vector<SelectOption> &options() const {
        return options_;
    }
    void setSelectedIndex(int index);
    int selectedIndex() const {
        return selectedIndex_;
    }
    void setSelectedIndexes(std::vector<int> indexes);
    const std::vector<int> &selectedIndexes() const {
        return selectedIndexes_;
    }
    void setMultiSelect(bool multi);
    bool isMultiSelect() const {
        return multi_;
    }
    void setSearchable(bool searchable);
    void setEmptyText(std::string text);
    void setOnSelectionChanged(std::function<void(const std::vector<int> &)> callback);
    void setOnDismiss(std::function<void()> callback);

    void showInView(
        const std::shared_ptr<uiui::View> &container,
        ipr::Rect anchorFrame,
        double preferredWidth = 280.0,
        double maxHeight = 360.0
    );
    void dismiss();
    bool isShown() const {
        return superview() != nullptr;
    }

    ipr::Size sizeThatFits(ipr::Size availableSize) const override;

    protected:
    void layoutSubviews() override;

    private:
    void rebuildRows();
    void applyFilter();
    void layoutPanelFrame();
    double preferredContentHeight() const;

    std::shared_ptr<uiui::VisualEffectView> glass_;
    std::shared_ptr<uiui::TextInputView> searchField_;
    std::shared_ptr<uiui::ScrollView> rowsContainer_;
    std::shared_ptr<uiui::Label> emptyLabel_;
    std::weak_ptr<uiui::View> container_;
    ipr::Rect anchorFrame_{};
    std::vector<SelectOption> options_;
    std::vector<int> visibleIndexes_;
    std::vector<int> selectedIndexes_;
    int selectedIndex_ = -1;
    bool multi_ = false;
    bool searchable_ = false;
    double preferredWidth_ = 280.0;
    double maxHeight_ = 360.0;
    double rowsContentHeight_ = 0.0;
    double rowsLayoutWidth_ = -1.0;
    std::string emptyText_ = "No options";
    std::string query_;
    std::function<void(const std::vector<int> &)> onSelectionChanged_;
    std::function<void()> onDismiss_;
};

} // namespace momui
