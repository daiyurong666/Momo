#pragma once

#include "GlassEnvironment.h"
#include "GlassStyleKit.h"
#include "UiUi/Views/View/View.h"
#include <memory>

namespace momui {

// Glass card surface with regular/clear/frosted material and optional adaptive tint. Content is
// added to contentView(), never as a sibling glass layer.
class GlassCardView : public uiui::View {
    public:
    enum class Material { Regular, Clear, Frosted };

    explicit GlassCardView(Material material = Material::Regular);

    void setMaterial(Material material);
    Material material() const {
        return material_;
    }

    void setTint(std::optional<uiui::Color> tint);
    void setCornerRadius(double radius);
    double cornerRadius() const {
        return cornerRadius_;
    }
    void setInteractive(bool interactive);
    void setAdaptive(bool adaptive);
    const std::shared_ptr<uiui::View> &contentView() const {
        return contentView_;
    }
    std::shared_ptr<uiui::VisualEffectView> glassView() const {
        return glass_;
    }

    ipr::Size sizeThatFits(ipr::Size availableSize) const override;

    protected:
    void layoutSubviews() override;
    void traitCollectionDidChange(const uiui::TraitCollection &previous) override;

    private:
    void applyMaterial();

    Material material_ = Material::Regular;
    double cornerRadius_ = 22.0;
    bool interactive_ = false;
    bool adaptive_ = true;
    std::shared_ptr<uiui::VisualEffectView> glass_;
    std::shared_ptr<uiui::View> contentView_;
};

} // namespace momui
