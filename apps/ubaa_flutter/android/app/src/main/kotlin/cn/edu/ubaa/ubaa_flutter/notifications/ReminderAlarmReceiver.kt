package cn.edu.ubaa.ubaa_flutter.notifications

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log

class ReminderAlarmReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val id = intent.getStringExtra("id") ?: return
        runReminderTask { NotificationPresenter.fire(context, id) }
    }
}

internal fun BroadcastReceiver.runReminderTask(task: () -> Unit) {
    val pending = goAsync()
    NotificationPresenter.executor.execute {
        try {
            task()
        } catch (_: Exception) {
            Log.e("UBAA", "系统提醒处理失败")
        } finally {
            pending.finish()
        }
    }
}
