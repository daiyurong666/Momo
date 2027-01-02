#pragma once

#include "GlassStyleKit.h"
#include "UiUi/Controllers/ViewController.h"
#include "UiUi/Views/Button/Button.h"
#include "UiUi/Views/View/View.h"
#include "UiUi/Views/VisualEffectView/VisualEffectView.h"
#include <functional>
#include <memory>
#include <string>
#include <vector>

namespace uiui { class TextInputView; }

namespace momui {

// Centered glass dialog with dim backdrop, arbitrary content view and a vertical action stack.
// Supports alert and action-sheet layout plus optional text input rows.
class GlassDialogController : public uiui::ViewController {
    public:
    enum class ButtonRole { Default, Cancel, Destructive };
    enum class Style { Alert, ActionSheet };

    static std::shared_ptr<GlassDialogController> create(
        std::string title,
        std::string message = {},
        Style style = Style::Alert
    );

    void addAction(std::string title, ButtonRole role, std::function<void()> handler = {});
    void setContentView(std::shared_ptr<uiui::View> content);
    void setTextFieldPlaceholder(std::string placeholder, std::string initialText = {});
    void setDismissOnBackdrop(bool dismiss);
    void setPreferredWidth(double width);
    void setOnDismiss(std::function<void()> callback);

    std::shared_ptr<uiui::VisualEffectView> panel() const {
        return panel_;
    }
    bool isPresented() const;
    void dismissDialog();

    protected:
    void loadView() override;
    void viewWillLayoutSubviews() override;

    private:
    GlassDialogController(std::string title, std::string message, Style style);
    void rebuildRows();

    struct Action {
        std::string title;
        ButtonRole role;
        std::function<void()> handler;
    };

    std::string title_;
    std::string message_;
    Style style_;
    bool dismissOnBackdrop_ = true;
    double preferredWidth_ = 320.0;
    std::vector<Action> actions_;
    std::shared_ptr<uiui::View> contentView_;
    std::string fieldPlaceholder_;
    std::string fieldInitialText_;
    std::shared_ptr<uiui::TextInputView> textField_;
    std::shared_ptr<uiui::Button> dimButton_;
    std::shared_ptr<uiui::VisualEffectView> panel_;
    std::shared_ptr<uiui::Label> titleLabel_;
    std::shared_ptr<uiui::Label> messageLabel_;
    std::vector<std::shared_ptr<uiui::Button>> buttons_;
    std::function<void()> onDismiss_;
    bool loaded_ = false;
};

} // namespace momui
