# MOM

MOM iOS 客户端公开更新仓库。

- 当前版本：0.9.3（内部构建号 99，同版本覆盖重建）
- 安装包：[MOM-0.9.3.ipa](https://my.feishu.cn/file/SlYJbT6z6oGvOwxbCcVcUqad6od)
- 实测报告：[MOM-0.9.3-实测报告.md](https://my.feishu.cn/file/THiebPP6Lo5XbExzbOwcLWna6fg)
- 源码包：[MOM 0.9.3 源码.zip](https://my.feishu.cn/file/P5uLbRWmgokPVYxDE8wcxXZ06y7)
- 实测 JSON：[MOM-0.9.3-115提速实测.json](https://my.feishu.cn/file/SwzkbYK40olm7Ax5yeecXxs66Jh)
- IPA SHA-256：`cf50f1650eb0dc72cff35e051a5f12f6c7090431797d40fa13ec20192da05dc7`

本次同版本覆盖主要修复 115 云播：直链上游并发硬上限 2、403 pmt 自动降级与冷却、4MB 分块 Range 引擎、MP4 faststart/尾 moov 预热规划、详情页后台预取与流断取消。Linux 本机真实 115 直链抽测 20/20 解出首帧，预热 0.9s 后点击到首帧 189–1937ms（20/20 ≤2000ms），上游并发峰值 2、错误 0；真机验收未执行。

App 内“检查更新”读取仓库根的 `MOMUpdate.json`；同版本号时按 `build` → `source_hash` 判定内容更新。
