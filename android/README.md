# MOM Android 更新通道

本目录为 MOM Android 版独立更新通道，**不修改仓库根目录 iOS 使用的 `MOMUpdate.json` / `ReleasePlan.json`**，避免破坏 iOS 0.9.9 更新链路。

- 最新版本：0.22.0（build 22）
- 更新清单：android/MOMUpdate.json
- Release：[android-v0.22.0](https://github.com/daiyurong666/Momo/releases/tag/android-v0.22.0)
- APK：https://my.feishu.cn/file/NvmkbRe9Koh9y1xe8Tpc3LLH6Ah
- 源码 ZIP：https://my.feishu.cn/file/I1JGbyEtKo6rOkxK310czXEY6ae
- 验收报告：https://my.feishu.cn/file/G9c7b8ds4o7D0pxz3ldcPWGS6pg
- APK SHA-256：`cebb02018115bda2f8a6ab0b5ad4da52c68adcb123177e66f8cb28950074e72b`
- 源码 ZIP SHA-256：`54183ba67115b5f2af28206c022588c85db1630b2d368e4ca222716f72c03ad5`

## 更新内容

MOM Android 0.22.0（build 22）更新内容：
1. 新增 Peach 专用播放回环网关：仅本机 127.0.0.1 监听，为每条 115 云播线路签发独立租约，统一携带 UA、Referer、Cookie 等请求头回源，跨重定向不丢头。
2. HLS 播放全面增强：自动改写嵌套清单、密钥 URI、初始化分片与相对分片为租约短路由，支持 32 MB 缓存、瞬时失败自动重试 2 次、端口失效自动重建监听。
3. 普通 MP4/TS 流式透传保留 Range/206/Content-Range 与 HEAD，拖动进度条无需整段重下；非清单媒体并发拉流互不阻塞。
4. 115 云播与媒体库云播统一切换至 Peach 网关，媒体库首页与 115 云播状态区实时显示网关端口、会话与缓存占用。
5. 本版升级至 0.22.0（build 22），宿主机 40 个 C++ 测试函数全过、Java 网关集成测试 59 项全过、静态检查 6/6、干净重建成功；真机播放与 115 实网请求验收尚未执行，按用户要求不移植 DJu。

## 已同步 Release 历史

- 0.22.0（build 22）：Peach 播放回环网关 / HLS 改写 / Range 流式 / 云播接入
- 0.21.0（build 21）：Peach 女优资料链路 / 人物汇索引 / 女优头像库 / 女优资料页
- 0.20.0（build 20）：Peach 工具层补全 / 会话恢复 / 别名账本 / robots / 链接提取 / 响应缓存
- 0.19.0（build 19）：Peach 115 产物上传 / 截帧识图 / 翻牌抽选
- 0.18.0（build 18）：Peach 媒体库 / NFO / 扫描 / 刮削
- 0.17.0（build 17）：Peach 115 账号 / 登录 / 签名 / 云播
- 0.16.0（build 16）：MOMHub 运行时与播放（补同步 GitHub Release）

每次发布将版本计划写入 `android/releases/<version>.json` 并更新 `android/MOMUpdate.json`，`.github/workflows/publish-android-release.yml` 会创建或更新对应 GitHub Release。
