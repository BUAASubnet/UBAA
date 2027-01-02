package cn.edu.ubaa.ubaa_flutter.notifications

import android.content.Context
import androidx.core.util.AtomicFile
import java.io.File
import org.json.JSONObject

internal class PendingReminderStore(file: File) {
    constructor(context: Context) : this(File(File(context.noBackupFilesDir, "UBAA"), "pending-reminders.json"))

    companion object {
        val LOCK = Any()
    }

    private val target = AtomicFile(file)

    private fun deleteQuietly() {
        try {
            target.delete()
        } catch (_: Exception) {
            // 忽略损坏文件清理失败，后续写入会覆盖。
        }
    }

    fun read(): JSONObject? = synchronized(LOCK) {
        if (!target.baseFile.exists()) return@synchronized null
        try {
            val json = JSONObject(target.readFully().toString(Charsets.UTF_8))
            if (json.optJSONArray("items") == null) {
                deleteQuietly()
                return@synchronized null
            }
            json
        } catch (_: Exception) {
            deleteQuietly()
            null
        }
    }

    fun write(payload: JSONObject) = synchronized(LOCK) {
        val output = target.startWrite()
        try {
            output.write(payload.toString().toByteArray())
            target.finishWrite(output)
        } catch (e: Exception) {
            target.failWrite(output)
            throw e
        }
    }

    fun clear() = synchronized(LOCK) {
        target.delete()
        check(!target.baseFile.exists()) { "提醒记录未清理" }
    }
}
