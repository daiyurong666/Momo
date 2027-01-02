#pragma once

#include "GlassStyleKit.h"
#include "MotionTokens.h"
#include "UiUi/Animation/SpringState.h"
#include "UiUi/Events/EventDispatcher.h"
#include "UiUi/Events/Timer/Timer.h"
#include "UiUi/Views/ActivityIndicatorView/ActivityIndicatorView.h"
#include "UiUi/Views/Button/Button.h"
#include "UiUi/Views/TextInput/TextInputView.h"
#include "UiUi/Views/View/View.h"
#include <functional>
#include <memory>
#include <string>
#include <vector>

namespace momui {

struct SearchResultItem {
    std::string identifier;
    std::string title;
    std::string subtitle;
    std::string badge;
    std::string scope;
};

// Composite search field: multi-scope selector, debounced async query hook, loading/error/empty
// states and a result list area whose height expands with the slide spring.
class SearchFieldView : public uiui::View {
    public:
    SearchFieldView();

    void setPlaceholder(std::string placeholder);
    void setDebounceInterval(double seconds);
    double debounceInterval() const {
        return debounceInterval_;
    }

    void setScopes(std::vector<std::string> scopes);
    const std::vector<std::string> &scopes() const {
        return scopes_;
    }
    void setSelectedScope(size_t index);
    size_t selectedScope() const {
        return selectedScope_;
    }

    std::string query() const;
    void setQuery(const std::string &query, bool notify = false);
    void setResults(std::vector<SearchResultItem> results);
    void setLoading(bool loading);
    void setError(std::string message);
    void setEmptyText(std::string emptyText);
    void setExpanded(bool expanded);

    void setOnQueryChanged(std::function<void(const std::string &, size_t scope)> callback);
    void setOnScopeChanged(std::function<void(size_t scope)> callback);
    void setOnResultSelected(std::function<void(const SearchResultItem &, size_t scope)> callback);
    void setOnCancel(std::function<void()> callback);
    void setShowCancelButton(bool shows);

    std::shared_ptr<uiui::TextInputView> inputView() const {
        return input_;
    }

    ipr::Size sizeThatFits(ipr::Size availableSize) const override;

    protected:
    void layoutSubviews() override;
    bool advanceAnimations(double timestamp) override;

    private:
    void rebuildScopes();
    void rebuildResults();
    void scheduleQuery();
    void fireQuery();
    void updateStateLabel();
    double fieldHeight() const {
        return 44.0;
    }
    double scopeRowHeight() const {
        return scopes_.empty() ? 0.0 : 34.0;
    }
    double contentTop() const {
        return fieldHeight() + scopeRowHeight() + 8.0;
    }

    std::shared_ptr<uiui::VisualEffectView> fieldSurface_;
    std::shared_ptr<uiui::TextInputView> input_;
    std::shared_ptr<uiui::Button> cancelButton_;
    std::shared_ptr<uiui::View> scopeRow_;
    std::shared_ptr<uiui::View> resultsSurface_;
    std::shared_ptr<uiui::Label> stateLabel_;
    std::shared_ptr<uiui::ActivityIndicatorView> spinner_;
    std::vector<std::shared_ptr<uiui::Button>> scopeButtons_;
    std::vector<std::shared_ptr<uiui::Button>> resultRows_;
    std::vector<std::string> scopes_;
    std::vector<SearchResultItem> results_;
    size_t selectedScope_ = 0;
    std::string query_;
    std::string errorMessage_;
    std::string emptyText_ = "No results";
    bool loading_ = false;
    bool expanded_ = true;
    bool showCancel_ = true;
    double debounceInterval_ = 0.28;
    uint64_t generation_ = 0;
    std::shared_ptr<uiui::Timer> debounceTimer_;
    uiui::SpringState reveal_{1.0, motion::slide()};
    double lastTimestamp_ = 0.0;
    bool animatingReveal_ = false;
    std::function<void(const std::string &, size_t)> onQueryChanged_;
    std::function<void(size_t)> onScopeChanged_;
    std::function<void(const SearchResultItem &, size_t)> onResultSelected_;
    std::function<void()> onCancel_;
};

} // namespace momui
