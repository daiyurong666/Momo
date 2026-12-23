# MOM

MOM iOS 客户端公开更新仓库。

- 当前版本：0.9.10（内部构建号 106）
- 安装包：[MOM-0.9.10.ipa](https://github.com/daiyurong666/Momo/releases/download/v0.9.10/MOM-0.9.10.ipa)
- 飞书安装包：[MOM-0.9.10.ipa](https://my.feishu.cn/file/W9SUbL7qlobgWvx9VBQcDmsE6Ld)
- 实测报告：[MOM-0.9.10-实测报告.md](https://my.feishu.cn/file/Kj02bCoXuoKCd3xEKmBc9AdV6Cf)
- 源码包：[MOM 0.9.10 源码.zip](https://my.feishu.cn/file/XEvSbv2NUowAIgxrWoWcxSDa6ef)
- 实测 JSON：[MOM-0.9.10-实测报告.json](https://my.feishu.cn/file/ScfrbRoPboQtldxB08ScLHaR6Bc)
- Release：[v0.9.10](https://github.com/daiyurong666/Momo/releases/tag/v0.9.10)
- IPA SHA-256：`d425575d44ec5af791f9266119a6de7c034d7716e75749a1fc23df7864b7521c`
- 源码指纹：`fd1c392dcc9c0586f753679b3dbde957a3210257aed62fd400779614411b3c0b`

MOM 0.9.10（build 106）更新内容：

1. 快闪识图支持截取当前播放帧：点击识图时读取当前视频播放进度并精确抽帧，不再只取视频第一帧；识图 Sheet 同步标注截帧时间。
2. 识图结果 Sheet 原生重构：采用系统 NavigationStack 与分组 List，统一原生导航标题、取消/搜索工具栏按钮、半屏/全屏拖拽与系统语义色，交互与视觉更贴近 iOS 原生规范。
3. 识图搜索范围扩展至 JAV 与 LTX：识别番号后可同时检索 JAV 全站索引与 LTX 本地目录，结果按「JAV 搜索结果」「LTX 搜索结果」分组展示，并支持直接进入对应详情页。
4. 版本与构建号递增至 0.9.10（106），更新说明统一采用序号列表并润色文案。
验证：源码门禁 12/0、构建门禁 2/0、行为门禁 1548/0，Release 编译 0 warning / 0 error；真机验收未执行（realDeviceVerified=false，sheetRuntimeVerified=false，searchScopeRuntimeVerified=false）。

App 内“检查更新”读取仓库根的 `MOMUpdate.json`；同版本号时按 `build` → `source_hash` 判定内容更新。
