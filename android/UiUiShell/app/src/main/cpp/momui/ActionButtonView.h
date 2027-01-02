#pragma once

#include "DropletMorph.h"
#include "GlassStyleKit.h"
#include "UiUi/Views/ActivityIndicatorView/ActivityIndicatorView.h"
#include "UiUi/Views/Control/Control.h"
#include <functional>
#include <memory>
#include <string>

namespace momui {

// Async action button: idle -> pending -> success/error, anti-double-submit, spinner while
// pending, and optional droplet morph of the leading icon.
class ActionButtonView : public uiui::Control {
    public:
    enum class State { Idle, Pending, Success, Error };
    using Completion = std::function<void(bool)>;

    explicit ActionButtonView(std::string title = "Continue");

    void setTitle(std::string title);
    void setPendingTitle(std::string title);
    void setSuccessTitle(std::string title);
    void setErrorTitle(std::string title);
    void setOnAction(std::function<void(Completion)> action);
    void setOnStateChanged(std::function<void(State)> callback);
    void setIconFlow(bool flow);
    bool iconFlow() const {
        return iconFlow_;
    }
    void setAutoResetOnSuccess(bool reset);

    State state() const {
        return state_;
    }
    bool isPending() const {
        return state_ == State::Pending;
    }
    void trigger();
    void complete(bool success);
    void reset();

    uiui::ControlEvent controlEventsForActionTriggered() const override {
        return uiui::ControlEvent::TouchUpInside;
    }
    ipr::Size sizeThatFits(ipr::Size availableSize) const override;

    protected:
    void layoutSubviews() override;

    private:
    void setState(State state);
    void applyStateText();

    std::shared_ptr<uiui::VisualEffectView> glass_;
    std::shared_ptr<uiui::Label> titleLabel_;
    std::shared_ptr<uiui::Label> iconLabel_;
    std::shared_ptr<uiui::ActivityIndicatorView> spinner_;
    DropletMorph droplet_;
    std::string title_;
    std::string pendingTitle_ = "Working…";
    std::string successTitle_ = "Done";
    std::string errorTitle_ = "Retry";
    State state_ = State::Idle;
    bool iconFlow_ = true;
    bool autoResetOnSuccess_ = false;
    uint64_t generation_ = 0;
    std::function<void(Completion)> onAction_;
    std::function<void(State)> onStateChanged_;
};

} // namespace momui
