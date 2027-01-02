// MOMDynamicBackground.h — 对齐 iOS DynamicBackground 的三种实时动态背景：
// 0 流动渐变（5 个粉彩柔光云团）、1 虹彩流光（珀彩折射波带）、2 北极光（夜空幕帘与星点）。
// 全部用 IPR GradientLayer 绘制，View 的 UpdateLink 以 30fps 驱动位置/尺寸/透明度，不触发业务页重建。
#pragma once

#include "UiUi/Views/View/View.h"

#include <memory>
#include <vector>

namespace ipr {
class GradientLayer;
}
namespace uiui {
class UpdateLink;
class WindowScene;
}

class MOMDynamicBackground final : public uiui::View {
    public:
    MOMDynamicBackground();

    void setEnabled(bool enabled);
    bool enabled() const { return enabled_; }
    void setStyle(int style);
    int style() const { return style_; }
    /** 前后台切换时启停动效；停用后保留当前帧。 */
    void setAnimating(bool animating);

    protected:
    void layoutSubviews() override;
    void traitCollectionDidChange(const uiui::TraitCollection &previous) override;
    void didMoveToWindow() override;

    private:
    struct Blob {
        std::shared_ptr<ipr::GradientLayer> layer;
        double baseX = 0.5;
        double baseY = 0.5;
        double phase = 0.0;
        double phase2 = 0.0;
        double speedX = 1.0;
        double speedY = 1.0;
    };

    bool isDark() const;
    void rebuildLayers();
    void clearLayers();
    void layoutBaseLayer();
    void applyAnimation(double time);
    void updateUpdateLink();

    bool enabled_ = true;
    bool animating_ = true;
    int style_ = 0;
    bool dark_ = false;
    std::shared_ptr<ipr::GradientLayer> baseLayer_;
    std::vector<std::shared_ptr<ipr::GradientLayer>> ribbonLayers_;
    std::vector<std::shared_ptr<ipr::GradientLayer>> curtainLayers_;
    std::vector<std::shared_ptr<ipr::GradientLayer>> starLayers_;
    std::vector<Blob> blobs_;
    std::shared_ptr<uiui::UpdateLink> updateLink_;
    std::weak_ptr<uiui::WindowScene> linkedScene_;
    double elapsed_ = 0.0;
    double lastTimestamp_ = 0.0;
    double lastApplyTimestamp_ = 0.0;
};
