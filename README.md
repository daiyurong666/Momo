# MOM

MOM iOS 客户端公开更新仓库。

- 当前版本：0.10.3（内部构建号 111）
- 安装包：[MOM-0.10.3.ipa](https://github.com/daiyurong666/Momo/releases/download/v0.10.3/MOM-0.10.3.ipa)
- 飞书安装包：[MOM-0.10.3.ipa](https://my.feishu.cn/file/W9SUbL7qlobgWvx9VBQcDmsE6Ld)
- 实测报告：[MOM-0.10.3-实测报告.md](https://my.feishu.cn/file/Kj02bCoXuoKCd3xEKmBc9AdV6Cf)
- 源码包：[MOM 0.10.3 源码.zip](https://my.feishu.cn/file/E8lEbuHtdouWMSxVMUKcQv5D6xg)
- 实测 JSON：[MOM-0.10.3-实测报告.json](https://my.feishu.cn/file/ScfrbRoPboQtldxB08ScLHaR6Bc)
- Release：[v0.10.3](https://github.com/daiyurong666/Momo/releases/tag/v0.10.3)
- IPA SHA-256：`8aaa6b43a64ac470995c94f80cf9eabeb212182233175702f08876a5fddcee9c`
- 源码指纹：`be2288b7e8488d7907a8dff62105403e2aa0977ed49a0d9ab254691a1d37eb49`

MOM 0.10.3 更新内容：

1. 发现-订阅的 BOX 源进入后直达封面列表，列表页与详情页统一使用动态背景。
2. 修复 BOX 源封面不显示问题，兼容多种封面字段、协议相对地址与封面封装，并优化封面比例与加载占位。
3. 系统文件管理器分享或“用其他应用打开” .json / .enc / .js 文件时显示 MOM，导入后自动识别 BOX 或 Hub 订阅并跳转提示。

App 内“检查更新”读取仓库根的 `MOMUpdate.json`；同版本号时按 `build` → `source_hash` 判定内容更新。
