// SettingsPageView.cpp — UiUi 设置页实现（MOM 0.12.0 SettingsSection 等价移植）。
//
// 状态协议：key=value 行（见 SettingsUiState.toNativePayload）；所有交互经 emit("set|key|value" /
// "taskScan" / "backupExport" / ...) 上报 SettingsViewModel，持久化后整包状态回流重绘。

#include "SettingsPageView.h"

#include "SettingsIcons.h"
#include "MOMDesignTokens.h"
#include "MOMLayoutMetrics.h"
#include "SpringSheetDrag.h"
#include "momui/GlassStyleKit.h"
#include "momui/PageTransition.h"
#include "momui/PressFeedbackTapGestureRecognizer.h"
#include "momui/SheetPresentationKit.h"

#include "UiUi/Animation/ViewAnimation/ViewAnimation.h"
#include "UiUi/Colors/Color.h"
#include "UiUi/Controllers/Presentation/PopoverPresentationController.h"
#include "UiUi/Controllers/Transition/TransitionTypes.h"
#include "UiUi/Controllers/ViewController.h"
#include "UiUi/Events/EventDispatcher.h"
#include "UiUi/Events/Timer/Timer.h"
#include "UiUi/Gestures/TapGestureRecognizer/TapGestureRecognizer.h"
#include "UiUi/Gestures/PanGestureRecognizer/PanGestureRecognizer.h"
#include "UiUi/Text/Font/Font.h"
#include "UiUi/Traits/TraitCollection.h"
#include "UiUi/Views/ImageView/ImageView.h"
#include "UiUi/Views/Label/Label.h"
#include "UiUi/Views/ScrollView/ScrollView.h"
#include "UiUi/Views/SegmentedControl/SegmentedControl.h"
#include "UiUi/Views/Toast/ToastCenter.h"
#include "UiUi/Views/Switch/Switch.h"
#include "UiUi/Views/View/View.h"
#include "UiUi/Views/VisualEffectView/VisualEffectView.h"
#include "UiUi/VisualEffects/GlassEffect.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <functional>
#include <limits>
#include <map>
#include <memory>
#include <optional>
#include <set>
#include <string>
#include <tuple>
#include <utility>
#include <vector>

namespace {

using settingsui::IconName;
using uiui::Color;
using uiui::Font;
using uiui::FontWeight;
using uiui::ImageView;
using uiui::Label;
using uiui::Switch;
using uiui::View;
using uiui::VisualEffectView;

constexpr double kSheetMargin = 16.0;
constexpr double kCardRadius = 22.0;
constexpr double kRowPad = 14.0;
constexpr double kIconTile = 30.0;
constexpr double kIconGlyph = 18.0;

Color hexColor(uint32_t rgb, float alpha = 1.0f) {
    return Color(
        static_cast<float>((rgb >> 16) & 0xFF) / 255.0f,
        static_cast<float>((rgb >> 8) & 0xFF) / 255.0f,
        static_cast<float>(rgb & 0xFF) / 255.0f,
        alpha
    );
}

std::shared_ptr<Label> makeLabel(
    const std::string &text, double size, FontWeight weight, Color color, size_t lines = 1
) {
    auto label = std::make_shared<Label>();
    label->setText(text);
    label->setFont(mom::design::iosSystemFont(size, weight));
    label->setTextColor(color);
    label->setNumberOfLines(lines);
    label->setAdjustsFontForContentSizeCategory(true);
    if (lines == 1) {
        label->setAdjustsFontSizeToFitWidth(true);
        label->setMinimumScaleFactor(0.80);
    }
    if (lines != 1) {
        label->setLineBreakMode(uiui::LineBreakMode::WordWrapping);
    }
    label->setUserInteractionEnabled(false);
    return label;
}

std::shared_ptr<ImageView> makeIconView(IconName name, double side, Color tint) {
    auto icon = std::make_shared<ImageView>(settingsui::iconImage(name));
    icon->setContentGravity(ipr::ContentGravity::ResizeAspect);
    icon->setTintColor(tint);
    icon->setFrame({0.0, 0.0, side, side});
    icon->setUserInteractionEnabled(false);
    return icon;
}

std::shared_ptr<VisualEffectView> makeGlassSurface(double radius, bool interactive) {
    auto effect = uiui::GlassEffect::effectWithStyle(uiui::GlassEffectStyle::Regular);
    effect->setInteractive(interactive);
    auto view = std::make_shared<VisualEffectView>(effect);
    view->setContinuousCornerRadius(radius);
    return view;
}

class TapTarget {
    public:
    std::function<void()> onTap;
    void fire() {
        if (onTap) onTap();
    }
};

// UiUi 手势 target 为 weak_ptr；由手势自身强持有回调 target，避免局部 shared_ptr 析构后点击全部失效。
class RetainingTapGestureRecognizer final : public momui::PressFeedbackTapGestureRecognizer {
    public:
    RetainingTapGestureRecognizer() : momui::PressFeedbackTapGestureRecognizer() {}
    void holdTarget(const std::shared_ptr<TapTarget> &target) { target_ = target; }

    private:
    std::shared_ptr<TapTarget> target_;
};

void addTap(const std::shared_ptr<View> &view, std::function<void()> onTap) {
    auto target = std::make_shared<TapTarget>();
    target->onTap = std::move(onTap);
    auto tap = std::make_shared<RetainingTapGestureRecognizer>();
    tap->holdTarget(target);
    tap->addTarget(target, &TapTarget::fire);
    view->addGestureRecognizer(tap);
}


// 第七十七轮修订：设置页分段控件直接使用 UiUi 原生 SegmentedControl（LiquidLensView Large 液态透镜 +
// 内容捕获/Portal 回放 + 原生拖动/点击/弹簧），不再为小米 15 花屏做普通 View 规避。
// 兼容旧调用点保留 SettingsSegmentedControl 包装与 setSegments(titles)/setOnChange 便捷接口。
class SettingsSegmentedControl final : public uiui::SegmentedControl {
    public:
    SettingsSegmentedControl() {
        setClipsToBounds(true);
        addAction([this](std::shared_ptr<uiui::Control>) {
            if (!onChange_) return;
            const auto index = selectedSegmentIndex();
            if (index) {
                const auto callback = onChange_;
                callback(*index);
            }
        }, uiui::ControlEvent::ValueChanged);
    }

    void setSegments(const std::vector<std::string> &titles) {
        std::vector<uiui::Segment> segments;
        segments.reserve(titles.size());
        for (const auto &title : titles) {
            uiui::Segment segment;
            segment.title = title;
            segments.push_back(std::move(segment));
        }
        uiui::SegmentedControl::setSegments(std::move(segments));
    }

    void setSelectedSegmentIndex(size_t index, bool animated = false) {
        uiui::SegmentedControl::setSelectedSegmentIndex(index, animated);
    }

    std::optional<size_t> selectedSegmentIndex() const {
        return uiui::SegmentedControl::selectedSegmentIndex();
    }

    void setOnChange(std::function<void(size_t)> onChange) {
        onChange_ = std::move(onChange);
    }

    private:
    std::function<void(size_t)> onChange_;
};

struct ParsedPayload {
    std::map<std::string, std::string> values;

    std::string get(const std::string &key, const std::string &fallback = "") const {
        const auto it = values.find(key);
        return it == values.end() ? fallback : it->second;
    }
    bool flag(const std::string &key, bool fallback = false) const {
        const auto it = values.find(key);
        if (it == values.end()) return fallback;
        return it->second == "1" || it->second == "true";
    }
    int integer(const std::string &key, int fallback = 0) const {
        const auto it = values.find(key);
        if (it == values.end()) return fallback;
        try {
            return std::stoi(it->second);
        } catch (...) {
            return fallback;
        }
    }
    double number(const std::string &key, double fallback = 0.0) const {
        const auto it = values.find(key);
        if (it == values.end()) return fallback;
        try {
            return std::stod(it->second);
        } catch (...) {
            return fallback;
        }
    }
};

ParsedPayload parsePayload(const std::string &payload) {
    ParsedPayload parsed;
    size_t position = 0;
    while (position <= payload.size()) {
        const size_t lineEnd = payload.find('\n', position);
        const std::string line = payload.substr(
            position, lineEnd == std::string::npos ? std::string::npos : lineEnd - position
        );
        if (lineEnd == std::string::npos) {
            position = payload.size() + 1;
        } else {
            position = lineEnd + 1;
        }
        if (line.empty()) continue;
        const size_t eq = line.find('=');
        if (eq == std::string::npos || eq == 0) continue;
        parsed.values[line.substr(0, eq)] = line.substr(eq + 1);
    }
    return parsed;
}

std::vector<std::string> splitBy(const std::string &text, char delimiter) {
    std::vector<std::string> parts;
    if (text.empty()) return parts;
    size_t start = 0;
    while (start <= text.size()) {
        const size_t end = text.find(delimiter, start);
        if (end == std::string::npos) {
            parts.push_back(text.substr(start));
            break;
        }
        parts.push_back(text.substr(start, end - start));
        start = end + 1;
    }
    return parts;
}

std::vector<std::pair<std::string, std::string>> parseTrafficRows(const std::string &raw) {
    std::vector<std::pair<std::string, std::string>> rows;
    for (const auto &row : splitBy(raw, ';')) {
        const size_t tab = row.find('\t');
        if (tab == std::string::npos || tab == 0) continue;
        rows.emplace_back(row.substr(0, tab), row.substr(tab + 1));
    }
    return rows;
}

std::string formatBytes(long long bytes) {
    if (bytes < 0) bytes = 0;
    char buffer[64];
    if (bytes < 1024) {
        std::snprintf(buffer, sizeof(buffer), "%lld B", bytes);
    } else if (bytes < 1024LL * 1024) {
        std::snprintf(buffer, sizeof(buffer), "%.1f KB", static_cast<double>(bytes) / 1024.0);
    } else if (bytes < 1024LL * 1024 * 1024) {
        std::snprintf(buffer, sizeof(buffer), "%.1f MB", static_cast<double>(bytes) / (1024.0 * 1024.0));
    } else {
        std::snprintf(buffer, sizeof(buffer), "%.2f GB", static_cast<double>(bytes) / (1024.0 * 1024.0 * 1024.0));
    }
    return buffer;
}

// ---------------------------------------------------------------------------------------------
// 设置行：行图标（圆角方底 + 白色 glyph）+ 标题/副标题 + 右侧值 / 开关 / chevron。
// ---------------------------------------------------------------------------------------------

struct RowOptions {
    bool hasIcon = false;
    IconName icon = IconName::Empty;
    Color tone = Color::systemBlue();
    std::string title;
    std::string subtitle;
    std::string value;
    bool chevron = false;
    bool hasSwitch = false;
    bool switchOn = false;
    std::function<void()> onTap;
    std::function<void(bool)> onSwitch;
};

RowOptions navRow(
    IconName icon, Color tone, std::string title, std::string subtitle, std::string value,
    std::function<void()> onTap, bool chevron = true
) {
    RowOptions o;
    o.hasIcon = true;
    o.icon = icon;
    o.tone = tone;
    o.title = std::move(title);
    o.subtitle = std::move(subtitle);
    o.value = std::move(value);
    o.chevron = chevron;
    o.onTap = std::move(onTap);
    return o;
}

RowOptions switchRow(
    IconName icon, Color tone, std::string title, std::string subtitle, bool on,
    std::function<void(bool)> onSwitch
) {
    RowOptions o;
    o.hasIcon = true;
    o.icon = icon;
    o.tone = tone;
    o.title = std::move(title);
    o.subtitle = std::move(subtitle);
    o.hasSwitch = true;
    o.switchOn = on;
    o.onSwitch = std::move(onSwitch);
    return o;
}

RowOptions plainRow(
    std::string title, std::string subtitle, std::string value, bool chevron,
    std::function<void()> onTap = {}
) {
    RowOptions o;
    o.title = std::move(title);
    o.subtitle = std::move(subtitle);
    o.value = std::move(value);
    o.chevron = chevron;
    o.onTap = std::move(onTap);
    return o;
}

class RowView final : public View {
    public:
    // 构造期只保存配置，不构建子视图：UiUi 的 View::addSubview 会对父视图调用 shared_from_this()，
    // 在 std::make_shared 构造体内 weak_this 尚未绑定，会抛 std::bad_weak_ptr 导致启动首帧闪退。
    explicit RowView(const RowOptions &options) : options_(options) {}

    // 第四十七轮 P2-10：行内文字/开关原地更新，避免设置页每次状态回流都重建整棵液态玻璃树。
    bool setSubtitleText(const std::string &text) {
        if (!subtitle_) return false;
        subtitle_->setText(text);
        subtitle_->setNeedsLayout();
        setNeedsLayout();
        return true;
    }

    bool setValueText(const std::string &text) {
        if (!value_) {
            if (text.empty()) return true;
            value_ = makeLabel(text, 13.0, FontWeight::Regular, Color::label(), 1);
            value_->setTextAlignment(uiui::TextAlignment::Right);
            addSubview(value_);
        }
        value_->setText(text);
        value_->setNeedsLayout();
        setNeedsLayout();
        return true;
    }

    bool setSwitchOn(bool on) {
        if (!switch_) return false;
        switch_->setOn(on, false);
        return true;
    }

    // 必须在 make_shared 返回后调用（见 appendRow 与 BH09 门禁）。
    void prepare() {
        if (prepared_) return;
        prepared_ = true;
        if (options_.hasIcon) {
            iconTile_ = std::make_shared<View>();
            iconTile_->setBackgroundColor(options_.tone.withAlphaComponent(0.16f));
            iconTile_->layer()->setCornerRadius(8.0);
            iconTile_->layer()->setCornerCurve(ipr::CornerCurve::Continuous);
            iconTile_->setClipsToBounds(true);
            iconTile_->setUserInteractionEnabled(false);
            iconTile_->addSubview(makeIconView(options_.icon, 17.0, options_.tone));
            addSubview(iconTile_);
        }
        title_ = makeLabel(options_.title, 15.0, FontWeight::Semibold, Color::label(), 1);
        if (!options_.subtitle.empty()) {
            subtitle_ = makeLabel(options_.subtitle, 12.0, FontWeight::Regular, Color::secondaryLabel(), 1);
            subtitle_->setLineBreakMode(uiui::LineBreakMode::TruncatingTail);
            addSubview(subtitle_);
        }
        addSubview(title_);
        if (!options_.value.empty()) {
            value_ = makeLabel(options_.value, 13.0, FontWeight::Regular, Color::label(), 1);
            value_->setTextAlignment(uiui::TextAlignment::Right);
            addSubview(value_);
        }
        if (options_.chevron) {
            chevron_ = makeIconView(IconName::ChevronRight, 12.0, Color::tertiaryLabel());
            addSubview(chevron_);
        }
        if (options_.hasSwitch) {
            switch_ = std::make_shared<Switch>();
            switch_->setOnTintColor(Color::systemGreen());
            switch_->setOn(options_.switchOn, false);
            auto callback = options_.onSwitch;
            switch_->addAction(
                [callback](std::shared_ptr<uiui::Control> control) {
                    auto sw = std::dynamic_pointer_cast<Switch>(control);
                    if (sw && callback) callback(sw->isOn());
                },
                uiui::ControlEvent::ValueChanged
            );
            addSubview(switch_);
        }
        setBackgroundColor(Color());
    }

    static double heightFor(const RowOptions &options) {
        // 第六十一轮审查修复：行高随系统字号缩放后的标题/副标题行高增长，避免固定 54/66pt 裁切。
        const double titleH = mom::design::scaledLineHeight(15.0);
        const double subH = mom::design::scaledLineHeight(12.0);
        return options.subtitle.empty() ? std::max(54.0, titleH + 20.0)
                                        : std::max(66.0, titleH + subH + 8.0);
    }

    protected:
    void layoutSubviews() override {
        View::layoutSubviews();
        const auto size = bounds().size;
        const double w = size.width;
        const double h = size.height;
        double x = kRowPad;
        if (iconTile_) {
            const double tileY = (h - kIconTile) * 0.5;
            iconTile_->setFrame({kRowPad, tileY, kIconTile, kIconTile});
            if (!iconTile_->subviews().empty()) {
                iconTile_->subviews().front()->setFrame({(kIconTile - 17.0) * 0.5, (kIconTile - 17.0) * 0.5, 17.0, 17.0});
            }
            x = kRowPad + kIconTile + 11.0;
        }
        double rightReserve = kRowPad;
        if (switch_) {
            const auto swSize = switch_->sizeThatFits({120.0, h});
            const double swW = swSize.width > 0 ? swSize.width : 51.0;
            const double swH = swSize.height > 0 ? swSize.height : 31.0;
            switch_->setFrame({w - kRowPad - swW, (h - swH) * 0.5, swW, swH});
            rightReserve = kRowPad + swW + 8.0;
        } else if (chevron_) {
            chevron_->setFrame({w - kRowPad - 12.0, (h - 12.0) * 0.5, 12.0, 12.0});
            rightReserve = kRowPad + 12.0 + 6.0;
        }
        if (value_) {
            const double maxValueW = std::max(60.0, std::min(190.0, w * 0.42));
            const double valueH = mom::design::scaledLineHeight(13.0);
            const auto fitted = value_->sizeThatFits({maxValueW, h});
            const double vw = std::min(maxValueW, std::max(20.0, fitted.width));
            value_->setFrame({std::max(x + 20.0, w - rightReserve - vw), (h - valueH) * 0.5, vw, valueH});
            rightReserve += vw + 6.0;
        }
        const double textWidth = std::max(20.0, w - x - rightReserve);
        const double titleH = mom::design::scaledLineHeight(15.0);
        const double subH = mom::design::scaledLineHeight(12.0);
        if (subtitle_) {
            const double totalH = titleH + 2.0 + subH;
            const double top = std::max(4.0, (h - totalH) * 0.5);
            title_->setFrame({x, top, textWidth, titleH});
            subtitle_->setFrame({x, top + titleH + 2.0, textWidth, subH});
        } else {
            title_->setFrame({x, (h - titleH) * 0.5, textWidth, titleH});
        }
    }

    private:
    RowOptions options_;
    bool prepared_ = false;
    std::shared_ptr<View> iconTile_;
    std::shared_ptr<Label> title_;
    std::shared_ptr<Label> subtitle_;
    std::shared_ptr<Label> value_;
    std::shared_ptr<ImageView> chevron_;
    std::shared_ptr<Switch> switch_;
};

// 玻璃胶囊按钮（sheet 内与详情页主操作）。
struct PillButton {
    std::shared_ptr<VisualEffectView> view;
    std::shared_ptr<Label> label;

    static PillButton make(const std::string &title, bool destructive = false, double height = 40.0) {
        PillButton button;
        button.view = makeGlassSurface(height * 0.5, true);
        button.label = makeLabel(title, 14.0, FontWeight::Semibold, destructive ? Color::systemRed() : Color::label(), 1);
        button.label->setTextAlignment(uiui::TextAlignment::Center);
        button.view->contentView()->addSubview(button.label);
        return button;
    }

    double textWidth() const {
        return label ? label->sizeThatFits({400.0, 40.0}).width : 0.0;
    }

    void setFrame(ipr::Rect frame) {
        if (!view) return;
        // 第六十一轮：胶囊按钮保底 44pt 触控高度并随档位放大（不缩小）。
        const double h = std::max(44.0, mom::layout::controlHeight(frame.size.height));
        ipr::Rect fitted = frame;
        fitted.size.height = h;
        view->setFrame(fitted);
        // 第六十一轮审查修复：胶囊圆角跟随最终（>=44pt）高度重设，不再沿用创建时的旧半径。
        view->setContinuousCornerRadius(h * 0.5);
        if (label) label->setFrame({0.0, 0.0, fitted.size.width, fitted.size.height});
    }
};

} // namespace

// ---------------------------------------------------------------------------------------------
// SettingsPageView::Impl
// ---------------------------------------------------------------------------------------------

class SettingsPageView::Impl {
    public:
    enum class PageKind { Main, FileSources, LocalMedia, OfflineDirectory, Scrape, Cache, Diagnostics, GateCenter };
    enum class SheetKind {
        None, TaskCenter, Playback, Backup, AppIcon, LibraryStats, Traffic, Credentials, Update
    };

    struct MenuItem {
        std::string title;
        std::string action;
        bool checked = false;
        bool destructive = false;
    };
    struct MenuSpec {
        std::string title;
        std::vector<MenuItem> items;
    };
    struct AlertSpec {
        std::string title;
        std::string message;
        std::string cancelTitle = "取消";
        std::string confirmTitle = "确定";
        bool destructive = false;
        std::function<void()> onConfirm;
    };
    struct BuiltContent {
        std::shared_ptr<View> view;
        double height = 0.0;
    };
    struct GateHostEntry {
        std::string host;
        std::string title;
        std::string detail;
        std::string initialUrl;
        std::string statusLabel;
        std::string statusText;
        bool valid = false;
        bool skipAuto = false;
        bool needsCredential = false;
        bool canOpen = false;
        bool canClear = false;
    };
    struct GateScrapeEntry {
        std::string id;
        std::string title;
        std::string baseUrl;
        std::string host;
        std::string category;
        std::string categoryTitle;
        std::string detail;
        std::string statusLabel;
        std::string statusText;
        bool needsCredential = false;
        bool valid = false;
        bool skipAuto = false;
        bool canOpen = false;
        bool canClear = false;
    };

