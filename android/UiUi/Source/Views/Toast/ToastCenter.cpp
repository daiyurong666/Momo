//
//  Created by MOM on 2027/01/01.
//

#include "UiUi/Views/Toast/ToastCenter.h"
#include "UiUi/Animation/Spring.h"
#include "UiUi/Animation/SpringState.h"
#include "UiUi/Application/Window.h"
#include "UiUi/Controllers/ViewController.h"
#include "UiUi/Events/EventDispatcher.h"
#include "UiUi/Events/Timer/Timer.h"
#include "UiUi/Views/Button/Button.h"
#include "UiUi/Views/Label/Label.h"
#include "UiUi/Views/VisualEffectView/VisualEffectView.h"
#include "UiUi/VisualEffects/GlassEffect.h"

#include <algorithm>
#include <cmath>
#include <utility>
#include <vector>

namespace uiui {

namespace {

bool includesTouchUpInside(ControlEvent events) {
    return (static_cast<uint32_t>(events) & static_cast<uint32_t>(ControlEvent::TouchUpInside)) != 0;
}

} // namespace

namespace detail {

class ToastItemView : public Control {
    public:
    explicit ToastItemView(const ToastOptions &options) : options_(options) {
        setClipsToBounds(false);
        background_ = std::make_shared<VisualEffectView>(GlassEffect::effectWithStyle(GlassEffectStyle::Regular));
        background_->setUserInteractionEnabled(false);
        titleLabel_ = std::make_shared<Label>();
        messageLabel_ = std::make_shared<Label>();
        actionButton_ = std::make_shared<Button>(ButtonType::Custom);

        titleLabel_->setFont(Font::systemFont(15.0, FontWeight::Semibold));
        titleLabel_->setTextColor(Color::label());
        titleLabel_->setNumberOfLines(0);
        titleLabel_->setLineBreakMode(LineBreakMode::WordWrapping);
        titleLabel_->setUserInteractionEnabled(false);
        titleLabel_->setText(options_.title);

        messageLabel_->setFont(Font::systemFont(13.0, FontWeight::Regular));
        messageLabel_->setTextColor(Color::secondaryLabel());
        messageLabel_->setNumberOfLines(0);
        messageLabel_->setLineBreakMode(LineBreakMode::WordWrapping);
        messageLabel_->setUserInteractionEnabled(false);
        messageLabel_->setText(options_.message);

        const bool hasAction = !options_.actionTitle.empty();
        actionButton_->setHidden(!hasAction);
        if (hasAction) {
            ButtonConfiguration configuration;
            configuration.style = ButtonConfiguration::Style::Plain;
            configuration.title = options_.actionTitle;
            configuration.foregroundColor = Color::tintColor();
            configuration.backgroundColor = Color::clear();
            configuration.contentInsets = {6.0, 8.0, 6.0, 8.0};
            configuration.cornerRadius = 12.0;
            configuration.titleFont = Font::systemFont(15.0, FontWeight::Medium);
            actionButton_->setConfiguration(configuration);
            actionButton_->addAction([this](std::shared_ptr<Control>) {
                if (onAction_) {
                    onAction_();
                }
            }, ControlEvent::TouchUpInside);
        }

        addSubview(background_);
        addSubview(titleLabel_);
        addSubview(messageLabel_);
        addSubview(actionButton_);
    }

    void setOnTap(std::function<void()> callback) {
        onTap_ = std::move(callback);
    }

    void setOnAction(std::function<void()> callback) {
        onAction_ = std::move(callback);
    }

    ipr::Size sizeThatFits(ipr::Size availableSize) const override {
        const double width = availableSize.width > 0.0 ? availableSize.width : 320.0;
        const double actionWidth = hasAction() ? 88.0 : 0.0;
        const double textWidth = std::max(40.0, width - 32.0 - actionWidth);
        double contentHeight = 0.0;
        const double titleHeight = options_.title.empty() ? 0.0 : titleLabel_->sizeThatFits({textWidth, 1000.0}).height;
        const double messageHeight = options_.message.empty() ? 0.0 : messageLabel_->sizeThatFits({textWidth, 1000.0}).height;
        contentHeight = titleHeight + messageHeight + ((titleHeight > 0.0 && messageHeight > 0.0) ? 3.0 : 0.0);
        const double height = std::max(52.0, std::ceil(contentHeight + 28.0));
        return {width, height};
    }

