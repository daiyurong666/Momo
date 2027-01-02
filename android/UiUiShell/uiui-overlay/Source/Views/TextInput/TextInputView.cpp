//
//  Created by MOM on 2027/01/01.
//

#include "UiUi/Views/TextInput/TextInputView.h"
#include "UiUi/Views/Button/Button.h"
#include "UiUi/Views/Label/Label.h"
#include "UiUi/Views/VisualEffectView/VisualEffectView.h"
#include "UiUi/VisualEffects/GlassEffect.h"

#include <algorithm>
#include <cmath>

namespace uiui {

namespace {

bool hasEvent(ControlEvent events, ControlEvent event) {
    return (static_cast<uint32_t>(events) & static_cast<uint32_t>(event)) != 0;
}

bool isContinuationByte(char c) {
    return (static_cast<unsigned char>(c) & 0xC0u) == 0x80u;
}

size_t normalizeIndex(const std::string &text, size_t index) {
    index = std::min(index, text.size());
    while (index > 0 && index < text.size() && isContinuationByte(text[index])) {
        --index;
    }
    return index;
}

size_t previousBoundary(const std::string &text, size_t index) {
    index = normalizeIndex(text, index);
    if (index == 0) {
        return 0;
    }
    --index;
    while (index > 0 && isContinuationByte(text[index])) {
        --index;
    }
    return index;
}

size_t nextBoundary(const std::string &text, size_t index) {
    index = normalizeIndex(text, index);
    if (index >= text.size()) {
        return text.size();
    }
    ++index;
    while (index < text.size() && isContinuationByte(text[index])) {
        ++index;
    }
    return index;
}

size_t codePointCount(const std::string &text, size_t limit) {
    size_t count = 0;
    for (size_t i = 0; i < limit && i < text.size();) {
        i = nextBoundary(text, i);
        ++count;
    }
    return count;
}

std::string maskedString(size_t count) {
    static const std::string bullet = "\xE2\x80\xA2";
    std::string result;
    result.reserve(count * bullet.size());
    for (size_t i = 0; i < count; ++i) {
        result += bullet;
    }
    return result;
}

double measuredWidth(const std::string &text, const Font &font) {
    if (text.empty()) {
        return 0.0;
    }
    Label probe;
    probe.setFont(font);
    probe.setNumberOfLines(1);
    probe.setText(text);
    return probe.sizeThatFits({0.0, 0.0}).width;
}

} // namespace

TextInputView::TextInputView() {
    setClipsToBounds(false);
    background_ = std::make_shared<VisualEffectView>(GlassEffect::effectWithStyle(GlassEffectStyle::Clear));
    background_->setUserInteractionEnabled(false);
    textLabel_ = std::make_shared<Label>();
    placeholderLabel_ = std::make_shared<Label>();
    errorLabel_ = std::make_shared<Label>();
    caret_ = std::make_shared<View>();
    clearButton_ = std::make_shared<Button>(ButtonType::Custom);

    textLabel_->setFont(Font::systemFont(16.0, FontWeight::Regular));
    textLabel_->setNumberOfLines(1);
    textLabel_->setLineBreakMode(LineBreakMode::TruncatingTail);
    textLabel_->setUserInteractionEnabled(false);

    placeholderLabel_->setFont(Font::systemFont(16.0, FontWeight::Regular));
    placeholderLabel_->setNumberOfLines(1);
    placeholderLabel_->setLineBreakMode(LineBreakMode::TruncatingTail);
    placeholderLabel_->setTextColor(Color::placeholderText());
    placeholderLabel_->setUserInteractionEnabled(false);

    errorLabel_->setFont(Font::systemFont(12.0, FontWeight::Regular));
    errorLabel_->setNumberOfLines(1);
    errorLabel_->setLineBreakMode(LineBreakMode::TruncatingTail);
    errorLabel_->setTextColor(Color::systemRed());
    errorLabel_->setUserInteractionEnabled(false);
    errorLabel_->setHidden(true);

    caret_->setBackgroundColor(Color::tintColor());
    caret_->setUserInteractionEnabled(false);
    caret_->setHidden(true);

    ButtonConfiguration clearConfig;
    clearConfig.style = ButtonConfiguration::Style::Plain;
    clearConfig.title = "\xC3\x97";
    clearConfig.foregroundColor = Color::secondaryLabel();
    clearConfig.backgroundColor = Color::clear();
    clearConfig.contentInsets = {0.0, 0.0, 0.0, 0.0};
    clearConfig.cornerRadius = 0.0;
    clearConfig.titleFont = Font::systemFont(18.0, FontWeight::Medium);
    clearButton_->setConfiguration(clearConfig);
    clearButton_->addAction([this](std::shared_ptr<Control>) {
        if (isEnabled()) {
            clearText();
        }
    }, ControlEvent::TouchUpInside);

    addSubview(background_);
    addSubview(textLabel_);
    addSubview(placeholderLabel_);
    addSubview(caret_);
    addSubview(clearButton_);
    addSubview(errorLabel_);

    focusProgress_.snap(0.0);
    applyColors();
    applyShakeTransform();
}

TextInputView::~TextInputView() = default;

void TextInputView::setText(std::string text) {
    markedText_.clear();
    text_ = std::move(text);
    cursorIndex_ = text_.size();
    selectionAnchor_ = cursorIndex_;
    textLabel_->setText(displayText());
    notifyPlatformTextDidChange();
    setNeedsLayout();
}

void TextInputView::insertText(const std::string &text) {
    if (text.empty() || !isEnabled()) {
        return;
    }
    if (hasSelection()) {
        const size_t start = selectionStart();
        const size_t end = selectionEnd();
        text_.erase(start, end - start);
        cursorIndex_ = start;
        selectionAnchor_ = start;
    }
    cursorIndex_ = normalizeIndex(text_, cursorIndex_);
    text_.insert(cursorIndex_, text);
    cursorIndex_ += text.size();
    selectionAnchor_ = cursorIndex_;
    markedText_.clear();
    notifyTextChanged();
}

void TextInputView::deleteForward() {
    if (!isEnabled()) {
        return;
    }
    if (!markedText_.empty()) {
        markedText_.clear();
        cursorIndex_ = normalizeIndex(text_, cursorIndex_);
        selectionAnchor_ = cursorIndex_;
        textLabel_->setText(displayText());
        setNeedsLayout();
        return;
    }
    if (hasSelection()) {
        const size_t start = selectionStart();
        const size_t end = selectionEnd();
        text_.erase(start, end - start);
        cursorIndex_ = start;
        selectionAnchor_ = start;
    } else {
        const size_t start = normalizeIndex(text_, cursorIndex_);
        if (start >= text_.size()) {
            return;
        }
        const size_t end = nextBoundary(text_, start);
        if (end == start) {
            return;
        }
        text_.erase(start, end - start);
        cursorIndex_ = start;
        selectionAnchor_ = start;
    }
    notifyTextChanged();
}

void TextInputView::deleteBackward() {
    if (!isEnabled()) {
        return;
    }
    if (!markedText_.empty()) {
        markedText_.clear();
        cursorIndex_ = normalizeIndex(text_, cursorIndex_);
        selectionAnchor_ = cursorIndex_;
        textLabel_->setText(displayText());
        setNeedsLayout();
        return;
    }
    if (hasSelection()) {
        const size_t start = selectionStart();
        const size_t end = selectionEnd();
        text_.erase(start, end - start);
        cursorIndex_ = start;
        selectionAnchor_ = start;
    } else {
        const size_t start = previousBoundary(text_, cursorIndex_);
        if (start == cursorIndex_) {
            return;
        }
        text_.erase(start, cursorIndex_ - start);
        cursorIndex_ = start;
        selectionAnchor_ = start;
    }
    notifyTextChanged();
}

void TextInputView::setMarkedText(std::string text) {
    markedText_ = std::move(text);
    // Clearing the composition must repaint the label as well, otherwise the old marked
    // glyphs stay on screen after the IME cancels composition.
    textLabel_->setText(displayText());
    setNeedsLayout();
}

void TextInputView::unmarkText() {
    markedText_.clear();
    textLabel_->setText(displayText());
    setNeedsLayout();
}

void TextInputView::commitMarkedText() {
    if (markedText_.empty()) {
        return;
    }
    std::string committed = std::move(markedText_);
    markedText_.clear();
    insertText(committed);
}

void TextInputView::setCursorIndex(size_t index) {
    cursorIndex_ = normalizeIndex(text_, index);
    selectionAnchor_ = cursorIndex_;
    updateCaret();
}

size_t TextInputView::selectionStart() const {
    return std::min(cursorIndex_, selectionAnchor_);
}

size_t TextInputView::selectionEnd() const {
    return std::max(cursorIndex_, selectionAnchor_);
}

void TextInputView::setSelection(size_t start, size_t end) {
    selectionAnchor_ = normalizeIndex(text_, start);
    cursorIndex_ = normalizeIndex(text_, end);
    updateCaret();
}

bool TextInputView::hasSelection() const {
    return selectionStart() != selectionEnd();
}

void TextInputView::setPlaceholder(std::string placeholder) {
    if (placeholder_ == placeholder) {
        return;
    }
    placeholder_ = std::move(placeholder);
    placeholderLabel_->setText(placeholder_);
    setNeedsLayout();
}

const std::string &TextInputView::placeholder() const {
    return placeholder_;
}

void TextInputView::setSecureTextEntry(bool secure) {
    if (secure_ == secure) {
        return;
    }
    secure_ = secure;
    textLabel_->setText(displayText());
    setNeedsLayout();
}

bool TextInputView::isSecureTextEntry() const {
    return secure_;
}

void TextInputView::setKeyboardType(TextInputKeyboardType type) {
    keyboardType_ = type;
}

void TextInputView::setReturnKeyType(TextInputReturnKey type) {
    returnKeyType_ = type;
}

void TextInputView::setShowsClearButton(bool shows) {
    if (showsClearButton_ == shows) {
        return;
    }
    showsClearButton_ = shows;
    setNeedsLayout();
}

void TextInputView::beginEditing() {
    if (!isEnabled() || editing_) {
        return;
    }
    editing_ = true;
    markedText_.clear();
    focusProgress_.setTarget(1.0);
    lastAnimationTimestamp_ = 0.0;
    setNeedsAnimationUpdate();
    updateCaret();
    if (auto delegate = platformDelegate_.lock()) {
        delegate->textInputDidBeginEditing(*this);
    }
    if (onBeginEditing_) {
        onBeginEditing_(*this);
    }
}

void TextInputView::endEditing() {
    if (!editing_) {
        return;
    }
    editing_ = false;
    markedText_.clear();
    textLabel_->setText(displayText());
    focusProgress_.setTarget(0.0);
    lastAnimationTimestamp_ = 0.0;
    setNeedsAnimationUpdate();
    updateCaret();
    if (auto delegate = platformDelegate_.lock()) {
        delegate->textInputDidEndEditing(*this);
    }
    if (onEndEditing_) {
        onEndEditing_(*this);
    }
}

void TextInputView::submit() {
    if (onSubmit_) {
        onSubmit_(text_);
    }
}

void TextInputView::setOnBeginEditing(std::function<void(TextInputView &)> callback) {
    onBeginEditing_ = std::move(callback);
}

void TextInputView::setOnTextChanged(std::function<void(const std::string &)> callback) {
    onTextChanged_ = std::move(callback);
}

void TextInputView::setOnSubmit(std::function<void(const std::string &)> callback) {
    onSubmit_ = std::move(callback);
}

void TextInputView::setOnEndEditing(std::function<void(TextInputView &)> callback) {
    onEndEditing_ = std::move(callback);
}

void TextInputView::setOnClear(std::function<void()> callback) {
    onClear_ = std::move(callback);
}

void TextInputView::setPlatformDelegate(std::weak_ptr<TextInputViewPlatformDelegate> delegate) {
    platformDelegate_ = std::move(delegate);
}

void TextInputView::setValidationMessage(std::string message) {
    if (validationMessage_ == message) {
        return;
    }
    validationMessage_ = std::move(message);
    errorLabel_->setText(validationMessage_);
    errorLabel_->setHidden(validationMessage_.empty());
    setNeedsLayout();
}

void TextInputView::shake() {
    if (!isEnabled()) {
        return;
    }
    shakeOffset_.setValue(0.0);
    shakeOffset_.setTarget(0.0);
    shakeOffset_.setVelocity(-360.0);
    lastAnimationTimestamp_ = 0.0;
    setNeedsAnimationUpdate();
}

ipr::Size TextInputView::sizeThatFits(ipr::Size availableSize) const {
    const double width = availableSize.width > 0.0 ? availableSize.width : 280.0;
    const double height = validationMessage_.empty() ? 44.0 : 62.0;
    return {width, height};
}

void TextInputView::layoutSubviews() {
    Control::layoutSubviews();
    const auto bounds = this->bounds();
    const double width = bounds.size.width;
    const double inputHeight = std::min(44.0, bounds.size.height);
    background_->setFrame({0.0, 0.0, width, inputHeight});
    background_->setContinuousCornerRadius(14.0);

    const bool showClear = showsClearButton_ && !text_.empty();
    clearButton_->setHidden(!showClear);
    const double clearReserve = showClear ? 44.0 : 0.0;
    clearButton_->setFrame({std::max(0.0, width - 44.0), 2.0, 40.0, std::max(0.0, inputHeight - 4.0)});

    const double textX = 14.0;
    const double textWidth = std::max(0.0, width - textX - 14.0 - clearReserve);
    textLabel_->setFrame({textX, 0.0, textWidth, inputHeight});
    placeholderLabel_->setFrame({textX, 0.0, textWidth, inputHeight});
    textLabel_->setText(displayText());
    placeholderLabel_->setText(placeholder_);
    placeholderLabel_->setHidden(!text_.empty() || !markedText_.empty());

    errorLabel_->setFrame({textX, 46.0, std::max(0.0, width - textX * 2.0), 16.0});
    errorLabel_->setHidden(validationMessage_.empty());
    if (!validationMessage_.empty()) {
        errorLabel_->setText(validationMessage_);
    }
    updateCaret();
}

void TextInputView::traitCollectionDidChange(const TraitCollection &previous) {
    Control::traitCollectionDidChange(previous);
    applyColors();
}

void TextInputView::tintColorDidChange() {
    Control::tintColorDidChange();
    applyColors();
}

void TextInputView::stateDidChange() {
    setAlpha(isEnabled() ? 1.0 : 0.55);
    if (!isEnabled() && editing_) {
        endEditing();
    }
    if (existingPointerInteraction()) {
        invalidatePointerInteraction();
    }
}

void TextInputView::applyColors() {
    textLabel_->setTextColor(Color::label());
    placeholderLabel_->setTextColor(Color::placeholderText());
    errorLabel_->setTextColor(Color::systemRed());
    caret_->setBackgroundColor(Color::tintColor());
    ButtonConfiguration clearConfig;
    clearConfig.style = ButtonConfiguration::Style::Plain;
    clearConfig.title = "\xC3\x97";
    clearConfig.foregroundColor = Color::secondaryLabel();
    clearConfig.backgroundColor = Color::clear();
    clearConfig.contentInsets = {0.0, 0.0, 0.0, 0.0};
    clearConfig.cornerRadius = 0.0;
    clearConfig.titleFont = Font::systemFont(18.0, FontWeight::Medium);
    clearButton_->setConfiguration(clearConfig);
}

std::string TextInputView::displayText() const {
    const std::string combined = text_ + markedText_;
    if (!secure_) {
        return combined;
    }
    size_t count = codePointCount(text_, text_.size());
    if (!markedText_.empty()) {
        count += codePointCount(markedText_, markedText_.size());
    }
    return maskedString(count);
}

void TextInputView::notifyTextChanged() {
    markedText_.clear();
    cursorIndex_ = normalizeIndex(text_, cursorIndex_);
    selectionAnchor_ = cursorIndex_;
    textLabel_->setText(displayText());
    placeholderLabel_->setHidden(!text_.empty());
    if (onTextChanged_) {
        onTextChanged_(text_);
    }
    if (!platformSyncSuppressed_) {
        notifyPlatformTextDidChange();
    }
    setNeedsLayout();
}

void TextInputView::notifyPlatformTextDidChange() {
    if (auto delegate = platformDelegate_.lock()) {
        delegate->textInputDidChangeText(*this);
    }
}

void TextInputView::updateCaret() {
    if (!editing_ || hasSelection()) {
        caret_->setHidden(true);
        return;
    }
    caret_->setHidden(false);
    const double width = bounds().size.width;
    const bool showClear = showsClearButton_ && !text_.empty();
    const double textWidth = std::max(0.0, width - 14.0 - 14.0 - (showClear ? 44.0 : 0.0));
    std::string prefix = text_.substr(0, normalizeIndex(text_, cursorIndex_));
    if (secure_) {
        prefix = maskedString(codePointCount(text_, normalizeIndex(text_, cursorIndex_)));
    }
    const double prefixWidth = measuredWidth(prefix, textLabel_->font());
    const double x = 14.0 + std::min(std::max(0.0, textWidth - 2.0), prefixWidth);
    caret_->setFrame({x, 11.0, 1.5, 22.0});
}

void TextInputView::applyShakeTransform() {
    const double offset = shakeOffset_.value();
    setTransform(ipr::Transform3D::affine(ipr::AffineTransform{1.0, 0.0, 0.0, 1.0, offset, 0.0}));
}

bool TextInputView::advanceAnimations(double timestamp) {
    if (!std::isfinite(timestamp)) {
        return focusProgress_.isRunning() || shakeOffset_.isRunning();
    }
    if (!focusProgress_.isRunning() && !shakeOffset_.isRunning()) {
        lastAnimationTimestamp_ = 0.0;
        return false;
    }
    const double dt = lastAnimationTimestamp_ > 0.0 ? std::max(0.0, timestamp - lastAnimationTimestamp_) : 0.0;
    lastAnimationTimestamp_ = timestamp;
    bool running = false;
    if (focusProgress_.isRunning()) {
        running = focusProgress_.advance(dt, SpringTolerance::precise()) || running;
    }
    if (shakeOffset_.isRunning()) {
        running = shakeOffset_.advance(dt, SpringTolerance::precise()) || running;
        applyShakeTransform();
    }
    background_->setAlpha(0.9 + 0.1 * std::clamp(focusProgress_.value(), 0.0, 1.0));
    if (!running) {
        lastAnimationTimestamp_ = 0.0;
        applyShakeTransform();
    }
    return running;
}

void TextInputView::sendActionsForEvents(ControlEvent events, const Event *event) {
    if (isEnabled() && hasEvent(events, ControlEvent::TouchUpInside) && !editing_) {
        beginEditing();
    }
    Control::sendActionsForEvents(events, event);
}

void TextInputView::didMoveFromWindow(
    const std::shared_ptr<View> &fromWindow, const std::shared_ptr<View> &toWindow
) {
    if (editing_ && !toWindow) {
        endEditing();
    }
    Control::didMoveFromWindow(fromWindow, toWindow);
}

void TextInputView::clearText() {
    if (text_.empty() && markedText_.empty()) {
        return;
    }
    text_.clear();
    markedText_.clear();
    cursorIndex_ = 0;
    selectionAnchor_ = 0;
    notifyTextChanged();
    if (!editing_) {
        beginEditing();
    }
    if (onClear_) {
        onClear_();
    }
}

} // namespace uiui
