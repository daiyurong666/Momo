# MOM Android 更新通道

本目录为 MOM Android 版独立更新通道，**不修改仓库根目录 iOS 使用的 `MOMUpdate.json` / `ReleasePlan.json`**，避免破坏 iOS 0.9.9 更新链路。

- 最新版本：0.17.0（build 17）
- 更新清单：android/MOMUpdate.json
- Release：[android-v0.17.0](https://github.com/daiyurong666/Momo/releases/tag/android-v0.17.0)
- APK：https://my.feishu.cn/file/KVmSbqpJuof7Vjxc7A3cXEbH6ff
- 源码 ZIP：https://my.feishu.cn/file/W3j5br5LboyFTpxeOaKcwNS46Mg
- 验收报告：https://my.feishu.cn/file/MH86b22rPofAV0xGbm6cJFAg6sb
- APK SHA-256：`c13ae3531990bd7dc7d88d8b5c16fa7e5d583317c96d4cc000f7a5d07775d8bf`
- 源码 ZIP SHA-256：`039ece35db13e0929a562742d0f9efa01cf967260d227954cd7dacd75f23e326`

## 更新内容

MOM Android 0.17.0（build 17）更新内容：

1. 新增 115 网盘（Peach）账号体系：支持 Cookie、扫码与 10 种客户端身份登录，先校验后保存，多账号可切换、移除并持久化。
2. 新增 m115 签名、Cookie 归一化、downurl 令牌桶与列目录单飞门控，支持 120 秒风控冷却与递增退避。
3. 新增 115 云端目录与云播：目录浏览/上一级/加载更多/挂载当前目录，视频解析 pickcode 并经回环网关播放 HLS/MP4。
4. 版本与构建号递增至 0.17.0（17），宿主机单测 36 个测试函数全过、静态检查 5/5、干净重建成功；真机与 115 实网验收未执行。

## 已同步 Release 历史

- 0.17.0（build 17）：Peach 115 账号 / 登录 / 签名 / 云播
- 0.16.0（build 16）：MOMHub 运行时与播放（补同步 GitHub Release）

每次发布将版本计划写入 `android/releases/<version>.json` 并更新 `android/MOMUpdate.json`，`.github/workflows/publish-android-release.yml` 会创建或更新对应 GitHub Release。
