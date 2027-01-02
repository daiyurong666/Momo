package com.hzs.mo.data.discover

import android.content.SharedPreferences
import com.hzs.mo.data.subscription.HubCatalogClient
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assume
import org.junit.Test
import java.io.File
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

/**
 * 实网抽样探针（默认跳过；仅在 `MOM_LIVE_PROBE=1` 时运行，配合本机代理）：
 *  - 直接调用项目内 5 个发现数据源与 Hub 客户端，抽取各模块 50 条内容，记录分类/详情/播链耗时；
 *  - 输出 JSON 证据到 `MOM_LIVE_OUT`，供发布报告与封面下载脚本合并。
 */
class LiveDiscoverProbeTest {
    private class MemPrefs : SharedPreferences {
        private val map = HashMap<String, Any?>()
        override fun getAll(): MutableMap<String, *> = HashMap(map)
        override fun getString(key: String, defValue: String?): String? = map[key] as? String ?: defValue
        @Suppress("UNCHECKED_CAST") override fun getStringSet(key: String, defValues: MutableSet<String>?): MutableSet<String>? = map[key] as? MutableSet<String> ?: defValues
        override fun getInt(key: String, defValue: Int): Int = map[key] as? Int ?: defValue
        override fun getLong(key: String, defValue: Long): Long = map[key] as? Long ?: defValue
        override fun getFloat(key: String, defValue: Float): Float = map[key] as? Float ?: defValue
        override fun getBoolean(key: String, defValue: Boolean): Boolean = map[key] as? Boolean ?: defValue
        override fun contains(key: String): Boolean = map.containsKey(key)
        override fun edit(): SharedPreferences.Editor = object : SharedPreferences.Editor {
            private val pending = HashMap<String, Any?>(); private var clear = false
            override fun putString(key: String, value: String?) = apply { pending[key] = value }
            override fun putStringSet(key: String, values: MutableSet<String>?) = apply { pending[key] = values }
            override fun putInt(key: String, value: Int) = apply { pending[key] = value }
            override fun putLong(key: String, value: Long) = apply { pending[key] = value }
            override fun putFloat(key: String, value: Float) = apply { pending[key] = value }
            override fun putBoolean(key: String, value: Boolean) = apply { pending[key] = value }
            override fun remove(key: String) = apply { pending[key] = null }
            override fun clear() = apply { clear = true }
            override fun commit(): Boolean { apply(); return true }
            override fun apply() {
                if (clear) map.clear()
                for ((k, v) in pending) if (v == null) map.remove(k) else map[k] = v
            }
        }
        override fun registerOnSharedPreferenceChangeListener(listener: SharedPreferences.OnSharedPreferenceChangeListener?) {}
        override fun unregisterOnSharedPreferenceChangeListener(listener: SharedPreferences.OnSharedPreferenceChangeListener?) {}
    }

    private fun now() = System.currentTimeMillis()
    private fun iso(t: Long) = t.toString()

    private fun coverUrls(items: List<com.hzs.mo.domain.discover.DiscoverItem>): JSONArray {
        val arr = JSONArray()
        for (item in items) arr.put(JSONObject().put("id", item.id).put("title", item.title).put("cover", item.coverUrl).put("subtitle", item.subtitle))
        return arr
    }

