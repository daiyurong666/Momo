# MOM Android 更新通道

本目录为 MOM Android 版独立更新通道，**不修改仓库根目录 iOS 使用的 `MOMUpdate.json` / `ReleasePlan.json`**，避免破坏 iOS 0.9.9 更新链路。

- 最新版本：0.24.0（build 24）
- 更新清单：android/MOMUpdate.json
- Release：[android-v0.24.0](https://github.com/daiyurong666/Momo/releases/tag/android-v0.24.0)
- APK：https://my.feishu.cn/file/Y2fXbU9W9o0aKnxW5zhcLXKS69S
- 源码 ZIP：https://my.feishu.cn/file/BVGAbsU6yojDI1xM13fcd7jP668
- 验收报告：https://my.feishu.cn/file/RfGLb4NzkofEn9xP93gcZQJZ6Ne
- APK SHA-256：`6308c3f99be8f8e71d2807ca2e182c81e306c11cc7688d469a19ef1f8ccc594d`
- 源码 ZIP SHA-256：`a4e1b92089aae455b954e576594c6fb680f79707cf6554356712dbc642230656`

## 更新内容

MOM Android 0.24.0（build 24）更新内容：
1. 新增 AIRAV、AVSOX、Prestige、MGStage、FALENO、DAHLIA、29 家片商官网、FC2Club、FreeJavBT、JavArchive 共 10 个 Peach 额外刮削源，按番号类别自动加入源链作为回退。
2. 补齐 10 个站点的页面与接口解析器，覆盖搜索列表、详情页、JSON 与 WordPress 字段、演员与标签、发售日与时长、封面与样图，复杂页面也能稳定提取元数据。
3. 扩展抓取请求能力：支持 POST 请求体、CSRF/Referer 等自定义请求头，并按大小写无关覆盖默认请求头，满足 AVSOX 等接口的调用要求。
4. 新增指定源刮削接口 scrapeFromSource，可不经缓存直接验证单个数据源；修复全角冒号解析、FreeJavBT 统计行提取与 JavArchive 时长换算，提升数据准确性。
5. 本版升级至 0.24.0（build 24），宿主机 42 个 C++ 测试函数全过（新增 115 项检查）、静态检查 6/6、干净重建成功；真机与实网验收尚未执行，按用户要求不移植 DJu。

## 已同步 Release 历史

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
