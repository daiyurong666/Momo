package com.hzs.mo.domain.subscription

import com.hzs.mo.domain.flash.MiniJson
import java.security.MessageDigest

/**
 * Hub / BOX 订阅格式识别与解析（纯 Kotlin，可在 JVM 单测直接运行）。
 *
 * 对齐 MOM 0.12.1：
 *  - BOXSubscriptionParser.detect：WBXJS 加密脚本 / WeBox.define / WidgetMetadata 直接判定 BOX；
 *    含 manifest/schemaVersion 的 JSON 判为 Hub；含 sources/vods/widgets 或旧 vod_node/category 判为 BOX；
 *  - HubStore.decodePackage：要求 schemaVersion == 1、manifest.id/name 非空、code 非空、runtime.kind 仅 quickjs；
 *  - BOX 支持 WeBox 来源合集（sources）、旧合集（vods，type 0/1→js、11→m3u、8 停用）、widgets 合集；
 *  - WBXJS1 加密脚本在 Android 第一阶段只做格式识别与明确失败提示（key 表解密在后续阶段接入），
 *    不会误当成 Hub JSON 导入。
 */
object SubscriptionParser {

    private const val MAX_SOURCE_BYTES = 3 * 1024 * 1024

    fun detectKind(bytes: ByteArray): SubscriptionKind? {
        if (bytes.isEmpty()) return null
        val text = String(bytes, Charsets.UTF_8).trim().trimStart('\uFEFF')
        if (text.isEmpty()) return null
        if (isEncryptedBoxScript(text)) return SubscriptionKind.Box
        if (text.contains("WeBox.define") || text.contains("WeBox . define") || text.contains("WidgetMetadata")) {
            return SubscriptionKind.Box
        }
        if (text.startsWith("{") || text.startsWith("[")) {
            val parsed = MiniJson.parseOrNull(text) as? Map<*, *> ?: return null
            if (parsed.containsKey("manifest") || parsed.containsKey("schemaVersion")) return SubscriptionKind.Hub
            if (parsed.containsKey("sources") || parsed.containsKey("vods") || parsed.containsKey("widgets") ||
                parsed.containsKey("vod_node") || parsed.containsKey("category")
            ) {
                return SubscriptionKind.Box
            }
        }
        return null
    }

    fun parse(bytes: ByteArray, fileName: String, importedAt: Long = System.currentTimeMillis()): SubscriptionImportResult {
        if (bytes.isEmpty()) return SubscriptionImportResult.Failure("订阅内容为空")
        val text = String(bytes, Charsets.UTF_8).trim().trimStart('\uFEFF')
        if (text.isEmpty()) return SubscriptionImportResult.Failure("订阅文件不是有效的 UTF-8 文本")
        if (text.contains("WeBox.define") || text.contains("WeBox . define") || text.contains("WidgetMetadata") ||
            isEncryptedBoxScript(text)
        ) {
            return parseBoxScript(text, fileName, bytes.size, importedAt)
        }
        if (text.startsWith("{") || text.startsWith("[")) {
            val parsed = MiniJson.parseOrNull(text)
                ?: return SubscriptionImportResult.Failure("文件不是有效的 JSON 订阅包")
            val map = parsed as? Map<*, *>
                ?: return SubscriptionImportResult.Failure("文件不是有效的 JSON 订阅包")
            if (map.containsKey("manifest") || map.containsKey("schemaVersion")) {
                return parseHub(map, fileName, importedAt)
            }
            return parseBoxCollection(map, fileName, bytes.size, importedAt)
        }
        return SubscriptionImportResult.Failure("未识别的订阅格式：需要 Hub JSON 订阅包或 BOX（WeBox）来源合集 / JS 内容源")
    }

