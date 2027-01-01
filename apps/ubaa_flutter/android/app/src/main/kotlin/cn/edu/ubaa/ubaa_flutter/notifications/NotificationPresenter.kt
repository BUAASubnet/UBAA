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
    private const val FLAGS = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE

    // 已在使用的请求码保持不变，新提醒遇到同码时顺延。完整 id 同时用作 URI 和通知标签。
    fun requestCodes(ids: Collection<String>, previous: Map<String, Int>): Map<String, Int> {
        val current = ids.toSortedSet()
        val codes = previous.filterKeys { it in current }.toMutableMap()
        val used = codes.values.toMutableSet()
        for (id in current) {
            if (id in codes) continue
            var code = id.hashCode()
            while (!used.add(code)) code++
            codes[id] = code
        }
        return codes
    }

    fun dataUri(id: String) = "ubaa://notify/" + URLEncoder.encode(id, "UTF-8").replace("+", "%20")

    private fun alarm(context: Context, item: JSONObject): PendingIntent {
        val id = item.getString("id")
        val intent = Intent(context, ReminderAlarmReceiver::class.java)
            .setData(Uri.parse(dataUri(id))).putExtra("id", id)
        return PendingIntent.getBroadcast(context, item.getInt("requestCode"), intent, FLAGS)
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
        val id = item.getString("id")
        val channel = item.getString("channel")
        val channelImportance = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            manager.getNotificationChannel(channel)?.importance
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
        val active = manager.activeNotifications.mapNotNull { entry ->
            entry.tag?.let { it to entry.id }
        }.toMap()
        val code = requestCodes(active.keys + id, active).getValue(id)
        val intent = Intent(context, MainActivity::class.java)
            .setData(Uri.parse(dataUri(id)))
            .putExtra(APP_LAUNCH_LINK, item.getString("deepLink"))
            .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        fun builder(title: String, body: String) = NotificationCompat.Builder(context, channel)
            .setSmallIcon(android.R.drawable.ic_dialog_info)
            .setContentTitle(item.getString(title))
            .setContentText(item.getString(body))
        val notification = builder("title", "body")
            .setAutoCancel(true)
            .setContentIntent(PendingIntent.getActivity(context, code, intent, FLAGS))
        if (item.getBoolean("hideDetailsOnLockScreen")) {
            notification.setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
                .setPublicVersion(builder("redactedTitle", "redactedBody").build())
        } else {
            notification.setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
        }
        manager.notify(id, code, notification.build())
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
        val codes = requestCodes(
            next.map { it.getString("id") },
            old.associate { it.getString("id") to it.getInt("requestCode") },
        )
        for (item in next) item.put("requestCode", codes.getValue(item.getString("id")))
        cancel(context, old, codes.keys)
        store.write(payload.put("items", JSONArray(next)))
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
        show(item.put("hideDetailsOnLockScreen", payload.getBoolean("hideDetailsOnLockScreen")))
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
