# MOM

MOM iOS 客户端公开更新仓库。

- 当前版本：0.10.1（内部构建号 109）
- 安装包：[MOM-0.10.1.ipa](https://github.com/daiyurong666/Momo/releases/download/v0.10.1/MOM-0.10.1.ipa)
- 飞书安装包：[MOM-0.10.1.ipa](https://my.feishu.cn/file/W9SUbL7qlobgWvx9VBQcDmsE6Ld)
- 实测报告：[MOM-0.10.1-实测报告.md](https://my.feishu.cn/file/Kj02bCoXuoKCd3xEKmBc9AdV6Cf)
- 源码包：[MOM 0.10.1 源码.zip](https://my.feishu.cn/file/XEvSbv2NUowAIgxrWoWcxSDa6ef)
- 实测 JSON：[MOM-0.10.1-实测报告.json](https://my.feishu.cn/file/ScfrbRoPboQtldxB08ScLHaR6Bc)
- Release：[v0.10.1](https://github.com/daiyurong666/Momo/releases/tag/v0.10.1)
- IPA SHA-256：`3f800665420a37dd1dbd97d10cc27cf6458c1bb09efabbc7c2c23c5291ec4814`
- 源码指纹：`ac62657df1083972deabf0d53f7fede02c21ce576f6d76516612243809f1f003`

MOM 0.10.1 更新内容：

1. 默认图标改为深色模式：首次安装或尚未手动选择图标时固定显示深色图标，不再根据系统深浅模式自动判断和切换。
2. 系统深浅变化不再联动桌面图标：移除图标对系统外观的自动跟随与监听，切换系统深浅模式不会改变桌面图标。
3. 手动图标选择保留：在「设置 - 外观 - 图标」中仍可手动选择深色或浅色图标，选择成功后持久化保存，并在下次启动或回到前台时恢复。

App 内“检查更新”读取仓库根的 `MOMUpdate.json`；同版本号时按 `build` → `source_hash` 判定内容更新。
