// 夹具：重现 0.4.0 启动闪退模式（构造期 addSubview → shared_from_this → std::bad_weak_ptr）。
#include <memory>

class ConstructorView final : public uiui::View {
    public:
    explicit ConstructorView() {
        auto child = std::make_shared<uiui::View>();
        addSubview(child);
    }
};
