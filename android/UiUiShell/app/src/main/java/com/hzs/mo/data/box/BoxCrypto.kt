package com.hzs.mo.data.box

import android.content.Context
import java.util.Base64
import org.json.JSONObject
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/**
 * WeBox WBXJS1 加密脚本容器解码（对齐 MOM 0.12.1 MOMBox/BOXModels.swift 的 BOXDecryptor）：
 *  - 去掉 BOM 与首尾空白后，前缀不区分大小写 `WBXJS` + 第 6 位数字 + `.`；
 *  - 正文去掉空白后做严格 Base64URL 解码；
 *  - 原始字节：keyID(1) + nonce(12) + ciphertext + tag(16)，AAD = "WBXJS1." + keyID；
 *  - AES-256-GCM 解密，明文 UTF-8 且不超过 3 MB；
 *  - key 表来自 assets/box_runtime/webox-script-keys.json（与 iOS 资源一致）。
 */
object BoxCrypto {
    private const val MAX_TEXT_BYTES = 3 * 1024 * 1024
    private const val MIN_CONTAINER_BYTES = 30
    private const val MAX_CONTAINER_BYTES = 2_097_182

    fun encryptedVersion(source: String): String? {
        val trimmed = source.trim { it == '\uFEFF' || it.isWhitespace() }
        if (trimmed.length < 6) return null
        val head = trimmed.substring(0, 5).uppercase()
        if (head != "WBXJS") return null
        val digit = trimmed[5]
        if (digit !in '0'..'9') return null
        return digit.toString()
    }

    fun isEncryptedScript(source: String): Boolean = encryptedVersion(source) != null

    fun keyTable(context: Context): Map<String, String> = runCatching {
        val text = context.applicationContext.assets
            .open("box_runtime/webox-script-keys.json")
            .bufferedReader(Charsets.UTF_8)
            .use { it.readText() }
        val root = JSONObject(text)
        val out = LinkedHashMap<String, String>()
        for (key in root.keys()) out[key] = root.optString(key)
        out
    }.getOrDefault(emptyMap())

    fun decryptScriptSource(source: String, keys: Map<String, String>): String {
        val trimmed = source.trim { it == '\uFEFF' || it.isWhitespace() }
        if (trimmed.length < 7) throw IllegalArgumentException("不是 WeBox 加密脚本容器")
        if (trimmed.substring(0, 5).uppercase() != "WBXJS" || trimmed[5] !in '0'..'9' || trimmed[6] != '.') {
            throw IllegalArgumentException("不是 WeBox 加密脚本容器")
        }
        val version = trimmed[5].toString()
        if (version != "1") throw IllegalArgumentException("此 WeBox 版本不支持 WBXJS$version 加密脚本")
        val container = trimmed.substring(7).filterNot { it.isWhitespace() }
        if (container.isEmpty() || !container.all { it.isLetterOrDigit() || it == '-' || it == '_' } || !container.all { it.code < 128 }) {
            throw IllegalArgumentException("Base64URL 结构无效")
        }
        val raw = decodeBase64Url(container) ?: throw IllegalArgumentException("Base64URL 结构无效")
        if (raw.size < MIN_CONTAINER_BYTES || raw.size >= MAX_CONTAINER_BYTES) {
            throw IllegalArgumentException("容器长度不在 30 B–2 MB 范围内")
        }
        val keyId = raw[0].toInt() and 0xff
        val keyBase64 = keys[keyId.toString()] ?: throw IllegalArgumentException("不支持的密钥编号或密钥无效")
        val keyData = runCatching { Base64.getDecoder().decode(keyBase64.trim()) }.getOrNull()
            ?: throw IllegalArgumentException("不支持的密钥编号或密钥无效")
        if (keyData.size != 32) throw IllegalArgumentException("不支持的密钥编号或密钥无效")
        val nonce = raw.copyOfRange(1, 13)
        val tag = raw.copyOfRange(raw.size - 16, raw.size)
        val cipher = raw.copyOfRange(13, raw.size - 16)
        if (cipher.isEmpty() || cipher.size > MAX_TEXT_BYTES) throw IllegalArgumentException("密文长度不在有效范围内")
        val aad = "WBXJS1.".toByteArray(Charsets.UTF_8) + byteArrayOf((keyId and 0xff).toByte())
        val plain = try {
            val cipherImpl = Cipher.getInstance("AES/GCM/NoPadding")
            cipherImpl.init(Cipher.DECRYPT_MODE, SecretKeySpec(keyData, "AES"), GCMParameterSpec(128, nonce))
            cipherImpl.updateAAD(aad)
            cipherImpl.doFinal(cipher + tag)
        } catch (_: Exception) {
            throw IllegalArgumentException("GCM 认证失败：密文损坏或密钥不匹配")
        }
        if (plain.isEmpty() || plain.size > MAX_TEXT_BYTES) throw IllegalArgumentException("明文长度不在有效范围内")
        return try {
            String(plain, Charsets.UTF_8)
        } catch (_: Exception) {
            throw IllegalArgumentException("明文不是合法 UTF-8")
        }
    }

    private fun decodeBase64Url(text: String): ByteArray? {
        var standard = text.replace('-', '+').replace('_', '/')
        val remainder = standard.length % 4
        standard = when (remainder) {
            0 -> standard
            2 -> "$standard=="
            3 -> "$standard="
            else -> return null
        }
        return runCatching { Base64.getDecoder().decode(standard) }.getOrNull()
    }
}