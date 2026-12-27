package cn.edu.ubaa.ubaa_flutter.platform

import java.io.File
import java.io.InputStream

/** 云打印多读一个字节供 Core 判定超限。云盘和作业必须交付完整文件。 */
internal fun stageUpload(
    cache: File,
    print: Boolean,
    active: () -> Boolean = { true },
    open: () -> InputStream,
): File {
    val file = File.createTempFile("ubaa-", ".upload", cache)
    try {
        open().use { input ->
            file.outputStream().use { output ->
                val chunk = ByteArray(64 * 1024)
                var remaining = if (print) 32L * 1024 * 1024 + 1 else Long.MAX_VALUE
                while (remaining > 0) {
                    check(active())
                    val count = input.read(chunk, 0, minOf(chunk.size.toLong(), remaining).toInt())
                    if (count == -1) break
                    check(count > 0)
                    output.write(chunk, 0, count)
                    remaining -= count
                }
            }
        }
        return file
    } catch (error: Exception) {
        file.delete()
        throw error
    }
}
