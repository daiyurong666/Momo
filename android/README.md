# MOM Android 更新通道

本目录为 MOM Android 版独立更新通道，**不修改仓库根目录 iOS 使用的 `MOMUpdate.json` / `ReleasePlan.json`**，避免破坏 iOS 更新链路。

- 最新版本：0.4.3（build 7）
- 更新清单：android/MOMUpdate.json
- Release：[android-v0.4.3](https://github.com/daiyurong666/Momo/releases/tag/android-v0.4.3)
- APK：https://github.com/daiyurong666/Momo/releases/download/android-v0.4.3/UiUiShell-Android-0.4.3-release.apk
- 源码 ZIP：https://my.feishu.cn/file/LQmibUvHMoLKRLxOSEkc0hLT6dc
- 验收报告：https://my.feishu.cn/file/FGhobPiSWoECsoxPAmscmJ7f6Cb
- APK SHA-256：`7249405b7f32ea8b9b62466a914fdd4181618fcc8db94e0ab729530f37295f1a`
- 源码 ZIP SHA-256：`d3c4f3915f5b72d5239e0c7fc4aa0447c50cea4e9913e4faa33fa9fede85505c`

## 更新内容

MOM Android 0.4.3（build 7）更新内容：
1. 发现页的 JAV 喜欢改为独立保存：喜欢状态会保留，重新打开详情仍会显示。
2. 黄果短剧详情新增选集正序/倒序和自动下一集开关，播完按集号自动接下一集。
3. 设置中的“翻牌来源”调整为“媒体库 / JAV”两种模式，旧设置会自动兼容。
4. 设置新增“过门能力”页面：可查看站点验证状态与刮削源清单，打开验证页、清除单站或全部凭据。
5. 优化黄果短剧详情播放入口与选集切换体验。
6. 版本保持 0.4.3（build 7），本次为同版本更新。

## 版本说明

- 版本保持 0.4.3（build 7），同版本重建；唯一 ABI 为 arm64-v8a。
- 客户端检查更新与下载只走 GitHub Release 资产与 GitHub 可直连镜像，不包含源码资产。
- 真机验收边界：当前构建环境无 adb 设备，真机渲染、交互与实网播放未验收；发现/订阅实网抽样与残留问题见验收报告。
