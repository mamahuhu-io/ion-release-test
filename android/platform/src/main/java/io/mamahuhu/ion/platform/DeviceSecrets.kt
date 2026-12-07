package io.mamahuhu.ion.platform

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.AtomicFile
import io.mamahuhu.ion.data.VaultCrypto
import io.mamahuhu.ion.data.hasData
import io.mamahuhu.ion.data.readBounded
import java.io.File
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import org.json.JSONObject

/** Device-only encrypted credentials. Android backup is disabled for this app. */
class DeviceSecrets(context: Context) {
    private val file = AtomicFile(File(context.filesDir, "device-secrets-v1.json"))
    private val alias = context.packageName + ".credentials-v1"

    private fun key(): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        return (store.getKey(alias, null) as? SecretKey)
            ?: KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
                .apply {
                    init(
                        KeyGenParameterSpec.Builder(
                                alias,
                                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
                            )
                            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                            .build()
                    )
                }
                .generateKey()
    }

    private fun load() =
        if (file.hasData()) JSONObject(file.readBounded(32 * 1024 * 1024).toString(Charsets.UTF_8))
        else JSONObject()

    @Synchronized
    fun read(account: String): String? {
        val encoded = load().optString(account).takeIf { it.isNotEmpty() } ?: return null
        val bytes = VaultCrypto.decode(encoded)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(
            Cipher.DECRYPT_MODE,
            key(),
            javax.crypto.spec.GCMParameterSpec(128, bytes.copyOfRange(0, 12)),
        )
        cipher.updateAAD(account.toByteArray())
        return cipher.doFinal(bytes, 12, bytes.size - 12).toString(Charsets.UTF_8)
    }

    @Synchronized
    fun write(account: String, secret: String?) = transaction(mapOf(account to secret)) {}

    /** Stage one encrypted document; restore it if the associated metadata commit fails. */
    @Synchronized
    fun <T> transaction(changes: Map<String, String?>, commit: () -> T): T {
        val original = load()
        val document = JSONObject(original.toString())
        for ((account, secret) in changes) {
            if (secret.isNullOrEmpty()) document.remove(account)
            else {
                val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                cipher.init(Cipher.ENCRYPT_MODE, key())
                cipher.updateAAD(account.toByteArray())
                document.put(
                    account,
                    VaultCrypto.encode(cipher.iv + cipher.doFinal(secret.toByteArray())),
                )
            }
        }
        fun persist(value: JSONObject) {
            val bytes = value.toString().toByteArray()
            require(bytes.size <= 32 * 1024 * 1024) { "本机安全存储已满" }
            io.mamahuhu.ion.data.HostRepository.atomic(file, bytes)
        }
        persist(document)
        try {
            return commit()
        } catch (failure: Throwable) {
            try {
                persist(original)
            } catch (rollback: Exception) {
                throw IllegalStateException("保存未完成且安全存储回滚失败，请重新检查本机凭据", rollback).also {
                    it.addSuppressed(failure)
                }
            }
            throw failure
        }
    }
}
