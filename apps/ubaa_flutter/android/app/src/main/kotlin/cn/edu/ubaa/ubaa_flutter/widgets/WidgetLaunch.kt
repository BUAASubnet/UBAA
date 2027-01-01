package cn.edu.ubaa.ubaa_flutter.widgets

import android.content.Intent
import android.net.Uri

internal const val APP_LAUNCH_LINK = "cn.edu.ubaa.app.LAUNCH_LINK"
internal const val WIDGET_OPEN = "cn.edu.ubaa.widget.OPEN"
internal const val WIDGET_LINK = "cn.edu.ubaa.widget.LINK"
internal const val WIDGET_LINK_PREFIX = "ubaa://widget/open?"

internal fun widgetRequestCode(appWidgetId: Int, slot: Int): Int = appWidgetId * 16 + slot

internal fun weekWidgetLink(owner: String, term: String, week: WidgetWeek): String =
    week.launchLink ?: Uri.Builder().scheme("ubaa").authority("widget").appendPath("open")
        .appendQueryParameter("owner", owner).appendQueryParameter("target", "schedule")
        .appendQueryParameter("term", term).appendQueryParameter("week", week.serialNumber.toString())
        .build().toString()

internal object AppLaunchInbox {
    private var ready = false
    private var pending: String? = null

    @Synchronized
    fun receive(intent: Intent): String? {
        val data = intent.dataString
        val appLink = intent.getStringExtra(APP_LAUNCH_LINK)
        val widgetLink = intent.getStringExtra(WIDGET_LINK)
        if (intent.action == Intent.ACTION_VIEW && accepts(data)) intent.data = null
        if (appLink != null) intent.removeExtra(APP_LAUNCH_LINK)
        if (widgetLink != null) intent.removeExtra(WIDGET_LINK)
        return offer(intent.action, data, appLink, widgetLink)
    }

    private fun accepts(link: String?) =
        link != null && (link.startsWith(WIDGET_LINK_PREFIX) || link.startsWith("ubaa://open?"))

    @Synchronized
    fun offer(action: String?, data: String? = null, appLink: String? = null, widgetLink: String? = null): String? {
        val link = listOf(if (action == Intent.ACTION_VIEW) data else null, appLink, widgetLink)
            .firstOrNull(::accepts) ?: return null
        if (ready) return link
        pending = link
        return null
    }

    @Synchronized
    fun take(): String? {
        ready = true
        return pending.also { pending = null }
    }

    @Synchronized
    fun awaitTake() {
        ready = false
    }
}
