package cn.edu.ubaa.ubaa_flutter.notifications

import java.io.File
import javax.crypto.AEADBadTagException
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

internal object LocalSealedGrantFileIo : SealedGrantFileIo {
    private fun grantFile(configDir: String, accountId: String): File =
        BackgroundPollScheduler.grantFile(configDir, accountId)

    override fun read(configDir: String, accountId: String): ByteArray? {
        val file = grantFile(configDir, accountId)
        return if (file.isFile) file.readBytes() else null
    }

    override fun write(configDir: String, accountId: String, sealed: ByteArray): Boolean {
        val file = grantFile(configDir, accountId)
        val parent = file.parentFile ?: return false
        if (!parent.isDirectory && !parent.mkdirs()) return false
        val tmp = File(parent, "${file.name}.tmp")
        tmp.writeBytes(sealed)
        if (!tmp.renameTo(file)) {
            file.writeBytes(sealed)
            tmp.delete()
        }
        return true
    }

    override fun delete(configDir: String, accountId: String): Boolean {
        val file = grantFile(configDir, accountId)
        return !file.exists() || file.delete()
    }
}

class NotificationGrantStoreTest {
    @get:Rule val folder = TemporaryFolder()

    private fun randomKey(): SecretKey =
        KeyGenerator.getInstance("AES").apply { init(256) }.generateKey()

    @Test
    fun sealAndOpenRoundtripAndEnvelopeLayout() {
        val key = randomKey()
        val plaintext = """{"generation":3,"dbKey":"synthetic"}""".toByteArray(Charsets.UTF_8)
        val sealedA = NotificationGrantStore.seal(key, "acc-1", plaintext)
        val sealedB = NotificationGrantStore.seal(key, "acc-1", plaintext)

        assertEquals(1.toByte(), sealedA[0])
        assertEquals(1 + 12 + plaintext.size + 16, sealedA.size)
        assertNotEquals(
            sealedA.copyOfRange(1, 13).toList(),
            sealedB.copyOfRange(1, 13).toList(),
        )
        assertArrayEquals(plaintext, NotificationGrantStore.open(key, "acc-1", sealedA))
        assertArrayEquals(plaintext, NotificationGrantStore.open(key, "acc-1", sealedB))
    }

    @Test
    fun rejectsWrongAccountAadAndTamperedEnvelope() {
        val key = randomKey()
        val plaintext = "synthetic-grant".toByteArray(Charsets.UTF_8)
        val sealed = NotificationGrantStore.seal(key, "acc-a", plaintext)

        assertThrows(AEADBadTagException::class.java) {
            NotificationGrantStore.open(key, "acc-b", sealed)
        }

        val flippedTag = sealed.copyOf().apply { this[lastIndex] = (this[lastIndex].toInt() xor 1).toByte() }
        assertThrows(AEADBadTagException::class.java) {
            NotificationGrantStore.open(key, "acc-a", flippedTag)
        }

        val wrongVersion = sealed.copyOf().apply { this[0] = 2 }
        assertThrows(IllegalStateException::class.java) {
            NotificationGrantStore.open(key, "acc-a", wrongVersion)
        }

        assertThrows(IllegalStateException::class.java) {
            NotificationGrantStore.open(key, "acc-a", sealed.copyOf(28))
        }
    }

    @Test
    fun keyAliasAndAccountValidation() {
        assertEquals("ubaa.notification.grant.v1.0123abcd", NotificationGrantStore.keyAlias("0123abcd"))
        assertEquals("ubaa.notification.grant.v1:0123abcd", String(NotificationGrantStore.aad("0123abcd"), Charsets.UTF_8))
        for (bad in listOf("", "  ", "a:b", "a/b", "a\\b", "x".repeat(129))) {
            assertThrows(IllegalArgumentException::class.java) {
                NotificationGrantStore.keyAlias(bad)
            }
        }
    }

    @Test
    fun readSealedSha256HexMatchesExactSealedBytesAndHandlesMissingFile() {
        val store = NotificationGrantStore(LocalSealedGrantFileIo)
        val file = File(folder.root, "accounts/0123abcd/notification-grant.enc")
        assertNull(store.readSealedSha256Hex(file))

        file.parentFile!!.mkdirs()
        val sealed = "sealed".toByteArray(Charsets.UTF_8)
        file.writeBytes(sealed)
        // SHA-256("sealed") = c9d0036bed6744bcdf692fc980d8717d7e5f5a4f4e8266b4a84982602fb1cd09
        val expected = "c9d0036bed6744bcdf692fc980d8717d7e5f5a4f4e8266b4a84982602fb1cd09"
        assertEquals(expected, NotificationGrantStore.sha256Hex(sealed))
        assertEquals(expected, store.readSealedSha256Hex(file))
    }
}
