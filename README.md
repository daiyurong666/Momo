MOM iOS 客户端公开更新仓库。

- 当前版本：0.11.2（内部构建号 129）
- 安装包：[MOM-0.11.2.ipa](https://github.com/daiyurong666/Momo/releases/download/v0.11.2/MOM-0.11.2.ipa)
- 飞书安装包：[MOM-0.11.2.ipa](https://my.feishu.cn/file/RicJbaK3iozPzcxArWHcEX2i6Wg)
- 实测报告：[MOM-0.11.2-实测报告.md](https://my.feishu.cn/file/BOthbf0oLo6kTHx7EoHc0Khe6Od)
- 源码包：[MOM 0.11.2 源码.zip](https://my.feishu.cn/file/VdHvb3JdEosvUVxerX5cnK296qb)
- 实测 JSON：[MOM-0.11.2-实测报告.json](https://my.feishu.cn/file/NQDAbZFnzoK7ulxVmY4cnXoY6ig)
- qu.ax 镜像：[MOM-0.11.2.ipa.zip](https://qu.ax/x/ieZKp.zip)（Referer：https://qu.ax/ieZKp）
- Release：[v0.11.2](https://github.com/daiyurong666/Momo/releases/tag/v0.11.2)
- IPA SHA-256：`bc221412258da147960972b55d4a37b6bdaa00f62570085b193a8e54e10d2e6f`
- 源码指纹：`d5eaee0d263471376b0eb366162a7c06cd1bf61a96c1a1790ed391f0eca7acb2`

MOM 0.11.2 更新内容：
1. 重做动态背景为真实极光竖帘：四条高低错落的极光幕帘从明亮起伏的底边向上生长，密集竖向光柱随褶皱明灭、左右弯曲飘动，不再是横向色带。
2. 大幅加快极光流动：底边横向翻涌约 54～78pt/s，褶皱流动约 38～51pt/s，半秒内底边位移约 32～52pt，肉眼即可看到极光持续翻涌。
3. 冷启动配色继续一一对应：红色启动为主色红/玫粉幕帘与电光青副帘，绿色启动为荧光绿/青柠幕帘与紫罗兰副帘；深色模式叠加发光与星空，浅色模式改用深阶同色系通透水彩感。
4. 修复动态背景可能不动的问题：时间线首帧不再处于暂停态，暂停恢复时重建时间线；原生 Sheet、关闭开关、减弱动态效果、重任务/转场/后台暂停等行为保持不变。

App 内“检查更新”读取仓库根的 `MOMUpdate.json`；同版本号时按 `build` → `source_hash` 判定内容更新。