// StoragePermissionPromptView.h — 首次启动「开启文件夹权限」UiUi 液态玻璃弹窗。
//
// 只承担呈现与手势：
//  - 背景遮罩 + 居中 Liquid Glass 卡片（连续圆角 34、边缘折射、rim 高光、接触反馈）；
//  - 文件夹图标、标题、说明文案、两个胶囊按钮（稍后再说 / 开启权限）；
//  - 展示/隐藏使用 UiUi spring 动画；显示期间覆盖底栏并消费返回键；
//  - 按钮事件通过 EventCallback 上报给 Kotlin：open（去系统授权）/ later（稍后再说）。
//
// 遵循 native ctor ownership 约束：构造期只初始化成员，prepare() 在 make_shared 返回后建子视图。

#pragma once

#include "UiUi/Views/View/View.h"

#include <functional>
#include <memory>
#include <string>

class StoragePermissionPromptView final : public uiui::View {
    public:
    using EventCallback = std::function<void(const std::string &)>;

    explicit StoragePermissionPromptView(EventCallback onEvent);
    ~StoragePermissionPromptView() override;

    // 必须且只需在 make_shared 返回之后调用一次。
    void prepare();

    // payload 为 key=value 行：title / message / confirm / cancel。
    void show(const std::string &payload);
    void hide(bool animated = true);
    bool isShown() const;
    bool handleBack();

    protected:
    void layoutSubviews() override;

    private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};
