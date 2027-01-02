# 第八十三轮：UiUi 与快闪/发现/订阅审查修复（BH99）

## 范围与证据边界

- 版本保持 **0.4.4 / build 8**；用户未要求“滚动版本”。
- 对照源码：本地 `ios_ref_013/src/Sources`，不是参考会话标题或历史结论。
- 本轮实际修改：快闪随机池与已看状态、JAV 回环监听重建/线路过滤/清晰度解析、共享图片缓存所有权与回收、公共按压反馈、系统减弱动态效果、zoom 圆角连续变化、发现与订阅左缘交互返回。
- 已执行源码静态检查、JVM 测试、宿主编译/原生测试及 Android 构建。**真机未验收，模拟器未验收**；当前环境无 ADB 设备、无 KVM，可用 TinyDroid 无 Vulkan，不能生成有效 FPS/GPU 数据。
- 本文的“完全等价”只作为审查目标，不是已达成结论。未接入可见 UI 的 JAV 清晰度标签、完整源选择/播放差分及设备手势与性能仍属于未闭合范围。

## 决定性缺陷与原因级修复

### 1. 快闪与 iOS 随机池语义不一致

旧 Android 使用固定页顺序、会话内去重、Cloud 60 条批次及本机 seen 上传；刷新和续页还存在 Android 自造的回收重试。现按 `FlashFeedStore.swift` / `FlashCloudRandomService.swift` 实现：

- 本机 1～10 页随机队列；跨启动保存最近 3500 个已展示 ID；
- Cloud 匿名 client、每批 24 条、本机直连回退及分级熔断；
- Cloud 空批次或续页没有新条目时回退本机，不再提前报错；
- 只有刷新会在第一轮无新内容时清空 seen 并再扫最多三页；普通续页不重置队列、不重放已看内容；
- 每批内容随机打乱，并避免刷新首条与上一首条重复；
- 元数据按 iOS 每批最多 20 路并发补判；缓存按 24 小时 TTL 和 2000 条上限裁剪；
- 网络失败保留当前已展示条目，不回放旧 Feed 快照。

### 2. JAV 回环端口失效后仍被复用

修复前关闭真实 `ServerSocket` 后，下一次租约仍返回旧端口并产生 `ConnectException`。现通过 socket 的 bound/closed 状态判断健康，失效时完整清理旧 socket 与端口并重建；accept 退出只清理由自己持有的同一 socket。新增真实回环重建测试。

`JavStreamFilter` 已对齐 preview/sample/trailer、广告、magnet/ed2k 和广告 host 过滤；JavPlayPro 的 PNG/JPLP/JPVR 容器不再被普通图片扩展名误杀。`JavQualityProbe` 已覆盖 HLS 最高 RESOLUTION、H.264 SPS、MP4 tkhd/avcC 和容器解包。**该探测尚未接到可见线路质量标签或源选择 UI，不能据此宣称播放界面完全等价。**

### 3. 图片完成历史绕过 LRU 字节预算

共享解码器本身只有一套 worker 和 160MB LRU，不存在“每页六个线程”的当前缺陷。真实问题是完成队列可保留最多 512 个强图片引用，绕过 LRU 预算；系统内存回调又未清理像素缓存。

现首次投递后释放完成记录中的强图片，后续页面从共享 LRU 补收；`trimMemory()` 同时清理 LRU、失败集合与完成历史中的图片引用，并接入 JNI 内存回调。若内存在页面补收前被回收，页面会把“成功但像素已释放”的记录重新入队，不会误当解码失败而永久留下空白封面。

### 4. 按压、减弱动态效果和模块反馈不统一

发现、快闪、设置、识图、权限与搜索框的局部 recognizer 已继承公共 `PressFeedbackTapGestureRecognizer`，统一松手/取消先恢复再派发，避免 transform 与布局冲突。通用卡片采用 0.96/0.78；JAV/黄果卡片采用 iOS 的 0.93/0.76 并触发 light impact。系统 `ANIMATOR_DURATION_SCALE=0` 会桥接到 native reduced-motion，仅保留透明度反馈。

### 5. zoom 与左缘返回装配错误

发现/订阅卡片真实调用链保留 UiUi transform/alpha 动画轨，新增转场期源圆角到目标圆角的连续 morph，不逐帧 setFrame。左缘 28pt 手势直接挂在页面 owner，不使用遮挡层；进度更新连续驱动 transform、透明度和圆角，完成仍走原 `back` 事件，取消弹簧恢复。

完整构建曾实际发现重复方法错误：订阅实现被误插入发现类，订阅自身缺少方法。同时订阅锚点记录使用 owner 坐标，读取却按 superview 坐标换算。现已修正类归属，并让发现与订阅统一在父视图坐标记录/读取锚点。

## 修复前后验证

- 修复前新增快闪检查 7 项中 6 项失败；JAV 网关测试真实复现 `ConnectException`。
- 第八十一/八十二轮旧修复复验 11 项通过。
- 修复后全量 JVM：**94 个测试类 / 468 条用例，0 失败、0 错误、7 跳过**；`ProjectAuditRound83Test` 5 条与 `FlashFeedEngineParityRound83Test` 3 条均实读通过。
- 宿主原生：图片所有权与 trim、通用及 0.93/0.76 按压、zoom 圆角/交互取消/reduced-motion、UiUi Round81 动画均通过。
- 最终 Android `testDebugUnitTest + assembleDebug + assembleRelease`：**BUILD SUCCESSFUL（6m 18s）**；Kotlin/Java、C/C++/CMake 告警和 R8 Missing class 均为 0。
- Release APK 已 zipalign、v2/v3 签名并通过 16KB 对齐检查；仅 `arm64-v8a`。门禁夹具自检 ALL PASS，正式 **SQ/BW/BH 共 114 项 ALL PASS**。
- 构建环境曾因双 Java 编译进程与六个 Clang 占用约 7GB 而等待内存页；停止旧任务后使用单进程低并发续建。该现象是构建环境资源问题，不是产品代码失败。

## 未闭合项与最小设备验收

1. **完全等价尚未证实**：JAV 可见清晰度标签/源选择、发现与订阅全部按钮/颜色/封面/分类/解密/网关矩阵仍需继续差分；不能用类名存在或解析器测试替代端到端验证。
2. **真机未验收**：zoom 视觉连续性、左缘手势与滚动/返回按钮仲裁、light impact、系统减弱动态效果、内存压力后封面恢复均需设备操作。
3. **模拟器未验收**：没有当前构建的 FrameMetrics、GPU 时间戳、截图或 FPS；不得给出低端机流畅保证或提升百分比。
4. 性能优化没有关闭/降级液态玻璃、弹簧或 zoom；当前优化证据是所有权、分配、重复布局与回收路径，设备收益仍需同版本 A/B 测量。
5. 最小设备验证：安装同版本新构建，分别操作发现/订阅进入与左缘返回、JAV/黄果按压、快闪 Cloud 开关与断网刷新；在开发者选项把动画缩放设为 0；触发系统内存压力后重开页面；采集 `app.log`、`render.log`、FrameMetrics 与可复现模拟器配置。