    @Test
    fun oneLiveOnly() {
        Assume.assumeTrue("skip one-only probe", System.getenv("MOM_LIVE_ONLY") == "one")
        System.setProperty("sun.net.http.allowRestrictedHeaders", "true")
        System.setProperty("https.proxyHost", "127.0.0.1")
        System.setProperty("https.proxyPort", "17890")
        System.setProperty("http.proxyHost", "127.0.0.1")
        System.setProperty("http.proxyPort", "17890")
        val one = OneSource(null) { MemPrefs() }
        val out = JSONObject()
        runCatching { one.feed("3", 1, "") }
        val method = OneSource::class.java.getDeclaredMethod("requestEnvelope", String::class.java, Map::class.java, Boolean::class.javaPrimitiveType, Boolean::class.javaPrimitiveType)
        method.isAccessible = true
        val variants = listOf("", "0", "1", "2026-12-26", "2026-12-01", "2026-12-26 00:00:00", "2026-12-26T00:00:00", "1798214400", "all", "2026-12")
        for (v in variants) {
            val fields = linkedMapOf("model_id" to "3", "page" to "1", "size" to "100", "sort" to "published_at")
            if (v.isNotEmpty()) fields["published_at"] = v
            val t = now()
            runCatching {
                val env = if (v.isEmpty()) method.invoke(one, "article/discovery", fields, true, false) as JSONObject
                else method.invoke(one, "article/discovery", fields, true, false) as JSONObject
                val data = env.opt("data")
                val n = (data as? JSONArray)?.length() ?: if (data is JSONObject) 1 else 0
                JSONObject().put("code", env.optInt("code")).put("n", n).put("message", env.optString("message")).put("keys", if (data is JSONObject) data.keys().asSequence().toList() else emptyList<String>())
            }.onSuccess { out.put("v_${v.ifEmpty { "<none>" }}", it.put("ms", now() - t)) }
                .onFailure { out.put("v_${v.ifEmpty { "<none>" }}", JSONObject().put("error", (it.cause ?: it).message ?: "err")) }
        }
        File(System.getenv("MOM_LIVE_OUT") ?: "/tmp/one_live.json").writeText(out.toString(2))
    }

    @Test
    fun round22ArchiveFirstPaint() {
        Assume.assumeTrue("skip one22-only probe", System.getenv("MOM_LIVE_ONLY") == "one22")
        System.setProperty("sun.net.http.allowRestrictedHeaders", "true")
        System.setProperty("https.proxyHost", "127.0.0.1")
        System.setProperty("https.proxyPort", "17890")
        System.setProperty("http.proxyHost", "127.0.0.1")
        System.setProperty("http.proxyPort", "17890")
        val archiveDir = File(System.getProperty("java.io.tmpdir") ?: "/tmp", "mom_one_jvm/one_archive")
        archiveDir.deleteRecursively()
        val month = java.text.SimpleDateFormat("yyyy-MM", java.util.Locale.ROOT).format(java.util.Date())
        val one = OneSource(null) { MemPrefs() }
        val out = JSONObject()
        val latch = java.util.concurrent.CountDownLatch(1)
        one.onArchiveUpdated = { latch.countDown() }
        val t0 = now()
        val first = runCatching { one.feed("all", 1, "", date = month) }
        val firstMs = now() - t0
        out.put("month", month).put("firstMs", firstMs)
        first.onSuccess { out.put("firstItems", it.items.size).put("totalLabel", it.totalLabel) }
            .onFailure { out.put("firstError", it.message ?: "error") }
        val hydrated = latch.await(60, TimeUnit.SECONDS)
        out.put("hydrated", hydrated).put("hydratedMs", now() - t0)
        val t1 = now()
        val second = runCatching { one.feed("all", 1, "", date = month) }
        out.put("memoryReadMs", now() - t1)
        second.onSuccess { out.put("fullItems", it.items.size).put("fullTotalLabel", it.totalLabel) }
            .onFailure { out.put("secondError", it.message ?: "error") }
        val t2 = now()
        val summary = runCatching { one.tagSummary(month, "") }
        out.put("summaryMs", now() - t2)
        summary.onSuccess { out.put("summaryTotal", it.totalCount).put("summaryTags", it.options.size) }
            .onFailure { out.put("summaryError", it.message ?: "error") }
        File(System.getenv("MOM_LIVE_OUT") ?: "/tmp/one22_probe.json").writeText(out.toString(2))
        println(out.toString(2))
    }

