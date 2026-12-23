# MOM Android 更新通道

本目录为 MOM Android 版独立更新通道，**不修改仓库根目录 iOS 使用的 `MOMUpdate.json` / `ReleasePlan.json`**，避免破坏 iOS 0.9.9 更新链路。

- 最新版本：0.20.0（build 20）
- 更新清单：android/MOMUpdate.json
- Release：[android-v0.20.0](https://github.com/daiyurong666/Momo/releases/tag/android-v0.20.0)
- APK：https://my.feishu.cn/file/YlFTbgPvFoyhVzxf9Evcp5ec66e
- 源码 ZIP：https://my.feishu.cn/file/X2qQbMS1AoQ6FLxk5czcy2bN6ce
- 验收报告：https://my.feishu.cn/file/Ykr6beigcoYiKux7rxacsaaA6Hc
- APK SHA-256：`ff07dadb1e20dbb81674a7edc38ee9a7d3d84da7f5eadcb29eb4c0b2d1f32250`
- 源码 ZIP SHA-256：`238646e5530b556282f7d184f5c3d69030c35f25a095c7cf8f6ddcb1f4710375`

## 更新内容

MOM Android 0.20.0（build 20）更新内容：
1. 新增 HLS 播放列表重写引擎：自动识别播放列表与二进制内容，将普通行及 URI 属性按基准地址改写为本地代理地址，统一输出正确的 Content-Type，并支持 Range 切片与 Base64URL 编解码。
2. 新增任务会话恢复：扫描与刮削过程实时写入断点，应用重启后在媒体库首页提示上次未完成的进度，支持一键恢复或丢弃，同进程内不会误触发恢复。
3. 新增女优别名账本：支持别名合并链（最多 8 级并防止成环）、显示名设置与手工别名增删，全部本地持久化，并新增别名账本管理页，可查看合并汇总与取消合并。
4. 新增抓取基础能力：补齐 robots.txt 分组解析、最长路径匹配与抓取延迟控制，HTML 链接提取与 URL 规范化（域名/扩展名过滤、拒绝非 HTTP 协议），以及支持 Cache-Control、ETag/304 与 LRU 淘汰的 HTTP 响应缓存。
5. 媒体库首页新增会话恢复卡片与「恢复上次任务 / 丢弃会话」按钮，并接入「别名账本」入口；版本与构建号递增至 0.20.0（20），宿主机 39 个测试函数全过、静态检查 5/5、干净重建成功；真机、实网抓取与播放网关验收尚未执行，按用户要求不移植 DJu。

## 已同步 Release 历史

- 0.20.0（build 20）：Peach 工具层补全 / 会话恢复 / 别名账本 / robots / 链接提取 / 响应缓存
- 0.19.0（build 19）：Peach 115 产物上传 / 截帧识图 / 翻牌抽选
- 0.18.0（build 18）：Peach 媒体库 / NFO / 扫描 / 刮削
- 0.17.0（build 17）：Peach 115 账号 / 登录 / 签名 / 云播
- 0.16.0（build 16）：MOMHub 运行时与播放（补同步 GitHub Release）

每次发布将版本计划写入 `android/releases/<version>.json` 并更新 `android/MOMUpdate.json`，`.github/workflows/publish-android-release.yml` 会创建或更新对应 GitHub Release。
