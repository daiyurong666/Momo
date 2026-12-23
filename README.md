# MOM

MOM iOS 客户端公开更新仓库。

- 当前版本：0.10.6（内部构建号 114）
- 安装包：[MOM-0.10.6.ipa](https://github.com/daiyurong666/Momo/releases/download/v0.10.6/MOM-0.10.6.ipa)
- 飞书安装包：[MOM-0.10.6.ipa](https://my.feishu.cn/file/X1zwbYKRxoHbmTx03QacNRqY60e)
- 实测报告：[MOM-0.10.6-实测报告.md](https://my.feishu.cn/file/S4r5biI9vopb4rxtF8Ucb6Va6Sg)
- 源码包：[MOM 0.10.6 源码.zip](https://my.feishu.cn/file/ULe4bOyuVoNj3sxex3ccm9n16Gc)
- 实测 JSON：[MOM-0.10.6-实测报告.json](https://my.feishu.cn/file/SCe0bhl1FoV8QWxAq3zcPQRs6Pb)
- Release：[v0.10.6](https://github.com/daiyurong666/Momo/releases/tag/v0.10.6)
- IPA SHA-256：`fb8f3a49a77e1c75778b45af81b7cebb6e1270b3c762400eb7cfade52597f019`
- 源码指纹：`5a849202aa7e109be5efbb80078526e3399658fcbc66b2903047f61ad143d823`

MOM 0.10.6 更新内容：

1. LTX 检查新增资源提速：切换 24 路并发抓取并错峰请求，遇到限流自动全局冷却，手动刷新展示实时进度并稳定完成。
2. LTX 自动同步与界面升级：搜索栏采用 iOS 原生液态玻璃样式，资源总数移至右上角更多按钮旁，自动检查周期调整为每 12 小时并记住上次同步时间。
3. LTX 封面卡增加日期：女优名称行右侧展示资源日期，浏览信息更清晰。
4. LTX 全站导出限流修复：共享全局节流与限流冷却，遇到 429/503 自动等待并重试，补齐部分批次失败统计，提高导出完整率。
5. 播放按钮视觉统一：恢复原版亮色强调配色与高对比文字，并逐一校正 JAV、LTX、黄果、Hub、买瓜、Peach 等主播放按钮的水平和垂直居中。
6. BOX 直接播放：点击主播放按钮直接播放默认线路；多线路时在按钮右侧显示「线路」按钮，按需切换线路。
7. 发现页导航焕新：订阅与模块合并为可左右滑动切换的原生液态玻璃胶囊；订阅广场、导入订阅及导入页「导入」按钮统一原生液态玻璃样式。
8. 细节整理：移除“设置-下载与磁力”下方备注，并同步更新相关自动化检查。

App 内“检查更新”读取仓库根的 `MOMUpdate.json`；同版本号时按 `build` → `source_hash` 判定内容更新。
