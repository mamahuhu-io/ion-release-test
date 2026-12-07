package io.mamahuhu.ion.platform

import io.mamahuhu.ion.data.VaultCrypto
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.security.Security
import net.schmizz.sshj.SSHClient
import net.schmizz.sshj.common.SecurityUtils
import org.bouncycastle.jce.provider.BouncyCastleProvider

object SshCrypto {
    @Synchronized
    fun ensureProvider() {
        if (Security.getProvider("BC")?.javaClass != BouncyCastleProvider::class.java) {
            Security.removeProvider("BC")
            Security.addProvider(BouncyCastleProvider())
        }
        SecurityUtils.setRegisterBouncyCastle(false)
        SecurityUtils.setSecurityProvider("BC")
    }
}

/** Bounded import inspection. Private material and passphrases never appear in diagnostics. */
object PrivateKeyInspector {
    const val MAXIMUM_BYTES = 128 * 1024

    data class Info(val encrypted: Boolean, val algorithm: String)

    fun inspect(text: String, passphrase: String = ""): Info {
        require(text.toByteArray().size in 1..MAXIMUM_BYTES) { "私钥文件不能超过 128 KB" }
        val lines = text.trim().lines().map { it.trim() }
        val begin = lines.first()
        require(begin.startsWith("-----BEGIN ") && begin.endsWith("PRIVATE KEY-----")) {
            "无效或损坏的私钥文件"
        }
        require(lines.last() == begin.replace("BEGIN", "END")) { "无效或损坏的私钥文件" }
        val info =
            if (begin == "-----BEGIN OPENSSH PRIVATE KEY-----") {
                val bytes =
                    runCatching { VaultCrypto.decode(lines.drop(1).dropLast(1).joinToString("")) }
                        .getOrElse { throw IllegalArgumentException("无效或损坏的 OpenSSH 私钥") }
                val magic = "openssh-key-v1\u0000".toByteArray()
                require(
                    bytes.size >= magic.size &&
                        bytes.copyOfRange(0, magic.size).contentEquals(magic)
                ) {
                    "无效或损坏的 OpenSSH 私钥"
                }
                val input =
                    ByteBuffer.wrap(bytes, magic.size, bytes.size - magic.size)
                        .order(ByteOrder.BIG_ENDIAN)
                fun field(from: ByteBuffer = input): ByteArray {
                    require(from.remaining() >= 4) { "无效或损坏的 OpenSSH 私钥" }
                    val size = from.int
                    require(size >= 0 && size <= from.remaining()) { "无效或损坏的 OpenSSH 私钥" }
                    return ByteArray(size).also(from::get)
                }
                val cipher = field().toString(Charsets.UTF_8)
                val kdf = field().toString(Charsets.UTF_8)
                val options = field()
                require(input.remaining() >= 4 && input.int == 1) { "仅支持包含一个密钥的 OpenSSH 文件" }
                val public = ByteBuffer.wrap(field()).order(ByteOrder.BIG_ENDIAN)
                val algorithm = field(public).toString(Charsets.UTF_8)
                require(
                    algorithm in
                        setOf(
                            "ssh-ed25519",
                            "ssh-rsa",
                            "ecdsa-sha2-nistp256",
                            "ecdsa-sha2-nistp384",
                            "ecdsa-sha2-nistp521",
                        )
                ) {
                    "此私钥算法暂不支持"
                }
                require(field().size >= 8 && !input.hasRemaining()) { "无效或损坏的 OpenSSH 私钥" }
                if (cipher == "none") require(kdf == "none" && options.isEmpty()) { "私钥加密参数无效" }
                else {
                    require(cipher in setOf("aes128-ctr", "aes256-ctr") && kdf == "bcrypt") {
                        "请使用 OpenSSH AES-CTR 加密私钥"
                    }
                    val params = ByteBuffer.wrap(options).order(ByteOrder.BIG_ENDIAN)
                    require(
                        field(params).size in 1..1024 &&
                            params.remaining() == 4 &&
                            params.int in 1..1024
                    ) {
                        "私钥加密参数超出支持范围"
                    }
                }
                Info(cipher != "none", algorithm)
            } else {
                require(
                    begin in
                        setOf(
                            "-----BEGIN RSA PRIVATE KEY-----",
                            "-----BEGIN EC PRIVATE KEY-----",
                            "-----BEGIN PRIVATE KEY-----",
                            "-----BEGIN ENCRYPTED PRIVATE KEY-----",
                        )
                ) {
                    "此私钥格式暂不支持"
                }
                val payload =
                    lines
                        .drop(1)
                        .dropLast(1)
                        .filter { it.isNotBlank() && !it.contains(':') }
                        .joinToString("")
                require(
                    runCatching { VaultCrypto.decode(payload).size >= 16 }.getOrDefault(false)
                ) {
                    "无效或损坏的 PEM 私钥"
                }
                Info(begin.contains("ENCRYPTED") || lines.any { it.contains("4,ENCRYPTED") }, "PEM")
            }
        if (!info.encrypted || passphrase.isNotEmpty()) {
            SshCrypto.ensureProvider()
            try {
                SSHClient().use { client ->
                    val provider =
                        client.loadKeys(
                            text,
                            null,
                            net.schmizz.sshj.userauth.password.PasswordUtils.createOneOff(
                                passphrase.toCharArray()
                            ),
                        )
                    provider.getPrivate()
                    provider.getPublic()
                }
            } catch (_: Exception) {
                throw IllegalArgumentException("私钥无法解析，请检查文件或口令")
            }
        }
        return info
    }
}
