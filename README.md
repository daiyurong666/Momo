MOM iOS 客户端公开更新仓库。

- 当前版本：0.11.6（内部构建号 133）
- 安装包：[MOM-0.11.6.ipa](https://github.com/daiyurong666/Momo/releases/download/v0.11.6/MOM-0.11.6.ipa)
- 飞书安装包：[MOM-0.11.6.ipa](https://my.feishu.cn/file/Or0YbEnNEoeexDxRWP6cg0OG6cP)
- 实测报告：[MOM-0.11.6-实测报告.md](https://my.feishu.cn/file/UJp1bk5xHoimlmx4ULVcxniU6fc)
- 源码包：[MOM 0.11.6 源码.zip](https://my.feishu.cn/file/S6mBbc7zJogM1JxzfPqc6Beq6Vg)
- 实测 JSON：[MOM-0.11.6-实测报告.json](https://my.feishu.cn/file/G3J9bPYFwooUIFxPpLycrhMw69g)
- qu.ax 镜像：[MOM-0.11.6.ipa.zip](https://qu.ax/x/NzqbW.zip)（Referer：https://qu.ax/NzqbW）
- Release：[v0.11.6](https://github.com/daiyurong666/Momo/releases/tag/v0.11.6)
- IPA SHA-256：`b4bc3db2c8fd174a5345c87e041648d30d38f88e8a9d74a29195ed290ac7a7a5`
- 源码指纹：`3d1e20c27f54f0cecfd95f2fa170d574184537fb61756370b4ac616b094b13ce`

MOM 0.11.6 更新内容：
1. 动态背景精简为「流动渐变」「虹彩流光」「北极光」3 款，移除「粒子射线」「渐变字符」「颗粒渐变」「液态金属」；升级后旧选项自动回退到流动渐变。
2. 修复动态背景不动：改用系统 TimelineView 直接驱动 Canvas，移除可能滞留的手动时钟与暂停闸门，主画布和设置缩略图持续流动。
3. 媒体库 Hero 三张封面卡改为统一无级浮动：三张卡片共享同一连续正弦叠加位移，取消各自独立随机浮动，并保留三路独立随机换面。
4. 修复抽奖结果庆祝特效不显示：庆祝层改为全屏铺底并修正时间状态守卫，彩带、星星、烟花与持续发散光效正常显示在放大结果卡片四周。

App 内“检查更新”读取仓库根的 `MOMUpdate.json`；同版本号时按 `build` → `source_hash` 判定内容更新。