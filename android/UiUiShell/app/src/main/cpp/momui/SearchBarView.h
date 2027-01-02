// SearchBarView.h — 第七十七轮：全项目统一的最新液态玻璃搜索栏。
// 与 SearchFieldView 共用同一套 GlassStyleKit 玻璃胶囊、占位色、34pt 命中和图标规范；
// 业务页只需要触发宿主已有输入法编辑桥（onActivate/onClear），不重建页面。
#pragma once

#include "UiUi/Colors/Color.h"
#include "UiUi/Images/Image.h"
#include "UiUi/Views/ImageView/ImageView.h"
#include "UiUi/Views/Label/Label.h"
#include "UiUi/Views/View/View.h"
#include "UiUi/Views/VisualEffectView/VisualEffectView.h"

#include <functional>
#include <memory>
#include <string>

namespace momui {

class SearchBarView final : public uiui::View {
    public:
    SearchBarView();

    void setPlaceholder(std::string placeholder);
    const std::string &placeholder() const { return placeholder_; }

    void setText(std::string text);
    const std::string &text() const { return text_; }

    void setIconImage(std::shared_ptr<const uiui::Image> image, double side = 16.0);
    void setClearImage(std::shared_ptr<const uiui::Image> image, double side = 13.0);
    void setCornerRadius(double radius);
    void setShowsClearButton(bool shows);
    void setOnActivate(std::function<void()> callback);
    void setOnClear(std::function<void()> callback);

    ipr::Size sizeThatFits(ipr::Size availableSize) const override;

    protected:
    void layoutSubviews() override;

    private:
    class TapTarget;
    class RetainingTapGestureRecognizer;

    void refreshAppearance();
    void installTap(const std::shared_ptr<uiui::View> &view, std::function<void()> callback);

    std::shared_ptr<uiui::VisualEffectView> surface_;
    std::shared_ptr<uiui::ImageView> iconView_;
    std::shared_ptr<uiui::Label> label_;
    std::shared_ptr<uiui::View> clearHit_;
    std::shared_ptr<uiui::ImageView> clearIcon_;

    std::function<void()> onActivate_;
    std::function<void()> onClear_;
    std::string placeholder_ = "搜索";
    std::string text_;
    double cornerRadius_ = 22.0;
    double iconSide_ = 16.0;
    double clearSide_ = 13.0;
    bool showsClear_ = true;
};

} // namespace momui
