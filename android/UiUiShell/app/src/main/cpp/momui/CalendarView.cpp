#include "CalendarView.h"

#include "GlassStyleKit.h"

#include "UiUi/Colors/Color.h"
#include <algorithm>

namespace momui {

namespace {

const char *const kWeekdayTitles[7] = {"日", "一", "二", "三", "四", "五", "六"};

bool sameDay(const DateValue &a, const DateValue &b) {
    return a.year == b.year && a.month == b.month && a.day == b.day;
}

} // namespace

CalendarView::CalendarView() {
    previousButton_ = std::make_shared<uiui::Button>(uiui::ButtonType::Custom);
    nextButton_ = std::make_shared<uiui::Button>(uiui::ButtonType::Custom);
    auto configureArrow = [](std::shared_ptr<uiui::Button> button, const char *title) {
        uiui::ButtonConfiguration config;
        config.style = uiui::ButtonConfiguration::Style::Plain;
        config.title = title;
        config.fontSize = 20.0;
        config.cornerRadius = 14.0;
        config.foregroundColor = uiui::Color::label();
        button->setConfiguration(config);
    };
    configureArrow(previousButton_, "‹");
    configureArrow(nextButton_, "›");
    previousButton_->addAction([this](std::shared_ptr<uiui::Control>) { goToMonth(-1); },
                               uiui::ControlEvent::TouchUpInside);
    nextButton_->addAction([this](std::shared_ptr<uiui::Control>) { goToMonth(1); },
                           uiui::ControlEvent::TouchUpInside);
    addSubview(previousButton_);
    addSubview(nextButton_);

    titleLabel_ = makeLabel("", 17.0, uiui::FontWeight::Semibold, uiui::Color::label());
    titleLabel_->setTextAlignment(uiui::TextAlignment::Center);
    addSubview(titleLabel_);

    for (size_t index = 0; index < weekdayLabels_.size(); ++index) {
        auto label = makeLabel(kWeekdayTitles[index], 12.0, uiui::FontWeight::Medium,
                               uiui::Color::secondaryLabel());
        label->setTextAlignment(uiui::TextAlignment::Center);
        weekdayLabels_[index] = label;
        addSubview(label);
    }
    rebuildDayButtons();
    refreshDayButtons();
}

void CalendarView::setDisplayedMonth(int year, int month) {
    const int clampedMonth = std::clamp(month, 1, 12);
    year_ = std::clamp(year, 1900, 2200);
    month_ = clampedMonth;
    refreshDayButtons();
}

void CalendarView::setSelectedDate(const DateValue &date) {
    selected_ = date;
    setDisplayedMonth(date.year, date.month);
}

void CalendarView::setMinDate(std::optional<DateValue> date) {
    minDate_ = date;
    refreshDayButtons();
}

void CalendarView::setMaxDate(std::optional<DateValue> date) {
    maxDate_ = date;
    refreshDayButtons();
}

void CalendarView::goToMonth(int delta) {
    int month = month_ + delta;
    int year = year_;
    while (month < 1) {
        month += 12;
        --year;
    }
    while (month > 12) {
        month -= 12;
        ++year;
    }
    setDisplayedMonth(year, month);
}

void CalendarView::setOnDateSelected(std::function<void(const DateValue &)> callback) {
    onDateSelected_ = std::move(callback);
}

int CalendarView::firstWeekdayOffset(int year, int month) const {
    int y = year;
    int m = month;
    if (m < 3) {
        m += 12;
        --y;
    }
    const int k = y % 100;
    const int j = y / 100;
    const int h = (1 + (13 * (m + 1)) / 5 + k + k / 4 + j / 4 + 5 * j) % 7;
    return (h + 6) % 7;
}

int CalendarView::daysInMonth(int year, int month) const {
    static constexpr int kDays[12] = {31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31};
    if (month < 1 || month > 12) {
        return 30;
    }
    if (month == 2) {
        const bool leap = (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0);
        return leap ? 29 : 28;
    }
    return kDays[month - 1];
}

std::optional<DateValue> CalendarView::dateForIndex(int index) const {
    if (index < 0 || index >= 42) {
        return std::nullopt;
    }
    const int offset = firstWeekdayOffset(year_, month_);
    const int day = index - offset + 1;
    if (day < 1 || day > daysInMonth(year_, month_)) {
        return std::nullopt;
    }
    DateValue date;
    date.year = year_;
    date.month = month_;
    date.day = day;
    return date;
}

bool CalendarView::isSelectable(const DateValue &date) const {
    DateValue normalized = date;
    normalized.hour = 0;
    normalized.minute = 0;
    if (minDate_) {
        DateValue min = *minDate_;
        min.hour = 0;
        min.minute = 0;
        if (normalized < min) {
            return false;
        }
    }
    if (maxDate_) {
        DateValue max = *maxDate_;
        max.hour = 23;
        max.minute = 59;
        if (normalized > max) {
            return false;
        }
    }
    return true;
}

void CalendarView::rebuildDayButtons() {
    for (size_t index = 0; index < dayButtons_.size(); ++index) {
        auto button = std::make_shared<uiui::Button>(uiui::ButtonType::Custom);
        button->addAction([this, index](std::shared_ptr<uiui::Control>) {
            const int cell = static_cast<int>(index);
            auto date = dateForIndex(cell);
            if (!date || !isSelectable(*date)) {
                return;
            }
            selectDate(*date, true);
        }, uiui::ControlEvent::TouchUpInside);
        dayButtons_[index] = button;
        addSubview(button);
    }
}

void CalendarView::refreshDayButtons() {
    titleLabel_->setText(std::to_string(year_) + "年" + std::to_string(month_) + "月");
    for (size_t index = 0; index < dayButtons_.size(); ++index) {
        auto &button = dayButtons_[index];
        const auto date = dateForIndex(static_cast<int>(index));
        uiui::ButtonConfiguration config;
        config.style = uiui::ButtonConfiguration::Style::Plain;
        config.fontSize = 14.0;
        config.cornerRadius = 10.0;
        config.contentInsets = {4.0, 2.0, 4.0, 2.0};
        if (!date) {
            config.title = "";
            config.foregroundColor = uiui::Color::clear();
            config.backgroundColor = uiui::Color::clear();
            button->setEnabled(false);
        } else {
            config.title = std::to_string(date->day);
            const bool enabled = isSelectable(*date);
            const bool isSelected = sameDay(*date, selected_);
            if (isSelected) {
                config.foregroundColor = uiui::Color::white();
                config.backgroundColor = uiui::Color::systemBlue();
            } else if (!enabled) {
                config.foregroundColor = uiui::Color::tertiaryLabel();
                config.backgroundColor = uiui::Color::clear();
            } else {
                config.foregroundColor = uiui::Color::label();
                config.backgroundColor = uiui::Color::clear();
            }
            button->setEnabled(enabled);
        }
        button->setConfiguration(config);
    }
    setNeedsLayout();
}

void CalendarView::selectDate(const DateValue &date, bool notify) {
    selected_ = date;
    if (date.year != year_ || date.month != month_) {
        setDisplayedMonth(date.year, date.month);
    } else {
        refreshDayButtons();
    }
    if (notify && onDateSelected_) {
        onDateSelected_(selected_);
    }
}

ipr::Size CalendarView::sizeThatFits(ipr::Size availableSize) const {
    return {availableSize.width, 326.0};
}

void CalendarView::layoutSubviews() {
    const auto bounds = this->bounds();
    const double width = std::max(0.0, bounds.size.width);
    const double padding = 6.0;
    const double innerWidth = std::max(0.0, width - padding * 2.0);
    const double cellWidth = innerWidth / 7.0;

    previousButton_->setFrame({padding, 0.0, 36.0, 36.0});
    nextButton_->setFrame({width - padding - 36.0, 0.0, 36.0, 36.0});
    titleLabel_->setFrame({padding + 40.0, 6.0, std::max(0.0, innerWidth - 80.0), 24.0});

    const double weekdayTop = 40.0;
    for (size_t index = 0; index < weekdayLabels_.size(); ++index) {
        weekdayLabels_[index]->setFrame({padding + cellWidth * static_cast<double>(index),
                                         weekdayTop, cellWidth, 18.0});
    }
    const double gridTop = weekdayTop + 24.0;
    const double rowHeight = 38.0;
    for (size_t index = 0; index < dayButtons_.size(); ++index) {
        const int row = static_cast<int>(index) / 7;
        const int column = static_cast<int>(index) % 7;
        dayButtons_[index]->setFrame({padding + cellWidth * column + 2.0,
                                      gridTop + rowHeight * row + 2.0,
                                      std::max(0.0, cellWidth - 4.0), rowHeight - 4.0});
    }
}

} // namespace momui
