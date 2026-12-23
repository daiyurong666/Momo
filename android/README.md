# MOM Android 更新通道

本目录为 MOM Android 版独立更新通道，**不修改仓库根目录 iOS 使用的 `MOMUpdate.json` / `ReleasePlan.json`**，避免破坏 iOS 0.9.9 更新链路。

- 最新版本：0.26.0（build 26）
- 更新清单：android/MOMUpdate.json
- Release：[android-v0.26.0](https://github.com/daiyurong666/Momo/releases/tag/android-v0.26.0)
- APK：https://my.feishu.cn/file/KX5ibY3k0oDHsSxiVJmcDYPl6Ae
- 源码 ZIP：https://my.feishu.cn/file/PvsIbuiXvoGkw2xBOODckdLX6kh
- 验收报告：https://my.feishu.cn/file/TxOqbX3EtoKlr1xwhIuc6eDd6Cf
- APK SHA-256：`95ac09ef0adf9ceb70231f27c3a62114a58845592d53ee62042662a9e78a13ca`
- 源码 ZIP SHA-256：`77bcdd114d890092249d4d035aa3c2b81efd33b3c8749647e628f74241255958`

## 更新内容

MOM Android 0.26.0（build 26）更新内容：
1. 修复打开即闪退问题：全部自定义 UiUi 视图改为两段式初始化与 create() 工厂，避免构造期触发 shared_from_this() 异常；JNI 启动入口增加异常兜底，并加固 Surface 挂载时序与系统返回键兼容。
2. 补齐 Peach 主引擎最后三源：JavRanking（大索引流式压缩、内存与磁盘缓存、JSON-LD 详情解析）、DMM（GraphQL 内容查询与搜索核验）、FANZA（地域限制识别、搜索与详情核验）。
3. 更新源链调度：FC2、素人、日期番号与常规源链均接入 JavRanking，常规链追加 DMM、FANZA，保留既有源优先级并作为回退。
4. 新增 JavRanking、DMM、FANZA 的 Mock HTTP 单测与两段式视图构造回归守卫；宿主机 43 个测试函数全过、静态检查 7/7、增量构建与干净重建均成功。
5. 本版升级至 0.26.0（build 26）；真机与实网验收尚未执行，按用户要求不移植 DJu。

## 已同步 Release 历史

- 0.26.0（build 26）：启动闪退修复（39 个自定义 UiUi 视图两段式初始化 + JNI 异常兜底 + Surface 时序/返回键兼容）与 Peach 主引擎收官（JavRanking / DMM / FANZA）
- 0.25.0（build 25）：Peach 主引擎第一批 8 个刮削源（SupJav / K-MIB / FC2CMADB / FC2PPVDB / JavTen / sougouwiki / av_neme / av_name）
- 0.24.0（build 24）：Peach 额外刮削源（AIRAV / AVSOX / Prestige / MGStage / FALENO / DAHLIA / 29 家片商官网 / FC2Club / FreeJavBT / JavArchive）
- 0.23.0（build 23）：Peach 抓取控制 / 域名自适应限速 / 文本与 Cookie 解析 / 代理路由数据层
- 0.22.0（build 22）：Peach 播放回环网关 / HLS 改写 / Range 流式 / 云播接入
- 0.21.0（build 21）：Peach 女优资料链路 / 人物汇索引 / 女优头像库 / 女优资料页
- 0.20.0（build 20）：Peach 工具层补全 / 会话恢复 / 别名账本 / robots / 链接提取 / 响应缓存
- 0.19.0（build 19）：Peach 115 产物上传 / 截帧识图 / 翻牌抽选
- 0.18.0（build 18）：Peach 媒体库 / NFO / 扫描 / 刮削
- 0.17.0（build 17）：Peach 115 账号 / 登录 / 签名 / 云播
- 0.16.0（build 16）：MOMHub 运行时与播放（补同步 GitHub Release）

每次发布将版本计划写入 `android/releases/<version>.json` 并更新 `android/MOMUpdate.json`，`.github/workflows/publish-android-release.yml` 会创建或更新对应 GitHub Release。
