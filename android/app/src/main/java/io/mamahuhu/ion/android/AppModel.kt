package io.mamahuhu.ion.android

import android.app.Application
import androidx.compose.runtime.*
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import io.mamahuhu.ion.data.*
import io.mamahuhu.ion.platform.*
import kotlinx.coroutines.*
import org.json.JSONArray
import org.json.JSONObject

class AppModel
@JvmOverloads
constructor(
    application: Application,
    network: WebDavClient = WebDavClient(),
    private val pollIntervalMillis: Long = 30_000,
    private val elapsed: () -> Long = android.os.SystemClock::elapsedRealtime,
) : AndroidViewModel(application) {
    val repository = HostRepository(application)
    val secrets = DeviceSecrets(application)
    val biometrics = BiometricVault(application)
    private val credentials = HostCredentials(repository, secrets)
    val sync = VaultSync(application, repository, secrets, network)
    val preferences = application.getSharedPreferences("appearance-v1", 0)
    var hosts by mutableStateOf(repository.hosts())
        private set

    private val app = application as IonApplication
    val sessions = app.sessions
    var backgroundEnabled by mutableStateOf(app.backgroundEnabled)
        private set

    private var activeWork: Job? = null
    var currentSession by mutableStateOf<String?>(null)
    var canCancel by mutableStateOf(false)
        private set

    var busy by mutableStateOf(false)
        private set

    var message by mutableStateOf<String?>(repository.loadError)
    var vaultExists by mutableStateOf(repository.exists)
        private set

    var unlocked by mutableStateOf(repository.unlocked)
        private set

    var recoveryKey by mutableStateOf<String?>(null)
    var passwordConflict by mutableStateOf(false)
    var conflicts by mutableStateOf<List<VaultSync.Conflict>>(emptyList())
    var join by mutableStateOf<VaultSync.Join?>(null)
    var language by mutableStateOf(preferences.getString("language", "system") ?: "system")
        private set

    fun chooseLanguage(value: String) {
        require(value in setOf("system", "en", "zh-Hans"))
        language = value
        preferences.edit().putString("language", value).apply()
        Localization.configure(getApplication())
    }

    var theme by mutableStateOf(preferences.getString("theme", "terminal") ?: "terminal")
    var fontSize by mutableFloatStateOf(preferences.getFloat("fontSize", 15f))
    var palette by mutableStateOf(preferences.getString("palette", "dark") ?: "dark")
    var cursor by mutableStateOf(preferences.getString("cursor", "block") ?: "block")
    var blink by mutableStateOf(preferences.getBoolean("blink", true))

    fun terminalAppearance(
        nextPalette: String = palette,
        nextCursor: String = cursor,
        nextBlink: Boolean = blink,
    ) {
        palette = nextPalette
        cursor = nextCursor
        blink = nextBlink
        preferences
            .edit()
            .putString("palette", palette)
            .putString("cursor", cursor)
            .putBoolean("blink", blink)
            .apply()
        sessions.forEach { it.terminal.appearance(palette, cursor, blink) }
    }

    var syncStatus by mutableStateOf(tr("尚未同步"))
    private var autoSync: Job? = null
    var externalInteraction = false
        private set

    fun beginExternalInteraction() {
        externalInteraction = true
    }

    fun endExternalInteraction() {
        externalInteraction = false
        foreground(true)
    }

    private var foregroundActive = true
    private var retrySeconds = 15L
    private var lockTimer: Job? = null
    private var retryAfterElapsed = 0L
    private var automaticSyncPaused = false
    private var lastUserActivity = elapsed()

    init {
        viewModelScope.launch {
            while (isActive) {
                delay(pollIntervalMillis)
                if (
                    foregroundActive &&
                        syncEnabled &&
                        repository.unlocked &&
                        !busy &&
                        android.os.SystemClock.elapsedRealtime() >= retryAfterElapsed &&
                        !repository.recoveryUnconfirmed &&
                        conflicts.isEmpty() &&
                        !passwordConflict &&
                        join == null
                )
                    synchronize(automatic = true)
            }
        }
        viewModelScope.launch {
            while (isActive) {
                delay(1_000)
                val activeTerminal = sessions.any { it.id == currentSession && it.alive.value }
                if (
                    foregroundActive &&
                        vaultExists &&
                        unlocked &&
                        !activeTerminal &&
                        elapsed() - lastUserActivity >= 300_000
                )
                    lock()
            }
        }
    }

    fun userActivity() {
        lastUserActivity = elapsed()
    }

    fun acknowledgeRecovery() =
        work(
            success = {
                recoveryKey = null
                scheduleSync()
            }
        ) {
            repository.acknowledgeRecovery()
        }

    fun requestConnection(host: Host, forcePrompt: Boolean = false, prompt: (Host) -> Unit) {
        val current =
            sessions.firstOrNull {
                it.host.credentialAccount == host.credentialAccount && it.alive.value
            }
        if (current != null && !forcePrompt) {
            currentSession = current.id
            return
        }
        var needsPrompt = true
        work(
            success = { if (forcePrompt || needsPrompt) prompt(host) else connect(host, "", "") }
        ) {
            host.validate()
            require(host.proxyJump.isEmpty()) { "当前移动版暂不支持跳板机" }
            if (host.authentication == "password") {
                needsPrompt =
                    (if (repository.exists) repository.password(host)
                        else secrets.read(host.credentialAccount))
                        .isNullOrEmpty()
            } else {
                val key =
                    checkNotNull(secrets.read(host.credentialAccount + ":key")) { "请先在本机导入私钥" }
                val info = PrivateKeyInspector.inspect(key)
                val phrase =
                    if (repository.exists) repository.keyPassphrase(host)
                    else secrets.read(host.credentialAccount + ":passphrase")
                needsPrompt = info.encrypted && phrase.isNullOrEmpty()
            }
        }
    }

    fun reconnect(session: SshSession, editCredentials: Boolean, prompt: (Host) -> Unit) {
        val host = hosts.firstOrNull { it.id == session.host.id }
        if (host == null) {
            message = tr("该主机已不存在，请重新选择")
            return
        }
        closeSession(session.id)
        requestConnection(host, editCredentials, prompt)
    }

    fun refresh() {
        hosts = repository.hosts()
        vaultExists = repository.exists
        unlocked = repository.unlocked
        syncEnabled =
            if (unlocked && vaultExists)
                repository.snapshot().optJSONObject("sync")?.optBoolean("enabled") == true
            else false
        if (unlocked && vaultExists) {
            val state = repository.snapshot().optJSONObject("sync")
            if (state?.has("pending") == true) syncStatus = tr("有待同步修改")
            else if (state?.has("lastSuccess") == true)
                syncStatus =
                    tr("上次同步 · ") +
                        java.text.DateFormat.getDateTimeInstance(
                                java.text.DateFormat.SHORT,
                                java.text.DateFormat.SHORT,
                            )
                            .format(
                                java.util.Date(
                                    ((state.getDouble("lastSuccess") + 978307200) * 1000).toLong()
                                )
                            )
        }
    }

    fun work(
        success: () -> Unit = {},
        cancellable: Boolean = false,
        recordActivity: Boolean = true,
        action: suspend () -> Unit,
    ) {
        if (busy) return
        if (recordActivity) userActivity()
        busy = true
        canCancel = cancellable
        message = null
        activeWork =
            viewModelScope.launch {
                var completed = false
                try {
                    withContext(Dispatchers.IO) { action() }
                    completed = true
                } catch (e: VaultSync.Conflicts) {
                    autoSync?.cancel()
                    conflicts = e.records
                    message = null
                } catch (e: VaultSync.PasswordConflict) {
                    autoSync?.cancel()
                    passwordConflict = true
                } catch (e: CancellationException) {
                    message = tr("操作已停止，本地修改已保留")
                } catch (e: Exception) {
                    message =
                        when (e) {
                            is WebDavClient.Failure -> {
                                if (
                                    e.code in
                                        setOf(
                                            "offline",
                                            "timeout",
                                            "service_unavailable",
                                            "rate_limited",
                                        )
                                )
                                    retrySync(e.retryAfter)
                                else automaticSyncPaused = true
                                trf("WebDAV %1\$s，本地修改已保留", e.code)
                            }
                            is javax.crypto.AEADBadTagException -> tr("密码不正确或数据已损坏，原文件已保留")
                            is IllegalArgumentException,
                            is IllegalStateException -> e.message ?: tr("数据无效，原文件已保留")
                            else -> tr("操作失败，请检查凭据、文件或网络；本地数据已保留")
                        }
                } finally {
                    refresh()
                    canCancel = false
                    busy = false
                }
                if (completed)
                    runCatching { success() }.onFailure { message = tr("操作已完成，请重新检查页面状态") }
            }
    }

    fun save(
        host: Host,
        password: String?,
        privateKey: String?,
        passphrase: String?,
        remember: Boolean,
        done: () -> Unit,
    ) =
        work({
            done()
            scheduleSync()
        }) {
            credentials.save(host, password, privateKey, passphrase, remember)
        }

    fun delete(host: Host) = work({ scheduleSync() }) { credentials.delete(host) }

    fun favorite(host: Host) = work({ scheduleSync() }) { repository.setFavorite(host) }

    fun setBackground(enabled: Boolean) {
        runCatching {
                app.backgroundEnabled = enabled
                backgroundEnabled = enabled
            }
            .onFailure { message = tr("无法启动后台会话服务，请检查通知权限和系统限制") }
    }

    fun cancelWork() {
        if (canCancel) activeWork?.cancel()
    }

    fun connect(host: Host, password: String, passphrase: String) {
        sessions.filter { !it.alive.value }.toList().forEach { closeSession(it.id) }
        if (sessions.size >= 8) {
            message = tr("最多同时保留 8 个会话，请先关闭不再使用的会话")
            return
        }
        if (!repository.unlocked) {
            message = tr("请先解锁保险库")
            return
        }
        userActivity()
        val session = SshSession(getApplication(), host)
        session.terminal.appearance(palette, cursor, blink)
        sessions.add(session)
        app.watch(session)
        runCatching { app.updateSessionService() }.onFailure { message = tr("后台保持不可用，会话仅在前台使用") }
        currentSession = session.id
        viewModelScope.launch {
            try {
                val material =
                    withContext(Dispatchers.IO) {
                        Triple(
                            password.takeIf { it.isNotEmpty() }
                                ?: repository.password(host)
                                ?: (if (!repository.exists) secrets.read(host.credentialAccount)
                                else null)
                                ?: "",
                            secrets.read(host.credentialAccount + ":key"),
                            passphrase.takeIf { it.isNotEmpty() }
                                ?: repository.keyPassphrase(host)
                                ?: (if (!repository.exists)
                                    secrets.read(host.credentialAccount + ":passphrase")
                                else null)
                                ?: "",
                        )
                    }
                session.connect(material.first, material.second, material.third) {
                    viewModelScope.launch {
                        runCatching {
                            withContext(Dispatchers.IO) { repository.markConnected(host) }
                        }
                        refresh()
                    }
                }
            } catch (e: Exception) {
                session.disconnect()
                message = tr("本机凭据不可用，请重新填写或导入私钥")
            }
        }
    }

    fun closeSession(id: String) {
        val s = sessions.firstOrNull { it.id == id } ?: return
        s.close()
        sessions.remove(s)
        runCatching { app.updateSessionService() }
        if (currentSession == id) currentSession = null
    }

    fun createVault(password: String) {
        var material: String? = null
        work({ recoveryKey = material }) {
            val saved =
                repository
                    .hosts()
                    .mapNotNull { host ->
                        secrets.read(host.credentialAccount)?.let { host.alias to it }
                    }
                    .toMap()
            val passphrases =
                repository
                    .hosts()
                    .mapNotNull { host ->
                        secrets.read(host.credentialAccount + ":passphrase")?.let {
                            host.alias to it
                        }
                    }
                    .toMap()
            val removals =
                repository
                    .hosts()
                    .flatMap { listOf(it.credentialAccount, it.credentialAccount + ":passphrase") }
                    .associateWith<String, String?> { null }
            secrets.transaction(removals) {
                material =
                    repository.create(
                        password,
                        saved,
                        passphrases,
                        requireRecoveryConfirmation = true,
                    )
            }
            if (biometrics.enrolled) biometrics.disable()
        }
    }

    fun unlock(password: String) = work({ scheduleSync() }) { repository.unlock(password) }

    fun lock() {
        if (busy) {
            val running = activeWork
            running?.cancel()
            viewModelScope.launch {
                running?.join()
                lock()
            }
            return
        }
        autoSync?.cancel()
        if (foregroundActive || !backgroundEnabled) {
            sessions.toList().forEach { it.close() }
            sessions.clear()
            runCatching { app.updateSessionService() }
        }
        join?.key?.fill(0)
        join = null
        recoveryKey = null
        conflicts = emptyList()
        passwordConflict = false
        repository.lock()
        refresh()
        currentSession = null
    }

    fun unlockWithKey(raw: ByteArray) =
        work({ scheduleSync() }) {
            try {
                repository.unlockKey(raw)
            } finally {
                raw.fill(0)
            }
        }

    fun recover(material: String, password: String) = work {
        repository.changePassword(password, material)
    }

    fun changePassword(password: String) = work { repository.changePassword(password) }

    fun rotateRecovery(password: String) {
        var material: String? = null
        work({ recoveryKey = material }) {
            material = repository.rotateRecovery(password)
            repository.requireRecoveryAcknowledgement()
        }
    }

    fun confirmJoin(preview: VaultSync.Join) =
        work(
            {
                join = null
                scheduleSync()
            },
            cancellable = true,
        ) {
            val previous = repository.vaultID
            sync.confirmJoin(preview)
            if (previous != repository.vaultID && biometrics.enrolled) biometrics.disable()
        }

    var syncEnabled by mutableStateOf(false)
        private set

    fun synchronize(
        choices: Map<String, Boolean> = emptyMap(),
        keepLocalHeader: Boolean? = null,
        automatic: Boolean = false,
    ) {
        if (busy || automatic && automaticSyncPaused) return
        if (!automatic) automaticSyncPaused = false
        work(
            success = {
                conflicts = emptyList()
                passwordConflict = false
                retrySeconds = 15
                retryAfterElapsed = 0
                syncStatus =
                    tr("已同步 · ") +
                        java.text.DateFormat.getTimeInstance(java.text.DateFormat.SHORT)
                            .format(java.util.Date())
            },
            cancellable = true,
            recordActivity = !automatic,
        ) {
            sync.synchronize(choices, keepLocalHeader)
        }
    }

    fun pauseSync() = work {
        autoSync?.cancel()
        val next = repository.snapshot()
        next.optJSONObject("sync")?.put("enabled", false)
        repository.commit(next)
    }

    fun initializeSyncTarget() =
        work(success = { synchronize() }, cancellable = true) { sync.initializeEmptyTarget() }

    private fun retrySync(serverDelay: Int) {
        autoSync?.cancel()
        val delaySeconds = maxOf(retrySeconds, serverDelay.toLong()).coerceIn(1, 3600)
        retrySeconds = (retrySeconds * 2).coerceAtMost(300)
        retryAfterElapsed = android.os.SystemClock.elapsedRealtime() + delaySeconds * 1000
        autoSync =
            viewModelScope.launch {
                delay(delaySeconds * 1000)
                if (foregroundActive && repository.unlocked && !busy) synchronize(automatic = true)
            }
    }

    private fun scheduleSync() {
        autoSync?.cancel()
        if (
            !foregroundActive ||
                !repository.exists ||
                !repository.unlocked ||
                repository.recoveryUnconfirmed
        )
            return
        if (repository.snapshot().optJSONObject("sync")?.optBoolean("enabled") != true) return
        autoSync =
            viewModelScope.launch {
                delay(1500)
                if (
                    foregroundActive &&
                        !busy &&
                        repository.unlocked &&
                        conflicts.isEmpty() &&
                        !passwordConflict &&
                        join == null &&
                        android.os.SystemClock.elapsedRealtime() >= retryAfterElapsed
                )
                    synchronize(automatic = true)
            }
    }

    fun foreground(visible: Boolean, temporarySystemUI: Boolean = false) {
        foregroundActive = visible
        lockTimer?.cancel()
        if (visible) {
            userActivity()
            scheduleSync()
        } else {
            autoSync?.cancel()
            if (!backgroundEnabled && !temporarySystemUI) {
                sessions.toList().forEach { it.close() }
                sessions.clear()
                currentSession = null
                lock()
                return
            }
            lockTimer =
                viewModelScope.launch {
                    delay(60_000)
                    lock()
                }
        }
    }

    fun saveAppearance(value: TerminalAppearance) {
        value.validate()
        theme = value.theme
        fontSize = value.fontSize
        palette = value.palette
        cursor = value.cursor
        blink = value.blink
        preferences
            .edit()
            .putString("theme", theme)
            .putFloat("fontSize", fontSize)
            .putString("palette", palette)
            .putString("cursor", cursor)
            .putBoolean("blink", blink)
            .apply()
        sessions.forEach { it.terminal.appearance(palette, cursor, blink) }
    }

    fun applyAppearance(next: String, size: Float) {
        theme = next
        fontSize = size
        preferences.edit().putString("theme", next).putFloat("fontSize", size).apply()
    }

    fun exportHosts(): ByteArray {
        check(repository.unlocked)
        return JSONObject()
            .put("version", 1)
            .put("hosts", JSONArray(hosts.map { it.json() }))
            .toString(2)
            .toByteArray()
    }

    fun importHosts(bytes: ByteArray) = work {
        require(bytes.size <= 2 * 1024 * 1024)
        val value = JsonInput.read(bytes, 2 * 1024 * 1024)
        require(value.get("version") is Int && value.getInt("version") == 1)
        val list = value.getJSONArray("hosts")
        require(list.length() <= 10000)
        val incoming = (0 until list.length()).map { Host.read(list.getJSONObject(it)) }
        incoming.forEach { it.validate() }
        val aliases = HashSet<String>()
        require(incoming.all { aliases.add(it.alias) })
        repository.importHosts(incoming)
    }

    override fun onCleared() {
        if (!app.backgroundEnabled) {
            sessions.toList().forEach { it.close() }
            sessions.clear()
        }
        join?.key?.fill(0)
        repository.lock()
    }
}
