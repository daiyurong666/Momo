package com.hzs.mo.domain.gate

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** 过门回退策略门禁夹具：只读边界、挑战/确认/防火墙分类与类型化错误。 */
class GateTransportPolicyTest {

    private val fc2 = GateRuleRegistry.ruleFor("adult.contents.fc2.com")!!
    private val ltx = GateRuleRegistry.ruleFor("ltxlib.dpdns.org")!!
    private val unknown = null

    @Test
    fun browserFallbackOnlyAllowsDeclaredHttpsReadOnlyRequests() {
        val url = "https://adult.contents.fc2.com/search/?q=test"
        assertTrue(GateTransportPolicy.canUseBrowserFallback(fc2, url, "GET", 0, false))
        assertTrue(GateTransportPolicy.canUseBrowserFallback(fc2, url, "HEAD", 0, false))
        assertTrue(GateTransportPolicy.canUseBrowserFallback(fc2, url, "POST", 128, true))
        assertTrue(GateTransportPolicy.canUseBrowserFallback(fc2, url, "POST", 0, true))
        assertFalse(GateTransportPolicy.canUseBrowserFallback(fc2, "http://adult.contents.fc2.com/", "GET", 0, false))
        assertFalse(GateTransportPolicy.canUseBrowserFallback(fc2, url, "POST", 128, false))
        assertFalse(
            GateTransportPolicy.canUseBrowserFallback(
                fc2,
                url,
                "POST",
                GateTransportPolicy.MAX_READONLY_POST_BYTES + 1,
                true,
            )
        )
        assertFalse(GateTransportPolicy.canUseBrowserFallback(fc2, url, "PUT", 0, true))
        assertFalse(GateTransportPolicy.canUseBrowserFallback(unknown, url, "GET", 0, false))
        assertFalse(GateTransportPolicy.canUseBrowserFallback(ltx, url, "GET", 0, false))
    }

    @Test
    fun attemptBrowserConditionMatchesUpstreamChallengeAndConfirmationSignals() {
        val fc2Url = "https://adult.contents.fc2.com/search/?q=test"
        assertTrue(
            GateTransportPolicy.shouldAttemptBrowser(
                fc2, fc2Url, "GET", 0, false, 403, "forbidden", "text/html", "", missingRequiredCookies = false,
            )
        )
        assertTrue(
            GateTransportPolicy.shouldAttemptBrowser(
                fc2, fc2Url, "GET", 0, false, 429, "rate", "text/html", "", missingRequiredCookies = false,
            )
        )
        assertTrue(
            GateTransportPolicy.shouldAttemptBrowser(
                fc2, fc2Url, "GET", 0, false, 200, "<html><title>Just a moment...</title></html>", "text/html", "", false,
            )
        )
        assertTrue(
            GateTransportPolicy.shouldAttemptBrowser(
                fc2, fc2Url, "GET", 0, false, 200, "<html><div data-modal=\"agecheck\" aria-hidden=\"false\"></div></html>", "text/html", "", false,
            )
        )
        assertTrue(
            GateTransportPolicy.shouldAttemptBrowser(
                fc2, fc2Url, "GET", 0, false, 200, "<html>normal</html>", "text/html", "", missingRequiredCookies = true,
            )
        )
        assertFalse(
            GateTransportPolicy.shouldAttemptBrowser(
                fc2, fc2Url, "GET", 0, false, 200, "<html>normal article</html>", "text/html", "", false,
            )
        )
        assertFalse(
            GateTransportPolicy.shouldAttemptBrowser(
                fc2, fc2Url, "GET", 0, false, 503, "Service Unavailable", "text/html", "", false,
            )
        )
        assertTrue(
            GateTransportPolicy.shouldAttemptBrowser(
                fc2, fc2Url, "GET", 0, false, 503, "<html>cloudflare challenge</html>", "text/html", "challenge", false,
            )
        )
        assertFalse(
            GateTransportPolicy.shouldAttemptBrowser(
                fc2, fc2Url, "POST", 128, false, 403, "forbidden", "text/html", "", false,
            )
        )
    }

    @Test
    fun classifiesFirewallBlockedAndChallengeDocuments() {
        val blocked = "<html><div id=\"cf-error-details\">You have been blocked. Error code 1020</div></html>"
        assertTrue(GateTransportPolicy.firewallBlocked(403, blocked))
        assertEquals(GateErrorKind.BLOCKED, GateTransportPolicy.classifyFailure(fc2, 403, blocked, "text/html"))
        assertFalse(GateTransportPolicy.firewallBlocked(200, blocked))

        val challenge = "<html><title>Just a moment...</title><script src=\"/cdn-cgi/challenge-platform/x.js\"></script></html>"
        assertTrue(GateTransportPolicy.challengePage(403, challenge, "text/html"))
        assertEquals(GateErrorKind.CHALLENGE, GateTransportPolicy.classifyFailure(fc2, 403, challenge, "text/html"))
        assertEquals(
            GateErrorKind.CHALLENGE,
            GateTransportPolicy.failureKindAfterRetry(fc2, 429, challenge, "text/html"),
        )
    }

    @Test
    fun failureIsTypedWithSiteSpecificChineseMessage() {
        val message = GateTransportPolicy.failureMessage(GateErrorKind.CONFIRM_REQUIRED, fc2, "https://adult.contents.fc2.com/")
        assertTrue(message.contains("FC2"))
        assertTrue(message.contains("需要完成站点确认"))
        val ltxMessage = GateTransportPolicy.failureMessage(GateErrorKind.TIMEOUT, ltx, "https://ltxlib.dpdns.org/")
        assertTrue(ltxMessage.contains("LTX"))
        assertTrue(ltxMessage.contains("过门超时"))
        assertTrue(GateTransportPolicy.failureMessage(GateErrorKind.BLOCKED, null, "https://example.org/").contains("访问受限"))
        val error = GateException(GateErrorKind.CONFIRM_REQUIRED, message, "https://adult.contents.fc2.com/")
        assertEquals(GateErrorKind.CONFIRM_REQUIRED, error.kind)
        assertEquals(message, error.message)
    }

    @Test
    fun rulesForUrlsAndConfirmationMessagesStayStable() {
        val resolved = GateRuleRegistry.ruleForUrl("https://www.javbus.com/ABC-123")
        assertNotNull(resolved)
        assertEquals("javbus", resolved?.id)
        assertNotNull(resolved?.confirmation)
        assertNull(GateRuleRegistry.ruleForUrl("not a url"))
        assertFalse(fc2.confirmation?.message.isNullOrBlank())
        assertFalse(ltx.usesBrowser.not())
    }
}