    private fun parseHub(root: Map<*, *>, fileName: String, importedAt: Long): SubscriptionImportResult {
        val schemaVersion = (root["schemaVersion"] as? Number)?.toInt()
        if (schemaVersion != 1) {
            return SubscriptionImportResult.Failure("不支持的 hub schemaVersion：${schemaVersion ?: "缺失"}（仅支持 1）")
        }
        val manifest = root["manifest"] as? Map<*, *>
            ?: return SubscriptionImportResult.Failure("订阅包缺少 manifest")
        val id = (manifest["id"] as? String)?.trim().orEmpty()
        if (id.isEmpty()) return SubscriptionImportResult.Failure("订阅包缺少 manifest.id")
        val name = (manifest["name"] as? String)?.trim().orEmpty()
        if (name.isEmpty()) return SubscriptionImportResult.Failure("订阅包缺少 manifest.name")
        val code = (root["code"] as? String)?.trim().orEmpty()
        if (code.isEmpty()) return SubscriptionImportResult.Failure("订阅包缺少可执行 code")
        val runtime = manifest["runtime"] as? Map<*, *>
        val runtimeKind = (runtime?.get("kind") as? String)?.trim().orEmpty()
        if (runtimeKind.isNotEmpty() && runtimeKind != "quickjs") {
            return SubscriptionImportResult.Failure("暂不支持 hub 运行时：$runtimeKind（仅支持 quickjs）")
        }
        val version = (manifest["version"] as? String)?.trim().takeUnless { it.isNullOrEmpty() } ?: "1.0"
        val summary = (manifest["description"] as? String)?.trim().takeUnless { it.isNullOrEmpty() }
            ?: "JSON 订阅源 · hub 独立运行时"
        val author = (manifest["author"] as? String)?.trim().takeUnless { it.isNullOrEmpty() } ?: "未署名"
        val tags = ArrayList<String>()
        tags.add("JSON")
        tags.add("hub")
        if (runtimeKind.isNotEmpty()) tags.add(runtimeKind)
        val network = manifest["network"] as? Map<*, *>
        val mode = (network?.get("mode") as? String)?.trim().orEmpty()
        if (mode.isNotEmpty()) tags.add(if (mode == "browser") "浏览器模式" else mode)
        val capabilities = manifest["capabilities"] as? Map<*, *>
        if (capabilities?.get("home") == true) tags.add("首页")
        if (capabilities?.get("search") == true) tags.add("搜索")
        if (capabilities?.get("posts") == true) tags.add("图文")
        if (capabilities?.get("lines") == true) tags.add("线路")
        if (capabilities?.get("account") == true) tags.add("账号")
        val catalog = manifest["catalog"] as? Map<*, *>
        val channels = catalog?.get("channels") as? List<*>
        if (channels != null && channels.isNotEmpty()) tags.add("${channels.size} 个分类")
        val origins = collectStrings(network?.get("origins"))
        val mediaOrigins = collectStrings(network?.get("mediaOrigins"))
        val publishOrigins = collectStrings(network?.get("publishOrigins"))
        val sources = (origins + mediaOrigins + publishOrigins).map { SubscriptionSource("hub 源", it, "hub") }
        return SubscriptionImportResult.Success(
            SubscriptionRecord(
                id = id,
                kind = SubscriptionKind.Hub,
                name = name,
                version = version,
                summary = summary,
                author = author,
                tags = tags,
                fileName = fileName,
                importedAt = importedAt,
                runtimeKind = runtimeKind,
                sources = sources,
            )
        )
    }

