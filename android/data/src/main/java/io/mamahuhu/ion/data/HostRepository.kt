package io.mamahuhu.ion.data

import android.content.Context
import android.util.AtomicFile
import java.io.File
import java.security.MessageDigest
import java.util.UUID
import kotlin.math.roundToLong
import org.json.JSONArray
import org.json.JSONObject

/** Atomic, versioned local payload; unknown Apple fields survive editing. */
class HostRepository(context: Context) {
    private val plain = AtomicFile(File(context.filesDir, "hosts-v1.json"))
    private val vault = AtomicFile(File(context.filesDir, "vault-v1.json"))
    private val backup = AtomicFile(File(context.filesDir, "vault-previous-v1.json"))
    private val archives = File(context.filesDir, "vault-backups").apply { mkdirs() }

    data class Backup(val id: String, val size: Long, val created: Long)

    @Synchronized
    fun backups(): List<Backup> =
        archives
            .listFiles()
            .orEmpty()
            .filter { it.isFile && it.name.endsWith(".ionvault") }
            .map { Backup(it.name, it.length(), it.lastModified()) }
            .sortedByDescending { it.created }

    private fun archiveFile(id: String): File {
        require(id.endsWith(".ionvault"))
        val stem = id.removeSuffix(".ionvault")
        require(
            stem.matches(
                Regex("[A-Fa-f0-9]{8}-[A-Fa-f0-9]{4}-[A-Fa-f0-9]{4}-[A-Fa-f0-9]{4}-[A-Fa-f0-9]{12}")
            )
        )
        return File(archives, id)
    }

    @Synchronized
    fun exportArchive(id: String): ByteArray =
        AtomicFile(archiveFile(id)).readBounded(32 * 1024 * 1024)

    @Synchronized
    fun removeArchive(id: String) {
        check(archiveFile(id).delete()) { "备份文件不可用" }
    }

    private fun preserveArchive(bytes: ByteArray) {
        val current = backups()
        require(
            current.size < 128 && current.sumOf { it.size } + bytes.size <= 128L * 1024 * 1024
        ) {
            "历史备份空间已满，请先导出并清理备份"
        }
        atomic(AtomicFile(File(archives, uuid() + ".ionvault")), bytes)
    }

    private var saved: ByteArray? = null
    private var envelope: JSONObject? = null
    private var key: ByteArray? = null
    private var payload: JSONObject? = null
    private var batching = false
    var loadError: String? = null
        private set

    var generation: Long = 0
        private set

    val exists
        get() = vault.hasData()

    val unlocked
        get() = (!exists && payload != null) || key != null

    val vaultID
        get() =
            envelope?.getString("id")
                ?: if (exists) runCatching { readEnvelope().getString("id") }.getOrNull() else null

    init {
        if (!exists) {
            try {
                payload =
                    if (plain.hasData()) {
                        require(plain.baseFile.length() <= 16 * 1024 * 1024)
                        parse(plain.readBounded(16 * 1024 * 1024))
                    } else emptyPayload()
            } catch (_: Exception) {
                loadError = "本机主机资料损坏或版本不受支持，原文件已保留。可从加密备份恢复。"
            }
        }
    }

    @Synchronized
    fun hosts(): List<Host> {
        val p = payload ?: return emptyList()
        val catalog = p.getJSONObject("catalog")
        val records = catalog.getJSONArray("hosts")
        val profiles = p.getJSONArray("hosts")
        val groups = catalog.getJSONArray("groups")
        val byAlias =
            (0 until profiles.length()).associate {
                val v = profiles.getJSONObject(it)
                v.getJSONObject("connection").getString("alias") to v
            }
        fun path(id: String, seen: Set<String> = emptySet()): String {
            if (id.isBlank() || id in seen) return ""
            val group =
                (0 until groups.length())
                    .map { groups.getJSONObject(it) }
                    .firstOrNull { it.getString("id") == id } ?: return ""
            return listOf(path(group.optString("parentID"), seen + id), group.getString("name"))
                .filter { it.isNotEmpty() }
                .joinToString(" / ")
        }
        return (0 until records.length()).mapNotNull { i ->
            val r = records.getJSONObject(i)
            val profile = byAlias[r.getString("alias")] ?: return@mapNotNull null
            val c = profile.getJSONObject("connection")
            Host(
                id = r.getString("id"),
                name = r.optString("displayName"),
                hostname = c.getString("hostname"),
                username = c.optString("user"),
                port = c.optInt("port", 22),
                group = path(r.optString("groupID")),
                tags =
                    r.optJSONArray("tags")?.let { a ->
                        (0 until a.length()).joinToString(", ") { a.getString(it) }
                    } ?: "",
                favorite = r.optBoolean("favorite"),
                authentication = profile.optString("authentication", "automatic"),
                lastConnected =
                    if (r.has("lastConnected"))
                        ((r.getDouble("lastConnected") + 978307200) * 1000).roundToLong()
                    else 0,
                alias = c.getString("alias"),
                proxyJump = c.optString("proxyJump"),
                shareCredentials = profile.optBoolean("syncCredentials"),
            )
        }
    }

