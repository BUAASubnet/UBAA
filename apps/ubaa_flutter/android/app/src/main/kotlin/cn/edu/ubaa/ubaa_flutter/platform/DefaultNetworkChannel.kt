package cn.edu.ubaa.ubaa_flutter.platform

import android.content.Context
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.ProxyInfo
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

internal data class DefaultNetworkProxy(
    val host: String?,
    val port: Int,
    val pacFileUrl: String?,
)

internal data class DefaultNetworkIdentity(
    val networkHandle: Long,
    val interfaceName: String?,
    val httpProxy: DefaultNetworkProxy?,
    val transports: Int,
) {
    companion object {
        const val TRANSPORT_VPN_BIT = 1 shl 0
        const val TRANSPORT_WIFI_BIT = 1 shl 1
        const val TRANSPORT_CELLULAR_BIT = 1 shl 2
        const val TRANSPORT_ETHERNET_BIT = 1 shl 3
    }
}

internal class DefaultNetworkIdentityTracker {
    private var seq: Long = 0
    private var lastOnlineIdentity: DefaultNetworkIdentity? = null
    private var lastOnlineToken: String? = null
    private var hasEmitted: Boolean = false
    private var lastEmittedToken: String? = null

    fun resetEmission() {
        hasEmitted = false
        lastEmittedToken = null
    }

    fun currentToken(identity: DefaultNetworkIdentity?): String? {
        if (identity == null) return null
        if (identity == lastOnlineIdentity && lastOnlineToken != null) {
            return lastOnlineToken
        }
        seq += 1
        val token = "online:$seq"
        lastOnlineIdentity = identity
        lastOnlineToken = token
        return token
    }

    fun consumeEmission(identity: DefaultNetworkIdentity?): Pair<Boolean, String?> {
        val token = currentToken(identity)
        if (hasEmitted && lastEmittedToken == token) {
            return false to token
        }
        hasEmitted = true
        lastEmittedToken = token
        return true to token
    }
}

/** 默认网络身份只用于本机恢复判定，仅向 Dart 发送递增在线序号或 null，不暴露接口名或代理明细。 */
class DefaultNetworkChannel(context: Context, messenger: BinaryMessenger) : EventChannel.StreamHandler {
    private val manager = context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
    private val handler = Handler(Looper.getMainLooper())
    private val methods = MethodChannel(messenger, "cn.edu.ubaa/default_network")
    private val events = EventChannel(messenger, "cn.edu.ubaa/default_network/events")
    private val tracker = DefaultNetworkIdentityTracker()
    private var callback: ConnectivityManager.NetworkCallback? = null

    init {
        methods.setMethodCallHandler { call, result ->
            if (call.method == "current") {
                result.success(tracker.currentToken(readActiveIdentity()))
            } else {
                result.notImplemented()
            }
        }
        events.setStreamHandler(this)
    }

    private inline fun <T> safeCall(block: () -> T): T? =
        try {
            block()
        } catch (_: RuntimeException) {
            null
        }

    private fun normalizeProxy(proxy: ProxyInfo?): DefaultNetworkProxy? {
        if (proxy == null) return null
        val host = safeCall { proxy.host }?.takeIf { it.isNotEmpty() }
        val port = safeCall { proxy.port } ?: -1
        val pacFileUrl = safeCall { proxy.pacFileUrl?.toString() }?.takeIf { it.isNotEmpty() }
        if (host == null && pacFileUrl == null && port <= 0) return null
        return DefaultNetworkProxy(host = host, port = port, pacFileUrl = pacFileUrl)
    }

    private fun extractIdentity(
        networkHandle: Long,
        capabilities: NetworkCapabilities,
        linkProperties: LinkProperties?,
    ): DefaultNetworkIdentity? {
        val hasInternet = safeCall {
            capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
        } == true
        if (!hasInternet) return null
        val notSuspended = Build.VERSION.SDK_INT < Build.VERSION_CODES.P ||
            safeCall {
                capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_SUSPENDED)
            } == true
        if (!notSuspended) return null

