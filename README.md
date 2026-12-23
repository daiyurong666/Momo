# MOM

MOM iOS 客户端公开更新仓库。

- 当前版本：0.10.5（内部构建号 113）
- 安装包：[MOM-0.10.5.ipa](https://github.com/daiyurong666/Momo/releases/download/v0.10.5/MOM-0.10.5.ipa)
- 飞书安装包：[MOM-0.10.5.ipa](https://my.feishu.cn/file/WZgobpuoLoy5RBxSpAZcBOFL6be)
- 实测报告：[MOM-0.10.5-实测报告.md](https://my.feishu.cn/file/YXDEbDmW9oYzH9x7ogQcogby6Ab)
- 源码包：[MOM 0.10.5 源码.zip](https://my.feishu.cn/file/LdLYbbc69oxUBBxDJqockoYx6Wc)
- 实测 JSON：[MOM-0.10.5-实测报告.json](https://my.feishu.cn/file/QNPib3HhhoTM9CxzA5Uc8LDL6vf)
- Release：[v0.10.5](https://github.com/daiyurong666/Momo/releases/tag/v0.10.5)
- IPA SHA-256：`33f8cf5f85e7b25931f8820f64259b4b9854aebf6f6db4cd8351816f6be20eba`
- 源码指纹：`f85a199a53c653eaab1fcf84d054ecd3c1e1d4c47f8b56adbf4c6380c7b5f459`

MOM 0.10.5 更新内容：

1. 升级缓存自动清理：覆盖安装或升级后自动隔离旧版本缓存并清理历史封面、信息流与搜索缓存，避免旧数据压住新内容，同时保留订阅、脚本、偏好和登录凭证。
2. LTX 数据加载修复：调整合并顺序，新版内置目录优先生效并保留旧来源可播链接，修复更新后内容不生效或线路缺失。
3. 封面与列表缓存版本化：Hub、BOX、JAV、One、黄果、BuyGua 等模块的封面、信息流与搜索索引统一写入当前版本命名空间，避免跨版本复用旧图与旧数据。
4. Hub 与 BOX 升级校验：新版本首次启动自动校验已安装订阅和脚本，损坏文件先备份并展示可关闭提示，不再静默忽略或清空用户数据。
5. 桌面图标切换修复：严格校验图标状态，完整打包深色与浅色备用图标到 Asset Catalog，修复覆盖安装后图标只能切换一次或切换不生效。
6. 检查更新诊断增强：补充本地与远端版本、构建号、源码指纹对比日志，便于快速定位更新检查异常。

App 内“检查更新”读取仓库根的 `MOMUpdate.json`；同版本号时按 `build` → `source_hash` 判定内容更新。
