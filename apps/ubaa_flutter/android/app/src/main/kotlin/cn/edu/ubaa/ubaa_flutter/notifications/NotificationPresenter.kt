package cn.edu.ubaa.ubaa_flutter.notifications

import android.app.AlarmManager
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import androidx.core.app.NotificationCompat
import cn.edu.ubaa.ubaa_flutter.MainActivity
import cn.edu.ubaa.ubaa_flutter.widgets.APP_LAUNCH_LINK
import java.net.URLEncoder
import java.util.concurrent.Executors
import org.json.JSONArray
import org.json.JSONObject

internal object NotificationPresenter {
    internal val executor = Executors.newSingleThreadExecutor()
    internal const val MAX_LOCAL_REMINDERS = 64
    internal const val EARLY_FIRE_TOLERANCE_MS = 5_000L
    internal const val PUBLIC_TITLE = "UBAA"
    internal const val PUBLIC_BODY = "有新通知，解锁后查看详情"
    private const val FLAGS = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE

    internal data class NotificationContent(
        val id: String,
        val code: Int,
        val channel: String,
        val title: String,
        val body: String,
        val deepLink: String,
        val visibility: Int,
        val publicTitle: String,
        val publicBody: String,
    )

    // 完整 id 同时用作 PendingIntent data URI 与通知标签，请求码只需稳定确定。
    fun requestCode(id: String): Int = id.hashCode()

    fun dataUri(id: String) = "ubaa://notify/" + URLEncoder.encode(id, "UTF-8").replace("+", "%20")

    internal fun buildNotificationContent(item: JSONObject): NotificationContent {
        val id = item.getString("id")
        return NotificationContent(
            id = id,
            code = requestCode(id),
            channel = item.getString("channel"),
            title = item.getString("title"),
            body = item.getString("body"),
            deepLink = item.getString("deepLink"),
            visibility = NotificationCompat.VISIBILITY_PRIVATE,
            publicTitle = PUBLIC_TITLE,
            publicBody = PUBLIC_BODY,
        )
    }

    private fun alarm(context: Context, item: JSONObject): PendingIntent {
        val id = item.getString("id")
        val intent = Intent(context, ReminderAlarmReceiver::class.java)
            .setData(Uri.parse(dataUri(id))).putExtra("id", id)
        return PendingIntent.getBroadcast(context, requestCode(id), intent, FLAGS)
    }

    internal fun canShowInChannel(
        notificationsEnabled: Boolean,
        sdkInt: Int,
        channelImportance: Int?,
    ): Boolean {
        if (!notificationsEnabled) return false
        if (sdkInt < Build.VERSION_CODES.O) return true
        return channelImportance != null && channelImportance != NotificationManager.IMPORTANCE_NONE
    }

    fun showImmediate(context: Context, item: JSONObject): Boolean = synchronized(PendingReminderStore.LOCK) {
        val manager = context.getSystemService(NotificationManager::class.java)
        if (!manager.areNotificationsEnabled()) return@synchronized false
        ChannelRegistry.register(manager)
        val content = buildNotificationContent(item)
        val channelImportance = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            manager.getNotificationChannel(content.channel)?.importance
        } else {
            null
        }
        if (!canShowInChannel(
                notificationsEnabled = manager.areNotificationsEnabled(),
                sdkInt = Build.VERSION.SDK_INT,
                channelImportance = channelImportance,
            )
        ) {
            return@synchronized false
        }
        val intent = Intent(context, MainActivity::class.java)
            .setData(Uri.parse(dataUri(content.id)))
            .putExtra(APP_LAUNCH_LINK, content.deepLink)
            .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        val publicVersion = NotificationCompat.Builder(context, content.channel)
            .setSmallIcon(android.R.drawable.ic_dialog_info)
            .setContentTitle(content.publicTitle)
            .setContentText(content.publicBody)
            .build()
        val notification = NotificationCompat.Builder(context, content.channel)
            .setSmallIcon(android.R.drawable.ic_dialog_info)
            .setContentTitle(content.title)
            .setContentText(content.body)
            .setAutoCancel(true)
            .setContentIntent(PendingIntent.getActivity(context, content.code, intent, FLAGS))
            .setVisibility(content.visibility)
            .setPublicVersion(publicVersion)
        manager.notify(content.id, content.code, notification.build())
        true
    }

    private fun items(payload: JSONObject?): List<JSONObject> {
        val array = payload?.getJSONArray("items") ?: return emptyList()
        return List(array.length()) { array.getJSONObject(it) }
    }

    private fun arm(context: Context, reminders: List<JSONObject>) {
        val manager = context.getSystemService(AlarmManager::class.java)
        for (item in reminders) {
            val time = item.getLong("fireAtMs")
            if (time > System.currentTimeMillis()) {
                manager.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, time, alarm(context, item))
            }
        }
    }

    private fun cancel(context: Context, old: List<JSONObject>, keep: Set<String> = emptySet()) {
        val manager = context.getSystemService(AlarmManager::class.java)
        for (item in old) {
            val id = item.getString("id")
            if (id !in keep) manager.cancel(alarm(context, item))
        }
    }

    internal fun selectLocalReminders(payload: JSONObject, nowMs: Long): List<JSONObject> =
        items(payload)
            .filter { it.getLong("fireAtMs") > nowMs }
            .sortedBy { it.getLong("fireAtMs") }
            .take(MAX_LOCAL_REMINDERS)

    fun syncLocalReminders(context: Context, payload: JSONObject) = synchronized(PendingReminderStore.LOCK) {
        val store = PendingReminderStore(context)
        val now = System.currentTimeMillis()
        val next = selectLocalReminders(payload, now)
        val old = items(store.read())
        val keep = next.mapTo(mutableSetOf()) { it.getString("id") }
        cancel(context, old, keep)
        val sanitized = JSONObject().put("items", JSONArray(next))
        if (payload.has("accountId")) sanitized.put("accountId", payload.get("accountId"))
        store.write(sanitized)
        arm(context, next)
    }

    fun reschedule(context: Context) = synchronized(PendingReminderStore.LOCK) {
        arm(context, items(PendingReminderStore(context).read()))
    }

    internal fun fire(
        store: PendingReminderStore,
        id: String,
        nowMs: Long,
        rearm: (JSONObject) -> Unit,
        show: (JSONObject) -> Unit,
    ) = synchronized(PendingReminderStore.LOCK) {
        // 到达时再查当前计划，已撤销或改期的广播不能带出旧账号内容。
        val payload = store.read() ?: return@synchronized
        val reminders = items(payload)
        val item = reminders.firstOrNull { it.getString("id") == id } ?: return@synchronized
        val remaining = item.getLong("fireAtMs") - nowMs
        if (remaining > EARLY_FIRE_TOLERANCE_MS) {
            rearm(item)
            return@synchronized
        }
        store.write(payload.put("items", JSONArray(reminders - item)))
        show(item)
    }

    fun fire(context: Context, id: String) = fire(
        PendingReminderStore(context),
        id,
        System.currentTimeMillis(),
        rearm = { arm(context, listOf(it)) },
        show = { showImmediate(context, it) },
    )

    fun cancelAll(context: Context) = synchronized(PendingReminderStore.LOCK) {
        val store = PendingReminderStore(context)
        try {
            cancel(context, items(store.read()))
        } finally {
            store.clear()
            context.getSystemService(NotificationManager::class.java).cancelAll()
        }
    }
}