    GateHostEntry gateHostAt(int index) const {
        const std::string p = "gateHost." + std::to_string(index) + ".";
        GateHostEntry e;
        e.host = str(p + "host");
        e.title = str(p + "title");
        e.detail = str(p + "detail");
        e.initialUrl = str(p + "initialUrl");
        e.statusLabel = str(p + "statusLabel");
        e.statusText = str(p + "statusText");
        e.valid = flag(p + "valid");
        e.skipAuto = flag(p + "skipAutomaticPass");
        e.needsCredential = flag(p + "needsCredential");
        e.canOpen = flag(p + "canOpen");
        e.canClear = flag(p + "canClear");
        return e;
    }

    GateScrapeEntry gateScrapeAt(int index) const {
        const std::string p = "gateScrape." + std::to_string(index) + ".";
        GateScrapeEntry e;
        e.id = str(p + "id");
        e.title = str(p + "title");
        e.baseUrl = str(p + "baseUrl");
        e.host = str(p + "host");
        e.category = str(p + "category");
        e.categoryTitle = str(p + "categoryTitle");
        e.detail = str(p + "detail");
        e.statusLabel = str(p + "statusLabel");
        e.statusText = str(p + "statusText");
        e.needsCredential = flag(p + "needsCredential");
        e.valid = flag(p + "valid");
        e.skipAuto = flag(p + "skipAutomaticPass");
        e.canOpen = flag(p + "canOpen");
        e.canClear = flag(p + "canClear");
        return e;
    }

    SettingsPageView *owner = nullptr;
    EventCallback emit;
    ParsedPayload data;
    bool built = false;
    double lastWidth = 0.0;
    double lastHeight = 0.0;
    double lastSheetWidth = 0.0;
    double lastSheetHeight = 0.0;

    std::weak_ptr<Label> updateProgressLabel;
    std::weak_ptr<Label> updateProgressPillLabel;
    std::weak_ptr<Label> updateDialogStatusLabel;
    // 第四十七轮 P2-10：主页可原地更新的行与页脚；弱引用避免页面切换后持有已卸载视图。
    std::weak_ptr<RowView> mainRowTaskCenter;
    std::weak_ptr<SettingsSegmentedControl> mainThemeSegments;
    std::weak_ptr<SettingsSegmentedControl> mainFlipSegments;
    std::weak_ptr<RowView> mainRowFileSource;
    std::weak_ptr<RowView> mainRowOffline;
    std::weak_ptr<RowView> mainRowOnlineSubtitles;
    std::weak_ptr<RowView> mainRowCloud;
    std::weak_ptr<RowView> mainRowPlayback;
    std::weak_ptr<RowView> mainRowCredentials;
    std::weak_ptr<RowView> mainRowAppIcon;
    std::weak_ptr<RowView> mainRowPrivacy;
    std::weak_ptr<RowView> mainRowCache;
    std::weak_ptr<RowView> mainRowLibraryStats;
    std::weak_ptr<RowView> mainRowTraffic;
    std::weak_ptr<RowView> mainRowBackup;
    std::weak_ptr<RowView> mainRowUpdate;
    std::weak_ptr<RowView> mainRowDiagnostics;
    std::weak_ptr<Label> mainFooterLabel;
    bool mainStale = false;

    std::shared_ptr<uiui::ScrollView> scroll;
    std::shared_ptr<View> pageContent;
    std::shared_ptr<View> navBar;
    std::shared_ptr<VisualEffectView> navBack;
    std::shared_ptr<Label> navTitle;

    std::vector<PageKind> stack{PageKind::Main};
    SheetKind sheet = SheetKind::None;
    int taskSubpage = 0;
    int downloadsTab = 0;

    std::shared_ptr<View> sheetOverlay;
    std::shared_ptr<View> sheetDim;
    std::shared_ptr<VisualEffectView> sheetPanel;
    std::shared_ptr<Label> sheetTitle;
    std::shared_ptr<VisualEffectView> sheetClose;
    std::shared_ptr<momui::SpringSheetDrag> sheetDrag;
    std::shared_ptr<uiui::ScrollView> sheetScroll;
    std::shared_ptr<View> sheetContent;
    bool sheetExpanded = false;
    bool sheetPresenting_ = false;
    bool sheetClosing_ = false;
    bool pendingPageAnimation_ = false;
    double lastSheetX = 0.0;
    double lastSheetY = 0.0;

    // 第六十四轮：检查更新改为独立 iOS 液态玻璃弹窗（无论是否有更新均弹出），下载/进度/取消/后台下载都在此弹窗内完成。
    bool updateDialogOpen = false;
    std::shared_ptr<View> updateDialogOverlay;
    std::shared_ptr<VisualEffectView> updateDialogPanel;
    std::shared_ptr<uiui::ScrollView> updateDialogScroll;
    std::shared_ptr<View> updateDialogContent;

    bool menuOpen = false;
    MenuSpec menuSpec;
    double menuAnchorY = 0.0;
    std::shared_ptr<uiui::ViewController> menuController;
    std::shared_ptr<uiui::PopoverPresentationController> menuPopover;
    std::shared_ptr<View> menuAnchor;

    bool alertOpen = false;
    AlertSpec alertSpec;
    std::shared_ptr<View> alertOverlay;
    std::shared_ptr<VisualEffectView> alertPanel;

    std::string lastToastId;

    ~Impl() = default;

    // ---- 快捷读取 ----
    std::string str(const std::string &key, const std::string &fallback = "") const { return data.get(key, fallback); }
    bool flag(const std::string &key, bool fallback = false) const { return data.flag(key, fallback); }
    int integer(const std::string &key, int fallback = 0) const { return data.integer(key, fallback); }
    double number(const std::string &key, double fallback = 0.0) const { return data.number(key, fallback); }

    void send(const std::string &event) {
        if (emit) emit(event);
    }

    void sendSet(const std::string &key, const std::string &value) {
        send("set|" + key + "|" + value);
    }

    void sendFlag(const std::string &key, bool value) {
        sendSet(key, value ? "1" : "0");
    }

    // 手势回调里移除当前视图（RowView / 菜单项 / 弹层按钮）可能让 owner 在事件分发途中析构导致 UAF；
    // 统一推迟到下一轮事件循环（1 ms 定时器）执行，并弱持有 owner 保证会话销毁后不回调。
    void defer(std::function<void()> action) {
        if (!owner || !action) return;
        const auto dispatcher = uiui::EventDispatcher::eventDispatcherForView(*owner);
        if (!dispatcher) {
            action();
            return;
        }
        auto weakOwner = owner->weak_from_this();
        auto timer = uiui::Timer::create(0.001, false, [weakOwner, action](uiui::Timer &) {
            if (weakOwner.lock()) action();
        });
        dispatcher->addTimer(timer);
    }

    // ================================================================================
    // 构建 / 布局
    // ================================================================================

    void build() {
        if (built) return;
        built = true;
        owner->setBackgroundColor(Color::clear());

        scroll = std::make_shared<uiui::ScrollView>();
        scroll->setBackgroundColor(Color());
        scroll->setContentInsetAdjustmentBehavior(uiui::ScrollViewContentInsetAdjustmentBehavior::Never);
        scroll->setAlwaysBounceVertical(true);
        scroll->setShowsVerticalScrollIndicator(true);
        owner->addSubview(scroll);

        navBar = std::make_shared<View>();
        navBar->setBackgroundColor(Color());
        navBar->setHidden(true);
        owner->addSubview(navBar);
        navBack = makeGlassSurface(19.0, true);
        navBack->setFrame({0.0, 0.0, 38.0, 38.0});
        navBar->addSubview(navBack);
        {
            auto icon = makeIconView(IconName::ChevronLeft, 16.0, Color::label());
            icon->setFrame({11.0, 11.0, 16.0, 16.0});
            navBack->contentView()->addSubview(icon);
            addTap(navBack, [this]() { popPage(); });
        }
        navTitle = makeLabel("", 17.0, FontWeight::Semibold, Color::label(), 1);
        navTitle->setTextAlignment(uiui::TextAlignment::Center);
        navBar->addSubview(navTitle);

        // Sheet 底图 + 玻璃面板（内容按需重建）
        sheetOverlay = std::make_shared<View>();
        sheetOverlay->setBackgroundColor(Color());
        sheetOverlay->setHidden(true);
        owner->addSubview(sheetOverlay);
        sheetDim = std::make_shared<View>();
        sheetDim->setBackgroundColor(Color(0.0f, 0.0f, 0.0f, 0.35f));
        sheetOverlay->addSubview(sheetDim);
        addTap(sheetDim, [this]() { closeSheet(); });
        sheetPanel = makeGlassSurface(28.0, false);
        sheetPanel->setClipsToBounds(true);
        sheetOverlay->addSubview(sheetPanel);
        // 第七十轮：统一走 momui::SpringSheetDrag，UiUi SpringState 负责跟手/回弹/detent 切换与下滑关闭。
        {
            momui::SpringSheetDrag::Options options;
            options.topHeight = 44.0;
            options.showGrabber = true;
            options.dismissDistance = 110.0;
            options.dismissVelocity = 650.0;
            options.maxUpward = 160.0;
            options.response = 0.36;
            options.dampingRatio = 0.86;
            options.onDismissProgress = [this](double progress) {
                if (sheetDim) {
                    sheetDim->setAlpha(static_cast<float>(std::max(0.0, 1.0 - std::clamp(progress, 0.0, 1.0))));
                }
            };
            sheetDrag = momui::SpringSheetDrag::attach(
                momui::SpringSheetDrag::retainOwner(owner),
                sheetPanel,
                [this]() {
                    return ipr::Rect{lastSheetX, lastSheetY, lastSheetWidth, lastSheetHeight};
                },
                [this]() { defer([this]() { finishCloseSheet(); }); },
                [this](momui::SpringSheetDrag &drag, double dy, double vy, bool cancelled) {
                    if (!owner || !sheetPanel || sheet == SheetKind::None) return;
                    if (cancelled) {
                        drag.settleToRest(0.0);
                        return;
                    }
                    if (dy < -56.0 || vy < -420.0) {
                        if (!sheetExpanded) {
                            sheetExpanded = true;
                            layoutSheetFrame(true, &drag, vy);
                        } else {
                            drag.settleToRest(vy);
                        }
                    } else if (sheetExpanded) {
                        if (dy > 140.0 || vy > 900.0) {
                            drag.dismissAnimated(vy);
                        } else {
                            sheetExpanded = false;
                            layoutSheetFrame(true, &drag, vy);
                        }
                    } else if (dy > 110.0 || vy > 650.0) {
                        drag.dismissAnimated(vy);
                    } else {
                        drag.settleToRest(vy);
                    }
                },
                options
            );
        }
        sheetTitle = makeLabel("", 17.0, FontWeight::Semibold, Color::label(), 1);
        sheetPanel->contentView()->addSubview(sheetTitle);
        sheetClose = makeGlassSurface(16.0, true);
        sheetPanel->contentView()->addSubview(sheetClose);
        {
            auto icon = makeIconView(IconName::Xmark, 13.0, Color::label());
            icon->setFrame({9.5, 9.5, 13.0, 13.0});
            sheetClose->contentView()->addSubview(icon);
            addTap(sheetClose, [this]() { closeSheet(); });
        }
        sheetScroll = std::make_shared<uiui::ScrollView>();
        sheetScroll->setBackgroundColor(Color());
        sheetScroll->setContentInsetAdjustmentBehavior(uiui::ScrollViewContentInsetAdjustmentBehavior::Never);
        sheetScroll->setAlwaysBounceVertical(true);
        sheetScroll->setShowsVerticalScrollIndicator(true);
        sheetPanel->contentView()->addSubview(sheetScroll);

        alertOverlay = std::make_shared<View>();
        alertOverlay->setBackgroundColor(Color(0.0f, 0.0f, 0.0f, 0.32f));
        alertOverlay->setHidden(true);
        owner->addSubview(alertOverlay);

        // 检查更新弹窗：独立居中 iOS 液态玻璃 Alert（不是底部 Sheet），任意检查结果都展示，下载/取消/后台下载都在弹窗内。
        updateDialogOverlay = std::make_shared<View>();
        updateDialogOverlay->setBackgroundColor(Color(0.0f, 0.0f, 0.0f, 0.34f));
        updateDialogOverlay->setHidden(true);
        owner->addSubview(updateDialogOverlay);
        // 液态玻璃面板只在首次打开时创建、关闭时销毁；状态变化只刷新面板内的普通子视图，
        // 不再每次检查/下载进度都 remove + 重建 VisualEffectView（会在大图层树上触发原生闪退）。
    }

    void layout() {
        if (!built) return;
        const auto size = owner->bounds().size;
        const double w = size.width;
        const double h = size.height;
        if (!(w > 0.0) || !(h > 0.0)) return;
        const bool sizeChanged = lastWidth != w || lastHeight != h;
        lastWidth = w;
        lastHeight = h;
        scroll->setFrame({0.0, 0.0, w, h});
        if (sizeChanged || !pageContent) {
            rebuild(true);
        }
        if (sizeChanged && menuOpen) closeMenu();
        layoutNavBar();
        if (alertOpen) rebuildAlert();
        if (sheet != SheetKind::None) layoutSheetFrame();
        if (updateDialogOpen) {
            if (sizeChanged) rebuildUpdateDialog();
            else layoutUpdateDialog();
        }
    }

    void layoutNavBar() {
        const double w = lastWidth;
        const auto safe = owner->safeAreaInsets();
        const bool detail = stack.size() > 1;
        navBar->setHidden(!detail);
        if (!detail) return;
        const double navSide = mom::layout::controlHeight(38.0);
        navBar->setFrame({0.0, 0.0, w, safe.top + navSide + 16.0});
        navBack->setFrame({12.0, safe.top + 6.0, navSide, navSide});
        if (!navBack->contentView()->subviews().empty()) {
            const double iconSide = std::min(navSide - 14.0, mom::layout::visual(16.0));
            navBack->contentView()->subviews().back()->setFrame({(navSide - iconSide) * 0.5, (navSide - iconSide) * 0.5, iconSide, iconSide});
        }
        navTitle->setFrame({12.0 + navSide + 12.0, safe.top + (navSide - 24.0) * 0.5, std::max(40.0, w - (12.0 + navSide + 12.0) * 2.0), 24.0});
    }

    // ================================================================================
    // 卡片/行/段落追加助手（按当前宽度手动排版，状态变化时整页重建）
    // ================================================================================

    double appendCard(
        const std::shared_ptr<View> &root, double y, double x, double width, double gapAfter,
        const std::function<void(const std::shared_ptr<VisualEffectView> &, double &, double)> &fill
    ) {
        auto card = makeGlassSurface(kCardRadius, false);
        double innerY = 0.0;
        fill(card, innerY, width);
        card->setFrame({x, y, width, innerY});
        root->addSubview(card);
        return y + innerY + gapAfter;
    }

    void appendDivider(const std::shared_ptr<VisualEffectView> &card, double &y, double width, double inset = 14.0) {
        auto line = std::make_shared<View>();
        line->setBackgroundColor(Color::separator().withAlphaComponent(0.55f));
        line->setUserInteractionEnabled(false);
        line->setFrame({inset, y, std::max(0.0, width - inset), 1.0});
        card->contentView()->addSubview(line);
        y += 1.0;
    }

    double appendRow(
        const std::shared_ptr<VisualEffectView> &card, double &y, double width, const RowOptions &options,
        bool divider = true, std::weak_ptr<RowView> *trackedRow = nullptr
    ) {
        if (divider && y > 0.5) appendDivider(card, y, width, options.hasIcon ? 56.0 : 14.0);
        auto row = std::make_shared<RowView>(options);
        // 必须在 make_shared 返回后 prepare：RowView::addSubview 会触发父视图 shared_from_this()。
        row->prepare();
        if (options.onTap && !options.hasSwitch) {
            auto tapAction = options.onTap;
            addTap(row, [this, tapAction]() { defer(tapAction); });
        }
        const double h = RowView::heightFor(options);
        row->setFrame({0.0, y, width, h});
        card->contentView()->addSubview(row);
        if (trackedRow) *trackedRow = row;
        y += h;
        return h;
    }

    void appendCustom(
        const std::shared_ptr<VisualEffectView> &card, double &y, double width,
        const std::shared_ptr<View> &view, double height, double insetX = 0.0
    ) {
        view->setFrame({insetX, y, std::max(0.0, width - insetX * 2.0), height});
        card->contentView()->addSubview(view);
        y += height;
    }

    std::shared_ptr<Label> appendParagraph(
        const std::shared_ptr<VisualEffectView> &card, double &y, double width, const std::string &text,
        double fontSize = 12.0, FontWeight weight = FontWeight::Regular, Color color = Color::secondaryLabel(),
        double insetX = 14.0, double padTop = 8.0, double padBottom = 8.0
    ) {
        if (text.empty()) return nullptr;
        auto label = makeLabel(text, fontSize, weight, color, 0);
        const double maxW = std::max(40.0, width - insetX * 2.0);
        label->setPreferredMaxLayoutWidth(maxW);
        const double h = std::max(fontSize + 4.0, label->sizeThatFits({maxW, 4000.0}).height);
        label->setFrame({insetX, y + padTop, maxW, h});
        card->contentView()->addSubview(label);
        y += padTop + h + padBottom;
        return label;
    }

    std::shared_ptr<Label> appendOutsideParagraph(
        const std::shared_ptr<View> &root, double &y, double x, double width, const std::string &text,
        double fontSize = 12.0, double padTop = 6.0, double padBottom = 12.0
    ) {
        auto label = makeLabel(text, fontSize, FontWeight::Regular, Color::secondaryLabel(), 0);
        const double h = std::max(fontSize + 4.0, label->sizeThatFits({width, 4000.0}).height);
        label->setFrame({x, y + padTop, width, h});
        root->addSubview(label);
        y += padTop + h + padBottom;
        return label;
    }

    PillButton appendPill(
        const std::shared_ptr<View> &root, double &y, double x, double width,
        const std::string &title, std::function<void()> onTap, bool destructive = false, double height = 42.0,
        double gapAfter = 10.0
    ) {
        auto pill = PillButton::make(title, destructive, height);
        pill.setFrame({x, y, width, height});
        addTap(pill.view, [this, onTap]() {
            if (onTap) onTap();
        });
        root->addSubview(pill.view);
        y += height + gapAfter;
        return pill;
    }

    double contentTop(double safeTop, bool main) const {
        return main ? safeTop + 12.0 : safeTop + 60.0;
    }

    double contentBottom(double safeBottom) const {
        return safeBottom + 92.0;
    }

    // ================================================================================
    // 页面重建
    // ================================================================================

    void rebuild(bool preserveScroll) {
        if (!built) return;
        const double w = lastWidth;
        if (!(w > 0.0)) return;
        const auto safe = owner->safeAreaInsets();
        const double savedOffset = (preserveScroll && scroll) ? scroll->contentOffset().y : 0.0;
        const double savedSheetOffset = (preserveScroll && sheetScroll) ? sheetScroll->contentOffset().y : 0.0;

        if (pageContent) {
            pageContent->removeFromSuperview();
            pageContent.reset();
        }
        const PageKind page = stack.empty() ? PageKind::Main : stack.back();
        // 第六十一轮：设置页按档位限宽居中，滚动容器仍全屏宽；卡片与行随内容宽度伸缩。
        const auto metrics = mom::layout::metricsForCurrent(w, lastHeight);
        mom::layout::setActive(metrics);
        const double contentW = metrics.contentWidth;
        const double contentX = metrics.contentOffsetX();
        const auto content = buildPage(page, contentW, safe);
        pageContent = content.view;
        momui::resetPageTransition(pageContent);
        pageContent->setFrame({contentX, 0.0, contentW, content.height});
        scroll->addSubview(pageContent);
        if (pendingPageAnimation_) {
            pendingPageAnimation_ = false;
            momui::animatePageIn(pageContent, 0.0);
        }
        scroll->setContentSize({w, content.height});
        const double visibleH = std::max(1.0, lastHeight - safe.bottom - 62.0);
        const double maxOffset = std::max(0.0, content.height - visibleH);
        scroll->setContentOffset({0.0, preserveScroll ? std::clamp(savedOffset, 0.0, maxOffset) : 0.0}, false);

        layoutNavBar();
        if (sheet == SheetKind::None) {
            sheetOverlay->setHidden(true);
        } else {
            sheetOverlay->setHidden(false);
            rebuildSheet(preserveScroll, savedSheetOffset);
        }
    }

    void rebuildSheet(bool preserveScroll, double savedOffset) {
        if (!built || sheet == SheetKind::None) return;
        sheetOverlay->setHidden(false);
        sheetOverlay->setFrame({0.0, 0.0, lastWidth, lastHeight});
        sheetDim->setFrame({0.0, 0.0, lastWidth, lastHeight});
        layoutSheetFrame();
        const double panelW = lastSheetWidth;
        if (panelW <= 0.0) return;
        if (sheetContent) {
            sheetContent->removeFromSuperview();
            sheetContent.reset();
        }
        const auto content = buildSheet(sheet, panelW);
        sheetContent = content.view;
        sheetContent->setFrame({0.0, 0.0, panelW, content.height});
        sheetScroll->addSubview(sheetContent);
        sheetScroll->setContentSize({panelW, content.height});
        const double visibleH = std::max(1.0, lastHeight - lastSheetPanelHeight());
        const double maxOffset = std::max(0.0, content.height - visibleH);
        sheetScroll->setContentOffset({0.0, preserveScroll ? std::clamp(savedOffset, 0.0, maxOffset) : 0.0}, false);
        sheetScroll->flashScrollIndicators();
    }

