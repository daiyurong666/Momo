# MOM Android 更新通道

本目录为 MOM Android 版独立更新通道，**不修改仓库根目录 iOS 使用的 `MOMUpdate.json` / `ReleasePlan.json`**，避免破坏 iOS 更新链路。

- 最新版本：0.34.0（build 34）
- 更新清单：android/MOMUpdate.json
- Release：[android-v0.34.0](https://github.com/daiyurong666/Momo/releases/tag/android-v0.34.0)
- APK：https://my.feishu.cn/file/B1gObSIKpop29nxZYtrcRW8G6tI
- 源码 ZIP：https://my.feishu.cn/file/Xeusbo8QQoFaNwxnfxMc1pRT6WB
- 验收报告：https://my.feishu.cn/file/KNzGbC91eoa5mMx2jHEcUNNF6rO
- APK SHA-256：`0b2c95342a0d40025c61f723a305a8a8a4572ea859bba3bf2e2d72620ec31f91`
- 源码 ZIP SHA-256：`6924e7276ffa25eb17119e8a712800578b2187829111bb15df11a44b458d3f4b`

## 更新内容

MOM Android 0.34.0（build 34）更新内容：
1. 底栏改为“媒体库 / 快闪 / 发现 / 订阅 / 设置”五栏，取消底栏搜索入口，订阅独立成页。
2. 发现页收敛为 5 个模块卡片，订阅页重排 Hub 与 BOX 列表，点击卡片即可进入对应源。
3. 媒体库移除固定扫描暂存区与统计行，扫描暂存仅在有待入库内容时显示。
4. 全工程圆角升级为连续圆角，并限制 Pad 内容宽度居中显示，改善大屏与横屏布局。
5. 修复 HLS 回环网关将密钥与分片误判为播放清单的问题，新增 JAV 广告分片过滤与专用租约。
6. 黄果封面解密、黄果/JAV/LTX/买瓜/ONE 播放链路统一接入回环网关，提升取流稳定性。

## 0.34.0 整改说明

- 底栏与导航：`TabKind` 改为 `Library / Flash / One / Subscriptions / Settings`，第 4 项替换为已有订阅页控制器；新增底栏订阅图标。
- 发现与订阅：发现页去掉“订阅 / 模块”胶囊与内嵌订阅面板，仅保留 ONE、黄果、JAV、LTX、买瓜五张卡片；订阅页重排“订阅广场 / 导入订阅”和 Hub/BOX 列表，Hub 卡片图标槽 44、BOX 48、卡片高 96。
- 媒体库：移除固定扫描暂存区、媒体库统计行与媒体库管理按钮；扫描暂存仅在 `inbox > 0` 时显示。
- 连续圆角与 Pad：所有圆角设置补齐 `ipr::CornerCurve::Continuous`；页面内容宽度限制 `min(width - 40, 700)` 并居中。
- 回环网关：修复 `MomHubHlsProxy.isPlaylist` 误判 `/hls/` 下 key 与 ts 的问题；新增 `MomJavPlaylistFilter` 与 `leaseJavHls` 专用租约及回退。
- 播放与封面：黄果列表/详情封面接入解密转换与 cover headers，黄果、JAV、LTX PikPak、买瓜 MP4/HLS 播放接入回环租约；ONE 沿用既有 `leaseHlsAny` 链路。

## 验证边界

- 已执行：Release 构建成功；`scripts/static_checks.sh` 全步骤通过（含 momcore 单测、UiUi-only、16KB ELF、单 ABI、Peach 网关 64 项、新增 `MomHubHlsProxyTest` 回环/JAV 过滤/Range 测试、构造期守卫、gate JS 单测）；APK 20,146,012 字节，SHA-256 与上表一致。
- 实网抽样未达 50/50：ONE 分类 41/50、封面 50/50、取流 10/50；快闪分类 49/50、封面 0/50、取流 0/50（上游 503）；黄果 50/50、50/50、27/50；JAV 50/50、50/50、38/50。买瓜与 LTX 未纳入探针（LTX 需登录），不能视为五模块功能完整可用。
- 未执行：当前执行环境无 adb 设备、无 `/dev/kvm`；真机与模拟器启动、液态玻璃与连续圆角渲染、Pad 横竖屏、深浅模式、逐页布局与播放器起播均未验收。
- 已知差异：媒体库“已入库 · 待刮削”横向卡片、随机 2 列封面网格、Hero 动态高度未完成；LTX 115 云播未移植；订阅卡片分享/删除入口待补；其余页面尚未逐页按 iOS 0.11.5 复核。
