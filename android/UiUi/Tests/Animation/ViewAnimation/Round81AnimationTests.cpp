// Round81 animation regression tests. Uses only the current Spring / AnimationOptions API.
#include "UiUi/Views/View/View.h"
#include "Source/Animation/ViewAnimation/InProcessAnimationHost.h"
#include <algorithm>
#include <cmath>
#include <iostream>
#include <memory>
#include <stdexcept>

namespace {
using namespace uiui;

void require(bool condition, const char *message) {
    if (!condition) throw std::runtime_error(message);
}

void near(double actual, double expected, const char *message, double tolerance = 1e-6) {
    if (std::abs(actual - expected) > tolerance) {
        throw std::runtime_error(std::string(message) + ": actual=" + std::to_string(actual) +
                                 ", expected=" + std::to_string(expected));
    }
}

void round81CancellationRegressions() {
    // Cancelling an additive transform must not stop the alpha track in the same animation group.
    auto page = std::make_shared<View>();
    page->setFrame({0, 0, 200, 400});
    int completions = 0;
    bool finished = false;
    auto transition = View::animate(
        1,
        0,
        AnimationOptions{},
        [&] {
            page->setTransform(ipr::Transform3D::scale(2, 2));
            page->setAlpha(0);
        },
        [&](bool value) {
            ++completions;
            finished = value;
        }
    );
    page->updateAnimations(0);
    page->updateAnimations(0.5);
    const double shownScale = page->transform().m11;
    const double shownAlpha = page->alpha();
    require(shownScale > 1.0 && shownScale < 2.0, "Round81 transform is in flight");
    require(shownAlpha > 0.0 && shownAlpha < 1.0, "Round81 alpha is in flight");
    page->cancelTransformAnimation();
    require(transition.isRunning(), "Round81 cancelling transform must preserve the alpha animation");
    near(page->transform().m11, shownScale, "Round81 cancellation preserves the displayed transform");
    page->updateAnimations(0.75);
    near(page->transform().m11, shownScale, "Round81 cancelled transform never writes back");
    require(page->alpha() < shownAlpha, "Round81 unrelated alpha keeps progressing");
    page->updateAnimations(1.0);
    require(!transition.isRunning() && completions == 1 && finished,
            "Round81 remaining property completes the group normally");
    near(page->alpha(), 0.0, "Round81 alpha reaches its target");

    // A layout write during a page transition resets transform but still lets alpha finish.
    auto laidOut = std::make_shared<View>();
    laidOut->setFrame({0, 0, 100, 100});
    auto layoutTransition = View::animate(1, 0, AnimationOptions{}, [&] {
        laidOut->setTransform(ipr::Transform3D::scale(1.2, 1.2));
        laidOut->setAlpha(0.2);
    });
    laidOut->updateAnimations(0);
    laidOut->updateAnimations(0.5);
    const double alphaBeforeLayout = laidOut->alpha();
    laidOut->setFrame({10, 20, 140, 160});
    require(layoutTransition.isRunning(), "Round81 setFrame must not cancel unrelated alpha");
    require(laidOut->transform() == ipr::Transform3D::identity,
            "Round81 setFrame leaves an identity transform");
    near(laidOut->bounds().size.width, 140, "Round81 setFrame applies new width");
    near(laidOut->center().x, 80, "Round81 setFrame applies new center");
    laidOut->updateAnimations(0.75);
    require(laidOut->transform() == ipr::Transform3D::identity,
            "Round81 old transform track cannot return after setFrame");
    require(laidOut->alpha() < alphaBeforeLayout, "Round81 alpha survives layout reset");

    // performWithoutAnimation must cancel the old track and immediately display the assigned value.
    auto immediate = std::make_shared<View>();
    int immediateCompletions = 0;
    bool immediateFinished = true;
    auto fade = View::animate(
        1,
        0,
        AnimationOptions{},
        [&] { immediate->setAlpha(0); },
        [&](bool value) {
            ++immediateCompletions;
            immediateFinished = value;
        }
    );
    immediate->updateAnimations(0);
    immediate->updateAnimations(0.5);
    require(immediate->alpha() > 0.0 && immediate->alpha() < 1.0, "Round81 immediate setup");
    View::performWithoutAnimation([&] { immediate->setAlpha(0.8); });
    near(immediate->alpha(), 0.8, "Round81 withoutAnimation applies immediately");
    require(!fade.isRunning() && immediateCompletions == 1 && !immediateFinished,
            "Round81 withoutAnimation cancels the replaced track once");
    immediate->updateAnimations(0.75);
    near(immediate->alpha(), 0.8, "Round81 old fade cannot overwrite the immediate value");

    // Match PageTransition's real replacement order: cancel transform, then begin the new spring.
    auto replaced = std::make_shared<View>();
    int firstCompletions = 0;
    bool firstFinished = true;
    int secondCompletions = 0;
    auto firstSpring = View::animateSpring(
        0.4, 0.1, 0.0, 0.0,
        AnimationOptions(1, false, false, false, true),
        [&] {
            replaced->setAlpha(0.0);
            replaced->setTransform(ipr::Transform3D::scale(0.9, 0.9));
        },
        [&](bool value) {
            ++firstCompletions;
            firstFinished = value;
        }
    );
    replaced->updateAnimations(0.0);
    replaced->updateAnimations(0.05);
    replaced->cancelTransformAnimation();
    auto secondSpring = View::animateSpring(
        0.4, 0.1, 0.0, 0.0,
        AnimationOptions(1, false, false, false, true),
        [&] {
            replaced->setAlpha(1.0);
            replaced->setTransform(ipr::Transform3D::identity);
        },
        [&](bool) { ++secondCompletions; }
    );
    require(!firstSpring.isRunning() && secondSpring.isRunning(),
            "Round81 replacement transfers the spring to the new animation");
    require(firstCompletions == 1 && !firstFinished && secondCompletions == 0,
            "Round81 replaced spring must complete as cancelled, not finished");
    replaced->updateAnimations(0.5);
    replaced->updateAnimations(1.0);
    require(secondCompletions <= 1, "Round81 replacement completion runs at most once");

    // Interaction components also use in-process springs; replacing those is cancellation as well.
    auto inProcess = std::make_shared<View>();
    int inProcessOldCompletions = 0;
    bool inProcessOldFinished = true;
    auto inProcessOld = detail::animateUsingSpringBehavior(
        {0.8, 0.3}, false,
        [&] {
            inProcess->setAlpha(0.0);
            inProcess->setTransform(ipr::Transform3D::scale(0.9, 0.9));
        },
        [&](bool value) {
            ++inProcessOldCompletions;
            inProcessOldFinished = value;
        }
    );
    inProcess->updateAnimations(0.0);
    inProcess->updateAnimations(0.05);
    auto inProcessNew = detail::animateUsingSpringBehavior(
        {0.8, 0.3}, false,
        [&] {
            inProcess->setAlpha(1.0);
            inProcess->setTransform(ipr::Transform3D::identity);
        },
        [](bool) {}
    );
    require(!inProcessOld.isRunning() && inProcessNew.isRunning(),
            "Round81 in-process replacement transfers to the new spring");
    require(inProcessOldCompletions == 1 && !inProcessOldFinished,
            "Round81 in-process replacement reports cancellation");

    // Cancelling several additive tracks preserves their combined displayed value.
    auto additive = std::make_shared<View>();
    View::animate(1, 0, AnimationOptions{}, [&] {
        additive->setTransform(ipr::Transform3D::scale(2, 2));
    });
    additive->updateAnimations(0);
    additive->updateAnimations(0.5);
    View::animate(1, 0, AnimationOptions{}, [&] {
        additive->setTransform(ipr::Transform3D::scale(3, 3));
    });
    additive->updateAnimations(0.5);
    additive->updateAnimations(0.75);
    const double before = additive->transform().m11;
    additive->cancelTransformAnimation();
    near(additive->transform().m11, before, "Round81 multiple additive cancellation is continuous");
    additive->updateAnimations(1.0);
    near(additive->transform().m11, before, "Round81 all cancelled additive tracks stay disconnected");
}


} // namespace

int main() {
    try {
        round81CancellationRegressions();
        std::cout << "UiUi Round81 animation regression tests passed\n";
        return 0;
    } catch (const std::exception &error) {
        std::cerr << "UiUi Round81 animation regression test failed: " << error.what() << '\n';
        return 1;
    }
}
