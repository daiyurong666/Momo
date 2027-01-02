//
//  Created by MOM on 2027/01/01.
//

#pragma once

#include "UiUi/Views/View/View.h"
#include "UiUi/VisualEffects/GlassEffect.h"
#include <functional>
#include <memory>
#include <optional>
#include <string>
#include <vector>

namespace uiui {

class Button;
class VisualEffectView;

struct ButtonGroupItem {
    std::string title;
    bool enabled = true;
};

// A row or column of independent actions sharing one glass surface. Items are plain buttons placed
// above a single VisualEffectView so the group never creates nested backdrops. Selection is opt-in;
// toolbars can use it as a pure action group.
class ButtonGroupView : public View {
    public:
    enum class Orientation { Horizontal, Vertical };

    explicit ButtonGroupView(Orientation orientation = Orientation::Horizontal);

    ~ButtonGroupView() override;

    Orientation orientation() const {
        return orientation_;
    }

    void setItems(std::vector<ButtonGroupItem> items);

    const std::vector<ButtonGroupItem> &items() const {
        return items_;
    }

    void setItemEnabled(size_t index, bool enabled);

    bool isSelectable() const {
        return selectable_;
    }

    void setSelectable(bool selectable);

    std::optional<size_t> selectedIndex() const {
        return selectedIndex_;
    }

    void setSelectedIndex(std::optional<size_t> index);

    void setOnItemActivated(std::function<void(size_t)> callback);

    void setOnSelectionChanged(std::function<void(size_t)> callback);

    void setShowsSeparators(bool shows);

    bool showsSeparators() const {
        return showsSeparators_;
    }

    // Minimum item thickness is 44 points.
    void setItemHeight(double height);

    double itemHeight() const {
        return itemHeight_;
    }

    void setCornerRadius(double radius);

    double cornerRadius() const {
        return cornerRadius_;
    }

    void setGlassStyle(GlassEffectStyle style);

    ipr::Size sizeThatFits(ipr::Size availableSize) const override;

    protected:
    void layoutSubviews() override;

    void tintColorDidChange() override;

    void setSemanticContentAttribute(SemanticContentAttribute attribute) override;

    private:
    void rebuildItems();
    void applyItemConfiguration(size_t index);
    void applyColors();
    void handleItemTap(size_t index);

    Orientation orientation_;
    std::vector<ButtonGroupItem> items_;
    std::vector<std::shared_ptr<Button>> buttons_;
    std::vector<std::shared_ptr<View>> separators_;
    std::shared_ptr<VisualEffectView> glass_;
    std::optional<size_t> selectedIndex_;
    bool selectable_ = false;
    bool showsSeparators_ = true;
    double itemHeight_ = 44.0;
    double cornerRadius_ = 16.0;
    GlassEffectStyle glassStyle_ = GlassEffectStyle::Regular;
    std::function<void(size_t)> onItemActivated_;
    std::function<void(size_t)> onSelectionChanged_;
};

} // namespace uiui
