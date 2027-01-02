# 第三方组件与许可证声明

## Hentai-Park 过门能力（AGPL-3.0）

- 上游项目：https://github.com/twobirdsfly/Hentai-Park/tree/main
- 参考提交：`bba7175ad30f5a10775faacfc8bb9412fb0e8d7e`（初版参考）与 `e9df6b43783740a534580d86b00b71020ef22a54`（v0.18.6，第三十二轮完整过门能力对齐）
- 许可证：GNU Affero General Public License v3.0（AGPL-3.0）
- 使用范围：本轮「发现 / 订阅」模块的过门能力（Cloudflare Turnstile 控件检测、shadow DOM 采集、
  隐藏 WebView 合成触摸、验证文档稳定等待与 Cookie 会话校验）。
- 对应文件：
  - `app/src/main/java/com/hzs/mo/domain/gate/GateChallengeScripts.kt`（`CHALLENGE_INPUT_SCRIPT`
    由 Hentai-Park `BrowserChallengeInput.kt` 的 `challengeScript` 改写对象名得到；`CONFIRMATION_SCRIPT`
    由 `native/park-ffi/src/confirmation.js` 移植为 `__momConfirmation`（补充 `__momConfirmationDocument` /
    `__momConfirmationSubmitted` 状态标记，规则选择器与问卷答案由 Kotlin 侧注入）；`DOCUMENT_STATE_SCRIPT`
    为 MOM 自研的通用年龄门/确认按钮状态机；已移除自研浏览器指纹覆盖脚本）；
  - `app/src/main/java/com/hzs/mo/domain/gate/GateChallengePolicy.kt`（按上游 `BrowserChallengeInput.kt`
    的校验规则用 Kotlin 重写）；
  - `app/src/main/java/com/hzs/mo/domain/gate/GateRuleRegistry.kt`（按上游 `assets/sources/*` 的
    `network.confirmation` 与浏览器模式声明整理的 FC2/MGStage/JavBus/JavDB/SpankBang/iXXX/itch.io/LTX 等规则，
    JavBus 20 题答案来自上游 `metadata-javbus.js`）；
  - `app/src/main/java/com/hzs/mo/domain/gate/GateCookieCodec.kt` 与 `app/src/main/java/com/hzs/mo/data/GateCookieStore.kt`
    （按上游 Cookie 匹配/来源分桶隔离语义用 Kotlin 重写，未复制上游源码）；
  - `app/src/main/java/com/hzs/mo/domain/gate/GateTransportPolicy.kt`（按上游 `park_runtime.js` 的
    `challengePage` / `shouldBrowserFallback` / `firewallBlocked` 语义重写）；
  - `app/src/main/java/com/hzs/mo/data/GateWebSession.kt`（按上游 `BrowserChallengeInput.kt` /
    `BrowserConfirmation.kt` / `AndroidSourceBrowser.kt` 的过门流程用 Kotlin/Android WebView 重写，
    含 3 个 WebView 缓存、30 秒空闲回收、同来源请求合并、前后台暂停/恢复上限、多 Profile/逻辑隔离）。
- 上游实现为 Android/Kotlin + rust FFI；本项目未引入 rust FFI，确认流程改为等价的原生 JS 状态机。
- 分发本工程源码或二进制时须遵守 AGPL-3.0 的对应义务；上游版权归 Hentai-Park 作者所有。

## AndroidX WebKit

- `androidx.webkit:webkit:1.14.0`，Apache License 2.0，用于 `WebViewCompat.addDocumentStartJavaScript`
  在文档开始阶段注入过门检测脚本，以及 `WebViewCompat.setProfile` / `WebViewFeature.MULTI_PROFILE` /
  `ProfileStore` 实现按来源多 Profile Cookie 隔离。
