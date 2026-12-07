package io.mamahuhu.ion.platform

import android.content.Context
import android.util.AtomicFile
import io.mamahuhu.ion.data.*
import io.mamahuhu.ion.data.hasData
import io.mamahuhu.ion.data.readBounded
import io.mamahuhu.ion.terminal.ProductNative
import java.io.File
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import org.json.JSONObject

class VaultSync(
    context: Context,
    private val repository: HostRepository,
    private val secrets: DeviceSecrets,
    private val dav: WebDavClient = WebDavClient(),
) {
    private val settings = AtomicFile(File(context.filesDir, "webdav-target-v1.json"))
    private val mutex = Mutex()

    data class Join(
        val header: JSONObject,
        val key: ByteArray,
        val payload: JSONObject,
        val generation: Long,
        val target: String,
        val revision: ByteArray,
        val remoteDigest: ByteArray,
        val count: Int,
        val expiresAt: Long = android.os.SystemClock.elapsedRealtime() + 300_000,
    )

    data class Conflict(
        val id: String,
        val title: String,
        val localSummary: String,
        val remoteSummary: String,
    )

    class Conflicts(val records: List<Conflict>) : Exception("有 ${records.size} 项并发修改需要选择保留版本") {
        val ids
            get() = records.map { it.id }
    }

    private fun conflicts(ids: List<String>, local: JSONObject, remote: JSONObject): Conflicts {
        fun body(document: JSONObject, id: String): JSONObject? =
            document
                .getJSONObject("entries")
                .optJSONObject(id)
                ?.optString("body")
                ?.takeIf { it.isNotEmpty() }
                ?.let { JsonInput.read(VaultCrypto.decode(it), 32768) }
        fun summary(value: JSONObject?): String {
            if (value == null) return "已删除"
            val c = value.optJSONObject("connection") ?: return value.optString("name")
            return listOf(
                    value.optString("displayName"),
                    c.optString("user") + "@" + c.optString("hostname") + ":" + c.optInt("port"),
                    value.optJSONArray("tags")?.join(",") ?: "",
                    if (value.optBoolean("shareCredentials")) "凭据共享已开启" else "凭据仅保存在本机",
                )
                .filter { it.isNotEmpty() }
                .joinToString(" · ")
        }
        return Conflicts(
            ids.map { id ->
                val one = body(local, id)
                val two = body(remote, id)
                val title =
                    (one ?: two)?.let {
                        it.optString("displayName").ifBlank {
                            it.optString("name").ifBlank {
                                it.optJSONObject("connection")?.optString("hostname") ?: id
                            }
                        }
                    } ?: id
                Conflict(id, title, summary(one), summary(two))
            }
        )
    }

    fun target(): JSONObject? =
        if (settings.hasData()) JSONObject(settings.readBounded(64 * 1024).toString(Charsets.UTF_8))
        else null

    private fun account(target: JSONObject) =
        "dav:" + VaultCrypto.encode(HostRepository.sha(SyncCodec.canonical(target).toByteArray()))

    private fun candidate(
        endpoint: String,
        directory: String,
        username: String,
        password: String,
    ): Pair<JSONObject, String> {
        val prior = target()
        val same =
            prior?.optString("endpoint") == endpoint &&
                prior.optString("directory") == directory &&
                prior.optString("username") == username
        val next =
            JSONObject()
                .put("version", 1)
                .put("policy", "canonical-v1")
                .put(
                    "profile_id",
                    if (same) prior!!.getString("profile_id") else HostRepository.uuid(),
                )
                .put("provider", "io.mamahuhu.ion.sync.webdav")
                .put("endpoint", endpoint)
                .put("directory", directory)
                .put("username", username)
                .put("namespace", "production")
                .put("authentication", "password")
        val h =
            ProductNative.davCreate(
                1,
                next.toString().toByteArray(),
                byteArrayOf(),
                byteArrayOf(),
                VaultCrypto.random(32),
                android.os.SystemClock.elapsedRealtime(),
            )
        ProductNative.davDestroy(h)
        val secret =
            if (password.isNotEmpty()) password else if (same) secrets.read(account(next)) else null
        require(!secret.isNullOrEmpty()) { "请输入 WebDAV 密码" }
        return next to secret
    }

    private fun installTarget(next: JSONObject, secret: String) {
        secrets.transaction(mapOf(account(next) to secret)) {
            HostRepository.atomic(settings, next.toString().toByteArray())
        }
    }

    // Direct setup for isolated protocol fixtures. Product UI always probes before committing.
    fun configure(endpoint: String, directory: String, username: String, password: String) {
        val (next, secret) = candidate(endpoint, directory, username, password)
        installTarget(next, secret)
    }

    suspend fun configureAndProbe(
        endpoint: String,
        directory: String,
        username: String,
        password: String,
    ) =
        mutex.withLock {
            val original = target()?.toString()
            val (next, secret) = candidate(endpoint, directory, username, password)
            if (
                repository.exists &&
                    repository.unlocked &&
                    repository.snapshot().optJSONObject("sync")?.optBoolean("enabled") == true
            )
                check(next.toString() == original) { "请先暂停同步再切换目标" }
            dav.execute(next, secret, 1)
            check(target()?.toString() == original) { "同步目标已变化，请重新检查" }
            installTarget(next, secret)
        }

    private fun password(t: JSONObject) =
        checkNotNull(secrets.read(account(t))) { "请重新填写 WebDAV 凭据" }

    suspend fun probe() =
        mutex.withLock {
            val t = checkNotNull(target())
            dav.execute(t, password(t), 1)
            Unit
        }

    private data class Review(val generation: Long, val target: String, val digest: String)

    private var review: Review? = null
    private var headerSelection: Boolean? = null

    class PasswordConflict : Exception("保险库密码在两端同时更改，请选择保留哪一端的密码")

    suspend fun synchronize(
        choices: Map<String, Boolean> = emptyMap(),
        keepLocalHeader: Boolean? = null,
    ) =
        mutex.withLock {
            check(repository.exists && repository.unlocked) { "请先创建或解锁保险库" }
            check(!repository.recoveryUnconfirmed) { "请先保存并确认恢复密钥" }
            val t = checkNotNull(target()) { "请先配置 WebDAV" }
            val tText = t.toString()
            val remote = dav.execute(t, password(t), 2)
            val raw = repository.keyCopy()
            try {
                val (generation, original) = repository.snapshotVersion()
                val header = repository.header()
                val currentReview =
                    Review(generation, tText, VaultCrypto.encode(HostRepository.sha(remote.bytes)))
                if (choices.isNotEmpty() || keepLocalHeader != null)
                    check(review == currentReview) { "冲突内容已变化，请重新同步并检查" }
                if (review != currentReview) {
                    review = null
                    headerSelection = null
                }
                if (keepLocalHeader != null) headerSelection = keepLocalHeader
                val state = original.optJSONObject("sync")
                if (state != null && state.optBoolean("enabled"))
                    check(
                        state.getString("backend") == "io.mamahuhu.ion.sync.webdav" &&
                            state.getString("account") == remote.binding
                    ) {
                        "同步目标已变化，请预览加入新目标"
                    }
                val base = state?.optJSONObject("base") ?: SyncCodec.emptyDocument()
                val pending = state?.optJSONObject("pending")
                check(remote.present || base.getJSONObject("entries").length() == 0) {
                    "远端保险库已移除，本机数据已保留，请先确认同步目标"
                }
                var remoteHeader: JSONObject? = null
                val remoteDoc =
                    if (remote.present) {
                        val e = JsonInput.read(remote.bytes)
                        VaultCrypto.validate(e)
                        check(e.getString("id") == header.getString("id")) {
                            "远端属于另一个保险库，请使用加入远端流程"
                        }
                        remoteHeader =
                            JSONObject(e.toString()).apply {
                                remove("version")
                                remove("ciphertext")
                            }
                        val decoded =
                            VaultCrypto.open(
                                VaultCrypto.decode(e.getString("ciphertext")),
                                raw,
                                e.getString("id"),
                                "cloud-sync",
                            )
                        JsonInput.read(decoded, 16 * 1024 * 1024).also(SyncCodec::validate)
                    } else SyncCodec.emptyDocument()
                val previousHeader = state?.optJSONObject("header") ?: header
                fun equal(a: JSONObject?, b: JSONObject?) =
                    a != null && b != null && SyncCodec.canonical(a) == SyncCodec.canonical(b)
                val localChanged = !equal(header, previousHeader)
                val remoteChanged = remoteHeader != null && !equal(remoteHeader, previousHeader)
                val acknowledgedPending =
                    equal(remoteHeader, state?.optJSONObject("androidPendingHeader")) &&
                        equal(header, state?.optJSONObject("androidPendingLocalHeader"))
                val effectiveHeader =
                    when {
                        remoteHeader == null || equal(header, remoteHeader) -> header
                        acknowledgedPending -> checkNotNull(remoteHeader)
                        localChanged && remoteChanged -> {
                            if (headerSelection == null) {
                                review = currentReview
                                throw PasswordConflict()
                            }
                            if (headerSelection == true) header else checkNotNull(remoteHeader)
                        }
                        remoteChanged -> checkNotNull(remoteHeader)
                        else -> header
                    }
                val local =
                    SyncCodec.stage(
                        SyncCodec.project(original, base),
                        base,
                        pending,
                        ProductNative::rules,
                    )
                val merge =
                    SyncCodec.merge(base, local, remoteDoc, pending, choices, ProductNative::rules)
                if (merge.conflicts.isNotEmpty()) {
                    review = currentReview
                    throw conflicts(merge.conflicts, local, remoteDoc)
                }
                check(target()?.toString() == tText) { "同步目标已变化" }
                val next = SyncCodec.apply(merge.document, original)
                val sync =
                    JSONObject()
                        .put("enabled", true)
                        .put("backend", "io.mamahuhu.ion.sync.webdav")
                        .put("account", remote.binding)
                        .put("targetID", t.getString("profile_id"))
                        .put("base", base)
                        .put("pending", merge.document)
                        .put("header", previousHeader)
                        .put("androidPendingHeader", effectiveHeader)
                        .put("androidPendingLocalHeader", header)
                next.put("sync", sync)
                repository.commit(next, generation)
                val savedGeneration = repository.generation
                if (
                    !remote.present ||
                        SyncCodec.canonical(merge.document) != SyncCodec.canonical(remoteDoc) ||
                        !equal(effectiveHeader, remoteHeader)
                ) {
                    val bytes = SyncCodec.canonical(merge.document).toByteArray()
                    require(bytes.size <= 16 * 1024 * 1024)
                    val encrypted =
                        JSONObject(effectiveHeader.toString())
                            .put("version", 1)
                            .put(
                                "ciphertext",
                                VaultCrypto.encode(
                                    VaultCrypto.seal(
                                        bytes,
                                        raw,
                                        effectiveHeader.getString("id"),
                                        "cloud-sync",
                                    )
                                ),
                            )
                    dav.execute(
                        t,
                        password(t),
                        3,
                        encrypted.toString().toByteArray(),
                        remote.revision,
                    )
                }
                check(target()?.toString() == tText) { "同步目标已变化，本机待同步修改已保留" }
                sync
                    .put("base", merge.document)
                    .put("header", effectiveHeader)
                    .put("lastSuccess", System.currentTimeMillis() / 1000.0 - 978307200)
                for (field in
                    listOf("pending", "androidPendingHeader", "androidPendingLocalHeader")) sync
                    .remove(field)
                next.put("sync", sync)
                repository.commit(next, savedGeneration, effectiveHeader)
                review = null
                headerSelection = null
            } finally {
                raw.fill(0)
            }
        }

    suspend fun initializeEmptyTarget() =
        mutex.withLock {
            check(repository.exists && repository.unlocked) { "请先创建或解锁保险库" }
            val t = checkNotNull(target())
            val remote = dav.execute(t, password(t), 2)
            check(!remote.present) { "远端已有保险库，请使用加入远端流程" }
            val (generation, next) = repository.snapshotVersion()
            next.put(
                "sync",
                JSONObject()
                    .put("enabled", false)
                    .put("backend", "io.mamahuhu.ion.sync.webdav")
                    .put("account", remote.binding)
                    .put("targetID", t.getString("profile_id"))
                    .put("base", SyncCodec.emptyDocument())
                    .put("header", repository.header()),
            )
            repository.commit(next, generation)
        }

    suspend fun previewJoin(password: String, recovery: Boolean = false): Join =
        mutex.withLock {
            val t = checkNotNull(target())
            val remote = dav.execute(t, password(t), 2)
            check(remote.present) { "远端尚无保险库，可创建本机保险库后同步" }
            val e = JsonInput.read(remote.bytes)
            val raw =
                if (recovery) VaultCrypto.recover(e, password) else VaultCrypto.unlock(e, password)
            try {
                val bytes =
                    VaultCrypto.open(
                        VaultCrypto.decode(e.getString("ciphertext")),
                        raw,
                        e.getString("id"),
                        "cloud-sync",
                    )
                require(bytes.size <= 16 * 1024 * 1024)
                val document = JsonInput.read(bytes, 16 * 1024 * 1024)
                SyncCodec.validate(document)
                val (originalGeneration, original) = repository.snapshotVersion()
                val local =
                    SyncCodec.stage(
                        SyncCodec.project(original),
                        SyncCodec.emptyDocument(),
                        null,
                        ProductNative::rules,
                    )
                val merge =
                    SyncCodec.merge(
                        SyncCodec.emptyDocument(),
                        local,
                        document,
                        null,
                        emptyMap(),
                        ProductNative::rules,
                    )
                if (merge.conflicts.isNotEmpty()) throw conflicts(merge.conflicts, local, document)
                val payload = SyncCodec.apply(merge.document, original)
                val header =
                    JSONObject(e.toString()).apply {
                        remove("version")
                        remove("ciphertext")
                    }
                payload.put(
                    "sync",
                    JSONObject()
                        .put("enabled", true)
                        .put("backend", "io.mamahuhu.ion.sync.webdav")
                        .put("account", remote.binding)
                        .put("targetID", t.getString("profile_id"))
                        .put("base", document)
                        .put("pending", merge.document)
                        .put("header", header),
                )
                Join(
                    header,
                    raw.copyOf(),
                    payload,
                    originalGeneration,
                    t.toString(),
                    remote.revision,
                    HostRepository.sha(remote.bytes),
                    payload.getJSONArray("hosts").length(),
                )
            } finally {
                raw.fill(0)
            }
        }

    suspend fun confirmJoin(preview: Join) =
        mutex.withLock {
            try {
                check(android.os.SystemClock.elapsedRealtime() < preview.expiresAt) {
                    "合并预览已过期，请重新读取"
                }
                check(target()?.toString() == preview.target) { "同步目标已变化，请重新预览" }
                val t = JSONObject(preview.target)
                val remote = dav.execute(t, password(t), 2)
                check(
                    remote.present &&
                        HostRepository.sha(remote.bytes).contentEquals(preview.remoteDigest)
                ) {
                    "远端已变化，请重新预览"
                }
                repository.adoptSync(
                    preview.header,
                    preview.key,
                    preview.payload,
                    preview.generation,
                )
            } finally {
                preview.key.fill(0)
            }
        }
}
