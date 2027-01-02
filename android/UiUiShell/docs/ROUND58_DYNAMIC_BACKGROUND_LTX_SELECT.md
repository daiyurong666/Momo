# 第五十八轮：iOS 同款动态背景 + 发现 LTX精选 + Android 默认权限流程（0.4.4 build 8 同版重建）

## 用户要求
- 增加 iOS 版本同款动态背景代码。
- 发现中新增 LTX精选 模块并实现 iOS 版全部功能（最近加入、评分最高、日热度榜、周热度榜、销量榜 + javcosmos 详情 / 磁力 / ed2k / 源站 HLS 播放）。
- 首次授权文件管理弹窗恢复 Android 默认系统流程，不再自绘 UiUi 预授权弹窗，不再优先调用厂商弹窗。

## 动态背景（对齐 iOS DynamicBackground / AuroraBackgroundView / IridescenceRenderer）
- 新增 `MOMDynamicBackground`（`app/src/main/cpp/MOMDynamicBackground.h/.cpp`），继承 `uiui::View`，使用 UiUi/IPR `ipr::GradientLayer` 与 `UpdateLink` 30fps 驱动，不触发业务页重建：
  - 流动渐变：5 个径向渐变云团，角速度 0.5，云团半径系数 0.55，浅色强度 0.80 / 深色 0.68；
  - 虹彩流光：旋转轴向渐变底色 + 4 条 6 色径向波带；
  - 北极光：纵向夜空底色 + 3 条轴向极光幕帘 + 地平线反光 + 深色模式 12 个星点。
- `ShellRootViewController` 在根画布最底层挂载动态背景，全屏布局，新增 JNI `setDynamicBackground(handle, enabled, style)` 原地切换开关与风格。
- 发现/订阅/设置/快闪页根背景改为透明 `Color::clear()` 以透出动态背景。
- 设置页新增「动态背景」开关与「动态背景风格」分段控件（`flowingGradient` / `iridescence` / `northernLights`），持久化键 `dynamicBackground`（默认开启）与 `dynamicBackgroundStyle`（默认 `flowingGradient`），非法值兜底为流动渐变。

## LTX精选（对齐 iOS MOMLTXSelect 全部功能）
- `DiscoverModule` 在 LTX专区 之前新增 `LtxSelect`（id `ltxSelect`，标题 `LTX精选`）。
- 分类顺序与标题对齐 iOS：最近加入（`/zones/ltx`）、评分最高（`/zones/ltx?sort=rated`）、日热度榜（`/rankings/daily`）、周热度榜（`/rankings/weekly`）、销量榜（`/rankings/dmm`）。
- 列表与详情数据源：
  - 日/周/销量榜走 MOM-Cloud `/api/ltx/spotlight`，最近加入 / 评分最高走 MOM-Cloud `/api/peach/fetch` 抓取 javcosmos 页面后本地解析（Cloud 不可用时本机 javcosmos 兜底）；
  - 详情走 javcosmos 源站：过门 `POST /_browse/gate`、登录 `POST /api/account/credentials`、作品页解析、磁力 / ed2k `GET /api/works/{workId}/magnets?v=2`；
  - 播放走源站 `POST /api/video/prepare` + `POST /api/video/sessions`，选择最高分辨率 master m3u8，应用内 HLS 播放并带 User-Agent / Referer / Origin / Cookie；
  - 封面与剧照统一走 MOM-Cloud `/api/image` 缩略。
- 发现页 C++ 新增 `rebuildLtxSelectModule`：3 列分类网格、双列卡片（`#rank` 徽章、番号/评分/热度标签、标题、日期/演员摘要）；详情页显示「LTX精选详情」、播放与磁力 / ed2k 资源行。

## 首次授权权限
- `MainActivity` 首帧后直接调用 `MomStorage.requestStartupPermissions(this)`，移除 UiUi 预授权弹窗调度/事件处理。
- Android 11+ 统一打开 Android 系统「所有文件访问权限」设置页；Android 8–10 使用系统运行时权限对话框。
- 移除 `MomVendorPermission` 与 MIUI/HyperOS 厂商权限界面回退分支；授权返回后 `onResume` 异步刷新存储目录。

## 门禁与测试
- 新增 BH71：动态背景 + LTX精选 + Android 默认权限综合门禁（含正反夹具）。
- BH57 / BH25 改写为动态背景恢复契约；BH50 / BH14 / BH69 改为 Android 默认权限流程图禁。
- BH04 登记 `DynamicBackgroundRestoreRound58Test` 4 条与 `LtxSelectSourceTest` 3 条。
- 真机未验收：本环境无 adb 真机/无 KVM，动态背景渲染像素与帧率、LTX精选 源站登录/过门/HLS 播放、首次授权跳转与返回流程需真机复测。
