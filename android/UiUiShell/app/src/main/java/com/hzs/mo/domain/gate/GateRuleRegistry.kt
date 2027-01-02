package com.hzs.mo.domain.gate

import java.net.URI
import java.util.Locale

/** 声明式确认题（对齐 Hentai-Park `network.confirmation.auto.questionnaire.answers`）。 */
data class GateQuestion(val question: String, val answer: String)

/** 多阶段问答确认：每个文档代次最多提交一次，跨文档最多 [maxSubmits] 次。 */
data class GateQuestionnaireRule(
    val rowSelector: String,
    val submitSelector: String,
    val answers: List<GateQuestion>,
)

/** 出生日期确认（固定填入 1999-12-31，对齐 Hentai-Park BrowserConfirmation）。 */
data class GateBirthDateRule(
    val dateSelector: String? = null,
    val yearSelector: String? = null,
    val monthSelector: String? = null,
    val daySelector: String? = null,
)

/**
 * 站点声明式确认规则：
 * - [selector]：确认层/年龄门出现即表示仍被拦截；
 * - [readySelector]：正文就绪元素；
 * - [requiredCookies]：按 Cookie 名精确判定确认/登录完成；
 * - [clickSelector] / [checkSelector] / [birthDate] / [questionnaire]：同源、表单安全校验后的自动确认动作。
 */
data class GateConfirmationRule(
    val selector: String,
    val readySelector: String? = null,
    val requiredCookies: List<String> = emptyList(),
    val clickSelector: String? = null,
    val checkSelector: String? = null,
    val questionnaire: GateQuestionnaireRule? = null,
    val birthDate: GateBirthDateRule? = null,
    val message: String = "站点确认未自动完成，请重试",
    val timeoutMs: Long = 18_000L,
    val maxSubmits: Int = 4,
)

/** 单个来源域过门规则；[host] 为注册域，自动包含子域。 */
data class GateSiteRule(
    val id: String,
    val title: String,
    val host: String,
    val browserMode: Boolean,
    val confirmation: GateConfirmationRule? = null,
    val requireAnyCookie: Boolean = false,
    val timeoutMs: Long = 55_000L,
    val gateHints: List<String> = emptyList(),
) {
    val usesBrowser: Boolean get() = browserMode || confirmation != null
    val bucket: String get() = host.trim().lowercase(Locale.ROOT).trimEnd('.')
}

/**
 * 本项目来源过门规则注册表（规则取值来源：Hentai-Park 各源脚本 `network.confirmation`，
 * 上游为 AGPL-3.0，归属与改动说明见 THIRD_PARTY_NOTICES.md）。
 *
 * 覆盖范围：
 *  - 声明式确认：FC2、MGStage、JavBus（含 20 题驾考问卷）、JavDB、Spankbang、iXXX、itch.io；
 *  - 浏览器模式：LTX、JavRanking / JavPlayPro、Jable、MissAV、SupJav、JavLibrary、FC2PPV-DB、JAVten；
 *  - 其余未声明来源保持原生 HTTP，不触发浏览器回退，避免放大耗时和误触风控。
 */
object GateRuleRegistry {

    private val LTX_RULE = GateSiteRule(
        id = "ltx",
        title = "LTX",
        host = "ltxlib.dpdns.org",
        browserMode = true,
        requireAnyCookie = true,
        timeoutMs = 55_000L,
    )

    private val FC2_RULE = GateSiteRule(
        id = "fc2",
        title = "FC2",
        host = "fc2.com",
        browserMode = true,
        confirmation = GateConfirmationRule(
            selector = "[data-modal=\"agecheck\"][aria-hidden=\"false\"]",
            readySelector = "[data-form=\"search\"], form[action=\"/search/\"], .items_article_headerInfo, .items_article_MainitemNameTitle",
            requiredCookies = listOf("wei6H"),
            clickSelector = "[data-modal=\"agecheck\"] [data-button=\"yes\"]",
            message = "FC2 年龄确认未自动完成，请手动打开站点验证",
        ),
        gateHints = listOf("data-modal=\"agecheck\"", "data-modal='agecheck'"),
        timeoutMs = 55_000L,
    )

