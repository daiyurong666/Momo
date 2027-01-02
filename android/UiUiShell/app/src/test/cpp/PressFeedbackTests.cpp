#include "momui/PressFeedbackTapGestureRecognizer.h"
#include "momui/GlassEnvironment.h"

#include <cmath>
#include <cstdlib>
#include <iostream>
#include <memory>

namespace {
void expect(bool condition, const char *message) {
    if (!condition) {
        std::cerr << "FAIL: " << message << '\n';
        std::exit(1);
    }
}
void near(double actual, double expected, const char *message) {
    if (std::abs(actual - expected) > 1e-5) {
        std::cerr << "FAIL: " << message << " actual=" << actual << " expected=" << expected << '\n';
        std::exit(1);
    }
}
}

int main() {
    using momui::PressFeedbackTapGestureRecognizer;
    auto &environment = momui::GlassEnvironment::shared();
    environment.setReduceMotion(false);
    auto view = std::make_shared<uiui::View>();

    PressFeedbackTapGestureRecognizer::setPressed(view, true);
    view->updateAnimations(0.0);
    view->updateAnimations(0.08);
    expect(view->transform().m11 < 1.0 && view->transform().m11 > 0.96,
           "press spring has an in-flight geometric state");
    expect(view->alpha() < 1.0 && view->alpha() > 0.78,
           "opacity follows the same in-flight press spring");
    view->updateAnimations(1.0);
    near(view->transform().m11, 0.96, "press reaches iOS scale");
    near(view->alpha(), 0.78, "press reaches iOS opacity");

    PressFeedbackTapGestureRecognizer::setPressed(view, false);
    view->updateAnimations(0.0);
    view->updateAnimations(1.0);
    near(view->transform().m11, 1.0, "release restores identity");
    near(view->alpha(), 1.0, "release restores opacity");

    PressFeedbackTapGestureRecognizer::setPressed(view, true, 0.93, 0.76);
    view->updateAnimations(0.0);
    view->updateAnimations(1.0);
    near(view->transform().m11, 0.93, "JAV/Huangguo press reaches native 0.93 scale");
    near(view->alpha(), 0.76, "JAV/Huangguo press reaches native 0.76 opacity");
    PressFeedbackTapGestureRecognizer::setPressed(view, false);
    view->updateAnimations(0.0);
    view->updateAnimations(1.0);
    near(view->transform().m11, 1.0, "strong feedback release restores identity");
    near(view->alpha(), 1.0, "strong feedback release restores opacity");

    environment.setReduceMotion(true);
    PressFeedbackTapGestureRecognizer::setPressed(view, true);
    near(view->transform().m11, 1.0, "reduced motion never scales");
    near(view->alpha(), 0.78, "reduced motion keeps immediate opacity feedback");
    PressFeedbackTapGestureRecognizer::setPressed(view, false);
    near(view->alpha(), 1.0, "reduced motion release restores opacity");
    environment.setReduceMotion(false);

    std::cout << "MOM iOS press feedback and reduced-motion regression tests passed\n";
    return 0;
}
