# 第六十九轮：源广场滑动卡顿 + Hub/BOX 订阅界面黄果风格真正生效（BH84）

## 用户反馈

1. 源广场滑动卡顿严重。
2. Hub / BOX 订阅界面参考黄果短剧的三列海报、分类按钮、详情布局与按钮「修复未生效」。

## 根因定位

- 第六十七轮只重写了 `stage == "source"` 的 `rebuildSource` 与 `stage == "sourceDetail"` 的 `rebuildSourceDetail`；用户进入订阅实际先看到的是 `stage == "list"` 的 `rebuildList`、`stage == "catalog"` 的 `rebuildCatalog`、`stage == "detail"` 的 `rebuildDetail`，这三处仍是旧版单列横向卡片 / 单列来源行，所以视觉上没有变化。
- BOX 详情页的旧 `rebuildDetail` 只有来源行点击 `openSourceUrl`（把 `box://collection/...` 地址当外部 URL 或只显示说明卡），没有进入来源内容的主按钮；`stage == "source"` 的 BOX 封面列表只能靠自动安装首个模块偶然进入，其他合集模块无法手动切换。
- 源广场 `rebuildCatalog` 把全部条目一次性挂载，每条创建两张 `makePageGlassCard`（整张宽卡 + 嵌套玻璃「导入」胶囊），滚动时多张全宽玻璃同时捕获背板，造成严重卡顿。
- `rebuildSource` 虽然已改为三列海报，但所有海报卡和分类胶囊仍然一次性全量挂载；分类胶囊和搜索清除按钮还是 glass 叠 glass 的嵌套层。

## 修复内容

- 订阅根列表 `rebuildList`：Hub 订阅、BOX 订阅区改为三列 4:3 海报卡（单层玻璃卡片、封面占位 + 格式/版本徽标、两行标题、单行副标题），保留长按分享/删除与空态说明卡。
- 订阅广场（源广场）`rebuildCatalog`：改为三列海报卡（已安装 / 导入角标，点封面直接导入），顶部增加「全部 / 未安装 / 已安装」分类胶囊；删除整卡玻璃 + 嵌套导入玻璃胶囊的双层结构。
- 订阅详情 `rebuildDetail`：改为居中 244×366 Hero 封面、居中标题/元信息、标签流、简介 3 行折叠/展开、强调色 54 高「浏览来源内容 / 进入来源内容」胶囊、48 圆形分享按钮（Hub）与 48 圆形齿轮按钮；频道与来源入口分区展示，来源行点击统一发 `sourceOpen|`，BOX 可直接进入对应 WeBox 模块；原底部删除按钮收进齿轮菜单。
- 齿轮菜单新增 `channelMenuRecordMode`（订阅操作）：Hub 显示「分享 JSON / 重新加载订阅 / 删除此订阅」，BOX 显示「重新加载订阅 / 删除此订阅」。
- 性能：新增 `WindowSlot`、`addWindowedCard`、`syncWindow`、`scheduleWindowSync` 视口窗口挂载，只真实创建并挂载视口上下 0.45 屏内的海报卡，空槽位用透明 View 撑滚动高度；解绑卡片保留至多 24 张缓存供回滚复用。`rebuildList`、`rebuildCatalog`、`rebuildSource` 全部接入；分类胶囊与搜索清除改为普通圆角 View，不再嵌套玻璃。
- 修复 state 切换时重置 `catalogFilter` / `recordSynopsisExpanded` / `channelMenuRecordMode`，避免跨页面状态残留。

## 门禁与验证

- 新增 `SubscriptionRound69Test` 4 条静态契约单测；新增 BH84 门禁（窗口挂载、三列海报、源广场分类胶囊、244×366 Hero、进入/浏览来源内容、齿轮菜单订阅操作、取消旧非窗口/嵌套玻璃残留、三份更新清单本轮 3 条 JSON notes 一致、文档登记），附带正反夹具；BH83 改判为只校验清单结构、不再绑定上一轮 notes 文本。
- 本轮只更新本次修改的更新说明（3 条，1. 2. 3. 序号单行），不包含历史累计内容。
- 静态验证：构建标识 `14f0f2ab2a0a577c`；全量构建 BUILD SUCCESSFUL（5m 9s）；76 个测试类 / 386 条单测（0 failures、0 errors、7 skipped）；`run_gates.py --selftest` ALL PASS、正式门禁 99 项 ALL PASS；Release 22,119,259 字节 SHA-256 `1d8ba88418a3f995efdd847ab8ef6053f7ad6e62cdf3ecba793440c2b3ed9291`；Debug 43,127,136 字节 SHA-256 `04e19be77ac1d353ce400fa631aa9e89060f6948f7ed012db7870e4439de661d`；v2/v3 签名与 zipalign 通过、仅 arm64-v8a。
- **真机未验收**：源广场实际滑动帧率、三列海报和订阅详情的实际观感与点击跳转、BOX 合集模块切换、深浅色可读性均需真机复核。
