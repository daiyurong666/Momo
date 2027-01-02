#include "DateReelView.h"
#include <algorithm>
#include <iomanip>
#include <sstream>

namespace momui {

bool DateValue::operator<(const DateValue &other) const {
    if (year != other.year) return year < other.year;
    if (month != other.month) return month < other.month;
    if (day != other.day) return day < other.day;
    if (hour != other.hour) return hour < other.hour;
    return minute < other.minute;
}

bool DateValue::operator>(const DateValue &other) const {
    return other < *this;
}

bool DateValue::operator==(const DateValue &other) const {
    return year == other.year && month == other.month && day == other.day &&
           hour == other.hour && minute == other.minute;
}

DateReelView::DateReelView(Mode mode) : mode_(mode) {
    picker_ = std::make_shared<uiui::PickerView>();
    picker_->setShowsSelectionIndicator(true);
    addSubview(picker_);
}

void DateReelView::setMode(Mode mode) {
    if (mode_ == mode) {
        return;
    }
    mode_ = mode;
    reloadAll();
    setNeedsLayout();
}

void DateReelView::setDate(int year, int month, int day, bool animated) {
    value_.year = year;
    value_.month = month;
    value_.day = day;
    clampToRange();
    syncPickerSelection(animated);
    notifyValueChanged();
}

void DateReelView::setTime(int hour, int minute, bool animated) {
    value_.hour = hour;
    value_.minute = minute;
    clampToRange();
    syncPickerSelection(animated);
    notifyValueChanged();
}

void DateReelView::setValue(const DateValue &value, bool animated) {
    value_ = value;
    clampToRange();
    syncPickerSelection(animated);
    notifyValueChanged();
}

DateValue DateReelView::value() const {
    return value_;
}

std::string DateReelView::isoValue() const {
    std::ostringstream stream;
    stream << std::setw(4) << std::setfill('0') << value_.year << "-"
           << std::setw(2) << std::setfill('0') << value_.month << "-"
           << std::setw(2) << std::setfill('0') << value_.day << "T"
           << std::setw(2) << std::setfill('0') << value_.hour << ":"
           << std::setw(2) << std::setfill('0') << value_.minute;
    return stream.str();
}

void DateReelView::setMinValue(const DateValue &value) {
    minValue_ = value;
    minYear_ = std::max(minYear_, value.year);
    clampToRange();
    reloadAll();
}

void DateReelView::setMaxValue(const DateValue &value) {
    maxValue_ = value;
    maxYear_ = std::min(maxYear_, value.year);
    clampToRange();
    reloadAll();
}

void DateReelView::setMinuteStep(int step) {
    minuteStep_ = std::clamp(step, 1, 30);
    clampToRange();
    reloadAll();
}

void DateReelView::setHourCycle(HourCycle cycle) {
    hourCycle_ = cycle;
    reloadAll();
}

void DateReelView::setYearRange(int minYear, int maxYear) {
    minYear_ = std::max(1, std::min(minYear, maxYear));
    maxYear_ = std::max(minYear_, maxYear);
    minValue_.year = std::max(minValue_.year, minYear_);
    maxValue_.year = std::min(maxValue_.year, maxYear_);
    clampToRange();
    reloadAll();
}

void DateReelView::setLocale(std::string locale) {
    locale_ = std::move(locale);
}

void DateReelView::setOnValueChanged(std::function<void(const DateValue &)> callback) {
    onValueChanged_ = std::move(callback);
}

int DateReelView::componentCount() const {
    switch (mode_) {
        case Mode::Date:
            return 3;
        case Mode::Time:
            return 2;
        case Mode::DateTime:
            return 5;
    }
    return 3;
}

int DateReelView::numberOfComponents(uiui::PickerView &) {
    return componentCount();
}

int DateReelView::daysInMonth(int year, int month) const {
    static const int days[] = {31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31};
    if (month < 1 || month > 12) {
        return 31;
    }
    if (month == 2) {
        const bool leap = (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0);
        return leap ? 29 : 28;
    }
    return days[month - 1];
}

int DateReelView::hourRowCount() const {
    return hourCycle_ == HourCycle::Twelve ? 12 : 24;
}

int DateReelView::minuteRowCount() const {
    return static_cast<int>(60 / std::max(1, minuteStep_));
}

int DateReelView::numberOfRowsInComponent(uiui::PickerView &, int component) {
    const bool hasDate = mode_ == Mode::Date || mode_ == Mode::DateTime;
    const bool hasTime = mode_ == Mode::Time || mode_ == Mode::DateTime;
    int index = component;
    if (hasDate) {
        if (index == 0) return std::max(1, maxYear_ - minYear_ + 1);
        if (index == 1) return 12;
        if (index == 2) return daysInMonth(value_.year, value_.month);
        index -= 3;
    }
    if (hasTime) {
        if (index == 0) return hourRowCount();
        if (index == 1) return minuteRowCount();
    }
    return 0;
}

std::optional<double> DateReelView::widthForComponent(uiui::PickerView &, int component) {
    const bool hasDate = mode_ == Mode::Date || mode_ == Mode::DateTime;
    if (hasDate && component == 0) return 92.0;
    if (hasDate && component == 1) return 56.0;
    if (hasDate && component == 2) return 56.0;
    return 64.0;
}

std::optional<double> DateReelView::rowHeightForComponent(uiui::PickerView &, int) {
    return 44.0;
}

std::string DateReelView::titleForRow(uiui::PickerView &, int row, int component) {
    const bool hasDate = mode_ == Mode::Date || mode_ == Mode::DateTime;
    const bool hasTime = mode_ == Mode::Time || mode_ == Mode::DateTime;
    int index = component;
    if (hasDate) {
        if (index == 0) return std::to_string(minYear_ + row);
        if (index == 1) return std::to_string(row + 1);
        if (index == 2) return std::to_string(row + 1);
        index -= 3;
    }
    if (hasTime && index == 0) {
        if (hourCycle_ == HourCycle::Twelve) {
            return std::to_string(row + 1);
        }
        return row < 10 ? "0" + std::to_string(row) : std::to_string(row);
    }
    if (hasTime && index == 1) {
        const int minute = row * std::max(1, minuteStep_);
        return minute < 10 ? "0" + std::to_string(minute) : std::to_string(minute);
    }
    return {};
}

void DateReelView::didSelectRow(uiui::PickerView &, int row, int component) {
    if (updating_) {
        return;
    }
    const bool hasDate = mode_ == Mode::Date || mode_ == Mode::DateTime;
    const bool hasTime = mode_ == Mode::Time || mode_ == Mode::DateTime;
    int index = component;
    if (hasDate) {
        if (index == 0) {
            value_.year = std::clamp(minYear_ + row, minYear_, maxYear_);
            const int maxDay = daysInMonth(value_.year, value_.month);
            if (value_.day > maxDay) {
                value_.day = maxDay;
                reloadAll();
            }
            clampToRange();
            notifyValueChanged();
            return;
        }
        if (index == 1) {
            value_.month = std::clamp(row + 1, 1, 12);
            const int maxDay = daysInMonth(value_.year, value_.month);
            if (value_.day > maxDay) {
                value_.day = maxDay;
                reloadAll();
            }
            clampToRange();
            notifyValueChanged();
            return;
        }
        if (index == 2) {
            value_.day = std::clamp(row + 1, 1, daysInMonth(value_.year, value_.month));
            clampToRange();
            notifyValueChanged();
            return;
        }
        index -= 3;
    }
    if (hasTime && index == 0) {
        if (hourCycle_ == HourCycle::Twelve) {
            const int hour24 = value_.hour;
            const bool pm = hour24 >= 12;
            value_.hour = (row + 1) % 12 + (pm ? 12 : 0);
        } else {
            value_.hour = row;
        }
        clampToRange();
        notifyValueChanged();
        return;
    }
    if (hasTime && index == 1) {
        value_.minute = std::clamp(row * std::max(1, minuteStep_), 0, 59);
        clampToRange();
        notifyValueChanged();
    }
}

ipr::Size DateReelView::sizeThatFits(ipr::Size availableSize) const {
    return {availableSize.width, 216.0};
}

void DateReelView::layoutSubviews() {
    picker_->setFrame(bounds());
}

void DateReelView::didMoveToWindow() {
    uiui::View::didMoveToWindow();
    bindPickerIfNeeded();
}

void DateReelView::bindPickerIfNeeded() {
    if (bound_) {
        return;
    }
    auto self = std::static_pointer_cast<DateReelView>(shared_from_this());
    picker_->setDataSource(self);
    picker_->setDelegate(self);
    bound_ = true;
    reloadAll();
    syncPickerSelection(false);
}

void DateReelView::reloadAll() {
    if (!bound_) {
        return;
    }
    updating_ = true;
    picker_->reloadAllComponents();
    syncPickerSelection(false);
    updating_ = false;
}

void DateReelView::syncPickerSelection(bool animated) {
    if (!bound_) {
        return;
    }
    updating_ = true;
    const bool hasDate = mode_ == Mode::Date || mode_ == Mode::DateTime;
    const bool hasTime = mode_ == Mode::Time || mode_ == Mode::DateTime;
    int component = 0;
    if (hasDate) {
        picker_->selectRow(std::clamp(value_.year - minYear_, 0, std::max(0, maxYear_ - minYear_)), component++, animated);
        picker_->selectRow(std::clamp(value_.month - 1, 0, 11), component++, animated);
        picker_->selectRow(std::clamp(value_.day - 1, 0, daysInMonth(value_.year, value_.month) - 1), component++, animated);
    }
    if (hasTime) {
        if (hourCycle_ == HourCycle::Twelve) {
            picker_->selectRow(std::clamp(((value_.hour + 11) % 12), 0, 11), component++, animated);
        } else {
            picker_->selectRow(std::clamp(value_.hour, 0, 23), component++, animated);
        }
        picker_->selectRow(std::clamp(value_.minute / std::max(1, minuteStep_), 0, minuteRowCount() - 1), component++, animated);
    }
    updating_ = false;
}

void DateReelView::clampToRange() {
    value_.year = std::clamp(value_.year, minYear_, maxYear_);
    value_.month = std::clamp(value_.month, 1, 12);
    value_.day = std::clamp(value_.day, 1, daysInMonth(value_.year, value_.month));
    value_.hour = std::clamp(value_.hour, 0, 23);
    value_.minute = std::clamp(value_.minute, 0, 59);
    if (minuteStep_ > 1) {
        value_.minute = (value_.minute / minuteStep_) * minuteStep_;
    }
    if (value_ < minValue_) {
        value_ = minValue_;
    } else if (value_ > maxValue_) {
        value_ = maxValue_;
    }
    if (minuteStep_ > 1) {
        value_.minute = (value_.minute / minuteStep_) * minuteStep_;
    }
}

void DateReelView::notifyValueChanged() {
    if (onValueChanged_) {
        onValueChanged_(value_);
    }
}

} // namespace momui