    double lastSheetPanelHeight() const {
        return sheetPanel ? sheetPanel->bounds().size.height : 0.0;
    }

    void layoutSheetFrame(bool fromDrag = false, momui::SpringSheetDrag *drag = nullptr, double velocity = 0.0) {
        if (!sheetPanel || sheet == SheetKind::None) return;
        const auto safe = owner->safeAreaInsets();
        double ratio = 0.88;
        switch (sheet) {
            case SheetKind::TaskCenter: ratio = 0.90; break;
            case SheetKind::Playback: ratio = 0.90; break;
            case SheetKind::Backup: ratio = 0.62; break;
            case SheetKind::AppIcon: ratio = 0.56; break;
            case SheetKind::LibraryStats: ratio = 0.66; break;
            case SheetKind::Traffic: ratio = 0.74; break;
            case SheetKind::Credentials: ratio = 0.72; break;
            case SheetKind::Update: ratio = 0.72; break;
            default: break;
        }
        const double maxH = std::max(320.0, lastHeight - safe.top - 20.0);
        // iOS medium/large detent：向下拖动后可切回 medium，上拖展开到 large（92% 屏高）。
        if (sheetExpanded) ratio = 0.92;
        const double panelH = std::min(maxH, std::max(360.0, lastHeight * ratio));
        // 第七十七轮：不再按 Android idiom 写死。按 UiUi 原生 SheetLayout 规则：
        // 紧凑宽度贴底整宽（仅顶部圆角），>=600pt 的常规宽度变为两侧 25pt 的居中浮窗 Sheet。
        const auto geometry = momui::adaptiveSheetGeometry(
            lastWidth, lastHeight, safe.top, safe.bottom, safe.left, safe.right, 600.0, panelH);
        const ipr::Rect target = geometry.frame;
        const double panelW = target.size.width;
        const double panelH2 = target.size.height;
        const double x = target.origin.x;
        const double y = target.origin.y;
        lastSheetWidth = panelW;
        lastSheetHeight = panelH2;
        lastSheetX = x;
        lastSheetY = y;
        sheetPanel->setCornerRadius(geometry.cornerRadius, true, geometry.cornerMask);
        sheetPanel->setContinuousCornerRadius(geometry.cornerRadius);
        if (fromDrag && drag) {
            drag->updateDragAreaWidth(panelW);
            drag->settleToFrame(target, false, velocity);
        } else if (sheetPresenting_ && sheetDrag) {
            sheetPresenting_ = false;
            const ipr::Rect initial{x, lastHeight + 6.0, panelW, panelH2};
            sheetDrag->updateDragAreaWidth(panelW);
            sheetDrag->presentFrom(initial, target);
            if (sheetDim) {
                std::weak_ptr<View> weakDim = sheetDim;
                uiui::View::animateSpring(
                    0.34, 0.04, 0.0, 0.0, uiui::AnimationOptions(1, false, false, false, true),
                    [weakDim]() {
                        if (const auto dim = weakDim.lock()) dim->setAlpha(1.0);
                    }
                );
            }
        } else {
            sheetPanel->setFrame(target);
            if (sheetDrag) sheetDrag->updateDragAreaWidth(panelW);
        }
        sheetTitle->setFrame({20.0, 19.0, std::max(40.0, panelW - 100.0), 24.0});
        sheetClose->setFrame({panelW - 16.0 - 32.0, 14.0, 32.0, 32.0});
        const double headerH = 56.0;
        sheetScroll->setFrame({0.0, headerH, panelW, std::max(1.0, lastSheetHeight - headerH)});
    }

    void setSheet(SheetKind kind) {
        if (sheetDrag) sheetDrag->cancelAnimation();
        sheet = kind;
        taskSubpage = 0;
        downloadsTab = 0;
        sheetExpanded = false;
        sheetClosing_ = false;
        if (!sheetOverlay) return;
        if (kind == SheetKind::None) {
            finishCloseSheet();
            return;
        }
        if (updateDialogOpen) closeUpdateDialog(false);
        sheetPresenting_ = true;
        if (sheetDim) sheetDim->setAlpha(0.0);
        rebuildSheet(false, 0.0);
    }

    void finishCloseSheet() {
        if (sheetDrag) sheetDrag->cancelAnimation();
        sheet = SheetKind::None;
        taskSubpage = 0;
        downloadsTab = 0;
        sheetExpanded = false;
        sheetPresenting_ = false;
        sheetClosing_ = false;
        if (sheetOverlay) sheetOverlay->setHidden(true);
        if (sheetDim) sheetDim->setAlpha(1.0);
        // 第四十七轮 P2-10：Sheet 打开期间主页面若有字段变化，关闭时一次性刷新，避免后台反复重建。
        if (mainStale) {
            mainStale = false;
            rebuild(true);
        }
    }

    void closeSheet(bool animated = true) {
        if (sheet == SheetKind::None) return;
        if (animated && sheetDrag && sheetPanel && sheetOverlay && !sheetOverlay->isHidden() && !sheetClosing_) {
            sheetClosing_ = true;
            sheetPresenting_ = false;
            // 第七十七轮修订：背景遮罩由 SpringSheetDrag::onDismissProgress 随下滑进度连续插值淡出，
            // 与面板跟手/弹簧下滑共用同一条进度，不再单独跑 0.22s 遮罩动画。
            sheetDrag->dismissAnimated(0.0);
            return;
        }
        finishCloseSheet();
    }

    void pushPage(PageKind kind) {
        closeMenu();
        closeAlert();
        stack.push_back(kind);
        pendingPageAnimation_ = true;
        rebuild(false);
    }

    void popPage() {
        closeMenu();
        closeAlert();
        if (stack.size() <= 1) return;
        stack.pop_back();
        pendingPageAnimation_ = true;
        rebuild(false);
    }

    void resetToRoot() {
        closeAlert();
        closeMenu();
        mainStale = false;
        closeSheet(false);
        const bool changed = stack.size() > 1;
        stack.clear();
        stack.push_back(PageKind::Main);
        if (built) {
            pendingPageAnimation_ = changed;
            rebuild(false);
        }
    }

    bool handleBack() {
        if (updateDialogOpen) { closeUpdateDialog(true); return true; }
        if (alertOpen) { closeAlert(); return true; }
        if (menuOpen) { closeMenu(); return true; }
        if (sheet != SheetKind::None) { closeSheet(); return true; }
        if (stack.size() > 1) { popPage(); return true; }
        return false;
    }

    // ================================================================================
    // UIMenu / Alert / Toast
    // ================================================================================

    void openMenu(MenuSpec spec, double anchorY) {
        closeMenu();
        const auto presenter = owner ? owner->viewControllerForAncestor() : nullptr;
        if (!presenter) return;
        menuSpec = std::move(spec);
        menuAnchorY = anchorY;
        const double menuW = std::min(lastWidth - 32.0, 260.0);
        const bool hasTitle = !menuSpec.title.empty();
        const double rowH = 46.0;
        const double titleH = hasTitle ? 32.0 : 0.0;
        const double height = titleH + rowH * static_cast<double>(menuSpec.items.size()) + 8.0;
        const auto root = std::make_shared<View>();
        root->setBackgroundColor(Color());
        root->setFrame({0.0, 0.0, menuW, height});
        double cy = 4.0;
        if (hasTitle) {
            auto title = makeLabel(menuSpec.title, 12.0, FontWeight::Semibold, Color::secondaryLabel(), 1);
            title->setFrame({16.0, cy + 7.0, menuW - 32.0, 18.0});
            root->addSubview(title);
            cy += titleH;
        }
        for (const auto &item : menuSpec.items) {
            auto row = std::make_shared<View>();
            row->setBackgroundColor(Color());
            row->setFrame({0.0, cy, menuW, rowH});
            auto title = makeLabel(
                item.title, 15.0, FontWeight::Regular,
                item.destructive ? Color::systemRed() : Color::label(), 1
            );
            const double titleW = menuW - 58.0;
            title->setFrame({16.0, (rowH - 20.0) * 0.5, titleW, 20.0});
            row->addSubview(title);
            if (item.checked) {
                auto check = makeIconView(IconName::Checkmark, 15.0, Color::label());
                check->setFrame({menuW - 16.0 - 15.0, (rowH - 15.0) * 0.5, 15.0, 15.0});
                row->addSubview(check);
            }
            const std::string action = item.action;
            addTap(row, [this, action]() {
                defer([this, action]() {
                    closeMenu();
                    if (action == "@localMedia") {
                        pushPage(PageKind::LocalMedia);
                    } else if (!action.empty()) {
                        send(action);
                    }
                });
            });
            root->addSubview(row);
            cy += rowH;
        }

        auto controller = std::make_shared<uiui::ViewController>();
        controller->setView(root);
        controller->setModalPresentationStyle(uiui::PresentationStyle::Popover);
        controller->setPreferredContentSize({menuW, height});
        auto popover = controller->popoverPresentationController();
        if (!popover) return;
        auto anchor = std::make_shared<View>();
        anchor->setBackgroundColor(Color());
        anchor->setUserInteractionEnabled(false);
        anchor->setFrame({std::max(0.0, lastWidth - 8.0), anchorY - 0.5, 1.0, 1.0});
        owner->addSubview(anchor);
        popover->setSourceView(anchor);
        popover->setSourceRect({0.0, 0.0, 1.0, 1.0});
        popover->setPermittedArrowDirections(uiui::PopoverArrowDirection::Any);
        popover->setPreferredContentSize({menuW, height});
        popover->setCornerRadius(16.0);
        popover->setDismissOnOutsideTap(true);
        popover->setGlassStyle(uiui::GlassEffectStyle::Regular);
        menuController = controller;
        menuPopover = popover;
        menuAnchor = anchor;
        menuOpen = true;
        try {
            presenter->present(controller, true, {});
        } catch (...) {
            closeMenu();
        }
    }

    void closeMenu() {
        menuOpen = false;
        menuSpec = MenuSpec{};
        if (menuController) {
            try {
                menuController->dismiss(true);
            } catch (...) {
            }
        }
        menuController.reset();
        menuPopover.reset();
        if (menuAnchor) {
            menuAnchor->removeFromSuperview();
        }
        menuAnchor.reset();
    }

    void openAlert(AlertSpec spec) {
        alertSpec = std::move(spec);
        alertOpen = true;
        alertOverlay->setHidden(false);
        alertOverlay->setFrame({0.0, 0.0, lastWidth, lastHeight});
        rebuildAlert();
    }

    void rebuildAlert() {
        if (!alertOpen) return;
        if (alertPanel) {
            alertPanel->removeFromSuperview();
            alertPanel.reset();
        }
        alertOverlay->setFrame({0.0, 0.0, lastWidth, lastHeight});
        const double panelW = std::min(lastWidth - 48.0, 310.0);
        const double innerW = panelW - 40.0;
        auto measure = [](const std::string &text, double size, FontWeight weight, double width) {
            auto label = makeLabel(text, size, weight, Color::label(), 0);
            return std::max(size + 4.0, label->sizeThatFits({width, 2000.0}).height);
        };
        const double titleH = alertSpec.title.empty() ? 0.0 : measure(alertSpec.title, 17.0, FontWeight::Semibold, innerW);
        const double msgH = alertSpec.message.empty() ? 0.0 : measure(alertSpec.message, 13.0, FontWeight::Regular, innerW);
        const double buttonH = 40.0;
        const double panelH = 20.0 + titleH + (msgH > 0 ? 8.0 + msgH : 0.0) + 18.0 + buttonH + 9.0 + buttonH + 18.0;
        alertPanel = makeGlassSurface(24.0, false);
        const double x = (lastWidth - panelW) * 0.5;
        const double y = std::max(owner->safeAreaInsets().top + 20.0, (lastHeight - panelH) * 0.5);
        alertPanel->setFrame({x, y, panelW, panelH});
        alertOverlay->addSubview(alertPanel);
        double cy = 20.0;
        if (!alertSpec.title.empty()) {
            auto title = makeLabel(alertSpec.title, 17.0, FontWeight::Semibold, Color::label(), 0);
            title->setTextAlignment(uiui::TextAlignment::Center);
            title->setFrame({20.0, cy, innerW, titleH});
            alertPanel->contentView()->addSubview(title);
            cy += titleH;
        }
        if (!alertSpec.message.empty()) {
            cy += 8.0;
            auto message = makeLabel(alertSpec.message, 13.0, FontWeight::Regular, Color::secondaryLabel(), 0);
            message->setTextAlignment(uiui::TextAlignment::Center);
            message->setFrame({20.0, cy, innerW, msgH});
            alertPanel->contentView()->addSubview(message);
            cy += msgH;
        }
        cy += 18.0;
        auto cancel = PillButton::make(alertSpec.cancelTitle, false, buttonH);
        cancel.setFrame({20.0, cy, innerW, buttonH});
        addTap(cancel.view, [this]() { defer([this]() { closeAlert(); }); });
        alertPanel->contentView()->addSubview(cancel.view);
        cy += buttonH + 9.0;
        auto confirm = PillButton::make(alertSpec.confirmTitle, alertSpec.destructive, buttonH);
        confirm.setFrame({20.0, cy, innerW, buttonH});
        addTap(confirm.view, [this]() {
            auto callback = alertSpec.onConfirm;
            defer([this, callback]() {
                closeAlert();
                if (callback) callback();
            });
        });
        alertPanel->contentView()->addSubview(confirm.view);
    }

    void closeAlert() {
        alertOpen = false;
        alertSpec = AlertSpec{};
        if (alertOverlay) alertOverlay->setHidden(true);
        if (alertPanel) {
            alertPanel->removeFromSuperview();
            alertPanel.reset();
        }
    }

    // ================================================================================
    // 检查更新弹窗（第六十四轮：iOS 液态玻璃 Alert；无论是否有更新都弹出；下载/取消/后台下载都在此完成）
    // ================================================================================

    void openUpdateDialog(bool performCheck) {
        closeMenu();
        closeAlert();
        if (sheet != SheetKind::None) closeSheet();
        updateDialogOpen = true;
        updateDialogOverlay->setHidden(false);
        rebuildUpdateDialog();
        const std::string status = str("updateStatus", "idle");
        const bool downloading = flag("updateDownloading");
        const bool ready = flag("updateReady");
        // 正在下载、已有安装包或正在检查时只展示当前进度；其余情况每次点按都重新检查并弹窗。
        if (performCheck && !downloading && !ready && status != "checking") {
            send("updateCheck");
        }
    }

    void closeUpdateDialog(bool backgroundIfDownloading) {
        if (!updateDialogOpen) return;
        const bool downloading = flag("updateDownloading");
        updateDialogOpen = false;
        if (updateDialogOverlay) updateDialogOverlay->setHidden(true);
        if (updateDialogPanel) {
            updateDialogPanel->removeFromSuperview();
            updateDialogPanel.reset();
        }
        updateDialogScroll.reset();
        updateDialogContent.reset();
        updateProgressLabel.reset();
        updateProgressPillLabel.reset();
        updateDialogStatusLabel.reset();
        if (backgroundIfDownloading && downloading) send("updateBackground");
        if (mainStale) {
            mainStale = false;
            rebuild(true);
        } else if (built && (stack.empty() || stack.back() == PageKind::Main)) {
            updateMainInline();
        }
    }

    void layoutUpdateDialog() {
        if (!updateDialogOpen || !updateDialogOverlay || !updateDialogPanel) return;
        updateDialogOverlay->setFrame({0.0, 0.0, lastWidth, lastHeight});
        const auto size = updateDialogPanel->bounds().size;
        const auto safe = owner->safeAreaInsets();
        const double x = (lastWidth - size.width) * 0.5;
        const double y = std::max(safe.top + 12.0, (lastHeight - size.height) * 0.5);
        updateDialogPanel->setFrame({x, y, size.width, size.height});
    }

    BuiltContent buildUpdateDialogBody(double width) {
        auto root = std::make_shared<View>();
        root->setBackgroundColor(Color());
        const double w = std::max(40.0, width);
        double y = 0.0;
        auto appendText = [&](const std::string &text, double size, FontWeight weight, Color color,
                              double padTop, double padBottom) {
            if (text.empty()) return std::shared_ptr<Label>();
            auto label = makeLabel(text, size, weight, color, 0);
            label->setPreferredMaxLayoutWidth(w - 2.0);
            const double h = std::max(size + 4.0, label->sizeThatFits({w - 2.0, 4000.0}).height);
            label->setFrame({1.0, y + padTop, w - 2.0, h});
            root->addSubview(label);
            y += padTop + h + padBottom;
            return label;
        };
        auto appendDivider = [&]() {
            auto line = std::make_shared<View>();
            line->setBackgroundColor(Color::separator().withAlphaComponent(0.55f));
            line->setUserInteractionEnabled(false);
            line->setFrame({0.0, y, w, 1.0});
            root->addSubview(line);
            y += 1.0;
        };

        const bool checking = str("updateStatus") == "checking";
        const bool available = str("updateStatus") == "available";
        const bool latest = str("updateStatus") == "latest";
        const bool downloading = flag("updateDownloading");
        const bool ready = flag("updateReady");
        const bool canDownload = flag("updateCanDownload");
        const std::string versionName = str("versionName", "0.4.4");
        const std::string versionCode = str("versionCode", "8");

        appendText("当前版本 " + versionName + "（" + versionCode + "）", 13.0, FontWeight::Semibold,
                   Color::label(), 0.0, 4.0);
        if (!str("updateManifestSource").empty()) {
            appendText("更新源：" + str("updateSourceText", "未检查"), 11.5, FontWeight::Regular,
                       Color::secondaryLabel(), 0.0, 3.0);
        }
        if (canDownload || available) {
            appendText("安装包大小：" + str("updateSizeText", "—"), 11.5, FontWeight::Regular,
                       Color::secondaryLabel(), 0.0, 3.0);
        }
        appendDivider();
        if (available && !str("updateNotes").empty()) {
            appendText("更新内容", 12.5, FontWeight::Semibold, Color::label(), 8.0, 3.0);
            const auto notes = splitBy(str("updateNotes"), ';');
            std::string lines;
            for (const auto &line : notes) {
                if (line.empty()) continue;
                if (!lines.empty()) lines += "\n";
                lines += line;
            }
            appendText(lines, 12.0, FontWeight::Regular, Color::label(), 0.0, 6.0);
        } else if (downloading || ready) {
            const std::string progressText = str("updateProgressText", "");
            appendText(progressText, 12.5, FontWeight::Semibold,
                       ready ? Color::systemGreen() : Color::systemBlue(), 8.0, 6.0);
        } else if (latest) {
            appendText("已通过内置镜像与 GitHub 主源确认当前版本为最新，无需更新。",
                       12.0, FontWeight::Regular, Color::secondaryLabel(), 8.0, 6.0);
        } else if (available) {
            appendText("发现新版本 " + str("updateVersion") + "，点击下方按钮直接下载并安装，安装包下载后会校验 SHA-256。",
                       12.0, FontWeight::Regular, Color::secondaryLabel(), 8.0, 6.0);
        } else if (str("updateStatus") == "error") {
            appendText("错误信息：" + str("updateError", "网络不可达") +
                       "\n请检查网络后重试；已内置 gh-proxy、ghproxy.net 与 jsDelivr 镜像，无需代理。",
                       12.0, FontWeight::Regular, Color::systemRed(), 8.0, 6.0);
        } else if (checking) {
            appendText("正在同时请求内置镜像与 GitHub 主源（无需代理），请稍候…",
                       12.0, FontWeight::Regular, Color::secondaryLabel(), 8.0, 6.0);
        } else {
            appendText("检查更新会同时请求内置镜像与 GitHub 主源（无需代理），下载安装包后校验 SHA-256 并通过系统安装器安装。",
                       12.0, FontWeight::Regular, Color::secondaryLabel(), 8.0, 6.0);
        }
        const std::string downloadError = str("updateDownloadError", "");
        if (!downloadError.empty()) {
            appendText("下载失败：" + downloadError + "\n可点击下方按钮重试，或自动切换下一镜像。",
                       12.0, FontWeight::Regular, Color::systemRed(), 6.0, 6.0);
        }
        y += 2.0;
        return {root, y};
    }