    @Test
    fun hubLiveOnly() {
        Assume.assumeTrue("skip hub-only probe", System.getenv("MOM_LIVE_ONLY") == "hub")
        System.setProperty("sun.net.http.allowRestrictedHeaders", "true")
        System.setProperty("https.proxyHost", "127.0.0.1")
        System.setProperty("https.proxyPort", "17890")
        val hub = HubCatalogClient(null) { MemPrefs() }
        val out = JSONObject()
        runCatching {
            val entries = hub.fetchCatalog()
            out.put("count", entries.size).put("diag", hub.sessionDiagnostic())
            val first = entries.first()
            out.put("first", first.id)
            runCatching { hub.downloadPackage(first) }.onSuccess { out.put("ok", true).put("bytes", it.size) }
                .onFailure { out.put("ok", false).put("error", it.message ?: "err") }
        }.onFailure { out.put("fatal", it.message ?: "err") }
        File(System.getenv("MOM_LIVE_OUT") ?: "/tmp/hub_live.json").writeText(out.toString(2))
        println(out.toString(2))
    }

    @Test
    fun liveSampleFiftyPerModule() {
        Assume.assumeTrue("skip live probe unless MOM_LIVE_PROBE=1", System.getenv("MOM_LIVE_PROBE") == "1")
        System.setProperty("sun.net.http.allowRestrictedHeaders", "true")
        System.setProperty("https.proxyHost", "127.0.0.1")
        System.setProperty("https.proxyPort", "17890")
        System.setProperty("http.proxyHost", "127.0.0.1")
        System.setProperty("http.proxyPort", "17890")
        val outPath = System.getenv("MOM_LIVE_OUT") ?: "/tmp/live_discover_probe.json"
        val result = JSONObject()

        // ---- 黄果：3 页 = 50 条；逐条详情 + 第 1 集播链 ----
        runCatching {
            val hg = HuangguoSource()
            val module = JSONObject()
            val t0 = now(); val cats = hg.categories(); module.put("categoriesMs", now() - t0); module.put("categories", cats.map { it.label })
            val all = ArrayList<com.hzs.mo.domain.discover.DiscoverItem>()
            var p = 1
            while (all.size < 50 && p <= 5) {
                val t = now(); val feed = hg.feed("all", p, ""); module.put("page${p}Ms", now() - t)
                all.addAll(feed.items); p += 1
            }
            val sample = all.distinctBy { it.id }.take(50)
            module.put("count", sample.size); module.put("items", coverUrls(sample))
            val details = JSONArray(); var detailOk = 0; var playOk = 0
            for (item in sample) {
                val t = now()
                val row = JSONObject().put("id", item.id)
                runCatching { hg.detail(item.id) }.onSuccess { d ->
                    detailOk += 1
                    val episode = d.resources.firstOrNull { it.kind == "episode" }
                        ?.url?.substringAfterLast('/')?.substringBefore('?')?.toIntOrNull() ?: 1
                    var play = ""
                    runCatching { hg.playback(item.id, episode) }
                        .onSuccess { play = it; if (play.isNotBlank()) playOk += 1 }
                        .onFailure { row.put("playError", it.message ?: "error") }
                    row.put("ok", true).put("resources", d.resources.size).put("play", play.take(180)).put("cover", d.coverUrl)
                }.onFailure { row.put("ok", false).put("error", it.message ?: "error") }
                row.put("ms", now() - t); details.put(row)
            }
            module.put("detailOk", detailOk); module.put("playOk", playOk); module.put("details", details)
            result.put("huangguo", module)
        }.onFailure { e -> result.put("huangguo", JSONObject().put("error", e.toString() + " @ " + e.stackTrace.take(3).joinToString(" | "))) }

        // ---- 买瓜：首页 50 条 + 详情抽 50（并发 6）----
        runCatching {
            val bg = BuyGuaSource(); val module = JSONObject()
            val all = ArrayList<com.hzs.mo.domain.discover.DiscoverItem>()
            var p = 1
            while (all.size < 50 && p <= 5) {
                val t = now(); val feed = bg.feed("home", p, ""); module.put("page${p}Ms", now() - t)
                all.addAll(feed.items); p += 1
            }
            val sample = all.distinctBy { it.id }.take(50)
            module.put("count", sample.size); module.put("items", coverUrls(sample))
            val details = JSONArray(); val ok = AtomicInteger(); val playOk = AtomicInteger()
            val pool = Executors.newFixedThreadPool(6)
            val rows = (sample.map { item ->
                pool.submit<JSONObject> {
                    val t = now(); val row = JSONObject().put("id", item.id)
                    runCatching { bg.detail(item.id, item.url) }.onSuccess { d ->
                        ok.incrementAndGet()
                        val play = d.resources.firstOrNull { it.kind == "video" }?.url.orEmpty()
                        if (play.isNotBlank()) playOk.incrementAndGet()
                        row.put("ok", true).put("resources", d.resources.size).put("play", play.take(180)).put("cover", d.coverUrl)
                    }.onFailure { row.put("ok", false).put("error", it.message ?: "error") }
                    row.put("ms", now() - t)
                }
            }).map { it.get(60, TimeUnit.SECONDS) }
            pool.shutdownNow(); rows.forEach { details.put(it) }
            module.put("detailOk", ok.get()); module.put("playOk", playOk.get()); module.put("details", details)
            result.put("buygua", module)
        }.onFailure { e -> result.put("buygua", JSONObject().put("error", e.toString() + " @ " + e.stackTrace.take(3).joinToString(" | "))) }

        // ---- JAV：首页解析 50 条；详情抽 50（并发 4）----
        runCatching {
            val jav = JavRankingSource(); val module = JSONObject()
            val t = now(); val feed = jav.feed("home", 1, ""); module.put("pageMs", now() - t)
            val sample = feed.items.distinctBy { it.id }.take(50)
            module.put("count", sample.size); module.put("items", coverUrls(sample))
            val details = JSONArray(); val ok = AtomicInteger(); val playOk = AtomicInteger()
            val pool = Executors.newFixedThreadPool(2)
            val rows = (sample.map { item ->
                pool.submit<JSONObject> {
                    val st = now(); val row = JSONObject().put("id", item.id)
                    runCatching { jav.detail(item.url, item.id, item.title) }.onSuccess { d ->
                        ok.incrementAndGet()
                        val play = d.resources.firstOrNull { it.kind == "magnet" || it.kind == "pikpak" }?.url.orEmpty()
                        if (play.isNotBlank()) playOk.incrementAndGet()
                        row.put("ok", true).put("resources", d.resources.size).put("play", play.take(160)).put("cover", d.coverUrl)
                    }.onFailure { row.put("ok", false).put("error", it.message ?: "error") }
                    row.put("ms", now() - st)
                }
            }).map { it.get(150, TimeUnit.SECONDS) }
            pool.shutdownNow(); rows.forEach { details.put(it) }
            module.put("detailOk", ok.get()); module.put("playOk", playOk.get()); module.put("details", details)
            result.put("jav", module)
        }.onFailure { e -> result.put("jav", JSONObject().put("error", e.toString() + " @ " + e.stackTrace.take(3).joinToString(" | "))) }

        // ---- ONE：拿到 50 条（分页 30 + 30），详情抽 10 条避免压垮源站 ----
        runCatching {
            val one = OneSource(null) { MemPrefs() }
            val module = JSONObject()
            val t = now(); val cats = one.categories(); module.put("categoriesMs", now() - t); module.put("categories", cats.map { it.label })
            val all = ArrayList<com.hzs.mo.domain.discover.DiscoverItem>()
            val t1 = now(); val f1 = one.feed("all", 1, ""); module.put("page1Ms", now() - t1); all.addAll(f1.items)
            if (all.size < 50) {
                val t2 = now(); val f2 = one.feed("all", 2, ""); module.put("page2Ms", now() - t2); all.addAll(f2.items)
            }
            for (extra in listOf("3", "6")) {
                if (all.size >= 50) break
                val tx = now(); val fx = one.feed(extra, 1, ""); module.put("extra_${extra}Ms", now() - tx); all.addAll(fx.items)
            }
            val sample = all.distinctBy { it.id }.take(50)
            module.put("count", sample.size); module.put("items", coverUrls(sample))
            val details = JSONArray(); var detailOk = 0; var playOk = 0
            for (item in sample.take(10)) {
                val st = now(); val row = JSONObject().put("id", item.id)
                runCatching {
                    val d = one.articleDetail(item.id, item.group.toIntOrNull() ?: 3)
                    val plan = one.playbackPlan(d, null, true)
                    val url = (plan.mp4Urls + plan.hlsUrls).firstOrNull().orEmpty()
                    Triple(d, plan, url)
                }.onSuccess { (d, plan, url) ->
                    detailOk += 1; if (url.isNotBlank()) playOk += 1
                    row.put("ok", true).put("resources", d.mp4Paths.size + d.hlsPaths.size).put("play", url.take(180)).put("lines", plan.mp4Urls.size + plan.hlsUrls.size)
                }.onFailure { row.put("ok", false).put("error", it.message ?: "error") }
                row.put("ms", now() - st); details.put(row)
            }
            module.put("detailOk", detailOk); module.put("playOk", playOk); module.put("details", details)
            result.put("one", module)
        }.onFailure { e -> result.put("one", JSONObject().put("error", e.toString() + " @ " + e.stackTrace.take(3).joinToString(" | "))) }

        // ---- LTX：本地资产目录（与 App 首次打开一致）50 条 + 前 10 条详情 ----
        runCatching {
            val asset = File("src/main/assets/ltx_catalog.json").let { if (it.isFile) it else File("app/src/main/assets/ltx_catalog.json") }
            val tmp = File(System.getProperty("java.io.tmpdir") ?: "/tmp", "mom_ltx_probe_seed")
            val catalog = File(tmp, "LTX/catalog.json"); catalog.parentFile?.mkdirs()
            if (asset.isFile) asset.copyTo(catalog, overwrite = true)
            val ltx = LtxSource(null, tmp); val module = JSONObject()
            val t = now(); val f1 = ltx.feed("all", 1, ""); module.put("page1Ms", now() - t)
            val t2 = now(); val f2 = ltx.feed("all", 2, ""); module.put("page2Ms", now() - t2)
            val sample = (f1.items + f2.items).distinctBy { it.id }.take(50)
            module.put("count", sample.size); module.put("items", coverUrls(sample))
            val details = JSONArray(); var detailOk = 0; var playOk = 0
            for (item in sample.take(10)) {
                val st = now(); val row = JSONObject().put("id", item.id)
                runCatching { ltx.detail(item.id, null) }.onSuccess { d ->
                    detailOk += 1
                    val play = d.resources.firstOrNull { it.kind == "magnet" || it.kind == "ed2k" || it.kind == "video" }?.url.orEmpty()
                    if (play.isNotBlank()) playOk += 1
                    row.put("ok", true).put("resources", d.resources.size).put("play", play.take(160)).put("cover", d.coverUrl)
                }.onFailure { row.put("ok", false).put("error", it.message ?: "error") }
                row.put("ms", now() - st); details.put(row)
            }
            module.put("detailOk", detailOk); module.put("playOk", playOk); module.put("details", details)
            result.put("ltx", module)
        }.onFailure { e -> result.put("ltx", JSONObject().put("error", e.toString() + " @ " + e.stackTrace.take(3).joinToString(" | "))) }

        // ---- Hub 订阅广场：修复后真实目录 + 下载票据（服务端频道校验应原样透出）----
        runCatching {
            val hub = HubCatalogClient(null) { MemPrefs() }
            val module = JSONObject()
            val t = now()
            val entries = hub.fetchCatalog()
            module.put("catalogMs", now() - t).put("count", entries.size).put("diag", hub.sessionDiagnostic())
            val first = entries.firstOrNull()
            if (first != null) {
                module.put("firstId", first.id).put("firstPath", first.path)
                runCatching { hub.downloadPackage(first) }.onSuccess { bytes ->
                    module.put("downloadOk", true).put("bytes", bytes.size)
                }.onFailure { module.put("downloadOk", false).put("error", it.message ?: "error") }
            }
            result.put("hub", module)
        }.onFailure { e -> result.put("hub", JSONObject().put("error", e.toString())) }

        File(outPath).writeText(result.toString(2))
    }

