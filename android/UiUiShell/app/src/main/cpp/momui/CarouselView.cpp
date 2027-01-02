#include "GlassEnvironment.h"
#include "CarouselView.h"
#include <algorithm>
#include <cmath>

namespace momui {

CarouselView::CarouselView() {
    setClipsToBounds(true);
    scrollView_ = std::make_shared<uiui::ScrollView>();
    scrollView_->setPagingEnabled(true);
    scrollView_->setShowsHorizontalScrollIndicator(false);
    scrollView_->setShowsVerticalScrollIndicator(false);
    addSubview(scrollView_);

    pageControl_ = std::make_shared<uiui::PageControl>();
    pageControl_->setHidesForSinglePage(true);
    pageControl_->setBackgroundStyle(uiui::PageControlBackgroundStyle::Automatic);
    pageControl_->addAction([this](std::shared_ptr<uiui::Control>) {
        const int next = (pageControl_->currentPage() + 1) % std::max(1, static_cast<int>(pages_.size()));
        setCurrentPage(next, true);
    }, uiui::ControlEvent::ValueChanged);
    addSubview(pageControl_);

    previousButton_ = std::make_shared<uiui::Button>(uiui::ButtonType::Custom);
    nextButton_ = std::make_shared<uiui::Button>(uiui::ButtonType::Custom);
    for (auto &button : {previousButton_, nextButton_}) {
        uiui::ButtonConfiguration config;
        config.style = uiui::ButtonConfiguration::Style::Gray;
        config.cornerRadius = 16.0;
        config.fontSize = 16.0;
        button->setConfiguration(config);
        button->setHidden(true);
        addSubview(button);
    }
    previousButton_->setTitle("‹");
    nextButton_->setTitle("›");
    previousButton_->addAction([this](std::shared_ptr<uiui::Control>) { goToRelativePage(-1); }, uiui::ControlEvent::TouchUpInside);
    nextButton_->addAction([this](std::shared_ptr<uiui::Control>) { goToRelativePage(1); }, uiui::ControlEvent::TouchUpInside);
}

void CarouselView::setPages(std::vector<std::shared_ptr<uiui::View>> pages) {
    detachPages();
    pages_ = std::move(pages);
    for (auto &page : pages_) {
        if (page) {
            scrollView_->addSubview(page);
        }
    }
    currentPage_ = std::clamp(currentPage_, 0, std::max(0, static_cast<int>(pages_.size()) - 1));
    pageControl_->setNumberOfPages(static_cast<int>(pages_.size()));
    pageControl_->setCurrentPage(currentPage_);
    setNeedsLayout();
}

void CarouselView::setDirection(Direction direction) {
    direction_ = direction;
    scrollView_->setShowsHorizontalScrollIndicator(direction == Direction::Horizontal && false);
    scrollView_->setShowsVerticalScrollIndicator(false);
    setNeedsLayout();
}

void CarouselView::setLooping(bool looping) {
    looping_ = looping;
}

void CarouselView::setAutoPlayInterval(double seconds) {
    autoPlayInterval_ = std::max(0.0, seconds);
    if (isAutoPlaying()) {
        stopAutoPlay();
        startAutoPlay();
    }
}

void CarouselView::setShowsPageControl(bool shows) {
    showsPageControl_ = shows;
    pageControl_->setHidden(!shows);
    setNeedsLayout();
}

void CarouselView::setShowsArrows(bool shows) {
    showsArrows_ = shows;
    previousButton_->setHidden(!shows || pages_.size() <= 1);
    nextButton_->setHidden(!shows || pages_.size() <= 1);
    setNeedsLayout();
}

void CarouselView::setCurrentPage(int page, bool animated) {
    if (pages_.empty()) {
        return;
    }
    page = std::clamp(page, 0, static_cast<int>(pages_.size()) - 1);
    const auto bounds = scrollView_->bounds();
    const bool horizontal = direction_ == Direction::Horizontal;
    const double stride = horizontal ? bounds.size.width : bounds.size.height;
    updatingScroll_ = true;
    scrollView_->setContentOffset(
        horizontal ? ipr::Point{stride * page, 0.0} : ipr::Point{0.0, stride * page},
        animated
    );
    updatingScroll_ = false;
    const bool changed = currentPage_ != page;
    currentPage_ = page;
    pageControl_->setCurrentPage(page);
    updatePageAppearance();
    if (changed && onPageChanged_) {
        onPageChanged_(page);
    }
}

void CarouselView::setOnPageChanged(std::function<void(int)> callback) {
    onPageChanged_ = std::move(callback);
}

void CarouselView::startAutoPlay() {
    if (autoPlayInterval_ <= 0.0 || pages_.size() <= 1) {
        return;
    }
    if (GlassEnvironment::shared().reduceMotion()) {
        return;
    }
    scheduleAutoPlayTimer();
}

void CarouselView::stopAutoPlay() {
    if (autoPlayTimer_) {
        autoPlayTimer_->invalidate();
        autoPlayTimer_.reset();
    }
}

ipr::Size CarouselView::sizeThatFits(ipr::Size availableSize) const {
    return {availableSize.width, std::min(availableSize.height, 220.0)};
}

void CarouselView::layoutSubviews() {
    const auto bounds = this->bounds();
    const double pageControlHeight = showsPageControl_ && pages_.size() > 1 ? 28.0 : 0.0;
    scrollView_->setFrame({0.0, 0.0, bounds.size.width, std::max(0.0, bounds.size.height - pageControlHeight)});
    const auto viewport = scrollView_->bounds().size;
    const bool horizontal = direction_ == Direction::Horizontal;
    for (size_t i = 0; i < pages_.size(); ++i) {
        if (!pages_[i]) {
            continue;
        }
        pages_[i]->setFrame(horizontal
            ? ipr::Rect{viewport.width * static_cast<double>(i), 0.0, viewport.width, viewport.height}
            : ipr::Rect{0.0, viewport.height * static_cast<double>(i), viewport.width, viewport.height});
    }
    scrollView_->setContentSize(horizontal
        ? ipr::Size{viewport.width * static_cast<double>(pages_.size()), viewport.height}
        : ipr::Size{viewport.width, viewport.height * static_cast<double>(pages_.size())});
    const auto controlSize = pageControl_->sizeThatFits({bounds.size.width, pageControlHeight});
    pageControl_->setFrame({(bounds.size.width - controlSize.width) * 0.5,
                             bounds.size.height - pageControlHeight + (pageControlHeight - controlSize.height) * 0.5, controlSize.width, controlSize.height});
    const double arrowSize = 36.0;
    previousButton_->setFrame({8.0, (bounds.size.height - pageControlHeight - arrowSize) * 0.5, arrowSize, arrowSize});
    nextButton_->setFrame({bounds.size.width - arrowSize - 8.0, (bounds.size.height - pageControlHeight - arrowSize) * 0.5, arrowSize, arrowSize});
    updatePageAppearance();
}

void CarouselView::didMoveToWindow() {
    uiui::View::didMoveToWindow();
    bindDelegateIfNeeded();
    startAutoPlay();
}

void CarouselView::didMoveFromWindow(const std::shared_ptr<uiui::View> &fromWindow,
                                     const std::shared_ptr<uiui::View> &toWindow) {
    uiui::View::didMoveFromWindow(fromWindow, toWindow);
    if (!toWindow) {
        stopAutoPlay();
    }
}

void CarouselView::bindDelegateIfNeeded() {
    if (boundDelegate_) {
        return;
    }
    boundDelegate_ = true;
    auto self = std::static_pointer_cast<CarouselView>(shared_from_this());
    scrollView_->setDelegate(self);
}

void CarouselView::scrollViewDidScroll(uiui::ScrollView &scrollView) {
    if (updatingScroll_ || pages_.empty()) {
        return;
    }
    const auto bounds = scrollView.bounds();
    const bool horizontal = direction_ == Direction::Horizontal;
    const double stride = horizontal ? bounds.size.width : bounds.size.height;
    if (stride <= 0.0) {
        return;
    }
    const auto offset = scrollView.contentOffset();
    const double position = (horizontal ? offset.x : offset.y) / stride;
    const int page = std::clamp(static_cast<int>(std::lround(position)), 0, static_cast<int>(pages_.size()) - 1);
    if (page != currentPage_) {
        currentPage_ = page;
        pageControl_->setCurrentPage(page);
        if (onPageChanged_) {
            onPageChanged_(page);
        }
    }
    updatePageAppearance();
}

void CarouselView::scrollViewWillBeginDragging(uiui::ScrollView &) {
    dragging_ = true;
}

void CarouselView::scrollViewDidEndDragging(uiui::ScrollView &, bool willDecelerate) {
    if (!willDecelerate) {
        dragging_ = false;
    }
}

void CarouselView::scrollViewDidEndDecelerating(uiui::ScrollView &) {
    dragging_ = false;
}

void CarouselView::updatePageAppearance() {
    if (GlassEnvironment::shared().reduceMotion() || pages_.empty()) {
        for (auto &page : pages_) {
            if (page) {
                page->setAlpha(1.0);
            }
        }
        return;
    }
    const auto bounds = scrollView_->bounds();
    const bool horizontal = direction_ == Direction::Horizontal;
    const double stride = horizontal ? bounds.size.width : bounds.size.height;
    if (stride <= 0.0) {
        return;
    }
    const auto offset = scrollView_->contentOffset();
    const double position = (horizontal ? offset.x : offset.y) / stride;
    for (size_t i = 0; i < pages_.size(); ++i) {
        if (!pages_[i]) {
            continue;
        }
        const double distance = std::min(1.0, std::abs(static_cast<double>(i) - position));
        const double scale = 1.0 - 0.08 * distance;
        pages_[i]->setAlpha(1.0 - 0.45 * distance);
        pages_[i]->setTransform(ipr::Transform3D::affine(ipr::AffineTransform{scale, 0.0, 0.0, scale, 0.0, 0.0}));
    }
}

void CarouselView::detachPages() {
    for (auto &page : pages_) {
        if (page) {
            page->removeFromSuperview();
        }
    }
    pages_.clear();
}

void CarouselView::scheduleAutoPlayTimer() {
    stopAutoPlay();
    auto dispatcher = uiui::EventDispatcher::eventDispatcherForView(*this);
    if (!dispatcher) {
        return;
    }
    auto weakSelf = weak_from_this();
    const double interval = autoPlayInterval_;
    autoPlayTimer_ = uiui::Timer::create(interval, true, [weakSelf](uiui::Timer &) {
        auto self = std::static_pointer_cast<CarouselView>(weakSelf.lock());
        if (!self || self->dragging_ || self->pages_.size() <= 1) {
            return;
        }
        if (self->looping_) {
            self->goToRelativePage(1);
        } else if (self->currentPage_ + 1 < static_cast<int>(self->pages_.size())) {
            self->setCurrentPage(self->currentPage_ + 1, true);
        } else {
            self->setCurrentPage(0, true);
        }
    });
    dispatcher->addTimer(autoPlayTimer_);
}

void CarouselView::goToRelativePage(int delta) {
    if (pages_.empty()) {
        return;
    }
    const int count = static_cast<int>(pages_.size());
    int target = currentPage_ + delta;
    if (looping_) {
        target = (target % count + count) % count;
    } else {
        target = std::clamp(target, 0, count - 1);
    }
    setCurrentPage(target, true);
}

} // namespace momui