    protected:
    void layoutSubviews() override {
        Control::layoutSubviews();
        const auto b = bounds();
        background_->setFrame({0.0, 0.0, b.size.width, b.size.height});
        background_->setContinuousCornerRadius(18.0);

        const bool actionVisible = hasAction();
        const double actionWidth = actionVisible ? 76.0 : 0.0;
        if (actionVisible) {
            const double actionHeight = 40.0;
            actionButton_->setFrame({
                b.size.width - 12.0 - actionWidth,
                (b.size.height - actionHeight) * 0.5,
                actionWidth,
                actionHeight
            });
        }
        const double textX = 16.0;
        const double textWidth = std::max(40.0, b.size.width - textX - 16.0 - (actionVisible ? actionWidth + 8.0 : 0.0));
        const double titleHeight = options_.title.empty() ? 0.0 : titleLabel_->sizeThatFits({textWidth, 1000.0}).height;
        const double messageHeight = options_.message.empty() ? 0.0 : messageLabel_->sizeThatFits({textWidth, 1000.0}).height;
        const double gap = (titleHeight > 0.0 && messageHeight > 0.0) ? 3.0 : 0.0;
        const double contentHeight = titleHeight + gap + messageHeight;
        double y = std::max(10.0, (b.size.height - contentHeight) * 0.5);
        if (!options_.title.empty()) {
            titleLabel_->setFrame({textX, y, textWidth, titleHeight});
            y += titleHeight + gap;
        }
        if (!options_.message.empty()) {
            messageLabel_->setFrame({textX, y, textWidth, messageHeight});
        }
    }

    void sendActionsForEvents(ControlEvent events, const Event *event) override {
        if (includesTouchUpInside(events) && onTap_) {
            onTap_();
        }
        Control::sendActionsForEvents(events, event);
    }

    private:
    bool hasAction() const {
        return !options_.actionTitle.empty();
    }

    ToastOptions options_;
    std::shared_ptr<VisualEffectView> background_;
    std::shared_ptr<Label> titleLabel_;
    std::shared_ptr<Label> messageLabel_;
    std::shared_ptr<Button> actionButton_;
    std::function<void()> onTap_;
    std::function<void()> onAction_;
};

class ToastHostView : public View {
    public:
    explicit ToastHostView(std::weak_ptr<Window> window) : window_(std::move(window)) {
        setBackgroundColor(Color::clear());
        setUserInteractionEnabled(true);
        setClipsToBounds(false);
    }

    ~ToastHostView() override = default;

