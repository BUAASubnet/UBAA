package cn.edu.ubaa.ubaa_flutter.platform

import java.io.IOException
import java.io.InputStream
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class UploadStagingTest {
    @get:Rule val cache = TemporaryFolder()

    private class Source(var remaining: Long, val fail: Boolean = false) : InputStream() {
        var closed = false
        override fun read(): Int = error("应分块读取")
        override fun read(bytes: ByteArray, offset: Int, length: Int): Int {
            assertTrue(bytes.size <= 64 * 1024)
            if (remaining == 0L) {
                if (fail) throw IOException("合成读取中断")
                return -1
            }
            val count = minOf(remaining, length.toLong()).toInt()
            remaining -= count
            return count
        }
        override fun close() { closed = true }
    }

    @Test fun singleUploadIsNotTruncatedByPrintLimit() {
        val size = 32L * 1024 * 1024 + 257
        val source = Source(size)
        val staged = stageUpload(cache.root, print = false) { source }
        assertEquals(size, staged.length())
        assertTrue(source.closed)
    }

    @Test fun printKeepsOversizeMarker() {
        val limit = 32L * 1024 * 1024 + 1
        val source = Source(limit + 4096)
        assertEquals(limit, stageUpload(cache.root, print = true) { source }.length())
        assertEquals(4096L, source.remaining)
        assertTrue(source.closed)
    }

    @Test fun closingDuringCopyReleasesInputAndDeletesPartialFile() {
        val source = Source(128 * 1024L)
        assertThrows(IllegalStateException::class.java) {
            stageUpload(cache.root, print = false, active = { source.remaining > 64 * 1024 }) { source }
        }
        assertTrue(source.closed)
        assertTrue(cache.root.listFiles()!!.isEmpty())
    }

    @Test fun failedCopyDoesNotLeavePartialFile() {
        val source = Source(12, fail = true)
        assertThrows(IOException::class.java) { stageUpload(cache.root, print = false) { source } }
        assertTrue(source.closed)
        assertTrue(cache.root.listFiles()!!.isEmpty())
    }
}
