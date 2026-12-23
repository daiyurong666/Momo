# MOM

MOM iOS 客户端公开更新仓库。

- 当前版本：0.10.4（内部构建号 112）
- 安装包：[MOM-0.10.4.ipa](https://github.com/daiyurong666/Momo/releases/download/v0.10.4/MOM-0.10.4.ipa)
- 飞书安装包：[MOM-0.10.4.ipa](https://my.feishu.cn/file/FhDQbrtBiosbV5xmgOdcdG0n6Tg)
- 实测报告：[MOM-0.10.4-实测报告.md](https://my.feishu.cn/file/XmYTbeNKXoPDAoxAnPqc8nUR6ci)
- 源码包：[MOM 0.10.4 源码.zip](https://my.feishu.cn/file/Xc0YbbiquoZoUBxd4o7cB3Sx6Ue)
- 实测 JSON：[MOM-0.10.4-实测报告.json](https://my.feishu.cn/file/SfmDbotUroKO6exYYikcjl2Z6kc)
- Release：[v0.10.4](https://github.com/daiyurong666/Momo/releases/tag/v0.10.4)
- IPA SHA-256：`f83cbd6c252de3f047d2a24d27ac2985b8f6ac0eab25630f09f50f4cc5e79e2d`
- 源码指纹：`06d8711d577760d0800f7b65430d49ff4760eec6549cbddf7e642ca89e208e3c`

MOM 0.10.4 更新内容：

1. BOX 订阅封面列表与详情页复用 Hub 同款界面，搜索、分类、双列瀑布流、动态背景与详情布局全面统一。
2. 优化 BOX 封面加载链路，兼容多字段封面与请求头、解码参数，并接入 Hub 图片加载缓存。
3. 重构应用启动与场景生命周期，修复通过系统文件管理器分享或“用其他应用打开” .json / .enc / .js 订阅文件后 MOM 无响应的问题。
4. 新增分享导入全链路诊断日志，并清理 .js 文档类型冲突，提升系统文件关联与导入排查效率。

App 内“检查更新”读取仓库根的 `MOMUpdate.json`；同版本号时按 `build` → `source_hash` 判定内容更新。
