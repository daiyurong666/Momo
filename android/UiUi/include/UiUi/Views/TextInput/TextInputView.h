//
//  Created by MOM on 2027/01/01.
//

#pragma once

#include "UiUi/Animation/SpringState.h"
#include "UiUi/Colors/Color.h"
#include "UiUi/Views/Control/Control.h"
#include <functional>
#include <memory>
#include <string>

namespace uiui {

class Button;
class Label;
class TextInputView;
class View;
class VisualEffectView;

enum class TextInputKeyboardType { Default, Numeric, Phone, EmailAddress, Password };
enum class TextInputReturnKey { Default, Done, Go, Search, Send, Next };

// Platform hook implemented by an IME bridge. Keeping this separate from the public editing
// callbacks lets the bridge drive the system keyboard without clobbering page callbacks.
class TextInputViewPlatformDelegate {
    public:
    virtual ~TextInputViewPlatformDelegate() = default;
    virtual void textInputDidBeginEditing(TextInputView &) {}
    virtual void textInputDidEndEditing(TextInputView &) {}
    virtual void textInputDidChangeText(TextInputView &) {}
};

// Single-line glass text input. Text editing semantics (cursor, UTF-8 deletion, marked text / IME
// composition, clear, validation and shake) live in the control; the host connects `onBeginEditing`
// and the text callbacks to the platform IME bridge so the control stays independent of Android JNI.
class TextInputView : public Control {
    public:
    TextInputView();

    ~TextInputView() override;

    const std::string &text() const {
        return text_;
    }

    // Programmatic replacement; does not invoke onTextChanged. Ends any marked text.
    void setText(std::string text);

    // Platform editing primitives. All keep UTF-8 boundaries and notify onTextChanged.
    void insertText(const std::string &text);
    void deleteBackward();
    void deleteForward();

    // IME composition: marked text is shown after the committed text until committed or cleared.
    void setMarkedText(std::string text);
    void unmarkText();
    void commitMarkedText();
    bool hasMarkedText() const {
        return !markedText_.empty();
    }
    const std::string &markedText() const {
        return markedText_;
    }

    // Byte offset into text() in [0, text().size()], always on a UTF-8 code-point boundary.
    size_t cursorIndex() const {
        return cursorIndex_;
    }
    void setCursorIndex(size_t index);

    size_t selectionStart() const;
    size_t selectionEnd() const;
    void setSelection(size_t start, size_t end);
    bool hasSelection() const;

    void setPlaceholder(std::string placeholder);
    const std::string &placeholder() const;

    void setSecureTextEntry(bool secure);
    bool isSecureTextEntry() const;

    void setKeyboardType(TextInputKeyboardType type);

    TextInputKeyboardType keyboardType() const {
        return keyboardType_;
    }

    void setReturnKeyType(TextInputReturnKey type);

    TextInputReturnKey returnKeyType() const {
        return returnKeyType_;
    }

    void setShowsClearButton(bool shows);

    bool showsClearButton() const {
        return showsClearButton_;
    }

    bool isEditing() const {
        return editing_;
    }

    void beginEditing();
    void endEditing();
    // Invokes the submit callback for the current committed text without ending editing.
    void submit();

    void setOnBeginEditing(std::function<void(TextInputView &)> callback);
    void setOnTextChanged(std::function<void(const std::string &)> callback);
    void setOnSubmit(std::function<void(const std::string &)> callback);
    void setOnEndEditing(std::function<void(TextInputView &)> callback);
    void setOnClear(std::function<void()> callback);

    // Platform IME bridge hooks (weak to avoid a control <-> bridge cycle).
    void setPlatformDelegate(std::weak_ptr<TextInputViewPlatformDelegate> delegate);
    std::weak_ptr<TextInputViewPlatformDelegate> platformDelegate() const {
        return platformDelegate_;
    }
    // While a platform bridge dispatches an IME edit, echoed change notifications are suppressed.
    void setPlatformSyncSuppressed(bool suppressed) {
        platformSyncSuppressed_ = suppressed;
    }

    // Empty clears the error state. A non-empty message is drawn under the field and expands
    // sizeThatFits by 18 points.
    void setValidationMessage(std::string message);
    const std::string &validationMessage() const {
        return validationMessage_;
    }

    // Horizontal damped oscillation used for validation errors.
    void shake();

    ipr::Size sizeThatFits(ipr::Size availableSize) const override;

    ControlEvent controlEventsForActionTriggered() const override {
        return ControlEvent::TouchUpInside;
    }

    protected:
    void layoutSubviews() override;

    void traitCollectionDidChange(const TraitCollection &previous) override;

    void tintColorDidChange() override;

    void stateDidChange() override;

    bool advanceAnimations(double timestamp) override;

    void sendActionsForEvents(ControlEvent events, const Event *event) override;

    void didMoveFromWindow(const std::shared_ptr<View> &fromWindow, const std::shared_ptr<View> &toWindow) override;

    private:
    std::string displayText() const;
    void notifyTextChanged();
    void notifyPlatformTextDidChange();
    void applyColors();
    void applyShakeTransform();
    void updateCaret();
    void clearText();

    std::shared_ptr<VisualEffectView> background_;
    std::shared_ptr<Label> textLabel_;
    std::shared_ptr<Label> placeholderLabel_;
    std::shared_ptr<Label> errorLabel_;
    std::shared_ptr<View> caret_;
    std::shared_ptr<Button> clearButton_;

    std::string text_;
    std::string placeholder_;
    std::string markedText_;
    std::string validationMessage_;
    size_t cursorIndex_ = 0;
    size_t selectionAnchor_ = 0;
    bool editing_ = false;
    bool secure_ = false;
    bool showsClearButton_ = true;
    bool platformSyncSuppressed_ = false;
    TextInputKeyboardType keyboardType_ = TextInputKeyboardType::Default;
    TextInputReturnKey returnKeyType_ = TextInputReturnKey::Default;

    SpringState focusProgress_{0.0, Spring::fromResponse(0.24, 0.86)};
    SpringState shakeOffset_{0.0, Spring::fromResponse(0.36, 0.32)};
    double lastAnimationTimestamp_ = 0.0;

    std::function<void(TextInputView &)> onBeginEditing_;
    std::function<void(const std::string &)> onTextChanged_;
    std::function<void(const std::string &)> onSubmit_;
    std::function<void(TextInputView &)> onEndEditing_;
    std::function<void()> onClear_;
    std::weak_ptr<TextInputViewPlatformDelegate> platformDelegate_;
};

} // namespace uiui
