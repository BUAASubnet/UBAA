package cn.edu.ubaa.ubaa_flutter.widgets

import android.content.Context
import android.util.AtomicFile
import java.io.ByteArrayOutputStream
import java.io.File
import java.security.KeyStore
import java.util.UUID
import org.json.JSONObject

/** 组件副本以沙盒原子明文 JSON 存于 noBackupFilesDir/UBAA/schedule-widgets.json，内嵌周次选择。 */
internal object WidgetStore {
    private const val LEGACY_ALIAS = "ubaa.schedule.widgets.v1"
    private const val LEGACY_FILE = "schedule-widgets.enc"
    private const val FILE_NAME = "schedule-widgets.json"
    private const val LIMIT = 4 * 1024 * 1024

    @Volatile
    var accountGeneration = Any()
        private set

    @Volatile
    private var legacyKeyCleaned = false

    private fun file(context: Context) =
        AtomicFile(File(File(context.noBackupFilesDir, "UBAA"), FILE_NAME))

    private fun cleanupLegacy(context: Context) {
        val legacy = File(context.noBackupFilesDir, LEGACY_FILE)
        try {
            AtomicFile(legacy).delete()
        } catch (_: Exception) {
        }
        if (!legacyKeyCleaned) {
            val cleaned = runCatching {
                val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
                if (ks.containsAlias(LEGACY_ALIAS)) {
                    ks.deleteEntry(LEGACY_ALIAS)
                }
            }.isSuccess
            if (cleaned) legacyKeyCleaned = true
        }
    }

    private fun revoke(context: Context) {
        accountGeneration = Any()
        cleanupLegacy(context)
        val target = file(context)
        target.delete()
        check(!target.baseFile.exists()) { "组件副本未清理" }
    }

    @Synchronized
    fun read(context: Context): JSONObject? {
        cleanupLegacy(context)
        val target = file(context)
        if (!target.baseFile.exists()) return null
        val bytes =
            target.openRead().use { stream ->
                val out = ByteArrayOutputStream()
                val buffer = ByteArray(8192)
                while (true) {
                    val n = stream.read(buffer)
                    if (n < 0) break
                    check(out.size() + n <= LIMIT)
                    out.write(buffer, 0, n)
                }
                out.toByteArray()
            }
        return JSONObject(String(bytes, Charsets.UTF_8))
    }

    fun publication(context: Context): WidgetPublication = try {
        val state = read(context)
        if (state == null || !state.has("snapshot")) {
            WidgetPublication.Missing
        } else {
            val snapshot = parseWidgetSnapshot(state.getJSONObject("snapshot"))
            check(snapshot.owner == state.getString("owner"))
            WidgetPublication.Available(snapshot, state.optJSONObject("choices"))
        }
    } catch (_: Exception) {
        WidgetPublication.Unreadable
    }

    @Synchronized
    private fun write(context: Context, value: JSONObject) {
        cleanupLegacy(context)
        val plain = value.toString().toByteArray(Charsets.UTF_8)
        check(plain.size <= LIMIT)
        val target = file(context)
        val parent = target.baseFile.parentFile
        check(parent != null && (parent.isDirectory || parent.mkdirs())) { "组件目录不可用" }
        val output = target.startWrite()
        try {
            output.write(plain)
            target.finishWrite(output)
        } catch (e: Exception) {
            target.failWrite(output)
            throw e
        }
    }

    @Synchronized
    fun begin(context: Context, owner: String?): String {
        val scope = UUID.randomUUID().toString()
        if (owner == null) {
            revoke(context)
            return scope
        }
        require(owner.isNotBlank() && owner.length <= 128)
        val old = try {
            read(context)
        } catch (_: Exception) {
            null
        }
        val state = if (old != null && old.optString("owner") == owner) old else {
            revoke(context)
            JSONObject().put("owner", owner)
        }
        state.put("scope", scope)
        write(context, state)
        return scope
    }

    @Synchronized
    fun publish(context: Context, scope: String, snapshot: JSONObject): Boolean {
        val parsed = parseWidgetSnapshot(snapshot)
        val state = read(context) ?: return false
        if (state.optString("scope") != scope || state.optString("owner") != parsed.owner)
            return false
        state.put("snapshot", snapshot)
        write(context, state)
        return true
    }

    @Synchronized
    fun select(context: Context, id: Int, owner: String, anchor: String, term: String, week: Int) {
        val state = read(context) ?: return
        if (state.optString("owner") != owner) return
        val choices = state.optJSONObject("choices") ?: JSONObject()
        choices.put(
            id.toString(),
            JSONObject().put("anchor", anchor).put("term", term).put("week", week),
        )
        state.put("choices", choices)
        write(context, state)
    }

    @Synchronized
    fun remove(context: Context, ids: IntArray) {
        val state = read(context) ?: return
        ids.forEach { state.optJSONObject("choices")?.remove(it.toString()) }
        write(context, state)
    }
}
