package io.mamahuhu.ion.terminal

/** All access is serialized by TerminalBuffer. No Activity crosses JNI. */
internal object NativeTerminal {
    init {
        System.loadLibrary("ion-terminal")
    }

    external fun appearance(handle: Long, palette: Int, cursor: Int, blink: Boolean)

    external fun create(columns: Int, rows: Int): Long

    external fun destroy(handle: Long)

    external fun feed(handle: Long, bytes: ByteArray): ByteArray

    external fun frame(handle: Long): ByteArray

    external fun text(handle: Long): ByteArray

    external fun paste(handle: Long, bytes: ByteArray, confirmed: Boolean): ByteArray

    external fun resize(handle: Long, columns: Int, rows: Int)

    external fun scroll(handle: Long, delta: Int)

    external fun find(handle: Long, query: ByteArray, direction: Int): IntArray

    external fun encodeKey(handle: Long, key: Int, mods: Int): ByteArray
}

class TerminalBuffer : AutoCloseable {
    private var handle = NativeTerminal.create(80, 24)
    private var appearance: Triple<Int, Int, Boolean>? = null
    private var observer: Any? = null
    private var onChanged: (() -> Unit)? = null

    @Synchronized
    fun observe(owner: Any, callback: () -> Unit) {
        observer = owner
        onChanged = callback
    }

    @Synchronized
    fun stopObserving(owner: Any) {
        if (observer === owner) {
            observer = null
            onChanged = null
        }
    }

    @Synchronized
    fun appearance(palette: String, cursor: String, blink: Boolean) {
        val setting =
            Triple(
                when (palette) {
                    "light" -> 1
                    "navy" -> 2
                    else -> 0
                },
                when (cursor) {
                    "bar" -> 0
                    "underline" -> 2
                    else -> 1
                },
                blink,
            )
        if (handle != 0L && setting != appearance) {
            NativeTerminal.appearance(handle, setting.first, setting.second, setting.third)
            appearance = setting
            onChanged?.invoke()
        }
    }

    @Synchronized
    fun feed(bytes: ByteArray): ByteArray {
        if (handle == 0L) return byteArrayOf()
        val replies = NativeTerminal.feed(handle, bytes)
        onChanged?.invoke()
        return replies
    }

    @Synchronized fun frame() = if (handle == 0L) byteArrayOf() else NativeTerminal.frame(handle)

    @Synchronized
    fun text() = if (handle == 0L) "" else NativeTerminal.text(handle).toString(Charsets.UTF_8)

    @Synchronized
    fun resize(columns: Int, rows: Int) {
        if (handle != 0L) NativeTerminal.resize(handle, columns, rows)
    }

    @Synchronized
    fun scroll(delta: Int) {
        if (handle != 0L) NativeTerminal.scroll(handle, delta)
        onChanged?.invoke()
    }

    @Synchronized
    fun key(code: Int, mods: Int = 0) =
        if (handle == 0L) byteArrayOf() else NativeTerminal.encodeKey(handle, code, mods)

    @Synchronized
    fun paste(text: String, confirmed: Boolean = false): ByteArray =
        if (handle == 0L) byteArrayOf()
        else NativeTerminal.paste(handle, text.toByteArray(), confirmed)

    @Synchronized
    fun find(query: String, direction: Int = 1): IntArray {
        if (handle == 0L) return intArrayOf(0, 0)
        val result = NativeTerminal.find(handle, query.toByteArray(), direction)
        onChanged?.invoke()
        return result
    }

    @Synchronized
    override fun close() {
        if (handle != 0L) NativeTerminal.destroy(handle)
        handle = 0
        onChanged = null
        observer = null
    }
}