    @Synchronized
    fun save(host: Host, password: String? = null, passphrase: String? = null) {
        host.validate()
        val next = snapshot()
        val catalog = next.getJSONObject("catalog")
        val records = catalog.getJSONArray("hosts")
        val profiles = next.getJSONArray("hosts")
        val index =
            (0 until records.length()).firstOrNull {
                records.getJSONObject(it).getString("id") == host.id
            }
        val existing = index?.let { records.getJSONObject(it) }
        require(
            (0 until records.length()).none {
                records.getJSONObject(it).getString("alias") == host.alias && it != index
            }
        ) {
            "主机别名重复"
        }
        val oldAlias = existing?.getString("alias") ?: host.alias
        val record =
            existing
                ?: JSONObject()
                    .put("id", host.id)
                    .put("source", "ion-android-managed")
                    .put("origin", "managed")
        record.put("alias", host.alias).put("displayName", host.name).put("favorite", host.favorite)
        record.put(
            "tags",
            JSONArray(host.tags.split(',').map { it.trim() }.filter { it.isNotEmpty() }.distinct()),
        )
        if (host.lastConnected > 0)
            record.put("lastConnected", host.lastConnected / 1000.0 - 978307200)
        else record.remove("lastConnected")
        val groups = catalog.getJSONArray("groups")
        if (host.group.isBlank()) record.remove("groupID")
        else {
            val existingGroupID = record.optString("groupID")
            if (
                hosts().firstOrNull { it.id == host.id }?.group != host.group ||
                    existingGroupID.isBlank()
            ) {
                val byID =
                    (0 until groups.length()).associate {
                        val value = groups.getJSONObject(it)
                        value.getString("id") to value
                    }
                fun groupPath(group: JSONObject, depth: Int = 0): String {
                    require(depth <= 64)
                    val parent = byID[group.optString("parentID")]
                    return if (parent == null) group.getString("name")
                    else groupPath(parent, depth + 1) + " / " + group.getString("name")
                }
                val group =
                    (0 until groups.length())
                        .map { groups.getJSONObject(it) }
                        .firstOrNull { groupPath(it) == host.group }
                        ?: JSONObject().put("id", uuid()).put("name", host.group).also {
                            groups.put(it)
                        }
                record.put("groupID", group.getString("id"))
            }
        }
        if (index == null) records.put(record) else records.put(index, record)
        val pi =
            (0 until profiles.length()).firstOrNull {
                profiles.getJSONObject(it).getJSONObject("connection").getString("alias") ==
                    oldAlias
            }
        val profile = pi?.let { profiles.getJSONObject(it) } ?: JSONObject()
        val oldConnection = profile.optJSONObject("connection")
        val same =
            oldConnection == null ||
                (oldConnection.optString("hostname") == host.hostname &&
                    oldConnection.optString("user") == host.username &&
                    oldConnection.optInt("port", 22) == host.port &&
                    oldConnection.optString("proxyJump") == host.proxyJump &&
                    profile.optString("authentication") == host.authentication)
        if (!same) {
            profile.remove("password")
            profile.remove("keyPassphrase")
        }
        val c = oldConnection ?: JSONObject()
        c.put("alias", host.alias)
            .put("hostname", host.hostname)
            .put("user", host.username)
            .put("port", host.port)
            .put("identityFile", c.optString("identityFile"))
            .put("proxyJump", host.proxyJump)
        profile
            .put("connection", c)
            .put("authentication", host.authentication)
            .put("syncCredentials", host.shareCredentials)
        if (host.authentication == "privateKey" && c.optString("identityFile").isEmpty())
            profile.put("requiresKeyBinding", true)
        else profile.remove("requiresKeyBinding")
        if (password != null && exists) {
            if (password.isEmpty()) profile.remove("password")
            else profile.put("password", password)
        }
        if (passphrase != null && exists) {
            if (passphrase.isEmpty()) profile.remove("keyPassphrase")
            else profile.put("keyPassphrase", passphrase)
        }
        if (pi == null) profiles.put(profile) else profiles.put(pi, profile)
        commit(next)
    }

