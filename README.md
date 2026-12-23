# MOM

MOM iOS 客户端公开更新仓库。

- 当前版本：0.10.2（内部构建号 110）
- 安装包：[MOM-0.10.2.ipa](https://github.com/daiyurong666/Momo/releases/download/v0.10.2/MOM-0.10.2.ipa)
- 飞书安装包：[MOM-0.10.2.ipa](https://my.feishu.cn/file/W9SUbL7qlobgWvx9VBQcDmsE6Ld)
- 实测报告：[MOM-0.10.2-实测报告.md](https://my.feishu.cn/file/Kj02bCoXuoKCd3xEKmBc9AdV6Cf)
- 源码包：[MOM 0.10.2 源码.zip](https://my.feishu.cn/file/XEvSbv2NUowAIgxrWoWcxSDa6ef)
- 实测 JSON：[MOM-0.10.2-实测报告.json](https://my.feishu.cn/file/ScfrbRoPboQtldxB08ScLHaR6Bc)
- Release：[v0.10.2](https://github.com/daiyurong666/Momo/releases/tag/v0.10.2)
- IPA SHA-256：`85b2b6a215413d58ef6dcde6712b7296b0850901ff29e7c694768f02ee7b04ed`
- 源码指纹：`e532892ba7fb8962d3caeb341c4cf6ca725216505321ee439156ded13af3154f`

MOM 0.10.2 更新内容：

1. 修复 WeBox 加密订阅导入：在「发现 - 订阅」中选择 .enc 文件后，自动识别并解密 WeBox 加密脚本，完成订阅安装。
2. 修复 BOX 模块运行时资源加载：成品包内 WeBox 运行时与解密密钥现可正确读取，BOX 订阅导入与播放链路恢复正常。
3. 对齐 WeBox 加密格式校验：完善 WBXJS 加密容器识别、空白处理与长度边界校验，并保留不支持的版本提示。

App 内“检查更新”读取仓库根的 `MOMUpdate.json`；同版本号时按 `build` → `source_hash` 判定内容更新。
