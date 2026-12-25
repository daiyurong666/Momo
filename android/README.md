# MOM Android 更新通道

本目录为 MOM Android 版独立更新通道，**不修改仓库根目录 iOS 使用的 `MOMUpdate.json` / `ReleasePlan.json`**，避免破坏 iOS 更新链路。

- 最新版本：0.35.0（build 35）
- 更新清单：android/MOMUpdate.json
- Release：[android-v0.35.0](https://github.com/daiyurong666/Momo/releases/tag/android-v0.35.0)
- APK：https://my.feishu.cn/file/PTJKbeHs1oTvekxZfm8cpLRf6vb
- 源码 ZIP：https://my.feishu.cn/file/Dam0beAflonhNkxCqtdcsZQz6ag
- 验收报告：https://my.feishu.cn/file/HAkxbxsBsoHhVlxIbu6c9fbN6ye
- APK SHA-256：`9191a0a45120ea96e2747c318790d11be91fd5b6e0901675159641735cdf56d3`
- 源码 ZIP SHA-256：`d2c112f242c6e53fc7857b4c21e377b90c5e08870b20d55f69fc05720bcc55e8`

## 更新内容

MOM Android 0.35.0（build 35）更新内容：
1. 媒体库按 iOS 0.11.5 补齐“已入库 · 待刮削”横向封面卡片、随机两列封面网格与 Hero 动态高度，并支持加载本地海报。
2. ONE 点播详情移植 3 轮 × 3 路并发取流重试，优先获取完整正片，提升点播条目可播率。
3. 抽样探针改为与 App 一致的影视/点播整月抽样口径，并完善 JAV 多线路遍历与失败归类。

## 0.35.0 整改说明

- 媒体库：新增「已入库 · 待刮削」横向 116×162 封面卡片、随机 2 列封面网格（间距 12，宽高比 0.724）、按屏高计算的 Hero 高度 `min(max(h*0.74,520),620)`；本地海报文件加载与自动高度栈视图接入。
- ONE：`loadDetail` 新增整条文章重载，`modelId == 6` 按 iOS 0.11.5 `detailWithLegacyFullVideo` 实现 3 轮 × 3 路并发详情请求，命中完整 `video_download` 立即返回。
- 探针：抽样范围修正为与 App 一致的影视(3)/点播(6) 整月数据（100 条/页，最多 12 页），修复旧探针混入非展示 model 且未覆盖点播的问题。
- 版本：versionCode 35 / versionName 0.35.0，单 ABI arm64-v8a。

## 验证边界

- 已执行：Release 构建成功（zipalign 16KB、apksigner 校验通过）；`scripts/static_checks.sh` 全步骤通过。
- 实网抽样（seed 20261225）：ONE 分类 50/50、封面 50/50、可播 44/50（6 条为上游预览 `_PRU.mp4` 404）；快闪分类 50/50、封面 0/50、可播 0/50（上游 CDN 503）；黄果池 20 条全抽、分类 20/20、封面 20/20、可播 10/20；JAV 分类 50/50、封面 50/50、可播 38/50。买瓜与 LTX 未纳入探针。
- 未执行：当前执行环境无 adb 设备、无 `/dev/kvm`；真机与模拟器启动、渲染、深浅模式、Pad 与播放器起播均未验收。
- 已知差异：LTX 115 云播未移植；订阅卡片分享/删除入口待补；其余页面尚未逐页按 iOS 0.11.5 全量复核。
