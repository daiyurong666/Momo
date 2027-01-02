package com.hzs.mo.data.discover

import com.hzs.mo.domain.discover.DiscoverException
import org.json.JSONObject
import java.net.URL
import java.security.KeyFactory
import java.security.KeyPairGenerator
import java.security.MessageDigest
import java.security.spec.ECGenParameterSpec
import java.security.spec.ECPoint
import java.security.spec.ECPublicKeySpec
import java.security.spec.X509EncodedKeySpec
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.KeyAgreement
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/**
 * 黄果 dx150-edge-v1 加密网关（对齐 MOMHuangguo/HuangguoEdgeCrypto.swift + encryptedCall）：
 *  - 作用域：GET 列表/专题/榜单走 /api/public/request 明文快路径；详情、搜索等走动态作用域
 *    （/api/dynamic/request），分集播放地址走 /api/playback/request；
 *  - 握手：ECDH P-256 → HKDF-SHA256 → AES-256-GCM（nonce 后 4 字节为大端 seq）；
 *  - 每次握手拿到独立会话，多作用域各自缓存；失败按 refresh/ephemeral 重试，404/405 回退旧网关。
 */
class HuangguoEdgeClient(
    private val base: String,
    private val userAgent: String,
    private val bearer: String? = null,
) {
    private class Session(
        val requestKey: ByteArray,
        val responseKey: ByteArray,
        val info: String,
        val kid: String,
        val sid: String,
        val serverTime: Long,
        val expiresAt: Long,
        val token: String? = null,
        var sequence: Int = 0,
    ) {
        fun encrypt(envelope: JSONObject): JSONObject {
            val next = sequence + 1
            check(next <= MAX_SEQUENCE) { "session_expired" }
            sequence = next
            val now = System.currentTimeMillis() / 1000L + (serverTime - System.currentTimeMillis() / 1000L)
            val packet = JSONObject().put("request", envelope)
            if (!token.isNullOrBlank() && !info.startsWith("dx150-edge-v1\npublic\n")) {
                packet.put("authorization", "Bearer $token")
            }
            val nonce = nonce(next)
            val aad = "$info\nreq\n$next\n$now".toByteArray(Charsets.UTF_8)
            val sealed = seal(packet.toString().toByteArray(Charsets.UTF_8), requestKey, nonce, aad)
            return JSONObject()
                .put("v", 1)
                .put("type", "call")
                .put("kid", kid)
                .put("sid", sid)
                .put("seq", next)
                .put("ts", now)
                .put("ciphertext", b64u(sealed))
        }

        fun decrypt(raw: String, seq: Int, ts: Long): JSONObject {
            val envelope = runCatching { JSONObject(raw) }.getOrElse { throw DiscoverException("黄果加密响应格式无效") }
            if (envelope.optInt("v") != 1 || envelope.optString("type") != "result" ||
                envelope.optString("sid") != sid || envelope.optString("kid") != kid ||
                envelope.optInt("seq") != seq || envelope.optLong("ts") != ts
            ) throw DiscoverException("黄果加密响应不匹配")
            val sealed = runCatching { unb64u(envelope.optString("ciphertext")) }.getOrNull()
                ?: throw DiscoverException("黄果加密响应密文无效")
            val aad = "$info\nres\n$seq\n$ts".toByteArray(Charsets.UTF_8)
            val plain = runCatching { open(sealed, responseKey, nonce(seq), aad) }.getOrElse {
                throw DiscoverException("黄果加密响应校验失败")
            }
            val inner = runCatching { JSONObject(String(plain, Charsets.UTF_8)) }
                .getOrElse { throw DiscoverException("黄果加密内层响应无效") }
            val status = inner.optInt("status", 0)
            if (status !in 200..599) throw DiscoverException("黄果加密内层状态码无效")
            val bodyText = inner.optString("body").orEmpty()
            val body = if (bodyText.isBlank()) "" else runCatching {
                String(Base64.getDecoder().decode(bodyText), Charsets.UTF_8)
            }.getOrDefault("")
            return JSONObject().put("status", status).put("body", body)
        }
    }

    private val lock = Any()
    private val sessions = HashMap<String, Session>()

    fun isPublic(method: String, path: String): Boolean = scopeOf(method, path) == "public"

    fun call(method: String, path: String, body: JSONObject? = null): JSONObject {
        val verb = method.uppercase()
        val scope = scopeOf(verb, path)
        val envelope = envelope(verb, path, body)
        if (scope == "public") {
            val publicBody = JSONObject()
                .put("method", verb)
                .put("path", sortPublicPath(path))
                .put("body", envelope.optString("body"))
                .put("content_type", envelope.optString("content_type"))
            val response = post(endpoint(scope), publicBody, publicJson = true)
            val invalid = response.status == 400 && response.body.contains("invalid_request")
            if (response.isSuccessful && !invalid) {
                val root = runCatching { JSONObject(response.body) }.getOrNull()
                if (root != null && root.optInt("status", 0) == 1) return root
            }
            if (response.status == 404 || response.status == 405) return legacy(envelope)
        }
        return encrypted(scope, envelope)
    }

    fun resolvedUrl(rawPath: String): String = try { URL(base + rawPath).toString() } catch (_: Exception) { base + rawPath }

    private fun encrypted(scope: String, envelope: JSONObject): JSONObject {
        val url = endpoint(scope)
        var mode = "cached"
        var lastError: String = "黄果加密接口重试失败"
        for (attempt in 0 until 3) {
            if (mode == "refresh") clearSession(scope)
            val persist = mode != "ephemeral"
            val session = try {
                ensureSession(scope, persist)
            } catch (error: EncryptedHttpStatus) {
                if (error.status == 404 || error.status == 405) return legacy(envelope)
                throw DiscoverException(error.message ?: "黄果加密网关握手失败")
            }
            val payload = try {
                synchronized(lock) {
                    if (persist) sessions[scope]?.encrypt(envelope) ?: throw IllegalStateException("session_expired")
                    else session.encrypt(envelope)
                }
            } catch (error: Exception) {
                if (attempt < 2) { clearSession(scope); mode = "refresh"; lastError = error.message ?: "session_expired"; continue }
                throw DiscoverException(error.message ?: "黄果加密会话失效")
            }
            val response = post(url, payload, publicJson = false)
            if (response.status == 404 || response.status == 405) return legacy(envelope)
            if (!response.isSuccessful) {
                val code = edgeErrorCode(response.body)
                val replay = response.status == 409 && (code == "replay" || code.contains("replay"))
                val protocolFailure = response.status in listOf(400, 401, 403)
                if (attempt < 2 && protocolFailure || attempt < 2 && replay) {
                    mode = if (isSessionDead(code) || response.body.contains("session_expired")) "refresh" else "ephemeral"
                    lastError = if (code.isBlank()) "HTTP ${response.status}" else code
                    continue
                }
                throw DiscoverException("黄果加密接口失败（HTTP ${response.status}${if (code.isBlank()) "" else "：$code"}）")
            }
            val envelopeCode = edgeErrorCode(response.body)
            if (envelopeCode.isNotBlank()) {
                if (attempt < 2) {
                    mode = if (isSessionDead(envelopeCode) || response.body.contains("session_expired")) "refresh" else "ephemeral"
                    lastError = envelopeCode
                    continue
                }
                throw DiscoverException("黄果加密接口失败：$envelopeCode")
            }
            val inner = try {
                session.decrypt(response.body, payload.optInt("seq"), payload.optLong("ts"))
            } catch (error: Exception) {
                if (attempt < 2) { mode = "ephemeral"; lastError = error.message ?: "decrypt_failed"; continue }
                if (persist) clearSession(scope)
                throw DiscoverException(error.message ?: "黄果加密响应解密失败")
            }
            val innerStatus = inner.optInt("status", 0)
            val bodyText = inner.optString("body").orEmpty()
            if (innerStatus == 401) throw DiscoverException("黄果需要登录或会话已失效")
            if (innerStatus !in 200..299) {
                val msg = runCatching { JSONObject(bodyText).optString("error") }.getOrNull().orEmpty()
                throw DiscoverException("黄果接口失败（HTTP $innerStatus${if (msg.isBlank()) "" else "：$msg"}）")
            }
            val root = runCatching { JSONObject(bodyText) }.getOrElse { throw DiscoverException("黄果返回内容不是 JSON") }
            if (root.has("status") && root.optInt("status", 0) != 1 && root.optString("msg").isNotBlank()) {
                throw DiscoverException(root.optString("msg"))
            }
            return root
        }
        throw DiscoverException(lastError)
    }

    private class EncryptedHttpStatus(val status: Int, message: String) : Exception(message)

    private fun ensureSession(scope: String, persist: Boolean): Session {
        if (persist) synchronized(lock) {
            val cached = sessions[scope]
            if (cached != null && cached.expiresAt > System.currentTimeMillis() / 1000L + 5 && cached.sequence < MAX_SEQUENCE) return cached
        }
        val generator = KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1")) }
        val keyPair = generator.generateKeyPair()
        val publicEncoded = keyPair.public.encoded
        val rawPoint = publicEncoded.copyOfRange(publicEncoded.size - 65, publicEncoded.size)
        val hello = JSONObject().put("v", 1).put("type", "hello").put("client_pub", b64u(rawPoint))
        val response = post(endpoint(scope), hello, publicJson = false)
        if (response.status == 404 || response.status == 405) throw EncryptedHttpStatus(response.status, "镜像未迁移加密网关")
        if (!response.isSuccessful) throw EncryptedHttpStatus(response.status, "黄果加密网关握手失败（HTTP ${response.status}）")
        val payload = runCatching { JSONObject(response.body) }.getOrElse { throw DiscoverException("黄果握手响应格式无效") }
        val kid = payload.optString("kid")
        val sid = payload.optString("sid")
        val site = payload.optString("site")
        val serverPub = runCatching { unb64u(payload.optString("server_pub")) }.getOrNull()
        val salt = runCatching { unb64u(payload.optString("salt")) }.getOrNull()
        val serverTime = payload.optLong("server_time", 0L)
        val serverExpires = payload.optLong("expires_at", 0L)
        if (payload.optInt("v") != 1 || payload.optString("type") != "hello" || kid.isBlank() ||
            sid.length !in 16..128 || site.isBlank() || serverPub == null || serverPub.size != 65 ||
            salt == null || salt.size != 32 || serverExpires <= serverTime || serverExpires - serverTime > 600L
        ) throw DiscoverException("黄果握手响应参数无效")
        val ecSpec = java.security.AlgorithmParameters.getInstance("EC")
            .apply { init(ECGenParameterSpec("secp256r1")) }
            .getParameterSpec(java.security.spec.ECParameterSpec::class.java)
        val x = java.math.BigInteger(1, serverPub.copyOfRange(1, 33))
        val y = java.math.BigInteger(1, serverPub.copyOfRange(33, 65))
        val peerKey = KeyFactory.getInstance("EC").generatePublic(ECPublicKeySpec(ECPoint(x, y), ecSpec))
        val agreement = KeyAgreement.getInstance("ECDH").apply {
            init(keyPair.private)
            doPhase(peerKey, true)
        }
        val shared = agreement.generateSecret()
        val info = "dx150-edge-v1\n$scope\n$site\n$kid\n$sid"
        val prk = hmacSha256(salt, shared)
        val requestKey = hkdfExpand(prk, "$info\nreq".toByteArray(Charsets.UTF_8), 32)
        val responseKey = hkdfExpand(prk, "$info\nres".toByteArray(Charsets.UTF_8), 32)
        val session = Session(requestKey, responseKey, info, kid, sid, serverTime, serverExpires, bearer)
        if (persist) synchronized(lock) { sessions[scope] = session }
        return session
    }

    private fun legacy(envelope: JSONObject): JSONObject {
        val headers = if (bearer.isNullOrBlank()) emptyMap() else mapOf("Authorization" to "Bearer $bearer")
        val response = DomainHttp.postJson(
            "$base/api/edge/request",
            envelope.toString(),
            headers + baseHeaders(publicJson = false),
            timeoutMs = 15000,
        )
        if (!response.isSuccessful) throw DiscoverException("黄果旧网关请求失败（HTTP ${response.status}）")
        return runCatching { JSONObject(response.body) }.getOrElse { throw DiscoverException("黄果返回内容不是 JSON") }
    }

    private fun post(path: String, payload: JSONObject, publicJson: Boolean): DomainHttp.Response {
        val headers = LinkedHashMap<String, String>()
        headers["Accept"] = "application/json"
        headers["User-Agent"] = userAgent
        headers["Referer"] = "$base/"
        headers["Origin"] = base
        if (publicJson) headers["X-HG-Public-JSON"] = "1"
        val url = if (path.startsWith("http://") || path.startsWith("https://")) path else base + path
        return DomainHttp.post(url, payload.toString().toByteArray(Charsets.UTF_8),
            headers + mapOf("Content-Type" to "application/json"), timeoutMs = 15000)
    }

    private fun baseHeaders(publicJson: Boolean): Map<String, String> = linkedMapOf(
        "Accept" to "application/json",
        "User-Agent" to userAgent,
        "Referer" to "$base/",
    ).also { if (publicJson) it["X-HG-Public-JSON"] = "1" }

    private fun clearSession(scope: String) = synchronized(lock) { sessions.remove(scope) }

    private fun edgeErrorCode(text: String): String {
        val root = runCatching { JSONObject(text) }.getOrNull() ?: return ""
        return root.optString("error").orEmpty().ifBlank { root.optString("code").orEmpty() }.trim()
    }

    private fun isSessionDead(code: String): Boolean =
        code.lowercase().let { it == "session_expired" || it == "invalid_session" || it == "session_not_found" || it == "unknown_session" }

    companion object {
        const val PROTOCOL = "dx150-edge-v1"
        private const val MAX_SEQUENCE = 16384
        private val COVER_HOST_LOWER = setOf(
            "pic.bnghgs.cn", "pic.hfdqcn.cn", "pic.qnlycc.cn", "pic.ksfwni.cn", "pic.adjykj.com", "pic.gwvoos.com",
        )

        fun endpoint(scope: String): String = when (scope) {
            "public" -> "/api/public/request"
            "playback" -> "/api/playback/request"
            "user" -> "/api/user/request"
            else -> "/api/dynamic/request"
        }

        fun scopeOf(method: String, path: String): String {
            val verb = method.uppercase().let { if (it == "HEAD") "GET" else it }
            val pathname = path.substringBefore("?")
            val seg = pathname.split('/').filter { it.isNotEmpty() }
            val n = seg.size
            fun s(i: Int) = if (i < n) seg[i] else ""
            fun digits(t: String) = t.isNotEmpty() && t.all { it.isDigit() }
            val playback =
                (verb == "POST" && n == 6 && s(0) == "api" && s(1) == "videos" && digits(s(2)) && s(3) == "episodes" && digits(s(4)) && s(5) == "playback") ||
                (verb == "POST" && n == 4 && s(0) == "api" && s(1) == "videos" && digits(s(2)) && s(3) == "playback") ||
                (verb == "GET" && n == 4 && s(0) == "api" && s(1) == "videos" && digits(s(2)) && s(3) == "play") ||
                (verb == "POST" && n == 4 && s(0) == "api" && s(1) == "posts" && digits(s(2)) && s(3) == "playback")
            if (playback) return "playback"
            if (n >= 2 && s(0) == "api" && s(1) == "account") return "user"
            if (n >= 3 && s(0) == "api" && s(1) == "users" && s(2) == "me") return "user"
            if (n == 4 && s(0) == "api" && s(1) == "users" && digits(s(2)) && s(3) == "follow") return "user"
            if (n == 4 && s(0) == "api" && s(1) == "videos" && digits(s(2)) && s(3) in setOf("like", "collect", "feedback", "rating", "report", "interaction-state")) return "user"
            if (n == 4 && s(0) == "api" && s(1) == "videos" && digits(s(2)) && s(3) in setOf("guest-comments", "guest-like", "guest-liked")) return "user"
            if (n == 5 && s(0) == "api" && s(1) == "videos" && digits(s(2)) && s(3) == "comments" && s(4) in setOf("liked", "state")) return "user"
            if (verb == "GET") {
                val publicPath =
                    (n == 2 && s(0) == "api" && s(1) in setOf("videos", "topics", "tags", "posts")) ||
                    (n == 3 && s(0) == "api" && s(1) == "videos" && s(2) in setOf("long", "report-reasons")) ||
                    (n == 3 && s(0) == "api" && s(1) in setOf("ranks", "topics")) ||
                    (n == 4 && s(0) == "api" && s(1) == "videos" && s(2) in setOf("category", "tag", "sort")) ||
                    (n == 4 && s(0) == "api" && s(1) == "videos" && digits(s(2)) && s(3) == "related") ||
                    (n == 4 && s(0) == "api" && s(1) == "site" && s(2) in setOf("config", "links", "menus", "meta", "pages", "transit", "watermark")) ||
                    (n == 4 && s(0) == "api" && s(1) == "feed" && s(2) in setOf("recommend", "today"))
                if (publicPath) {
                    val query = path.substringAfter("?", "")
                    val sortRandom = query.split('&').any { pair ->
                        val parts = pair.split('=')
                        parts.size == 2 && parts[0] == "sort" && parts[1].lowercase() in setOf("random", "rand")
                    }
                    return if (sortRandom) "dynamic" else "public"
                }
            }
            return "dynamic"
        }

        fun sortPublicPath(path: String): String {
            val parts = path.split('?', limit = 2)
            if (parts.size < 2 || parts[1].isEmpty()) return path
            val pairs = parts[1].split('&').filter { it.contains('=') }.map { pair ->
                val idx = pair.indexOf('=')
                pair.substring(0, idx) to pair.substring(idx + 1)
            }.sortedBy { it.first }
            return parts[0] + "?" + pairs.joinToString("&") { "${it.first}=${it.second}" }
        }

        fun envelope(method: String, path: String, body: JSONObject?): JSONObject {
            var encoded = ""
            var contentType = ""
            if (body != null) {
                encoded = Base64.getEncoder().encodeToString(body.toString().toByteArray(Charsets.UTF_8))
                contentType = "application/json"
            }
            return JSONObject().put("method", method).put("path", path).put("body", encoded).put("content_type", contentType)
        }

        fun isHttpCoverHost(host: String): Boolean = host.lowercase() in COVER_HOST_LOWER

        private fun nonce(seq: Int): ByteArray {
            val bytes = ByteArray(12)
            bytes[8] = ((seq ushr 24) and 0xFF).toByte()
            bytes[9] = ((seq ushr 16) and 0xFF).toByte()
            bytes[10] = ((seq ushr 8) and 0xFF).toByte()
            bytes[11] = (seq and 0xFF).toByte()
            return bytes
        }

        private fun seal(plain: ByteArray, key: ByteArray, nonce: ByteArray, aad: ByteArray): ByteArray {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, nonce))
            cipher.updateAAD(aad)
            return cipher.doFinal(plain)
        }

        private fun open(sealed: ByteArray, key: ByteArray, nonce: ByteArray, aad: ByteArray): ByteArray {
            if (sealed.size < 16) throw IllegalArgumentException("密文长度无效")
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, nonce))
            cipher.updateAAD(aad)
            return cipher.doFinal(sealed)
        }

        private fun hmacSha256(key: ByteArray, data: ByteArray): ByteArray {
            val mac = Mac.getInstance("HmacSHA256")
            mac.init(SecretKeySpec(key, "HmacSHA256"))
            return mac.doFinal(data)
        }

        private fun hkdfExpand(prk: ByteArray, info: ByteArray, length: Int): ByteArray {
            val mac = Mac.getInstance("HmacSHA256")
            mac.init(SecretKeySpec(prk, "HmacSHA256"))
            val out = java.io.ByteArrayOutputStream()
            var previous = ByteArray(0)
            var counter = 1
            while (out.size() < length) {
                mac.reset()
                mac.update(previous)
                mac.update(info)
                mac.update(counter.toByte())
                previous = mac.doFinal()
                out.write(previous)
                counter += 1
            }
            return out.toByteArray().copyOf(length)
        }

        private fun b64u(data: ByteArray): String = Base64.getUrlEncoder().withoutPadding().encodeToString(data)

        private fun unb64u(text: String): ByteArray {
            val padded = text + "=".repeat((4 - text.length % 4) % 4)
            return Base64.getUrlDecoder().decode(padded)
        }
    }
}
