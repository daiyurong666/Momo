# MOM

MOM iOS 客户端公开更新仓库。

- 当前版本：0.10.0（内部构建号 108）
- 安装包：[MOM-0.10.0.ipa](https://github.com/daiyurong666/Momo/releases/download/v0.10.0/MOM-0.10.0.ipa)
- 飞书安装包：[MOM-0.10.0.ipa](https://my.feishu.cn/file/W9SUbL7qlobgWvx9VBQcDmsE6Ld)
- 实测报告：[MOM-0.10.0-实测报告.md](https://my.feishu.cn/file/Kj02bCoXuoKCd3xEKmBc9AdV6Cf)
- 源码包：[MOM 0.10.0 源码.zip](https://my.feishu.cn/file/XEvSbv2NUowAIgxrWoWcxSDa6ef)
- 实测 JSON：[MOM-0.10.0-实测报告.json](https://my.feishu.cn/file/ScfrbRoPboQtldxB08ScLHaR6Bc)
- Release：[v0.10.0](https://github.com/daiyurong666/Momo/releases/tag/v0.10.0)
- IPA SHA-256：`0bd1ff6e4986466d1963e0e52e0c587a3a6b29d5c4681b79df2137843c73686b`
- 源码指纹：`55ea3355ac3dea339ab996cd0146b2a3d5a7fb05a023e8b2fbcce06584637b55`

MOM 0.10.0 更新内容：

1. 默认图标自适应：首次安装且尚未手动选择图标时，自动根据系统深浅模式显示对应图标，系统深浅模式变化时同步更新。
2. 图标手动切换修复：在「设置 - 外观 - 图标」中选择后立即切换并持久化保存；深色与浅色双向切换均使用显式备用图标，修复切回深色或连续切换不生效的问题。
3. 切换稳定性优化：切换过程中收到新选择时按最新目标继续执行，失败后自动间隔重试；冷启动等待前台窗口就绪后再切换，手动选择后不再被系统深浅模式覆盖。

App 内“检查更新”读取仓库根的 `MOMUpdate.json`；同版本号时按 `build` → `source_hash` 判定内容更新。
