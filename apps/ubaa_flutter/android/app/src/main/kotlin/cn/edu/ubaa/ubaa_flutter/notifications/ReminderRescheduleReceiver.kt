package cn.edu.ubaa.ubaa_flutter.notifications

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

class ReminderRescheduleReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        runReminderTask { NotificationPresenter.reschedule(context) }
    }
}