    void rebuildUpdateDialog() {
        if (!updateDialogOpen || !updateDialogOverlay) return;
        updateProgressLabel.reset();
        updateProgressPillLabel.reset();
        updateDialogStatusLabel.reset();
        updateDialogScroll.reset();
        updateDialogContent.reset();

        // 保留同一块液态玻璃面板：只清空 contentView 里的普通子视图后原地重排。
        // 旧实现每次状态变化都 removeFromSuperview + reset + 新建 VisualEffectView，
        // 检查更新从 checking → latest 时旧面板被销毁、新面板与 Toast 同时入场，原生层直接崩溃。
        if (!updateDialogPanel) {
            updateDialogPanel = makeGlassSurface(28.0, false);
            updateDialogPanel->setClipsToBounds(true);
            updateDialogOverlay->addSubview(updateDialogPanel);
        } else {
            const auto content = updateDialogPanel->contentView();
            const auto children = content->subviews();
            for (const auto &child : children) {
                if (child) child->removeFromSuperview();
            }
        }

        const auto safe = owner->safeAreaInsets();
        const double panelW = std::min(std::max(240.0, lastWidth - 40.0), 360.0);
        const double innerW = std::max(160.0, panelW - 40.0);
        const double maxBodyH = std::max(110.0, std::min(310.0, lastHeight - safe.top - safe.bottom - 300.0));

        const bool checking = str("updateStatus") == "checking";
        const bool available = str("updateStatus") == "available";
        const bool latest = str("updateStatus") == "latest";
        const bool downloading = flag("updateDownloading");
        const bool ready = flag("updateReady");
        const bool canDownload = flag("updateCanDownload");
        const int progress = std::max(0, std::min(100, integer("updateProgress", 0)));

        updateDialogOverlay->setFrame({0.0, 0.0, lastWidth, lastHeight});
        auto content = updateDialogPanel->contentView();
        const double px = 20.0;
        double cy = 18.0;

        // 图标圆底使用普通填充视图，不再在弹窗玻璃里再嵌一层 VisualEffectView（嵌套玻璃捕获是崩溃/花屏放大器）。
        auto iconCircle = std::make_shared<View>();
        iconCircle->setBackgroundColor(Color::secondarySystemFill());
        iconCircle->setClipsToBounds(true);
        iconCircle->layer()->setCornerRadius(21.0);
        iconCircle->setFrame({(panelW - 42.0) * 0.5, cy, 42.0, 42.0});
        auto icon = makeIconView(IconName::Update, 19.0, Color::label());
        icon->setFrame({11.5, 11.5, 19.0, 19.0});
        iconCircle->addSubview(icon);
        content->addSubview(iconCircle);
        cy += 42.0 + 8.0;

        auto title = makeLabel("检查更新", 19.0, FontWeight::Bold, Color::label(), 1);
        title->setTextAlignment(uiui::TextAlignment::Center);
        title->setFrame({px, cy, innerW, 26.0});
        content->addSubview(title);
        cy += 26.0 + 4.0;

        const std::string statusText = str("updateStatusText", "当前版本");
        auto statusProbe = makeLabel(statusText, 12.5, FontWeight::Regular, Color::secondaryLabel(), 0);
        statusProbe->setPreferredMaxLayoutWidth(innerW);
        const double statusH = std::max(18.0, statusProbe->sizeThatFits({innerW, 140.0}).height);
        auto status = makeLabel(statusText, 12.5, FontWeight::Regular, Color::secondaryLabel(), 0);
        status->setTextAlignment(uiui::TextAlignment::Center);
        status->setFrame({px, cy, innerW, statusH});
        content->addSubview(status);
        updateDialogStatusLabel = status;
        cy += statusH + 10.0;

        const auto built = buildUpdateDialogBody(innerW);
        const double bodyH = std::min(built.height, maxBodyH);
        updateDialogContent = built.view;
        updateDialogScroll = std::make_shared<uiui::ScrollView>();
        updateDialogScroll->setBackgroundColor(Color());
        updateDialogScroll->setContentInsetAdjustmentBehavior(uiui::ScrollViewContentInsetAdjustmentBehavior::Never);
        updateDialogScroll->setShowsVerticalScrollIndicator(true);
        updateDialogScroll->setFrame({px, cy, innerW, bodyH});
        updateDialogContent->setFrame({0.0, 0.0, innerW, built.height});
        updateDialogScroll->addSubview(updateDialogContent);
        updateDialogScroll->setContentSize({innerW, built.height});
        content->addSubview(updateDialogScroll);
        cy += bodyH + 10.0;

        auto separator = std::make_shared<View>();
        separator->setBackgroundColor(Color::separator().withAlphaComponent(0.55f));
        separator->setUserInteractionEnabled(false);
        separator->setFrame({0.0, cy, panelW, 1.0});
        content->addSubview(separator);
        cy += 1.0 + 12.0;

        std::string primaryTitle = "立即检查";
        bool primaryEnabled = true;
        std::function<void()> primaryAction;
        if (downloading) {
            primaryTitle = "正在下载 " + std::to_string(progress) + "%…";
            primaryEnabled = false;
        } else if (ready) {
            primaryTitle = "立即安装";
            primaryAction = [this]() { send("updateInstall"); };
        } else if (checking) {
            primaryTitle = "正在检查…";
            primaryEnabled = false;
        } else if (available && canDownload) {
            primaryTitle = "立即下载更新";
            primaryAction = [this]() { send("updateDownload"); };
        } else if (available) {
            primaryTitle = "更新清单未提供安装包";
            primaryEnabled = false;
        } else if (latest && canDownload) {
            primaryTitle = "重新下载当前版本安装包";
            primaryAction = [this]() { send("updateDownload"); };
        } else if (latest || str("updateStatus") == "error") {
            primaryTitle = "重新检查";
            primaryAction = [this]() { send("updateCheck"); };
        } else {
            primaryTitle = "立即检查";
            primaryAction = [this]() { send("updateCheck"); };
        }

        auto primary = PillButton::make(primaryTitle, false, 46.0);
        primary.setFrame({px, cy, innerW, 46.0});
        if (primaryEnabled && primaryAction) {
            addTap(primary.view, [this, primaryAction]() { primaryAction(); });
        } else {
            primary.label->setTextColor(Color::tertiaryLabel());
        }
        content->addSubview(primary.view);
        if (downloading) updateProgressPillLabel = primary.label;
        cy += 46.0 + 8.0;

        const double halfW = (innerW - 10.0) * 0.5;
        auto cancel = PillButton::make("取消", false, 42.0);
        cancel.setFrame({px, cy, halfW, 42.0});
        addTap(cancel.view, [this]() {
            defer([this]() {
                const bool wasDownloading = flag("updateDownloading");
                if (wasDownloading) send("updateCancel");
                closeUpdateDialog(false);
            });
        });
        content->addSubview(cancel.view);

        auto background = PillButton::make("后台下载", false, 42.0);
        background.setFrame({px + halfW + 10.0, cy, halfW, 42.0});
        if (downloading) {
            addTap(background.view, [this]() {
                defer([this]() { closeUpdateDialog(true); });
            });
        } else {
            background.label->setTextColor(Color::tertiaryLabel());
        }
        content->addSubview(background.view);
        cy += 42.0 + 16.0;

        updateDialogPanel->setFrame({(lastWidth - panelW) * 0.5, 0.0, panelW, cy});
        layoutUpdateDialog();
    }

    void showToast(const std::string &message) {
        if (message.empty() || !owner) return;
        if (auto window = owner->window()) {
            uiui::ToastOptions options;
            options.identifier = "settings";
            options.message = message;
            options.duration = 2.4;
            uiui::ToastCenter::shared().show(window, std::move(options));
        }
    }

    // ================================================================================
    // 状态入口
    // ================================================================================

    static std::set<std::string> changedKeys(const ParsedPayload &before, const ParsedPayload &after) {
        std::set<std::string> changed;
        for (const auto &entry : after.values) {
            if (before.get(entry.first) != entry.second) changed.insert(entry.first);
        }
        for (const auto &entry : before.values) {
            if (after.values.find(entry.first) == after.values.end()) changed.insert(entry.first);
        }
        // 轻提示与下载进度有独立直推通道，不作为页面重建依据。
        changed.erase("toast");
        changed.erase("toastId");
        changed.erase("updateProgress");
        return changed;
    }

    static bool hitsAny(const std::set<std::string> &changed, const std::set<std::string> &keys) {
        for (const auto &key : changed) {
            if (keys.find(key) != keys.end()) return true;
        }
        return false;
    }

    static const std::set<std::string> &mainInlineKeys() {
        static const std::set<std::string> keys{
            "scanCount", "libraryCount", "unscrapedCount", "strmCount",
            "localMediaEnabled", "localScanDirectoryText", "offlineDirectoryText",
            "onlineSubtitles", "playbackSummary", "playbackKernelSummary", "credentialCount", "credentialExportTime",
            "appIconLabel", "privacyMode", "cacheTotalText", "trafficMonth", "trafficText",
            "backupTime", "updateStatusText", "versionName", "logsCount", "crashesCount", "versionCode",
            "theme", "flipSource",
        };
        return keys;
    }

    static const std::set<std::string> &mainKeys() {
        static const std::set<std::string> keys = [] {
            std::set<std::string> merged = mainInlineKeys();
            merged.insert("theme");
            merged.insert("flipSource");
            return merged;
        }();
        return keys;
    }

    static const std::set<std::string> &sheetKeys(SheetKind kind) {
        static const std::set<std::string> task{
            "taskStatus", "taskBusy", "scanCount", "libraryCount", "unscrapedCount", "strmCount",
            "scanFiles", "localDownloads", "libraryBytesText", "localScanDirectoryText", "localMediaEnabled",
        };
        static const std::set<std::string> playback{
            "playbackSummary", "playbackKernelSummary", "playbackKernelLabel", "playbackMpvHwdecLabel",
            "playbackKernelDetail", "playbackSeekLabel", "playbackPipLabel", "playbackAfterLabel",
            "playbackHoldSpeedLabel", "playbackIdleHideLabel", "playbackQualityCapLabel",
            "playbackQualityGoalLabel", "playbackTheater", "playbackKernel", "playbackMpvHwdec",
        };
        static const std::set<std::string> backup{"backupTime", "backupStatus", "backupBusy"};
        static const std::set<std::string> appIcon{"appIconLabel", "appIconStyle"};
        static const std::set<std::string> stats{
            "libraryCount", "libraryBytesText", "scanCount", "strmCount", "unscrapedCount",
        };
        static const std::set<std::string> traffic{
            "trafficMonth", "trafficText", "trafficRows", "trafficHome", "trafficCellular",
        };
        static const std::set<std::string> credentials{
            "credentialCount", "credentialExportTime", "credentialStatus", "credentialExportState",
        };
        static const std::set<std::string> update{
            "updateStatusText", "updateProgress", "updateAvailable", "updateVersion", "updateNotes",
            "updateSize", "updateSource", "updateDownloadState", "versionName", "versionCode",
        };
        switch (kind) {
            case SheetKind::TaskCenter: return task;
            case SheetKind::Playback: return playback;
            case SheetKind::Backup: return backup;
            case SheetKind::AppIcon: return appIcon;
            case SheetKind::LibraryStats: return stats;
            case SheetKind::Traffic: return traffic;
            case SheetKind::Credentials: return credentials;
            case SheetKind::Update: return update;
            default: return task;
        }
    }

    static const std::set<std::string> &updateDialogKeys() {
        static const std::set<std::string> keys = {
            "theme", "updateStatus", "updateStatusText", "updateProgress", "updateAvailable", "updateVersion",
            "updateNotes", "updateSize", "updateSizeText", "updateSource", "updateSourceText",
            "updateDownloadState", "updateDownloading", "updateReady", "updateDownloadError", "updateError",
            "updateCanDownload", "updateProgressText", "versionName", "versionCode",
        };
        return keys;
    }

    // 主页面原地刷新：只改文字和开关，不销毁/重建玻璃卡片与整页视图树。
    bool updateMainInline() {
        auto setSub = [](const std::weak_ptr<RowView> &weak, const std::string &text) {
            auto row = weak.lock();
            return row && row->setSubtitleText(text);
        };
        auto setVal = [](const std::weak_ptr<RowView> &weak, const std::string &text) {
            auto row = weak.lock();
            return row && row->setValueText(text);
        };
        auto setSwitch = [](const std::weak_ptr<RowView> &weak, bool on) {
            auto row = weak.lock();
            return row && row->setSwitchOn(on);
        };
        auto setSegment = [](const std::weak_ptr<SettingsSegmentedControl> &weak, size_t index) {
            auto segment = weak.lock();
            if (!segment) return false;
            const auto current = segment->selectedSegmentIndex();
            if (!current || *current != index) segment->setSelectedSegmentIndex(index, false);
            return true;
        };
        bool ok = true;
        const std::string theme = str("theme", "system");
        ok = setSegment(mainThemeSegments, theme == "dark" ? 0 : (theme == "light" ? 1 : 2)) && ok;
        ok = setSegment(mainFlipSegments, str("flipSource", "library") == "jav" ? 1 : 0) && ok;
        const std::string scanSummary = "已扫描 " + std::to_string(integer("scanCount")) +
            " · 已入库 " + std::to_string(integer("libraryCount")) +
            " · 待刮削 " + std::to_string(integer("unscrapedCount")) +
            " · STRM " + std::to_string(integer("strmCount"));
        ok = setSub(mainRowTaskCenter, scanSummary) && ok;
        ok = setSub(mainRowFileSource, flag("localMediaEnabled", true)
            ? ("本地媒体 · " + str("localScanDirectoryText", "默认目录")) : "本地媒体已关闭") && ok;
        ok = setVal(mainRowOffline, str("offlineDirectoryText")) && ok;
        ok = setSwitch(mainRowOnlineSubtitles, flag("onlineSubtitles", true)) && ok;
        ok = setSwitch(mainRowCloud, flag("cloudEnabled", true)) && ok;
        ok = setVal(mainRowPlayback, str("playbackKernelSummary", str("playbackSummary", "横滑 90 秒 · 画中画 关 · 播完 停下"))) && ok;
        ok = setSub(mainRowCredentials, integer("credentialCount") > 0 ? "已登录网盘账号" : "尚未登录 115 网盘") && ok;
        ok = setVal(mainRowCredentials, str("credentialExportTime", "未导出")) && ok;
        ok = setVal(mainRowAppIcon, str("appIconLabel", "深色模式")) && ok;
        ok = setSwitch(mainRowPrivacy, flag("privacyMode", false)) && ok;
        ok = setVal(mainRowCache, str("cacheTotalText", "0 B")) && ok;
        ok = setVal(mainRowLibraryStats, str("libraryCount", "0") + " 部作品") && ok;
        ok = setSub(mainRowTraffic, str("trafficMonth", "本月")) && ok;
        ok = setVal(mainRowTraffic, str("trafficText", "0 B")) && ok;
        ok = setVal(mainRowBackup, str("backupTime", "未备份")) && ok;
        const std::string versionName = str("versionName", "0.4.4");
        ok = setSub(mainRowUpdate, str("updateStatusText", "当前版本 " + versionName)) && ok;
        ok = setVal(mainRowUpdate, flag("updateReady") ? std::string("可安装") : versionName) && ok;
        ok = setSub(mainRowDiagnostics, std::to_string(integer("logsCount")) + " 个日志 · " +
            std::to_string(integer("crashesCount")) + " 个崩溃记录") && ok;
        if (auto footer = mainFooterLabel.lock()) {
            footer->setText("MOM Android 空壳版 · 版本 " + versionName + "（" + str("versionCode", "8") + "）\n"
                "整体界面由 UiUi 渲染；设置项修改即时持久化。");
        } else {
            ok = false;
        }
        return ok;
    }

    void applyState(const std::string &payload) {
        ParsedPayload next = parsePayload(payload);
        const auto changed = changedKeys(data, next);
        data = std::move(next);
        if (!built) return;
        const std::string toast = str("toast");
        const std::string toastId = str("toastId");
        if (!toast.empty() && toastId != lastToastId) {
            lastToastId = toastId;
            // 检查更新弹窗内已展示检查结果/错误，不再叠加 Toast 玻璃层（与重建中的弹窗叠层会触发原生崩溃）。
            if (!updateDialogOpen) showToast(toast);
        }
        if (changed.empty()) return;
        if (updateDialogOpen) {
            if (hitsAny(changed, updateDialogKeys())) rebuildUpdateDialog();
            if (hitsAny(changed, mainKeys())) mainStale = true;
            return;
        }
        if (sheet != SheetKind::None) {
            const double savedSheetOffset = sheetScroll ? sheetScroll->contentOffset().y : 0.0;
            if (hitsAny(changed, sheetKeys(sheet))) {
                rebuildSheet(true, savedSheetOffset);
            }
            if (hitsAny(changed, mainKeys())) {
                mainStale = true;
            }
            return;
        }
        const PageKind page = stack.empty() ? PageKind::Main : stack.back();
        if (page == PageKind::Main) {
            if (!hitsAny(changed, mainKeys())) return;
            if (updateMainInline()) return;
            rebuild(true);
            return;
        }
        rebuild(true);
    }

    /** 下载进度直推：只改更新 Sheet 的进度段落与下载按钮标题，不重建设置页/Sheet 的玻璃视图树。 */
    void setUpdateProgress(int progress) {
        progress = std::max(0, std::min(100, progress));
        data.values["updateProgress"] = std::to_string(progress);
        if (auto label = updateProgressLabel.lock()) {
            label->setText("下载进度：" + std::to_string(progress) + "%");
        }
        if (auto label = updateProgressPillLabel.lock()) {
            label->setText("正在下载 " + std::to_string(progress) + "%…");
        }
        if (auto label = updateDialogStatusLabel.lock()) {
            label->setText("正在下载安装包 " + std::to_string(progress) + "%");
        }
    }

    // ================================================================================
    // 页面构建
    // ================================================================================

    BuiltContent buildPage(PageKind kind, double width, const uiui::EdgeInsets &safe) {
        switch (kind) {
            case PageKind::Main: return buildMain(width, safe);
            case PageKind::FileSources: return buildFileSources(width, safe);
            case PageKind::LocalMedia: return buildLocalMedia(width, safe);
            case PageKind::OfflineDirectory: return buildOfflineDirectory(width, safe);
            case PageKind::Scrape: return buildScrape(width, safe);
            case PageKind::Cache: return buildCache(width, safe);
            case PageKind::Diagnostics: return buildDiagnostics(width, safe);
            case PageKind::GateCenter: return buildGateCenter(width, safe);
        }
        return buildMain(width, safe);
    }

    std::string pageTitle(PageKind kind) const {
        switch (kind) {
            case PageKind::Main: return "设置";
            case PageKind::FileSources: return "文件源";
            case PageKind::LocalMedia: return "本地媒体";
            case PageKind::OfflineDirectory: return "115 云下载保存目录";
            case PageKind::Scrape: return "刮削与元数据";
            case PageKind::Cache: return "缓存管理";
            case PageKind::Diagnostics: return "诊断日志";
            case PageKind::GateCenter: return "过门能力";
        }
        return "设置";
    }

