# MOM

MOM iOS 客户端公开更新仓库。

- 当前版本：0.10.12（内部构建号 120）
- 安装包：[MOM-0.10.12.ipa](https://github.com/daiyurong666/Momo/releases/download/v0.10.12/MOM-0.10.12.ipa)
- 飞书安装包：[MOM-0.10.12.ipa](https://my.feishu.cn/file/DDRabhmc6oe82GxIp2BcMlSu6Ue)
- 实测报告：[MOM-0.10.12-实测报告.md](https://my.feishu.cn/file/MdblbZ5Vooh806xN0Qsc0sMx6Cc)
- 源码包：[MOM 0.10.12 源码.zip](https://my.feishu.cn/file/L3k0bbN0SoE2sZxF4BkcNhiY6Ch)
- 实测 JSON：[MOM-0.10.12-实测报告.json](https://my.feishu.cn/file/S6UYbdAjAonMWKxwjMvch4456se)
- qu.ax 镜像：[MOM-0.10.12.ipa.zip](https://qu.ax/x/4HEzK.zip)（Referer：https://qu.ax/4HEzK）
- Release：[v0.10.12](https://github.com/daiyurong666/Momo/releases/tag/v0.10.12)
- IPA SHA-256：`c7cd4cf5beaf10dd7d00712b149ea89d72eb58318b134b8c72f4722a1fd3d8a4`
- 源码指纹：`def87b431d9ba70ffd4fa1c115960fa8bcfebaecea91c43505f7cf317e464ef9`

MOM 0.10.12 更新内容：
1. 抽奖结果庆祝动效修复：飘带、彩带、烟花与星星直接叠加在最大化封面上方展示，不再被封面遮挡，且不遮挡关闭按钮、标题与操作按钮；开启“减弱动态效果”时保留一帧静态庆祝画面。
2. WMPlayer 自动横竖屏与稳定续播：按视频轨真实宽高自动切换横屏或竖屏，切集、切源后重新判定；点击或拖动进度条、快进后稳定自动继续播放。
3. 媒体库首页三张翻牌卡恢复各自轮换动效：移除会吞掉动画事务的全局时间线，改用原生弹簧浮动与翻牌过渡，卡片不足时保持循环轮换，减弱动态效果下使用柔和淡入。
4. 动态背景升级：冷启动随机红色或绿色主色调，并自动搭配高对比副色；重做流场动效，双色块自然交融与分离。
5. 快闪暂停时中央播放图标改为原生液态玻璃样式，浅色与深色模式下均保持清晰可读。

App 内“检查更新”读取仓库根的 `MOMUpdate.json`；同版本号时按 `build` → `source_hash` 判定内容更新。