    private val MGSTAGE_RULE = GateSiteRule(
        id = "mgstage",
        title = "MGStage",
        host = "mgstage.com",
        browserMode = true,
        confirmation = GateConfirmationRule(
            selector = "#entry_column:has(#AC), body#entry:has(a[href=\"javascript:goSite();\"])",
            readySelector = "#center_column, .detail_data, #header_nav",
            requiredCookies = listOf("adc"),
            clickSelector = "#entry_column #AC, body#entry a[href=\"javascript:goSite();\"]",
            message = "MGStage 年龄确认未自动完成，请手动打开站点验证",
        ),
        gateHints = listOf("id=\"AC\"", "id='AC'", "goSite()", "id=\"entry_column\"", "id='entry_column'"),
        timeoutMs = 55_000L,
    )

    private val JAVBUS_RULE = GateSiteRule(
        id = "javbus",
        title = "JavBus",
        host = "javbus.com",
        browserMode = true,
        confirmation = GateConfirmationRule(
            selector = "#ageVerify, form:has(input[name^=\"userAnswers\"])",
            readySelector = "#waterfall, .info, .alert, .not-found",
            requiredCookies = listOf("age"),
            checkSelector = "#ageVerify #form1 input[type=\"checkbox\"]",
            clickSelector = "#ageVerify #form1 input[type=\"submit\"]",
            questionnaire = GateQuestionnaireRule(
                rowSelector = "form:has(input[name^=\"userAnswers\"]) li",
                submitSelector = "form:has(input[name^=\"userAnswers\"]) button[type=\"submit\"]",
                answers = listOf(
                    GateQuestion("年龄在70周岁以上的驾驶人多长时间要提交一次身体条件证明？", "B. 每1年"),
                    GateQuestion("造成致人轻伤以上或者死亡的交通事故后逃逸，尚不构成犯罪的，一次记几分？", "B. 12分"),
                    GateQuestion("机动车驾驶人逾期不参加审验仍然驾驶机动车的，会受到什么处罚？", "A. 200元以上500元以下"),
                    GateQuestion("隐瞒有关情况或提供虚假材料申请机动车驾驶证，申请人在多少年内不得再次申领机动车驾驶证？", "B. 1年"),
                    GateQuestion("申请轻型牵引挂车准驾车型的，年龄不得超过多少岁？", "C. 60周岁"),
                    GateQuestion("机动车购买后尚未注册登记，需要临时上道路行驶的，应当凭什么临时上道路行驶？", "A. 临时行驶车号牌"),
                    GateQuestion("在考试过程中有贿赂.舞弊行为的，申请人在多少年内不得再次申领机动车驾驶证？", "D. 3年"),
                    GateQuestion("初次申领机动车驾驶证的，可以申请以下哪种准驾车型？", "A. 普通三轮摩托车"),
                    GateQuestion("驾驶机动车行经人行横道，不按规定减速.停车.避让行人，一次记多少分？", "C. 3分"),
                    GateQuestion("机动车驾驶人户籍迁出原车辆管理所需要向什么地方的车辆管理所提出申请？", "D. 迁入地"),
                    GateQuestion("机动车驾驶人在驾驶证有效期满前多长时间申请换证？", "C. 90日内"),
                    GateQuestion("机动车驾驶证记载的驾驶人信息发生变化的要在多长时间内申请换证？", "C. 30日"),
                    GateQuestion("当事人有以下哪种行为，要承担交通事故全部责任？", "C. 发生事故后故意损坏、伪造现场、毁灭证据的"),
                    GateQuestion("驾驶机动车发生交通事故后当事人故意破坏、伪造现场、毁灭证据的，应承担什么责任？", "A. 全部责任"),
                    GateQuestion("申请人存在以下哪种行为，在一年内不得再次申领机动车驾驶证？", "B. 在考试过程中有舞弊行为"),
                    GateQuestion("超过机动车驾驶证有效期一年以上未换证被注销，但未超过二年的，机动车驾驶人应当如何恢复驾驶资格？", "B. 参加道路交通安全法律、法规和相关知识考试合格后"),
                    GateQuestion("驾驶机动车在高速公路或城市快速路上不按规定车道行驶的，一次记几分？", "D. 3分"),
                    GateQuestion("机动车驾驶人请他人代为接受交通违法行为处罚和记分并支付经济利益的，由公安机关交通管理部门处所支付经济利益多少倍以下罚款，但最高不得超过多少万元？", "B. 三，三"),
                    GateQuestion("实习期内驾驶人驾驶机动车上高速公路行驶，以下做法正确的是什么？", "C. 需要持有相应或者更高准驾车型驾驶证三年以上的驾驶人陪同"),
                    GateQuestion("驾驶机动车在高速公路上倒车的，一次记几分？", "B. 12分"),
                ),
            ),
            message = "JavBus 年龄确认/问卷未自动完成，请手动打开站点验证",
        ),
        gateHints = listOf("id=\"ageVerify\"", "id='ageVerify'", "name=\"userAnswers\"", "name='userAnswers'"),
        timeoutMs = 55_000L,
    )

