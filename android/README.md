# MOM Android 更新通道

本目录为 MOM Android 版独立更新通道，**不修改仓库根目录 iOS 使用的 `MOMUpdate.json` / `ReleasePlan.json`**，避免破坏 iOS 更新链路。

- 最新版本：0.29.0（build 29）
- 更新清单：android/MOMUpdate.json
- Release：[android-v0.29.0](https://github.com/daiyurong666/Momo/releases/tag/android-v0.29.0)
- APK：https://my.feishu.cn/file/A0nqbIsnGolG1explgCclhtC6Db
- 源码 ZIP：https://my.feishu.cn/file/O0p7ba0wgou13txvRQgcIWUU68c
- 验收报告：https://my.feishu.cn/file/CoRwbTkLWotkupxYlc6chvGy6se
- APK SHA-256：`04a2e7a31def553b2507c7766fefd714c1f40db37ea6bcc8ba7b74f13b749f70`
- 源码 ZIP SHA-256：`ab180cbdf837d9aefcf02fe79733464549b0337663d0985623752b0f753c6892`

## 更新内容

MOM Android 0.29.0（build 29）更新内容：
1. 对齐 MOM 0.10.17 底栏与订阅体系：底栏调整为媒体库、快闪、ONE、订阅、设置五项，发现页专注模块入口；订阅页拆分 Hub JSON 与 BOX WeBox 两个独立分区，支持导入、打开、详情、分享与删除确认。
2. 新增 MOMBox 独立订阅模块：内置 QuickJS 运行时与 WeBox 官方脚本，支持目录浏览、筛选、分页、详情选集与播放入口，支持合集 JSON、单项 JS 与 WBXJS1 加密脚本，数据独立存放在 MOMBox 目录。
3. 播放器与快闪增强：新增适应、铺满、拉伸画面比例切换并按真实视频宽高计算画面区域；快闪识图优先按当前播放位置比例截帧，下载统一写入 Documents/Downloads，支持分享与保存相册。
4. 设置与媒体库补齐：设置页新增本地文件夹浏览、缓存管理、检查更新与默认/深色/浅色图标切换；媒体库继续播放卡片改为读取真实播放进度并可直接打开续播。
5. Hub 站点验证与缓存治理：Hub 详情与来源页新增站点验证入口，帖子频道不再跳过，Cloudflare 403 提示引导验证；新增版本化缓存命名空间并清理旧缓存。
6. 验证与边界：已完成 Release/Debug 构建、宿主机单测、8 项静态检查与 64 项 Peach 网关测试，保持单一 arm64-v8a；当前环境无 adb 设备与模拟器能力，真机启动、图标切换、BOX 播放与站点验证交互尚未真机验收。

## 相对 0.10.17 仍未完全移植

- MOMGoSpeed 仅完成统一下载目录、原子写入与快闪下载接入，尚未实现全套分段队列、HLS 合并入统一队列与断点续传。
- MOMHub 0.10.7 的持久 Cookie Jar、独立 HubSiteAccessView、HubPostDetailView、HubSeriesLinkView、HubWatchStore 尚未逐项拆分移植。
- 快闪识图仍先下载视频后本地截帧，仅新增按当前播放比例优先选帧。
- BOX 线上源、应用图标切换、播放器比例与设置扩展页尚未真机验收。

## 验证边界

- 已执行：静态检查 8/8、host 单测、Peach 回环网关 64 项、过门 JS Node VM 单测、Release/Debug 构建、16 KB ELF 对齐、zipalign 与 apksigner 校验。
- 未执行：当前执行环境无 adb 设备、无 `/dev/kvm`、宿主无 `CONFIG_ANDROID_BINDER_IPC`，真机/Waydroid/Android 模拟器安装启动、播放器区域更新、页面交互与 MediaPlayer 首帧均未真机验收。
