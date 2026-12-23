# MOM Android 更新通道

本目录为 MOM Android 版独立更新通道，**不修改仓库根目录 iOS 使用的 `MOMUpdate.json` / `ReleasePlan.json`**，避免破坏 iOS 0.9.9 更新链路。

- 最新版本：0.23.0（build 23）
- 更新清单：android/MOMUpdate.json
- Release：[android-v0.23.0](https://github.com/daiyurong666/Momo/releases/tag/android-v0.23.0)
- APK：https://my.feishu.cn/file/D7arb6qa4o1J28xsSuOcikHl6j2
- 源码 ZIP：https://my.feishu.cn/file/HmzlbFUaMoLrG0xgwFUci3536f5
- 验收报告：https://my.feishu.cn/file/Jiarb3e44ojGG7xRrV8cWH3T6qg
- APK SHA-256：`722b68f0b8cc99a96ede164bd53cd7092a10a2d54383d40e8dcf5463f1cb5c3d`
- 源码 ZIP SHA-256：`925aaa2e0e8c93b13ef6824a5868680c35b46c730eae2bd19fdd2f6b2da101ea`

## 更新内容

MOM Android 0.23.0（build 23）更新内容：
1. 新增 Peach 抓取控制层：统一处理大小写无关请求头、HTTP 日期与 Retry-After、响应结果分类（成功/挑战页/限流/鉴权/拦截/客户端/服务端/网络错误），为后续重试与浏览器回退提供统一依据。
2. 新增按域名自适应限速：根据请求延迟、失败类型与 Retry-After 动态调整访问间隔，支持并发目标、指数退避、冷却预约与重置，降低触发风控的概率。
3. 补齐文本与 Cookie 解析：支持 UTF-8/UTF-16/ISO-8859-1/Windows-1252 解码与 charset 自动嗅探，解析合并 Set-Cookie、Domain/Path/Max-Age/Expires/Secure/HttpOnly 与删除标记。
4. 新增代理路由数据层：支持 http/https/socks5 代理解析、凭据安全显示、代理错误识别、轮询代理池与失败冷却退避，以及环境变量/JSON 配置加载；同时提供桌面与移动浏览器请求画像。
5. 刮削链路接入响应分类与域名限速，保留既有 404/410 缺失、403/429/503 验证与其他非 2xx 瞬态判定；本版升级至 0.23.0（build 23），宿主机 41 个 C++ 测试函数全过、静态检查 6/6、干净重建成功，真机与实网验收尚未执行，按用户要求不移植 DJu。

## 已同步 Release 历史

- 0.23.0（build 23）：Peach 抓取控制 / 域名自适应限速 / 文本与 Cookie 解析 / 代理路由数据层
- 0.22.0（build 22）：Peach 播放回环网关 / HLS 改写 / Range 流式 / 云播接入
- 0.21.0（build 21）：Peach 女优资料链路 / 人物汇索引 / 女优头像库 / 女优资料页
- 0.20.0（build 20）：Peach 工具层补全 / 会话恢复 / 别名账本 / robots / 链接提取 / 响应缓存
- 0.19.0（build 19）：Peach 115 产物上传 / 截帧识图 / 翻牌抽选
- 0.18.0（build 18）：Peach 媒体库 / NFO / 扫描 / 刮削
- 0.17.0（build 17）：Peach 115 账号 / 登录 / 签名 / 云播
- 0.16.0（build 16）：MOMHub 运行时与播放（补同步 GitHub Release）

每次发布将版本计划写入 `android/releases/<version>.json` 并更新 `android/MOMUpdate.json`，`.github/workflows/publish-android-release.yml` 会创建或更新对应 GitHub Release。
