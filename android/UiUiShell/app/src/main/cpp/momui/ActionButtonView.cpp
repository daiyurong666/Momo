#include "GlassEnvironment.h"
#include "ActionButtonView.h"
#include <algorithm>

namespace momui {

ActionButtonView::ActionButtonView(std::string title) : uiui::Control(), title_(std::move(title)) {
    setClipsToBounds(false);
    glass_ = makeGlassSurface(uiui::GlassEffectStyle::Regular, 16.0, true);
    addSubview(glass_);
    auto content = glass_->contentView();

    iconLabel_ = makeLabel("→", 17.0, uiui::FontWeight::Semibold, uiui::Color::tintColor());
    iconLabel_->setTextAlignment(uiui::TextAlignment::Center);
    content->addSubview(iconLabel_);

    titleLabel_ = makeLabel(title_, 16.0, uiui::FontWeight::Semibold, uiui::Color::label());
    titleLabel_->setTextAlignment(uiui::TextAlignment::Center);
    content->addSubview(titleLabel_);

    spinner_ = std::make_shared<uiui::ActivityIndicatorView>();
    spinner_->setHidesWhenStopped(true);
    spinner_->setColor(uiui::Color::secondaryLabel());
    content->addSubview(spinner_);
    setEnabled(true);
    addAction([this](std::shared_ptr<uiui::Control>) { trigger(); }, uiui::ControlEvent::TouchUpInside);
    setNeedsLayout();
}

void ActionButtonView::setTitle(std::string title) {
    title_ = std::move(title);
    applyStateText();
}

void ActionButtonView::setPendingTitle(std::string title) {
    pendingTitle_ = std::move(title);
    applyStateText();
}

void ActionButtonView::setSuccessTitle(std::string title) {
    successTitle_ = std::move(title);
    applyStateText();
}

void ActionButtonView::setErrorTitle(std::string title) {
    errorTitle_ = std::move(title);
    applyStateText();
}

void ActionButtonView::setOnAction(std::function<void(Completion)> action) {
    onAction_ = std::move(action);
}

void ActionButtonView::setOnStateChanged(std::function<void(State)> callback) {
    onStateChanged_ = std::move(callback);
}

void ActionButtonView::setIconFlow(bool flow) {
    iconFlow_ = flow;
    droplet_.setMerged(flow, false);
}

void ActionButtonView::setAutoResetOnSuccess(bool reset) {
    autoResetOnSuccess_ = reset;
}

void ActionButtonView::trigger() {
    if (state_ == State::Pending) {
        return;
    }
    if (state_ == State::Success || state_ == State::Error) {
        reset();
    }
    setState(State::Pending);
    const uint64_t generation = generation_;
    auto weakSelf = weak_from_this();
    Completion completion = [weakSelf, generation](bool success) {
        auto self = std::static_pointer_cast<ActionButtonView>(weakSelf.lock());
        if (self && self->generation_ == generation) {
            self->complete(success);
        }
    };
    if (onAction_) {
        onAction_(completion);
    } else {
        completion(true);
    }
}

void ActionButtonView::complete(bool success) {
    if (state_ != State::Pending) {
        return;
    }
    setState(success ? State::Success : State::Error);
    if (iconFlow_) {
        droplet_.setMerged(success, !GlassEnvironment::shared().reduceMotion());
    }
    if (success && autoResetOnSuccess_) {
        reset();
    }
}

void ActionButtonView::reset() {
    ++generation_;
    setState(State::Idle);
    if (iconFlow_) {
        droplet_.setMerged(false, false);
    }
}

ipr::Size ActionButtonView::sizeThatFits(ipr::Size availableSize) const {
    return {std::min(availableSize.width, 240.0), 48.0};
}

void ActionButtonView::layoutSubviews() {
    const auto bounds = this->bounds();
    glass_->setFrame(bounds);
    auto content = glass_->contentView();
    const bool pending = state_ == State::Pending;
    const double iconSize = 24.0;
    const double titleWidth = std::max(0.0, bounds.size.width - 32.0 - iconSize - 8.0);
    titleLabel_->setFrame({16.0, 0.0, titleWidth, bounds.size.height});
    iconLabel_->setFrame({bounds.size.width - 16.0 - iconSize, (bounds.size.height - iconSize) * 0.5, iconSize, iconSize});
    const auto spinnerSize = spinner_->sizeThatFits({iconSize, iconSize});
    spinner_->setFrame({bounds.size.width - 16.0 - iconSize + (iconSize - spinnerSize.width) * 0.5,
                         (bounds.size.height - spinnerSize.height) * 0.5, spinnerSize.width, spinnerSize.height});
    spinner_->setHidden(!pending);
    iconLabel_->setHidden(pending);
}

void ActionButtonView::setState(State state) {
    state_ = state;
    if (state_ == State::Pending) {
        spinner_->startAnimating();
    } else {
        spinner_->stopAnimating();
    }
    setEnabled(state_ != State::Pending);
    applyStateText();
    setNeedsLayout();
    if (onStateChanged_) {
        onStateChanged_(state_);
    }
}

void ActionButtonView::applyStateText() {
    switch (state_) {
        case State::Idle:
            titleLabel_->setText(title_);
            break;
        case State::Pending:
            titleLabel_->setText(pendingTitle_);
            break;
        case State::Success:
            titleLabel_->setText(successTitle_);
            break;
        case State::Error:
            titleLabel_->setText(errorTitle_);
            break;
    }
}

} // namespace momui
