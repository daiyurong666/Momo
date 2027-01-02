#pragma once

#include "UiUi/Views/Button/Button.h"
#include "UiUi/Views/Label/Label.h"
#include "UiUi/Views/ScrollView/ScrollView.h"
#include "UiUi/Views/View/View.h"

#include <functional>
#include <memory>
#include <string>
#include <vector>

namespace momui {

// KitGallery-style live demo page for every Phase 1/2/3 component. It is presented as a full-screen
// overlay from Settings → 更新与诊断 → 组件演示 so each component can be touched, laid out and
// captured on a real device without adding another tab to the shipping shell.
class ComponentShowcaseView final : public uiui::View {
    public:
    using EventCallback = std::function<void(const std::string &)>;

    ComponentShowcaseView();

    void setOnEvent(EventCallback callback) {
        onEvent_ = std::move(callback);
    }

    // Number of demo sections (used by static checks and the page header subtitle).
    size_t sectionCount() const {
        return sections_.size();
    }

protected:
    void layoutSubviews() override;

    private:
    struct Section {
        std::string title;
        std::shared_ptr<uiui::View> demo;
        std::shared_ptr<uiui::Label> titleLabel;
        double height = 80.0;
    };

    void addSection(std::string title, std::shared_ptr<uiui::View> demo, double height);
    std::shared_ptr<uiui::Button> makeHeaderButton(const std::string &title, std::function<void()> action);
    void presentInteractiveDialog();
    double contentHeight() const;

    std::function<void(const std::string &)> onEvent_;
    std::shared_ptr<uiui::ScrollView> scroll_;
    std::shared_ptr<uiui::View> content_;
    std::shared_ptr<uiui::Label> headerTitle_;
    std::shared_ptr<uiui::Label> headerSubtitle_;
    std::shared_ptr<uiui::Button> screenshotButton_;
    std::shared_ptr<uiui::Button> closeButton_;
    std::vector<Section> sections_;
    bool didBuild_ = false;

    protected:
    void didMoveToWindow() override;
};

} // namespace momui