    private fun parseBoxScript(text: String, fileName: String, byteSize: Int, importedAt: Long): SubscriptionImportResult {
        if (byteSize > MAX_SOURCE_BYTES) return SubscriptionImportResult.Failure("文件超过 3 MB 限制")
        if (isEncryptedBoxScript(text)) {
            val title = fileName.substringBeforeLast('.').ifBlank { "WeBox 加密脚本" }
            return SubscriptionImportResult.Success(
                SubscriptionRecord(
                    id = "box-${shortHash(text)}",
                    kind = SubscriptionKind.Box,
                    name = title,
                    version = "1",
                    summary = "WeBox 加密脚本 · WBXJS1（运行时由 key 表解密）",
                    author = "WeBox",
                    tags = listOf("BOX", "encrypted"),
                    fileName = fileName,
                    importedAt = importedAt,
                    moduleIds = listOf("box-encrypted-${shortHash(text)}"),
                )
            )
        }
        val title = firstMatch(text, """["']?title["']?\s*[:=]\s*["']([^"']{1,80})["']""")
            ?: firstMatch(text, """["']?name["']?\s*[:=]\s*["']([^"']{1,80})["']""")
            ?: fileName.substringBeforeLast('.').ifBlank { "BOX JS 内容源" }
        val moduleId = firstMatch(text, """["']?id["']?\s*[:=]\s*["']([A-Za-z0-9._-]{1,64})["']""")
            ?: "box-${shortHash(text)}"
        val moduleIds = listOf(moduleId)
        return SubscriptionImportResult.Success(
            SubscriptionRecord(
                id = "box-${shortHash(text)}",
                kind = SubscriptionKind.Box,
                name = title,
                version = "1",
                summary = "WeBox JS 内容源 · 独立 BOX 运行时",
                author = "WeBox",
                tags = listOf("BOX", "JS"),
                fileName = fileName,
                importedAt = importedAt,
                moduleIds = moduleIds,
                sourceCount = 1,
                sources = emptyList(),
                runtimeKind = "jsc-webox-0.2.4",
            )
        )
    }

    private fun parseBoxCollection(
        root: Map<*, *>, fileName: String, byteSize: Int, importedAt: Long,
    ): SubscriptionImportResult {
        if (byteSize > MAX_SOURCE_BYTES) return SubscriptionImportResult.Failure("文件超过 3 MB 限制")
        if (root.containsKey("vod_node") && root.containsKey("category")) {
            return SubscriptionImportResult.Failure("JSON 网页规则（vod_node/category）已停用，请导入 JS 内容源或 WeBox 来源合集")
        }
        val warnings = ArrayList<String>()
        val entries = ArrayList<SubscriptionSource>()
        val rawSources = root["sources"] as? List<*>
        if (rawSources != null) {
            val version = (root["version"] as? Number)?.toDouble()
            if (version != null && version != 1.0) {
                return SubscriptionImportResult.Failure("该来源清单版本暂不支持（仅支持 version 1），请更新来源")
            }
            if (rawSources.size > 100) return SubscriptionImportResult.Failure("来源合集最多支持 100 项")
            for (item in rawSources) {
                val map = item as? Map<*, *> ?: continue
                val name = (map["name"] as? String)?.trim().takeUnless { it.isNullOrEmpty() } ?: "未命名来源"
                val url = (map["url"] as? String)?.trim().orEmpty()
                if (!isHttpUrl(url)) {
                    warnings.add("跳过无效地址来源：$name")
                    continue
                }
                val type = (map["type"] as? String)?.trim()?.lowercase().takeUnless { it.isNullOrEmpty() } ?: "js"
                if (map["enabled"] == false) continue
                entries.add(SubscriptionSource(name, url, type))
            }
        } else {
            val rawVods = root["vods"] as? List<*>
            val rawWidgets = root["widgets"] as? List<*>
            if (rawVods != null) {
                for (item in rawVods) {
                    val map = item as? Map<*, *> ?: continue
                    val title = (map["title"] as? String)?.trim().takeUnless { it.isNullOrEmpty() } ?: "未命名来源"
                    val url = (map["url"] as? String)?.trim().orEmpty()
                    if (!isHttpUrl(url)) {
                        warnings.add("跳过无效地址来源：$title")
                        continue
                    }
                    val type = (map["type"] as? Number)?.toInt() ?: -1
                    if (type == 8) {
                        warnings.add("$title：JSON 网页规则已停用，请使用 JS 内容源")
                        continue
                    }
                    val mapped = when (type) {
                        0, 1 -> "js"
                        11 -> "m3u"
                        else -> {
                            warnings.add("$title：不支持的旧版类型 $type")
                            continue
                        }
                    }
                    entries.add(SubscriptionSource(title, url, mapped))
                }
            } else if (rawWidgets != null) {
                for (item in rawWidgets) {
                    val map = item as? Map<*, *> ?: continue
                    val url = (map["url"] as? String)?.trim().orEmpty()
                    if (!isHttpUrl(url)) continue
                    val title = (map["title"] as? String)?.trim().takeUnless { it.isNullOrEmpty() }
                        ?: (map["id"] as? String)?.trim().takeUnless { it.isNullOrEmpty() }
                        ?: "未命名模块"
                    entries.add(SubscriptionSource(title, url, "js"))
                }
            }
        }
        if (entries.isEmpty()) {
            val tail = if (warnings.isEmpty()) "" else "（${warnings.joinToString("；")}）"
            return SubscriptionImportResult.Failure("没有可安装的 BOX 内容源$tail")
        }
        val name = (root["name"] as? String)?.trim().takeUnless { it.isNullOrEmpty() }
            ?: fileName.substringBeforeLast('.').ifBlank { "WeBox 来源合集" }
        val moduleIds = entries.mapIndexed { index, source -> "box-${index}-${shortHash(source.url)}" }
        val summary = "WeBox 来源合集 · 独立 BOX 运行时"
        return SubscriptionImportResult.Success(
            SubscriptionRecord(
                id = "box-${shortHash(entries.joinToString("|") { it.url })}",
                kind = SubscriptionKind.Box,
                name = name,
                version = "1",
                summary = summary,
                author = "WeBox",
                tags = listOf("BOX", "${entries.size} 个来源"),
                fileName = fileName,
                importedAt = importedAt,
                moduleIds = moduleIds,
                sourceCount = entries.size,
                sources = entries,
                runtimeKind = "jsc-webox-0.2.4",
            )
        )
    }

