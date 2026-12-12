package io.mamahuhu.ion.android

import android.content.Context
import android.content.ContextWrapper
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import io.mamahuhu.ion.data.*
import io.mamahuhu.ion.terminal.*
import java.io.File
import java.util.UUID
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class AndroidCoreTest {
    private fun isolated(): Context {
        val base = ApplicationProvider.getApplicationContext<Context>()
        val folder = File(base.cacheDir, "qa-" + UUID.randomUUID()).apply { mkdirs() }
        return object : ContextWrapper(base) {
            override fun getFilesDir() = folder
        }
    }

    @Test
    fun restoringBackupDisablesSyncDurablyAndRetainsBackupBytes() {
        val source = HostRepository(isolated())
        source.create("restore-sync-test-password")
        source.commit(source.snapshot().put("sync", JSONObject().put("enabled", true)))
        val backup = source.exportBackup()
        val context = isolated()
        val restored = HostRepository(context)
        restored.restoreBackup(backup, "restore-sync-test-password")
        assertFalse(restored.snapshot().getJSONObject("sync").getBoolean("enabled"))
        restored.lock()
        val reopened = HostRepository(context)
        reopened.unlock("restore-sync-test-password")
        assertFalse(reopened.snapshot().getJSONObject("sync").getBoolean("enabled"))
        assertArrayEquals(backup, source.exportBackup())
    }

    @Test
    fun screenModifiersWorkForKeyEventsAndAreConsumedOnce() {
        InstrumentationRegistry.getInstrumentation().runOnMainSync {
            val terminal = TerminalBuffer()
            try {
                val sent = mutableListOf<String>()
                val view = TerminalView(ApplicationProvider.getApplicationContext())
                view.buffer = terminal
                view.send = { sent.add(it.toString(Charsets.UTF_8)) }
                view.controlModifier = true
                view.onKeyDown(android.view.KeyEvent.KEYCODE_C, android.view.KeyEvent(0, android.view.KeyEvent.KEYCODE_C))
                assertEquals("\u0003", sent.last())
                assertFalse(view.controlModifier)
                view.altModifier = true
                view.onKeyDown(android.view.KeyEvent.KEYCODE_DPAD_UP, android.view.KeyEvent(0, android.view.KeyEvent.KEYCODE_DPAD_UP))
                assertFalse(view.altModifier)
                view.onKeyDown(android.view.KeyEvent.KEYCODE_A, android.view.KeyEvent(0, android.view.KeyEvent.KEYCODE_A))
                assertEquals("a", sent.last())
                view.onKeyDown(android.view.KeyEvent.KEYCODE_FORWARD_DEL, android.view.KeyEvent(0, android.view.KeyEvent.KEYCODE_FORWARD_DEL))
                assertEquals("\u001b[3~", sent.last())
            } finally { terminal.close() }
        }
    }

    @Test
    fun delayedConnectionCannotOverwriteEditsOrResurrectDeletedHosts() {
        val repo = HostRepository(isolated())
        val host = Host(hostname = "before.test", username = "deploy")
        repo.save(host)
        val edited = host.copy(name = "New name", hostname = "after.test")
        repo.save(edited)
        repo.markConnected(host)
        assertEquals("after.test", repo.hosts().single().hostname)
        repo.markConnected(edited, 1234)
        assertEquals("New name", repo.hosts().single().name)
        assertEquals(1234L, repo.hosts().single().lastConnected)
        repo.delete(host.id)
        repo.markConnected(host)
        assertTrue(repo.hosts().isEmpty())
    }

    @Test
    fun credentialFailureRollsBackSecretsAndAliasEditsKeepOneProfile() {
        val context = isolated()
        val repo = HostRepository(context)
        val secrets = io.mamahuhu.ion.platform.DeviceSecrets(context)
        val store = io.mamahuhu.ion.platform.HostCredentials(repo, secrets)
        val host = Host(hostname = "atomic.test", username = "deploy")
        store.save(host, "original", null, null, true)
        assertThrows(Exception::class.java) {
            store.save(host, "bad\ncredential", null, null, true)
        }
        assertEquals("original", secrets.read(host.credentialAccount))
        val other = Host(hostname = "other.test", username = "deploy")
        repo.save(other)
        assertThrows(Exception::class.java) {
            store.save(host.copy(alias = other.alias), "must-rollback", null, null, true)
        }
        assertEquals("original", secrets.read(host.credentialAccount))
        assertEquals(host.alias, repo.hosts().first { it.id == host.id }.alias)
        val renamed = host.copy(alias = "renamed-atomic")
        store.save(renamed, null, null, null, true)
        assertEquals(2, repo.snapshot().getJSONArray("hosts").length())
        assertEquals("original", secrets.read(renamed.credentialAccount))
        val changed = renamed.copy(hostname = "changed.test")
        store.save(changed, null, null, null, true)
        assertNull(secrets.read(host.credentialAccount))
        assertNull(secrets.read(changed.credentialAccount))
    }

    @Test
    fun recoveryAcknowledgementSurvivesRestart() {
        val context = isolated()
        val repo = HostRepository(context)
        repo.create("recovery-ack-password", requireRecoveryConfirmation = true)
        assertTrue(repo.recoveryUnconfirmed)
        repo.lock()
        val reopened = HostRepository(context)
        reopened.unlock("recovery-ack-password")
        assertTrue(reopened.recoveryUnconfirmed)
        reopened.acknowledgeRecovery()
        reopened.lock()
        reopened.unlock("recovery-ack-password")
        assertFalse(reopened.recoveryUnconfirmed)
    }

    @Test
    fun importedKeysAreBoundedAndValidatedBeforeSaving() {
        val assets = InstrumentationRegistry.getInstrumentation().context.assets
        val plain = assets.open("ssh-test-key.pem").use { it.readBytes().toString(Charsets.UTF_8) }
        assertFalse(io.mamahuhu.ion.platform.PrivateKeyInspector.inspect(plain).encrypted)
        val portable = HostRepository(isolated())
        portable.save(
            Host(hostname = "key-backup.test", username = "deploy", authentication = "privateKey")
        )
        assertTrue(
            portable
                .snapshot()
                .getJSONArray("hosts")
                .getJSONObject(0)
                .getBoolean("requiresKeyBinding")
        )
        val encrypted =
            assets.open("ssh-test-ed25519.pem").use { it.readBytes().toString(Charsets.UTF_8) }
        assertTrue(io.mamahuhu.ion.platform.PrivateKeyInspector.inspect(encrypted).encrypted)
        io.mamahuhu.ion.platform.PrivateKeyInspector.inspect(encrypted, "key-fixture-passphrase")
        assertThrows(Exception::class.java) {
            io.mamahuhu.ion.platform.PrivateKeyInspector.inspect(encrypted, "wrong")
        }
        assertThrows(Exception::class.java) {
            io.mamahuhu.ion.platform.PrivateKeyInspector.inspect(
                "-----BEGIN OPENSSH PRIVATE KEY-----\nbroken\n-----END OPENSSH PRIVATE KEY-----"
            )
        }
    }

    @Test
    fun appleVectorUnlocksAndRecovers() {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val vector =
            JSONObject(
                instrumentation.context.assets
                    .open("ssh-vault-v1-vector.json")
                    .use { it.readBytes() }
                    .toString(Charsets.UTF_8)
            )
        val envelope = vector.getJSONObject("envelope")
        val key = VaultCrypto.unlock(envelope, vector.getString("password"))
        assertEquals(
            vector.getString("data_key"),
            key.joinToString("") { "%02x".format(it.toInt() and 255) },
        )
        assertArrayEquals(key, VaultCrypto.recover(envelope, vector.getString("recovery_key")))
        val payload =
            VaultCrypto.open(
                VaultCrypto.decode(envelope.getString("ciphertext")),
                key,
                envelope.getString("id"),
                "payload",
            )
        HostRepository.parse(payload)
        assertThrows(Exception::class.java) { VaultCrypto.unlock(envelope, "wrong-test-password") }
        key.fill(0)
    }

    @Test
    fun repositoryRoundTripAndWrongPasswordPreservesDisk() {
        val context = isolated()
        val repo = HostRepository(context)
        val host = Host(hostname = "example.test", username = "deploy", name = "测试服务器")
        repo.save(host)
        val recovery = repo.create("android-test-only-password-42")
        val before = repo.exportBackup()
        repo.lock()
        assertTrue(repo.hosts().isEmpty())
        assertThrows(Exception::class.java) { repo.unlock("incorrect") }
        assertArrayEquals(before, repo.exportBackup())
        repo.unlock("android-test-only-password-42")
        assertEquals(host.id, repo.hosts().single().id)
        repo.changePassword("new-test-password-42", recovery)
        repo.lock()
        repo.unlock("new-test-password-42")
        assertEquals(host.hostname, repo.hosts().single().hostname)
        val restored = HostRepository(isolated())
        restored.restoreBackup(repo.exportBackup(), "new-test-password-42")
        assertEquals(host.name, restored.hosts().single().name)
    }

    @Test
    fun realVtStateSurvivesResizeAndErasesCorrectly() {
        TerminalBuffer().use { terminal ->
            terminal.feed("hello\r\n中文测试\u001b[31mred\u001b[0m".toByteArray())
            assertTrue(terminal.text().contains("中文测试"))
            assertTrue(terminal.frame().size > 28)
            terminal.resize(40, 10)
            assertTrue(terminal.text().contains("hello"))
            terminal.feed("\u001b[2J\u001b[Hcleared".toByteArray())
            assertTrue(terminal.text().contains("cleared"))
            assertFalse(terminal.text().contains("hello"))
            val response = terminal.feed("\u001b[6n".toByteArray())
            assertTrue(response.toString(Charsets.UTF_8).contains("R"))
        }
    }

    @Test
    fun sharedMergeDetectsConcurrentEdits() {
        val id = "host:" + HostRepository.uuid()
        fun entry(body: String) =
            JSONObject()
                .put("revision", HostRepository.uuid())
                .put("body", VaultCrypto.encode(body.toByteArray()))
        val base = SyncCodec.emptyDocument()
        base.getJSONObject("entries").put(id, entry("base"))
        val local = SyncCodec.emptyDocument()
        local.getJSONObject("entries").put(id, entry("local"))
        val remote = SyncCodec.emptyDocument()
        remote.getJSONObject("entries").put(id, entry("remote"))
        val merged = SyncCodec.merge(base, local, remote, null, emptyMap(), ProductNative::rules)
        assertEquals(listOf(id), merged.conflicts)
        val resolved =
            SyncCodec.merge(base, local, remote, null, mapOf(id to true), ProductNative::rules)
        assertEquals(local.toString(), resolved.document.toString())
    }

    @Test
    fun pasteAndImeDoNotInjectOrDuplicateComposingText() {
        TerminalBuffer().use { terminal ->
            assertThrows(Exception::class.java) { terminal.paste("one\ntwo") }
            terminal.feed("\u001b[?2004h".toByteArray())
            assertEquals(
                "\u001b[200~one\ntwo\u001b[201~",
                terminal.paste("one\ntwo", true).toString(Charsets.UTF_8),
            )
        }
        val sent = mutableListOf<String>()
        InstrumentationRegistry.getInstrumentation().runOnMainSync {
            val view = TerminalView(ApplicationProvider.getApplicationContext())
            view.send = { sent.add(it.toString(Charsets.UTF_8)) }
            val connection = view.onCreateInputConnection(android.view.inputmethod.EditorInfo())
            connection.setComposingText("zhong", 1)
            connection.setComposingText("中文", 1)
            assertTrue(sent.isEmpty())
            connection.commitText("中文", 1)
            connection.finishComposingText()
            assertEquals(listOf("中文"), sent)
            connection.setComposingText("文", 1)
            connection.finishComposingText()
            assertEquals(listOf("中文", "文"), sent)
        }
    }

    @Test
    fun importingInvalidBatchPreservesAllExistingHosts() {
        val repo = HostRepository(isolated())
        val host = Host(hostname = "existing.test", username = "deploy")
        repo.save(host)
        assertThrows(Exception::class.java) {
            repo.importHosts(
                listOf(
                    Host(hostname = "valid.test", username = "deploy"),
                    Host(hostname = "bad host", username = "deploy"),
                )
            )
        }
        assertEquals(listOf(host.id), repo.hosts().map { it.id })
    }

    @Test
    fun interruptedAtomicWriteAndRecoveryRetainOriginalData() {
        val context = isolated()
        val repo = HostRepository(context)
        val original = Host(hostname = "before-recovery.test", username = "deploy")
        repo.save(original)
        repo.create("first-test-password-42")
        val saved = repo.exportBackup()
        val vaultFile = File(context.filesDir, "vault-v1.json")
        assertTrue(vaultFile.renameTo(File(context.filesDir, "vault-v1.json.bak")))
        val reopened = HostRepository(context)
        assertTrue(reopened.exists)
        reopened.unlock("first-test-password-42")
        assertEquals(original.id, reopened.hosts().single().id)
        val other = HostRepository(isolated())
        other.save(Host(hostname = "replacement.test", username = "deploy"))
        other.create("second-test-password-42")
        reopened.restoreBackup(other.exportBackup(), "second-test-password-42")
        val archived = reopened.backups().single()
        assertArrayEquals(saved, reopened.exportArchive(archived.id))
        reopened.save(reopened.hosts().single().copy(name = "later edit"))
        assertArrayEquals(saved, reopened.exportArchive(archived.id))
        val recovered = HostRepository(isolated())
        recovered.restoreBackup(reopened.exportArchive(archived.id), "first-test-password-42")
        assertEquals(original.id, recovered.hosts().single().id)

        val damagedContext = isolated()
        val damaged = "{broken-original-metadata".toByteArray()
        File(damagedContext.filesDir, "hosts-v1.json").writeBytes(damaged)
        val damagedRepo = HostRepository(damagedContext)
        assertNotNull(damagedRepo.loadError)
        damagedRepo.restoreBackup(other.exportBackup(), "second-test-password-42")
        val envelope =
            JSONObject(
                damagedRepo
                    .exportArchive(damagedRepo.backups().single().id)
                    .toString(Charsets.UTF_8)
            )
        val key = VaultCrypto.unlock(envelope, "second-test-password-42")
        try {
            val payload =
                HostRepository.parse(
                    VaultCrypto.open(
                        VaultCrypto.decode(envelope.getString("ciphertext")),
                        key,
                        envelope.getString("id"),
                        "payload",
                    )
                )
            assertArrayEquals(
                damaged,
                VaultCrypto.decode(
                    payload
                        .getJSONObject("migrationArchive")
                        .getString("androidDamagedMetadataBase64")
                ),
            )
        } finally {
            key.fill(0)
        }
    }

    @Test
    fun searchAndViewHandoffKeepTheCurrentObserver() {
        TerminalBuffer().use { terminal ->
            val oldView = Any()
            val newView = Any()
            var oldCalls = 0
            var newCalls = 0
            terminal.observe(oldView) { oldCalls++ }
            terminal.observe(newView) { newCalls++ }
            terminal.stopObserving(oldView)
            terminal.feed("needle first\r\nsecond needle".toByteArray())
            assertEquals(0, oldCalls)
            assertEquals(1, newCalls)
            val matches = terminal.find("needle")
            assertEquals("matches=" + matches.toList() + "; text=" + terminal.text(), 2, matches[1])
            terminal.find("")
            terminal.appearance("light", "bar", false)
            val frame =
                java.nio.ByteBuffer.wrap(terminal.frame()).order(java.nio.ByteOrder.LITTLE_ENDIAN)
            assertEquals(80, frame.int)
            assertEquals(24, frame.int)
            terminal.stopObserving(newView)
        }
    }

    @Test
    fun passwordPolicyUsesGraphemesAndRawUnicodeBytes() {
        assertThrows(IllegalArgumentException::class.java) {
            VaultCrypto.validateNewPassword("👨‍👩‍👧‍👦".repeat(11))
        }
        VaultCrypto.validateNewPassword("👨‍👩‍👧‍👦".repeat(12))
        val salt = ByteArray(16) { it.toByte() }
        assertFalse(
            VaultCrypto.derive("é".repeat(12), salt, 100_000)
                .contentEquals(VaultCrypto.derive("e\u0301".repeat(12), salt, 100_000))
        )
    }

    @Test
    fun storedCredentialsCannotCrossDestinationsAndCanBeRemoved() {
        val repo = HostRepository(isolated())
        val host = Host(hostname = "credential-origin.test", username = "deploy")
        repo.save(host)
        repo.create("credential-test-password")
        repo.save(host, "saved-password", "saved-key-passphrase")
        assertEquals("saved-password", repo.password(host))
        assertEquals("saved-key-passphrase", repo.keyPassphrase(host))
        assertNull(repo.password(host.copy(hostname = "other.test")))
        repo.save(host, "")
        assertNull(repo.password(host))
        repo.save(host.copy(hostname = "new-destination.test"))
        assertNull(repo.keyPassphrase(host))
        assertNull(repo.keyPassphrase(host.copy(hostname = "new-destination.test")))
    }

    @Test
    fun applicationLaunchAndRecreationKeepsNativeHierarchy() {
        androidx.test.core.app.ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            scenario.onActivity { assertTrue(it.window.decorView.isShown) }
            scenario.recreate()
            scenario.onActivity { assertTrue(it.window.decorView.isShown) }
        }
    }
}
