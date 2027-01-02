//
//  Created by MOM on 2027/01/01.
//

#pragma once

#include "UiUi/Views/TextInput/TextInputView.h"
#include <cstddef>
#include <functional>
#include <memory>
#include <string>

namespace uiui {

// Event kinds shared with com.hzs.mo.ui.host.UiUiNative.nativeTextInputEvent(int kind, ...).
enum class AndroidTextInputEvent : int {
    CommitText = 1,
    SetComposingText = 2,
    FinishComposingText = 3,
    DeleteBackward = 4,
    DeleteForward = 5,
    Submit = 6,
    EndEditing = 7,
    SetSelection = 8,
};

// Bridges a TextInputView to an Android IME InputConnection. The platform owns the JNI side:
// it installs `onShowKeyboard` / `onHideKeyboard` / `onSyncText` callbacks and feeds InputConnection
// edits back through `handleEvent`. One IME focus exists per process, so the bridge is a singleton;
// attaching a new TextInputView retires the previous binding.
class AndroidTextInputBridge final : public TextInputViewPlatformDelegate,
                                     public std::enable_shared_from_this<AndroidTextInputBridge> {
    public:
    static std::shared_ptr<AndroidTextInputBridge> shared();

    ~AndroidTextInputBridge() override;

    void attach(const std::shared_ptr<TextInputView> &input);
    void detach();

    std::shared_ptr<TextInputView> boundInput() const {
        return input_.lock();
    }

    bool isAttached() const {
        return !input_.expired();
    }

    void setOnShowKeyboard(std::function<void(const TextInputView &)> callback) {
        onShowKeyboard_ = std::move(callback);
    }

    void setOnHideKeyboard(std::function<void()> callback) {
        onHideKeyboard_ = std::move(callback);
    }

    void setOnSyncText(std::function<void(const std::string &)> callback) {
        onSyncText_ = std::move(callback);
    }

    // Platform InputConnection -> TextInputView.
    void handleEvent(AndroidTextInputEvent event, const std::string &text = {}, int arg0 = 0, int arg1 = 0);

    // Java strings and TextInputView use different index units: Java/InputConnection counts UTF-16
    // code units, TextInputView counts UTF-8 bytes. These helpers are public for unit contracts.
    static size_t utf16ToUtf8Index(const std::string &text, int utf16Index);
    static int utf8ToUtf16Index(const std::string &text, size_t utf8Index);

    // TextInputViewPlatformDelegate.
    void textInputDidBeginEditing(TextInputView &input) override;
    void textInputDidEndEditing(TextInputView &input) override;
    void textInputDidChangeText(TextInputView &input) override;

    private:
    AndroidTextInputBridge() = default;

    std::weak_ptr<TextInputView> input_;
    std::function<void(const TextInputView &)> onShowKeyboard_;
    std::function<void()> onHideKeyboard_;
    std::function<void(const std::string &)> onSyncText_;
    bool dispatchingPlatformEvent_ = false;
};

} // namespace uiui
