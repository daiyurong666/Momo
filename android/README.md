# MOM Android 更新通道

本目录为 MOM Android 版独立更新通道，**不修改仓库根目录 iOS 使用的 `MOMUpdate.json` / `ReleasePlan.json`**，避免破坏 iOS 0.9.9 更新链路。

- 最新版本：0.21.0（build 21）
- 更新清单：android/MOMUpdate.json
- Release：[android-v0.21.0](https://github.com/daiyurong666/Momo/releases/tag/android-v0.21.0)
- APK：https://my.feishu.cn/file/Uy4abkjxOoeJPCxBTxUcADGI66b
- 源码 ZIP：https://my.feishu.cn/file/F8UAb9odIofhtgx34YkcviNK6pf
- 验收报告：https://my.feishu.cn/file/YzPEbcr8zoc7IExwqxPczDKM6Bv
- APK SHA-256：`2f19b707750dfc73b332ce595e600c197a3c50f3d3a5d881e402347e5026cc58`
- 源码 ZIP SHA-256：`e183dfd0455081f02650aea146b59948c4d95f8723522788c632232305a61c95`

## 更新内容

MOM Android 0.21.0（build 21）更新内容：
1. 新增女优资料查询：内置 7,055 条人物汇索引，支持中文、日文、英文名精确与模糊匹配，自动抓取人物汇资料页解析生日、身高、三围、出生地与简介。
2. 新增女优头像库：合并 laoshi.ink 主目录、别名表与 JavRanking 女性演员实体，头像目录本地缓存 6 小时，支持自定义头像覆盖与头像图片下载到本机。
3. 新增本地女优资料库：查询后可一键收藏、按名字搜索、跨重启保留资料，并保留已收藏资料的自定义头像；同时联动别名账本完成别名合并与显示名设置。
4. 新增女优作品检索：通过 JavBus 搜索并按番号解析作品标题、详情地址与封面，最多展示 40 条作品。
5. 新增 UiUi「女优资料」页面，支持搜索查询、刷新资料、收藏切换、头像与资料卡展示、收藏列表点选与作品列表；媒体库首页新增「女优资料」入口；版本与构建号递增至 0.21.0（21），宿主机 40 个测试函数全过、静态检查 5/5、干净重建成功；真机与人物汇、laoshi.ink、JavRanking、JavBus 实网请求验收尚未执行，按用户要求不移植 DJu。

## 已同步 Release 历史

- 0.21.0（build 21）：Peach 女优资料链路 / 人物汇索引 / 女优头像库 / 女优资料页
- 0.20.0（build 20）：Peach 工具层补全 / 会话恢复 / 别名账本 / robots / 链接提取 / 响应缓存
- 0.19.0（build 19）：Peach 115 产物上传 / 截帧识图 / 翻牌抽选
- 0.18.0（build 18）：Peach 媒体库 / NFO / 扫描 / 刮削
- 0.17.0（build 17）：Peach 115 账号 / 登录 / 签名 / 云播
- 0.16.0（build 16）：MOMHub 运行时与播放（补同步 GitHub Release）

每次发布将版本计划写入 `android/releases/<version>.json` 并更新 `android/MOMUpdate.json`，`.github/workflows/publish-android-release.yml` 会创建或更新对应 GitHub Release。
