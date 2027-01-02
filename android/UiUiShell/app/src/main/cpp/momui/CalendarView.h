#pragma once

#include "DateReelView.h"
#include "UiUi/Views/Button/Button.h"
#include "UiUi/Views/Label/Label.h"
#include "UiUi/Views/View/View.h"
#include <array>
#include <functional>
#include <memory>
#include <optional>

namespace momui {

// 第七十六轮：月历网格组件。周日起始 7 列 × 6 行，支持闰年/月天数、选中日期、
// 最小/最大日期钳制与月份翻页，所有日期格为独立可点击 Button。
class CalendarView : public uiui::View {
    public:
    CalendarView();

    void setDisplayedMonth(int year, int month);
    void setSelectedDate(const DateValue &date);
    DateValue selectedDate() const {
        return selected_;
    }
    void setMinDate(std::optional<DateValue> date);
    void setMaxDate(std::optional<DateValue> date);
    void goToMonth(int delta);
    int displayedYear() const {
        return year_;
    }
    int displayedMonth() const {
        return month_;
    }
    void setOnDateSelected(std::function<void(const DateValue &)> callback);

    ipr::Size sizeThatFits(ipr::Size availableSize) const override;

    protected:
    void layoutSubviews() override;

    private:
    void rebuildDayButtons();
    void refreshDayButtons();
    int firstWeekdayOffset(int year, int month) const;
    int daysInMonth(int year, int month) const;
    std::optional<DateValue> dateForIndex(int index) const;
    bool isSelectable(const DateValue &date) const;
    void selectDate(const DateValue &date, bool notify);

    std::shared_ptr<uiui::Button> previousButton_;
    std::shared_ptr<uiui::Button> nextButton_;
    std::shared_ptr<uiui::Label> titleLabel_;
    std::array<std::shared_ptr<uiui::Label>, 7> weekdayLabels_;
    std::array<std::shared_ptr<uiui::Button>, 42> dayButtons_;
    int year_ = 2027;
    int month_ = 1;
    DateValue selected_{2027, 1, 1, 0, 0};
    std::optional<DateValue> minDate_;
    std::optional<DateValue> maxDate_;
    std::function<void(const DateValue &)> onDateSelected_;
};

} // namespace momui
