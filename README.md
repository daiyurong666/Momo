MOM iOS 客户端公开更新仓库。

- 当前版本：0.10.18（内部构建号 126）
- 安装包：[MOM-0.10.18.ipa](https://github.com/daiyurong666/Momo/releases/download/v0.10.18/MOM-0.10.18.ipa)
- 飞书安装包：[MOM-0.10.18.ipa](https://my.feishu.cn/file/PuAbbzJ26oRb2Ix89EpcID5c6Wl)
- 实测报告：[MOM-0.10.18-实测报告.md](https://my.feishu.cn/file/Etu5bqbyXojUzkxhTdgcYdoT6Wb)
- 源码包：[MOM 0.10.18 源码.zip](https://my.feishu.cn/file/CtmzbP5qNoChcyxnHGgcvrIa6RR)
- 实测 JSON：[MOM-0.10.18-实测报告.json](https://my.feishu.cn/file/Lr7bbuZiCoFexKxLtQNcDzvi6Ne)
- qu.ax 镜像：[MOM-0.10.18.ipa.zip](https://qu.ax/x/jApit.zip)（Referer：https://qu.ax/jApit）
- Release：[v0.10.18](https://github.com/daiyurong666/Momo/releases/tag/v0.10.18)
- IPA SHA-256：`5fe96818c170d59d6cd5d0d20411518d581d47bd44f8d301636f2b60d75e1e26`
- 源码指纹：`7899f1407ee0c852c0c35aacd561a27b5626cfe38c8fcdf45b3ddceb9b24a878`

MOM 0.10.18 更新内容：
1. 重构媒体库三张封面卡动效：改用独立动画引擎 + TimelineView 逐帧计算，三张卡各自按随机振幅、响应与阻尼做原生弹簧上下浮动；移除了场景状态、刷新打断和隐式动画事务等失效路径，入库数量变化不再打断轮换。
2. 三张卡各自随机更换卡面：每张卡独立按 4.2～8.0 秒随机间隔挑卡（优先避开另两张当前卡面），随机左右方向 3D 翻转后弹簧回弹；媒体库与 JAV 翻牌来源均生效。
3. 修复卡池变化后残留旧卡面的问题：卡池收缩或来源切换时自动剔除失效卡面并补位，避免点到已不存在的影片。
4. WMPlayer 按钮统一为 iOS 原生 44pt 点击区：圆形按钮 44×44（图标 18pt），恢复缩放按钮 88×44，画面尺寸菜单与 AirPlay 均为 44×44，并收紧顶底栏间距防窄屏溢出。
5. WMPlayer 按钮深浅模式统一 UIKit 原生玻璃底座：iOS 26+ 使用系统原生液态玻璃按钮，旧系统使用系统模糊材质兜底；图标和文字使用动态系统前景色，浅色黑、深色白，切换主题时同步刷新。

App 内“检查更新”读取仓库根的 `MOMUpdate.json`；同版本号时按 `build` → `source_hash` 判定内容更新。
