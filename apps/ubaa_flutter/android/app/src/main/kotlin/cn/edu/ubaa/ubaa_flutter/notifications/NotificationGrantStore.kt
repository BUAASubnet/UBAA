package cn.edu.ubaa.ubaa_flutter.notifications

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import cn.edu.ubaa.ubaa_flutter.BridgeRuntime
import java.io.File
import java.security.KeyStore
import java.security.MessageDigest
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

internal data class SealedGrantRead(
    val plaintext: ByteArray,
    val sealedSha256Hex: String,
)

internal interface SealedGrantFileIo {
    fun read(configDir: String, accountId: String): ByteArray?
    fun write(configDir: String, accountId: String, sealed: ByteArray): Boolean
    fun delete(configDir: String, accountId: String): Boolean
}

private object NativeSealedGrantFileIo : SealedGrantFileIo {
    override fun read(configDir: String, accountId: String): ByteArray? =
        BridgeRuntime.readSealedGrant(configDir, accountId)

    override fun write(configDir: String, accountId: String, sealed: ByteArray): Boolean =
        BridgeRuntime.writeSealedGrant(configDir, accountId, sealed)

    override fun delete(configDir: String, accountId: String): Boolean =
        BridgeRuntime.deleteSealedGrant(configDir, accountId)
}

/**
 * 后台通知授权包密封存储（专供 `<config_dir>/accounts/<id>/notification-grant.enc`，与小组件完全解耦）。
 * 使用 AndroidKeyStore AES-256-GCM 密封，并通过 Rust JNI 共享 `.notification-grant.lock` 的 `flock(2)` 文件锁。
 */
class NotificationGrantStore internal constructor(
    private val fileIo: SealedGrantFileIo,
) {
    constructor() : this(NativeSealedGrantFileIo)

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

    private fun grantLocation(file: File): Pair<String, String>? {
        val accountDir = file.parentFile ?: return null
        val accountsDir = accountDir.parentFile ?: return null
        val configDir = accountsDir.parentFile ?: return null
        if (accountsDir.name != "accounts" || accountDir.name.isBlank()) return null
        return configDir.absolutePath to accountDir.name
    }

    fun write(accountId: String, file: File, plaintext: ByteArray) = synchronized(BackgroundPollScheduler.LOCK) {
        val alias = keyAlias(accountId)
        check(plaintext.size <= LIMIT) { "通知授权包超过大小限制" }
        val (configDir, fileAccountId) = grantLocation(file) ?: error("通知授权文件路径无效")
        val sealed = seal(getOrCreateKey(alias), accountId, plaintext)
        check(fileIo.write(configDir, fileAccountId, sealed)) { "通知授权文件写入失败" }
    }

    fun read(accountId: String, file: File): ByteArray? = readWithSha256(accountId, file)?.plaintext

    internal fun readWithSha256(accountId: String, file: File): SealedGrantRead? =
        synchronized(BackgroundPollScheduler.LOCK) {
            val alias = keyAlias(accountId)
            val (configDir, fileAccountId) = grantLocation(file) ?: return@synchronized null
            val bytes = fileIo.read(configDir, fileAccountId) ?: return@synchronized null
            check(bytes.size <= LIMIT + ENVELOPE_OVERHEAD) { "通知授权密文超限" }
            val digest = sha256Hex(bytes)
            val key = keyStore().getKey(alias, null) as? SecretKey
                ?: return@synchronized null
            val plaintext = open(key, accountId, bytes)
            SealedGrantRead(plaintext = plaintext, sealedSha256Hex = digest)
        }

    internal fun readSealedSha256Hex(file: File): String? =
        synchronized(BackgroundPollScheduler.LOCK) {
            val (configDir, fileAccountId) = grantLocation(file) ?: return@synchronized null
            val bytes = fileIo.read(configDir, fileAccountId) ?: return@synchronized null
            check(bytes.size <= LIMIT + ENVELOPE_OVERHEAD) { "通知授权密文超限" }
            sha256Hex(bytes)
        }

    fun delete(accountId: String, file: File) = synchronized(BackgroundPollScheduler.LOCK) {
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
            val location = grantLocation(file)
            if (location != null) {
                check(fileIo.delete(location.first, location.second)) { "通知授权文件未清理" }
            } else if (file.exists()) {
                check(file.delete()) { "通知授权文件未清理" }
            }
        } catch (e: Throwable) {
            if (failure == null) failure = e else failure.addSuppressed(e)
        }
        if (failure != null) throw failure
    }

    companion object {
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

        internal fun sha256Hex(bytes: ByteArray): String {
            val digest = MessageDigest.getInstance("SHA-256").digest(bytes)
            val sb = StringBuilder(digest.size * 2)
            for (b in digest) {
                val v = b.toInt() and 0xff
                sb.append(HEX_CHARS[v ushr 4])
                sb.append(HEX_CHARS[v and 0x0f])
            }
            return sb.toString()
        }

        private val HEX_CHARS = "0123456789abcdef".toCharArray()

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
    }
}
