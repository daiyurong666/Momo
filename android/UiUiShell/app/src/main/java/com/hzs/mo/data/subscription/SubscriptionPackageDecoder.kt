package com.hzs.mo.data.subscription

import android.content.Context
import com.hzs.mo.data.box.BoxCrypto
import com.hzs.mo.domain.flash.MiniJson
import com.hzs.mo.domain.subscription.DecodedBoxPackage
import com.hzs.mo.domain.subscription.DecodedHubPackage
import com.hzs.mo.domain.subscription.HubChannel
import com.hzs.mo.domain.subscription.SubscriptionSource

/**
 * 订阅包原始内容解码（运行时按需读取 packages 目录中的完整文件，避免把 code 塞进索引 JSON）。
 * Hub 的 manifest/network/catalog/code 与 BOX 的单 JS / 来源合集都在这里还原。
 */
object SubscriptionPackageDecoder {

    fun decodeHub(bytes: ByteArray): DecodedHubPackage {
        val text = String(bytes, Charsets.UTF_8).trim().trimStart('\uFEFF')
        val root = MiniJson.parseOrNull(text) as? Map<*, *> ?: throw IllegalArgumentException("Hub 包不是有效 JSON")
        val manifest = root["manifest"] as? Map<*, *> ?: throw IllegalArgumentException("Hub 包缺少 manifest")
        val id = string(manifest["id"])
        val name = string(manifest["name"]).ifBlank { "未命名 Hub 订阅" }
        val version = string(manifest["version"]).ifBlank { "1.0" }
        val apiVersion = string(manifest["apiVersion"]).ifBlank { "1" }
        val description = string(manifest["description"])
        val author = string(manifest["author"])
        val code = root["code"] as? String ?: ""
        val network = manifest["network"] as? Map<*, *> ?: emptyMap<Any?, Any?>()
        val origins = strings(network["origins"])
        val mediaOrigins = strings(network["mediaOrigins"])
        val publishOrigins = strings(network["publishOrigins"])
        val baseUrl = listOf("baseUrl", "baseURL", "origin").map { string(network[it]) }.firstOrNull { it.isNotEmpty() }
            ?: origins.firstOrNull().orEmpty()
        val networkMode = string(network["mode"]).ifBlank { "http" }
        val capabilities = manifest["capabilities"] as? Map<*, *> ?: emptyMap<Any?, Any?>()
        val catalog = manifest["catalog"] as? Map<*, *> ?: emptyMap<Any?, Any?>()
        val channels = ArrayList<HubChannel>()
        val rawChannels = catalog["channels"] as? List<*> ?: emptyList<Any>()
        for ((index, entry) in rawChannels.withIndex()) {
            val map = entry as? Map<*, *> ?: continue
            val channelId = listOf("id", "cate", "slug").map { string(map[it]) }.firstOrNull { it.isNotEmpty() } ?: continue
            val channelName = listOf("name", "title", "label").map { string(map[it]) }.firstOrNull { it.isNotEmpty() } ?: channelId
            val kind = string(map["kind"] ?: map["type"]).lowercase().let { if (it == "post") "post" else "video" }
            channels.add(HubChannel(channelId, channelName, kind))
        }
        val supportsSearch = capabilities["search"] != false
        val supportsPosts = capabilities["posts"] == true || channels.any { it.kind == "post" }
        val isPostFirst = channels.isNotEmpty() && channels.all { it.kind == "post" }
        return DecodedHubPackage(
            id = id,
            name = name,
            version = version,
            description = description,
            author = author,
            apiVersion = apiVersion,
            baseUrl = baseUrl.trimEnd('/'),
            origins = origins,
            mediaOrigins = mediaOrigins,
            publishOrigins = publishOrigins,
            networkMode = networkMode,
            channels = channels,
            supportsSearch = supportsSearch,
            supportsPosts = supportsPosts,
            isPostFirstSource = isPostFirst,
            code = code,
        )
    }

    fun decodeBox(bytes: ByteArray, fileName: String): DecodedBoxPackage =
        decodeBox(null, bytes, fileName)

    fun decodeBox(context: Context?, bytes: ByteArray, fileName: String): DecodedBoxPackage {
        val rawText = String(bytes, Charsets.UTF_8).trim().trimStart('\uFEFF')
        val text = if (BoxCrypto.isEncryptedScript(rawText)) {
            val keys = context?.let { BoxCrypto.keyTable(it) }.orEmpty()
            if (keys.isEmpty()) throw IllegalArgumentException("WBXJS1 加密脚本需要本地密钥表（assets/box_runtime/webox-script-keys.json）")
            BoxCrypto.decryptScriptSource(rawText, keys)
        } else {
            rawText
        }
        if (text.startsWith("{") || text.startsWith("[")) {
            val root = MiniJson.parseOrNull(text) as? Map<*, *> ?: throw IllegalArgumentException("BOX 来源合集不是有效 JSON")
            val sources = ArrayList<SubscriptionSource>()
            val rawSources = root["sources"] as? List<*> ?: emptyList<Any>()
            for (entry in rawSources) {
                val map = entry as? Map<*, *> ?: continue
                val name = string(map["name"]).ifBlank { "未命名来源" }
                val url = string(map["url"])
                if (!url.startsWith("http://") && !url.startsWith("https://")) continue
                val type = string(map["type"]).ifBlank { "js" }
                sources.add(SubscriptionSource(name, url, type))
            }
            if (sources.isNotEmpty()) {
                val collectionName = string(root["name"]).ifBlank { fileName.substringBeforeLast('.').ifBlank { "WeBox 来源合集" } }
                return DecodedBoxPackage.Collection(collectionName, sources)
            }
        }
        val title = Regex("""["']?title["']?\s*[:=]\s*["']([^"']{1,80})["']""").find(text)?.groupValues?.getOrNull(1)
            ?: Regex("""["']?name["']?\s*[:=]\s*["']([^"']{1,80})["']""").find(text)?.groupValues?.getOrNull(1)
            ?: fileName.substringBeforeLast('.').ifBlank { "BOX JS 内容源" }
        val moduleId = Regex("""["']?id["']?\s*[:=]\s*["']([A-Za-z0-9._-]{1,64})["']""").find(text)?.groupValues?.getOrNull(1)
            ?: ("box-" + Integer.toHexString(text.hashCode()))
        return DecodedBoxPackage.SingleSource(moduleId, title, text)
    }

    private fun strings(value: Any?): List<String> {
        val array = value as? List<*> ?: return emptyList()
        return array.mapNotNull { entry -> string(entry).takeIf { it.isNotEmpty() } }
    }

    private fun string(value: Any?): String = when (value) {
        null -> ""
        is String -> value.trim()
        is Double -> if (value == Math.floor(value) && !value.isInfinite()) value.toLong().toString() else value.toString()
        is Number -> value.toString()
        else -> ""
    }
}