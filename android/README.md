# MOM Android 更新通道

本目录为 MOM Android 版独立更新通道，**不修改仓库根目录 iOS 使用的 `MOMUpdate.json` / `ReleasePlan.json`**，避免破坏 iOS 0.9.9 更新链路。

- 最新版本：0.19.0（build 19）
- 更新清单：android/MOMUpdate.json
- Release：[android-v0.19.0](https://github.com/daiyurong666/Momo/releases/tag/android-v0.19.0)
- APK：https://my.feishu.cn/file/SNMRbVUSaok7fqxg1Y4cj7xg6jb
- 源码 ZIP：https://my.feishu.cn/file/DFIVb83H9oUQ10xensuctBpp6Ff
- 验收报告：https://my.feishu.cn/file/Q420bCMW8op7WvxAG11cTHIO6uh
- APK SHA-256：`fe53bda18c1a813a2738f43e3fb84badad8babef8322c32c00f079030c1db655`
- 源码 ZIP SHA-256：`78bd230c6cd7eb78bbe58902d7bcf5d55641daad8eacf813dcc5ca67e80a7d92`

## 更新内容

MOM Android 0.19.0（build 19）更新内容：
1. 新增 115 产物上传队列：刮削完成后自动入队，按番号归档目录、同名文件跳过、逐文件断点续传并共享 OSS 票据，遇到 405/429 自动熔断 30 秒，支持续传全部、失败重试、停止保留断点与清除已完成。
2. 新增本地视频截帧识图：按 4 个时间比例抽帧并上传 avscan.cc，解析番号、置信度与相似度摘要，帧图与识图记录本地持久化，可在条目详情页一键触发「识图找番号」。
3. 新增翻牌抽选：仅从 115 已刮削且有封面的条目中随机抽取，自动避开上一轮结果，抽选历史最多保留 20 轮，支持查看详情与清空历史。
4. 新增 UiUi 上传队列页、翻牌抽选页、识图记录页，并在媒体库首页、条目详情页与发现页接入对应入口。
5. 版本与构建号递增至 0.19.0（19），宿主机单测 38 个测试函数全过、静态检查 5/5、干净重建成功；真机、115 实网上传与 avscan.cc 实网识图验收未执行。

## 已同步 Release 历史

- 0.19.0（build 19）：Peach 115 产物上传 / 截帧识图 / 翻牌抽选
- 0.18.0（build 18）：Peach 媒体库 / NFO / 扫描 / 刮削
- 0.17.0（build 17）：Peach 115 账号 / 登录 / 签名 / 云播
- 0.16.0（build 16）：MOMHub 运行时与播放（补同步 GitHub Release）

每次发布将版本计划写入 `android/releases/<version>.json` 并更新 `android/MOMUpdate.json`，`.github/workflows/publish-android-release.yml` 会创建或更新对应 GitHub Release。
