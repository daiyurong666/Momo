# MOM

MOM iOS 客户端公开更新仓库。

- 当前版本：0.9.7（内部构建号 103）
- 安装包：[MOM-0.9.7.ipa](https://github.com/daiyurong666/Momo/releases/download/v0.9.7/MOM-0.9.7.ipa)
- 飞书安装包：[MOM-0.9.7.ipa](https://my.feishu.cn/file/W9SUbL7qlobgWvx9VBQcDmsE6Ld)
- 实测报告：[MOM-0.9.7-实测报告.md](https://my.feishu.cn/file/Kj02bCoXuoKCd3xEKmBc9AdV6Cf)
- 源码包：[MOM 0.9.7 源码.zip](https://my.feishu.cn/file/XEvSbv2NUowAIgxrWoWcxSDa6ef)
- 实测 JSON：[MOM-0.9.7-实测报告.json](https://my.feishu.cn/file/ScfrbRoPboQtldxB08ScLHaR6Bc)
- Release：[v0.9.7](https://github.com/daiyurong666/Momo/releases/tag/v0.9.7)
- IPA SHA-256：`bba4848f4553d7c258c9e2efb9a7431acdcc0a40c7b6d43fb9504f2515468651`
- 源码指纹：`2fc4ef9f35714fac3bea5ca74d5fd179cb49ed0c2981e6bd01958e832b759027`

MOM 0.9.7 将 AppIcon 切换为方案 A・方块苦力怕深浅双版本（主图标与显式深色备用为夜林墨绿版，浅色备用为晨雾薄荷版，39 张不透明 RGB 槽位）；整文件重写 AppIconController，持久化已应用状态，从浅色切回深色时强制显式设置 AppIconDark，回调后核对实际图标名，失败自动重试，深色失败回退主图标，回前台自动对账，快速连续切换按最新目标补切。源码门禁 12/0、构建门禁 2/0、行为门禁 1519/0，release 编译 0 warning / 0 error；真机验收未执行（realDeviceVerified=false，iconRuntimeVerified=false）。

App 内“检查更新”读取仓库根的 `MOMUpdate.json`；同版本号时按 `build` → `source_hash` 判定内容更新。