    private fun isEncryptedBoxScript(text: String): Boolean {
        val trimmed = text.trim().trimStart('\uFEFF')
        if (trimmed.length < 6) return false
        if (!trimmed.substring(0, 5).equals("WBXJS", ignoreCase = true)) return false
        return trimmed[5].isDigit()
    }

    private fun isHttpUrl(value: String): Boolean =
        value.startsWith("https://", ignoreCase = true) || value.startsWith("http://", ignoreCase = true)

    private fun collectStrings(value: Any?): List<String> =
        (value as? List<*>)?.mapNotNull { (it as? String)?.trim()?.takeIf { s -> s.isNotEmpty() } } ?: emptyList()

    private fun firstMatch(text: String, pattern: String): String? =
        Regex(pattern).find(text)?.groupValues?.getOrNull(1)?.trim()?.takeIf { it.isNotEmpty() }

    fun shortHash(text: String): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(text.toByteArray(Charsets.UTF_8))
        return digest.take(8).joinToString("") { "%02x".format(it) }
    }
}

/** 订阅索引的纯 Kotlin JSON 编解码（落盘与单测共用；不依赖 Android org.json）。 */
object SubscriptionCodec {
    fun encode(records: List<SubscriptionRecord>): String {
        val sb = StringBuilder()
        sb.append("{\"version\":1,\"records\":[")
        records.forEachIndexed { index, record ->
            if (index > 0) sb.append(',')
            sb.append('{')
            sb.append("\"id\":\"").append(escape(record.id)).append("\",")
            sb.append("\"kind\":\"").append(escape(record.kind.wireName)).append("\",")
            sb.append("\"name\":\"").append(escape(record.name)).append("\",")
            sb.append("\"version\":\"").append(escape(record.version)).append("\",")
            sb.append("\"summary\":\"").append(escape(record.summary)).append("\",")
            sb.append("\"author\":\"").append(escape(record.author)).append("\",")
            sb.append("\"fileName\":\"").append(escape(record.fileName)).append("\",")
            sb.append("\"importedAt\":").append(record.importedAt).append(',')
            sb.append("\"runtimeKind\":\"").append(escape(record.runtimeKind)).append("\",")
            sb.append("\"sourceCount\":").append(record.sourceCount).append(',')
            sb.append("\"tags\":[").append(record.tags.joinToString(",") { "\"${escape(it)}\"" }).append("],")
            sb.append("\"moduleIds\":[").append(record.moduleIds.joinToString(",") { "\"${escape(it)}\"" }).append("],")
            sb.append("\"sources\":[")
            record.sources.forEachIndexed { si, source ->
                if (si > 0) sb.append(',')
                sb.append("{\"name\":\"").append(escape(source.name)).append("\",")
                sb.append("\"url\":\"").append(escape(source.url)).append("\",")
                sb.append("\"type\":\"").append(escape(source.type)).append("\"}")
            }
            sb.append("]}")
        }
        sb.append("]}")
        return sb.toString()
    }

