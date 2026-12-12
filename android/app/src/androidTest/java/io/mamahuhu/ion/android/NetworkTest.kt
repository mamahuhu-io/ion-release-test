package io.mamahuhu.ion.android

import android.content.Context
import android.content.ContextWrapper
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import io.mamahuhu.ion.data.*
import io.mamahuhu.ion.platform.*
import java.io.File
import java.security.KeyStore
import java.security.cert.CertificateFactory
import java.util.UUID
import javax.net.ssl.SSLContext
import javax.net.ssl.TrustManagerFactory
import javax.net.ssl.X509TrustManager
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.filterNotNull
import kotlinx.coroutines.flow.first
import org.json.JSONObject
import okhttp3.OkHttpClient
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith

/** Opt-in loopback integration; start test/android/services.py before running. */
@RunWith(AndroidJUnit4::class)
class NetworkTest {
    private fun isolated(): Context {
        val base = ApplicationProvider.getApplicationContext<Context>()
        val id = UUID.randomUUID().toString()
        val folder = File(base.cacheDir, "qa-$id").apply { mkdirs() }
        return object : ContextWrapper(base) {
            override fun getFilesDir() = folder

            override fun getSharedPreferences(name: String, mode: Int) =
                base.getSharedPreferences("qa-$id-$name", mode)
        }
    }

