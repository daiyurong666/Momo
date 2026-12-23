# MOM Android 更新通道

本目录为 MOM Android 版独立更新通道，**不修改仓库根目录 iOS 使用的 `MOMUpdate.json` / `ReleasePlan.json`**，避免破坏 iOS 0.9.9 更新链路。

- 最新版本：0.18.0（build 18）
- 更新清单：android/MOMUpdate.json
- Release：[android-v0.18.0](https://github.com/daiyurong666/Momo/releases/tag/android-v0.18.0)
- APK：https://my.feishu.cn/file/DAArbPySmoLbRmxI488cEZzs6Xd
- 源码 ZIP：https://my.feishu.cn/file/POsfbXNQuoaftbxUqAEcq6Qz62d
- 验收报告：https://my.feishu.cn/file/WgFwbjJOCo6NElxHKX5ccSuc6Yd
- APK SHA-256：`c439cf02ab499c73f913f63bc3d7f47adbd6c8b2aaf113e9af2a603417c666a5`
- 源码 ZIP SHA-256：`9855e53202cdedc1301e954a9582b75209f18935548e3c1531658c227dacc8d3`

## 更新内容

MOM Android 0.18.0（build 18）更新内容：

1. 新增 Peach 媒体库数据层：文件名番号解析、女优姓名净化、流派分类映射、Kodi/Jellyfin 兼容 NFO 解析与写出，并以稳定 ID 持久化媒体库与扫描暂存。
2. 新增本地与 115 网盘挂载目录递归扫描：支持扩展名/体积/隐藏目录/符号链接过滤、分页与深度上限，自动识别 NFO/封面/剧照齐全的条目。
3. 新增多源刮削与产物写出：覆盖 r18.dev、JavBus、JavDB、JAVLibrary、Jable、MissAV、whos.tv、FC2、1pondo、AVBase 十个源，内置缓存与主机冷却、源链回退，自动写出 NFO、封面与剧照。
4. 新增 UiUi 媒体库首页与条目详情页：统计卡、扫描/入库/刮削/收藏筛选、实时搜索、NFO 预览、收藏与重新刮削、手动搜索采用、本地与 115 云播、删除。
5. 版本与构建号递增至 0.18.0（18），宿主机单测 37 个测试函数全过、静态检查 5/5、干净重建成功；真机、真实刮削源与 115 实网验收未执行。

## 已同步 Release 历史

- 0.18.0（build 18）：Peach 媒体库 / NFO / 扫描 / 刮削
- 0.17.0（build 17）：Peach 115 账号 / 登录 / 签名 / 云播
- 0.16.0（build 16）：MOMHub 运行时与播放（补同步 GitHub Release）

每次发布将版本计划写入 `android/releases/<version>.json` 并更新 `android/MOMUpdate.json`，`.github/workflows/publish-android-release.yml` 会创建或更新对应 GitHub Release。
