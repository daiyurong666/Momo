#include "GlassDialogController.h"
#include "UiUi/Views/TextInput/TextInputView.h"
#include <algorithm>

namespace momui {

std::shared_ptr<GlassDialogController> GlassDialogController::create(
    std::string title,
    std::string message,
    Style style
) {
    return std::shared_ptr<GlassDialogController>(
        new GlassDialogController(std::move(title), std::move(message), style)
    );
}

GlassDialogController::GlassDialogController(std::string title, std::string message, Style style)
    : title_(std::move(title)), message_(std::move(message)), style_(style) {
    setModalPresentationStyle(uiui::PresentationStyle::OverFullScreen);
}

void GlassDialogController::addAction(std::string title, ButtonRole role, std::function<void()> handler) {
    actions_.push_back({std::move(title), role, std::move(handler)});
    if (loaded_) {
        rebuildRows();
        view()->setNeedsLayout();
    }
}

void GlassDialogController::setContentView(std::shared_ptr<uiui::View> content) {
    contentView_ = std::move(content);
    if (loaded_) {
        rebuildRows();
        view()->setNeedsLayout();
    }
}

void GlassDialogController::setTextFieldPlaceholder(std::string placeholder, std::string initialText) {
    fieldPlaceholder_ = std::move(placeholder);
    fieldInitialText_ = std::move(initialText);
    if (loaded_) {
        rebuildRows();
    }
}

void GlassDialogController::setDismissOnBackdrop(bool dismiss) {
    dismissOnBackdrop_ = dismiss;
}

void GlassDialogController::setPreferredWidth(double width) {
    preferredWidth_ = std::max(240.0, width);
    if (loaded_) {
        view()->setNeedsLayout();
    }
}

void GlassDialogController::setOnDismiss(std::function<void()> callback) {
    onDismiss_ = std::move(callback);
}

bool GlassDialogController::isPresented() const {
    return presentingViewController() != nullptr;
}

void GlassDialogController::dismissDialog() {
    dismiss(true, [weak = weak_from_this()](bool) {
        auto self = std::static_pointer_cast<GlassDialogController>(weak.lock());
        if (self && self->onDismiss_) {
            auto callback = self->onDismiss_;
            self->onDismiss_ = nullptr;
            callback();
        }
    });
}

void GlassDialogController::loadView() {
    auto root = std::make_shared<uiui::View>();
    root->setBackgroundColor(uiui::Color::clear());

    dimButton_ = std::make_shared<uiui::Button>(uiui::ButtonType::Custom);
    dimButton_->setConfiguration(uiui::ButtonConfiguration{});
    dimButton_->setBackgroundColor(uiui::Color::withWhite(0.0, 0.28));
    dimButton_->addAction([weak = weak_from_this()](std::shared_ptr<uiui::Control>) {
        auto self = std::static_pointer_cast<GlassDialogController>(weak.lock());
        if (self && self->dismissOnBackdrop_) {
            self->dismissDialog();
        }
    }, uiui::ControlEvent::TouchUpInside);
    root->addSubview(dimButton_);

    panel_ = makeGlassSurface(uiui::GlassEffectStyle::Regular, 28.0, false);
    root->addSubview(panel_);
    auto content = panel_->contentView();

    titleLabel_ = makeLabel(title_, 18.0, uiui::FontWeight::Semibold);
    titleLabel_->setTextAlignment(uiui::TextAlignment::Center);
    titleLabel_->setNumberOfLines(2);
    content->addSubview(titleLabel_);

    messageLabel_ = makeLabel(message_, 14.0, uiui::FontWeight::Regular, uiui::Color::secondaryLabel());
    messageLabel_->setTextAlignment(uiui::TextAlignment::Center);
    messageLabel_->setNumberOfLines(0);
    messageLabel_->setLineBreakMode(uiui::LineBreakMode::WordWrapping);
    content->addSubview(messageLabel_);

    setView(root);
    loaded_ = true;
    rebuildRows();
}

void GlassDialogController::rebuildRows() {
    if (!loaded_ || !panel_) {
        return;
    }
    auto content = panel_->contentView();
    for (auto &button : buttons_) {
        if (button) {
            button->removeFromSuperview();
        }
    }
    buttons_.clear();
    if (contentView_) {
        contentView_->removeFromSuperview();
        content->addSubview(contentView_);
    }
    if (!fieldPlaceholder_.empty()) {
        if (!textField_) {
            textField_ = std::make_shared<uiui::TextInputView>();
            textField_->setShowsClearButton(true);
        }
        textField_->removeFromSuperview();
        textField_->setPlaceholder(fieldPlaceholder_);
        textField_->setText(fieldInitialText_);
        content->addSubview(textField_);
    }
    for (size_t index = 0; index < actions_.size(); ++index) {
        const auto action = actions_[index];
        auto button = std::make_shared<uiui::Button>(uiui::ButtonType::Custom);
        uiui::ButtonConfiguration configuration;
        configuration.title = action.title;
        configuration.style = action.role == ButtonRole::Cancel
            ? uiui::ButtonConfiguration::Style::Gray
            : uiui::ButtonConfiguration::Style::Tinted;
        configuration.cornerRadius = 14.0;
        configuration.fontSize = 16.0;
        configuration.titleAlignment = uiui::ButtonTitleAlignment::Center;
        if (action.role == ButtonRole::Destructive) {
            configuration.foregroundColor = uiui::Color::systemRed();
        } else if (action.role == ButtonRole::Default) {
            configuration.foregroundColor = uiui::Color::tintColor();
        }
        button->setConfiguration(configuration);
        const auto handler = action.handler;
        button->addAction([weak = weak_from_this(), handler](std::shared_ptr<uiui::Control>) {
            auto self = std::static_pointer_cast<GlassDialogController>(weak.lock());
            if (!self) {
                return;
            }
            if (handler) {
                handler();
            }
            self->dismissDialog();
        }, uiui::ControlEvent::TouchUpInside);
        content->addSubview(button);
        buttons_.push_back(button);
    }
}

void GlassDialogController::viewWillLayoutSubviews() {
    uiui::ViewController::viewWillLayoutSubviews();
    auto root = view();
    if (!root) {
        return;
    }
    const auto bounds = root->bounds();
    dimButton_->setFrame({0.0, 0.0, bounds.size.width, bounds.size.height});
    if (style_ == Style::ActionSheet) {
        // Action sheet anchors to the bottom safe area instead of the center.
    }
    const double width = std::min(preferredWidth_, std::max(240.0, bounds.size.width - 32.0));
    const double inset = 22.0;
    const double textWidth = width - inset * 2.0;
    const double titleHeight = title_.empty() ? 0.0 : titleLabel_->sizeThatFits({textWidth, 80.0}).height;
    const double messageHeight = message_.empty() ? 0.0 : messageLabel_->sizeThatFits({textWidth, 120.0}).height;
    const double contentHeight = contentView_ ? contentView_->sizeThatFits({textWidth, 240.0}).height : 0.0;
    const double fieldHeight = fieldPlaceholder_.empty() ? 0.0 : 48.0;
    const double buttonHeight = 46.0;
    const double buttonGap = 8.0;
    const double buttonsHeight = buttons_.empty() ? 0.0 : buttons_.size() * buttonHeight + (buttons_.size() - 1) * buttonGap;
    const double totalHeight = inset + titleHeight + (message_.empty() ? 0.0 : 8.0) + messageHeight +
        (contentHeight > 0.0 ? 14.0 + contentHeight : 0.0) + (fieldHeight > 0.0 ? 14.0 + fieldHeight : 0.0) +
        (buttonsHeight > 0.0 ? 18.0 + buttonsHeight : 0.0) + inset;

    const double maxHeight = std::max(120.0, bounds.size.height - 48.0);
    const double panelHeight = std::min(totalHeight, maxHeight);
    const double x = (bounds.size.width - width) * 0.5;
    const double y = style_ == Style::ActionSheet
        ? std::max(24.0, bounds.size.height - panelHeight - 24.0)
        : (bounds.size.height - panelHeight) * 0.5;
    panel_->setFrame({x, y, width, panelHeight});

    double cursor = inset;
    if (!title_.empty()) {
        titleLabel_->setFrame({inset, cursor, textWidth, titleHeight});
        cursor += titleHeight + 8.0;
    }
    if (!message_.empty()) {
        messageLabel_->setFrame({inset, cursor, textWidth, messageHeight});
        cursor += messageHeight + 14.0;
    }
    if (contentView_) {
        contentView_->setFrame({inset, cursor, textWidth, contentHeight});
        cursor += contentHeight + 14.0;
    }
    if (!fieldPlaceholder_.empty() && textField_) {
        textField_->setFrame({inset, cursor, textWidth, 44.0});
        cursor += 44.0 + 14.0;
    }
    for (auto &button : buttons_) {
        button->setFrame({inset, cursor, textWidth, buttonHeight});
        cursor += buttonHeight + buttonGap;
    }
}

} // namespace momui
