# MOM

MOM iOS 客户端公开更新仓库。

- 当前版本：0.9.9（内部构建号 105）
- 安装包：[MOM-0.9.9.ipa](https://github.com/daiyurong666/Momo/releases/download/v0.9.9/MOM-0.9.9.ipa)
- 飞书安装包：[MOM-0.9.9.ipa](https://my.feishu.cn/file/W9SUbL7qlobgWvx9VBQcDmsE6Ld)
- 实测报告：[MOM-0.9.9-实测报告.md](https://my.feishu.cn/file/Kj02bCoXuoKCd3xEKmBc9AdV6Cf)
- 源码包：[MOM 0.9.9 源码.zip](https://my.feishu.cn/file/XEvSbv2NUowAIgxrWoWcxSDa6ef)
- 实测 JSON：[MOM-0.9.9-实测报告.json](https://my.feishu.cn/file/ScfrbRoPboQtldxB08ScLHaR6Bc)
- Release：[v0.9.9](https://github.com/daiyurong666/Momo/releases/tag/v0.9.9)
- IPA SHA-256：`a6856ffd5e58a2eb97cb4e2a3059f706c5adf95c59bb83cfe01749bfa807b4b1`
- 源码指纹：`45c58afcb977ce22d4d8938f5ea0a30d0d90fe40cbedd855053c17efb0a67eb0`

MOM 0.9.9（build 105）更新内容：

1. 新增桌面图标独立设置：设置-外观新增「图标」条目，半屏弹层展示深色 / 浅色图标缩略图与模式名称，选中项使用冷启动随机色描边，点击即可切换对应桌面图标。
2. 桌面图标与深浅模式完全解耦：切换主题、跟随系统或冷启动均不再联动图标，图标选择单独持久化并在下次启动恢复。
3. 保留 iOS 26/27 备用图标命名兼容：切换后延迟核对实际图标、失败间隔有限重试、回到前台自动对账，切换失败时回退原选择并提示。
4. 版本与构建号递增至 0.9.9（105），更新说明统一采用序号列表并润色文案。

验证：源码门禁 12/0、构建门禁 2/0、行为门禁 1534/0，Release 编译 0 warning / 0 error；真机验收未执行（realDeviceVerified=false，iconRuntimeVerified=false）。

App 内“检查更新”读取仓库根的 `MOMUpdate.json`；同版本号时按 `build` → `source_hash` 判定内容更新。