    BuiltContent buildMain(double width, const uiui::EdgeInsets &safe) {
        auto root = std::make_shared<View>();
        root->setBackgroundColor(Color());
        const double x = mom::layout::margin();
        const double cardW = width - mom::layout::margin() * 2.0;
        double y = contentTop(safe.top, true);

        auto title = makeLabel("设置", 34.0, FontWeight::Bold, Color::label(), 1);
        const double titleH = mom::design::scaledLineHeight(34.0);
        title->setFrame({x, y, cardW, titleH});
        root->addSubview(title);
        y += titleH + 4.0;
        auto sub = makeLabel("媒体任务 · 配置 · 外观 · 存储与诊断", 13.0, FontWeight::Regular, Color::secondaryLabel(), 1);
        const double subH = mom::design::scaledLineHeight(13.0);
        sub->setFrame({x + 2.0, y, cardW, subH});
        root->addSubview(sub);
        y += subH + 6.0;

        auto section = [&](const std::string &text) {
            auto label = makeLabel(text, 13.0, FontWeight::Semibold, Color::secondaryLabel(), 1);
            const double sectionH = mom::design::scaledLineHeight(13.0);
            label->setFrame({x + 4.0, y, cardW - 8.0, sectionH});
            root->addSubview(label);
            y += sectionH + 6.0;
        };

        // ---- 媒体任务 ----
        section("媒体任务");
        y = appendCard(root, y, x, cardW, 18.0, [&](const auto &card, double &cy, double cw) {
            const std::string scanSummary = "已扫描 " + std::to_string(integer("scanCount")) +
                " · 已入库 " + std::to_string(integer("libraryCount")) +
                " · 待刮削 " + std::to_string(integer("unscrapedCount")) +
                " · STRM " + std::to_string(integer("strmCount"));
            appendRow(card, cy, cw, navRow(
                IconName::Tray, Color::systemBlue(), "媒体任务中心", scanSummary, "",
                [this]() { setSheet(SheetKind::TaskCenter); }
            ), true, &mainRowTaskCenter);
            appendRow(card, cy, cw, navRow(
                IconName::Folder, Color::systemBlue(), "文件源",
                flag("localMediaEnabled", true) ? ("本地媒体 · " + str("localScanDirectoryText", "默认目录")) : "本地媒体已关闭",
                "管理", [this]() { pushPage(PageKind::FileSources); }
            ), true, &mainRowFileSource);
            appendRow(card, cy, cw, navRow(
                IconName::CloudDownload, Color::systemOrange(), "115 云下载保存目录", "", str("offlineDirectoryText"),
                [this]() { pushPage(PageKind::OfflineDirectory); }
            ), true, &mainRowOffline);
        });

        // ---- 配置 ----
        section("配置");
        y = appendCard(root, y, x, cardW, 18.0, [&](const auto &card, double &cy, double cw) {
            appendRow(card, cy, cw, switchRow(
                IconName::Captions, Color::systemTeal(), "在线字幕", "自动匹配并加载同名字幕",
                flag("onlineSubtitles", true), [this](bool on) { sendFlag("onlineSubtitles", on); }
            ), true, &mainRowOnlineSubtitles);
            appendRow(card, cy, cw, switchRow(
                IconName::CloudDownload, Color::systemBlue(), "MOM-Cloud 云端聚合",
                "JAV / LTX 目录、详情与播放解析优先走云端（默认开启）",
                flag("cloudEnabled", true), [this](bool on) { sendFlag("cloudEnabled", on); }
            ), true, &mainRowCloud);
            appendRow(card, cy, cw, navRow(
                IconName::Play, Color::systemGreen(), "播放", "", str("playbackKernelSummary", str("playbackSummary", "横滑 90 秒 · 画中画 关 · 播完 停下")),
                [this]() { setSheet(SheetKind::Playback); }
            ), true, &mainRowPlayback);
            appendRow(card, cy, cw, navRow(
                IconName::Sparkles, Color::systemPurple(), "刮削与元数据", "", "来源 · 规则 · 产物",
                [this]() { pushPage(PageKind::Scrape); }
            ));
            appendRow(card, cy, cw, navRow(
                IconName::Key, Color::systemIndigo(), "115 登录凭证",
                integer("credentialCount") > 0 ? "已登录网盘账号" : "尚未登录 115 网盘",
                str("credentialExportTime", "未导出"), [this]() { setSheet(SheetKind::Credentials); }
            ), true, &mainRowCredentials);
        });

        // ---- 外观 ----
        section("外观");
        y = appendCard(root, y, x, cardW, 18.0, [&](const auto &card, double &cy, double cw) {
            // 主题分段（深色 / 浅色 / 系统）
            auto themeView = std::make_shared<View>();
            themeView->setBackgroundColor(Color());
            auto themeTitle = makeLabel("主题", 15.0, FontWeight::Semibold, Color::label(), 1);
            themeTitle->setFrame({14.0, 10.0, cw - 28.0, 20.0});
            themeView->addSubview(themeTitle);
            auto segments = std::make_shared<SettingsSegmentedControl>();
            segments->setSegments({"深色", "浅色", "系统"});
            const std::string theme = str("theme", "system");
            const size_t selected = theme == "dark" ? 0 : (theme == "light" ? 1 : 2);
            segments->setSelectedSegmentIndex(selected, false);
            segments->setFrame({14.0, 36.0, cw - 28.0, 32.0});
            segments->setOnChange([this](size_t index) {
                static const char *values[3] = {"dark", "light", "system"};
                if (index < 3) sendSet("theme", values[index]);
            });
            themeView->addSubview(segments);
            mainThemeSegments = segments;
            appendCustom(card, cy, cw, themeView, 78.0);

            appendRow(card, cy, cw, navRow(
                IconName::AppGrid, Color::systemIndigo(), "图标", "", str("appIconLabel", "深色模式"),
                [this]() { setSheet(SheetKind::AppIcon); }
            ), true, &mainRowAppIcon);

            // 翻牌来源（对齐上游 Picker：媒体库 / JAV，分段宽度 162）
            auto flipView = std::make_shared<View>();
            flipView->setBackgroundColor(Color());
            auto flipTitle = makeLabel("翻牌来源", 15.0, FontWeight::Semibold, Color::label(), 1);
            flipTitle->setFrame({14.0, 17.0, cw - 14.0 - 162.0 - 20.0, 20.0});
            flipView->addSubview(flipTitle);
            auto flipSegments = std::make_shared<SettingsSegmentedControl>();
            flipSegments->setSegments({"媒体库", "JAV"});
            const bool flipJav = str("flipSource", "library") == "jav";
            flipSegments->setSelectedSegmentIndex(flipJav ? 1 : 0, false);
            flipSegments->setFrame({cw - 14.0 - 162.0, 11.0, 162.0, 32.0});
            flipSegments->setOnChange([this](size_t index) {
                sendSet("flipSource", index == 1 ? "jav" : "library");
            });
            flipView->addSubview(flipSegments);
            mainFlipSegments = flipSegments;
            appendCustom(card, cy, cw, flipView, 54.0);

            appendRow(card, cy, cw, switchRow(
                IconName::EyeSlash, Color::systemGray(), "隐私模式", "模糊图片与视频画面，不遮罩全屏",
                flag("privacyMode", false), [this](bool on) { sendFlag("privacyMode", on); }
            ), true, &mainRowPrivacy);

            // iOS DynamicBackground 同款：动态背景开关 + 三种风格分段选择。
            appendRow(card, cy, cw, switchRow(
                IconName::Sparkles, Color::systemPurple(), "动态背景", "流动渐变 / 虹彩流光 / 北极光实时动效",
                flag("dynamicBackground", true), [this](bool on) { sendFlag("dynamicBackground", on); }
            ));
            auto bgStyleView = std::make_shared<View>();
            bgStyleView->setBackgroundColor(Color());
            auto bgStyleTitle = makeLabel("动态背景风格", 15.0, FontWeight::Semibold, Color::label(), 1);
            bgStyleTitle->setFrame({14.0, 10.0, cw - 28.0, 20.0});
            bgStyleView->addSubview(bgStyleTitle);
            auto bgSegments = std::make_shared<SettingsSegmentedControl>();
            bgSegments->setSegments({"流动渐变", "虹彩流光", "北极光"});
            const std::string bgStyle = str("dynamicBackgroundStyle", "flowingGradient");
            const size_t bgSelected = bgStyle == "iridescence" ? 1 : (bgStyle == "northernLights" ? 2 : 0);
            bgSegments->setSelectedSegmentIndex(bgSelected, false);
            bgSegments->setFrame({14.0, 36.0, cw - 28.0, 32.0});
            bgSegments->setOnChange([this](size_t index) {
                static const char *values[3] = {"flowingGradient", "iridescence", "northernLights"};
                if (index < 3) sendSet("dynamicBackgroundStyle", values[index]);
            });
            bgStyleView->addSubview(bgSegments);
            appendCustom(card, cy, cw, bgStyleView, 78.0);
        });

        // ---- 存储与流量 ----
        section("存储与流量");
        y = appendCard(root, y, x, cardW, 18.0, [&](const auto &card, double &cy, double cw) {
            appendRow(card, cy, cw, navRow(
                IconName::Box, Color::systemOrange(), "缓存管理", "图片 / 视频 / 日志与其他",
                str("cacheTotalText", "0 B"), [this]() { pushPage(PageKind::Cache); }
            ), true, &mainRowCache);
            appendRow(card, cy, cw, navRow(
                IconName::Chart, Color::systemGreen(), "媒体库统计", "", str("libraryCount", "0") + " 部作品",
                [this]() { setSheet(SheetKind::LibraryStats); }
            ), true, &mainRowLibraryStats);
            appendRow(card, cy, cw, navRow(
                IconName::Wifi, Color::systemBlue(), "扫描流量", str("trafficMonth", "本月"),
                str("trafficText", "0 B"), [this]() { setSheet(SheetKind::Traffic); }
            ), true, &mainRowTraffic);
            appendRow(card, cy, cw, navRow(
                IconName::Archive, Color::systemTeal(), "账本备份", "", str("backupTime", "未备份"),
                [this]() { setSheet(SheetKind::Backup); }
            ), true, &mainRowBackup);
        });

        // ---- 自动化：过门能力（对齐上游 SettingsSection「自动化」→ GateCenterView） ----
        section("自动化");
        y = appendCard(root, y, x, cardW, 18.0, [&](const auto &card, double &cy, double cw) {
            appendRow(card, cy, cw, navRow(
                IconName::Key, Color::systemGreen(), "过门能力",
                "浏览器通道 · 自动点击 · 干净指纹 · 12h 凭据", "",
                [this]() { pushPage(PageKind::GateCenter); }
            ));
        });

        // ---- 更新与诊断 ----
        section("更新与诊断");
        y = appendCard(root, y, x, cardW, 18.0, [&](const auto &card, double &cy, double cw) {
            appendRow(card, cy, cw, navRow(
                IconName::Update, Color::systemBlue(), "检查更新",
                str("updateStatusText", "当前版本 " + str("versionName", "0.4.4")),
                flag("updateReady") ? std::string("可安装") : str("versionName", "0.4.4"),
                [this]() { openUpdateDialog(true); }
            ), true, &mainRowUpdate);
            appendRow(card, cy, cw, navRow(
                IconName::DocText, Color::systemGray(), "诊断日志",
                std::to_string(integer("logsCount")) + " 个日志 · " + std::to_string(integer("crashesCount")) + " 个崩溃记录",
                "", [this]() { pushPage(PageKind::Diagnostics); }
            ), true, &mainRowDiagnostics);
            appendRow(card, cy, cw, navRow(
                IconName::Export, Color::systemIndigo(), "导出诊断日志", "打包日志与崩溃记录为 ZIP", "",
                [this]() { send("diagnosticsExport"); }
            ));
        });

        mainFooterLabel = appendOutsideParagraph(
            root, y, x, cardW,
            "MOM Android 空壳版 · 版本 " + str("versionName", "0.4.4") + "（" + str("versionCode", "8") + "）\n"
            "整体界面由 UiUi 渲染；设置项修改即时持久化。",
            11.0, 4.0, 12.0
        );
        y += contentBottom(safe.bottom);
        return {root, y};
    }

    // ---- 文件源（二级）与本地媒体（三级） ----

    BuiltContent buildFileSources(double width, const uiui::EdgeInsets &safe) {
        auto root = std::make_shared<View>();
        root->setBackgroundColor(Color());
        const double x = mom::layout::margin();
        const double cardW = width - mom::layout::margin() * 2.0;
        double y = contentTop(safe.top, false);

        y = appendCard(root, y, x, cardW, 12.0, [&](const auto &card, double &cy, double cw) {
            appendRow(card, cy, cw, navRow(
                IconName::LocalMedia, Color::systemBlue(), "本地媒体",
                flag("localMediaEnabled", true) ? ("已启用 · " + str("localScanDirectoryText")) : "已关闭",
                std::to_string(integer("scanCount")) + " 个视频",
                [this]() { pushPage(PageKind::LocalMedia); }
            ));
        });
        y = appendCard(root, y, x, cardW, 12.0, [&](const auto &card, double &cy, double cw) {
            appendRow(card, cy, cw, navRow(
                IconName::CloudDownload, Color::systemBlue(), "115 网盘",
                "尚未登录 · 当前空壳版未接入云端账号", "", [this]() {
                    openAlert({"115 网盘", "当前空壳工程未包含 115 登录与目录挂载链路，仅保留界面入口；本地媒体可正常使用。", "取消", "知道了", false, {}});
                }, false
            ));
            appendRow(card, cy, cw, navRow(
                IconName::CloudDownload, Color::systemIndigo(), "PikPak 网盘",
                "尚未登录 · 当前空壳版未接入云端账号", "", [this]() {
                    openAlert({"PikPak 网盘", "当前空壳工程未包含 PikPak 登录与目录挂载链路，仅保留界面入口；本地媒体可正常使用。", "取消", "知道了", false, {}});
                }, false
            ));
        });

        auto addPill = PillButton::make("＋ 新增文件源", false, 42.0);
        addPill.setFrame({x, y, cardW, 42.0});
        addTap(addPill.view, [this]() {
            MenuSpec spec;
            spec.title = "新增文件源";
            spec.items = {
                {"115 网盘", "info|当前空壳版未接入 115 网盘登录链路", false, false},
                {"PikPak 网盘", "info|当前空壳版未接入 PikPak 网盘登录链路", false, false},
                {"本地媒体", "@localMedia", false, false},
            };
            openMenu(spec, lastHeight * 0.45);
        });
        root->addSubview(addPill.view);
        y += 52.0;

        y = appendCard(root, y, x, cardW, 12.0, [&](const auto &card, double &cy, double cw) {
            appendParagraph(
                card, cy, cw,
                "扫描任务会遍历全部已挂载文件夹；本地媒体导入后需到「设置 > 媒体任务」完成扫描与刮削。\n"
                "当前空壳版仅启用本地媒体；115 / PikPak 登录链路不在本工程范围内，相关入口仅保留说明。",
                12.0, FontWeight::Regular, Color::secondaryLabel(), 14.0, 14.0, 14.0
            );
        });
        y += contentBottom(safe.bottom);
        return {root, y};
    }

    void openScanDirectoryMenu(double anchorY) {
        MenuSpec spec;
        spec.title = "扫描目录";
        spec.items = {
            {"默认目录（mom/Downloads）", "set|localScanDirectory|default", str("localScanDirectoryText").find("默认目录") != std::string::npos, false},
            {"媒体目录（mom/Media）", "set|localScanDirectory|media", str("localScanDirectoryText").find("媒体目录") != std::string::npos, false},
            {"云下载目录（mom/Downloads/云下载）", "set|localScanDirectory|cloud", str("localScanDirectoryText").find("云下载目录") != std::string::npos, false},
        };
        openMenu(spec, lastHeight * 0.45);
    }

    // ---- 自动化：过门能力（对齐上游 GateCenterView：能力卡 / 6 站点 / 34 刮削源 / 全部清除） ----

    void appendGateActions(
        const std::shared_ptr<VisualEffectView> &card, double &cy, double cw,
        const std::string &host, bool canOpen, bool canClear, bool valid
    ) {
        if (!canOpen && !canClear) return;
        const double pad = 14.0;
        const double innerW = std::max(80.0, cw - pad * 2.0);
        const double gap = 8.0;
        const double btnH = 36.0;
        auto row = std::make_shared<View>();
        row->setBackgroundColor(Color());
        double bx = 0.0;
        if (canOpen) {
            const double w = canClear ? (innerW - gap) * 0.5 : innerW;
            auto btn = PillButton::make(valid ? "重新验证" : "打开验证页", false, btnH);
            btn.setFrame({bx, 0.0, w, btnH});
            addTap(btn.view, [this, host]() {
                defer([this, host]() { send("gateOpen|" + host); });
            });
            row->addSubview(btn.view);
            bx += w + gap;
        }
        if (canClear) {
            const double w = canOpen ? (innerW - gap) * 0.5 : innerW;
            auto btn = PillButton::make("清除凭据", false, btnH);
            btn.setFrame({bx, 0.0, w, btnH});
            addTap(btn.view, [this, host]() {
                defer([this, host]() { send("gateClear|" + host); });
            });
            row->addSubview(btn.view);
        }
        appendCustom(card, cy, cw, row, btnH, pad);
    }

    BuiltContent buildGateCenter(double width, const uiui::EdgeInsets &safe) {
        auto root = std::make_shared<View>();
        root->setBackgroundColor(Color());
        const double x = mom::layout::margin();
        const double cardW = width - mom::layout::margin() * 2.0;
        double y = contentTop(safe.top, false);

        auto section = [&](const std::string &text) {
            auto label = makeLabel(text, 13.0, FontWeight::Semibold, Color::secondaryLabel(), 1);
            label->setFrame({x + 4.0, y, cardW - 8.0, 18.0});
            root->addSubview(label);
            y += 24.0;
        };

        // 能力卡
        y = appendCard(root, y, x, cardW, 16.0, [&](const auto &card, double &cy, double cw) {
            cy = 12.0;
            auto cap = [&](const std::string &title, const std::string &detail) {
                appendParagraph(card, cy, cw, title, 14.0, FontWeight::Semibold, Color::label(), 14.0, 2.0, 0.0);
                appendParagraph(card, cy, cw, detail, 12.0, FontWeight::Regular, Color::secondaryLabel(), 14.0, 0.0, 8.0);
            };
            cap("隐藏 WebView 浏览器通道", "真实 WebKit TLS / JS 指纹，主线程会话按 host 复用");
            cap("Turnstile 自动点击", "跨 frame 注入，合成指针/触摸/点击事件，最多 3 次尝试");
            cap("统一干净 UA", "按系统真实版本生成浏览器标识，不携带应用尾巴");
            cap("干净指纹与 12h 凭据", "Cookie + UA 按 host 保存 12 小时，过期自动失效");
            cy += 4.0;
        });

        // 站点过门（6 个）
        section("站点过门");
        const int hostCount = integer("gateHostCount");
        if (hostCount <= 0) {
            auto notice = makeLabel("正在读取过门状态…", 12.0, FontWeight::Regular, Color::secondaryLabel(), 1);
            notice->setFrame({x + 4.0, y, cardW - 8.0, 18.0});
            root->addSubview(notice);
            y += 26.0;
        }
        for (int i = 0; i < hostCount; ++i) {
            const auto e = gateHostAt(i);
            if (e.host.empty()) continue;
            y = appendCard(root, y, x, cardW, 10.0, [&, e](const auto &card, double &cy, double cw) {
                cy = 12.0;
                const Color stateColor = (e.skipAuto || e.valid) ? Color::systemGreen() : Color::systemOrange();
                auto title = makeLabel(e.title, 15.0, FontWeight::Semibold, Color::label(), 1);
                title->setFrame({14.0, cy, std::max(80.0, cw - 28.0 - 88.0), 20.0});
                card->contentView()->addSubview(title);
                auto state = makeLabel(e.statusLabel, 12.0, FontWeight::Medium, stateColor, 1);
                state->setTextAlignment(uiui::TextAlignment::Right);
                state->setFrame({cw - 14.0 - 84.0, cy + 2.0, 84.0, 16.0});
                card->contentView()->addSubview(state);
                cy += 22.0;
                appendParagraph(card, cy, cw, e.host, 11.0, FontWeight::Regular, Color::secondaryLabel(), 14.0, 0.0, 2.0);
                if (!e.detail.empty()) {
                    appendParagraph(card, cy, cw, e.detail, 11.0, FontWeight::Regular, Color::secondaryLabel(), 14.0, 0.0, 2.0);
                }
                if (!e.statusText.empty()) {
                    appendParagraph(card, cy, cw, e.statusText, 12.0, FontWeight::Regular, Color::secondaryLabel(), 14.0, 2.0, 8.0);
                }
                appendGateActions(card, cy, cw, e.host, e.canOpen, e.canClear, e.valid);
                cy += 12.0;
            });
        }

        // 刮削源目录（34 个，按 4 个分类）
        section("刮削源 · 共 " + std::to_string(integer("gateScrapeCount")) + " 个");
        const int scrapeCount = integer("gateScrapeCount");
        std::vector<std::pair<std::string, std::string>> categories;
        std::vector<GateScrapeEntry> scrapes;
        scrapes.reserve(static_cast<size_t>(std::max(0, scrapeCount)));
        for (int i = 0; i < scrapeCount; ++i) {
            auto e = gateScrapeAt(i);
            if (e.host.empty()) continue;
            bool seen = false;
            for (const auto &c : categories) if (c.first == e.category) { seen = true; break; }
            if (!seen) categories.emplace_back(e.category, e.categoryTitle);
            scrapes.push_back(std::move(e));
        }
        for (const auto &cat : categories) {
            int count = 0;
            for (const auto &e : scrapes) if (e.category == cat.first) ++count;
            auto header = makeLabel(cat.second + " · " + std::to_string(count) + " 个", 12.0, FontWeight::Semibold, Color::secondaryLabel(), 1);
            header->setFrame({x + 4.0, y + 4.0, cardW - 8.0, 18.0});
            root->addSubview(header);
            y += 28.0;
            for (const auto &e : scrapes) {
                if (e.category != cat.first) continue;
                y = appendCard(root, y, x, cardW, 8.0, [&, e](const auto &card, double &cy, double cw) {
                    cy = 10.0;
                    const Color stateColor = e.needsCredential
                        ? Color::systemPurple()
                        : ((e.valid || e.skipAuto) ? Color::systemGreen() : Color::systemOrange());
                    auto title = makeLabel(e.title, 14.5, FontWeight::Semibold, Color::label(), 1);
                    title->setFrame({14.0, cy, std::max(80.0, cw - 28.0 - 86.0), 20.0});
                    card->contentView()->addSubview(title);
                    auto state = makeLabel(e.statusLabel, 11.5, FontWeight::Medium, stateColor, 1);
                    state->setTextAlignment(uiui::TextAlignment::Right);
                    state->setFrame({cw - 14.0 - 82.0, cy + 2.0, 82.0, 16.0});
                    card->contentView()->addSubview(state);
                    cy += 20.0;
                    appendParagraph(card, cy, cw, e.baseUrl, 10.5, FontWeight::Regular, Color::secondaryLabel(), 14.0, 0.0, 2.0);
                    if (!e.detail.empty()) {
                        appendParagraph(card, cy, cw, e.detail, 11.0, FontWeight::Regular, Color::secondaryLabel(), 14.0, 0.0, 2.0);
                    }
                    if (!e.statusText.empty()) {
                        appendParagraph(card, cy, cw, e.statusText, 11.0, FontWeight::Regular, Color::secondaryLabel(), 14.0, 0.0, 4.0);
                    }
                    appendGateActions(card, cy, cw, e.host, e.canOpen, e.canClear, e.valid);
                    cy += 10.0;
                });
            }
        }

        // 清除全部站点凭据（先弹确认窗）
        auto clearAll = PillButton::make("清除全部站点凭据", true, 44.0);
        clearAll.setFrame({x, y, cardW, 44.0});
        addTap(clearAll.view, [this]() {
            openAlert({
                "清除全部过门凭据？",
                "所有站点将需要重新通过浏览器验证。",
                "取消",
                "清除",
                true,
                [this]() {
                    defer([this]() { send("gateClearAll"); });
                },
            });
        });
        root->addSubview(clearAll.view);
        y += 54.0;

        y += contentBottom(safe.bottom);
        return {root, y};
    }

