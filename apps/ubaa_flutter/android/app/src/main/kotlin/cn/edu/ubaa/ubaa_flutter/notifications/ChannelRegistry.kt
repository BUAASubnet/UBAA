package cn.edu.ubaa.ubaa_flutter.notifications

import android.app.NotificationChannel
import android.app.NotificationManager
import android.os.Build

internal object ChannelRegistry {
    data class Channel(val id: String, val name: String, val description: String, val importance: Int)

    val channels = listOf(
        Channel("schedule_exam", "课程与考试", "上课和考试前提醒", NotificationManager.IMPORTANCE_HIGH),
        Channel("agenda_ddl", "日程与截止时间", "日程、作业、预约和归还到期提醒", NotificationManager.IMPORTANCE_HIGH),
        Channel("mail", "校园邮箱", "新邮件提醒", NotificationManager.IMPORTANCE_DEFAULT),
        Channel("campus_updates", "校园动态", "电量等校园服务动态", NotificationManager.IMPORTANCE_DEFAULT),
    )

    fun register(manager: NotificationManager) {
        if (Build.VERSION.SDK_INT >= 26) {
            manager.createNotificationChannels(channels.map { channel ->
                NotificationChannel(channel.id, channel.name, channel.importance).apply {
                    description = channel.description
                }
            })
        }
    }
}
