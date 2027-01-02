package com.hzs.mo.domain.discover

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class DiscoverModulesTest {

    @Test fun six_module_entries_match_mom_0_12_1_order_with_ltx_select() {
        assertEquals(6, DiscoverModule.entries.size)
        assertEquals(
            listOf("one", "huangguo", "jav", "ltxSelect", "ltx", "buygua"),
            DiscoverModule.entries.map { it.id },
        )
        assertEquals("视频时间线", DiscoverModule.One.title)
        assertEquals("黄果短剧", DiscoverModule.Huangguo.title)
        assertEquals("JAV", DiscoverModule.Jav.title)
        assertEquals("LTX精选", DiscoverModule.LtxSelect.title)
        assertEquals("LTX专区", DiscoverModule.Ltx.title)
        assertEquals("买瓜", DiscoverModule.BuyGua.title)
        assertEquals("ltx", DiscoverModule.LtxSelect.icon)
        assertEquals(DiscoverModule.fromId("ltxSelect"), DiscoverModule.LtxSelect)
    }

    @Test fun ltx_is_only_gate_protected_module() {
        assertNotNull(DiscoverModule.Ltx.gateHost)
        assertEquals("ltxlib.dpdns.org", DiscoverModule.Ltx.gateHost)
        assertTrue(DiscoverModule.entries.filter { it.gateHost != null }.map { it.id } == listOf("ltx"))
    }

    @Test fun module_lookup_and_optical_scales() {
        assertEquals(DiscoverModule.Jav, DiscoverModule.fromId("jav"))
        assertNull(DiscoverModule.fromId("unknown"))
        assertTrue(DiscoverModule.entries.all { it.opticalScale > 0.0 })
        assertEquals(5, DiscoverModule.entries.map { it.icon }.toSet().size)
    }
}
