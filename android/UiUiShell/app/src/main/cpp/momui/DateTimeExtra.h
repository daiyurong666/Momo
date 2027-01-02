#pragma once

#include "UiUi/Views/PickerView/PickerView.h"
#include "UiUi/Views/View/View.h"
#include <functional>
#include <memory>
#include <optional>
#include <string>

namespace momui {

// 年份 + 月份双列滚轮。独立于 DateReelView 的三列日期滚轮，适合“按月选择”的场景。
class MonthYearPickerView : public uiui::View,
                            public uiui::PickerViewDataSource,
                            public uiui::PickerViewDelegate {
    public:
    MonthYearPickerView();

    void setYearRange(int minYear, int maxYear);
    void setValue(int year, int month, bool animated = false);
    int year() const {
        return year_;
    }
    int month() const {
        return month_;
    }
    int minYear() const {
        return minYear_;
    }
    int maxYear() const {
        return maxYear_;
    }
    void setOnValueChanged(std::function<void(int, int)> callback);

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

    std::shared_ptr<uiui::PickerView> picker_;
    int minYear_ = 1970;
    int maxYear_ = 2100;
    int year_ = 2027;
    int month_ = 1;
    bool bound_ = false;
    bool updating_ = false;
    std::function<void(int, int)> onValueChanged_;
};

// 倒计时（时/分）与计时器（时/分/秒）共用的时长滚轮。Countdown 模式为 2 列，
// Timer 模式为 3 列；对外统一换算为总秒数。
class DurationPickerView : public uiui::View,
                          public uiui::PickerViewDataSource,
                          public uiui::PickerViewDelegate {
    public:
    enum class Mode { Countdown, Timer };

    explicit DurationPickerView(Mode mode = Mode::Timer);

    void setMode(Mode mode);
    Mode mode() const {
        return mode_;
    }
    void setMaxHours(int maxHours);
    int maxHours() const {
        return maxHours_;
    }
    void setDurationSeconds(int seconds, bool animated = false);
    int durationSeconds() const {
        return seconds_;
    }
    int hour() const;
    int minute() const;
    int second() const;
    void setOnDurationChanged(std::function<void(int)> callback);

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

    std::shared_ptr<uiui::PickerView> picker_;
    Mode mode_;
    int maxHours_ = 24;
    int seconds_ = 0;
    bool bound_ = false;
    bool updating_ = false;
    std::function<void(int)> onDurationChanged_;
};

} // namespace momui
