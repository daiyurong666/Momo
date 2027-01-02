# MOM 全项目性能审查与优化记录

版本：0.13.3（build 150，同版本重建）  
审查日期：2027-01-02  
执行环境：Linux x86_64 云主机，Swift 6.4.2；无 iPhone 真机。

## 结论

本轮遍历 `Sources`、`tools`、构建入口与 vendored SwiftSoup，共扫描 439 个代码文件、150,085 行。完整、可复算的文件与模式清单见 `gates/performance/project-audit.json`，生成工具为 `tools/performance/project_audit.py`。

扫描覆盖 DOM 解析、正则创建、日期格式化、同步文件 I/O、定时器/轮询、集合变换、SwiftUI 容器和 MainActor 工作。静态命中只是调查线索，不等于缺陷，也不直接换算性能收益。

目前只有 **PERF-001：JavDay / JavRanking 详情复用已解析 DOM** 完成 correctness oracle、错误变体敏感性检查和同合同 A/B，并在限定的主机微基准中判为 `ACCEPT`。其余 UI、网络、上传、定时器及一次性 I/O 命中没有足够运行证据，本轮没有盲目改写。

## PERF-001：问题与实际入口

真实调用入口位于 `Sources/MOMJav/JavService.swift`：

- JavDay 详情加载与 JavDay 播放源详情解析都进入 `JavHTMLParser.parseJavDayDetail`。
- 基线先为标题构建一次完整 SwiftSoup DOM；随后 `metaContent` 又分别针对 `og:title`、`og:image`、`description`、`og:description` 解析同一整页，共 5 次整页 DOM 构建。
- JavRanking 详情基线包含初始 DOM、2 次 meta DOM 和磁力区 DOM，共 4 次。

修复位于 `Sources/MOMJav/JavHTMLParser.swift`：JavDay 的标题与所有 meta 共用调用方已经构建的 Document；JavRanking 的标题、meta 与磁力区也共用同一 Document。`property` 优先、`name` 回退顺序不变；独立调用 `parseJavRankingMagnetEntries(_:)` 时仍保留原解析入口与失败语义。

## 正确性证据

基准直接编译工程中的真实解析器、模型、剧照/评论解析器及 vendored SwiftSoup，不使用另写的解析替身。

8 组 fixture 覆盖：完整详情、空输入、未闭合 HTML、缺失字段、`property/name` 优先级、HTML 实体解码、JavRanking 拒绝页、磁力与评论输出。完整 `JavItem` 使用 sorted-key JSON 逐字节比较。

- baseline：8/8 通过。
- candidate：与 baseline 完整输出完全一致。
- 错误 mutant：故意把 meta 属性优先级从 `property/name` 颠倒为 `name/property`，oracle 成功捕获差异。
- 轻量守卫：`guard-result.json` 为 PASS，包含当前源码 SHA-256、等价结果、错误变体捕获和三项结构代理检查。

证据：`gates/performance/jav-dom-reuse/baseline-oracle.json`、`candidate-oracle.json`、`mutant-oracle.json`、`guard-result.json`。

## 性能合同与结果

受控条件：

- 同一 Swift 6.4.2、相同 `-O` 编译和 SwiftSoup 依赖。
- 固定 700 个噪声块的合成详情 HTML；JavDay workload 为 185,665 UTF-8 字节。
- 每进程 8 次解析；每侧每 workload 12 个独立进程样本；AB/BA 交错。
- 每侧每 workload 一次未记录预热；测量时关闭额外 profiler。
- 预登记采纳门槛：每个 workload 的“中位耗时相对下降”95% bootstrap 区间下界严格大于 30%；bootstrap 20,000 次，种子 20270102。

| workload | baseline 中位数 | candidate 中位数 | 点估计减少 | 95% bootstrap 区间 | 判定 |
|---|---:|---:|---:|---:|---|
| JavDay 固定大详情 | 1519.909263 ms | 448.567391 ms | 70.4872% | 70.0629%–70.6894% | ACCEPT |
| JavRanking 固定大详情 | 1184.919596 ms | 329.249084 ms | 72.2134% | 71.3799%–72.9286% | ACCEPT |

基线前后半段中位数比分别为 1.0096504 和 0.9974311。两侧 benchmark checksum 一致；无崩溃、超时、非法样本或静默过滤。全部原始样本、实际运行顺序、环境指纹与版本哈希保存在 `experiment.json` 和 `raw-samples.json`，裁决保存在 `verdict.json`。

**适用边界：** 以上数字只代表该 Linux 主机的固定合成 HTML 解析计时区间，不能外推为 iPhone 页面打开、网络下载、整体 App 或真实源站同比例提速。

## 复现与回归守卫

轻量正确性与结构守卫：

```bash
python3 tools/performance/jav_dom_reuse/guard.py
```

完整实验需要冻结的 baseline 文件。已有原始样本随源码保留；解析器相关结构或规则变化时必须重新建立对应 baseline 并重跑完整 A/B，不能只运行快速守卫后宣称新的性能收益。

行为门禁 B915 检查：DOM 复用结构、旧整页 meta 入口移除、独立磁力公开契约、8 组 oracle、错误变体敏感性、当前源码 SHA 与 ACCEPT 证据绑定，以及每侧 12 个独立样本和预登记区间门槛。发布夹具与安全轮次夹具也加入相同修复的回归断言。

## 未修改与未测量项

- 正则、DateFormatter 与同步文件 I/O 的部分调用位于登录、设置导入导出或失败恢复等一次性路径；没有调用频率与等价性证据时不做全局机械替换。
- SwiftUI 列表、动态背景、播放器与 MainActor 路径需要 iPhone 帧时间、内存与交互 workload；当前主机无法形成有效 A/B。
- 115 上传仍保留默认 4 路、上限 6 路及共享票据池；真实账号网络吞吐未测，不宣称具体提速比例。
- 真实源站 HTML 回归、iPhone CPU/内存、页面打开耗时、UI 流畅度、后台定位与真实上传性能均属于未真机验收项。