    @Test
    fun round31LiveOnly() {
        Assume.assumeTrue("skip round31-only probe", System.getenv("MOM_LIVE_ONLY") == "round31")
        System.setProperty("sun.net.http.allowRestrictedHeaders", "true")
        System.setProperty("https.proxyHost", "127.0.0.1")
        System.setProperty("https.proxyPort", "17890")
        System.setProperty("http.proxyHost", "127.0.0.1")
        System.setProperty("http.proxyPort", "17890")
        val out = JSONObject()

        runCatching {
            val hg = HuangguoSource(null)
            val row = JSONObject()
            for (cat in listOf("rank_hot", "rank_recommend", "rank_potential")) {
                val t = now()
                runCatching { hg.feed(cat, 1, "") }.onSuccess {
                    row.put(cat, JSONObject().put("ok", true).put("count", it.items.size).put("ms", now() - t)
                        .put("label", it.totalLabel).put("first", it.items.firstOrNull()?.title.orEmpty()))
                }.onFailure { row.put(cat, JSONObject().put("ok", false).put("ms", now() - t).put("error", it.message ?: "err")) }
            }
            val tPub = now()
            runCatching { hg.checkPublishKeywordLines() }.onSuccess {
                row.put("publishOk", true).put("publishCount", it.size).put("publishMs", now() - tPub)
                    .put("publishSample", org.json.JSONArray(it.take(5)))
            }.onFailure { row.put("publishOk", false).put("publishMs", now() - tPub).put("publishError", it.message ?: "err") }
            row.put("summary", hg.publishKeywordSummaryText())
            out.put("huangguo", row)
        }.onFailure { out.put("huangguo", JSONObject().put("fatal", it.toString())) }

        runCatching {
            val bg = BuyGuaSource()
            val row = JSONObject()
            val tFeed = now()
            val feed = bg.feed("home", 1, "")
            row.put("feedCount", feed.items.size).put("feedMs", now() - tFeed)
            val first = feed.items.firstOrNull()
            if (first != null) {
                val tDetail = now()
                val detail = bg.detail(first.id, first.url)
                val kinds = JSONArray()
                detail.blocks.forEach { kinds.put(it.kind) }
                val videoId = detail.blocks.firstOrNull { it.kind == "video" }?.value.orEmpty()
                row.put("id", first.id).put("title", detail.title).put("detailMs", now() - tDetail)
                    .put("blocks", detail.blocks.size).put("kinds", kinds)
                    .put("date", detail.dateText).put("resources", detail.resources.size).put("videoId", videoId)
                if (videoId.isNotBlank()) {
                    val tPlay = now()
                    runCatching { bg.resolvePlayback(detail.pageUrl, videoId) }.onSuccess {
                        row.put("playOk", true).put("playMs", now() - tPlay).put("playHost", runCatching { java.net.URI(it).host }.getOrNull() ?: "")
                    }.onFailure { row.put("playOk", false).put("playMs", now() - tPlay).put("playError", it.message ?: "err") }
                }
            }
            out.put("buygua", row)
        }.onFailure { out.put("buygua", JSONObject().put("fatal", it.toString())) }

        File(System.getenv("MOM_LIVE_OUT") ?: "/tmp/round31_live.json").writeText(out.toString(2))
        println(out.toString(2))
    }
}
