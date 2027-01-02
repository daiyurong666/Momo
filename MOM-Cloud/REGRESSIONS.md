# MOM 全项目前后端审查与回归记录

日期：2027-01-02  
范围：`MOM` iOS、`MOM-Cloud` React/Hono/Cloudflare Worker、`MOM-Edge` 实际 Worker 入口。  
版本边界：iOS 保持 0.13.3 / build 150，本轮未滚动版本。

## 审查方法

从真实页面、公开 API、外部 HTML 解析和异步动作入口追踪状态变化。数组下标、强制类型转换、`decodeURIComponent` 等静态命中只有在上游约束不足以保证安全时才列为缺陷；已被源码证据否决的候选不计入修复。

修改前证据：

- 在正确工程目录运行 iOS 行为基线：2982 项通过、0 失败。
- MOM-Cloud 原前后端生产构建通过。
- 新增真实组件回归在原实现上出现 3 项失败：统计失败清零、LTX 列表被统计失败拖垮、旧登录态响应覆盖新内容。
- 123AV 生产解析函数夹具在原实现上因畸形编码抛出 `URIError: URI malformed`；正常编码用例通过。
- MOM-Edge 的 `worker.js`、`edgetunnel.js`、`_worker.full.js` 均通过 Node 语法检查。生产入口为 `worker.js` 导入 `edgetunnel.js`；本轮未修改 Edge 业务实现。

## 本轮确认并修复

### CLOUD-FRONT-001：概览把读取失败误显示成零

原实现用 `null` 接收失败的统计结果，再通过 `?? 0` 写入全局状态；配置和来源列表也可能被失败结果替换为空。现仅在对应 `PromiseSettledResult` 为 fulfilled 时更新状态，失败时保留上次成功数据。成功返回真实 `0` 或空数组仍正常落地。

### CLOUD-FRONT-002：LTX 辅助统计失败拖垮目录列表

原实现把目录和统计放入 `Promise.all`，任一失败都会丢弃另一项成功结果。现分别接收两个 settled 结果：目录成功就展示目录，统计成功就更新统计，任一失败仍显示明确错误。

### CLOUD-FRONT-003：旧登录态请求覆盖新内容

LTX 高分推荐原加载、同步和单条链接刷新都没有请求归属检查。现使用登录态 generation 与加载序号共同判定：登录态变化、组件卸载或更新加载开始后，旧响应、旧错误和旧动作收尾均不得写回。切换登录态时清除旧账号数据并重置动作状态，避免旧内容残留和按钮卡在处理中。

### CLOUD-BACK-001：单个畸形 123AV 链接中断整页搜索

`find123avSearchCard` 原直接解码外部 href 的 slug，畸形百分号编码会抛错并中断后续卡片。现只跳过坏链接，继续搜索有效候选；正常百分号解码与候选评分顺序不变。

## 可执行回归

统一执行：

```bash
npm --prefix MOM-Cloud test
npm --prefix MOM-Cloud run build
```

当前结果：前端 2 个测试文件、5 项真实组件测试全部通过；后端 2 项生产源码解析测试全部通过；前端 TypeScript、Vite 生产构建和后端 TypeScript 检查通过。

构建/测试工具链同步升级为 Vite 8.4.6、React 插件 6.4.0、Vitest 5.1.2、jsdom 31.3.0，并由 Tailwind 复用同一 Vite 8，消除了本轮新增测试依赖及旧前端构建链的已知 critical 告警。`localtunnel` 仅用于 `lt` 本地隧道命令，已从根包运行时依赖移入开发依赖且保留原命令；官方 npm `--omit=dev` 审计结果为 0 个已知告警。完整审计仍报告 5 个 high，全部位于本地开发工具 `localtunnel` 与 `Wrangler/Miniflare` 的依赖链；未采用更旧的降级包掩盖告警，二者不进入生产依赖树。

前端测试直接渲染 `App` 与 `LtxHighlightsPanel`，模拟接口失败、真实零值、乱序加载和旧同步动作完成。后端测试从 `backend/src/index.ts` 提取当前生产解析函数执行，不维护一份复写的解析替身。

## 门禁与交付边界

- B916 检查上述业务结构、7 项回归、Cloud 生产构建、Edge 入口语法和本文档。
- 发布夹具与安全轮次夹具登记相同修复，防止后续源码包遗漏。
- 云主机验证不等于 Cloudflare 生产部署验收；本轮 Wrangler 检查返回未认证，未执行生产迁移或 Worker 部署，线上仍为修复前版本。
- Release 工作流先验证源码 ZIP 的 SHA-256，再检查解包路径、同步 `MOM/` 与 `MOM-Cloud/` 到 GitHub `main`，最后更新 IPA 和源码 Release 资产；避免 GitHub 源码与交付快照不一致。
- iPhone 真机 UI、网络、上传、后台定位与真实源站行为未在本轮验证，不标记为真机通过。
