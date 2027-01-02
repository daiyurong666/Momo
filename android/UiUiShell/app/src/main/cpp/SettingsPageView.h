// SettingsPageView.h — UiUi 设置页（MOM 0.12.0 SettingsSection 的空壳等价移植）。
//
// 结构：系统纯色背景 + 持久 ScrollView（主设置页 / 二级页 / 三级页共用）+ 固定返回导航条
//       + 底部玻璃 Sheet（媒体任务、播放、账本备份、图标、媒体库统计、流量、凭证、更新）
//       + UIMenu 选择弹层 + 确认 Alert + Toast。
//
// 状态归属（UDF）：native 不保存业务配置；所有设置项通过 EventCallback 上报给 SettingsViewModel，
// 由 DataStore 持久化后经 applyState(payload) 整包回填；第四十七轮起主页面按差异键原地更新行文字/开关，
// 仅结构变化或二级页/当前 Sheet 相关字段变化时才重建（保留滚动位置）。
// 仅导航栈、当前打开的 Sheet/菜单/弹层属于本地展示状态。

#pragma once

#include "UiUi/Views/View/View.h"

#include <functional>
#include <memory>
#include <string>

namespace uiui {
class ScrollView;
}

class SettingsPageView final : public uiui::View {
    public:
    using EventCallback = std::function<void(const std::string &)>;

    explicit SettingsPageView(EventCallback emit);
    ~SettingsPageView() override;

    // 必须在 make_shared 之后调用（构造期不创建子视图，避免 shared_from_this 尚未绑定）。
    void prepare();

    // 整包下发 SettingsUiState 的 key=value 行协议（见 SettingsUiState.toNativePayload）。
    void applyState(const std::string &payload);

    /** 第三十五轮：仅更新检查更新 Sheet 的下载进度（0-100），不重建设置页玻璃视图树。 */
    void setUpdateProgress(int progress);

    // 根控制器用同一个页面滚动委托驱动 Safari 式底栏自缩放；ScrollView 在多次重建间保持不变。
    std::shared_ptr<uiui::ScrollView> scrollView() const;
    void setScrollObserver(std::function<void(uiui::ScrollView &)> observer);

    // 回到主设置页并关闭 Sheet / 菜单 / Alert；离开设置 tab 时由根控制器调用。
    void resetToRoot();

    // 返回键：依次消费 Alert → UIMenu → Sheet → 二级/三级页；返回 true 表示已消费。
    bool handleBack();

    protected:
    void layoutSubviews() override;
    void traitCollectionDidChange(const uiui::TraitCollection &previous) override;

    private:
    class Impl;
    std::unique_ptr<Impl> impl_;
};