    void addToast(ToastOptions options) {
        syncWindowSize();
        if (options.identifier.empty()) {
            options.identifier = "toast-" + std::to_string(++nextIdentifier_);
        }
        // Replacing an existing id removes the old entry immediately so the new one starts fresh.
        for (auto it = entries_.begin(); it != entries_.end(); ++it) {
            if (it->options.identifier == options.identifier) {
                if (it->timer) {
                    it->timer->invalidate();
                }
                if (it->view) {
                    it->view->removeFromSuperview();
                }
                entries_.erase(it);
                break;
            }
        }
        // Keep at most three visible toasts; evict the oldest immediately.
        while (entries_.size() >= 3) {
            auto &oldest = entries_.front();
            if (oldest.timer) {
                oldest.timer->invalidate();
            }
            if (oldest.view) {
                oldest.view->removeFromSuperview();
            }
            entries_.erase(entries_.begin());
        }

        const std::string identifier = options.identifier;
        const auto action = options.action;
        const double duration = options.duration;
        auto item = std::make_shared<ToastItemView>(options);
        const std::weak_ptr<ToastHostView> weakHost = std::static_pointer_cast<ToastHostView>(weak_from_this().lock());
        item->setOnTap([weakHost, identifier]() {
            if (auto host = weakHost.lock()) {
                host->dismiss(identifier);
            }
        });
        item->setOnAction([weakHost, identifier, action]() {
            if (action) {
                action();
            }
            if (auto host = weakHost.lock()) {
                host->dismiss(identifier);
            }
        });
        item->setAlpha(0.0);
        addSubview(item);

        Entry entry;
        entry.options = options;
        entry.view = item;
        entry.alpha.setSpring(Spring::fromResponse(0.28, 0.88));
        entry.alpha.snap(0.0);
        entry.alpha.setTarget(1.0);
        entry.offset.setSpring(Spring::fromResponse(0.32, 0.82));
        entry.offset.snap(14.0);
        entry.offset.setTarget(0.0);
        entries_.push_back(std::move(entry));
        auto &stored = entries_.back();

        if (duration > 0.0) {
            if (auto dispatcher = EventDispatcher::eventDispatcherForView(*this)) {
                stored.timer = Timer::create(duration, false, [weakHost, identifier](Timer &) {
                    if (auto host = weakHost.lock()) {
                        host->dismiss(identifier);
                    }
                });
                dispatcher->addTimer(stored.timer);
            }
        }
        layoutItems();
        setNeedsAnimationUpdate();
    }

    void dismiss(const std::string &identifier) {
        for (auto &entry : entries_) {
            if (entry.options.identifier != identifier || entry.dismissing) {
                continue;
            }
            entry.dismissing = true;
            if (entry.timer) {
                entry.timer->invalidate();
                entry.timer.reset();
            }
            entry.alpha.setTarget(0.0);
            entry.offset.setTarget(10.0);
            setNeedsAnimationUpdate();
            break;
        }
    }

    void dismissAll() {
        for (auto &entry : entries_) {
            if (entry.dismissing) {
                continue;
            }
            entry.dismissing = true;
            if (entry.timer) {
                entry.timer->invalidate();
                entry.timer.reset();
            }
            entry.alpha.setTarget(0.0);
            entry.offset.setTarget(10.0);
            setNeedsAnimationUpdate();
        }
    }

    size_t visibleCount() const {
        size_t count = 0;
        for (const auto &entry : entries_) {
            if (!entry.dismissing) {
                ++count;
            }
        }
        return count;
    }

    std::shared_ptr<View> hitTest(ipr::Point point) override {
        if (isHidden() || !isUserInteractionEnabled() || alpha() <= 0.01) {
            return nullptr;
        }
        if (!pointInside(point)) {
            return nullptr;
        }
        const auto children = subviews();
        for (auto it = children.rbegin(); it != children.rend(); ++it) {
            if (!*it || (*it)->superview().get() != this) {
                continue;
            }
            const auto local = convertPointToView(point, *it);
            if (!local) {
                continue;
            }
            if (auto hit = (*it)->hitTest(*local)) {
                return hit;
            }
        }
        // Empty host area: return null so the window continues hit testing underlying views.
        return nullptr;
    }

    protected:
    void layoutSubviews() override {
        View::layoutSubviews();
        syncWindowSize();
        layoutItems();
    }

    bool advanceAnimations(double timestamp) override {
        syncWindowSize();
        if (!std::isfinite(timestamp)) {
            for (const auto &entry : entries_) {
                if (entry.alpha.isRunning() || entry.offset.isRunning()) {
                    return true;
                }
            }
            return false;
        }
        const double dt = lastTimestamp_ > 0.0 ? std::max(0.0, timestamp - lastTimestamp_) : 0.0;
        lastTimestamp_ = timestamp;
        bool running = false;
        bool removed = false;
        for (auto &entry : entries_) {
            if (!entry.view) {
                continue;
            }
            if (entry.alpha.isRunning()) {
                running = entry.alpha.advance(dt, SpringTolerance::precise()) || running;
            }
            if (entry.offset.isRunning()) {
                running = entry.offset.advance(dt, SpringTolerance::precise()) || running;
            }
            entry.view->setAlpha(std::clamp(entry.alpha.value(), 0.0, 1.0));
        }
        for (auto it = entries_.begin(); it != entries_.end();) {
            if (it->dismissing && it->alpha.isSettled() && it->offset.isSettled()) {
                if (it->view) {
                    it->view->removeFromSuperview();
                }
                it = entries_.erase(it);
                removed = true;
            } else {
                ++it;
            }
        }
        if (running || removed) {
            layoutItems();
        }
        if (!running) {
            lastTimestamp_ = 0.0;
        }
        return running;
    }