    private val JAVDB_RULE = GateSiteRule(
        id = "javdb",
        title = "JavDB",
        host = "javdb.com",
        browserMode = true,
        confirmation = GateConfirmationRule(
            selector = ".over18-modal.is-active",
            readySelector = "html:not(:has(.over18-modal.is-active)) :is(.movie-list, .movie-panel-info, .empty-message, form[action=\"/user_sessions\"])",
            requiredCookies = listOf("over18"),
            clickSelector = ".over18-modal.is-active a[href^=\"/over18?respond=1\"]",
            message = "JavDB 年龄确认未自动完成，请手动打开站点验证",
        ),
        gateHints = listOf("over18-modal"),
        timeoutMs = 55_000L,
    )

    private val SPANKBANG_RULE = GateSiteRule(
        id = "spankbang",
        title = "SpankBang",
        host = "spankbang.com",
        browserMode = true,
        confirmation = GateConfirmationRule(
            selector = "#av-wrapper",
            readySelector = "[data-testid=\"video-item\"] a[href*=\"/video/\"], a[data-testid=\"video-item\"][href*=\"/video/\"], .video-item a[href*=\"/video/\"], #new-video-page",
            requiredCookies = listOf("av"),
            clickSelector = "#age-check-yes",
            message = "SpankBang 年龄确认未自动完成，请手动打开站点验证",
        ),
        gateHints = listOf("id=\"av-wrapper\"", "id='av-wrapper'"),
        timeoutMs = 55_000L,
    )

    private val IXXX_RULE = GateSiteRule(
        id = "ixxx",
        title = "iXXX",
        host = "ixxx.com",
        browserMode = true,
        confirmation = GateConfirmationRule(
            selector = "#splash-page[open], #age-verification[open], #age-verification:not(dialog)",
            readySelector = "a.item-link[href]",
            requiredCookies = listOf("splashPageAccepted"),
            clickSelector = "#splash-page .eighteen-plus-button",
            message = "iXXX 年龄确认未自动完成，请手动打开站点验证",
        ),
        gateHints = listOf("id=\"splash-page\"", "id='splash-page'", "id=\"age-verification\"", "id='age-verification'"),
        timeoutMs = 55_000L,
    )

    private val ITCHIO_RULE = GateSiteRule(
        id = "itchio",
        title = "itch.io",
        host = "itch.io",
        browserMode = false,
        confirmation = GateConfirmationRule(
            selector = ".content_warning_widget form[action=\"/content-warning\"]",
            readySelector = ".browse_games_page, .facet_explorer_page_page, .view_game_page, .game_grid_widget .game_cell, .results_column .game_cell",
            requiredCookies = listOf("itchio"),
            clickSelector = ".content_warning_widget form[action=\"/content-warning\"] button",
            checkSelector = ".content_warning_widget form[action=\"/content-warning\"] input[name=\"remember\"]",
            birthDate = GateBirthDateRule(
                yearSelector = "select[name=\"birth_year\"]",
                monthSelector = "select[name=\"birth_month\"]",
                daySelector = "select[name=\"birth_day\"]",
            ),
            message = "itch.io 年龄确认未自动完成，请手动打开站点验证",
        ),
        gateHints = listOf("content_warning_widget", "action=\"/content-warning\""),
        timeoutMs = 55_000L,
    )

    private val BROWSER_RULES: List<GateSiteRule> = listOf(
        LTX_RULE,
        GateSiteRule("ltx-alt", "LTX", "ltxlib.com", browserMode = true, requireAnyCookie = true),
        GateSiteRule("javranking", "JavRanking", "javranking.cc", browserMode = true),
        GateSiteRule("javplaypro", "JavPlayPro", "javplaypro.cc", browserMode = true),
        GateSiteRule("jable", "Jable", "jable.tv", browserMode = true),
        GateSiteRule("missav-ai", "MissAV", "missav.ai", browserMode = true),
        GateSiteRule("missav-ws", "MissAV", "missav.ws", browserMode = true),
        GateSiteRule("supjav", "SupJav", "supjav.com", browserMode = true),
        GateSiteRule("javlibrary", "JavLibrary", "javlibrary.com", browserMode = true),
        GateSiteRule("fc2ppvdb", "FC2PPV-DB", "fc2ppv-db.com", browserMode = true),
        GateSiteRule("javten", "JAVten", "javten.com", browserMode = true),
    )