    BuiltContent buildLocalMedia(double width, const uiui::EdgeInsets &safe) {
        auto root = std::make_shared<View>();
        root->setBackgroundColor(Color());
        const double x = mom::layout::margin();
        const double cardW = width - mom::layout::margin() * 2.0;
        double y = contentTop(safe.top, false);

        y = appendCard(root, y, x, cardW, 12.0, [&](const auto &card, double &cy, double cw) {
            appendRow(card, cy, cw, switchRow(
                IconName::LocalMedia, Color::systemBlue(), "启用本地媒体", "关闭后扫描任务不读取本地目录",
                flag("localMediaEnabled", true), [this](bool on) { sendFlag("localMediaEnabled", on); }
            ));
            appendRow(card, cy, cw, navRow(
                IconName::Folder, Color::systemOrange(), "扫描目录", "", str("localScanDirectoryText"),
                [this]() {
                    openScanDirectoryMenu(lastHeight * 0.45);
                }
            ));
            appendRow(card, cy, cw, plainRow(
                "已发现视频",
                str("scanCount") + " 个 · " + str("libraryBytesText", "0 B"),
                "", false
            ));
        });

        y = appendCard(root, y, x, cardW, 14.0, [&](const auto &card, double &cy, double cw) {
            const auto files = splitBy(str("scanFiles"), ';');
            if (files.empty()) {
                appendParagraph(
                    card, cy, cw,
                    "当前扫描目录中暂无视频文件。可把本地视频放入 mom/Downloads（或切换扫描目录）后点击「重新扫描」。",
                    12.0, FontWeight::Regular, Color::secondaryLabel(), 14.0, 14.0, 14.0
                );
            } else {
                std::string lines;
                for (size_t i = 0; i < files.size() && i < 8; ++i) {
                    if (!lines.empty()) lines += "\n";
                    lines += "• " + files[i];
                }
                if (files.size() > 8) lines += "\n… 共 " + std::to_string(files.size()) + " 个文件";
                appendParagraph(card, cy, cw, lines, 12.0, FontWeight::Regular, Color::label(), 14.0, 14.0, 14.0);
            }
        });

        auto scanPill = PillButton::make("重新扫描", false, 42.0);
        scanPill.setFrame({x, y, cardW, 42.0});
        addTap(scanPill.view, [this]() { send("taskScan"); });
        root->addSubview(scanPill.view);
        y += 50.0;

        auto importPill = PillButton::make("入库本地媒体", false, 42.0);
        importPill.setFrame({x, y, cardW, 42.0});
        addTap(importPill.view, [this]() { send("taskImport"); });
        root->addSubview(importPill.view);
        y += 52.0;

        auto statusLabel = makeLabel(str("taskStatus", "就绪"), 12.0, FontWeight::Regular, Color::secondaryLabel(), 0);
        statusLabel->setFrame({x + 2.0, y, cardW - 4.0, 36.0});
        root->addSubview(statusLabel);
        y += 44.0;
        y += contentBottom(safe.bottom);
        return {root, y};
    }

    // ---- 115 云下载保存目录（二级） ----

    BuiltContent buildOfflineDirectory(double width, const uiui::EdgeInsets &safe) {
        auto root = std::make_shared<View>();
        root->setBackgroundColor(Color());
        const double x = mom::layout::margin();
        const double cardW = width - mom::layout::margin() * 2.0;
        double y = contentTop(safe.top, false);

        const std::string current = str("offlineDirectoryText");
        const std::vector<std::pair<std::string, std::string>> options = {
            {"cloudDownloads", "mom/Downloads/云下载"},
            {"offlineCache", "mom/Downloads/离线缓存"},
            {"movies", "mom/Movies"},
        };
        y = appendCard(root, y, x, cardW, 12.0, [&](const auto &card, double &cy, double cw) {
            for (size_t i = 0; i < options.size(); ++i) {
                const auto &option = options[i];
                const bool selected = current == option.second;
                RowOptions row = navRow(
                    IconName::Folder, Color::systemOrange(), option.second,
                    selected ? "当前保存目录" : "点击设为保存目录", selected ? "✓" : "",
                    [this, wire = option.first]() { sendSet("offlineDirectory", wire); }, false
                );
                row.chevron = false;
                appendRow(card, cy, cw, row, i > 0);
            }
        });
        y = appendCard(root, y, x, cardW, 12.0, [&](const auto &card, double &cy, double cw) {
            appendParagraph(
                card, cy, cw,
                "仅影响后续 115 云下载的保存位置；已有文件不会移动。当前空壳版未接入 115 云端下载，目录选择仍会持久化并用于本地链路。",
                12.0, FontWeight::Regular, Color::secondaryLabel(), 14.0, 14.0, 14.0
            );
        });
        y += contentBottom(safe.bottom);
        return {root, y};
    }

    // ---- 刮削与元数据（二级，包含 switch / 菜单选择 / 双开关产物行 / 内存守卫） ----

    void appendArtifactRow(
        const std::shared_ptr<VisualEffectView> &card, double &y, double width,
        const std::string &title, const std::string &scrapeKey, bool scrapeOn,
        const std::string &uploadKey, bool uploadOn
    ) {
        appendDivider(card, y, width, 14.0);
        auto row = std::make_shared<View>();
        row->setBackgroundColor(Color());
        const double h = 54.0;
        auto titleLabel = makeLabel(title, 14.0, FontWeight::Medium, Color::label(), 1);
        titleLabel->setFrame({14.0, 0.0, std::max(60.0, width * 0.34), h});
        row->addSubview(titleLabel);

        auto scrapeLabel = makeLabel("刮削", 11.0, FontWeight::Regular, Color::secondaryLabel(), 1);
        auto uploadLabel = makeLabel("上传", 11.0, FontWeight::Regular, Color::secondaryLabel(), 1);
        auto scrapeSwitch = std::make_shared<Switch>();
        auto uploadSwitch = std::make_shared<Switch>();
        scrapeSwitch->setOnTintColor(Color::systemGreen());
        uploadSwitch->setOnTintColor(Color::systemGreen());
        scrapeSwitch->setOn(scrapeOn, false);
        uploadSwitch->setOn(uploadOn, false);
        const auto swSize = scrapeSwitch->sizeThatFits({120.0, h});
        const double swW = swSize.width > 0 ? swSize.width : 51.0;
        const double swH = swSize.height > 0 ? swSize.height : 31.0;
        const double uploadX = width - 14.0 - swW;
        const double uploadLabelW = 26.0;
        const double scrapeX = uploadX - uploadLabelW - 8.0 - swW;
        const double scrapeLabelX = scrapeX - uploadLabelW - 4.0;
        uploadLabel->setFrame({uploadX - uploadLabelW - 4.0, (h - 16.0) * 0.5, uploadLabelW, 16.0});
        uploadSwitch->setFrame({uploadX, (h - swH) * 0.5, swW, swH});
        scrapeLabel->setFrame({scrapeLabelX, (h - 16.0) * 0.5, uploadLabelW, 16.0});
        scrapeSwitch->setFrame({scrapeX, (h - swH) * 0.5, swW, swH});
        scrapeSwitch->addAction([this, key = scrapeKey](std::shared_ptr<uiui::Control> c) {
            auto sw = std::dynamic_pointer_cast<Switch>(c);
            if (sw) sendFlag(key, sw->isOn());
        }, uiui::ControlEvent::ValueChanged);
        uploadSwitch->addAction([this, key = uploadKey](std::shared_ptr<uiui::Control> c) {
            auto sw = std::dynamic_pointer_cast<Switch>(c);
            if (sw) sendFlag(key, sw->isOn());
        }, uiui::ControlEvent::ValueChanged);
        row->addSubview(scrapeLabel);
        row->addSubview(uploadLabel);
        row->addSubview(scrapeSwitch);
        row->addSubview(uploadSwitch);
        appendCustom(card, y, width, row, h);
    }

    BuiltContent buildScrape(double width, const uiui::EdgeInsets &safe) {
        auto root = std::make_shared<View>();
        root->setBackgroundColor(Color());
        const double x = mom::layout::margin();
        const double cardW = width - mom::layout::margin() * 2.0;
        double y = contentTop(safe.top, false);

        auto section = [&](const std::string &text) {
            auto label = makeLabel(text, 14.0, FontWeight::Semibold, Color::label(), 1);
            label->setFrame({x + 2.0, y, cardW - 4.0, 20.0});
            root->addSubview(label);
            y += 28.0;
        };

        section("来源");
        y = appendCard(root, y, x, cardW, 14.0, [&](const auto &card, double &cy, double cw) {
            auto sourceView = std::make_shared<View>();
            sourceView->setBackgroundColor(Color());
            auto label = makeLabel("扫描来源", 14.0, FontWeight::Semibold, Color::label(), 1);
            label->setFrame({14.0, 10.0, cw - 28.0, 20.0});
            sourceView->addSubview(label);
            auto seg = std::make_shared<SettingsSegmentedControl>();
            seg->setSegments({"全部", "仅本地", "仅 115"});
            const std::string source = str("scrapeSource", "all");
            seg->setSelectedSegmentIndex(source == "local" ? 1 : (source == "cloud115" ? 2 : 0), false);
            seg->setFrame({14.0, 36.0, cw - 28.0, 32.0});
            seg->setOnChange([this](size_t index) {
                static const char *values[3] = {"all", "local", "cloud115"};
                if (index < 3) sendSet("scrapeSource", values[index]);
            });
            sourceView->addSubview(seg);
            appendCustom(card, cy, cw, sourceView, 78.0);

            appendRow(card, cy, cw, navRow(
                IconName::Folder, Color::systemOrange(), "本地扫描目录", "", str("localScanDirectoryText"),
                [this]() {
                    MenuSpec spec;
                    spec.title = "本地扫描目录";
                    const std::string current = str("localScanDirectoryText");
                    spec.items = {
                        {"默认目录（mom/Downloads）", "set|localScanDirectory|default", current.find("默认目录") != std::string::npos, false},
                        {"媒体目录（mom/Media）", "set|localScanDirectory|media", current.find("媒体目录") != std::string::npos, false},
                        {"云下载目录（mom/Downloads/云下载）", "set|localScanDirectory|cloud", current.find("云下载目录") != std::string::npos, false},
                    };
                    openMenu(spec, lastHeight * 0.45);
                }
            ));
            appendRow(card, cy, cw, plainRow(
                "自定义刮削源", "留空 = 默认路线", str("scrapeCustomProviderLabel", "默认路线"), false
            ));
            appendRow(card, cy, cw, plainRow(
                "女优头像 URL 模板", "可选，用于拼接演员头像地址", str("scrapeAvatarTemplateLabel", "未设置"), false
            ));
            appendRow(card, cy, cw, switchRow(
                IconName::Sparkles, Color::systemPink(), "成人内容校验", "过滤掉不满足该配置的刮削结果",
                flag("scrapeAdultEnabled", false), [this](bool on) { sendFlag("scrapeAgeCheck", on); }
            ));
            appendParagraph(
                card, cy, cw,
                "作用：扫描来源控制这次扫描只走本地、只走 115 或两者都走；本地扫描目录留空时使用 App 默认目录；自定义刮削源 Base URL 用于覆盖在线刮削入口；女优头像模板用于拼接演员头像地址；成人内容校验会过滤掉不满足该配置的刮削结果。",
                12.0, FontWeight::Regular, Color::secondaryLabel(), 14.0, 8.0, 14.0
            );
        });

        section("规则");
        y = appendCard(root, y, x, cardW, 14.0, [&](const auto &card, double &cy, double cw) {
            auto addChoice = [&](IconName icon, Color tone, const std::string &title, const std::string &value,
                                 std::vector<std::tuple<std::string, std::string, bool>> choices) {
                MenuSpec spec;
                for (auto &choice : choices) {
                    spec.items.push_back({std::get<0>(choice), std::get<1>(choice), std::get<2>(choice), false});
                }
                appendRow(card, cy, cw, navRow(
                    icon, tone, title, "", value,
                    [this, spec = std::move(spec)]() { openMenu(spec, lastHeight * 0.45); }
                ));
            };
            const int maxConcurrent = integer("scrapeMaxConcurrent", 1);
            const int pageSize = integer("scrapePageSize", 200);
            const int qpsTenths = integer("scrapeQpsTenths", 20);
            const int qpm = integer("scrapeQpm", 120);
            const int depth = integer("scrapeMaxScanDepth", 8);
            const int timeout = integer("scrapeRequestTimeout", 20);

            addChoice(IconName::Tray, Color::systemBlue(), "刮削并发上限", std::to_string(maxConcurrent), {
                {"1 路", "set|scrapeMaxConcurrent|1", maxConcurrent == 1},
                {"2 路", "set|scrapeMaxConcurrent|2", maxConcurrent == 2},
            });
            std::vector<std::tuple<std::string, std::string, bool>> pageChoices;
            for (int v : {20, 50, 100, 200, 500, 1000}) {
                pageChoices.emplace_back(std::to_string(v) + " 条", "set|scrapePageSize|" + std::to_string(v), pageSize == v);
            }
            addChoice(IconName::DocText, Color::systemTeal(), "每页条数", std::to_string(pageSize) + " 条", pageChoices);

            struct QpsOpt { const char *label; int tenths; };
            std::vector<std::tuple<std::string, std::string, bool>> qpsChoices;
            for (auto opt : {QpsOpt{"0.5/s", 5}, QpsOpt{"1.0/s", 10}, QpsOpt{"2.0/s", 20}, QpsOpt{"5.0/s", 50}, QpsOpt{"10.0/s", 100}}) {
                qpsChoices.emplace_back(opt.label, "set|scrapeQpsTenths|" + std::to_string(opt.tenths), qpsTenths == opt.tenths);
            }
            addChoice(IconName::Speedometer, Color::systemOrange(), "每秒请求上限 QPS", str("scrapeQpsLabel", "2.0"), qpsChoices);

            std::vector<std::tuple<std::string, std::string, bool>> qpmChoices;
            for (int v : {60, 120, 300, 600}) {
                qpmChoices.emplace_back(std::to_string(v) + "/分钟", "set|scrapeQpm|" + std::to_string(v), qpm == v);
            }
            addChoice(IconName::Timer, Color::systemPurple(), "每分钟请求上限 QPM", std::to_string(qpm), qpmChoices);

            std::vector<std::tuple<std::string, std::string, bool>> depthChoices;
            for (int v : {4, 8, 12, 16}) {
                depthChoices.emplace_back(std::to_string(v) + " 层", "set|scrapeMaxScanDepth|" + std::to_string(v), depth == v);
            }
            addChoice(IconName::Folder, Color::systemIndigo(), "最大扫描深度", std::to_string(depth), depthChoices);

            std::vector<std::tuple<std::string, std::string, bool>> timeoutChoices;
            for (int v : {5, 10, 15, 20, 30, 60, 120}) {
                timeoutChoices.emplace_back(std::to_string(v) + " 秒", "set|scrapeRequestTimeout|" + std::to_string(v), timeout == v);
            }
            addChoice(IconName::Timer, Color::systemRed(), "请求超时", std::to_string(timeout) + " 秒", timeoutChoices);

            appendRow(card, cy, cw, switchRow(
                IconName::DocText, Color::systemBlue(), "优先读取已有 NFO", "", flag("scrapeExtractNfo", true),
                [this](bool on) { sendFlag("scrapeExtractNfo", on); }
            ));
            appendRow(card, cy, cw, switchRow(
                IconName::Archive, Color::systemGreen(), "保留已有产物", "", flag("scrapeKeepExisting", true),
                [this](bool on) { sendFlag("scrapeKeepExisting", on); }
            ));
            appendRow(card, cy, cw, switchRow(
                IconName::Folder, Color::systemOrange(), "按番号建文件夹", "", flag("scrapeOrganizeFolder", true),
                [this](bool on) { sendFlag("scrapeOrganizeFolder", on); }
            ));
        });

        section("产物");
        y = appendCard(root, y, x, cardW, 14.0, [&](const auto &card, double &cy, double cw) {
            appendArtifactRow(card, cy, cw, "NFO", "scrapeNfo", flag("scrapeNfo", true), "uploadNfo", flag("uploadNfo", false));
            appendArtifactRow(card, cy, cw, "封面", "scrapePoster", flag("scrapePoster", true), "uploadPoster", flag("uploadPoster", false));
            appendArtifactRow(card, cy, cw, "剧照", "scrapeStill", flag("scrapeStill", true), "uploadStill", flag("uploadStill", false));
            appendArtifactRow(card, cy, cw, "中文字幕", "scrapeSubtitle", flag("scrapeSubtitle", true), "uploadSubtitle", flag("uploadSubtitle", false));
            appendRow(card, cy, cw, switchRow(
                IconName::Export, Color::systemIndigo(), "刮削完成后自动上传产物到 115", "",
                flag("autoUploadArtifacts", false), [this](bool on) { sendFlag("autoUploadArtifacts", on); }
            ));
            const int uploadConcurrent = integer("maxUploadConcurrent", 2);
            MenuSpec uploadSpec;
            for (int v = 1; v <= 6; ++v) {
                uploadSpec.items.push_back({std::to_string(v) + " 路", "set|maxUploadConcurrent|" + std::to_string(v), uploadConcurrent == v, false});
            }
            appendRow(card, cy, cw, navRow(
                IconName::Update, Color::systemBlue(), "上传并发上限", "", std::to_string(uploadConcurrent) + " 路",
                [this, uploadSpec]() { openMenu(uploadSpec, lastHeight * 0.45); }
            ));
            appendRow(card, cy, cw, switchRow(
                IconName::Sync, Color::systemTeal(), "自动续传待上传任务", "", flag("autoResumeUploads", true),
                [this](bool on) { sendFlag("autoResumeUploads", on); }
            ));
        });

        section("内存守卫与看门狗");
        y = appendCard(root, y, x, cardW, 14.0, [&](const auto &card, double &cy, double cw) {
            appendParagraph(
                card, cy, cw,
                "内存守卫：每 2 秒采样可用内存与进程占用。可用 <256MB 进入警戒；<64MB 或进程 >65% 强制降级，刮削/上传降为 1 路并压缩剧照长边；连续 3 次采样可用 >320MB、进程 <55%，且持续 30 秒才解除降级。",
                12.0, FontWeight::Regular, Color::secondaryLabel(), 14.0, 14.0, 4.0
            );
            appendParagraph(
                card, cy, cw,
                "主线程看门狗：主线程每 0.5 秒打一次点，超过 2.5 秒无响应就写 app.log；阻塞期间每 3 秒记录一次，恢复时记录总卡死秒数。只观测，不参与业务同步。",
                12.0, FontWeight::Regular, Color::secondaryLabel(), 14.0, 4.0, 8.0
            );
            appendDivider(card, cy, cw, 14.0);
            appendParagraph(
                card, cy, cw,
                "当前可用 " + std::to_string(integer("memoryAvailableMB")) + "MB / 总 " +
                    std::to_string(integer("memoryTotalMB")) + "MB · 进程 " + std::to_string(integer("memoryProcessMB")) + "MB\n" +
                    "当前刮削并发 " + std::to_string(integer("memoryConcurrency", 1)) + " · 上传并发 " +
                    std::to_string(integer("memoryUploadConcurrency", 1)) + " · 剧照长边 " +
                    std::to_string(integer("memoryStillMaxEdge", 1280)) + "px\n" +
                    "判定：" + str("memoryReason", "内存充足") + " · 看门狗累计超时 " +
                    std::to_string(integer("watchdogTimeouts", 0)) + " 次",
                12.0, FontWeight::Regular, Color::secondaryLabel(), 14.0, 10.0, 14.0
            );
        });
        y += contentBottom(safe.bottom);
        return {root, y};
    }

    // ---- 缓存管理（二级） ----

    BuiltContent buildCache(double width, const uiui::EdgeInsets &safe) {
        auto root = std::make_shared<View>();
        root->setBackgroundColor(Color());
        const double x = mom::layout::margin();
        const double cardW = width - mom::layout::margin() * 2.0;
        double y = contentTop(safe.top, false);

        y = appendCard(root, y, x, cardW, 14.0, [&](const auto &card, double &cy, double cw) {
            auto hero = std::make_shared<View>();
            hero->setBackgroundColor(Color());
            auto big = makeLabel(str("cacheTotalText", "0 B"), 30.0, FontWeight::Bold, Color::label(), 1);
            big->setFrame({14.0, 16.0, cw - 28.0, 38.0});
            hero->addSubview(big);
            auto sub = makeLabel("缓存占用 · " + std::to_string(integer("cacheFileCount")) + " 个文件", 12.0, FontWeight::Regular, Color::secondaryLabel(), 1);
            sub->setFrame({14.0, 58.0, cw - 28.0, 18.0});
            hero->addSubview(sub);
            appendCustom(card, cy, cw, hero, 88.0);
            appendRow(card, cy, cw, navRow(IconName::Photo, Color::systemPink(), "图片缓存", "", str("cacheImageText", "0 B"), {}, false));
            appendRow(card, cy, cw, navRow(IconName::Video, Color::systemPurple(), "视频缓存", "", str("cacheVideoText", "0 B"), {}, false));
            appendRow(card, cy, cw, navRow(IconName::DocText, Color::systemGray(), "日志与其他", "", str("cacheOtherText", "0 B"), {}, false));
        });

        appendPill(root, y, x, cardW, "刷新缓存统计", [this]() { send("cacheRefresh"); });
        appendPill(root, y, x, cardW, "清理全部缓存", [this]() {
            openAlert({
                "清理全部缓存", "将删除缓存目录中的全部文件（图片、视频与临时文件），不影响设置与媒体库。",
                "取消", "清理", true, [this]() { send("cacheClear"); }
            });
        }, true);

        y = appendCard(root, y, x, cardW, 0.0, [&](const auto &card, double &cy, double cw) {
            appendParagraph(
                card, cy, cw,
                "缓存包含封面/缩略图等图片、视频临时分片与日志以外的临时文件。清理后下次浏览会重新生成。",
                12.0, FontWeight::Regular, Color::secondaryLabel(), 14.0, 14.0, 14.0
            );
        });
        y += contentBottom(safe.bottom);
        return {root, y};
    }

    // ---- 诊断日志（二级） ----

