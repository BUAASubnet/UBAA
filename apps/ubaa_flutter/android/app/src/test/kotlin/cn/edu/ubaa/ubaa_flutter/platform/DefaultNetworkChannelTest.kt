package cn.edu.ubaa.ubaa_flutter.platform

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class DefaultNetworkChannelTest {
    private val wifi = DefaultNetworkIdentity(
        networkHandle = 100L,
        interfaceName = "wlan0",
        httpProxy = null,
        transports = DefaultNetworkIdentity.TRANSPORT_WIFI_BIT,
    )

    @Test fun emitsIncrementingTokenOnlyWhenConnectionBreakingIdentityChanges() {
        val tracker = DefaultNetworkIdentityTracker()

        val initial = tracker.consumeEmission(wifi)
        assertTrue(initial.first)
        assertEquals("online:1", initial.second)

        // Same tracked identity (e.g. IPv6 / DNS lease renewal onLinkPropertiesChanged) does not emit.
        val unchanged = tracker.consumeEmission(wifi.copy())
        assertFalse(unchanged.first)
        assertEquals("online:1", unchanged.second)

        // Proxy change emits next incrementing token without exposing raw proxy details.
        val withProxy = wifi.copy(
            httpProxy = DefaultNetworkProxy(host = "127.0.0.1", port = 7890, pacFileUrl = null),
        )
        val proxyChanged = tracker.consumeEmission(withProxy)
        assertTrue(proxyChanged.first)
        assertEquals("online:2", proxyChanged.second)

        // Interface change emits next token without exposing interface name.
        val ifaceChanged = tracker.consumeEmission(withProxy.copy(interfaceName = "tun0"))
        assertTrue(ifaceChanged.first)
        assertEquals("online:3", ifaceChanged.second)

        // Transport change (e.g. VPN attached) emits next token.
        val vpnAttached = tracker.consumeEmission(
            withProxy.copy(
                interfaceName = "tun0",
                transports = DefaultNetworkIdentity.TRANSPORT_WIFI_BIT or
                    DefaultNetworkIdentity.TRANSPORT_VPN_BIT,
            ),
        )
        assertTrue(vpnAttached.first)
        assertEquals("online:4", vpnAttached.second)

        // Network handle change emits next token.
        val handleChanged = tracker.consumeEmission(wifi.copy(networkHandle = 200L))
        assertTrue(handleChanged.first)
        assertEquals("online:5", handleChanged.second)
    }

    @Test fun deduplicatesOfflineAndReEmitsWhenReturningOnline() {
        val tracker = DefaultNetworkIdentityTracker()

        assertEquals(true to "online:1", tracker.consumeEmission(wifi))
        assertEquals(true to null, tracker.consumeEmission(null))
        assertEquals(false to null, tracker.consumeEmission(null))

        // Returning to same handle/interface/proxy/transports re-emits its online token.
        assertEquals(true to "online:1", tracker.consumeEmission(wifi))

        // New network after offline gets next incrementing sequence.
        assertEquals(true to null, tracker.consumeEmission(null))
        val cellular = DefaultNetworkIdentity(
            networkHandle = 300L,
            interfaceName = "rmnet0",
            httpProxy = null,
            transports = DefaultNetworkIdentity.TRANSPORT_CELLULAR_BIT,
        )
        assertEquals(true to "online:2", tracker.consumeEmission(cellular))
        assertNull(tracker.currentToken(null))
        assertEquals("online:2", tracker.currentToken(cellular))
    }

    @Test fun resetEmissionAllowsInitialEventOnResubscribeWithoutBumpingUnchangedToken() {
        val tracker = DefaultNetworkIdentityTracker()

        assertEquals(true to "online:1", tracker.consumeEmission(wifi))
        tracker.resetEmission()
        // Same network while backgrounded keeps the same token so Dart sees changed=false.
        assertEquals(true to "online:1", tracker.consumeEmission(wifi))
    }
}
