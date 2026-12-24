# MOM

MOM iOS 客户端公开更新仓库。

- 当前版本：0.10.15（内部构建号 123）
- 安装包：[MOM-0.10.15.ipa](https://github.com/daiyurong666/Momo/releases/download/v0.10.15/MOM-0.10.15.ipa)
- 飞书安装包：[MOM-0.10.15.ipa](https://my.feishu.cn/file/C4ATb0mBUownzUxIb1JcYzwW6Ie)
- 实测报告：[MOM-0.10.15-实测报告.md](https://my.feishu.cn/file/SP5Bb89Vyo5LsOx8s9KcG7aA6Ah)
- 源码包：[MOM 0.10.15 源码.zip](https://my.feishu.cn/file/L69kbf8BOoaSovx9tc4cwCmY6fe)
- 实测 JSON：[MOM-0.10.15-实测报告.json](https://my.feishu.cn/file/L3Z8bZ26XookP1xbmvncAHAr6pD)
- qu.ax 镜像：[MOM-0.10.15.ipa.zip](https://qu.ax/x/8z0Yh.zip)（Referer：https://qu.ax/8z0Yh）
- Release：[v0.10.15](https://github.com/daiyurong666/Momo/releases/tag/v0.10.15)
- IPA SHA-256：`d082419180502d68df1c01c230a2ee6325767d21e374cb460f3672b2908184df`
- 源码指纹：`0ed41d5faed285a8d9f653f28f805b8ffbb658e75771554e13adb0458327ab5f`

MOM 0.10.15 更新内容：
1. 媒体库首页三张翻牌卡整文件重写：升级为 60fps 浮层时间线，保留 ±4pt / 6.4 秒正弦浮动并叠加轻摆与呼吸缩放；翻牌改为显式进度驱动，左右卡绕中间卡锚点翻换，媒体库与 JAV 两种来源都按 3.4 / 4.7 / 6.1 秒独立轮换。
2. 全局功能图标升级通透淡荧光：底染降到 14%–16% 透明度并加入细亮边、薄高光与同色柔光；深色模式用亮粉彩霓虹字形，浅色模式用同色系深饱和字形，深浅模式均清晰可读。
3. WMPlayer 按钮在深浅模式下统一为 iOS 原生液态玻璃：移除强制暗色与自绘 tint、描边、投影，直接使用系统 glassEffect；按钮图标、失败提示、HUD 与 AirPlay 前景随深浅模式自适应。
4. 快闪暂停中心播放按钮改为纯原生液态玻璃：移除自绘 tint、双圈描边与投影，图标随深浅模式自适应，暂停状态更通透统一。

App 内“检查更新”读取仓库根的 `MOMUpdate.json`；同版本号时按 `build` → `source_hash` 判定内容更新。
