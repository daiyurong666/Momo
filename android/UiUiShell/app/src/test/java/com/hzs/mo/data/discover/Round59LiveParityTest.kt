package com.hzs.mo.data.discover

import com.hzs.mo.domain.discover.OneMediaResourceLoader
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assume
import org.junit.Test
import java.io.File
import java.net.URL
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

/**
 * 第59轮实网等价性探针（默认跳过；MOM_LIVE_PROBE=1 时运行，配本机 mihomo 代理）：
 * 用项目代码逐模块验证 分类 / 列表 / 封面下载 / 详情 / 播放解析 / 回环网关 / HLS / 分片 的真实耗时与成功率。
 */
class Round59LiveParityTest {
    private fun now() = System.currentTimeMillis()

    private fun enableProxy() {
        System.setProperty("sun.net.http.allowRestrictedHeaders", "true")
        System.setProperty("http.keepAlive", "true")
        System.setProperty("http.maxConnections", "16")
        // 云主机出口经统一网关，外站证书链由本地 gateway-truststore 签发；Gradle 测试子进程需显式注入 PKCS12。
        val trustStore = System.getenv("MOM_TEST_TRUSTSTORE") ?: "/home/user/android-toolchain/gateway-truststore.p12"
        if (java.io.File(trustStore).isFile) {
            System.setProperty("javax.net.ssl.trustStore", trustStore)
            System.setProperty("javax.net.ssl.trustStoreType", "PKCS12")
            System.setProperty("javax.net.ssl.trustStorePassword", "changeit")
        }
        if (System.getenv("MOM_LIVE_NO_PROXY") == "1") return
        System.setProperty("https.proxyHost", "127.0.0.1")
        System.setProperty("https.proxyPort", "17890")
        System.setProperty("http.proxyHost", "127.0.0.1")
        System.setProperty("http.proxyPort", "17890")
        System.setProperty("http.nonProxyHosts", "127.0.0.1|localhost")
        System.setProperty("https.nonProxyHosts", "127.0.0.1|localhost")
    }

    private fun decodableCover(bytes: ByteArray): Boolean {
        if (bytes.size < 16) return false
        fun plain(b: ByteArray): Boolean {
            if (b.size < 12) return false
            val b0 = b[0].toInt() and 0xFF; val b1 = b[1].toInt() and 0xFF
            val b2 = b[2].toInt() and 0xFF; val b3 = b[3].toInt() and 0xFF
            if (b0 == 0xFF && b1 == 0xD8) return true
            if (b0 == 0x89 && b1 == 0x50 && b2 == 0x4E && b3 == 0x47) return true
            if (b0 == 0x47 && b1 == 0x49 && b2 == 0x46) return true
            return b0 == 0x52 && b1 == 0x49 && b2 == 0x46 && b3 == 0x46 &&
                b[8].toInt() == 0x57 && b[9].toInt() == 0x45 && b[10].toInt() == 0x42 && b[11].toInt() == 0x50
        }
        if (plain(bytes)) return true
        val dec = CoverCache.decryptHuangguoCover(bytes) ?: return false
        return plain(dec)
    }

    private fun coverBurst(items: List<com.hzs.mo.domain.discover.DiscoverItem>, limit: Int = 8, concurrency: Int = 8): JSONObject {
        val urls = items.mapNotNull { it.coverUrl.trim().takeIf { u -> u.startsWith("http") } }.distinct().take(limit)
        val out = JSONObject().put("requested", urls.size)
        if (urls.isEmpty()) return out
        val pool = Executors.newFixedThreadPool(concurrency)
        val start = now()
        val futures = urls.map { url ->
            pool.submit<JSONObject> {
                val t = now()
                val bytes = CoverCache.fetchCoverBytesFor(url)
                val plainOk = decodableCover(bytes)
                JSONObject()
                    .put("url", url.take(160))
                    .put("ms", now() - t)
                    .put("bytes", bytes.size)
                    .put("plainOk", plainOk)
                    .put("ok", plainOk)
            }
        }
        val rows = JSONArray()
        var ok = 0
        var maxMs = 0L
        for (f in futures) {
            val row = runCatching { f.get(20, TimeUnit.SECONDS) }.getOrElse {
                JSONObject().put("ok", false).put("error", it.message ?: "timeout").put("ms", 20000)
            }
            if (row.optBoolean("ok")) ok += 1
            maxMs = maxOf(maxMs, row.optLong("ms"))
            rows.put(row)
        }
        pool.shutdownNow()
        out.put("ok", ok).put("totalMs", now() - start).put("maxMs", maxMs).put("rows", rows)
        return out
    }

