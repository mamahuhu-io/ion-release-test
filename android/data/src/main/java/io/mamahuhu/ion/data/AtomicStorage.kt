package io.mamahuhu.ion.data

import android.util.AtomicFile
import java.io.ByteArrayOutputStream
import java.io.File

/** Older Android AtomicFile may temporarily leave only the committed .bak file. */
fun AtomicFile.hasData(): Boolean = baseFile.exists() || File(baseFile.path + ".bak").exists()

fun AtomicFile.readBounded(maximum: Int): ByteArray =
    openRead().use { input ->
        val output = ByteArrayOutputStream()
        val buffer = ByteArray(16384)
        while (true) {
            val count = input.read(buffer)
            if (count < 0) break
            require(output.size().toLong() + count <= maximum) { "数据文件超过大小限制" }
            output.write(buffer, 0, count)
        }
        output.toByteArray()
    }
