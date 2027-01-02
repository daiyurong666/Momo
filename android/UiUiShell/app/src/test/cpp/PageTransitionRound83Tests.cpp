#include "momui/PageTransition.h"
#include "momui/InteractiveEdgeBackController.h"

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
std::shared_ptr<momui::PageZoomCornerTicker> ticker(const std::shared_ptr<uiui::View> &view) {
    for (const auto &child : view->subviews()) {
        if (auto value = std::dynamic_pointer_cast<momui::PageZoomCornerTicker>(child)) return value;
    }
    return nullptr;
}
}

int main() {
    auto &environment = momui::GlassEnvironment::shared();
    environment.setReduceMotion(false);
    auto container = std::make_shared<uiui::View>();
    container->setFrame({0, 0, 390, 844});
    auto page = std::make_shared<uiui::View>();
    page->setFrame({0, 0, 390, 844});
    container->addSubview(page);
    const ipr::Rect source{20, 120, 120, 160};
    const auto initial = momui::pageZoomTransformFromSource(source, page->bounds());

    bool entered = false;
    momui::animatePageInFromSource(page, container, source, 0.0, [&] { entered = true; }, 22.0);
    auto inTicker = ticker(page);
    expect(inTicker != nullptr, "source zoom installs a corner morph ticker");
    expect(std::abs(page->layer()->cornerRadius() * initial.m11 - 22.0) < 1e-6,
           "initial layer radius preserves the source card's visible 22pt radius");
    expect(page->clipsToBounds() && page->layer()->clipToBounds(), "source zoom clips every intermediate frame");
    inTicker->advanceAnimations(0.0);
    inTicker->advanceAnimations(0.08);
    expect(page->layer()->cornerRadius() > 0.0 &&
               page->layer()->cornerRadius() < momui::pageZoomLayerCornerRadius(22.0, initial.m11),
           "corner radius interpolates instead of snapping to square");
    inTicker->advanceAnimations(1.0);
    page->updateAnimations(0.0);
    page->updateAnimations(1.0);
    expect(entered, "source zoom completion runs");
    expect(ticker(page) == nullptr, "corner ticker removes itself after settling");
    expect(page->layer()->cornerRadius() == 0.0 && !page->clipsToBounds(),
           "entered page restores unclipped full-screen geometry");

    expect(momui::InteractiveEdgeBackController::isEdgeOrigin(0.0) &&
               momui::InteractiveEdgeBackController::isEdgeOrigin(28.0) &&
               !momui::InteractiveEdgeBackController::isEdgeOrigin(28.1),
           "interactive pop only begins inside the 28pt left edge");
    expect(momui::InteractiveEdgeBackController::shouldFinish(120.0, 0.0, 390.0) &&
               momui::InteractiveEdgeBackController::shouldFinish(30.0, 800.0, 390.0) &&
               !momui::InteractiveEdgeBackController::shouldFinish(40.0, 200.0, 390.0),
           "interactive pop uses distance-or-velocity completion");

    const momui::PageZoomAnchor interactionAnchor{source, 22.0};
    momui::updatePageZoomInteraction(page, container, interactionAnchor, 0.0);
    momui::updatePageZoomInteraction(page, container, interactionAnchor, 0.5);
    const auto halfway = page->transform();
    momui::updatePageZoomInteraction(page, container, interactionAnchor, 0.5);
    expect(page->transform().m11 == halfway.m11 && page->transform().m41 == halfway.m41 &&
               page->transform().m42 == halfway.m42,
           "repeated interactive progress does not feed the previous transform back into geometry");
    expect(page->alpha() > 0.49 && page->alpha() < 0.51 && page->layer()->cornerRadius() > 0.0,
           "interactive pop updates alpha and source corner continuously");
    momui::cancelPageZoomInteraction(page);
    page->updateAnimations(0.0);
    page->updateAnimations(1.0);
    expect(page->transform() == ipr::Transform3D::identity && page->alpha() == 1.0,
           "cancelled interactive pop springs back to the current page");

    auto outgoing = std::make_shared<uiui::View>();
    outgoing->setFrame({0, 0, 390, 844});
    container->addSubview(outgoing);
    bool exited = false;
    momui::animatePageOutToSource(outgoing, container, source, [&](bool finished) { exited = finished; }, 18.0);
    auto outTicker = ticker(outgoing);
    expect(outTicker != nullptr, "return zoom morphs back to the source corner");
    outTicker->advanceAnimations(0.0);
    outTicker->advanceAnimations(0.08);
    expect(outgoing->layer()->cornerRadius() > 0.0, "return corner grows continuously from square");
    outTicker->advanceAnimations(1.0);
    outgoing->updateAnimations(0.0);
    outgoing->updateAnimations(1.0);
    expect(exited, "return zoom completion runs");

    environment.setReduceMotion(true);
    entered = false;
    momui::animatePageInFromSource(page, container, source, 0.0, [&] { entered = true; }, 22.0);
    expect(entered && ticker(page) == nullptr, "reduced motion skips source zoom and ticker");
    expect(page->transform() == ipr::Transform3D::identity && page->alpha() == 1.0,
           "reduced motion lands directly in a stable final state");
    environment.setReduceMotion(false);

    std::cout << "MOM source zoom corner morph and reduced-motion regression tests passed\n";
    return 0;
}
