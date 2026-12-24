# MOM

MOM iOS 客户端公开更新仓库。

- 当前版本：0.10.10（内部构建号 118）
- 安装包：[MOM-0.10.10.ipa](https://github.com/daiyurong666/Momo/releases/download/v0.10.10/MOM-0.10.10.ipa)
- 飞书安装包：[MOM-0.10.10.ipa](https://my.feishu.cn/file/Jxoubcak5opdCnxtFGnc6JLd66c)
- 实测报告：[MOM-0.10.10-实测报告.md](https://my.feishu.cn/file/Qa7Nb9lQEoV5m9xvj3IcExc160g)
- 源码包：[MOM 0.10.10 源码.zip](https://my.feishu.cn/file/EjptbB1f3oJ7DRx4Ajyc0TOX6kc)
- 实测 JSON：[MOM-0.10.10-实测报告.json](https://my.feishu.cn/file/VidfbxGlGoapQBxYGjDc1t956CH)
- qu.ax 镜像：[MOM-0.10.10.ipa.zip](https://qu.ax/x/QU3qW.zip)（Referer：https://qu.ax/QU3qW）
- Release：[v0.10.10](https://github.com/daiyurong666/Momo/releases/tag/v0.10.10)
- IPA SHA-256：`6531cfb8addee89f4fa6223a2dedc1f33a8b9f6119910919c28f9c861b4db528`
- 源码指纹：`d7bc3cbe4753e984850b2dd80c2fd2c748876484b147b8d5cb9054869454df13`

MOM 0.10.10 更新内容：
1. 全项目下载统一接入 GoSpeed 下载引擎：支持直链、单连接、HLS 分片合并、自定义请求头与代理，进度和任务状态统一管理。
2. 下载文件默认保存到 App 本地 Downloads 文件夹（「文件」App 中 MOM → Downloads），不再写入系统相册。
3. 快闪、买瓜视频与图片、One 等下载入口全部改为本地下载，可在「设置 → 本地文件」中查看与管理。
4. 自动迁移旧版下载目录，并移除相册写入权限声明，下载更轻量、更私密。

App 内“检查更新”读取仓库根的 `MOMUpdate.json`；同版本号时按 `build` → `source_hash` 判定内容更新。
