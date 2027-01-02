// 夹具：0.4.1 修复后的模式（构造只存字段，make_shared 返回后 prepare() 再 addSubview）。
#include <memory>

class PreparedView final : public uiui::View {
    public:
    explicit PreparedView() { built_ = false; }

    void prepare() {
        auto child = std::make_shared<uiui::View>();
        addSubview(child);
        built_ = true;
    }

    void layoutSubviews() override {
        if (!built_) {
            return;
        }
        View::layoutSubviews();
    }

    private:
    bool built_ = false;
};