    BuiltContent buildDiagnostics(double width, const uiui::EdgeInsets &safe) {
        auto root = std::make_shared<View>();
        root->setBackgroundColor(Color());
        const double x = mom::layout::margin();
        const double cardW = width - mom::layout::margin() * 2.0;
        double y = contentTop(safe.top, false);

        y = appendCard(root, y, x, cardW, 14.0, [&](const auto &card, double &cy, double cw) {
            appendRow(card, cy, cw, navRow(
                IconName::DocText, Color::systemBlue(), "运行日志", "mom/Logs/app.log",
                std::to_string(integer("logsCount")) + " 个", {}, false
            ));
            appendRow(card, cy, cw, navRow(
                IconName::Info, Color::systemRed(), "崩溃记录", "mom/Crashes/crash-*.log",
                std::to_string(integer("crashesCount")) + " 个", {}, false
            ));
            appendParagraph(
                card, cy, cw,
                "诊断目录：" + str("diagnosticsDir", "—") + "\n最近导出：" +
                    (str("diagnosticsExportPath").empty()
                         ? std::string("尚未导出")
                         : (str("diagnosticsExportTime", "") + "\n" + str("diagnosticsExportPath"))),
                12.0, FontWeight::Regular, Color::secondaryLabel(), 14.0, 8.0, 14.0
            );
        });

        appendPill(root, y, x, cardW, "刷新日志列表", [this]() { send("diagnosticsRefresh"); });
        appendPill(root, y, x, cardW, "导出诊断日志 ZIP", [this]() { send("diagnosticsExport"); });

        y = appendCard(root, y, x, cardW, 0.0, [&](const auto &card, double &cy, double cw) {
            appendParagraph(
                card, cy, cw,
                "把 app.log、全部运行日志与崩溃记录、设备与版本摘要打包为 ZIP，保存到 mom/Exports/ 目录。",
                12.0, FontWeight::Regular, Color::secondaryLabel(), 14.0, 14.0, 14.0
            );
        });
        y += contentBottom(safe.bottom);
        return {root, y};
    }

    // ================================================================================
    // Sheet 内容构建
    // ================================================================================

    BuiltContent buildSheet(SheetKind kind, double width) {
        switch (kind) {
            case SheetKind::TaskCenter: return buildTaskCenter(width);
            case SheetKind::Playback: return buildPlayback(width);
            case SheetKind::Backup: return buildBackup(width);
            case SheetKind::AppIcon: return buildAppIcon(width);
            case SheetKind::LibraryStats: return buildLibraryStats(width);
            case SheetKind::Traffic: return buildTraffic(width);
            case SheetKind::Credentials: return buildCredentials(width);
            case SheetKind::Update: return buildUpdate(width);
            default: break;
        }
        auto empty = std::make_shared<View>();
        return {empty, 10.0};
    }

    std::string sheetTitleFor(SheetKind kind) const {
        switch (kind) {
            case SheetKind::TaskCenter: return "媒体任务";
            case SheetKind::Playback: return "播放";
            case SheetKind::Backup: return "账本备份";
            case SheetKind::AppIcon: return "图标";
            case SheetKind::LibraryStats: return "媒体库统计";
            case SheetKind::Traffic: return "扫描流量";
            case SheetKind::Credentials: return "115 登录凭证";
            case SheetKind::Update: return "检查更新";
            default: return "";
        }
    }

    // ---- 媒体任务 Sheet（含 5 个三级子页：未刮削 / 识图记录 / 媒体库 / 下载与磁力 / 影片去重 + STRM） ----

    BuiltContent buildTaskCenter(double width) {
        auto root = std::make_shared<View>();
        root->setBackgroundColor(Color());
        const double x = kSheetMargin;
        const double cardW = width - kSheetMargin * 2.0;
        double y = 8.0;

        if (taskSubpage != 0) {
            auto back = PillButton::make("‹ 返回媒体任务", false, 34.0);
            const double backW = std::min(cardW, back.textWidth() + 32.0);
            back.setFrame({x, y, backW, 34.0});
            addTap(back.view, [this]() {
                defer([this]() { taskSubpage = 0; rebuildSheet(false, 0.0); });
            });
            root->addSubview(back.view);
            y += 44.0;
            switch (taskSubpage) {
                case 1: {
                    if (integer("unscrapedCount") > 0) {
                        y = appendCard(root, y, x, cardW, 14.0, [&](const auto &card, double &cy, double cw) {
                            appendParagraph(card, cy, cw,
                                "有 " + std::to_string(integer("unscrapedCount")) + " 条未刮削条目待处理。点击下方「开始刮削」整理元数据。",
                                13.0, FontWeight::Regular, Color::secondaryLabel(), 14.0, 14.0, 14.0);
                        });
                        appendPill(root, y, x, cardW, "开始刮削", [this]() { send("taskScrape"); });
                    } else {
                        y = appendEmptyCard(root, y, x, cardW, IconName::Tray, "暂无未刮削条目",
                            "完成扫描与入库后，未匹配到元数据的条目会出现在这里。");
                    }
                    break;
                }
                case 2: {
                    y = appendEmptyCard(root, y, x, cardW, IconName::Viewfinder, "暂无识图记录",
                        "在快闪页点击识图按钮后，识别出的作品信息会汇总到这里。");
                    break;
                }
                case 3: {
                    y = appendCard(root, y, x, cardW, 14.0, [&](const auto &card, double &cy, double cw) {
                        appendRow(card, cy, cw, plainRow("作品总数", "", std::to_string(integer("libraryCount")) + " 部", false));
                        appendRow(card, cy, cw, plainRow("未刮削", "", std::to_string(integer("unscrapedCount")) + " 条", false));
                        appendRow(card, cy, cw, plainRow("已入库", "", std::to_string(integer("importedCount")) + " 条", false));
                        appendRow(card, cy, cw, plainRow("视频源", "", std::to_string(integer("scanCount")) + " 个", false));
                        appendRow(card, cy, cw, plainRow("本地占用", "", str("libraryBytesText", "0 B"), false));
                    });
                    appendPill(root, y, x, cardW, "刷新统计", [this]() { send("statsRefresh"); });
                    y = appendCard(root, y, x, cardW, 0.0, [&](const auto &card, double &cy, double cw) {
                        appendParagraph(card, cy, cw, "媒体库统计来自本机扫描结果；空壳版只统计本地媒体，云端媒体库未接入。",
                            12.0, FontWeight::Regular, Color::secondaryLabel(), 14.0, 14.0, 14.0);
                    });
                    break;
                }
                case 4: {
                    auto tabView = std::make_shared<View>();
                    tabView->setBackgroundColor(Color());
                    auto seg = std::make_shared<SettingsSegmentedControl>();
                    seg->setSegments({"导出中心", "本机下载", "115 云下载"});
                    seg->setSelectedSegmentIndex(static_cast<size_t>(std::clamp(downloadsTab, 0, 2)), false);
                    seg->setFrame({0.0, 0.0, cardW, 34.0});
                    seg->setOnChange([this](size_t index) {
                        const int tab = static_cast<int>(index);
                        defer([this, tab]() {
                            downloadsTab = tab;
                            rebuildSheet(false, 0.0);
                        });
                    });
                    tabView->addSubview(seg);
                    tabView->setFrame({x, y, cardW, 34.0});
                    root->addSubview(tabView);
                    y += 44.0;
                    if (downloadsTab == 0) {
                        y = appendEmptyCard(root, y, x, cardW, IconName::Export, "暂无导出任务", "导出中心会显示媒体导出与转存进度。");
                    } else if (downloadsTab == 1) {
                        const auto files = splitBy(str("localDownloads"), ';');
                        if (files.empty()) {
                            y = appendEmptyCard(root, y, x, cardW, IconName::Download, "本机下载目录为空",
                                "mom/Downloads 中尚未发现已下载文件。");
                        } else {
                            y = appendCard(root, y, x, cardW, 12.0, [&](const auto &card, double &cy, double cw) {
                                std::string lines;
                                for (const auto &name : files) {
                                    if (!lines.empty()) lines += "\n";
                                    lines += "• " + name;
                                }
                                appendParagraph(card, cy, cw, lines, 12.0, FontWeight::Regular, Color::label(), 14.0, 14.0, 14.0);
                            });
                        }
                    } else {
                        y = appendEmptyCard(root, y, x, cardW, IconName::CloudDownload, "尚未登录 115 网盘",
                            "登录 115 后即可读取云下载任务与失败原因；当前空壳版未接入 115 登录链路。");
                    }
                    break;
                }
                case 5: {
                    y = appendCard(root, y, x, cardW, 14.0, [&](const auto &card, double &cy, double cw) {
                        appendRow(card, cy, cw, plainRow("已生成 STRM", "", std::to_string(integer("strmCount")) + " 个", false));
                        appendParagraph(card, cy, cw, "STRM 文件保存在 mom/STRM 目录，每个本地视频对应一个 .strm 文件，内容为本地绝对路径。",
                            12.0, FontWeight::Regular, Color::secondaryLabel(), 14.0, 8.0, 14.0);
                    });
                    appendPill(root, y, x, cardW, "生成 STRM 索引", [this]() { send("taskStrm"); });
                    break;
                }
                case 6: {
                    y = appendEmptyCard(root, y, x, cardW, IconName::Duplicate, "暂无可去重影片",
                        "仅本地媒体可用；重复识别需要更多本地条目。云端去重不在空壳版范围内。");
                    break;
                }
                default: break;
            }
            y += 24.0;
            return {root, y};
        }

        // 任务面板主页
        y = appendCard(root, y, x, cardW, 12.0, [&](const auto &card, double &cy, double cw) {
            appendParagraph(
                card, cy, cw,
                (flag("taskBusy") ? "执行中 · " : "状态 · ") + str("taskStatus", "就绪"),
                12.0, FontWeight::Semibold, flag("taskBusy") ? Color::systemBlue() : Color::secondaryLabel(),
                14.0, 14.0, 14.0
            );
        });

        y = appendCard(root, y, x, cardW, 12.0, [&](const auto &card, double &cy, double cw) {
            const int scanCount = integer("scanCount");
            const int inbox = integer("inboxCount");
            const int library = integer("libraryCount");
            const int unscraped = integer("unscrapedCount");
            const int syncCount = integer("syncCount");
            const int strm = integer("strmCount");

            appendCustom(card, cy, cw, makeTaskRow(
                cw, IconName::Folder, Color::systemBlue(), "扫描与入库",
                inbox > 0
                    ? ("扫描暂存 " + std::to_string(inbox) + " 条待入库 · " + std::to_string(scanCount) + " 条已扫描")
                    : ("未刮削 " + std::to_string(unscraped) + " 条 · 已入库 " + std::to_string(library) + " 条 · 点击扫描或入库"),
                "扫描", "入库", [this]() { send("taskScan"); }, [this]() { send("taskImport"); }
            ), 76.0);
            appendDivider(card, cy, cw, 14.0);
            appendCustom(card, cy, cw, makeTaskRow(
                cw, IconName::Sparkles, Color::systemPurple(), "刮削与同步",
                "待刮削 " + std::to_string(unscraped) + " 条 · 已刮削 " + std::to_string(integer("scrapeCount")) + " 条 · 已同步 " + std::to_string(syncCount) + " 条",
                "刮削", "同步", [this]() { send("taskScrape"); }, [this]() { send("taskSync"); }
            ), 76.0);
            appendDivider(card, cy, cw, 14.0);
            appendCustom(card, cy, cw, makeTaskRow(
                cw, IconName::DocText, Color::systemGreen(), "STRM 索引",
                std::to_string(strm) + " 个 STRM 条目 · 点击查看",
                "生成", "查看", [this]() { send("taskStrm"); },
                [this]() { defer([this]() { taskSubpage = 5; rebuildSheet(false, 0.0); }); }
            ), 76.0);
        });

        y = appendCard(root, y, x, cardW, 12.0, [&](const auto &card, double &cy, double cw) {
            appendRow(card, cy, cw, navRow(
                IconName::Unscraped, Color::systemOrange(), "未刮削条目", "", std::to_string(integer("unscrapedCount")),
                [this]() { taskSubpage = 1; rebuildSheet(false, 0.0); }
            ));
            appendRow(card, cy, cw, navRow(
                IconName::Recognition, Color::systemPink(), "识图记录", "", std::to_string(integer("recognitionCount")),
                [this]() { taskSubpage = 2; rebuildSheet(false, 0.0); }
            ));
            appendRow(card, cy, cw, navRow(
                IconName::Chart, Color::systemGreen(), "媒体库统计", "", std::to_string(integer("libraryCount")) + " 部",
                [this]() { taskSubpage = 3; rebuildSheet(false, 0.0); }
            ));
            appendRow(card, cy, cw, navRow(
                IconName::Download, Color::systemBlue(), "下载与磁力", "", std::to_string(integer("downloadTaskCount")) + " 个任务",
                [this]() { taskSubpage = 4; rebuildSheet(false, 0.0); }
            ));
            appendRow(card, cy, cw, navRow(
                IconName::Duplicate, Color::systemTeal(), "影片去重", "", std::to_string(integer("duplicateGroups")) + " 组",
                [this]() { taskSubpage = 6; rebuildSheet(false, 0.0); }
            ));
        });

        y = appendCard(root, y, x, cardW, 0.0, [&](const auto &card, double &cy, double cw) {
            appendParagraph(
                card, cy, cw,
                "扫描任务会遍历当前本地扫描目录；入库把扫描结果写入本地媒体库；刮削与同步按「刮削与元数据」配置执行。云端 115 链路未接入，当前只处理本地媒体。",
                12.0, FontWeight::Regular, Color::secondaryLabel(), 14.0, 14.0, 14.0
            );
        });
        y += 24.0;
        return {root, y};
    }

    std::shared_ptr<View> makeTaskRow(
        double width, IconName icon, Color tone, const std::string &title, const std::string &subtitle,
        const std::string &leftTitle, const std::string &rightTitle,
        std::function<void()> leftAction, std::function<void()> rightAction
    ) {
        auto row = std::make_shared<View>();
        row->setBackgroundColor(Color());
        const double h = 76.0;
        auto tile = std::make_shared<View>();
        tile->setBackgroundColor(tone.withAlphaComponent(0.16f));
        tile->layer()->setCornerRadius(8.0);
        tile->layer()->setCornerCurve(ipr::CornerCurve::Continuous);
        tile->setClipsToBounds(true);
        tile->setFrame({14.0, (h - 30.0) * 0.5, 30.0, 30.0});
        auto glyph = makeIconView(icon, 17.0, tone);
        glyph->setFrame({6.5, 6.5, 17.0, 17.0});
        tile->addSubview(glyph);
        row->addSubview(tile);

        auto left = PillButton::make(leftTitle, false, 30.0);
        const double leftW = std::max(48.0, left.textWidth() + 22.0);
        auto right = PillButton::make(rightTitle, false, 30.0);
        const double rightW = std::max(48.0, right.textWidth() + 22.0);
        const double rightX = width - 12.0 - rightW;
        const double leftX = rightX - 6.0 - leftW;
        left.setFrame({leftX, (h - 30.0) * 0.5, leftW, 30.0});
        right.setFrame({rightX, (h - 30.0) * 0.5, rightW, 30.0});
        addTap(left.view, [this, leftAction]() { if (leftAction) leftAction(); });
        addTap(right.view, [this, rightAction]() { if (rightAction) rightAction(); });
        row->addSubview(left.view);
        row->addSubview(right.view);

        const double textX = 14.0 + 30.0 + 10.0;
        const double textW = std::max(40.0, leftX - 8.0 - textX);
        auto titleLabel = makeLabel(title, 14.0, FontWeight::Semibold, Color::label(), 1);
        titleLabel->setFrame({textX, 13.0, textW, 20.0});
        row->addSubview(titleLabel);
        auto subtitleLabel = makeLabel(subtitle, 11.0, FontWeight::Regular, Color::secondaryLabel(), 1);
        subtitleLabel->setFrame({textX, 36.0, textW, 16.0});
        row->addSubview(subtitleLabel);
        // 让整行在历史状态变化时保持可读；此处不绑定整行点击，避免与两个动作胶囊冲突。
        row->setFrame({0.0, 0.0, width, h});
        return row;
    }

    double appendEmptyCard(
        const std::shared_ptr<View> &root, double y, double x, double width,
        IconName icon, const std::string &title, const std::string &message
    ) {
        double outY = appendCard(root, y, x, width, 12.0, [&](const auto &card, double &cy, double cw) {
            auto box = std::make_shared<View>();
            box->setBackgroundColor(Color());
            const double h = 148.0;
            auto tile = std::make_shared<View>();
            tile->setBackgroundColor(Color::tertiarySystemFill());
            tile->layer()->setCornerRadius(24.0);
            tile->layer()->setCornerCurve(ipr::CornerCurve::Continuous);
            tile->setClipsToBounds(true);
            tile->setFrame({(cw - 48.0) * 0.5, 22.0, 48.0, 48.0});
            auto glyph = makeIconView(icon, 24.0, Color::secondaryLabel());
            glyph->setFrame({12.0, 12.0, 24.0, 24.0});
            tile->addSubview(glyph);
            box->addSubview(tile);
            auto titleLabel = makeLabel(title, 16.0, FontWeight::Semibold, Color::label(), 1);
            titleLabel->setTextAlignment(uiui::TextAlignment::Center);
            titleLabel->setFrame({14.0, 80.0, cw - 28.0, 22.0});
            box->addSubview(titleLabel);
            auto msg = makeLabel(message, 12.0, FontWeight::Regular, Color::secondaryLabel(), 0);
            msg->setTextAlignment(uiui::TextAlignment::Center);
            const double mh = std::max(16.0, msg->sizeThatFits({cw - 36.0, 500.0}).height);
            msg->setFrame({18.0, 106.0, cw - 36.0, std::min(56.0, mh)});
            box->addSubview(msg);
            appendCustom(card, cy, cw, box, h + std::max(0.0, std::min(56.0, mh) - 20.0));
        });
        return outY;
    }

    // ---- 播放设置 Sheet（8 行：菜单选择 + 剧场模式 switch） ----