        var transports = 0
        if (safeCall { capabilities.hasTransport(NetworkCapabilities.TRANSPORT_VPN) } == true) {
            transports = transports or DefaultNetworkIdentity.TRANSPORT_VPN_BIT
        }
        if (safeCall { capabilities.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) } == true) {
            transports = transports or DefaultNetworkIdentity.TRANSPORT_WIFI_BIT
        }
        if (safeCall { capabilities.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) } == true) {
            transports = transports or DefaultNetworkIdentity.TRANSPORT_CELLULAR_BIT
        }
        if (safeCall { capabilities.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) } == true) {
            transports = transports or DefaultNetworkIdentity.TRANSPORT_ETHERNET_BIT
        }

        val interfaceName = linkProperties?.let { lp ->
            safeCall { lp.interfaceName }?.takeIf { it.isNotEmpty() }
        }
        val httpProxy = linkProperties?.let { lp ->
            normalizeProxy(safeCall { lp.httpProxy })
        }

        return DefaultNetworkIdentity(
            networkHandle = networkHandle,
            interfaceName = interfaceName,
            httpProxy = httpProxy,
            transports = transports,
        )
    }

    private fun readActiveIdentity(
        hintNetwork: Network? = null,
        hintCapabilities: NetworkCapabilities? = null,
        hintLinkProperties: LinkProperties? = null,
        lostNetwork: Network? = null,
    ): DefaultNetworkIdentity? {
        val active = safeCall { manager.activeNetwork } ?: return null
        val activeHandle = safeCall { active.networkHandle } ?: return null
        val lostHandle = lostNetwork?.let { safeCall { it.networkHandle } }
        if (lostHandle != null && activeHandle == lostHandle) return null

        val hintHandle = hintNetwork?.let { safeCall { it.networkHandle } }
        val matchesHint = hintHandle != null && activeHandle == hintHandle
        val capabilities = (if (matchesHint) hintCapabilities else null)
            ?: safeCall { manager.getNetworkCapabilities(active) }
            ?: return null
        val linkProperties = (if (matchesHint) hintLinkProperties else null)
            ?: safeCall { manager.getLinkProperties(active) }
        return extractIdentity(activeHandle, capabilities, linkProperties)
    }

    override fun onListen(arguments: Any?, sink: EventChannel.EventSink) {
        onCancel(null)
        val listener = object : ConnectivityManager.NetworkCallback() {
            private fun postRefresh(
                hintNetwork: Network? = null,
                hintCapabilities: NetworkCapabilities? = null,
                hintLinkProperties: LinkProperties? = null,
                lostNetwork: Network? = null,
            ) {
                handler.post {
                    if (callback !== this) return@post
                    safeCall {
                        val (changed, token) = tracker.consumeEmission(
                            readActiveIdentity(
                                hintNetwork = hintNetwork,
                                hintCapabilities = hintCapabilities,
                                hintLinkProperties = hintLinkProperties,
                                lostNetwork = lostNetwork,
                            ),
                        )
                        if (changed) sink.success(token)
                    }
                }
            }

            override fun onAvailable(network: Network) {
                safeCall { postRefresh(hintNetwork = network) }
            }

            override fun onLost(network: Network) {
                safeCall { postRefresh(lostNetwork = network) }
            }

            override fun onCapabilitiesChanged(
                network: Network,
                networkCapabilities: NetworkCapabilities,
            ) {
                safeCall {
                    postRefresh(
                        hintNetwork = network,
                        hintCapabilities = networkCapabilities,
                    )
                }
            }

            override fun onLinkPropertiesChanged(
                network: Network,
                linkProperties: LinkProperties,
            ) {
                safeCall {
                    postRefresh(
                        hintNetwork = network,
                        hintLinkProperties = linkProperties,
                    )
                }
            }
        }
        callback = listener
        val registered = safeCall {
            manager.registerDefaultNetworkCallback(listener)
            true
        } == true
        if (!registered) {
            callback = null
        }
        val (_, initial) = tracker.consumeEmission(readActiveIdentity())
        safeCall { sink.success(initial) }
    }

    override fun onCancel(arguments: Any?) {
        val active = callback
        callback = null
        tracker.resetEmission()
        if (active != null) {
            safeCall { manager.unregisterNetworkCallback(active) }
        }
    }

    fun dispose() {
        onCancel(null)
        methods.setMethodCallHandler(null)
        events.setStreamHandler(null)
    }
}
