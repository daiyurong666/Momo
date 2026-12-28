# MOM Android 更新通道

本目录为 MOM Android 版独立更新通道，**不修改仓库根目录 iOS 使用的 `MOMUpdate.json` / `ReleasePlan.json`**，避免破坏 iOS 更新链路。

- 最新版本：0.4.3（build 7）
- 更新清单：android/MOMUpdate.json
- Release：[android-v0.4.3](https://github.com/daiyurong666/Momo/releases/tag/android-v0.4.3)
- APK：https://github.com/daiyurong666/Momo/releases/download/android-v0.4.3/UiUiShell-Android-0.4.3-release.apk
- 源码 ZIP：https://my.feishu.cn/file/LQmibUvHMoLKRLxOSEkc0hLT6dc
- 验收报告：https://my.feishu.cn/file/FGhobPiSWoECsoxPAmscmJ7f6Cb
- APK SHA-256：`5347eac4ed176fce4daf138ee33cd4841c50832f3d3542720c01c6e60c97cabf`
- 源码 ZIP SHA-256：`2e8a57750c451f832b2829979f5eb5762f1f28e42e9a27a6898977cb201b8027`

## 更新内容

MOM Android 0.4.3（build 7）更新内容：
1. 源广场会显示登录账号昵称，并新增「刷新认证状态」按钮，关注官方频道后可恢复订阅导入。
2. 源广场导入失败时会直接显示具体原因，便于排查。
3. 发现页 JAV 喜欢改为独立保存，重新打开详情仍会保留。
4. 黄果短剧详情支持选集正序/倒序与自动下一集。
5. 设置支持「媒体库 / JAV」翻牌来源与「过门能力」页面。
6. 版本保持 0.4.3（build 7），本次为同版本更新。

## 版本说明

- 版本保持 0.4.3（build 7），同版本重建；唯一 ABI 为 arm64-v8a。
- 客户端检查更新与下载只走 GitHub Release 资产与 GitHub 可直连镜像，不包含源码资产。
- 真机验收边界：当前构建环境无 adb 设备，真机渲染、交互与实网播放未验收；发现/订阅实网抽样与残留问题见验收报告。
