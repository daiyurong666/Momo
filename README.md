# MOM

MOM iOS 客户端公开更新仓库。

- 当前版本：0.10.14（内部构建号 122）
- 安装包：[MOM-0.10.14.ipa](https://github.com/daiyurong666/Momo/releases/download/v0.10.14/MOM-0.10.14.ipa)
- 飞书安装包：[MOM-0.10.14.ipa](https://my.feishu.cn/file/F8xEbCJpQoa0vJxxunPc5ign6kh)
- 实测报告：[MOM-0.10.14-实测报告.md](https://my.feishu.cn/file/BJxobHK3uo1ydrxwA7Xc8t2R6me)
- 源码包：[MOM 0.10.14 源码.zip](https://my.feishu.cn/file/CDWZb35YYoHbrXxfmLSch5ku6Bf)
- 实测 JSON：[MOM-0.10.14-实测报告.json](https://my.feishu.cn/file/KUaKbVqyMoUjzzxmDV8cSzE366c)
- qu.ax 镜像：[MOM-0.10.14.ipa.zip](https://qu.ax/x/80aBj.zip)（Referer：https://qu.ax/80aBj）
- Release：[v0.10.14](https://github.com/daiyurong666/Momo/releases/tag/v0.10.14)
- IPA SHA-256：`191ae0105574bcc9a9f76d97c35ac9714f5002b72ec2e2dd52f07b5f44ba2396`
- 源码指纹：`81c00824922f263852e28573f03a62eb523f770571d2f9662fb0ca33f51bc0b8`

MOM 0.10.14 更新内容：
1. 媒体库首页三张翻牌卡按 0.6.0 原实现恢复各自轮换：恢复 30fps 时间线、±4pt 正弦浮动与中间卡锚定翻牌过渡，三张卡按各自节奏交替翻转。
2. 动态背景重做为 4×4 网格流动：冷启动红/绿主色与高对比副色在画布上持续游走、交融与分离，约 7 秒完成一轮明显起伏；转场、后台与重任务时自动暂停，减弱动态效果时保持静态。
3. 全局彩色功能图标升级荧光填充：深色模式用更亮的荧光色、浅色模式用同色系深一档，叠加顶部灯管高光、内沿亮边与同色外发光；亮色底配纯黑前景、深色底配纯白前景，深浅模式均保持高对比可读。
4. 既有订阅源详情比例封面、深浅模式图标文字修复与液态玻璃一致性能力全部保留，源码质量、构建质量与行为门禁复验通过。

App 内“检查更新”读取仓库根的 `MOMUpdate.json`；同版本号时按 `build` → `source_hash` 判定内容更新。
