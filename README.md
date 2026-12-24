# MOM

MOM iOS 客户端公开更新仓库。

- 当前版本：0.10.9（内部构建号 117）
- 安装包：[MOM-0.10.9.ipa](https://github.com/daiyurong666/Momo/releases/download/v0.10.9/MOM-0.10.9.ipa)
- 飞书安装包：[MOM-0.10.9.ipa](https://my.feishu.cn/file/IrHibfFKGoaVU6xa0qgcdkQW6qb)
- 实测报告：[MOM-0.10.9-实测报告.md](https://my.feishu.cn/file/T5XBbAkEzo1tQtxUzrYcktJO6Kh)
- 源码包：[MOM 0.10.9 源码.zip](https://my.feishu.cn/file/NBrlbOBD3oWycOxuH1KcYcXh6ug)
- 实测 JSON：[MOM-0.10.9-实测报告.json](https://my.feishu.cn/file/Eu4lbeVX6oJ13txECOPcO1zM63c)
- Release：[v0.10.9](https://github.com/daiyurong666/Momo/releases/tag/v0.10.9)
- IPA SHA-256：`51d88a758eb2516b474e2f009ab84af57fd1689ca67a5ecd632f14f7edcf0794`
- 源码指纹：`7e7db2a1ae69cf51522768e0c02d16b1e4168da7d62c0fa0bd4f5dc0b8de2dee`

MOM 0.10.9 更新内容：
1. 全站 183 个订阅源深度适配：补齐 Base64/Hex 宿主转换、内联 HLS 内存分发、图文频道默认类型与频道/条目回退，提升导入、解析、分类、详情与秒播成功率。
2. 长剧集体验升级：Hub 选集上限提升至 5000 集，详情分集支持分批「加载更多」，并优先显示真实分集标题，长番短剧都能快速定位。
3. 站点验证与每源 Cookie：新增每源隔离 Cookie、授权域名收发、响应自动回写、文本/文件导入与内嵌浏览器验证，覆盖接口请求、HLS 网关、直链与图文视频。
4. 分季切换与独立续播：支持源声明分季、本季播完提示下一季、按「源 + 系列 + 季」保存进度，并可手动关联或解除续作。
5. 纯图文源与帖子详情：支持图文/视频混排、图文搜索、帖子正文与多图浏览、内嵌视频、相关推荐及隐私模糊/液态锁。
6. 播放画面尺寸切换：播放器新增「适应 / 铺满 / 拉伸」三档画面尺寸，顶栏一键切换即时生效。
7. 本次按确认未移植：多源聚合搜索与源快切归档、跨源收藏合并与自动切源、自定义弹幕服务器与源原生弹幕。

App 内“检查更新”读取仓库根的 `MOMUpdate.json`；同版本号时按 `build` → `source_hash` 判定内容更新。
