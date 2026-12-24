MOM iOS 客户端公开更新仓库。

- 当前版本：0.11.1（内部构建号 128）
- 安装包：[MOM-0.11.1.ipa](https://github.com/daiyurong666/Momo/releases/download/v0.11.1/MOM-0.11.1.ipa)
- 飞书安装包：[MOM-0.11.1.ipa](https://my.feishu.cn/file/OWeXbds5yoE2ZDxokBDcqLCv6Jd)
- 实测报告：[MOM-0.11.1-实测报告.md](https://my.feishu.cn/file/PmbObxqyLowo5XxEVmPc0hM16bh)
- 源码包：[MOM 0.11.1 源码.zip](https://my.feishu.cn/file/XLnPb3wHxoGE09xlqXAcpNK26ch)
- 实测 JSON：[MOM-0.11.1-实测报告.json](https://my.feishu.cn/file/CGRYb3RqFoeJs4xtAS0cS5SN6wb)
- qu.ax 镜像：[MOM-0.11.1.ipa.zip](https://qu.ax/x/X4Us2.zip)（Referer：https://qu.ax/X4Us2）
- Release：[v0.11.1](https://github.com/daiyurong666/Momo/releases/tag/v0.11.1)
- IPA SHA-256：`50a8a9191fe0530de6e55620b3e2b39a912b1753493170585c3024efbcc8e379`
- 源码指纹：`39fb9ca747402544a48faf37ff4093bc9ee11f8e2e548f1cfdc57aa30fbe5468`

MOM 0.11.1 更新内容：
1. 动态背景升级为流动极光：根据每次冷启动随机强调色生成对应极光，红色启动时为健身红、玫粉与电光青极光，绿色启动时为健身绿、荧光青柠与紫罗兰极光，主色更醒目、对比更清晰。
2. 极光由五条远近、速度、波长各不相同的帘幕交织而成，光脊持续漂移、光幕向下垂落、竖向光柱明灭流动，并加入夜空游走辉光与深色星点，观感更精致、流动更明显。
3. 深色模式采用高亮冷启动色与更浓光幕，浅色模式自动改用同色系深一阶颜色与更柔浓度，两种模式都保持通透与可读性。
4. 关闭动态背景、开启减弱动态效果时保留当前主题的静态极光；页面不可见、退到后台、扫描/刮削与缩放转场期间自动暂停，返回后继续流动。
5. 极光画布改为 Canvas 直接绘制，移除旧 4×4 MeshGradient，iOS 15 及以上均可显示；短暂进入 inactive 状态时不会停止流动。

App 内“检查更新”读取仓库根的 `MOMUpdate.json`；同版本号时按 `build` → `source_hash` 判定内容更新。