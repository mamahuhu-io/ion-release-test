package io.mamahuhu.ion.platform

import android.os.SystemClock
import io.mamahuhu.ion.data.VaultCrypto
import io.mamahuhu.ion.terminal.ProductNative
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.TimeUnit
import kotlin.coroutines.coroutineContext
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import okhttp3.Credentials
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONArray
import org.json.JSONObject

class WebDavClient(network: OkHttpClient = OkHttpClient()) {
    data class Result(
        val present: Boolean,
        val bytes: ByteArray,
        val revision: ByteArray,
        val binding: String,
    )

    class Failure(val code: String, val flags: Int, val retryAfter: Int) :
        Exception("WebDAV: $code")

    private val client =
        network
            .newBuilder()
            .followRedirects(false)
            .followSslRedirects(false)
            .retryOnConnectionFailure(false)
            .connectTimeout(15, TimeUnit.SECONDS)
            .readTimeout(30, TimeUnit.SECONDS)
            .build()

    suspend fun execute(
        target: JSONObject,
        password: String,
        kind: Int,
        ciphertext: ByteArray = byteArrayOf(),
        revision: ByteArray = byteArrayOf(),
    ): Result =
        withContext(Dispatchers.IO) {
            val handle =
                ProductNative.davCreate(
                    kind,
                    target.toString().toByteArray(),
                    ciphertext,
                    revision,
                    VaultCrypto.random(32),
                    SystemClock.elapsedRealtime(),
                )
            try {
                val info = ProductNative.davTarget(handle)
                check(info.size >= 64)
                val base = info.copyOfRange(0, info.size - 64).toString(Charsets.UTF_8).toHttpUrl()
                val binding = info.copyOfRange(info.size - 64, info.size).toString(Charsets.UTF_8)
                while (true) {
                    coroutineContext.ensureActive()
                    val packet =
                        ByteBuffer.wrap(
                                ProductNative.davNext(handle, SystemClock.elapsedRealtime())
                            )
                            .order(ByteOrder.LITTLE_ENDIAN)
                    val action = packet.long.toInt()
                    val method = packet.long.toInt()
                    val flags = packet.long.toInt()
                    val retry = packet.long.toInt()
                    val requestID = packet.long
                    val deadline = packet.long
                    val limit = packet.long
                    fun field(): ByteArray {
                        val length = packet.long
                        check(length >= 0 && length <= packet.remaining())
                        return ByteArray(length.toInt()).also(packet::get)
                    }
                    val urlBytes = field()
                    val headerBytes = field()
                    val body = field()
                    val version = field()
                    val error = field()
                    if (action == 2)
                        return@withContext Result(flags and 1 != 0, body, version, binding)
                    if (action == 3) throw Failure(error.toString(Charsets.UTF_8), flags, retry)
                    check(action == 1)
                    val url = urlBytes.toString(Charsets.UTF_8).toHttpUrl()
                    check(
                        url.scheme == "https" &&
                            url.host == base.host &&
                            url.port == base.port &&
                            url.username.isEmpty() &&
                            url.password.isEmpty()
                    )
                    val methods =
                        listOf(
                            "",
                            "PROPFIND",
                            "MKCOL",
                            "GET",
                            "PUT",
                            "MOVE",
                            "DELETE",
                            "LOCK",
                            "UNLOCK",
                        )
                    val name = methods.getOrNull(method) ?: error("Invalid DAV method")
                    val builder = Request.Builder().url(url)
                    val headers = JSONArray(headerBytes.toString(Charsets.UTF_8))
                    for (i in 0 until headers.length()) {
                        val pair = headers.getJSONArray(i)
                        check(!pair.getString(0).equals("Authorization", true))
                        builder.addHeader(pair.getString(0), pair.getString(1))
                    }
                    builder.header(
                        "Authorization",
                        Credentials.basic(target.getString("username"), password, Charsets.UTF_8),
                    )
                    builder.method(
                        name,
                        if (name in listOf("GET", "HEAD")) null else body.toRequestBody(),
                    )
                    val timeout = (deadline - SystemClock.elapsedRealtime()).coerceIn(1, 120_000)
                    val call =
                        client
                            .newBuilder()
                            .callTimeout(timeout, TimeUnit.MILLISECONDS)
                            .build()
                            .newCall(builder.build())
                    val response =
                        try {
                            fetch(call, limit)
                        } catch (error: Exception) {
                            call.cancel()
                            coroutineContext.ensureActive()
                            val code =
                                when (error) {
                                    is javax.net.ssl.SSLException -> 3
                                    is java.net.SocketTimeoutException -> 2
                                    is java.net.UnknownHostException,
                                    is java.net.ConnectException -> 1
                                    is IllegalArgumentException -> 5
                                    else -> 6
                                }
                            ProductNative.davSupply(
                                handle,
                                requestID,
                                SystemClock.elapsedRealtime(),
                                0,
                                code,
                                "[]".toByteArray(),
                                byteArrayOf(),
                            )
                            continue
                        }
                    coroutineContext.ensureActive()
                    ProductNative.davSupply(
                        handle,
                        requestID,
                        SystemClock.elapsedRealtime(),
                        response.status,
                        0,
                        response.headers,
                        response.body,
                    )
                }
                @Suppress("UNREACHABLE_CODE") error("WebDAV operation ended")
            } finally {
                ProductNative.davDestroy(handle)
            }
        }

    private data class HttpResult(val status: Int, val headers: ByteArray, val body: ByteArray)

    private suspend fun fetch(call: okhttp3.Call, limit: Long): HttpResult =
        kotlinx.coroutines.suspendCancellableCoroutine { continuation ->
            continuation.invokeOnCancellation { call.cancel() }
            call.enqueue(
                object : okhttp3.Callback {
                    override fun onFailure(call: okhttp3.Call, error: java.io.IOException) {
                        if (continuation.isActive)
                            continuation.resumeWith(kotlin.Result.failure(error))
                    }

                    override fun onResponse(call: okhttp3.Call, response: okhttp3.Response) {
                        try {
                            response.use {
                                require(it.headers.byteCount() <= 64 * 1024)
                                val pairs = JSONArray()
                                for (i in 0 until it.headers.size) pairs.put(
                                    JSONArray().put(it.headers.name(i)).put(it.headers.value(i))
                                )
                                val output = ByteArrayOutputStream()
                                val stream = it.body?.byteStream()
                                val chunk = ByteArray(16384)
                                if (stream != null)
                                    while (continuation.isActive) {
                                        val count = stream.read(chunk)
                                        if (count < 0) break
                                        require(output.size().toLong() + count <= limit)
                                        output.write(chunk, 0, count)
                                    }
                                if (continuation.isActive)
                                    continuation.resumeWith(
                                        kotlin.Result.success(
                                            HttpResult(
                                                it.code,
                                                pairs.toString().toByteArray(),
                                                output.toByteArray(),
                                            )
                                        )
                                    )
                            }
                        } catch (error: Exception) {
                            call.cancel()
                            if (continuation.isActive)
                                continuation.resumeWith(kotlin.Result.failure(error))
                        }
                    }
                }
            )
        }
}