    @Synchronized fun password(host: Host): String? = credential(host, "password")

    @Synchronized fun keyPassphrase(host: Host): String? = credential(host, "keyPassphrase")

    private fun credential(host: Host, field: String): String? {
        if (hosts().firstOrNull { it.id == host.id }?.credentialAccount != host.credentialAccount)
            return null
        val entries = snapshot().getJSONArray("hosts")
        return (0 until entries.length())
            .map { entries.getJSONObject(it) }
            .firstOrNull { it.getJSONObject("connection").getString("alias") == host.alias }
            ?.optString(field)
            ?.takeIf { it.isNotEmpty() }
    }

    @Synchronized
    fun markConnected(host: Host, connectedAt: Long = System.currentTimeMillis()) {
        val current =
            hosts().firstOrNull {
                it.id == host.id && it.credentialAccount == host.credentialAccount
            } ?: return
        save(current.copy(lastConnected = connectedAt))
    }

    @Synchronized
    fun delete(id: String) {
        val next = snapshot()
        val records = next.getJSONObject("catalog").getJSONArray("hosts")
        val index =
            (0 until records.length()).first { records.getJSONObject(it).getString("id") == id }
        val alias = records.getJSONObject(index).getString("alias")
        records.remove(index)
        val profiles = next.getJSONArray("hosts")
        val pi =
            (0 until profiles.length()).firstOrNull {
                profiles.getJSONObject(it).getJSONObject("connection").getString("alias") == alias
            }
        if (pi != null) profiles.remove(pi)
        commit(next)
    }

    @Synchronized
    fun create(
        password: String,
        passwords: Map<String, String> = emptyMap(),
        passphrases: Map<String, String> = emptyMap(),
        requireRecoveryConfirmation: Boolean = false,
    ): String {
        check(!exists)
        val next = snapshot()
        val profiles = next.getJSONArray("hosts")
        for (i in 0 until profiles.length()) {
            val profile = profiles.getJSONObject(i)
            val alias = profile.getJSONObject("connection").getString("alias")
            passwords[alias]?.let { profile.put("password", it) }
            passphrases[alias]?.let { profile.put("keyPassphrase", it) }
        }
        if (requireRecoveryConfirmation)
            next.getJSONObject("migrationArchive").put("ion.mobile.recovery-unconfirmed", "AQ==")
        validatePayload(next)
        val created = VaultCrypto.create(next.toString().toByteArray(), password)
        try {
            atomic(vault, created.envelope.toString().toByteArray())
        } catch (e: Exception) {
            created.key.fill(0)
            throw e
        }
        key = created.key
        envelope = created.envelope
        saved = vault.readBounded(32 * 1024 * 1024)
        payload = next
        generation++
        // Plain metadata contains no secrets; remove only after the encrypted vault commits.
        plain.delete()
        return created.recovery
    }

    @Synchronized
    fun unlock(password: String) {
        val e = readEnvelope()
        val raw = VaultCrypto.unlock(e, password)
        install(e, raw)
    }

    @Synchronized
    fun unlockKey(raw: ByteArray) {
        val e = readEnvelope()
        install(e, raw.copyOf())
    }

    private fun install(e: JSONObject, raw: ByteArray) {
        val p =
            try {
                parse(
                    VaultCrypto.open(
                        VaultCrypto.decode(e.getString("ciphertext")),
                        raw,
                        e.getString("id"),
                        "payload",
                    )
                )
            } catch (error: Exception) {
                raw.fill(0)
                throw error
            }
        key?.fill(0)
        key = raw
        envelope = e
        payload = p
        saved = vault.readBounded(32 * 1024 * 1024)
        generation++
    }