    fun decode(text: String): List<SubscriptionRecord> {
        val root = MiniJson.parseOrNull(text) as? Map<*, *> ?: return emptyList()
        val list = root["records"] as? List<*> ?: return emptyList()
        val result = ArrayList<SubscriptionRecord>()
        for (raw in list) {
            val map = raw as? Map<*, *> ?: continue
            val id = (map["id"] as? String)?.takeIf { it.isNotEmpty() } ?: continue
            val kind = SubscriptionKind.fromWireName(map["kind"] as? String) ?: continue
            val name = (map["name"] as? String)?.takeIf { it.isNotEmpty() } ?: id
            val sources = (map["sources"] as? List<*>)?.mapNotNull { item ->
                val source = item as? Map<*, *> ?: return@mapNotNull null
                val url = (source["url"] as? String)?.takeIf { it.isNotEmpty() } ?: return@mapNotNull null
                SubscriptionSource(
                    name = (source["name"] as? String).orEmpty(),
                    url = url,
                    type = (source["type"] as? String).orEmpty().ifEmpty { "js" },
                )
            } ?: emptyList()
            result.add(
                SubscriptionRecord(
                    id = id,
                    kind = kind,
                    name = name,
                    version = (map["version"] as? String).orEmpty().ifEmpty { "1.0" },
                    summary = (map["summary"] as? String).orEmpty(),
                    author = (map["author"] as? String).orEmpty(),
                    tags = strings(map["tags"]),
                    fileName = (map["fileName"] as? String).orEmpty(),
                    importedAt = (map["importedAt"] as? Number)?.toLong() ?: 0L,
                    moduleIds = strings(map["moduleIds"]),
                    sourceCount = (map["sourceCount"] as? Number)?.toInt() ?: 0,
                    sources = sources,
                    runtimeKind = (map["runtimeKind"] as? String).orEmpty(),
                )
            )
        }
        return result
    }

    private fun strings(value: Any?): List<String> =
        (value as? List<*>)?.mapNotNull { (it as? String)?.takeIf { s -> s.isNotEmpty() } } ?: emptyList()

    /** 记录 id 以 UTF-8 十六进制作为 native 行协议 id，避免 manifest 自定义 id 里的 `|` / 换行破坏协议。 */
    fun wireId(id: String): String = id.toByteArray(Charsets.UTF_8).joinToString("") { "%02x".format(it) }

    fun decodeWireId(wireId: String): String? {
        if (wireId.isEmpty() || wireId.length % 2 != 0) return null
        val bytes = ByteArray(wireId.length / 2)
        for (i in bytes.indices) {
            val value = wireId.substring(i * 2, i * 2 + 2).toIntOrNull(16) ?: return null
            bytes[i] = value.toByte()
        }
        return runCatching { String(bytes, Charsets.UTF_8) }.getOrNull()
    }

    private fun escape(value: String): String {
        val sb = StringBuilder(value.length + 8)
        for (ch in value) {
            when (ch) {
                '\\' -> sb.append("\\\\")
                '"' -> sb.append("\\\"")
                '\n' -> sb.append("\\n")
                '\r' -> sb.append("\\r")
                '\t' -> sb.append("\\t")
                else -> if (ch.code < 0x20) sb.append("\\u%04x".format(ch.code)) else sb.append(ch)
            }
        }
        return sb.toString()
    }
}