    private fun client(): WebDavClient {
        val assets = InstrumentationRegistry.getInstrumentation().context.assets
        val certificate =
            assets.open("tls-cert.der").use {
                CertificateFactory.getInstance("X.509").generateCertificate(it)
            }
        val store =
            KeyStore.getInstance(KeyStore.getDefaultType()).apply {
                load(null)
                setCertificateEntry("qa", certificate)
            }
        val factory =
            TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm()).apply {
                init(store)
            }
        val manager = factory.trustManagers.single() as X509TrustManager
        val tls = SSLContext.getInstance("TLS").apply { init(null, arrayOf(manager), null) }
        return WebDavClient(
            OkHttpClient.Builder().sslSocketFactory(tls.socketFactory, manager).build()
        )
    }

    @Test
    fun automaticAuthenticationFailureWaitsForManualRetry(): Unit = runBlocking {
        val context = isolated()
        val app = object : IonApplication() { init { attachBaseContext(context) } }
        val requests = java.util.concurrent.atomic.AtomicInteger()
        val network = WebDavClient(OkHttpClient.Builder().addInterceptor { chain ->
            requests.incrementAndGet()
            okhttp3.Response.Builder().request(chain.request()).protocol(okhttp3.Protocol.HTTP_1_1)
                .code(401).message("Synthetic authentication failure")
                .body(okhttp3.ResponseBody.create(null, byteArrayOf())).build()
        }.build())
        lateinit var model: AppModel
        val owner = androidx.lifecycle.ViewModelStore()
        InstrumentationRegistry.getInstrumentation().runOnMainSync {
            model = AppModel(app, network, 100)
            owner.put("pause", model)
        }
        try {
            model.repository.create("automatic-sync-pause-password")
            model.repository.commit(model.repository.snapshot().put("sync", JSONObject().put("enabled", true)))
            model.sync.configure("https://sync.example.test/", "/", "fixture", "test-only-password")
            InstrumentationRegistry.getInstrumentation().runOnMainSync { model.refresh() }
            withTimeout(10_000) { while (requests.get() == 0 || model.busy) delay(20) }
            val first = requests.get()
            delay(500)
            assertEquals(first, requests.get())
            InstrumentationRegistry.getInstrumentation().runOnMainSync { model.synchronize() }
            withTimeout(10_000) { while (requests.get() == first || model.busy) delay(20) }
            assertTrue(requests.get() > first)
        } finally {
            InstrumentationRegistry.getInstrumentation().runOnMainSync { owner.clear() }
        }
    }

    @Test
    fun savedCredentialsConnectAutomaticallyAndClearedVaultCredentialsPrompt(): Unit = runBlocking {
        val context = isolated()
        val app =
            object : IonApplication() {
                init {
                    attachBaseContext(context)
                }
            }
        lateinit var model: AppModel
        val store = androidx.lifecycle.ViewModelStore()
        InstrumentationRegistry.getInstrumentation().runOnMainSync {
            model = AppModel(app, client())
            store.put("automatic", model)
        }
        try {
            val host = Host(hostname = "10.0.2.2", username = "ion-fixture", port = 28222)
            model.repository.create("automatic-connection-password")
            model.repository.save(host, "android-test-only")
            var prompted = false
            InstrumentationRegistry.getInstrumentation().runOnMainSync {
                model.refresh()
                model.requestConnection(host) { prompted = true }
            }
            withTimeout(10_000) { while (model.sessions.isEmpty()) delay(20) }
            val session = model.sessions.single()
            withTimeout(20_000) { session.trust.filterNotNull().first() }.decision.complete(true)
            withTimeout(20_000) { session.status.first { it == "已连接" } }
            assertFalse(prompted)
            InstrumentationRegistry.getInstrumentation().runOnMainSync {
                model.reconnect(session, true) { prompted = true }
            }
            withTimeout(10_000) { while (!prompted || model.busy) delay(20) }
            assertTrue(model.sessions.isEmpty())
            model.repository.save(host, "")
            model.secrets.write(host.credentialAccount, "stale-device-password")
            prompted = false
            InstrumentationRegistry.getInstrumentation().runOnMainSync {
                model.requestConnection(host) { prompted = true }
            }
            withTimeout(10_000) { while (!prompted || model.busy) delay(20) }
            assertTrue(model.sessions.isEmpty())
        } finally {
            InstrumentationRegistry.getInstrumentation().runOnMainSync { store.clear() }
        }
    }

    @Test
    fun foregroundPollReceivesRemoteEditsAndDoesNotResetIdleLock(): Unit = runBlocking {
        val base = ApplicationProvider.getApplicationContext<Context>()
        val id = UUID.randomUUID().toString()
        val folder = File(base.cacheDir, "poll-$id").apply { mkdirs() }
        class TestApplication : IonApplication() {
            fun attach() {
                attachBaseContext(base)
            }

            override fun getFilesDir() = folder

            override fun getSharedPreferences(name: String, mode: Int) =
                base.getSharedPreferences("poll-$id-$name", mode)
        }
        val app = TestApplication().apply { attach() }
        var time = 0L
        lateinit var model: AppModel
        val store = androidx.lifecycle.ViewModelStore()
        InstrumentationRegistry.getInstrumentation().runOnMainSync {
            model = AppModel(app, client(), 200) { time }
            store.put("poll", model)
        }
        try {
            val host = Host(hostname = "poll.test", username = "deploy", name = "before")
            model.repository.save(host)
            model.repository.create("polling-test-password")
            val endpoint = "https://10.0.2.2:28443/poll-${UUID.randomUUID()}/"
            model.sync.configure(endpoint, "/", "fixture", "synthetic-password")
            InstrumentationRegistry.getInstrumentation().runOnMainSync {
                model.refresh()
                model.synchronize()
            }
            withTimeout(20_000) { while (model.busy || !model.syncEnabled) delay(30) }
            val remoteContext = isolated()
            val remote = HostRepository(remoteContext)
            val sync = VaultSync(remoteContext, remote, DeviceSecrets(remoteContext), client())
            sync.configure(endpoint, "/", "fixture", "synthetic-password")
            sync.confirmJoin(sync.previewJoin("polling-test-password"))
            remote.save(remote.hosts().single().copy(name = "remote edit arrived"))
            sync.synchronize()
            withTimeout(20_000) {
                while (model.hosts.single().name != "remote edit arrived") delay(30)
            }
            time = 301_000
            withTimeout(5_000) { while (model.repository.unlocked) delay(30) }
            assertFalse(model.unlocked)
        } finally {
            InstrumentationRegistry.getInstrumentation().runOnMainSync { store.clear() }
        }
    }

    @Test
    fun failedTargetTestPreservesWorkingConfigurationAndPassword(): Unit = runBlocking {
        val context = isolated()
        val sync = VaultSync(context, HostRepository(context), DeviceSecrets(context), client())
        val endpoint = "https://10.0.2.2:28443/config-${UUID.randomUUID()}/"
        sync.configureAndProbe(endpoint, "/", "fixture", "synthetic-password")
        val original = sync.target().toString()
        try {
            sync.configureAndProbe(endpoint, "/", "fixture", "wrong-password")
            fail("must reject wrong credentials")
        } catch (_: WebDavClient.Failure) {}
        assertEquals(original, sync.target().toString())
        sync.probe()
        try {
            sync.configureAndProbe(
                "https://10.0.2.2:28443/forbidden/",
                "/",
                "fixture",
                "synthetic-password",
            )
            fail("must reject forbidden target")
        } catch (_: WebDavClient.Failure) {}
        assertEquals(original, sync.target().toString())
        sync.probe()
    }

    @Test
    fun recoveryKeyCanJoinRemoteVaultAndPreviewExpires(): Unit = runBlocking {
        val c1 = isolated()
        val c2 = isolated()
        val first = HostRepository(c1)
        val second = HostRepository(c2)
        first.save(Host(hostname = "remote-recovery.test", username = "deploy"))
        val key = first.create("remote-recovery-password")
        val one = VaultSync(c1, first, DeviceSecrets(c1), client())
        val two = VaultSync(c2, second, DeviceSecrets(c2), client())
        val endpoint = "https://10.0.2.2:28443/recovery-${UUID.randomUUID()}/"
        one.configure(endpoint, "/", "fixture", "synthetic-password")
        two.configure(endpoint, "/", "fixture", "synthetic-password")
        one.synchronize()
        val expired = two.previewJoin(key, recovery = true).copy(expiresAt = 0)
        try {
            two.confirmJoin(expired)
            fail("expired preview accepted")
        } catch (_: IllegalStateException) {}
        assertFalse(second.exists)
        two.confirmJoin(two.previewJoin(key, recovery = true))
        assertEquals("remote-recovery.test", second.hosts().single().hostname)
    }

    @Test
    fun optimizedProviderSupportsNegotiatedAlgorithms() {
        SshSession(isolated(), Host(hostname = "example.test", username = "deploy")).close()
        for (algorithm in listOf("AES/CTR/NoPadding", "AES/GCM/NoPadding")) javax.crypto.Cipher
            .getInstance(algorithm, "BC")
        for (algorithm in listOf("HmacSHA256", "HmacSHA512", "HmacSHA1")) javax.crypto.Mac
            .getInstance(algorithm, "BC")
        javax.crypto.KeyAgreement.getInstance("X25519", "BC")
        java.security.KeyFactory.getInstance("RSA", "BC")
        java.security.Signature.getInstance("SHA512withRSA", "BC")
        java.security.KeyStore.getInstance("BKS")
    }

    private suspend fun ssh(
        privateKey: Boolean,
        keyAsset: String = "ssh-test-key.pem",
        passphrase: String = "",
    ) {
        val context = isolated()
        val host =
            Host(
                hostname = "10.0.2.2",
                username = "ion-fixture",
                port = 28222,
                authentication = if (privateKey) "privateKey" else "password",
            )
        SshSession(context, host).use { session ->
            val key =
                if (privateKey)
                    InstrumentationRegistry.getInstrumentation().context.assets.open(keyAsset).use {
                        it.readBytes().toString(Charsets.UTF_8)
                    }
                else null
            session.connect("android-test-only", key, passphrase)
            val trust =
                try {
                    withTimeout(20_000) { session.trust.filterNotNull().first() }
                } catch (timeout: TimeoutCancellationException) {
                    throw AssertionError(
                        "SSH state=${session.status.value}; failure=${session.failureType}",
                        timeout,
                    )
                }
            assertTrue(trust.fingerprint.startsWith("SHA256:"))
            trust.decision.complete(true)
            withTimeout(20_000) { session.status.first { it == "已连接" } }
            withTimeout(10_000) {
                while (!session.terminal.text().contains("ION_ANDROID_SSH_READY")) delay(30)
            }
            assertTrue(session.terminal.text().contains("中文终端测试"))
            session.send("round-trip-test\r".toByteArray())
            withTimeout(10_000) {
                while (!session.terminal.text().contains("round-trip-test")) delay(30)
            }
            session.resize(60, 20)
        }
    }

    @Test fun passwordSshWithFingerprintAndRealOutput() = runBlocking { ssh(false) }

    @Test fun privateKeySshWithFingerprintAndRealOutput() = runBlocking { ssh(true) }

    @Test
    fun encryptedEd25519KeySsh(): Unit = runBlocking {
        ssh(true, "ssh-test-ed25519.pem", "key-fixture-passphrase")
    }

    @Test
    fun encryptedEcdsaKeySsh(): Unit = runBlocking {
        ssh(true, "ssh-test-ecdsa.pem", "key-fixture-passphrase")
    }

    @Test
    fun concurrentTrustChangeIsNotOverwritten(): Unit = runBlocking {
        val context = isolated()
        val host = Host(hostname = "10.0.2.2", username = "ion-fixture", port = 28222)
        SshSession(context, host).use { session ->
            session.connect("android-test-only", null)
            val request = withTimeout(20_000) { session.trust.filterNotNull().first() }
            val competing = "SHA256:concurrently-changed-fingerprint"
            context
                .getSharedPreferences("ssh-host-keys-v1", 0)
                .edit()
                .putString(host.endpoint, competing)
                .commit()
            request.decision.complete(true)
            withTimeout(10_000) { session.alive.first { !it } }
            assertNotEquals("已连接", session.status.value)
            assertEquals(
                competing,
                context.getSharedPreferences("ssh-host-keys-v1", 0).getString(host.endpoint, null),
            )
        }
    }

    @Test
    fun changedHostKeyCannotBeAcceptedAsFirstUse(): Unit = runBlocking {
        val context = isolated()
        val host = Host(hostname = "10.0.2.2", username = "ion-fixture", port = 28222)
        val old = "SHA256:synthetic-outdated-fingerprint"
        context
            .getSharedPreferences("ssh-host-keys-v1", 0)
            .edit()
            .putString(host.endpoint, old)
            .commit()
        SshSession(context, host).use { session ->
            session.connect("android-test-only", null)
            val request = withTimeout(20_000) { session.trust.filterNotNull().first() }
            assertEquals(old, request.previous)
            request.decision.complete(true)
            withTimeout(10_000) { session.alive.first { !it } }
            assertNotEquals("已连接", session.status.value)
            assertEquals(
                old,
                context.getSharedPreferences("ssh-host-keys-v1", 0).getString(host.endpoint, null),
            )
        }
    }

    @Test
    fun productionDavRejectsTheFixtureSelfSignedCertificate(): Unit = runBlocking {
        val context = isolated()
        val sync = VaultSync(context, HostRepository(context), DeviceSecrets(context))
        sync.configure(
            "https://10.0.2.2:28443/untrusted-test/",
            "/",
            "fixture",
            "synthetic-password",
        )
        var rejected = false
        try {
            sync.probe()
        } catch (_: WebDavClient.Failure) {
            rejected = true
        }
        assertTrue(rejected)
    }

    @Test
    fun encryptedDavRoundTripAndConcurrentConflict() = runBlocking {
        val c1 = isolated()
        val c2 = isolated()
        val first = HostRepository(c1)
        val second = HostRepository(c2)
        val host =
            Host(name = "Android DAV fixture", hostname = "example.test", username = "deploy")
        first.save(host)
        first.create("android-network-test-password")
        val one = VaultSync(c1, first, DeviceSecrets(c1), client())
        val two = VaultSync(c2, second, DeviceSecrets(c2), client())
        val directory = "/android-${UUID.randomUUID()}/"
        // Fixture creates its root on any authenticated request.
        one.configure("https://10.0.2.2:28443$directory", "/", "fixture", "synthetic-password")
        two.configure("https://10.0.2.2:28443$directory", "/", "fixture", "synthetic-password")
        one.probe()
        one.synchronize()
        val preview = two.previewJoin("android-network-test-password")
        assertEquals(1, preview.count)
        two.confirmJoin(preview)
        two.synchronize()
        assertEquals(host.id, second.hosts().single().id)
        first.save(first.hosts().single().copy(name = "first edit"))
        second.save(second.hosts().single().copy(name = "second edit"))
        one.synchronize()
        var conflict: VaultSync.Conflicts? = null
        try {
            two.synchronize()
        } catch (e: VaultSync.Conflicts) {
            conflict = e
        }
        assertNotNull(conflict)
        two.synchronize(checkNotNull(conflict).ids.associateWith { true })
        one.synchronize()
        assertEquals("second edit", first.hosts().single().name)
    }

    @Test
    fun simultaneousPasswordChangesRequireReview(): Unit = runBlocking {
        val c1 = isolated()
        val c2 = isolated()
        val first = HostRepository(c1)
        val second = HostRepository(c2)
        first.create("original-network-password")
        val one = VaultSync(c1, first, DeviceSecrets(c1), client())
        val two = VaultSync(c2, second, DeviceSecrets(c2), client())
        val endpoint = "https://10.0.2.2:28443/android-${UUID.randomUUID()}/"
        one.configure(endpoint, "/", "fixture", "synthetic-password")
        two.configure(endpoint, "/", "fixture", "synthetic-password")
        one.synchronize()
        two.confirmJoin(two.previewJoin("original-network-password"))
        two.synchronize()
        first.changePassword("first-new-network-password")
        second.changePassword("second-new-network-password")
        one.synchronize()
        var conflicted = false
        try {
            two.synchronize()
        } catch (e: VaultSync.PasswordConflict) {
            conflicted = true
        }
        assertTrue(conflicted)
        two.synchronize(keepLocalHeader = false)
        second.lock()
        second.unlock("first-new-network-password")
        assertThrows(Exception::class.java) { second.unlock("second-new-network-password") }
    }
}
