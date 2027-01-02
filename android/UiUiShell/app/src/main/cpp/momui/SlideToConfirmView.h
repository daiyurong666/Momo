#pragma once

#include "GlassStyleKit.h"
#include "MotionTokens.h"
#include "UiUi/Animation/SpringState.h"
#include "UiUi/Events/Event.h"
#include "UiUi/Events/Touch.h"
#include "UiUi/Views/Control/Control.h"
#include "UiUi/Views/View/View.h"
#include <functional>
#include <memory>
#include <string>

namespace momui {

// Drag-to-confirm control with rubber-band tracking, threshold trigger and async pending/success/
// error states. Progress never resets while an async confirmation is in flight.
class SlideToConfirmView : public uiui::Control {
    public:
    enum class State { Idle, Dragging, Pending, Success, Error };

    explicit SlideToConfirmView(std::string title = "Slide to confirm");

    void setTitle(std::string title);
    void setLoadingText(std::string text);
    void setSuccessText(std::string text);
    void setErrorText(std::string text);
    void setThreshold(double threshold);
    double threshold() const {
        return threshold_;
    }
    void setOnConfirm(std::function<void(std::function<void(bool)>)> callback);
    void setOnStateChanged(std::function<void(State)> callback);
    void setOnConfirmed(std::function<void()> callback);
    State state() const {
        return state_;
    }
    bool isPending() const {
        return state_ == State::Pending;
    }
    double progress() const {
        return progress_.value();
    }
    void complete(bool success);
    void reset();

    ipr::Size sizeThatFits(ipr::Size availableSize) const override;

    protected:
    bool beginTracking(const std::shared_ptr<uiui::Touch> &touch, const uiui::Event &event) override;
    bool continueTracking(const std::shared_ptr<uiui::Touch> &touch, const uiui::Event &event) override;
    void endTracking(const std::shared_ptr<uiui::Touch> &touch, const uiui::Event &event) override;
    void cancelTracking(const uiui::Event *event) override;
    void layoutSubviews() override;
    bool advanceAnimations(double timestamp) override;

    private:
    void setState(State state);
    void updateThumb();
    void resetProgress();

    std::shared_ptr<uiui::VisualEffectView> track_;
    std::shared_ptr<uiui::View> fill_;
    std::shared_ptr<uiui::VisualEffectView> thumb_;
    std::shared_ptr<uiui::Label> titleLabel_;
    std::shared_ptr<uiui::Label> thumbGlyph_;
    std::string title_;
    std::string loadingText_ = "Confirming…";
    std::string successText_ = "Done";
    std::string errorText_ = "Failed — retry";
    State state_ = State::Idle;
    double threshold_ = 0.85;
    double trackingStartX_ = 0.0;
    double lastTimestamp_ = 0.0;
    uint64_t generation_ = 0;
    uiui::SpringState progress_{0.0, motion::slide()};
    std::function<void(std::function<void(bool)>)> onConfirm_;
    std::function<void(State)> onStateChanged_;
    std::function<void()> onConfirmed_;
};

} // namespace momui
