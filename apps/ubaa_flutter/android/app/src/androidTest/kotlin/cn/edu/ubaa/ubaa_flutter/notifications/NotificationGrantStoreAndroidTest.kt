package cn.edu.ubaa.ubaa_flutter.notifications

import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.runner.AndroidJUnit4
import java.io.File
import java.security.KeyStore
import javax.crypto.AEADBadTagException
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class NotificationGrantStoreAndroidTest {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext
    private val store = NotificationGrantStore()

    @Test
    fun writeReadTamperAndDeleteRevokesKeyAndFile() {
        val accountId = "synthetic-" + java.util.UUID.randomUUID().toString().replace("-", "")
        val otherAccountId = "other-$accountId"
        val dir = File(context.cacheDir, "grant-store-$accountId")
        val file = File(File(dir, "accounts/$accountId"), "notification-grant.enc")
        val otherFile = File(File(dir, "accounts/$otherAccountId"), "notification-grant.enc")
        val payload = """{"grant":1,"token":"synthetic"}""".toByteArray(Charsets.UTF_8)
        try {
            assertNull(store.read(accountId, file))
            // 缺失文件与密钥时 delete 幂等成功。
            store.delete(accountId, file)

            store.write(accountId, file, payload)
            assertTrue(file.isFile)
            val raw = file.readBytes()
            assertEquals(1.toByte(), raw[0])
            assertFalse(String(raw, Charsets.ISO_8859_1).contains("synthetic"))
            assertArrayEquals(payload, store.read(accountId, file))

            // 跨账号 AAD 校验失败（先为另一账号建立独立密钥）；密文篡改校验失败。
            store.write(otherAccountId, otherFile, """{"grant":1}""".toByteArray(Charsets.UTF_8))
            assertTrue(runCatching { store.read(otherAccountId, file) }.exceptionOrNull() is AEADBadTagException)
            val tampered = raw.copyOf().apply { this[lastIndex] = (this[lastIndex].toInt() xor 1).toByte() }
            file.writeBytes(tampered)
            assertTrue(runCatching { store.read(accountId, file) }.exceptionOrNull() is AEADBadTagException)

            // delete 同时删除文件并吊销 AndroidKeyStore 密钥别名。
            store.delete(accountId, file)
            assertFalse(file.exists())
            assertNull(store.read(accountId, file))
            val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
            assertFalse(ks.containsAlias(NotificationGrantStore.keyAlias(accountId)))
            // 重复 delete 幂等。
            store.delete(accountId, file)
        } finally {
            runCatching { store.delete(accountId, file) }
            runCatching { store.delete(otherAccountId, otherFile) }
            dir.deleteRecursively()
        }
    }
}
