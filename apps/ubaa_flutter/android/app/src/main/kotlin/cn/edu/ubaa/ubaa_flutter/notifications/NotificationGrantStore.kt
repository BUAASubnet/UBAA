package cn.edu.ubaa.ubaa_flutter.notifications

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.AtomicFile
import java.io.ByteArrayOutputStream
import java.io.File
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * 后台通知授权包硬件密封存储（专供 `<config_dir>/accounts/<id>/notification-grant.enc`，与小组件完全解耦）。
 * 使用 AndroidKeyStore AES-256-GCM + AtomicFile 原子落盘，AAD 绑定版本与账号 ID。
 */
class NotificationGrantStore {
    private fun keyStore(): KeyStore = KeyStore.getInstance(KEYSTORE_PROVIDER).apply { load(null) }

    private fun getOrCreateKey(alias: String): SecretKey {
        val existing = keyStore().getKey(alias, null) as? SecretKey
        if (existing != null) return existing
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, KEYSTORE_PROVIDER)
            .apply {
                init(
                    KeyGenParameterSpec.Builder(
                            alias,
                            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
                        )
                        .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                        .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                        .setKeySize(256)
                        .build()
                )
            }
            .generateKey()
    }

    fun write(accountId: String, file: File, plaintext: ByteArray) = synchronized(LOCK) {
        val alias = keyAlias(accountId)
        check(plaintext.size <= LIMIT) { "通知授权包超过大小限制" }
        val parent = file.parentFile
        check(parent != null && (parent.isDirectory || parent.mkdirs())) { "通知授权目录不可用" }
        val sealed = seal(getOrCreateKey(alias), accountId, plaintext)
        val target = AtomicFile(file)
        val output = target.startWrite()
        try {
            output.write(sealed)
            target.finishWrite(output)
        } catch (e: Exception) {
            target.failWrite(output)
            throw e
        }
        applyPrivatePermissions(file)
    }

    fun read(accountId: String, file: File): ByteArray? = synchronized(LOCK) {
        val alias = keyAlias(accountId)
        val target = AtomicFile(file)
        if (!target.baseFile.exists()) return null
        val key = keyStore().getKey(alias, null) as? SecretKey ?: return null
        val bytes =
            target.openRead().use { stream ->
                val out = ByteArrayOutputStream()
                val buffer = ByteArray(8192)
                while (true) {
                    val n = stream.read(buffer)
                    if (n < 0) break
                    check(out.size() + n <= LIMIT + ENVELOPE_OVERHEAD) { "通知授权密文超限" }
                    out.write(buffer, 0, n)
                }
                out.toByteArray()
            }
        return open(key, accountId, bytes)
    }

    fun delete(accountId: String, file: File) = synchronized(LOCK) {
        val alias = keyAlias(accountId)
        var failure: Throwable? = null
        try {
            val ks = keyStore()
            if (ks.containsAlias(alias)) {
                ks.deleteEntry(alias)
            }
        } catch (e: Throwable) {
            failure = e
        }
        try {
            AtomicFile(file).delete()
            check(!file.exists()) { "通知授权文件未清理" }
        } catch (e: Throwable) {
            if (failure == null) failure = e else failure.addSuppressed(e)
        }
        if (failure != null) throw failure
    }

    companion object {
        private val LOCK = Any()
        private const val KEYSTORE_PROVIDER = "AndroidKeyStore"
        private const val ALIAS_PREFIX = "ubaa.notification.grant.v1."
        private const val AAD_PREFIX = "ubaa.notification.grant.v1:"
        private const val VERSION: Byte = 1
        private const val IV_SIZE = 12
        private const val TAG_SIZE = 16
        private const val TAG_BITS = TAG_SIZE * 8
        private const val MIN_ENVELOPE_SIZE = 1 + IV_SIZE + TAG_SIZE
        private const val ENVELOPE_OVERHEAD = 64
        private const val LIMIT = 1 * 1024 * 1024

        private fun validateAccountId(accountId: String) {
            require(
                accountId.isNotBlank() &&
                    accountId.length <= 128 &&
                    !accountId.contains(':') &&
                    !accountId.contains('/') &&
                    !accountId.contains('\\'),
            ) { "无效账号标识" }
        }

        internal fun keyAlias(accountId: String): String {
            validateAccountId(accountId)
            return "$ALIAS_PREFIX$accountId"
        }

        internal fun aad(accountId: String): ByteArray {
            validateAccountId(accountId)
            return "$AAD_PREFIX$accountId".toByteArray(Charsets.UTF_8)
        }

        internal fun seal(key: SecretKey, accountId: String, plaintext: ByteArray): ByteArray {
            val associated = aad(accountId)
            check(plaintext.size <= LIMIT) { "通知授权包超过大小限制" }
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, key)
            val iv = cipher.iv
            check(iv != null && iv.size == IV_SIZE) { "无效 GCM IV" }
            cipher.updateAAD(associated)
            val ciphertextAndTag = cipher.doFinal(plaintext)
            val output = ByteArray(1 + IV_SIZE + ciphertextAndTag.size)
            output[0] = VERSION
            System.arraycopy(iv, 0, output, 1, IV_SIZE)
            System.arraycopy(ciphertextAndTag, 0, output, 1 + IV_SIZE, ciphertextAndTag.size)
            return output
        }

        internal fun open(key: SecretKey, accountId: String, bytes: ByteArray): ByteArray {
            val associated = aad(accountId)
            check(bytes.size >= MIN_ENVELOPE_SIZE && bytes.size <= LIMIT + ENVELOPE_OVERHEAD) {
                "无效通知授权密文长度"
            }
            check(bytes[0] == VERSION) { "不支持的通知授权密文版本" }
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(
                Cipher.DECRYPT_MODE,
                key,
                GCMParameterSpec(TAG_BITS, bytes, 1, IV_SIZE),
            )
            cipher.updateAAD(associated)
            return cipher.doFinal(bytes, 1 + IV_SIZE, bytes.size - 1 - IV_SIZE)
        }

        private fun applyPrivatePermissions(file: File) {
            file.setReadable(false, false)
            file.setReadable(true, true)
            file.setWritable(false, false)
            file.setWritable(true, true)
            file.setExecutable(false, false)
        }
    }
}