    @Synchronized
    fun requireRecoveryAcknowledgement() {
        val next = snapshot()
        next.getJSONObject("migrationArchive").put("ion.mobile.recovery-unconfirmed", "AQ==")
        commit(next)
    }

    val recoveryUnconfirmed: Boolean
        @Synchronized
        get() =
            payload?.optJSONObject("migrationArchive")?.has("ion.mobile.recovery-unconfirmed") ==
                true

    @Synchronized
    fun acknowledgeRecovery() {
        val next = snapshot()
        next.getJSONObject("migrationArchive").remove("ion.mobile.recovery-unconfirmed")
        commit(next)
    }

    @Synchronized
    fun lock() {
        if (exists) {
            key?.fill(0)
            key = null
            payload = null
            envelope = null
            saved = null
            generation++
        }
    }

    @Synchronized
    fun changePassword(password: String, recovery: String? = null) {
        VaultCrypto.validateNewPassword(password)
        if (recovery != null) {
            val e = readEnvelope()
            val raw = VaultCrypto.recover(e, recovery)
            install(e, raw)
        }
        val e = JSONObject(checkNotNull(envelope).toString())
        val raw = checkNotNull(key)
        val salt = VaultCrypto.random(16)
        val wrap = VaultCrypto.derive(password, salt, 600_000)
        e.put("salt", VaultCrypto.encode(salt))
            .put("iterations", 600_000)
            .put(
                "passwordWrap",
                VaultCrypto.encode(VaultCrypto.seal(raw, wrap, e.getString("id"), "password")),
            )
        wrap.fill(0)
        writeEnvelope(e)
        generation++
    }

    @Synchronized
    fun rotateRecovery(password: String): String {
        val e = JSONObject(checkNotNull(envelope).toString())
        val verified = VaultCrypto.unlock(e, password)
        try {
            check(verified.contentEquals(checkNotNull(key)))
        } finally {
            verified.fill(0)
        }
        val recovery = VaultCrypto.random(32)
        try {
            e.put(
                "recoveryWrap",
                VaultCrypto.encode(
                    VaultCrypto.seal(checkNotNull(key), recovery, e.getString("id"), "recovery")
                ),
            )
            writeEnvelope(e)
            generation++
            return recovery.joinToString("") { "%02x".format(it.toInt() and 255) }
        } finally {
            recovery.fill(0)
        }
    }

    private fun preserveBeforeReplacement(header: JSONObject, raw: ByteArray) {
        if (exists) preserveArchive(vault.readBounded(32 * 1024 * 1024))
        else if (plain.hasData()) {
            // An invalid original must survive recovery too. Wrap the exact bytes in the
            // encrypted migration archive rather than silently discarding a damaged file.
            val previous =
                payload
                    ?: emptyPayload().apply {
                        getJSONObject("migrationArchive")
                            .put(
                                "androidDamagedMetadataBase64",
                                VaultCrypto.encode(plain.readBounded(16 * 1024 * 1024)),
                            )
                    }
            run {
                validatePayload(previous)
                val encrypted =
                    JSONObject(header.toString())
                        .put("version", 1)
                        .put(
                            "ciphertext",
                            VaultCrypto.encode(
                                VaultCrypto.seal(
                                    previous.toString().toByteArray(),
                                    raw,
                                    header.getString("id"),
                                    "payload",
                                )
                            ),
                        )
                preserveArchive(encrypted.toString().toByteArray())
            }
        }
    }

    @Synchronized
    fun exportBackup(): ByteArray {
        check(exists)
        return vault.readBounded(32 * 1024 * 1024)
    }