    private fun fetchPlaybackProbe(localUrl: String, label: String): JSONObject {
        val row = JSONObject()
        val t0 = now()
        val manifest = runCatching { URL(localUrl).openStream().use { it.readBytes().toString(Charsets.UTF_8) } }
            .getOrElse {
                row.put("manifestOk", false).put("manifestError", (it.message ?: "error").take(200))
                return row
            }
        row.put("manifestMs", now() - t0).put("manifestOk", manifest.contains("#EXTM3U") || manifest.contains("#EXTINF"))
            .put("manifestHead", manifest.take(220))
        val segLine = manifest.lineSequence().map { it.trim() }.firstOrNull { it.isNotEmpty() && !it.startsWith("#") }
        if (segLine != null) {
            val t1 = now()
            val bytes = runCatching { URL(segLine).openStream().use { it.readBytes() } }
                .getOrElse {
                    row.put("segmentOk", false).put("segmentError", (it.message ?: "error").take(200))
                    return row
                }
            row.put("segmentMs", now() - t1).put("segmentBytes", bytes.size)
                .put("segmentOk", bytes.isNotEmpty() && bytes.size >= 188)
            row.put("segmentHeadHex", bytes.take(8).joinToString(" ") { "%02x".format(it.toInt() and 0xFF) })
        }
        row.put("label", label)
        return row
    }

