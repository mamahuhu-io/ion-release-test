package io.mamahuhu.ion.terminal

/** Ciphertext-only DAV ABI and secret-free metadata rules. Serialize each operation. */
object ProductNative {
    init {
        System.loadLibrary("ion-terminal")
    }

    external fun davCreate(
        kind: Int,
        target: ByteArray,
        ciphertext: ByteArray,
        revision: ByteArray,
        nonce: ByteArray,
        now: Long,
    ): Long

    external fun davTarget(handle: Long): ByteArray

    external fun davNext(handle: Long, now: Long): ByteArray

    external fun davSupply(
        handle: Long,
        requestID: Long,
        now: Long,
        status: Int,
        error: Int,
        headers: ByteArray,
        body: ByteArray,
    )

    external fun davDestroy(handle: Long)

    external fun rules(kind: Int, input: ByteArray): ByteArray
}
