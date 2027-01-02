#pragma once

#include "SearchFieldView.h"
#include "UiUi/Views/Button/Button.h"
#include "UiUi/Views/TextInput/TextInputView.h"
#include "UiUi/Views/View/View.h"
#include "UiUi/Views/VisualEffectView/VisualEffectView.h"
#include <functional>
#include <memory>
#include <string>
#include <vector>

namespace momui {

// 搜索令牌输入：已选过滤条件以可移除胶囊显示在输入框上方；输入文本继续走
// TextInputView 的即时回调，令牌变化通过 onTokensChanged 通知宿主。
class SearchTokenView : public uiui::View {
    public:
    SearchTokenView();

    void setPlaceholder(std::string placeholder);
    void addToken(std::string token);
    bool removeToken(const std::string &token);
    void removeTokenAt(size_t index);
    void clearTokens();
    const std::vector<std::string> &tokens() const {
        return tokens_;
    }
    bool containsToken(const std::string &token) const;
    std::string query() const;
    void setQuery(const std::string &query, bool notify = false);
    std::shared_ptr<uiui::TextInputView> inputView() const {
        return input_;
    }
    void setOnTokensChanged(std::function<void(const std::vector<std::string> &)> callback);
    void setOnQueryChanged(std::function<void(const std::string &)> callback);

    ipr::Size sizeThatFits(ipr::Size availableSize) const override;

    protected:
    void layoutSubviews() override;

    private:
    void rebuildTokenButtons();
    void layoutTokenButtons();
    void notifyTokensChanged();

    std::shared_ptr<uiui::View> tokensRow_;
    std::shared_ptr<uiui::TextInputView> input_;
    std::vector<std::string> tokens_;
    std::vector<std::shared_ptr<uiui::Button>> tokenButtons_;
    std::string query_;
    std::function<void(const std::vector<std::string> &)> onTokensChanged_;
    std::function<void(const std::string &)> onQueryChanged_;
};

// 浮动搜索：未展开时是一枚玻璃胶囊，点击后展开为 SearchFieldView，取消/清空后收起。
class FloatingSearchView : public uiui::View {
    public:
    FloatingSearchView();

    void setPlaceholder(std::string placeholder);
    void setExpanded(bool expanded, bool focus = true);
    bool isExpanded() const {
        return expanded_;
    }
    std::shared_ptr<SearchFieldView> searchField() const {
        return searchField_;
    }
    void setQuery(const std::string &query, bool notify = false);
    std::string query() const;
    void setShowCancelButton(bool shows);
    void setOnExpandChanged(std::function<void(bool)> callback);
    void setOnCancel(std::function<void()> callback);

    ipr::Size sizeThatFits(ipr::Size availableSize) const override;

    protected:
    void layoutSubviews() override;

    private:
    void applyExpandedState();

    std::shared_ptr<uiui::VisualEffectView> collapsedSurface_;
    std::shared_ptr<uiui::Button> collapsedButton_;
    std::shared_ptr<SearchFieldView> searchField_;
    std::string placeholder_ = "搜索";
    bool expanded_ = false;
    std::function<void(bool)> onExpandChanged_;
    std::function<void()> onCancel_;
};

} // namespace momui
