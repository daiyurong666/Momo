//
//  Created by MOM on 2027/01/01.
//

#pragma once

#include <cstddef>
#include <functional>
#include <memory>
#include <string>

namespace uiui {

class ViewController;
class Window;

struct ToastOptions {
    // Empty assigns a unique identifier. Passing an existing visible identifier updates it.
    std::string identifier;
    std::string title;
    std::string message;
    std::string actionTitle;
    std::function<void()> action;
    double duration = 2.4;
    bool dismissOnTap = true;
};

// Window-level glass toast host. Toasts stack above the safe area, expand from the bottom with a
// spring, auto-dismiss after `duration`, and pass through touches outside their bounds.
class ToastCenter {
    public:
    static ToastCenter &shared();

    ToastCenter(const ToastCenter &) = delete;
    ToastCenter &operator=(const ToastCenter &) = delete;

    // The host follows the window for its lifetime. Calling again with another window moves it.
    void attach(const std::shared_ptr<Window> &window);
    void show(const std::shared_ptr<Window> &window, ToastOptions options);
    void show(const std::shared_ptr<ViewController> &controller, ToastOptions options);

    void dismiss(const std::string &identifier);
    void dismissAll();
    size_t visibleCount() const;

    private:
    ToastCenter();
    ~ToastCenter();

    struct Impl;
    std::unique_ptr<Impl> impl_;
};

} // namespace uiui
