# MOM Android 更新通道

本目录为 MOM Android 版独立更新通道，**不修改仓库根目录 iOS 使用的 `MOMUpdate.json` / `ReleasePlan.json`**，避免破坏 iOS 0.9.9 更新链路。

- 最新版本：0.25.0（build 25）
- 更新清单：android/MOMUpdate.json
- Release：[android-v0.25.0](https://github.com/daiyurong666/Momo/releases/tag/android-v0.25.0)
- APK：https://my.feishu.cn/file/NEfFbmvgvoJGMRxBscQcLCGS6cg
- 源码 ZIP：https://my.feishu.cn/file/JPYQbkTZ6o5UTWx4PYhcOjSm66g
- 验收报告：https://my.feishu.cn/file/ZqgVbGlQwoSEaHxxyRTc1aVC6ng
- APK SHA-256：`b970f09d0bc53316cf1c5bfd7a8e1a3d6fddc88df7d8eed15937299ec2af2336`
- 源码 ZIP SHA-256：`61a86c4728c1e76dca74acdee6b2a2218105b538f71de43fe839e74fc9ed0921`

## 更新内容

MOM Android 0.25.0（build 25）更新内容：
1. 新增 SupJav、K-MIB、FC2CMADB、FC2PPVDB、JavTen 以及 Seesaa 系 sougouwiki、av_neme、av_name 共 8 个 Peach 主引擎刮削源。
2. 完善源链调度：FC2 链扩展至 9 个源并加入 FC2CMADB、FC2PPVDB、JavTen；KMIB 使用独立源链；素人链加入 Seesaa 三站；常规链加入 SupJav。
3. 补齐各站点详情解析能力，覆盖标题与番号核验、演员、标签、日期、时长、封面与样图，并支持 FC2CMADB 的 Inertia 演员补取和 FC2PPVDB 年龄验证识别。
4. 新增 62 项 C++ 单测检查，覆盖各源解析器、请求头、验证页、译文页过滤与源链选择；宿主机 43 个测试函数全过、静态检查 6/6、干净重建成功。
5. 本版升级至 0.25.0（build 25）；真机与实网验收尚未执行，按用户要求不移植 DJu。

## 已同步 Release 历史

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