    @Synchronized
    fun restoreBackup(bytes: ByteArray, password: String) {
        require(bytes.size <= 32 * 1024 * 1024)
        val e = JsonInput.read(bytes)
        val raw = VaultCrypto.unlock(e, password)
        val next =
            try {
                parse(
                    VaultCrypto.open(
                        VaultCrypto.decode(e.getString("ciphertext")),
                        raw,
                        e.getString("id"),
                        "payload",
                    )
                )
            } catch (error: Exception) {
                raw.fill(0)
                throw error
            }
        try {
            next.optJSONObject("sync")?.put("enabled", false)
            e.put(
                "ciphertext",
                VaultCrypto.encode(
                    VaultCrypto.seal(next.toString().toByteArray(), raw, e.getString("id"), "payload")
                ),
            )
            val restoredBytes = e.toString().toByteArray()
            preserveBeforeReplacement(e, raw)
            atomic(vault, restoredBytes)
            saved = restoredBytes
        } catch (error: Exception) {
            raw.fill(0)
            throw error
        }
        key?.fill(0)
        key = raw
        envelope = e
        payload = next
        generation++
        plain.delete()
    }

    @Synchronized
    fun adoptSync(header: JSONObject, raw: ByteArray, next: JSONObject, expected: Long) {
        check(expected == generation) { "本地数据已变化，请重新预览" }
        validatePayload(next)
        val e =
            JSONObject(header.toString())
                .put("version", 1)
                .put(
                    "ciphertext",
                    VaultCrypto.encode(
                        VaultCrypto.seal(
                            next.toString().toByteArray(),
                            raw,
                            header.getString("id"),
                            "payload",
                        )
                    ),
                )
        VaultCrypto.validate(e)
        preserveBeforeReplacement(header, raw)
        val bytes = e.toString().toByteArray()
        atomic(vault, bytes)
        key?.fill(0)
        key = raw.copyOf()
        envelope = e
        payload = next
        saved = bytes
        generation++
        plain.delete()
    }

    @Synchronized fun keyCopy(): ByteArray = checkNotNull(key).copyOf()

    @Synchronized
    fun header(): JSONObject {
        val e = checkNotNull(envelope)
        return JSONObject(e.toString()).apply {
            remove("version")
            remove("ciphertext")
        }
    }

    @Synchronized
    fun snapshot(): JSONObject = JSONObject(checkNotNull(payload) { "请先解锁保险库" }.toString())

    @Synchronized fun snapshotVersion(): Pair<Long, JSONObject> = generation to snapshot()

    @Synchronized
    fun commit(
        next: JSONObject,
        expectedGeneration: Long = generation,
        headerOverride: JSONObject? = null,
    ) {
        check(expectedGeneration == generation) { "本地数据已变化，请重试" }
        validatePayload(next)
        if (batching) {
            payload = next
            return
        }
        if (exists) {
            val e =
                JSONObject((headerOverride ?: checkNotNull(envelope)).toString()).put("version", 1)
            e.put(
                "ciphertext",
                VaultCrypto.encode(
                    VaultCrypto.seal(
                        next.toString().toByteArray(),
                        checkNotNull(key),
                        e.getString("id"),
                        "payload",
                    )
                ),
            )
            writeEnvelope(e)
        } else atomic(plain, next.toString().toByteArray())
        payload = next
        generation++
    }

    @Synchronized
    fun importHosts(incoming: List<Host>) {
        val original = payload
        val expected = generation
        batching = true
        try {
            for (host in incoming) {
                val id = uuid()
                save(
                    host.copy(
                        id = id,
                        alias = "ion-" + id.lowercase(),
                        lastConnected = 0,
                        shareCredentials = false,
                    )
                )
            }
            val merged = snapshot()
            payload = original
            batching = false
            commit(merged, expected)
        } finally {
            batching = false
            if (generation == expected) payload = original
        }
    }

    @Synchronized
    fun setFavorite(host: Host) {
        val next = snapshot()
        val records = next.getJSONObject("catalog").getJSONArray("hosts")
        val record =
            (0 until records.length())
                .map { records.getJSONObject(it) }
                .first { it.getString("id") == host.id }
        record.put("favorite", !record.getBoolean("favorite"))
        commit(next)
    }

    @Synchronized
    fun replaceHeader(header: JSONObject) {
        check(header.getString("id") == checkNotNull(envelope).getString("id"))
        val e =
            JSONObject(header.toString())
                .put("version", 1)
                .put("ciphertext", checkNotNull(envelope).getString("ciphertext"))
        VaultCrypto.validate(e)
        writeEnvelope(e)
    }

