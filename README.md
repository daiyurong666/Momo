# MOM

MOM iOS 客户端公开更新仓库。

- 当前版本：0.10.17（内部构建号 125）
- 安装包：[MOM-0.10.17.ipa](https://github.com/daiyurong666/Momo/releases/download/v0.10.17/MOM-0.10.17.ipa)
- 飞书安装包：[MOM-0.10.17.ipa](https://my.feishu.cn/file/LEylb5YecohZafxwQEkcrd1w6bf)
- 实测报告：[MOM-0.10.17-实测报告.md](https://my.feishu.cn/file/EtdcbhrUPo4FRexU2cIc2vn069c)
- 源码包：[MOM 0.10.17 源码.zip](https://my.feishu.cn/file/EquNbkQOOot4CsxtXp7cPxPN6Mb)
- 实测 JSON：[MOM-0.10.17-实测报告.json](https://my.feishu.cn/file/UxVqbnLUxoDmqxxtMVmcvhGU6Fd)
- qu.ax 镜像：[MOM-0.10.17.ipa.zip](https://qu.ax/x/oDqh1.zip)（Referer：https://qu.ax/oDqh1）
- Release：[v0.10.17](https://github.com/daiyurong666/Momo/releases/tag/v0.10.17)
- IPA SHA-256：`ac9aa64e25a6cb07980f78773ebd5757681242508ff4c1f0efba13775f0b32de`
- 源码指纹：`24c3ddec6b6eea45d2c2436291f3be68000d891f07e9084ff55c96ac117dad36`

MOM 0.10.17 更新内容：
1. 媒体库「立即开抽」上方三张封面卡改用 SwiftUI 原生弹簧动画，三张卡各自异步上下浮动：每张卡独立随机目标位移（±5～11pt）、随机响应时长与阻尼，回弹节奏完全独立，不再共用固定正弦时间线；开启减弱动态或页面不可见时立即归零。
2. 三张卡片各自独立随机更换卡面：三个槽位分别按 4.2～8.0 秒随机间隔挑选下一张卡（优先避开另外两张当前展示的卡），各自随机左右方向 3D 翻转并以原生弹簧回弹，媒体库与 JAV 两种翻牌来源同样生效。
3. WMPlayer 页面按钮改用 iOS 26 原生 UIKit 液态玻璃按钮（UIButton.Configuration.glass()），圆形按钮、恢复缩放胶囊、画面尺寸菜单与 AirPlay 玻璃底座全部按按钮真实 34pt 尺寸由系统绘制玻璃透镜、高光与按压回弹；浅色/深色模式统一为原生液态玻璃，不再依赖 SwiftUI ButtonStyle 的尺寸推断。
4. 按钮图标随深浅模式自适应：使用动态 UIColor.label，浅色模式原生黑、深色模式原生白，并同步 App 内深浅主题；快闪暂停页面中央 72pt 播放指示器同步换用 UIKit 原生玻璃圆片。

App 内“检查更新”读取仓库根的 `MOMUpdate.json`；同版本号时按 `build` → `source_hash` 判定内容更新。
