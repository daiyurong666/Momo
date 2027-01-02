# 第六十七轮：更新说明只显示本轮、51吃瓜云镜像回退、Hub/BOX 订阅黄果式界面（0.4.4 / build 8，真机未验收）

## 1. 检查更新与更新说明只显示本次修改内容

- 三份 `UiUiShellUpdate.json`（工程根、`docs/`、`dist/`）的 `notes` 由累计 48 条改为仅本轮 3 条，使用 `1. 2. 3.` 序号、ASCII 分号分隔，不含换行累计文本；Kotlin `SettingsViewModel`（按 `;` 拆分）与 C++ `SettingsPageView` 均只显示这 3 条。
- GitHub Release `android-v0.4.4` 的 `android/releases/0.4.4.json` 与本轮同步的 `UiUiShellUpdate.json` 保持一致，更新弹窗只显示本轮内容。
- 文案只写用户能看懂的修复/更新内容，不包含门禁、单测数量、类名、日志等内部信息。

## 2. 51吃瓜（买瓜）详情/播放加载失败修复

诊断依据：真机诊断包 `MOM-诊断日志-20261231-145350.zip` 记录 `290713`、`291440`、`290997`、`291091` 详情均报「正文加载失败，请稍后重试」，其中镜像入口受风控/302 跳转到活动页时直接失败；`291091` 正文本身完整可解析，`290713` 已跳 `lottery/newyear2026` 活动页（文章已下架）。

修复（`BuyGuaSource.kt`、`MOMCloudClient.kt`、`DiscoverRepository.kt`）：

- 新增 `MOMCloudClient.buyGuaPage(path)` 调用 MOM-Cloud `/api/buygua/page?path=...`（引用的 MOM-Cloud 为 0.12.3，实测该接口返回正常 HTML）；
- `BuyGuaSource` 云优先：Cloud 返回必须通过校验（列表需能解析出卡片，详情需有 `articleBody` 且正文块非空），避免把活动页当文章；
- Cloud 关闭/失败时依次回退候选镜像：`51cg5.com`、`51cg5.crodbjgy.cc`、`51cg5.jqxjdqms.cc`、`51cg1.com`、`51cg2.com`、`51cg9.com`，总时限 18 秒、单路 7 秒；全部线路都是活动页时给出「文章已下架或站点已跳转到活动页，请刷新列表后重试」；
- 播放地址解析复用同一条云优先/候选镜像链路并校验页面 `data-config`；
- 新增 `DiscoverRound67Test` 5 条：Cloud 优先解析详情与播放、Cloud 活动页回退下一镜像、全线路活动页提示、Cloud 首页卡片解析、播放按页面路径走 Cloud。

## 3. Hub 与 BOX 导入订阅后的列表、分类按钮与详情页参考黄果短剧

- 封面列表（`DiscoverSubscriptionPages.cpp` 的 `buildSourcePosterCard` / `rebuildSource`）：由双列瀑布流改为黄果同款三列海报（三列 4:3 封面海报卡），圆角 16 玻璃卡，两行标题 13 Semibold、单行副标题 10.5，加载更多/已加载全部保留；
- 分类按钮（`addSourceCategoryButtons`）：Hub 直接显示「首页 + 各频道」横向滚动玻璃胶囊；BOX 直接显示第一组筛选的「全部 + 各选项」，多组筛选保留尾部「筛选 · N」胶囊打开原多选菜单；选中态使用强调色 `0x7C5CFF`；
- 详情页（`rebuildSourceDetail`）：参考黄果详情改为居中 244×366 圆角 26 Hero 封面、居中 22 Semibold 标题与 12 号 meta；强调色 54 高播放胶囊（图标+主副文案，支持继续第 N 集/播放第 1 集）+ 48 圆形心形喜欢 + 48 圆形齿轮（打开详情操作菜单：喜欢/重新加载详情/站点验证与 Cookie）；12 Medium 26 高换行标签流；简介 3 行折叠，超过 60 字显示「展开/收起」；整季切换胶囊；选集玻璃卡 4 列 38 高圆角格子（默认选中当前/首集，超过 20 集底部「加载更多（还有 N 集）」）；图文图片/内嵌视频与相关推荐横滑保留；
- 详情菜单新增 `channelMenuDetailMode`，标题「详情操作」，原有 `sourceDetailLike`、`sourceDetailRetry`、`hubCookiePanelOpen` 事件继续使用；`sourceDetailId` 变化时重置选集上限与简介折叠状态。

## 4. LTX 专区顶部两张过门卡片复核

第六十六轮已从 `rebuildLtxModule` 移除「LTX 详情资源需先完成过门」与「LTX 过门会话」两张顶部卡片，本构建沿用同一实现；用户本轮贴出的 950×418 截图仅含这两张卡片，无法据此判断是旧包截图，需真机安装本构建（`UPDATE_BUILD_ID=fb75e62703150aff`）后复核。

## 5. 验证与边界

- 本轮已做静态检查、JVM 单测（75 个测试类 / 382 条，0 失败 0 错误 7 跳过，含 `DiscoverRound67Test` 5 条）、Release/Debug 构建、APK 签名/对齐/单 ABI 校验与 BH82 门禁（含正反夹具）。
- **真机未验收**：51吃瓜云优先/镜像回退在手机网络下的实际加载、Hub/BOX 三列列表/分类按钮/详情页排版与按钮在真机上的观感、检查更新弹窗只显示本轮 3 条、LTX 专区顶部是否已无两张卡片，均需真机安装本轮 APK 复核。