    private fun writeEnvelope(next: JSONObject) {
        check(saved?.contentEquals(vault.readBounded(32 * 1024 * 1024)) == true) {
            "保险库文件已变化，请重新解锁"
        }
        atomic(backup, vault.readBounded(32 * 1024 * 1024))
        val bytes = next.toString().toByteArray()
        atomic(vault, bytes)
        saved = bytes
        envelope = next
    }

    private fun readEnvelope(): JSONObject {
        require(vault.baseFile.length() <= 32 * 1024 * 1024)
        return JsonInput.read(vault.readBounded(32 * 1024 * 1024)).also(VaultCrypto::validate)
    }

    companion object {
        fun uuid(): String = UUID.randomUUID().toString().uppercase()

        fun emptyPayload() =
            JSONObject()
                .put(
                    "catalog",
                    JSONObject()
                        .put("version", 1)
                        .put("id", uuid())
                        .put("groups", JSONArray())
                        .put("hosts", JSONArray())
                        .put("deviceBindings", JSONArray())
                        .put("migratedLegacyPreferences", true),
                )
                .put("hosts", JSONArray())
                .put("migrationArchive", JSONObject())

        fun parse(bytes: ByteArray): JSONObject {
            require(bytes.size <= 16 * 1024 * 1024)
            return JsonInput.read(bytes).also(::validatePayload)
        }

        fun validatePayload(p: JSONObject) {
            require(p.toString().toByteArray().size <= 16 * 1024 * 1024) { "主机资料超过大小限制" }
            val c = p.getJSONObject("catalog")
            require(c.get("version") is Int && c.getInt("version") == 1)
            UUID.fromString(c.getString("id"))
            val records = c.getJSONArray("hosts")
            val profiles = p.getJSONArray("hosts")
            val groups = c.getJSONArray("groups")
            require(
                records.length() <= 50_000 &&
                    profiles.length() <= 50_000 &&
                    groups.length() <= 50_000
            )
            val ids = HashSet<String>()
            val aliases = HashSet<String>()
            val groupIDs = HashSet<String>()
            for (i in 0 until groups.length()) {
                val g = groups.getJSONObject(i)
                UUID.fromString(g.getString("id"))
                require(groupIDs.add(g.getString("id")))
                require(
                    g.getString("name").isNotBlank() &&
                        g.getString("name").toByteArray().size <= 1024 &&
                        g.getString("name").none { it.isISOControl() }
                )
            }
            for (i in 0 until records.length()) {
                val r = records.getJSONObject(i)
                UUID.fromString(r.getString("id"))
                require(ids.add(r.getString("id")) && aliases.add(r.getString("alias")))
                if (r.has("groupID")) require(r.getString("groupID") in groupIDs)
            }
            val profileAliases = HashSet<String>()
            for (i in 0 until profiles.length()) {
                val c1 = profiles.getJSONObject(i).getJSONObject("connection")
                require(
                    c1.getString("alias") in aliases && profileAliases.add(c1.getString("alias"))
                )
                require(
                    c1.getString("hostname").isNotBlank() &&
                        c1.getString("hostname").none { it.isWhitespace() || it.isISOControl() }
                )
                require(c1.get("port") is Int && c1.getInt("port") in 1..65535)
                require(
                    c1.getString("hostname").toByteArray().size <= 4096 &&
                        c1.optString("user").toByteArray().size <= 4096
                )
            }
            val byID =
                (0 until groups.length()).associate {
                    val group = groups.getJSONObject(it)
                    group.getString("id") to group
                }
            for (i in 0 until groups.length()) {
                val seen = HashSet<String>()
                var group: JSONObject? = groups.getJSONObject(i)
                while (group != null && group.has("parentID")) {
                    val id = group.getString("parentID")
                    require(id in groupIDs && seen.add(id) && seen.size <= 64) { "分组层级无效或过深" }
                    group = byID[id]
                }
            }
        }

        fun atomic(file: AtomicFile, bytes: ByteArray) {
            val stream = file.startWrite()
            try {
                stream.write(bytes)
                file.finishWrite(stream)
            } catch (e: Exception) {
                file.failWrite(stream)
                throw e
            }
        }

        fun sha(bytes: ByteArray) = MessageDigest.getInstance("SHA-256").digest(bytes)
    }
}
