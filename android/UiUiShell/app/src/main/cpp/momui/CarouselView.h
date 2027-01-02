#pragma once

#include "GlassEnvironment.h"
#include "UiUi/Events/EventDispatcher.h"
#include "UiUi/Events/Timer/Timer.h"
#include "UiUi/Views/Button/Button.h"
#include "UiUi/Views/PageControl/PageControl.h"
#include "UiUi/Views/ScrollView/ScrollView.h"
#include "UiUi/Views/View/View.h"
#include <functional>
#include <memory>
#include <vector>

namespace momui {

// Paged carousel with horizontal/vertical paging, looped auto-play (paused during interaction),
// side-page scale/alpha, progress page control and optional prev/next arrows.
class CarouselView : public uiui::View, public uiui::ScrollViewDelegate {
    public:
    enum class Direction { Horizontal, Vertical };

    CarouselView();

    void setPages(std::vector<std::shared_ptr<uiui::View>> pages);
    const std::vector<std::shared_ptr<uiui::View>> &pages() const {
        return pages_;
    }
    void setDirection(Direction direction);
    Direction direction() const {
        return direction_;
    }
    void setLooping(bool looping);
    bool isLooping() const {
        return looping_;
    }
    void setAutoPlayInterval(double seconds);
    double autoPlayInterval() const {
        return autoPlayInterval_;
    }
    void setShowsPageControl(bool shows);
    void setShowsArrows(bool shows);
    void setCurrentPage(int page, bool animated = false);
    int currentPage() const {
        return currentPage_;
    }
    void setOnPageChanged(std::function<void(int)> callback);
    void startAutoPlay();
    void stopAutoPlay();
    bool isAutoPlaying() const {
        return autoPlayTimer_ && autoPlayTimer_->isValid();
    }

    ipr::Size sizeThatFits(ipr::Size availableSize) const override;

    void scrollViewDidScroll(uiui::ScrollView &scrollView) override;
    void scrollViewWillBeginDragging(uiui::ScrollView &scrollView) override;
    void scrollViewDidEndDragging(uiui::ScrollView &scrollView, bool willDecelerate) override;
    void scrollViewDidEndDecelerating(uiui::ScrollView &scrollView) override;

    protected:
    void layoutSubviews() override;
    void didMoveToWindow() override;
    void didMoveFromWindow(const std::shared_ptr<uiui::View> &fromWindow,
                           const std::shared_ptr<uiui::View> &toWindow) override;

    private:
    void bindDelegateIfNeeded();
    void updatePageAppearance();
    void detachPages();
    void scheduleAutoPlayTimer();
    void goToRelativePage(int delta);

    std::shared_ptr<uiui::ScrollView> scrollView_;
    std::shared_ptr<uiui::PageControl> pageControl_;
    std::shared_ptr<uiui::Button> previousButton_;
    std::shared_ptr<uiui::Button> nextButton_;
    std::vector<std::shared_ptr<uiui::View>> pages_;
    Direction direction_ = Direction::Horizontal;
    bool looping_ = false;
    bool showsPageControl_ = true;
    bool showsArrows_ = false;
    bool dragging_ = false;
    bool boundDelegate_ = false;
    bool updatingScroll_ = false;
    double autoPlayInterval_ = 0.0;
    int currentPage_ = 0;
    std::shared_ptr<uiui::Timer> autoPlayTimer_;
    std::function<void(int)> onPageChanged_;
};

} // namespace momui
