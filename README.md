MOM iOS 客户端公开更新仓库。

- 当前版本：0.11.5（内部构建号 132）
- 安装包：[MOM-0.11.5.ipa](https://github.com/daiyurong666/Momo/releases/download/v0.11.5/MOM-0.11.5.ipa)
- 飞书安装包：[MOM-0.11.5.ipa](https://my.feishu.cn/file/JDuWb0qz5o6Jexx0JZFceYFX64z)
- 实测报告：[MOM-0.11.5-实测报告.md](https://my.feishu.cn/file/X2EKbTGygol0rGxJvDJc6hU26se)
- 源码包：[MOM 0.11.5 源码.zip](https://my.feishu.cn/file/EUFlbPMsToIS3Kx12g8c7oQR6lh)
- 实测 JSON：[MOM-0.11.5-实测报告.json](https://my.feishu.cn/file/Fpobb9izKoGhUBxAr5icpqef6Yc)
- qu.ax 镜像：[MOM-0.11.5.ipa.zip](https://qu.ax/x/1qgRe.zip)（Referer：https://qu.ax/1qgRe）
- Release：[v0.11.5](https://github.com/daiyurong666/Momo/releases/tag/v0.11.5)
- IPA SHA-256：`58cd6564977f79a550b101fa2597be2c584cc1831dae69557f8821380419981c`
- 源码指纹：`8fbc1dbf0c35e0fea235b0d20c9ba3053e43b5896a4bb60146344924a37715ad`

MOM 0.11.5 更新内容：
1. 新增 5 款动态背景：在「设置 → 外观 → 动态背景风格」中新增「北极光」「粒子射线」「渐变字符」「颗粒渐变」「液态金属」，与「流动渐变」「虹彩流光」共同组成 7 款可选动态背景，并分别适配浅色与深色模式。
2. 动态背景选择全新升级：改为可滚动的两列实时缩略图网格，7 款背景都以动态画面预览；选中项显示强调色描边与勾选角标，点击即可立即切换。
3. 修复动态背景不动：全部改用主线程 CADisplayLink 统一动画时钟驱动 SwiftUI Canvas，移除对系统时间线调度和运行时 Metal 着色器编译的依赖；7 款背景与缩略图都会持续运动。
4. 完善暂停与恢复：保留减弱动态效果静态帧、后台 / 重任务 / 转场暂停，并在页面重新出现或回到前台时主动同步暂停状态，避免背景定格。

App 内“检查更新”读取仓库根的 `MOMUpdate.json`；同版本号时按 `build` → `source_hash` 判定内容更新。