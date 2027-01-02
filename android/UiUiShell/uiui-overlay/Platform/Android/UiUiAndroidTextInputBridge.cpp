//
//  Created by MOM on 2027/01/01.
//

#include "UiUiAndroidTextInputBridge.h"

#include <algorithm>
#include <cstdint>

namespace uiui {

namespace {

struct PlatformDispatchScope {
    AndroidTextInputBridge &bridge;
    bool &flag;
    PlatformDispatchScope(AndroidTextInputBridge &owner, bool &value) : bridge(owner), flag(value) {
        flag = true;
    }
    ~PlatformDispatchScope() {
        flag = false;
    }
};

} // namespace

std::shared_ptr<AndroidTextInputBridge> AndroidTextInputBridge::shared() {
    static const std::shared_ptr<AndroidTextInputBridge> instance(new AndroidTextInputBridge());
    return instance;
}

AndroidTextInputBridge::~AndroidTextInputBridge() {
    detach();
}

void AndroidTextInputBridge::attach(const std::shared_ptr<TextInputView> &input) {
    auto previous = input_.lock();
    if (previous == input) {
        if (input) {
            input->setPlatformDelegate(weak_from_this());
            if (input->isEditing() && onShowKeyboard_) {
                onShowKeyboard_(*input);
            }
        }
        return;
    }
    if (previous) {
        previous->setPlatformDelegate({});
        if (previous->isEditing()) {
            previous->endEditing();
        }
    }
    input_ = input;
    if (!input) {
        return;
    }
    input->setPlatformDelegate(weak_from_this());
    if (input->isEditing() && onShowKeyboard_) {
        onShowKeyboard_(*input);
    }
}

void AndroidTextInputBridge::detach() {
    auto input = input_.lock();
    input_.reset();
    if (!input) {
        return;
    }
    input->setPlatformDelegate({});
    if (input->isEditing()) {
        input->endEditing();
    }
    if (onHideKeyboard_) {
        onHideKeyboard_();
    }
}

void AndroidTextInputBridge::handleEvent(
    AndroidTextInputEvent event, const std::string &text, int arg0, int arg1
) {
    auto input = input_.lock();
    if (!input || !input->isEnabled()) {
        return;
    }
    PlatformDispatchScope dispatch(*this, dispatchingPlatformEvent_);
    input->setPlatformSyncSuppressed(true);
    switch (event) {
        case AndroidTextInputEvent::CommitText:
            input->insertText(text);
            break;
        case AndroidTextInputEvent::SetComposingText:
            input->setMarkedText(text);
            break;
        case AndroidTextInputEvent::FinishComposingText:
            input->commitMarkedText();
            break;
        case AndroidTextInputEvent::DeleteBackward:
            input->deleteBackward();
            break;
        case AndroidTextInputEvent::DeleteForward:
            input->deleteForward();
            break;
        case AndroidTextInputEvent::Submit:
            input->submit();
            break;
        case AndroidTextInputEvent::EndEditing:
            input->endEditing();
            break;
        case AndroidTextInputEvent::SetSelection: {
            const size_t start = utf16ToUtf8Index(input->text(), arg0);
            const size_t end = utf16ToUtf8Index(input->text(), arg1);
            input->setSelection(start, end);
            break;
        }
    }
    input->setPlatformSyncSuppressed(false);
}

size_t AndroidTextInputBridge::utf16ToUtf8Index(const std::string &text, int utf16Index) {
    if (utf16Index <= 0) {
        return 0;
    }
    size_t byteIndex = 0;
    int units = 0;
    while (byteIndex < text.size()) {
        const unsigned char lead = static_cast<unsigned char>(text[byteIndex]);
        size_t width = 1;
        uint32_t codePoint = lead;
        if ((lead & 0xE0) == 0xC0 && byteIndex + 1 < text.size()) {
            width = 2;
            codePoint = lead & 0x1Fu;
        } else if ((lead & 0xF0) == 0xE0 && byteIndex + 2 < text.size()) {
            width = 3;
            codePoint = lead & 0x0Fu;
        } else if ((lead & 0xF8) == 0xF0 && byteIndex + 3 < text.size()) {
            width = 4;
            codePoint = lead & 0x07u;
        }
        for (size_t i = 1; i < width; ++i) {
            codePoint = (codePoint << 6) | (static_cast<unsigned char>(text[byteIndex + i]) & 0x3Fu);
        }
        const int consumed = codePoint > 0xFFFF ? 2 : 1;
        if (units + consumed > utf16Index) {
            break;
        }
        units += consumed;
        byteIndex += width;
        if (units == utf16Index) {
            break;
        }
    }
    return byteIndex;
}

int AndroidTextInputBridge::utf8ToUtf16Index(const std::string &text, size_t utf8Index) {
    const size_t limit = std::min(utf8Index, text.size());
    size_t byteIndex = 0;
    int units = 0;
    while (byteIndex < limit) {
        const unsigned char lead = static_cast<unsigned char>(text[byteIndex]);
        size_t width = 1;
        uint32_t codePoint = lead;
        // Decode widths against the full string so a caller-provided byte offset that lands
        // inside a multibyte code point clamps back to the previous UTF-16 boundary.
        if ((lead & 0xE0) == 0xC0 && byteIndex + 1 < text.size()) {
            width = 2;
            codePoint = lead & 0x1Fu;
        } else if ((lead & 0xF0) == 0xE0 && byteIndex + 2 < text.size()) {
            width = 3;
            codePoint = lead & 0x0Fu;
        } else if ((lead & 0xF8) == 0xF0 && byteIndex + 3 < text.size()) {
            width = 4;
            codePoint = lead & 0x07u;
        }
        if (byteIndex + width > limit) {
            break;
        }
        for (size_t i = 1; i < width; ++i) {
            codePoint = (codePoint << 6) | (static_cast<unsigned char>(text[byteIndex + i]) & 0x3Fu);
        }
        units += codePoint > 0xFFFF ? 2 : 1;
        byteIndex += width;
    }
    return units;
}

void AndroidTextInputBridge::textInputDidBeginEditing(TextInputView &input) {
    if (onShowKeyboard_) {
        onShowKeyboard_(input);
    }
}

void AndroidTextInputBridge::textInputDidEndEditing(TextInputView &) {
    if (onHideKeyboard_) {
        onHideKeyboard_();
    }
}

void AndroidTextInputBridge::textInputDidChangeText(TextInputView &input) {
    if (dispatchingPlatformEvent_) {
        return;
    }
    if (onSyncText_) {
        onSyncText_(input.text());
    }
}

} // namespace uiui
