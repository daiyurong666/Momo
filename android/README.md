# MOM Android 更新通道

本目录为 MOM Android 版独立更新通道，**不修改仓库根目录 iOS 使用的 `MOMUpdate.json` / `ReleasePlan.json`**，避免破坏 iOS 更新链路。

- 最新版本：0.26.0（build 26）
- 更新清单：android/MOMUpdate.json
- Release：[android-v0.26.0](https://github.com/daiyurong666/Momo/releases/tag/android-v0.26.0)
- APK：https://my.feishu.cn/file/KX5ibY3k0oDHsSxiVJmcDYPl6Ae
- 源码 ZIP：https://my.feishu.cn/file/PvsIbuiXvoGkw2xBOODckdLX6kh
- 验收报告：https://my.feishu.cn/file/CwJib5CYfoOYEjxLwfucEvsR6me
- APK SHA-256：`758c1176a44d8db7e47e7df645cdd6902d8bec3f7fe23786f99ac1045e87b085`
- 源码 ZIP SHA-256：`31994c64a1093d87323364720a1bfacae7aac6596b7b18c386896d1216d4a239`

## 更新内容

MOM Android 0.26.0（build 26）更新内容：
1. 修复全部 11 项 P0 功能缺口：PikPak 统一文件源入口、本地媒体导入、115 凭证导入、ONE 整月日历/远程配置/完整评论、JAV 磁力面板与 JPVR 直出播放、Hub 喜欢、Peach 封面裁切与剧照、在线字幕落盘、播放器手势/视频信息/切线路。
2. 修复全部 6 项 P1 差异：买瓜分享页面、账本备份列表与导入恢复、媒体库已刮削/未刮削/全部入口、刮削配置项补齐、浅色/深色应用图标随系统外观切换、系统分享与本地文件选择链路。
3. 对齐界面视觉：卡片圆角统一为 22、操作按钮改为胶囊圆角，设计 token 与 Swift 源工程保持一致；补齐浅色图标资源并保留深色夜间图标。
4. 修复编译期问题并完成 Debug/Release 构建与静态检查：宿主单测、UiUi-only 守卫、Peach 网关 64 项、两阶段构造守卫全部通过。
5. 经代理完成实网采样：订阅拉取 104 个节点；Flash 50/50 封面与播放、黄果 50/50、JAV 封面 50/50 播放 39/50、ONE 封面 50/50 播放 12/50；真实 Hub 订阅因缺少登录密钥未验收，真机交互未验收。

## 验证边界

- 已执行：静态检查、Debug/Release 构建、host 代理实网采样、离线 20 包 Hub 导入探针。
- 未执行：Android 真机点击/渲染/MediaPlayer 首帧验收；真实 Hub 订阅 20 个导入（缺少登录密钥，接口返回 401）。
