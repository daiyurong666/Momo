# 第八十一轮：UiUi P0/P1/P2 审查缺陷修复与玻璃渲染降载

> 触发：用户要求继续修复并验证此前修复是否生效。版本保持 **0.4.4 / build 8**。本轮区分源码、JVM 静态契约、原生可执行行为测试、Android 构建与真机验收；**无真机、无模拟器，真机未验收**。

## 原因级修复

1. **快速切页退出回调误删新页面**：`PageTransition` 取消时不再执行业务清理；`ShellRootViewController` 仅当 outgoing 不是当前选中页时才隐藏/移除。布局只在尺寸变化时 reset/重排页面。
2. **动画轨道残留与属性连带取消**：新增 `ViewAnimationState::cancelProperty`、`View::cancelTransformAnimation()`。取消加性 Transform 时保留显示快照并仅断开该属性，不再调用 `state->stop(false)` 连停同组 alpha；多条加性轨道统一取消时避免跳变。
3. **弹簧接管完成状态错误**：进程内 Spring 被新动画接管时以 `finished=false` 结束旧回调，避免旧退出回调被当成自然完成。页面动画按真实业务顺序先取消旧 Transform，再启动新 Spring。
4. **`setFrame` 与交互状态悬空**：遇非 identity transform 时先取消轨道，清除交互变换并通知 `Interaction::hostDidResetTransform()`，再复位呈现层并继续布局；`FlexInteraction` 同步退出按压/拖拽态。
5. **帧循环与触摸异常刷屏/卡死**：`UiUiAndroidHost` 对 tick 失败做 16ms→200ms 指数退避和日志限流；触摸 End/Cancel 的 contact 在 `sendEvent` 成功后才删除，异常时取消指针并清空 contacts/buttons。
6. **卡片原位展开与 zoom 返回**：发现页/订阅页通过 `attachCardTap` 记录源卡片锚点。进入时整页从卡片矩形展开；返回时保留旧详情 ScrollView 作为退出层，新列表在下方进入，旧详情缩回卡片后再移除。完成和取消都会清理退出层；恢复目标列表滚动位置并换算锚点坐标，避免落点漂移。
7. **动画期间重复布局**：`ZoomTransitionController` 固定目标页最终 frame，每帧只更新 transform，不再逐帧整页 `setFrame`。
8. **玻璃嵌套与运行期降载**：玻璃卡内部 9 处角标/操作胶囊改普通语义填充，保留外层玻璃；`GlassRenderScheduler::noteBudgetOutcome` 接入帧观察，持续超预算/慢帧时动态背景 30fps→12fps，健康帧后恢复；每 0.5 秒执行嵌套与 BackdropGroupBudget 审计并输出日志。
9. **选择组件生命周期与过滤布局**：`SelectButton` 使用弱回调并在析构时断开面板；`SelectListPanel` 使用 ScrollView，过滤后按可见行重算高度、内容尺寸和布局宽度。
10. **无动画立即落位**：`performWithoutAnimation` 先取消同属性旧轨道，再立即写值，旧动画不能在下一帧覆盖新值。
11. **宿主机可执行验证阻塞**：明确 `SpringTolerance` 参数类型，消除 FlexInteraction 与 Switch 在 GCC 下的重载歧义；不改变 Android 动画行为。
12. **覆盖镜像一致性**：本轮修改的 UiUi 源码、内部头、平台宿主及顶层 CMake 均同步到 `UiUiShell/uiui-overlay/`。

## 已执行的行为验证

- 新增独立原生目标 **UiUiRound81AnimationTests**，实际运行输出：`UiUi Round81 animation regression tests passed`。
- 原生回归覆盖六组行为：Transform 取消不连停 alpha；`setFrame` 后旧 Transform 不回流；无动画赋值立即生效；页面 Spring 替换按取消完成；进程内 Spring 接管按取消完成；多加性轨道取消保持连续。
- JVM 静态契约：`UiUiArchitectureRound81Test` 5 条，并保留项目其余 JVM 测试作为回归。
- 新增 **BH97** 及正反夹具，检查取消语义、反向 zoom 退出层、属性级取消、原生测试目标、异常隔离、玻璃降载、选择组件和 overlay 一致性。
- 历史 `UiUiViewAnimationTests` 仍包含已移除的 `AnimationCurve` 旧 API，本轮没有把该旧目标列入通过范围；Round81 使用独立、可编译的当前 API 测试目标。

## 未验收范围

- 没有真机、模拟器或可用 `/dev/kvm`，因此真实触摸恢复、页面逐帧像素、发现页线上模块加载、Adreno/Mali GPU 耗时、低端机 FPS/120Hz 抖动均**未验收**。
- 本轮已减少布局回流、嵌套玻璃和动态背景无效刷新，但 DirtyRegionTracker、BlurTextureCache 与完整 IPR 提交/裁剪调度并未因此全部重写，不能声称所有低端机都已保证流畅。
- 最终 Android 构建、JVM 总数和正式三大门禁结果以 `docs/BUILD_REPORT.md` 的实际记录为准；门禁自检不等同正式门禁，编译通过不等同真机验收。