    @Test
    fun ltxSelectAndAllModulesLive() {
        Assume.assumeTrue("skip unless MOM_LIVE_PROBE=1", System.getenv("MOM_LIVE_PROBE") == "1")
        enableProxy()
        val result = JSONObject()
        val only = System.getenv("MOM_LIVE_ONLY").orEmpty()

        if (only.isEmpty() || only.split(",").contains("ltxSelect")) runCatching {
            val src = LtxSelectSource()
            val module = JSONObject()
            val cats = src.categories()
            module.put("categories", cats.map { JSONObject().put("id", it.id).put("label", it.label) })
            val catRows = JSONArray()
            var firstDetailItem: Pair<com.hzs.mo.domain.discover.DiscoverItem, String>? = null
            for (cat in cats) {
                val t = now()
                runCatching { src.feed(cat.id, "") }.onSuccess { feed ->
                    val row = JSONObject().put("id", cat.id).put("ms", now() - t).put("count", feed.items.size)
                    row.put("coverSample", feed.items.firstOrNull()?.coverUrl?.take(140) ?: "")
                    catRows.put(row)
                    if (firstDetailItem == null && feed.items.isNotEmpty()) firstDetailItem = feed.items.first() to cat.id
                }.onFailure { catRows.put(JSONObject().put("id", cat.id).put("ms", now() - t).put("error", (it.message ?: "err").take(160))) }
            }
            module.put("catRows", catRows)
            val feed = src.feed("recent", "")
            module.put("recentCoverBurst", coverBurst(feed.items, limit = 8, concurrency = 8))
            if (firstDetailItem != null) {
                val (item, category) = firstDetailItem!!
                val t = now()
                runCatching { src.detail(item.id, item.url, null) }.onSuccess { detail ->
                    val row = JSONObject().put("detailMs", now() - t).put("title", detail.title.take(80))
                        .put("resources", detail.resources.size).put("blocks", detail.blocks.size)
                        .put("itemId", detail.id).put("code", detail.subtitle)
                    val magnet = detail.resources.count { it.kind == "magnet" }
                    val ed2k = detail.resources.count { it.kind == "ed2k" }
                    row.put("magnet", magnet).put("ed2k", ed2k)
                    val coverBytes = detail.coverUrl.takeIf { it.startsWith("http") }?.let {
                        val ct = now(); val b = DomainHttp.getBytes(it); JSONObject().put("ms", now() - ct).put("bytes", b.size)
                    }
                    if (coverBytes != null) row.put("coverFetch", coverBytes)
                    val pt = now()
                    runCatching {
                        val playback = src.playback(detail.id, detail.subtitle)
                        val lease = JavPlaybackGateway.lease(playback.url, playback.headers)
                        JavPlaybackGateway.prewarm(playback.url, playback.headers)
                        row.put("playbackMs", now() - pt).put("playbackUrl", playback.url.take(140))
                            .put("leaseOk", lease != null)
                        val direct = DomainHttp.get(playback.url, playback.headers, timeoutMs = 15000)
                        row.put("directStatus", direct.status)
                        row.put("directLen", direct.body.length)
                        row.put("directHead", direct.body.take(160))
                        row.put("synopsis", detail.synopsis.take(300))
                        runCatching { File("/tmp/javcosmos_playlist.txt").writeText(direct.body) }
                        if (lease != null) row.put("playbackProbe", fetchPlaybackProbe(lease.url, "ltxSelect"))
                    }.onFailure { row.put("playbackError", (it.message ?: "err").take(200)) }
                    module.put("detail", row)
                }.onFailure { module.put("detail", JSONObject().put("error", (it.message ?: "err").take(200))) }
            }
            result.put("ltxSelect", module)
        }.onFailure { result.put("ltxSelect", JSONObject().put("fatal", it.toString())) }

        if (only.isEmpty() || only.split(",").contains("jav")) runCatching {
            val jav = JavRankingSource()
            val module = JSONObject()
            val cats = jav.categories()
            module.put("categories", cats.map { it.id })
            val t = now()
            val feed = jav.feed("home", 1, "")
            module.put("feedMs", now() - t).put("count", feed.items.size)
            module.put("coverBurst", coverBurst(feed.items, limit = 8, concurrency = 8))
            val attempts = JSONArray()
            var resolvedAny = false
            for (item in feed.items.take(6)) {
                if (resolvedAny) break
                val dt = now()
                val guessedCode = item.subtitle.substringBefore(" · ").trim()
                runCatching { jav.detail(item.url, item.id, item.title, guessedCode) }.onSuccess { detail ->
                    val row = JSONObject().put("detailMs", now() - dt).put("title", detail.title.take(60)).put("resources", detail.resources.size)
                    val code = Regex("[A-Za-z]{2,10}-\\d{2,5}").find(detail.title + " " + detail.subtitle + " " + guessedCode + " " + detail.pageUrl)?.value ?: guessedCode
                    val pt = now()
                    runCatching {
                        val playback = JavPlaybackSource.resolveJavPlayPro(code)
                        row.put("playbackMs", now() - pt).put("code", code).put("candidates", playback.candidates.size)
                        val leased = playback.candidates.mapNotNull { JavPlaybackGateway.lease(it, playback.headers)?.url }
                        row.put("leased", leased.size)
                        if (leased.isNotEmpty()) {
                            resolvedAny = true
                            row.put("probe", fetchPlaybackProbe(leased.first(), "jav"))
                        }
                    }.onFailure { row.put("playbackError", (it.message ?: "err").take(200)) }
                    attempts.put(row)
                }.onFailure { attempts.put(JSONObject().put("error", (it.message ?: "err").take(200))) }
                if (resolvedAny) module.put("detail", attempts.optJSONObject(attempts.length() - 1))
            }
            module.put("attempts", attempts)
            result.put("jav", module)
        }.onFailure { result.put("jav", JSONObject().put("fatal", it.toString())) }

        if (only.isEmpty() || only.split(",").contains("one")) runCatching {
            val prefs = object : android.content.SharedPreferences {
                private val map = HashMap<String, Any?>()
                override fun getAll(): MutableMap<String, *> = HashMap(map)
                override fun getString(key: String, defValue: String?): String? = map[key] as? String ?: defValue
                @Suppress("UNCHECKED_CAST") override fun getStringSet(key: String, defValues: MutableSet<String>?): MutableSet<String>? = map[key] as? MutableSet<String> ?: defValues
                override fun getInt(key: String, defValue: Int): Int = map[key] as? Int ?: defValue
                override fun getLong(key: String, defValue: Long): Long = map[key] as? Long ?: defValue
                override fun getFloat(key: String, defValue: Float): Float = map[key] as? Float ?: defValue
                override fun getBoolean(key: String, defValue: Boolean): Boolean = map[key] as? Boolean ?: defValue
                override fun contains(key: String): Boolean = map.containsKey(key)
                override fun edit(): android.content.SharedPreferences.Editor = object : android.content.SharedPreferences.Editor {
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
                    override fun apply() { if (clear) map.clear(); for ((k, v) in pending) if (v == null) map.remove(k) else map[k] = v }
                }
                override fun registerOnSharedPreferenceChangeListener(listener: android.content.SharedPreferences.OnSharedPreferenceChangeListener?) {}
                override fun unregisterOnSharedPreferenceChangeListener(listener: android.content.SharedPreferences.OnSharedPreferenceChangeListener?) {}
            }
            val one = OneSource(null) { prefs }
            val module = JSONObject()
            val cats = one.categories()
            module.put("categories", cats.take(12).map { it.id })
            val t = now(); val feed = one.feed("all", 1, "")
            module.put("feedMs", now() - t).put("count", feed.items.size)
            module.put("coverBurst", coverBurst(feed.items, limit = 8, concurrency = 8))
            val first = feed.items.firstOrNull()
            if (first != null) {
                val dt = now()
                runCatching {
                    val detail = one.articleDetail(first.id, first.group.toIntOrNull() ?: 3)
                    var plan = one.playbackPlan(detail, null, true)
                    val orderT = now()
                    plan = one.orderPlaybackPlan(plan, limit = 4, timeoutMs = 1400)
                    val chosenUrl = (plan.mp4Urls + plan.hlsUrls).firstOrNull().orEmpty()
                    module.put("detail", JSONObject().put("detailMs", now() - dt).put("title", detail.title.take(60))
                        .put("mp4", plan.mp4Urls.size).put("hls", plan.hlsUrls.size)
                        .put("orderMs", now() - orderT).put("url", chosenUrl.take(140)))
                    if (chosenUrl.isNotBlank()) {
                        val pt = now()
                        val loader = OneMediaResourceLoader()
                        try {
                            val headers = plan.headers
                            val local = if (headers.isEmpty()) loader.proxyUrl(chosenUrl) else loader.proxyUrl(chosenUrl, headers)
                            val row = JSONObject().put("planMs", now() - pt).put("local", local.take(120))
                            val probe = fetchPlaybackProbe(local, "one")
                            // 直链 mp4 不是 m3u8：只验证代理返回字节与状态。
                            if (!probe.optBoolean("manifestOk")) {
                                val bt = now()
                                val bytes = runCatching { URL(local).openStream().use { it.readBytes() } }.getOrDefault(ByteArray(0))
                                probe.put("directBytes", bytes.size)
                                probe.put("directMs", now() - bt)
                                probe.put("directOk", bytes.isNotEmpty())
                                probe.put("directHeadHex", bytes.take(8).joinToString(" ") { "%02x".format(it.toInt() and 0xFF) })
                            }
                            row.put("probe", probe)
                            module.put("playback", row)
                        } finally {
                            loader.close()
                        }
                    }
                }.onFailure { module.put("detail", JSONObject().put("error", (it.message ?: "err").take(200))) }
            }
            result.put("one", module)
        }.onFailure { result.put("one", JSONObject().put("fatal", it.toString())) }

        if (only.isEmpty() || only.split(",").contains("huangguo")) runCatching {
            val hg = HuangguoSource()
            val module = JSONObject()
            module.put("categories", hg.categories().map { it.id })
            val t = now(); val feed = hg.feed("all", 1, "")
            module.put("feedMs", now() - t).put("count", feed.items.size)
            module.put("coverBurst", coverBurst(feed.items, limit = 8, concurrency = 8))
            val first = feed.items.firstOrNull()
            if (first != null) {
                val dt = now()
                runCatching {
                    val detail = hg.detail(first.id)
                    val url = runCatching { hg.playback(detail.id, 1) }.getOrElse { "" }
                    module.put("detail", JSONObject().put("detailMs", now() - dt).put("title", detail.title.take(60))
                        .put("resources", detail.resources.size).put("playback", url.take(140)))
                    if (url.startsWith("http")) {
                        val headers = mapOf("Referer" to "https://www.hgty.app/")
                        val lease = JavPlaybackGateway.lease(url, headers)
                        if (lease != null) module.put("probe", fetchPlaybackProbe(lease.url, "huangguo"))
                    }
                }.onFailure { module.put("detail", JSONObject().put("error", (it.message ?: "err").take(200))) }
            }
            result.put("huangguo", module)
        }.onFailure { result.put("huangguo", JSONObject().put("fatal", it.toString())) }

        if (only.isEmpty() || only.split(",").contains("buygua")) runCatching {
            val bg = BuyGuaSource()
            val module = JSONObject()
            module.put("categories", bg.categories().map { it.id })
            val t = now(); val feed = bg.feed("home", 1, "")
            module.put("feedMs", now() - t).put("count", feed.items.size)
            module.put("coverBurst", coverBurst(feed.items, limit = 8, concurrency = 8))
            val first = feed.items.firstOrNull()
            if (first != null) {
                val dt = now()
                runCatching {
                    val detail = bg.detail(first.id, first.url)
                    module.put("detail", JSONObject().put("detailMs", now() - dt).put("title", detail.title.take(60))
                        .put("resources", detail.resources.size))
                    val url = runCatching { bg.resolvePlayback(first.url, first.id) }.getOrElse { "" }
                    if (url.startsWith("http")) {
                        val lease = JavPlaybackGateway.lease(url, emptyMap())
                        if (lease != null) module.put("probe", fetchPlaybackProbe(lease.url, "buygua"))
                    } else module.put("playback", url.take(160))
                }.onFailure { module.put("detail", JSONObject().put("error", (it.message ?: "err").take(200))) }
            }
            result.put("buygua", module)
        }.onFailure { result.put("buygua", JSONObject().put("fatal", it.toString())) }

        val outFile = File(System.getenv("MOM_LIVE_OUT") ?: "/tmp/round59_live.json")
        outFile.writeText(result.toString(2))
        println(result.toString(2))
    }
}
