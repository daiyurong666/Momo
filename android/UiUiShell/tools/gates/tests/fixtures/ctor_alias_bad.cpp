// 夹具：重现 0.4.3 启动闪退模式（using uiui::View 别名 + 构造期 addSubview → std::bad_weak_ptr）。
#include <memory>

using uiui::View;

class AliasRowView final : public View {
    public:
    explicit AliasRowView() {
        addSubview(std::make_shared<View>());
    }
};
