package com.hzs.mo.domain.gate

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** 过门规则注册表门禁夹具：覆盖 Hentai-Park 声明式确认与浏览器模式站点。 */
class GateRuleRegistryTest {

    @Test
    fun confirmationRulesCoverUpstreamSitesAndRequiredCookies() {
        val fc2 = GateRuleRegistry.ruleFor("adult.contents.fc2.com")
        assertNotNull(fc2)
        assertEquals("fc2", fc2?.id)
        assertEquals(listOf("wei6H"), fc2?.confirmation?.requiredCookies)
        assertTrue(fc2?.confirmation?.selector?.contains("agecheck") == true)
        assertEquals(fc2?.bucket, "fc2.com")

        assertEquals("mgstage", GateRuleRegistry.ruleFor("www.mgstage.com")?.id)
        assertEquals(listOf("adc"), GateRuleRegistry.ruleFor("www.mgstage.com")?.confirmation?.requiredCookies)
        assertEquals("javdb", GateRuleRegistry.ruleFor("javdb.com")?.id)
        assertEquals("spankbang", GateRuleRegistry.ruleFor("www.spankbang.com")?.id)
        assertEquals("ixxx", GateRuleRegistry.ruleFor("www.ixxx.com")?.id)
        assertEquals("itchio", GateRuleRegistry.ruleFor("itch.io")?.id)
        assertNull(GateRuleRegistry.ruleFor("unknown-source.example"))
    }

    @Test
    fun javbusQuestionnaireCarriesTwentyUpstreamAnswers() {
        val rule = GateRuleRegistry.ruleFor("javbus.com")
        val questionnaire = rule?.confirmation?.questionnaire
        assertNotNull(questionnaire)
        assertEquals(20, questionnaire?.answers?.size)
        assertTrue(!questionnaire?.rowSelector.isNullOrBlank())
        assertTrue(!questionnaire?.submitSelector.isNullOrBlank())
        val serialized = GateRuleRegistry.confirmationJson(rule!!.confirmation!!)
        assertTrue(serialized.contains("submitSelector"))
        assertTrue(serialized.contains("answers"))
        assertTrue(serialized.contains("question"))
        assertFalse(serialized.contains("NaN"))
    }

    @Test
    fun browserModeRulesMatchSubdomainsAndBucketByRegisteredHost() {
        for (host in listOf(
            "ltxlib.dpdns.org", "jable.tv", "www.missav.ws", "javranking.cc", "javplaypro.cc",
            "fc2ppv-db.com", "javten.com", "supjav.com", "javlibrary.com",
        )) {
            val rule = GateRuleRegistry.ruleFor(host)
            assertNotNull("缺少过门规则：$host", rule)
            assertTrue(rule!!.usesBrowser)
        }
        val jable = GateRuleRegistry.ruleFor("www.jable.tv")!!
        assertEquals("jable.tv", GateRuleRegistry.bucketFor("cdn.jable.tv"))
        assertEquals(jable.bucket, GateRuleRegistry.bucketFor("www.jable.tv"))
        assertTrue(GateRuleRegistry.hostMatches("www.jable.tv", "jable.tv"))
        assertFalse(GateRuleRegistry.hostMatches("eviljable.tv", "jable.tv"))
        assertEquals("javbus.com", GateRuleRegistry.bucketFor("javbus.com"))
        assertEquals("example.org", GateRuleRegistry.bucketFor("Example.org."))
        assertTrue(GateRuleRegistry.requiredCookiesFor("javdb.com").isNotEmpty())
    }

    @Test
    fun jsStringEscapesQuotesAndBackslashesForInjectedRules() {
        val encoded = GateRuleRegistry.jsString("a\"b\\c\n</script>")
        assertTrue(encoded.startsWith("\""))
        assertTrue(encoded.contains("\\\""))
        assertTrue(encoded.contains("\\\\"))
        assertTrue(encoded.contains("\\n"))
        assertFalse(encoded.contains("\n"))
    }
}