    BuiltContent buildPlayback(double width) {
        auto root = std::make_shared<View>();
        root->setBackgroundColor(Color());
        const double x = kSheetMargin;
        const double cardW = width - kSheetMargin * 2.0;
        double y = 8.0;

        auto section = makeLabel("WM 播放器", 12.0, FontWeight::Semibold, Color::secondaryLabel(), 1);
        section->setFrame({x + 4.0, y, cardW - 8.0, 16.0});
        root->addSubview(section);
        y += 22.0;

        auto addChoice = [&](IconName icon, Color tone, const std::string &title, const std::string &value,
                             MenuSpec spec) {
            y = appendCard(root, y, x, cardW, 8.0, [&](const auto &card, double &cy, double cw) {
                appendRow(card, cy, cw, navRow(
                    icon, tone, title, "", value,
                    [this, spec]() { openMenu(spec, lastHeight * 0.45); }
                ), false);
            });
        };

        const std::string kernel = str("playbackKernel", "system");
        MenuSpec kernelSpec;
        struct KernelOpt { const char *label; const char *value; };
        for (auto opt : {KernelOpt{"系统播放器（MediaPlayer）", "system"},
                         KernelOpt{"ExoPlayer（Media3 1.11.1）", "exo"},
                         KernelOpt{"MPV（WeBox libmpv）", "mpv"}}) {
            kernelSpec.items.push_back({opt.label, std::string("set|playbackKernel|") + opt.value, kernel == opt.value, false});
        }
        addChoice(IconName::Video, Color::systemBlue(), "播放内核", str("playbackKernelLabel", "系统播放器"), kernelSpec);

        const std::string hwdec = str("playbackMpvHwdec", "copy");
        MenuSpec hwdecSpec;
        struct HwdecOpt { const char *label; const char *value; };
        for (auto opt : {HwdecOpt{"硬解副本（兼容优先）", "copy"},
                         HwdecOpt{"硬解零拷贝（优先直通）", "zero"},
                         HwdecOpt{"软件解码（FFmpeg）", "off"}}) {
            hwdecSpec.items.push_back({opt.label, std::string("set|playbackMpvHwdec|") + opt.value, hwdec == opt.value, false});
        }
        addChoice(IconName::Bolt, Color::systemOrange(), "MPV 硬件解码", str("playbackMpvHwdecLabel", "硬解副本"), hwdecSpec);

        const int seek = integer("playbackSeek", 90);
        MenuSpec seekSpec;
        for (int v : {60, 90, 120}) {
            seekSpec.items.push_back({std::to_string(v) + " 秒", "set|playbackSeek|" + std::to_string(v), seek == v, false});
        }
        addChoice(IconName::ArrowLeftRight, Color::systemBlue(), "横滑一屏秒数", str("playbackSeekLabel", "90 秒"), seekSpec);

        const int pip = integer("playbackPip", 0);
        MenuSpec pipSpec;
        const char *pipLabels[3] = {"关", "开 · 顶栏按钮", "自动 · 退后台缩小"};
        for (int v = 0; v < 3; ++v) {
            pipSpec.items.push_back({pipLabels[v], "set|playbackPip|" + std::to_string(v), pip == v, false});
        }
        addChoice(IconName::Pip, Color::systemTeal(), "画中画", str("playbackPipLabel", "关"), pipSpec);

        const int after = integer("playbackAfter", 0);
        MenuSpec afterSpec;
        const char *afterLabels[5] = {"停下", "循环播放", "播下一集", "播列表下一条", "自动返回"};
        for (int v = 0; v < 5; ++v) {
            afterSpec.items.push_back({afterLabels[v], "set|playbackAfter|" + std::to_string(v), after == v, false});
        }
        addChoice(IconName::ForwardEnd, Color::systemIndigo(), "播完之后", str("playbackAfterLabel", "停下"), afterSpec);

        const double hold = number("playbackHoldSpeed", 2.0);
        MenuSpec holdSpec;
        struct HoldOpt { const char *label; const char *value; double v; };
        for (auto opt : {HoldOpt{"关", "0.0", 0.0}, HoldOpt{"1.5×", "1.5", 1.5}, HoldOpt{"2×", "2.0", 2.0}, HoldOpt{"3×", "3.0", 3.0}}) {
            holdSpec.items.push_back({opt.label, std::string("set|playbackHoldSpeed|") + opt.value, std::abs(hold - opt.v) < 0.01, false});
        }
        addChoice(IconName::Speedometer, Color::systemOrange(), "长按倍速", str("playbackHoldSpeedLabel", "2×"), holdSpec);

        const int idleHide = integer("playbackIdleHide", 3);
        MenuSpec idleSpec;
        for (int v : {3, 5, 10}) {
            idleSpec.items.push_back({std::to_string(v) + " 秒", "set|playbackIdleHide|" + std::to_string(v), idleHide == v, false});
        }
        addChoice(IconName::Timer, Color::systemPurple(), "自动隐藏播放控件", str("playbackIdleHideLabel", "3 秒"), idleSpec);

        const int cap = integer("playbackQualityCap", 0);
        MenuSpec capSpec;
        const char *capLabels[5] = {"自动（不限制）", "最高 1080p", "最高 720p", "最高 480p", "省流 360p"};
        for (int v = 0; v < 5; ++v) {
            capSpec.items.push_back({capLabels[v], "set|playbackQualityCap|" + std::to_string(v), cap == v, false});
        }
        addChoice(IconName::Tv, Color::systemGreen(), "画质上限", str("playbackQualityCapLabel", "自动（不限制）"), capSpec);

        const int goal = integer("playbackQualityGoal", 1080);
        MenuSpec goalSpec;
        struct GoalOpt { const char *label; int value; };
        for (auto opt : {GoalOpt{"标清 480p", 480}, GoalOpt{"高清 720p", 720}, GoalOpt{"全高清 1080p", 1080}, GoalOpt{"4K 2160p", 2160}}) {
            goalSpec.items.push_back({opt.label, "set|playbackQualityGoal|" + std::to_string(opt.value), goal == opt.value, false});
        }
        addChoice(IconName::Scope, Color::systemPink(), "画质目标", str("playbackQualityGoalLabel", "全高清 1080p"), goalSpec);

        y = appendCard(root, y, x, cardW, 12.0, [&](const auto &card, double &cy, double cw) {
            appendRow(card, cy, cw, switchRow(
                IconName::Theater, Color::systemPurple(), "剧场模式",
                flag("playbackTheater", false) ? "开 · 模糊氛围底" : "关",
                flag("playbackTheater", false), [this](bool on) { sendFlag("playbackTheater", on); }
            ), false);
        });

        y = appendCard(root, y, x, cardW, 0.0, [&](const auto &card, double &cy, double cw) {
            appendParagraph(
                card, cy, cw,
                "播放内核：默认「系统播放器」使用 Android MediaPlayer；ExoPlayer（Media3 1.11.1）与 MPV（WeBox libmpv）用于应用内 ONE 播放器，异常时自动回退系统播放器。MPV 硬件解码：硬解副本兼容性最好；硬解零拷贝尝试直通输出；软件解码使用 FFmpeg。\n横滑：手指从屏幕一侧滑到另一侧对应的快进 / 退回秒数，拖动时浮层显示差值。画中画“自动”：退到后台时由系统缩小成小窗，仅内嵌播放时生效。播完之后：对全局生效，“播下一集 / 播列表下一条”需当前页面有选集或播放队列，否则按“停下”处理。长按倍速：按住画面时临时加速，松手恢复。画质上限：对 HLS 多码率生效（分辨率与峰值码率择低），本地文件由系统忽略；自动 = 不干预。剧场模式：视频层下垫同源模糊放大层，竖屏黑边变成画面本身的氛围底。",
                11.0, FontWeight::Regular, Color::secondaryLabel(), 14.0, 12.0, 14.0
            );
        });
        y += 22.0;
        return {root, y};
    }

    // ---- 账本备份 Sheet ----

    BuiltContent buildBackup(double width) {
        auto root = std::make_shared<View>();
        root->setBackgroundColor(Color());
        const double x = kSheetMargin;
        const double cardW = width - kSheetMargin * 2.0;
        double y = 8.0;

        y = appendCard(root, y, x, cardW, 14.0, [&](const auto &card, double &cy, double cw) {
            appendRow(card, cy, cw, plainRow("备份状态", "", flag("backupExists") ? "已备份" : "未备份", false), false);
            appendRow(card, cy, cw, plainRow("备份时间", "", str("backupTime", "未备份"), false));
            appendRow(card, cy, cw, plainRow("备份大小", "", str("backupSizeText", "—"), false));
            appendParagraph(card, cy, cw, "位置：mom/Backup/ledger-backup.json（保存设置与本地统计；不会修改云端网盘数据）。",
                11.0, FontWeight::Regular, Color::secondaryLabel(), 14.0, 8.0, 14.0);
        });

        appendPill(root, y, x, cardW, "导出恢复", [this]() { send("backupExport"); });
        appendPill(root, y, x, cardW, "导入恢复", [this]() {
            if (!flag("backupExists")) {
                send("backupImport");
                return;
            }
            openAlert({
                "导入恢复", "将用账本备份中的设置覆盖当前设置，是否继续？", "取消", "导入", false,
                [this]() { send("backupImport"); }
            });
        });
        appendPill(root, y, x, cardW, "删除备份", [this]() {
            openAlert({
                "删除备份", "将删除 mom/Backup/ledger-backup.json，此操作不可撤销。", "取消", "删除", true,
                [this]() { send("backupDelete"); }
            });
        }, true);

        appendPill(root, y, x, cardW, "知道了", [this]() { closeSheet(); });
        y += 20.0;
        return {root, y};
    }

    // ---- 图标选择 Sheet ----

    std::shared_ptr<View> makeIconOption(
        double width, bool light, bool selected, std::function<void()> onTap
    ) {
        auto row = std::make_shared<View>();
        row->setBackgroundColor(Color());
        const double h = 76.0;
        auto preview = std::make_shared<View>();
        preview->setBackgroundColor(light ? hexColor(0xF5F5F7) : hexColor(0x1B1B1F));
        preview->layer()->setCornerRadius(14.0);
        preview->layer()->setCornerCurve(ipr::CornerCurve::Continuous);
        preview->setClipsToBounds(true);
        preview->setFrame({14.0, (h - 48.0) * 0.5, 48.0, 48.0});
        auto letter = makeLabel("M", 24.0, FontWeight::Bold, light ? hexColor(0x111111) : Color::white(), 1);
        letter->setTextAlignment(uiui::TextAlignment::Center);
        letter->setFrame({0.0, 6.0, 48.0, 34.0});
        preview->addSubview(letter);
        row->addSubview(preview);

        auto title = makeLabel(light ? "浅色模式" : "深色模式", 15.0, FontWeight::Semibold, Color::label(), 1);
        title->setFrame({74.0, 18.0, width - 130.0, 20.0});
        row->addSubview(title);
        auto subtitle = makeLabel(light ? "浅色桌面背景推荐" : "深色桌面背景推荐", 12.0, FontWeight::Regular, Color::secondaryLabel(), 1);
        subtitle->setFrame({74.0, 40.0, width - 130.0, 18.0});
        row->addSubview(subtitle);
        if (selected) {
            auto check = makeIconView(IconName::Checkmark, 16.0, Color::systemBlue());
            check->setFrame({width - 14.0 - 16.0, (h - 16.0) * 0.5, 16.0, 16.0});
            row->addSubview(check);
        }
        addTap(row, std::move(onTap));
        return row;
    }

    BuiltContent buildAppIcon(double width) {
        auto root = std::make_shared<View>();
        root->setBackgroundColor(Color());
        const double x = kSheetMargin;
        const double cardW = width - kSheetMargin * 2.0;
        double y = 8.0;
        const bool lightSelected = str("appIcon", "dark") == "light";

        y = appendCard(root, y, x, cardW, 12.0, [&](const auto &card, double &cy, double cw) {
            appendCustom(card, cy, cw, makeIconOption(cw, false, !lightSelected, [this]() { sendSet("appIcon", "dark"); }), 76.0);
            appendDivider(card, cy, cw, 74.0);
            appendCustom(card, cy, cw, makeIconOption(cw, true, lightSelected, [this]() { sendSet("appIcon", "light"); }), 76.0);
            appendParagraph(card, cy, cw, "图标策略：首次安装使用深色主图标；选择会即时保存，当前版本在设置页预览并持久化偏好，Android 桌面图标由启动器决定。",
                11.0, FontWeight::Regular, Color::secondaryLabel(), 14.0, 8.0, 14.0);
        });
        y += 20.0;
        return {root, y};
    }

    // ---- 媒体库统计 Sheet ----

    BuiltContent buildLibraryStats(double width) {
        auto root = std::make_shared<View>();
        root->setBackgroundColor(Color());
        const double x = kSheetMargin;
        const double cardW = width - kSheetMargin * 2.0;
        double y = 8.0;
        y = appendCard(root, y, x, cardW, 12.0, [&](const auto &card, double &cy, double cw) {
            appendRow(card, cy, cw, navRow(IconName::Chart, Color::systemGreen(), "作品总数", "", std::to_string(integer("libraryCount")) + " 部", {}, false), false);
            appendRow(card, cy, cw, navRow(IconName::Unscraped, Color::systemOrange(), "未刮削", "", std::to_string(integer("unscrapedCount")) + " 条", {}, false));
            appendRow(card, cy, cw, navRow(IconName::Checkmark, Color::systemBlue(), "已入库", "", std::to_string(integer("importedCount")) + " 条", {}, false));
            appendRow(card, cy, cw, navRow(IconName::Video, Color::systemPurple(), "视频源", "", std::to_string(integer("scanCount")) + " 个", {}, false));
            appendRow(card, cy, cw, navRow(IconName::Box, Color::systemTeal(), "本地占用", "", str("libraryBytesText", "0 B"), {}, false));
        });
        appendPill(root, y, x, cardW, "刷新统计", [this]() { send("statsRefresh"); });
        y = appendCard(root, y, x, cardW, 0.0, [&](const auto &card, double &cy, double cw) {
            appendParagraph(card, cy, cw, "统计来源：本机扫描到的本地视频与入库计数；未接入云端媒体库，因此只反映本地文件。",
                12.0, FontWeight::Regular, Color::secondaryLabel(), 14.0, 14.0, 14.0);
        });
        y += 20.0;
        return {root, y};
    }

    // ---- 扫描流量 Sheet ----

    BuiltContent buildTraffic(double width) {
        auto root = std::make_shared<View>();
        root->setBackgroundColor(Color());
        const double x = kSheetMargin;
        const double cardW = width - kSheetMargin * 2.0;
        double y = 8.0;

        y = appendCard(root, y, x, cardW, 12.0, [&](const auto &card, double &cy, double cw) {
            auto hero = std::make_shared<View>();
            hero->setBackgroundColor(Color());
            auto cap = makeLabel("本月扫描流量", 12.0, FontWeight::Regular, Color::secondaryLabel(), 1);
            cap->setFrame({14.0, 14.0, cw - 28.0, 18.0});
            hero->addSubview(cap);
            auto big = makeLabel(str("trafficText", "0 B"), 30.0, FontWeight::Bold, Color::label(), 1);
            big->setFrame({14.0, 34.0, cw - 28.0, 38.0});
            hero->addSubview(big);
            auto note = makeLabel("统计周期：" + str("trafficMonth", "本月") + " · 来源：本地扫描读取的视频文件字节。", 11.0, FontWeight::Regular, Color::secondaryLabel(), 0);
            note->setFrame({14.0, 76.0, cw - 28.0, 32.0});
            hero->addSubview(note);
            appendCustom(card, cy, cw, hero, 112.0);
        });

        const auto rows = parseTrafficRows(str("trafficRows"));
        if (rows.empty()) {
            y = appendEmptyCard(root, y, x, cardW, IconName::Wifi, "本月暂无已计量流量",
                "完成一次本地扫描后会显示真实统计。");
        } else {
            y = appendCard(root, y, x, cardW, 12.0, [&](const auto &card, double &cy, double cw) {
                appendParagraph(card, cy, cw, "按日统计", 12.0, FontWeight::Semibold, Color::secondaryLabel(), 14.0, 12.0, 2.0);
                for (const auto &row : rows) {
                    long long bytes = 0;
                    try { bytes = std::stoll(row.second); } catch (...) {}
                    appendRow(card, cy, cw, plainRow(row.first, "", formatBytes(bytes), false), cy > 20.0);
                }
            });
        }
        appendPill(root, y, x, cardW, "重置本月统计", [this]() {
            openAlert({
                "重置本月统计", "只清零本机本月计量数据，不影响本地媒体文件。", "取消", "重置", true,
                [this]() { send("trafficReset"); }
            });
        }, true);
        y += 20.0;
        return {root, y};
    }

    // ---- 115 凭证 Sheet ----

    BuiltContent buildCredentials(double width) {
        auto root = std::make_shared<View>();
        root->setBackgroundColor(Color());
        const double x = kSheetMargin;
        const double cardW = width - kSheetMargin * 2.0;
        double y = 8.0;

        if (integer("credentialCount") <= 0) {
            y = appendEmptyCard(root, y, x, cardW, IconName::Key, "尚未登录任何网盘账号",
                "当前空壳版仅支持本地媒体；115 网盘登录链路未接入，因此没有可导出的云端凭证。");
        }
        y = appendCard(root, y, x, cardW, 12.0, [&](const auto &card, double &cy, double cw) {
            appendRow(card, cy, cw, navRow(
                IconName::Export, Color::systemIndigo(), "导出凭证文件", "仅导出本机已保存的凭证", "未导出",
                [this]() { send("credExport"); }
            ));
            appendRow(card, cy, cw, navRow(
                IconName::Import, Color::systemBlue(), "从粘贴板导入凭证", "读取剪贴板中的 115 凭证 JSON", "",
                [this]() { send("credImportClipboard"); }
            ));
            appendRow(card, cy, cw, navRow(
                IconName::Folder, Color::systemGreen(), "选择文件导入凭证", "从 mom/Backup 选择凭证文件", "",
                [this]() { send("credImportFile"); }
            ));
            appendParagraph(card, cy, cw, "最近导出：" + str("credentialExportTime", "未导出") + "\n" +
                "说明：凭证用于 MOM 的 115 播放链路；当前空壳版未包含该链路，导出/导入只保留本机迁移入口。",
                11.0, FontWeight::Regular, Color::secondaryLabel(), 14.0, 8.0, 14.0);
        });
        appendPill(root, y, x, cardW, "知道了", [this]() { closeSheet(); });
        y += 20.0;
        return {root, y};
    }

    // ---- 检查更新 Sheet ----

    BuiltContent buildUpdate(double width) {
        auto root = std::make_shared<View>();
        root->setBackgroundColor(Color());
        const double x = kSheetMargin;
        const double cardW = width - kSheetMargin * 2.0;
        double y = 8.0;

        const bool checking = str("updateStatus") == "checking";
        const bool available = str("updateStatus") == "available";
        const bool latest = str("updateStatus") == "latest";
        const bool downloading = flag("updateDownloading");
        const bool ready = flag("updateReady");
        const bool canDownload = flag("updateCanDownload");
        const int progress = std::max(0, std::min(100, integer("updateProgress", 0)));
        updateProgressLabel.reset();
        updateProgressPillLabel.reset();

        y = appendCard(root, y, x, cardW, 14.0, [&](const auto &card, double &cy, double cw) {
            appendRow(card, cy, cw, navRow(
                IconName::Update, Color::systemBlue(), "当前版本",
                str("versionName", "0.4.4") + "（" + str("versionCode", "8") + "）", "", {}, false
            ), false);
            appendRow(card, cy, cw, navRow(
                IconName::Info, Color::systemTeal(), "更新状态", "", str("updateStatusText", "当前版本"), {}, false
            ));
            appendRow(card, cy, cw, navRow(
                IconName::Wifi, Color::systemIndigo(), "更新源", "", str("updateSourceText", "未检查"), {}, false
            ), false);
            if (canDownload) {
                appendRow(card, cy, cw, navRow(
                    IconName::Archive, Color::systemGreen(), "安装包", "", str("updateSizeText", "—"), {}, false
                ), false);
            }
            const auto notes = splitBy(str("updateNotes"), ';');
            if (!notes.empty() && available) {
                std::string lines;
                for (const auto &line : notes) {
                    if (!lines.empty()) lines += "\n";
                    lines += line;
                }
                appendParagraph(card, cy, cw, lines, 12.0, FontWeight::Regular, Color::label(), 14.0, 8.0, 14.0);
            } else if (str("updateStatus") == "error") {
                appendParagraph(card, cy, cw, "错误信息：" + str("updateError", "网络不可达") + "\n请检查网络后重试；已内置 gh-proxy、ghproxy.net 与 jsDelivr 镜像，无需代理。",
                    12.0, FontWeight::Regular, Color::systemRed(), 14.0, 8.0, 14.0);
            } else {
                appendParagraph(card, cy, cw, "检查更新会同时请求内置镜像与 GitHub 主源（无需代理），下载安装包后校验 SHA-256 并通过系统安装器安装。",
                    12.0, FontWeight::Regular, Color::secondaryLabel(), 14.0, 8.0, 14.0);
            }
            if (downloading || ready) {
                auto progressLabel = appendParagraph(card, cy, cw, str("updateProgressText", ""), 12.0, FontWeight::Semibold,
                    ready ? Color::systemGreen() : Color::systemBlue(), 14.0, 6.0, 10.0);
                if (downloading) updateProgressLabel = progressLabel;
            }
            const std::string downloadError = str("updateDownloadError", "");
            if (!downloadError.empty()) {
                appendParagraph(card, cy, cw, "下载失败：" + downloadError + "\n已下载的临时文件已清理，可点击下方按钮重试或自动切换下一镜像。",
                    12.0, FontWeight::Regular, Color::systemRed(), 14.0, 6.0, 10.0);
            }
        });

        if (downloading) {
            auto downloadingPill = appendPill(root, y, x, cardW, "正在下载 " + std::to_string(progress) + "%…", [this]() {});
            updateProgressPillLabel = downloadingPill.label;
        } else if (ready) {
            appendPill(root, y, x, cardW, "立即安装", [this]() { send("updateInstall"); });
            if (canDownload) {
                appendPill(root, y, x, cardW, "重新下载安装包", [this]() { send("updateDownload"); });
            }
        } else if (checking) {
            appendPill(root, y, x, cardW, "正在检查…", [this]() {});
        } else if (available) {
            appendPill(root, y, x, cardW, canDownload ? "立即下载更新" : "更新清单未提供安装包", [this, canDownload]() {
                if (canDownload) send("updateDownload");
            });
            appendPill(root, y, x, cardW, "重新检查", [this]() { send("updateCheck"); });
        } else if (latest && canDownload) {
            appendPill(root, y, x, cardW, "重新下载当前版本安装包", [this]() { send("updateDownload"); });
            appendPill(root, y, x, cardW, "重新检查", [this]() { send("updateCheck"); });
        } else {
            appendPill(root, y, x, cardW, "立即检查", [this]() { send("updateCheck"); });
        }
        appendPill(root, y, x, cardW, "知道了", [this]() { closeSheet(); });
        y += 20.0;
        return {root, y};
    }
};

// ---------------------------------------------------------------------------------------------
// SettingsPageView 门面
// ---------------------------------------------------------------------------------------------

SettingsPageView::SettingsPageView(EventCallback emit)
    : impl_(std::make_unique<Impl>()) {
    impl_->owner = this;
    impl_->emit = std::move(emit);
}

SettingsPageView::~SettingsPageView() = default;

void SettingsPageView::prepare() {
    if (impl_) impl_->build();
}

void SettingsPageView::applyState(const std::string &payload) {
    if (impl_) impl_->applyState(payload);
}

void SettingsPageView::setUpdateProgress(int progress) {
    if (impl_) impl_->setUpdateProgress(progress);
}

std::shared_ptr<uiui::ScrollView> SettingsPageView::scrollView() const {
    return impl_ ? impl_->scroll : nullptr;
}

void SettingsPageView::setScrollObserver(std::function<void(uiui::ScrollView &)> observer) {
    if (!impl_ || !impl_->scroll) return;
    struct ObserverDelegate final : public uiui::ScrollViewDelegate {
        std::function<void(uiui::ScrollView &)> handle;
        void scrollViewDidScroll(uiui::ScrollView &scrollView) override {
            if (handle) handle(scrollView);
        }
    };
    auto delegate = std::make_shared<ObserverDelegate>();
    delegate->handle = std::move(observer);
    impl_->scroll->setDelegate(delegate);
}

void SettingsPageView::resetToRoot() {
    if (impl_) impl_->resetToRoot();
}

bool SettingsPageView::handleBack() {
    return impl_ ? impl_->handleBack() : false;
}

void SettingsPageView::layoutSubviews() {
    View::layoutSubviews();
    if (impl_) impl_->layout();
}

void SettingsPageView::traitCollectionDidChange(const uiui::TraitCollection &previous) {
    View::traitCollectionDidChange(previous);
    if (!impl_ || !impl_->built) return;
    impl_->rebuild(true);
}