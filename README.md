MOM iOS 客户端公开更新仓库。

- 当前版本：0.11.4（内部构建号 131）
- 安装包：[MOM-0.11.4.ipa](https://github.com/daiyurong666/Momo/releases/download/v0.11.4/MOM-0.11.4.ipa)
- 飞书安装包：[MOM-0.11.4.ipa](https://my.feishu.cn/file/BuKKbtbEno1UVfxfHRockwIC66f)
- 实测报告：[MOM-0.11.4-实测报告.md](https://my.feishu.cn/file/MFo6b2z3Vo00ncxDeX0cXAh261d)
- 源码包：[MOM 0.11.4 源码.zip](https://my.feishu.cn/file/OV1tb8FELofmMZxiL28cuMxB6Ub)
- 实测 JSON：[MOM-0.11.4-实测报告.json](https://my.feishu.cn/file/MOuBbf2kEoqx6gxX24dcmeqR6xg)
- qu.ax 镜像：[MOM-0.11.4.ipa.zip](https://qu.ax/x/kkzNF.zip)（Referer：https://qu.ax/kkzNF）
- Release：[v0.11.4](https://github.com/daiyurong666/Momo/releases/tag/v0.11.4)
- IPA SHA-256：`63eb7ca6a08b056849558fbb92e34a760857d3034840d651e63eda4288dc062b`
- 源码指纹：`6301a3ff1f17e97e8dcc0f7c1f7d8838cccf5a0d7275fddff88c88d6fd5391ca`

MOM 0.11.4 更新内容：
1. 设置新增动态背景风格选择：在「设置 → 外观 → 动态背景风格」中并排查看两张实时动态缩略图，点击即可切换，无需重启页面。
2. 新增「虹彩流光」动态背景：完整移植 Iridescence 实时着色器，珀彩折射波纹持续流动，并分别适配浅色与深色模式的底色、亮度与对比度。
3. 保留「流动渐变」并设为默认：原柔光粉彩云团效果与升级前保持一致，老版本升级后观感不变。
4. 完善细节体验：缩略图实时预览并显示选中描边与轻触反馈，延续减弱动态效果静态帧、关闭开关回退基色，以及重任务、转场与后台返回后的暂停恢复。

App 内“检查更新”读取仓库根的 `MOMUpdate.json`；同版本号时按 `build` → `source_hash` 判定内容更新。