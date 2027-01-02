#pragma once

#include "GlassStyleKit.h"
#include "UiUi/Views/Button/Button.h"
#include "UiUi/Views/Label/Label.h"
#include "UiUi/Views/View/View.h"
#include "UiUi/Views/VisualEffectView/VisualEffectView.h"
#include <functional>
#include <memory>
#include <optional>
#include <string>
#include <vector>

namespace momui {

// 第七十六轮：页面骨架组件（GlassToolbarView / GlassScaffoldView / GlassListPageView /
// GlassDockView / GlassTabHost）。

class GlassToolbarView : public uiui::View {
    public:
    GlassToolbarView();

    void setTitle(std::string title);
    void setSubtitle(std::string subtitle);
    void setLeadingTitle(std::string title);
    void setTrailingTitle(std::string title);
    void setOnLeading(std::function<void()> callback);
    void setOnTrailing(std::function<void()> callback);
    void setCornerRadius(double radius);
    double cornerRadius() const {
        return cornerRadius_;
    }
    void setShowsGlass(bool shows);
    std::shared_ptr<uiui::VisualEffectView> glassSurface() const {
        return glass_;
    }

    ipr::Size sizeThatFits(ipr::Size availableSize) const override;

    protected:
    void layoutSubviews() override;

    private:
    void refreshButtons();

    std::shared_ptr<uiui::VisualEffectView> glass_;
    std::shared_ptr<uiui::Label> titleLabel_;
    std::shared_ptr<uiui::Label> subtitleLabel_;
    std::shared_ptr<uiui::Button> leadingButton_;
    std::shared_ptr<uiui::Button> trailingButton_;
    std::string title_;
    std::string subtitle_;
    std::string leadingTitle_;
    std::string trailingTitle_;
    double cornerRadius_ = 18.0;
    bool showsGlass_ = true;
    std::function<void()> onLeading_;
    std::function<void()> onTrailing_;
};

class GlassScaffoldView : public uiui::View {
    public:
    GlassScaffoldView();

    void setToolbar(std::shared_ptr<GlassToolbarView> toolbar);
    std::shared_ptr<GlassToolbarView> toolbar() const {
        return toolbar_;
    }
    void setContentView(std::shared_ptr<uiui::View> content);
    std::shared_ptr<uiui::View> contentView() const {
        return content_;
    }
    void setBottomBar(std::shared_ptr<uiui::View> bottomBar);
    std::shared_ptr<uiui::View> bottomBar() const {
        return bottomBar_;
    }
    void setToolbarHeight(double height);

    ipr::Size sizeThatFits(ipr::Size availableSize) const override;

    protected:
    void layoutSubviews() override;

    private:
    std::shared_ptr<GlassToolbarView> toolbar_;
    std::shared_ptr<uiui::View> content_;
    std::shared_ptr<uiui::View> bottomBar_;
    double toolbarHeight_ = 56.0;
};

class GlassListPageView : public uiui::View {
    public:
    GlassListPageView();

    void setTitle(std::string title);
    void setSubtitle(std::string subtitle);
    void setItems(std::vector<std::string> items);
    const std::vector<std::string> &items() const {
        return items_;
    }
    void setOnItemSelected(std::function<void(size_t, const std::string &)> callback);
    std::shared_ptr<GlassToolbarView> toolbar() const {
        return toolbar_;
    }

    ipr::Size sizeThatFits(ipr::Size availableSize) const override;

    protected:
    void layoutSubviews() override;

    private:
    void rebuildRows();

    std::shared_ptr<uiui::VisualEffectView> glass_;
    std::shared_ptr<GlassToolbarView> toolbar_;
    std::vector<std::string> items_;
    std::vector<std::shared_ptr<uiui::Button>> rowButtons_;
    std::function<void(size_t, const std::string &)> onItemSelected_;
};

struct GlassDockItem {
    std::string symbol;
    std::string title;
};

class GlassDockView : public uiui::View {
    public:
    GlassDockView();

    void setItems(std::vector<GlassDockItem> items);
    const std::vector<GlassDockItem> &items() const {
        return items_;
    }
    void setSelectedIndex(int index);
    int selectedIndex() const {
        return selectedIndex_;
    }
    void setOnSelectionChanged(std::function<void(int)> callback);
    void setGlassStyle(uiui::GlassEffectStyle style);

    ipr::Size sizeThatFits(ipr::Size availableSize) const override;

    protected:
    void layoutSubviews() override;

    private:
    void rebuildItems();
    void applySelection();

    std::shared_ptr<uiui::VisualEffectView> glass_;
    std::shared_ptr<uiui::View> indicator_;
    std::vector<GlassDockItem> items_;
    std::vector<std::shared_ptr<uiui::Button>> itemButtons_;
    int selectedIndex_ = 0;
    std::function<void(int)> onSelectionChanged_;
};

class GlassTabHost : public uiui::View {
    public:
    GlassTabHost();

    void setTabs(std::vector<std::string> titles, std::vector<std::shared_ptr<uiui::View>> tabs);
    void selectTab(int index, bool notify = true);
    int selectedIndex() const {
        return selectedIndex_;
    }
    int tabCount() const {
        return static_cast<int>(tabs_.size());
    }
    void setOnSelectionChanged(std::function<void(int)> callback);
    void setTabBarHeight(double height);

    ipr::Size sizeThatFits(ipr::Size availableSize) const override;

    protected:
    void layoutSubviews() override;

    private:
    void rebuildTabBar();
    void applySelection();
    double tabBarHeight() const {
        return tabBarHeight_;
    }

    std::shared_ptr<uiui::VisualEffectView> tabBarSurface_;
    std::vector<std::string> titles_;
    std::vector<std::shared_ptr<uiui::View>> tabs_;
    std::vector<std::shared_ptr<uiui::Button>> tabButtons_;
    int selectedIndex_ = 0;
    double tabBarHeight_ = 38.0;
    std::function<void(int)> onSelectionChanged_;
};

} // namespace momui
