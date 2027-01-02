#include "DateTimeExtra.h"

#include <algorithm>

namespace momui {

MonthYearPickerView::MonthYearPickerView() {
    picker_ = std::make_shared<uiui::PickerView>();
    picker_->setShowsSelectionIndicator(true);
    addSubview(picker_);
}

void MonthYearPickerView::setYearRange(int minYear, int maxYear) {
    minYear_ = std::clamp(minYear, 1900, 2200);
    maxYear_ = std::clamp(std::max(maxYear, minYear_), minYear_, 2200);
    year_ = std::clamp(year_, minYear_, maxYear_);
    reloadAll();
}

void MonthYearPickerView::setValue(int year, int month, bool animated) {
    year_ = std::clamp(year, minYear_, maxYear_);
    month_ = std::clamp(month, 1, 12);
    syncPickerSelection(animated);
}

void MonthYearPickerView::setOnValueChanged(std::function<void(int, int)> callback) {
    onValueChanged_ = std::move(callback);
}

int MonthYearPickerView::numberOfComponents(uiui::PickerView &) {
    return 2;
}

int MonthYearPickerView::numberOfRowsInComponent(uiui::PickerView &, int component) {
    if (component == 0) {
        return std::max(1, maxYear_ - minYear_ + 1);
    }
    return 12;
}

std::optional<double> MonthYearPickerView::widthForComponent(uiui::PickerView &, int) {
    return std::nullopt;
}

std::optional<double> MonthYearPickerView::rowHeightForComponent(uiui::PickerView &, int) {
    return std::nullopt;
}

std::string MonthYearPickerView::titleForRow(uiui::PickerView &, int row, int component) {
    if (component == 0) {
        return std::to_string(minYear_ + row) + "年";
    }
    return std::to_string(row + 1) + "月";
}

void MonthYearPickerView::didSelectRow(uiui::PickerView &, int row, int component) {
    if (updating_) {
        return;
    }
    if (component == 0) {
        year_ = std::clamp(minYear_ + row, minYear_, maxYear_);
    } else if (component == 1) {
        month_ = std::clamp(row + 1, 1, 12);
    }
    if (onValueChanged_) {
        onValueChanged_(year_, month_);
    }
}

ipr::Size MonthYearPickerView::sizeThatFits(ipr::Size availableSize) const {
    return {availableSize.width, 216.0};
}

void MonthYearPickerView::layoutSubviews() {
    picker_->setFrame(bounds());
}

void MonthYearPickerView::didMoveToWindow() {
    uiui::View::didMoveToWindow();
    bindPickerIfNeeded();
}

void MonthYearPickerView::bindPickerIfNeeded() {
    if (bound_) {
        return;
    }
    auto self = std::static_pointer_cast<MonthYearPickerView>(shared_from_this());
    picker_->setDataSource(self);
    picker_->setDelegate(self);
    bound_ = true;
    reloadAll();
    syncPickerSelection(false);
}

void MonthYearPickerView::reloadAll() {
    if (!bound_) {
        return;
    }
    updating_ = true;
    picker_->reloadAllComponents();
    syncPickerSelection(false);
    updating_ = false;
}

void MonthYearPickerView::syncPickerSelection(bool animated) {
    if (!bound_) {
        return;
    }
    updating_ = true;
    picker_->selectRow(std::clamp(year_ - minYear_, 0, std::max(0, maxYear_ - minYear_)), 0, animated);
    picker_->selectRow(std::clamp(month_ - 1, 0, 11), 1, animated);
    updating_ = false;
}

DurationPickerView::DurationPickerView(Mode mode) : mode_(mode) {
    picker_ = std::make_shared<uiui::PickerView>();
    picker_->setShowsSelectionIndicator(true);
    addSubview(picker_);
}

void DurationPickerView::setMode(Mode mode) {
    if (mode_ == mode) {
        return;
    }
    mode_ = mode;
    reloadAll();
    setNeedsLayout();
}

void DurationPickerView::setMaxHours(int maxHours) {
    maxHours_ = std::clamp(maxHours, 1, 99);
    seconds_ = std::clamp(seconds_, 0, maxHours_ * 3600 + 3599);
    reloadAll();
    syncPickerSelection(false);
}

int DurationPickerView::hour() const {
    return seconds_ / 3600;
}

int DurationPickerView::minute() const {
    return (seconds_ % 3600) / 60;
}

int DurationPickerView::second() const {
    return seconds_ % 60;
}

void DurationPickerView::setDurationSeconds(int seconds, bool animated) {
    seconds_ = std::clamp(seconds, 0, maxHours_ * 3600 + 3599);
    syncPickerSelection(animated);
}

void DurationPickerView::setOnDurationChanged(std::function<void(int)> callback) {
    onDurationChanged_ = std::move(callback);
}

int DurationPickerView::componentCount() const {
    return mode_ == Mode::Timer ? 3 : 2;
}

int DurationPickerView::numberOfComponents(uiui::PickerView &) {
    return componentCount();
}

int DurationPickerView::numberOfRowsInComponent(uiui::PickerView &, int component) {
    if (component == 0) {
        return maxHours_;
    }
    return 60;
}

std::optional<double> DurationPickerView::widthForComponent(uiui::PickerView &, int) {
    return std::nullopt;
}

std::optional<double> DurationPickerView::rowHeightForComponent(uiui::PickerView &, int) {
    return std::nullopt;
}

std::string DurationPickerView::titleForRow(uiui::PickerView &, int row, int component) {
    const int value = component == 0 ? row : row;
    std::string suffix = component == 0 ? "时" : (component == 1 ? "分" : "秒");
    return std::to_string(value) + suffix;
}

void DurationPickerView::didSelectRow(uiui::PickerView &, int row, int component) {
    if (updating_) {
        return;
    }
    int h = hour();
    int m = minute();
    int s = second();
    if (component == 0) {
        h = std::clamp(row, 0, maxHours_ - 1);
    } else if (component == 1) {
        m = std::clamp(row, 0, 59);
    } else if (component == 2) {
        s = std::clamp(row, 0, 59);
    }
    seconds_ = h * 3600 + m * 60 + s;
    if (onDurationChanged_) {
        onDurationChanged_(seconds_);
    }
}

ipr::Size DurationPickerView::sizeThatFits(ipr::Size availableSize) const {
    return {availableSize.width, 216.0};
}

void DurationPickerView::layoutSubviews() {
    picker_->setFrame(bounds());
}

void DurationPickerView::didMoveToWindow() {
    uiui::View::didMoveToWindow();
    bindPickerIfNeeded();
}

void DurationPickerView::bindPickerIfNeeded() {
    if (bound_) {
        return;
    }
    auto self = std::static_pointer_cast<DurationPickerView>(shared_from_this());
    picker_->setDataSource(self);
    picker_->setDelegate(self);
    bound_ = true;
    reloadAll();
    syncPickerSelection(false);
}

void DurationPickerView::reloadAll() {
    if (!bound_) {
        return;
    }
    updating_ = true;
    picker_->reloadAllComponents();
    syncPickerSelection(false);
    updating_ = false;
}

void DurationPickerView::syncPickerSelection(bool animated) {
    if (!bound_) {
        return;
    }
    updating_ = true;
    const int hours = std::clamp(seconds_ / 3600, 0, std::max(0, maxHours_ - 1));
    const int minutes = std::clamp((seconds_ % 3600) / 60, 0, 59);
    const int secs = std::clamp(seconds_ % 60, 0, 59);
    picker_->selectRow(hours, 0, animated);
    picker_->selectRow(minutes, 1, animated);
    if (componentCount() == 3) {
        picker_->selectRow(secs, 2, animated);
    }
    updating_ = false;
}

} // namespace momui
