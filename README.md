# MOM

MOM iOS 客户端公开更新仓库。

- 当前版本：0.9.11（内部构建号 107）
- 安装包：[MOM-0.9.11.ipa](https://github.com/daiyurong666/Momo/releases/download/v0.9.11/MOM-0.9.11.ipa)
- 飞书安装包：[MOM-0.9.11.ipa](https://my.feishu.cn/file/W9SUbL7qlobgWvx9VBQcDmsE6Ld)
- 实测报告：[MOM-0.9.11-实测报告.md](https://my.feishu.cn/file/Kj02bCoXuoKCd3xEKmBc9AdV6Cf)
- 源码包：[MOM 0.9.11 源码.zip](https://my.feishu.cn/file/XEvSbv2NUowAIgxrWoWcxSDa6ef)
- 实测 JSON：[MOM-0.9.11-实测报告.json](https://my.feishu.cn/file/ScfrbRoPboQtldxB08ScLHaR6Bc)
- Release：[v0.9.11](https://github.com/daiyurong666/Momo/releases/tag/v0.9.11)
- IPA SHA-256：`f92abac58e3ae11a29c9511c1d91c88264d41ba9bbebf2fdcdb612556a1c66e9`
- 源码指纹：`8845cae1fc81da61264af3b32da0dd2d2d975e86c7f35383bad2c59a6091cf64`

MOM 0.9.11（build 107）更新内容：

1. 识图搜索页启用全屏动态背景：JAV 与 LTX 搜索结果、空态、加载与错误提示均采用透明列表行与透明导航栏，动态背景贯通整个搜索页面。
2. LTX 详情页登录提示位置优化：115 云播与 PikPak 按钮内不再显示「尚未登录」文案，登录状态提示统一移至对应播放按钮下方，未登录时点击按钮仍会弹出登录提示。
3. JAV 正片彻底排除 115 云播：正片选源、线路面板与自动检测仅使用内置五源（JavPlayPro、123AV、PikPak、JavDay、Jable）；115 云播改为独立按钮与独立错误状态，不再改写正片播放源或影响正片报错。
4. JAV 主播放按钮文字可读性优化：改为深一档冷启动强调底搭配白色文字，主按钮、重试、跳转与短评入口统一白色前景，提升对比度。
5. 版本与构建号递增至 0.9.11（107），新增 B745–B745u 共 22 条行为门禁覆盖本轮改动。
验证：源码门禁 12/0、构建门禁 2/0、行为门禁 1570/0，Release 编译 0 warning / 0 error；真机验收未执行（realDeviceVerified=false，dynamicBackgroundRuntimeVerified=false，ltxLoginNoticeRuntimeVerified=false，javPrimaryRuntimeVerified=false）。

App 内“检查更新”读取仓库根的 `MOMUpdate.json`；同版本号时按 `build` → `source_hash` 判定内容更新。
