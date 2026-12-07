package io.mamahuhu.ion.platform

import android.content.Context
import io.mamahuhu.ion.data.Host
import io.mamahuhu.ion.data.VaultCrypto
import io.mamahuhu.ion.terminal.TerminalBuffer
import java.security.MessageDigest
import java.util.UUID
import kotlinx.coroutines.*
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import net.schmizz.sshj.SSHClient
import net.schmizz.sshj.common.Buffer
import net.schmizz.sshj.connection.channel.direct.Session

/** Session ownership is independent of Activity and terminal surface lifetimes. */
class SshSession(context: Context, val host: Host) : AutoCloseable {
    data class Trust(
        val endpoint: String,
        val fingerprint: String,
        val previous: String?,
        val decision: CompletableDeferred<Boolean>,
    )

    val id: String = UUID.randomUUID().toString()
    var failureType: String? = null
        private set

    @Volatile var fontSizeOverride: Float? = null
    val terminal = TerminalBuffer()
    private val _alive = MutableStateFlow(true)
    val alive = _alive.asStateFlow()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val trustStore = context.getSharedPreferences("ssh-host-keys-v1", Context.MODE_PRIVATE)
    private val _status = MutableStateFlow("准备连接")
    val status = _status.asStateFlow()
    private val _trust = MutableStateFlow<Trust?>(null)
    val trust = _trust.asStateFlow()
    private val outgoing = Channel<ByteArray>(256)
    @Volatile private var client: SSHClient? = null
    @Volatile private var shell: Session.Shell? = null
    @Volatile private var closed = false
    @Volatile private var columns = 80
    @Volatile private var rows = 24
    private var started = false

    init {
        SshCrypto.ensureProvider()
    }

    fun connect(
        password: String,
        privateKey: String? = null,
        passphrase: String = "",
        onConnected: () -> Unit = {},
    ) {
        if (closed) return
        check(!started)
        started = true
        scope.launch {
            var ssh: SSHClient? = null
            try {
                host.validate()
                if (host.authentication == "privateKey")
                    require(!privateKey.isNullOrBlank()) { "请先在本机导入私钥" }
                require(host.proxyJump.isEmpty()) { "当前移动版暂不支持跳板机" }
                _status.value = "正在连接"
                ssh = SSHClient()
                client = ssh
                ssh.connectTimeout = 15_000
                ssh.timeout = 30_000
                ssh.addHostKeyVerifier(
                    object : net.schmizz.sshj.transport.verification.HostKeyVerifier {
                        override fun findExistingAlgorithms(
                            hostname: String,
                            port: Int,
                        ): List<String> = emptyList()

                        override fun verify(
                            hostname: String,
                            port: Int,
                            publicKey: java.security.PublicKey,
                        ): Boolean =
                            if (closed) false
                            else {
                                val blob = Buffer.PlainBuffer().putPublicKey(publicKey).compactData
                                val fingerprint =
                                    "SHA256:" +
                                        VaultCrypto.encode(
                                                MessageDigest.getInstance("SHA-256").digest(blob)
                                            )
                                            .trimEnd('=')
                                val known = trustStore.getString(host.endpoint, null)
                                if (known == fingerprint) true
                                else {
                                    val decision = CompletableDeferred<Boolean>()
                                    val request = Trust(host.endpoint, fingerprint, known, decision)
                                    _trust.value = request
                                    val accepted =
                                        runBlocking {
                                            withTimeoutOrNull(60_000) { decision.await() }
                                        } == true && !closed && known == null
                                    _trust.value = null
                                    if (!accepted) false
                                    else
                                        synchronized(trustStore) {
                                            val current = trustStore.getString(host.endpoint, null)
                                            when (current) {
                                                fingerprint -> true
                                                null ->
                                                    trustStore
                                                        .edit()
                                                        .putString(host.endpoint, fingerprint)
                                                        .commit()
                                                else -> false
                                            }
                                        }
                                }
                            }
                    }
                )
                if (closed) return@launch
                ssh.connect(host.hostname, host.port)
                if (closed) return@launch
                _status.value = "正在认证"
                if (host.authentication == "privateKey") {
                    require(!privateKey.isNullOrBlank()) { "请先在本机导入私钥" }
                    val provider =
                        ssh.loadKeys(
                            privateKey,
                            null,
                            net.schmizz.sshj.userauth.password.PasswordUtils.createOneOff(
                                passphrase.toCharArray()
                            ),
                        )
                    ssh.authPublickey(host.username, provider)
                } else ssh.authPassword(host.username, password)
                ensureActive()
                ssh.timeout = 0
                ssh.connection.keepAlive.keepAliveInterval = 30
                val channel = ssh.startSession()
                channel.allocatePTY("xterm-256color", columns, rows, 0, 0, emptyMap())
                val active = channel.startShell()
                shell = active
                _status.value = "已连接"
                onConnected()
                val writer = launch {
                    try {
                        for (bytes in outgoing) {
                            active.outputStream.write(bytes)
                            active.outputStream.flush()
                        }
                    } catch (cancelled: CancellationException) {
                        throw cancelled
                    } catch (_: Exception) {
                        _status.value = "发送失败，连接已停止"
                        closed = true
                        _alive.value = false
                        runCatching { ssh.close() }
                    }
                }
                try {
                    val chunk = ByteArray(32768)
                    while (isActive && !closed) {
                        val count = active.inputStream.read(chunk)
                        if (count < 0) break
                        val replies = terminal.feed(chunk.copyOf(count))
                        if (replies.isNotEmpty()) outgoing.send(replies)
                    }
                    _status.value = "会话已结束"
                } finally {
                    writer.cancel()
                    active.close()
                    channel.close()
                }
            } catch (error: CancellationException) {
                _status.value = "已断开"
            } catch (error: Exception) {
                failureType =
                    error.javaClass.simpleName + "/" + (error.cause?.javaClass?.simpleName ?: "")
                if (!closed)
                    _status.value =
                        when {
                            error is IllegalArgumentException -> error.message ?: "连接参数无效"
                            error is net.schmizz.sshj.userauth.UserAuthException ->
                                "认证失败，请检查密码、私钥或口令"
                            _trust.value != null -> "主机密钥未确认，连接已停止"
                            else -> "连接中断或无法连接，请检查地址、网络及主机密钥"
                        }
            } finally {
                closed = true
                outgoing.close()
                _alive.value = false
                _trust.value?.decision?.complete(false)
                _trust.value = null
                shell = null
                runCatching { ssh?.close() }
                client = null
            }
        }
    }

    fun send(bytes: ByteArray) {
        if (bytes.isEmpty() || closed || shell == null) return
        if (outgoing.trySend(bytes).isFailure) {
            _status.value = "发送队列已满，连接已停止，未继续发送"
            disconnect()
        }
    }

    fun resize(cols: Int, lines: Int) {
        columns = cols
        rows = lines
        scope.launch { runCatching { shell?.changeWindowDimensions(cols, lines, 0, 0) } }
    }

    fun disconnect() {
        if (closed) return
        closed = true
        _alive.value = false
        _trust.value?.decision?.complete(false)
        outgoing.close()
        _status.value = "已断开"
        // Closing the transport unblocks a pending connect/read; do not wait on the UI thread.
        CoroutineScope(Dispatchers.IO).launch {
            runCatching { client?.close() }
            scope.cancel()
        }
    }

    override fun close() {
        disconnect()
        scope.cancel()
        terminal.close()
    }
}
