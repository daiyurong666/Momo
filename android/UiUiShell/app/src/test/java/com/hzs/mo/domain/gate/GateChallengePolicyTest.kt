package com.hzs.mo.domain.gate

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class GateChallengePolicyTest {

    @Test fun normalized_address_strips_cloudflare_chl_params() {
        val raw = "https://ltxlib.dpdns.org/__cf_chl_rt_tk=abc?__cf_chl_tk=1&lang=zh&__cf_chl_rt_tk=2#frag"
        val normalized = GateChallengePolicy.normalizedChallengeAddress(raw)
        assertEquals("https://ltxlib.dpdns.org/__cf_chl_rt_tk=abc?lang=zh", normalized)
    }

    @Test fun normalized_address_keeps_plain_path_and_rejects_invalid() {
        assertEquals("https://ltxlib.dpdns.org/", GateChallengePolicy.normalizedChallengeAddress("https://LTXLIB.dpdns.org"))
        assertEquals("https://ltxlib.dpdns.org/a?x=1", GateChallengePolicy.normalizedChallengeAddress("https://ltxlib.dpdns.org/a?x=1"))
        assertNull(GateChallengePolicy.normalizedChallengeAddress("http://ltxlib.dpdns.org/"))
        assertNull(GateChallengePolicy.normalizedChallengeAddress("https://user:pass@ltxlib.dpdns.org/"))
        assertNull(GateChallengePolicy.normalizedChallengeAddress("https://ltxlib.dpdns.org:8443/"))
        assertNull(GateChallengePolicy.normalizedChallengeAddress(null))
        assertNull(GateChallengePolicy.normalizedChallengeAddress("not a url"))
    }

    @Test fun turnstile_frame_trust_only_cloudflare_https() {
        assertTrue(GateChallengePolicy.isTrustedTurnstileFrame("https://challenges.cloudflare.com/cdn-cgi/challenge-platform/x"))
        assertTrue(GateChallengePolicy.isTrustedTurnstileFrame("https://challenges.cloudflare.com:443/turnstile"))
        assertFalse(GateChallengePolicy.isTrustedTurnstileFrame("http://challenges.cloudflare.com/x"))
        assertFalse(GateChallengePolicy.isTrustedTurnstileFrame("https://challenges.cloudflare.com.evil.example/x"))
        assertFalse(GateChallengePolicy.isTrustedTurnstileFrame("https://challenges.cloudflare.com:8443/x"))
        assertFalse(GateChallengePolicy.isTrustedTurnstileFrame("https://evil.example/challenges.cloudflare.com"))
        assertFalse(GateChallengePolicy.isTrustedTurnstileFrame(null))
    }

    private fun validArgs() = GateChallengePolicy.canDispatchSyntheticTouch(
        token = "tok-1",
        expectedToken = "tok-1",
        snapshotUrl = "https://ltxlib.dpdns.org/",
        currentUrl = "https://ltxlib.dpdns.org/",
        frameUrl = "https://challenges.cloudflare.com/cdn-cgi/challenge-platform/h/b",
        viewWidth = 1080,
        viewHeight = 2400,
        expectedViewWidth = 1080,
        expectedViewHeight = 2400,
        x = 150.0,
        y = 600.0,
        pageWidth = 360.0,
        pageHeight = 800.0,
        elapsedMs = 320L,
        attachedAndShown = true,
        sameDocument = true,
    )

    @Test fun synthetic_touch_valid_payload_is_allowed() {
        assertTrue(validArgs())
    }

    @Test fun synthetic_touch_rejects_mismatched_token_or_document() {
        assertFalse(GateChallengePolicy.canDispatchSyntheticTouch(
            "tok-2", "tok-1", "https://ltxlib.dpdns.org/", "https://ltxlib.dpdns.org/",
            "https://challenges.cloudflare.com/x", 1080, 2400, 1080, 2400, 150.0, 600.0, 360.0, 800.0, 300, true, true
        ))
        assertFalse(GateChallengePolicy.canDispatchSyntheticTouch(
            "tok-1", "tok-1", "https://ltxlib.dpdns.org/", "https://ltxlib.dpdns.org/other",
            "https://challenges.cloudflare.com/x", 1080, 2400, 1080, 2400, 150.0, 600.0, 360.0, 800.0, 300, true, true
        ))
        assertFalse(GateChallengePolicy.canDispatchSyntheticTouch(
            "tok-1", "tok-1", "https://ltxlib.dpdns.org/", "https://ltxlib.dpdns.org/",
            "https://challenges.cloudflare.com/x", 1080, 2400, 1080, 2400, 150.0, 600.0, 360.0, 800.0, 300, true, false
        ))
    }

    @Test fun synthetic_touch_rejects_bad_geometry_or_time_budget() {
        // 缩放比不一致（sy/sx 偏差 > 2%）
        assertFalse(GateChallengePolicy.canDispatchSyntheticTouch(
            "tok-1", "tok-1", "https://ltxlib.dpdns.org/", "https://ltxlib.dpdns.org/",
            "https://challenges.cloudflare.com/x", 1080, 2400, 1080, 2400, 150.0, 600.0, 360.0, 900.0, 300, true, true
        ))
        // 超时预算
        assertFalse(GateChallengePolicy.canDispatchSyntheticTouch(
            "tok-1", "tok-1", "https://ltxlib.dpdns.org/", "https://ltxlib.dpdns.org/",
            "https://challenges.cloudflare.com/x", 1080, 2400, 1080, 2400, 150.0, 600.0, 360.0, 800.0, 1600, true, true
        ))
        // 坐标越界
        assertFalse(GateChallengePolicy.canDispatchSyntheticTouch(
            "tok-1", "tok-1", "https://ltxlib.dpdns.org/", "https://ltxlib.dpdns.org/",
            "https://challenges.cloudflare.com/x", 1080, 2400, 1080, 2400, 900.0, 600.0, 360.0, 800.0, 300, true, true
        ))
        // 未 attached/shown 或尺寸变化
        assertFalse(GateChallengePolicy.canDispatchSyntheticTouch(
            "tok-1", "tok-1", "https://ltxlib.dpdns.org/", "https://ltxlib.dpdns.org/",
            "https://challenges.cloudflare.com/x", 1080, 2400, 1080, 2400, 150.0, 600.0, 360.0, 800.0, 300, false, true
        ))
        assertFalse(GateChallengePolicy.canDispatchSyntheticTouch(
            "tok-1", "tok-1", "https://ltxlib.dpdns.org/", "https://ltxlib.dpdns.org/",
            "https://challenges.cloudflare.com/x", 1080, 2400, 1000, 2400, 150.0, 600.0, 360.0, 800.0, 300, true, true
        ))
    }

    @Test fun challenge_document_markers_detected() {
        assertTrue(GateChallengePolicy.looksLikeChallengeDocument("<html><script>window._cf_chl_opt={}</script></html>", ""))
        assertTrue(GateChallengePolicy.looksLikeChallengeDocument("<html><div id=\"challenge-form\"></div></html>", ""))
        assertTrue(GateChallengePolicy.looksLikeChallengeDocument("<html></html>", "Just a moment..."))
        assertTrue(GateChallengePolicy.looksLikeChallengeDocument("<script src=\"/cdn-cgi/challenge-platform/x\"></script>", ""))
        assertFalse(GateChallengePolicy.looksLikeChallengeDocument("<html><body>欢迎来到 LTX 专区</body></html>", "LTX专区"))
    }

    @Test fun gate_phase_wire_values_are_stable() {
        assertEquals("idle", GatePhase.Idle.wireValue)
        assertEquals("challenge", GatePhase.Challenge.wireValue)
        assertEquals("ready", GatePhase.Ready.wireValue)
        assertEquals(GatePhase.Verifying, GatePhase.fromWireValue("verifying"))
        assertEquals(GatePhase.Idle, GatePhase.fromWireValue("nonsense"))
        assertTrue(GateUiState(phase = GatePhase.Challenge).isRunning)
        assertFalse(GateUiState(phase = GatePhase.Ready).isRunning)
        assertFalse(GateUiState().hasStatus)
    }
}
