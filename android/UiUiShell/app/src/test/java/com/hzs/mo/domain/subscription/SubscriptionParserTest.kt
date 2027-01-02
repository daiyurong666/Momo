package com.hzs.mo.domain.subscription

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class SubscriptionParserTest {

    private fun hubJson(extra: String = "") = """
        {
          "schemaVersion": 1,
          "manifest": {
            "id": "demo.hub",
            "name": "演示 Hub 源",
            "version": "2.1",
            "description": "测试用 JSON 订阅包",
            "author": "测试作者",
            "runtime": {"kind": "quickjs", "entry": "main.js"},
            "network": {"origins": ["https://api.example.com"], "mode": "browser"},
            "capabilities": {"home": true, "search": true, "lines": true},
            "catalog": {"channels": [{"id": "hot", "label": "热门"}]}
          },
          "code": "export default { home() { return []; } }"
          $extra
        }
    """.trimIndent()

    @Test fun detect_hub_json() {
        assertEquals(SubscriptionKind.Hub, SubscriptionParser.detectKind(hubJson().toByteArray()))
    }

    @Test fun detect_box_sources_json() {
        val text = """{"version":1,"name":"合集","sources":[{"name":"A","url":"https://a.example/x.js","type":"js"}]}"""
        assertEquals(SubscriptionKind.Box, SubscriptionParser.detectKind(text.toByteArray()))
    }

    @Test fun detect_box_js_and_encrypted() {
        assertEquals(SubscriptionKind.Box, SubscriptionParser.detectKind("WeBox.define({title:'x'})".toByteArray()))
        assertEquals(SubscriptionKind.Box, SubscriptionParser.detectKind("WidgetMetadata = {title:'x'}".toByteArray()))
        assertEquals(SubscriptionKind.Box, SubscriptionParser.detectKind("WBXJS1abcdef".toByteArray()))
    }

    @Test fun detect_unknown_returns_null() {
        assertNull(SubscriptionParser.detectKind("hello world".toByteArray()))
        assertNull(SubscriptionParser.detectKind(ByteArray(0)))
    }

    @Test fun parse_hub_success_with_manifest_and_sources() {
        val result = SubscriptionParser.parse(hubJson().toByteArray(), "demo.json", importedAt = 100L)
        assertTrue(result is SubscriptionImportResult.Success)
        val record = (result as SubscriptionImportResult.Success).record
        assertEquals(SubscriptionKind.Hub, record.kind)
        assertEquals("demo.hub", record.id)
        assertEquals("演示 Hub 源", record.name)
        assertEquals("2.1", record.version)
        assertEquals("测试作者", record.author)
        assertEquals("quickjs", record.runtimeKind)
        assertEquals(1, record.sources.size)
        assertEquals("https://api.example.com", record.sources.first().url)
        assertTrue(record.tags.contains("JSON"))
        assertTrue(record.tags.contains("首页"))
        assertTrue(record.tags.contains("浏览器模式") || record.tags.contains("browser"))
        assertEquals(100L, record.importedAt)
    }

    @Test fun parse_hub_missing_code_fails_in_chinese() {
        val text = hubJson().replace("\"code\": \"export default { home() { return []; } }\"", "\"code\": \"\"")
        val result = SubscriptionParser.parse(text.toByteArray(), "demo.json")
        assertTrue(result is SubscriptionImportResult.Failure)
        assertTrue((result as SubscriptionImportResult.Failure).message.contains("code"))
    }

    @Test fun parse_hub_bad_schema_and_runtime_fail() {
        val badSchema = hubJson().replace("\"schemaVersion\": 1", "\"schemaVersion\": 2")
        assertTrue(SubscriptionParser.parse(badSchema.toByteArray(), "a.json") is SubscriptionImportResult.Failure)
        val badRuntime = hubJson().replace("quickjs", "deno")
        val runtimeResult = SubscriptionParser.parse(badRuntime.toByteArray(), "a.json")
        assertTrue(runtimeResult is SubscriptionImportResult.Failure)
        assertTrue((runtimeResult as SubscriptionImportResult.Failure).message.contains("deno"))
    }

    @Test fun parse_box_sources_collection() {
        val text = """
            {"version":1,"name":"WeBox 合集","sources":[
              {"name":"源一","url":"https://one.example/a.js","type":"js"},
              {"name":"源二","url":"https://two.example/b.js","type":"js","enabled":false},
              {"name":"坏地址","url":"ftp://bad/x.js","type":"js"}
            ]}
        """.trimIndent()
        val result = SubscriptionParser.parse(text.toByteArray(), "box.json", importedAt = 5L)
        assertTrue(result is SubscriptionImportResult.Success)
        val record = (result as SubscriptionImportResult.Success).record
        assertEquals(SubscriptionKind.Box, record.kind)
        assertEquals("WeBox 合集", record.name)
        assertEquals(1, record.sourceCount)
        assertEquals("https://one.example/a.js", record.sources.first().url)
        assertTrue(record.id.startsWith("box-"))
    }

    @Test fun parse_box_legacy_vods_maps_types_and_skips_deprecated() {
        val text = """
            {"vods":[
              {"title":"旧 JS","url":"https://a.example/a.js","type":0},
              {"title":"旧 M3U","url":"https://a.example/b.m3u","type":11},
              {"title":"已停用","url":"https://a.example/c.json","type":8},
              {"title":"未知","url":"https://a.example/d","type":99}
            ]}
        """.trimIndent()
        val result = SubscriptionParser.parse(text.toByteArray(), "legacy.json")
        assertTrue(result is SubscriptionImportResult.Success)
        val record = (result as SubscriptionImportResult.Success).record
        assertEquals(2, record.sourceCount)
        assertEquals("js", record.sources[0].type)
        assertEquals("m3u", record.sources[1].type)
    }

    @Test fun parse_legacy_vod_node_category_rejected() {
        val text = """{"vod_node":[],"category":[]}"""
        val result = SubscriptionParser.parse(text.toByteArray(), "old.json")
        assertTrue(result is SubscriptionImportResult.Failure)
        assertTrue((result as SubscriptionImportResult.Failure).message.contains("已停用"))
    }

    @Test fun parse_box_script_extracts_title_and_id() {
        val text = """WeBox.define({ id: 'demo-box', title: '演示 BOX 源', version: '1.0' })"""
        val result = SubscriptionParser.parse(text.toByteArray(), "demo.js")
        assertTrue(result is SubscriptionImportResult.Success)
        val record = (result as SubscriptionImportResult.Success).record
        assertEquals(SubscriptionKind.Box, record.kind)
        assertEquals("演示 BOX 源", record.name)
        assertEquals(listOf("demo-box"), record.moduleIds)
        assertEquals("jsc-webox-0.2.4", record.runtimeKind)
    }

    @Test fun parse_encrypted_box_script_isDetectedAsBoxPlaceholder() {
        // 第二十轮：WBXJS1 加密容器在解析阶段生成 BOX 占位 record，真正 AES-256-GCM 解密由
        // SubscriptionPackageDecoder / BoxCrypto 在带 Context 时完成（见 BoxCryptoTest）。
        val result = SubscriptionParser.parse("WBXJS1AAAAAAAA".toByteArray(), "enc.js")
        assertTrue(result is SubscriptionImportResult.Success)
        val record = (result as SubscriptionImportResult.Success).record
        assertEquals(SubscriptionKind.Box, record.kind)
        assertTrue(record.summary.contains("WBXJS1"))
    }

    @Test fun parser_empty_or_invalid_inputs_fail() {
        assertTrue(SubscriptionParser.parse(ByteArray(0), "a.json") is SubscriptionImportResult.Failure)
        assertTrue(SubscriptionParser.parse("{not json".toByteArray(), "a.json") is SubscriptionImportResult.Failure)
        assertTrue(SubscriptionParser.parse("plain text".toByteArray(), "a.txt") is SubscriptionImportResult.Failure)
    }

    @Test fun codec_round_trips_records_with_special_characters() {
        val original = listOf(
            SubscriptionRecord(
                id = "hub|1", kind = SubscriptionKind.Hub, name = "引号\"与\n换行", version = "1.0",
                summary = "摘要=等号\\反斜杠", author = "作者", tags = listOf("a", "b"),
                fileName = "a.json", importedAt = 42L, moduleIds = listOf("m1"),
                sources = listOf(SubscriptionSource("源", "https://example.com/?a=1&b=2", "hub")),
                runtimeKind = "quickjs",
            ),
            SubscriptionRecord(
                id = "box-1", kind = SubscriptionKind.Box, name = "BOX", version = "1",
                summary = "s", author = "WeBox", tags = listOf("BOX"),
                fileName = "b.js", importedAt = 43L, moduleIds = listOf("m2", "m3"),
                sourceCount = 2, sources = emptyList(), runtimeKind = "jsc-webox-0.2.4",
            ),
        )
        val decoded = SubscriptionCodec.decode(SubscriptionCodec.encode(original))
        assertEquals(original, decoded)
    }

    @Test fun codec_corrupt_returns_empty_and_wire_id_round_trips() {
        assertTrue(SubscriptionCodec.decode("not-json").isEmpty())
        assertTrue(SubscriptionCodec.decode("{\"records\":[{\"id\":\"x\"}]}").isEmpty())
        val raw = "hub|强调=中文\n"
        val wire = SubscriptionCodec.wireId(raw)
        assertEquals(raw, SubscriptionCodec.decodeWireId(wire))
        assertNull(SubscriptionCodec.decodeWireId("zz"))
        assertNull(SubscriptionCodec.decodeWireId("abc"))
    }

    @Test fun gate_candidate_detects_ltx_source_and_default_https_host_safe() {
        val record = SubscriptionRecord(
            id = "ltx", kind = SubscriptionKind.Hub, name = "某个普通名称", version = "1",
            summary = "", author = "", tags = emptyList(), fileName = "", importedAt = 0,
            sources = listOf(SubscriptionSource("ltx", "https://ltxlib.dpdns.org/api", "hub")),
        )
        assertNotNull(record.gateCandidateUrl())
        assertEquals("https://ltxlib.dpdns.org/api", record.gateCandidateUrl())
        val normal = record.copy(sources = listOf(SubscriptionSource("x", "https://example.com", "hub")))
        assertNull(normal.gateCandidateUrl())
    }
}
