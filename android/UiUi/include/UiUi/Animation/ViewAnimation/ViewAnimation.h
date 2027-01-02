//
//  Created by ktiays on 2026/9/22.
//  Copyright (c) 2026 ktiays. All rights reserved.
//

#pragma once

#include <functional>
#include <memory>

namespace uiui {
class View;

namespace detail {
class ViewAnimationState;
}

enum class AnimatableProperty { Bounds, Center, Alpha, BackgroundColor, Transform, Contents };

// Options shared by every view animation. Timing is always simulated by uiui::Spring;
// AnimationOptions only controls inheritance, repetition and interruption semantics.
class AnimationOptions {
    public:
    // A nested animation scope inherits its enclosing scope's duration and spring unless the
    // corresponding override flag is true.
    AnimationOptions(
        unsigned repeatCount = 1,
        bool autoreverses = false,
        bool overridesInheritedDuration = false,
        bool overridesInheritedTiming = false,
        bool beginsFromCurrentState = false
    )
        : repeatCount_(repeatCount), autoreverses_(autoreverses),
          overridesInheritedDuration_(overridesInheritedDuration),
          overridesInheritedTiming_(overridesInheritedTiming),
          beginsFromCurrentState_(beginsFromCurrentState) {
    }

    bool overridesInheritedDuration() const {
        return overridesInheritedDuration_;
    }

    bool overridesInheritedTiming() const {
        return overridesInheritedTiming_;
    }

    // Number of complete cycles; zero repeats indefinitely.
    unsigned repeatCount() const {
        return repeatCount_;
    }

    bool autoreverses() const {
        return autoreverses_;
    }

    // When true, a non-additive property animation starts from the current presented value instead
    // of the model value.
    bool beginsFromCurrentState() const {
        return beginsFromCurrentState_;
    }

    private:
    unsigned repeatCount_;
    bool autoreverses_;
    bool overridesInheritedDuration_;
    bool overridesInheritedTiming_;
    bool beginsFromCurrentState_;
};

// An explicit animation handle. Dropping the handle does not cancel playback.
// Like View, every operation belongs to the owning UI thread.
class ViewAnimation {
    public:
    using Completion = std::function<void(bool finished)>;

    ViewAnimation() = default;

    bool isRunning() const;

    // Freeze at the current value, reporting finished=false exactly once.
    void cancel() const;

    // Apply the terminal value (the start for autoreversing cycles).
    void finish() const;

    private:
    friend class View;
    friend ViewAnimation detail_animateInProcess(std::shared_ptr<detail::ViewAnimationState> state);
    explicit ViewAnimation(std::shared_ptr<detail::ViewAnimationState> state);
    std::weak_ptr<detail::ViewAnimationState> state_;
};
} // namespace uiui
