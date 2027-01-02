// 夹具：0.4.3 修复写法（make_shared 返回后 prepare() 再 addSubview）。
#include <memory>

using uiui::View;

class AliasRowView final : public View {
    public:
    explicit AliasRowView() {}

    void prepare() {
        addSubview(std::make_shared<View>());
    }
};

void buildRow() {
    auto row = std::make_shared<AliasRowView>();
    row->prepare();
}