    val rules: List<GateSiteRule> = listOf(
        FC2_RULE,
        MGSTAGE_RULE,
        JAVBUS_RULE,
        JAVDB_RULE,
        SPANKBANG_RULE,
        IXXX_RULE,
        ITCHIO_RULE,
    ) + BROWSER_RULES

    private val orderedByHostLength: List<GateSiteRule> = rules.sortedByDescending { it.host.length }

    fun hostMatches(host: String, pattern: String): Boolean {
        val h = normalizeHost(host)
        val p = normalizeHost(pattern)
        if (h.isEmpty() || p.isEmpty()) return false
        return h == p || h.endsWith(".$p")
    }

    fun normalizeHost(host: String): String = host.trim().lowercase(Locale.ROOT).trimEnd('.')

    fun ruleFor(host: String): GateSiteRule? {
        val normalized = normalizeHost(host)
        if (normalized.isEmpty()) return null
        return orderedByHostLength.firstOrNull { hostMatches(normalized, it.host) }
    }

    fun ruleForUrl(url: String?): GateSiteRule? {
        if (url.isNullOrBlank()) return null
        val host = runCatching { URI(url).host }.getOrNull() ?: return null
        return ruleFor(host)
    }

    /** 存储桶：声明站点用注册域（子域共享），未声明站点用精确 host。 */
    fun bucketFor(host: String): String {
        val normalized = normalizeHost(host)
        return ruleFor(normalized)?.bucket ?: normalized
    }

    fun requiredCookiesFor(host: String): List<String> =
        ruleFor(host)?.confirmation?.requiredCookies.orEmpty()

    fun confirmationFor(host: String): GateConfirmationRule? =
        ruleFor(host)?.confirmation

    /** 供规则夹具/诊断使用：稳定输出声明式规则 JSON，可直接作为 JS 字面量。 */
    fun confirmationJson(confirmation: GateConfirmationRule): String = buildString {
        append("{\"selector\":").append(jsString(confirmation.selector))
        append(",\"readySelector\":").append(confirmation.readySelector?.let(::jsString) ?: "null")
        append(",\"requiredCookies\":[").append(confirmation.requiredCookies.joinToString(",") { jsString(it) }).append("]")
        append(",\"message\":").append(jsString(confirmation.message))
        append(",\"auto\":{")
        append("\"clickSelector\":").append(confirmation.clickSelector?.let(::jsString) ?: "null")
        append(",\"checkSelector\":").append(confirmation.checkSelector?.let(::jsString) ?: "null")
        append(",\"questionnaire\":")
        val q = confirmation.questionnaire
        if (q == null) {
            append("null")
        } else {
            append("{\"rowSelector\":").append(jsString(q.rowSelector))
            append(",\"submitSelector\":").append(jsString(q.submitSelector))
            append(",\"answers\":[")
            append(q.answers.joinToString(",") { item ->
                "{\"question\":${jsString(item.question)},\"answer\":${jsString(item.answer)}}"
            })
            append("]}")
        }
        append(",\"birthDate\":")
        val b = confirmation.birthDate
        if (b == null) {
            append("null")
        } else {
            append("{\"dateSelector\":").append(b.dateSelector?.let(::jsString) ?: "null")
            append(",\"yearSelector\":").append(b.yearSelector?.let(::jsString) ?: "null")
            append(",\"monthSelector\":").append(b.monthSelector?.let(::jsString) ?: "null")
            append(",\"daySelector\":").append(b.daySelector?.let(::jsString) ?: "null")
            append("}")
        }
        append("}}")
    }

    fun jsString(value: String): String = buildString {
        append('"')
        for (ch in value) {
            when (ch) {
                '"' -> append("\\\"")
                '\\' -> append("\\\\")
                '\n' -> append("\\n")
                '\r' -> append("\\r")
                '\t' -> append("\\t")
                '\b' -> append("\\b")
                '\u000C' -> append("\\f")
                else -> if (ch.code < 0x20) append("\\u%04x".format(ch.code)) else append(ch)
            }
        }
        append('"')
    }
}