    private:
    struct Entry {
        ToastOptions options;
        std::shared_ptr<ToastItemView> view;
        std::shared_ptr<Timer> timer;
        SpringState alpha;
        SpringState offset;
        bool dismissing = false;
    };

    void syncWindowSize() {
        if (auto window = window_.lock()) {
            const auto target = window->bounds().size;
            if (target.width != syncedWindowSize_.width || target.height != syncedWindowSize_.height) {
                syncedWindowSize_ = target;
                setFrame({0.0, 0.0, target.width, target.height});
            }
        }
    }

    void layoutItems() {
        const auto b = bounds();
        if (b.size.width <= 0.0 || b.size.height <= 0.0) {
            return;
        }
        const double width = std::min(360.0, std::max(0.0, b.size.width - 32.0));
        const double insets = safeAreaInsets().bottom;
        double bottom = b.size.height - insets - 24.0;
        for (auto it = entries_.rbegin(); it != entries_.rend(); ++it) {
            if (!it->view) {
                continue;
            }
            const double height = it->view->sizeThatFits({width, 2000.0}).height;
            const double y = bottom - height;
            it->view->setFrame({
                (b.size.width - width) * 0.5,
                y + it->offset.value(),
                width,
                height
            });
            bottom = y - 10.0;
        }
    }

    std::weak_ptr<Window> window_;
    ipr::Size syncedWindowSize_{0.0, 0.0};
    std::vector<Entry> entries_;
    uint64_t nextIdentifier_ = 0;
    double lastTimestamp_ = 0.0;
};

} // namespace detail

struct ToastCenter::Impl {
    std::weak_ptr<Window> window;
    std::shared_ptr<detail::ToastHostView> host;
};

ToastCenter &ToastCenter::shared() {
    static ToastCenter *instance = new ToastCenter();
    return *instance;
}

ToastCenter::ToastCenter() : impl_(std::make_unique<Impl>()) {}

ToastCenter::~ToastCenter() = default;

void ToastCenter::attach(const std::shared_ptr<Window> &window) {
    if (!window) {
        return;
    }
    if (impl_->window.lock() == window && impl_->host) {
        const auto bounds = window->bounds();
        impl_->host->setFrame({0.0, 0.0, bounds.size.width, bounds.size.height});
        return;
    }
    if (impl_->host) {
        impl_->host->removeFromSuperview();
    }
    impl_->window = window;
    impl_->host = std::make_shared<detail::ToastHostView>(window);
    impl_->host->setFrame({0.0, 0.0, window->bounds().size.width, window->bounds().size.height});
    window->addSubview(impl_->host);
}

void ToastCenter::show(const std::shared_ptr<Window> &window, ToastOptions options) {
    if (!window) {
        return;
    }
    attach(window);
    if (impl_->host) {
        impl_->host->addToast(std::move(options));
    }
}

void ToastCenter::show(const std::shared_ptr<ViewController> &controller, ToastOptions options) {
    if (!controller) {
        return;
    }
    const auto view = controller->view();
    if (!view) {
        return;
    }
    if (const auto window = view->window()) {
        show(window, std::move(options));
    }
}

void ToastCenter::dismiss(const std::string &identifier) {
    if (impl_->host) {
        impl_->host->dismiss(identifier);
    }
}

void ToastCenter::dismissAll() {
    if (impl_->host) {
        impl_->host->dismissAll();
    }
}

size_t ToastCenter::visibleCount() const {
    return impl_->host ? impl_->host->visibleCount() : 0;
}

} // namespace uiui
