# MOM

MOM iOS 客户端公开更新仓库。

- 当前版本：0.9.8（内部构建号 104）
- 安装包：[MOM-0.9.8.ipa](https://github.com/daiyurong666/Momo/releases/download/v0.9.8/MOM-0.9.8.ipa)
- 飞书安装包：[MOM-0.9.8.ipa](https://my.feishu.cn/file/W9SUbL7qlobgWvx9VBQcDmsE6Ld)
- 实测报告：[MOM-0.9.8-实测报告.md](https://my.feishu.cn/file/Kj02bCoXuoKCd3xEKmBc9AdV6Cf)
- 源码包：[MOM 0.9.8 源码.zip](https://my.feishu.cn/file/XEvSbv2NUowAIgxrWoWcxSDa6ef)
- 实测 JSON：[MOM-0.9.8-实测报告.json](https://my.feishu.cn/file/ScfrbRoPboQtldxB08ScLHaR6Bc)
- Release：[v0.9.8](https://github.com/daiyurong666/Momo/releases/tag/v0.9.8)
- IPA SHA-256：`a8675a76e8f33e285c888afed7053f1f5da53e2b706c1698e0898d0cbe4d5270`
- 源码指纹：`7d8f5d46022e74a8e1ce916e74c7192d6c43f49592c4aece3287ba264fb9c9a2`

MOM 0.9.8（build 104）更新内容：

1. 修复发现-订阅导入文件点击无反应：改用系统文件选择器，仅显示并允许选择 .json、.enc、.js 订阅文件，导入后继续自动识别 BOX / Hub 格式。
2. 修复深浅模式图标只能切换一次：备用图标更名为 MOMLight / MOMDark，避开 iOS 26/27 上备用图标名以 AppIcon 开头时回调成功却不渲染的系统限制。
3. 重写图标切换状态机：切换后延迟核对实际图标，失败按间隔有限重试；深色备用失败自动回退主图标，回到前台自动对账，快速连续切换按最新目标补切。
4. 统一更新说明规范：GitHub Release 与 App 内检查更新均采用序号列表并润色文案，版本与构建号递增至 0.9.8（104）。

验证：源码门禁 12/0、构建门禁 2/0、行为门禁 1525/0，Release 编译 0 warning / 0 error；真机验收未执行（realDeviceVerified=false，iconRuntimeVerified=false）。

App 内“检查更新”读取仓库根的 `MOMUpdate.json`；同版本号时按 `build` → `source_hash` 判定内容更新。