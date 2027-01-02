// FlashRecognitionOverlay.h — 快闪 0.12.1 识图半屏 Sheet + 识图搜索全屏页（UiUi 视图，自绘）。

#pragma once

#include "UiUi/Views/View/View.h"

#include <cstdint>
#include <functional>
#include <memory>
#include <string>
#include <vector>

namespace momflash {

/**
 * 识图覆盖层（等价 MOM 0.12.1 FlashRecognitionSheet + FlashRecognitionSearchView）：
 *  - 半屏 Sheet：画面对比（本机当前帧 / avscan 匹配帧）、番号与最高相似度、候选切换、取消/搜索；
 *  - 全屏搜索页：搜索栏（系统输入法，无原生输入框）、JAV 与 LTX 分组结果、分页加载、错误重试、
 *    搜索栏重新提交、点击结果进入详情预览；
 *  - 所有交互通过 event 回调上报 Kotlin ViewModel（token 见 FlashPageView.cpp 顶部与 ShellHostView 注释）：
 *    recognizeClose / recognizeSelect|idx / recognizeSearch|code / searchBeginEdit|text / searchSubmit|text /
 *    searchLoadMore / searchClose / searchCover|group|idx。
 *
 * 注意：本类只能在 make_shared 之后调用 prepare() 构建子视图（与 FlashPageView 相同：构造期 addSubview 会
 * 触发 shared_from_this 抛 bad_weak_ptr）。
 */
class FlashRecognitionOverlay final : public uiui::View {
    public:
    using EventCallback = std::function<void(const std::string &)>;

    explicit FlashRecognitionOverlay(EventCallback emit);
    ~FlashRecognitionOverlay() override;

    /** 在加入父视图前调用一次：初始化空容器并隐藏。 */
    void prepare();

    /** 接收快闪完整状态协议（只解析识图 / 搜索相关 key，签名未变时不做重建）。 */
    void applyState(const std::string &payload);

    /** 第四十六轮：输入法逐字符编辑时只更新搜索框标签/清除按钮，不走完整 payload 与整页重建。 */
    void setSearchInputText(const std::string &text);

    /** 系统返回键：详情 → 搜索 → 识图 Sheet 逐级关闭；未打开覆盖层返回 false。 */
    bool handleBack();

    /** 安全区（points，顶部/底部）。 */
    void setInsets(double top, double bottom);

    /** 图片直送：key 见 FlashViewModel（recognition:local / recognition:match / search:jav:i / search:ltx:i）；
     *  bytes 为空表示移除该 key。 */
    void setImage(const std::string &key, const std::vector<uint8_t> &bytes);

    /** 移除全部图片缓存（Activity 销毁前清理）。 */
    void clearImages();

    protected:
    void layoutSubviews() override;

    private:
    class Impl;
    std::unique_ptr<Impl> impl_;
};

} // namespace momflash