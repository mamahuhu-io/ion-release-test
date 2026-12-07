package io.mamahuhu.ion.platform

import android.content.Context
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.AtomicFile
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricPrompt
import androidx.fragment.app.FragmentActivity
import io.mamahuhu.ion.data.VaultCrypto
import io.mamahuhu.ion.data.hasData
import io.mamahuhu.ion.data.readBounded
import java.io.File
import java.security.KeyStore
import java.util.concurrent.Executor
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import org.json.JSONObject

class BiometricVault(private val context: Context) {
    private val file = AtomicFile(File(context.filesDir, "vault-device-unlock-v1.json"))
    private val alias = context.packageName + ".vault-unlock-v1"
    val enrolled
        get() = file.hasData()

    private val authenticators
        get() =
            if (Build.VERSION.SDK_INT >= 30)
                BiometricManager.Authenticators.BIOMETRIC_STRONG or
                    BiometricManager.Authenticators.DEVICE_CREDENTIAL
            else BiometricManager.Authenticators.BIOMETRIC_STRONG

    val available
        get() =
            BiometricManager.from(context).canAuthenticate(authenticators) ==
                BiometricManager.BIOMETRIC_SUCCESS

    private fun key(create: Boolean): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getKey(alias, null) as? SecretKey)?.let {
            return it
        }
        check(create) { "本机解锁密钥不可用，请使用保险库密码" }
        val spec =
            KeyGenParameterSpec.Builder(
                    alias,
                    KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
                )
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setUserAuthenticationRequired(true)
        if (Build.VERSION.SDK_INT >= 30)
            spec.setUserAuthenticationParameters(
                0,
                KeyProperties.AUTH_BIOMETRIC_STRONG or KeyProperties.AUTH_DEVICE_CREDENTIAL,
            )
        else spec.setUserAuthenticationValidityDurationSeconds(-1)
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
            .apply { init(spec.build()) }
            .generateKey()
    }

    fun disable() {
        file.delete()
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        store.deleteEntry(alias)
    }

    fun enroll(
        activity: FragmentActivity,
        id: String,
        raw: ByteArray,
        completion: (Result<Unit>) -> Unit,
    ) {
        val secret = raw.copyOf()
        runCatching {
                val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                cipher.init(Cipher.ENCRYPT_MODE, key(true))
                cipher.updateAAD(id.toByteArray())
                authenticate(activity, cipher, "启用系统解锁") { result ->
                    completion(
                        result.mapCatching { authorized ->
                            val wrapped = authorized.doFinal(secret)
                            val value =
                                JSONObject()
                                    .put("id", id)
                                    .put("wrapped", VaultCrypto.encode(authorized.iv + wrapped))
                                    .toString()
                                    .toByteArray()
                            io.mamahuhu.ion.data.HostRepository.atomic(file, value)
                        }
                    )
                    secret.fill(0)
                }
            }
            .onFailure {
                secret.fill(0)
                completion(Result.failure(it))
            }
    }

    fun unlock(activity: FragmentActivity, id: String, completion: (Result<ByteArray>) -> Unit) {
        runCatching {
                val value = JSONObject(file.readBounded(32 * 1024 * 1024).toString(Charsets.UTF_8))
                check(value.getString("id") == id) { "保险库已更换，请先使用库密码" }
                val wrapped = VaultCrypto.decode(value.getString("wrapped"))
                val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                cipher.init(
                    Cipher.DECRYPT_MODE,
                    key(false),
                    GCMParameterSpec(128, wrapped.copyOfRange(0, 12)),
                )
                cipher.updateAAD(id.toByteArray())
                authenticate(activity, cipher, "解锁 SSH 保险库") { result ->
                    completion(result.mapCatching { it.doFinal(wrapped, 12, wrapped.size - 12) })
                }
            }
            .onFailure { completion(Result.failure(it)) }
    }

    private fun authenticate(
        activity: FragmentActivity,
        cipher: Cipher,
        title: String,
        done: (Result<Cipher>) -> Unit,
    ) {
        val prompt =
            BiometricPrompt(
                activity,
                Executor { activity.runOnUiThread(it) },
                object : BiometricPrompt.AuthenticationCallback() {
                    override fun onAuthenticationSucceeded(
                        result: BiometricPrompt.AuthenticationResult
                    ) {
                        done(runCatching { checkNotNull(result.cryptoObject?.cipher) })
                    }

                    override fun onAuthenticationError(code: Int, message: CharSequence) {
                        done(Result.failure(IllegalStateException("系统解锁已取消或不可用，可使用保险库密码")))
                    }
                },
            )
        val info =
            BiometricPrompt.PromptInfo.Builder()
                .setTitle(title)
                .setAllowedAuthenticators(authenticators)
        if (Build.VERSION.SDK_INT < 30) info.setNegativeButtonText("使用保险库密码")
        prompt.authenticate(info.build(), BiometricPrompt.CryptoObject(cipher))
    }
}
