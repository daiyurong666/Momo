#pragma once

#include "UiUi/Views/PickerView/PickerView.h"
#include "UiUi/Views/View/View.h"
#include <functional>
#include <memory>
#include <string>

namespace momui {

struct DateValue {
    int year = 2027;
    int month = 1;
    int day = 1;
    int hour = 0;
    int minute = 0;

    bool operator<(const DateValue &other) const;
    bool operator>(const DateValue &other) const;
    bool operator==(const DateValue &other) const;
};

// Semantic date/time wheel built on PickerView. Month lengths, leap years, min/max clamping,
// minute step and 12/24-hour display all resolve to one ISO-like value.
class DateReelView : public uiui::View,
                     public uiui::PickerViewDataSource,
                     public uiui::PickerViewDelegate {
    public:
    enum class Mode { Date, Time, DateTime };
    enum class HourCycle { TwentyFour, Twelve };

    explicit DateReelView(Mode mode = Mode::Date);

    void setMode(Mode mode);
    Mode mode() const {
        return mode_;
    }
    void setDate(int year, int month, int day, bool animated = false);
    void setTime(int hour, int minute, bool animated = false);
    void setValue(const DateValue &value, bool animated = false);
    DateValue value() const;
    std::string isoValue() const;

    void setMinValue(const DateValue &value);
    void setMaxValue(const DateValue &value);
    void setMinuteStep(int step);
    int minuteStep() const {
        return minuteStep_;
    }
    void setHourCycle(HourCycle cycle);
    HourCycle hourCycle() const {
        return hourCycle_;
    }
    void setYearRange(int minYear, int maxYear);
    void setLocale(std::string locale);
    void setOnValueChanged(std::function<void(const DateValue &)> callback);

    int numberOfComponents(uiui::PickerView &picker) override;
    int numberOfRowsInComponent(uiui::PickerView &picker, int component) override;
    std::optional<double> widthForComponent(uiui::PickerView &picker, int component) override;
    std::optional<double> rowHeightForComponent(uiui::PickerView &picker, int component) override;
    std::string titleForRow(uiui::PickerView &picker, int row, int component) override;
    void didSelectRow(uiui::PickerView &picker, int row, int component) override;

    ipr::Size sizeThatFits(ipr::Size availableSize) const override;

    protected:
    void layoutSubviews() override;
    void didMoveToWindow() override;

    private:
    void bindPickerIfNeeded();
    void reloadAll();
    void syncPickerSelection(bool animated);
    int componentCount() const;
    int daysInMonth(int year, int month) const;
    int hourRowCount() const;
    int minuteRowCount() const;
    void clampToRange();
    void notifyValueChanged();

    std::shared_ptr<uiui::PickerView> picker_;
    Mode mode_;
    HourCycle hourCycle_ = HourCycle::TwentyFour;
    DateValue value_;
    DateValue minValue_{1970, 1, 1, 0, 0};
    DateValue maxValue_{2100, 12, 31, 23, 59};
    int minuteStep_ = 1;
    int minYear_ = 1970;
    int maxYear_ = 2100;
    std::string locale_ = "zh-CN";
    bool bound_ = false;
    bool updating_ = false;
    std::function<void(const DateValue &)> onValueChanged_;
};

} // namespace momui
