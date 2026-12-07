package io.mamahuhu.ion.data

import java.security.SecureRandom
import java.util.Base64
import java.util.UUID
import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec
import org.json.JSONObject

/** Exact Ion v1 bytes: raw UTF-8 passwords and nonce+ciphertext+tag. */
object VaultCrypto {
    private val random = SecureRandom()

    fun random(size: Int) = ByteArray(size).also(random::nextBytes)

    fun encode(bytes: ByteArray): String = Base64.getEncoder().encodeToString(bytes)

    fun decode(text: String): ByteArray = Base64.getDecoder().decode(text)

    fun derive(password: String, salt: ByteArray, iterations: Int): ByteArray {
        val input = password.toByteArray(Charsets.UTF_8)
        require(
            input.isNotEmpty() &&
                input.size <= 4096 &&
                salt.size == 16 &&
                iterations in 100_000..2_000_000
        ) {
            "保险库格式不受支持"
        }
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(input, "HmacSHA256"))
        input.fill(0)
        var u = mac.doFinal(salt + byteArrayOf(0, 0, 0, 1))
        val result = u.copyOf()
        repeat(iterations - 1) {
            val next = mac.doFinal(u)
            u.fill(0)
            u = next
            for (i in result.indices) result[i] = (result[i].toInt() xor u[i].toInt()).toByte()
        }
        u.fill(0)
        return result
    }

    fun seal(bytes: ByteArray, key: ByteArray, id: String, kind: String): ByteArray {
        val nonce = random(12)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, nonce))
        cipher.updateAAD(aad(id, kind))
        return nonce + cipher.doFinal(bytes)
    }

    fun open(bytes: ByteArray, key: ByteArray, id: String, kind: String): ByteArray {
        require(bytes.size >= 28 && key.size == 32)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(
            Cipher.DECRYPT_MODE,
            SecretKeySpec(key, "AES"),
            GCMParameterSpec(128, bytes.copyOfRange(0, 12)),
        )
        cipher.updateAAD(aad(id, kind))
        return cipher.doFinal(bytes, 12, bytes.size - 12)
    }

    private fun aad(id: String, kind: String) =
        "Ion SSH vault v1:${UUID.fromString(id).toString().uppercase()}:$kind".toByteArray()

    fun validate(envelope: JSONObject) {
        require(
            envelope.get("version") is Int &&
                envelope.getInt("version") == 1 &&
                envelope.get("iterations") is Int &&
                envelope.getInt("iterations") in 100_000..2_000_000
        )
        val id = envelope.getString("id")
        require(UUID.fromString(id).toString().equals(id, ignoreCase = true))
        require(decode(envelope.getString("salt")).size == 16)
        require(
            decode(envelope.getString("passwordWrap")).size == 60 &&
                decode(envelope.getString("recoveryWrap")).size == 60
        )
        require(decode(envelope.getString("ciphertext")).size in 28..32 * 1024 * 1024)
    }

    data class Created(val envelope: JSONObject, val key: ByteArray, val recovery: String)

    fun create(payload: ByteArray, password: String): Created {
        validateNewPassword(password)
        val id = UUID.randomUUID().toString().uppercase()
        val salt = random(16)
        val key = random(32)
        val recovery = random(32)
        val wrapping = derive(password, salt, 600_000)
        val envelope =
            JSONObject()
                .put("version", 1)
                .put("id", id)
                .put("salt", encode(salt))
                .put("iterations", 600_000)
                .put("passwordWrap", encode(seal(key, wrapping, id, "password")))
                .put("recoveryWrap", encode(seal(key, recovery, id, "recovery")))
                .put("ciphertext", encode(seal(payload, key, id, "payload")))
        wrapping.fill(0)
        val material = recovery.joinToString("") { "%02x".format(it.toInt() and 255) }
        recovery.fill(0)
        return Created(envelope, key, material)
    }

    fun unlock(envelope: JSONObject, password: String): ByteArray {
        validate(envelope)
        val wrap =
            derive(password, decode(envelope.getString("salt")), envelope.getInt("iterations"))
        return try {
            open(
                decode(envelope.getString("passwordWrap")),
                wrap,
                envelope.getString("id"),
                "password",
            )
        } finally {
            wrap.fill(0)
        }
    }

    fun recover(envelope: JSONObject, material: String): ByteArray {
        validate(envelope)
        val text = material.trim()
        require(text.matches(Regex("[0-9a-fA-F]{64}"))) { "恢复密钥必须为 64 位十六进制字符" }
        val recovery = ByteArray(32) { text.substring(it * 2, it * 2 + 2).toInt(16).toByte() }
        return try {
            open(
                decode(envelope.getString("recoveryWrap")),
                recovery,
                envelope.getString("id"),
                "recovery",
            )
        } finally {
            recovery.fill(0)
        }
    }

    private fun graphemeCount(value: String): Int {
        val iterator = android.icu.text.BreakIterator.getCharacterInstance(java.util.Locale.ROOT)
        iterator.setText(value)
        iterator.first()
        var count = 0
        while (iterator.next() != android.icu.text.BreakIterator.DONE) count++
        return count
    }

    fun validateNewPassword(password: String) {
        require(graphemeCount(password) >= 12 && password.toByteArray().size <= 4096) {
            "保险库密码至少 12 个字符"
        }
    }
}
