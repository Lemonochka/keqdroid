package com.keqdroid.keqdroid

import android.content.Intent
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class VpnServiceRulesTest {

    @Test
    fun `run states are told to the tile, widget and Dart with these words`() {
        assertEquals("disconnected", statusName(VpnRunStatus.STOPPED))
        assertEquals("connecting", statusName(VpnRunStatus.STARTING))
        assertEquals("connected", statusName(VpnRunStatus.RUNNING))
        assertEquals("error", statusName(VpnRunStatus.ERROR))
    }

    @Test
    fun `only a finished status survives a process restart`() {
        assertFalse(statusNeedsHealing("disconnected"))
        assertFalse(statusNeedsHealing("error"))
        assertTrue(statusNeedsHealing("connected"))
        assertTrue(statusNeedsHealing("connecting"))
        assertTrue(statusNeedsHealing(null))
    }

    @Test
    fun `restore needs a snapshot`() {
        assertEquals(
            "there is no server to reconnect to, connect from the app once",
            restoreRefusal(startsTunnel = null, alwaysOn = false) { false },
        )
    }

    @Test
    fun `always-on VPN does not bring back a proxy-only session`() {
        assertEquals(
            "the last session was a local proxy, and always-on VPN needs a tunnel",
            restoreRefusal(startsTunnel = false, alwaysOn = true) { false },
        )
    }

    @Test
    fun `a proxy-only session comes back after a restart without asking for VPN consent`() {
        var asked = false
        assertNull(restoreRefusal(startsTunnel = false, alwaysOn = false) { asked = true; true })
        assertFalse(asked)
    }

    @Test
    fun `a tunnel without consent stays down`() {
        assertEquals("the VPN permission was taken away", restoreRefusal(true, alwaysOn = false) { true })
        assertEquals("the VPN permission was taken away", restoreRefusal(true, alwaysOn = true) { true })
        assertNull(restoreRefusal(true, alwaysOn = true) { false })
    }

    @Test
    fun `a core that dies right after start three times in a row ends the session`() {
        var deaths = 0
        repeat(3) { deaths = quickDeathsAfter(deaths, livedMs = 5_000) }
        assertEquals(CORE_MAX_QUICK_DEATHS, deaths)
    }

    @Test
    fun `a core that lived for a while is always revived and resets the count`() {
        assertEquals(0, quickDeathsAfter(previous = 2, livedMs = CORE_QUICK_DEATH_MS))
        assertEquals(0, quickDeathsAfter(previous = 2, livedMs = 3_600_000))
        assertEquals(3, quickDeathsAfter(previous = 2, livedMs = CORE_QUICK_DEATH_MS - 1))
    }

    @Test
    fun `HyperOS is recognised by its version name first`() {
        assertEquals(
            "OS2.0 (name)",
            hyperOsVersionOf("OS2.0", "2", "OS2.0.201.0.VNPMIXM", "Xiaomi", "POCO"),
        )
    }

    @Test
    fun `HyperOS falls back to the version code`() {
        assertEquals("code 4", hyperOsVersionOf("", "4", "whatever", "Xiaomi", "Xiaomi"))
    }

    @Test
    fun `HyperOS build number counts only on Xiaomi brands`() {
        assertEquals(
            "OS2.0.201.0.VNPMIXM (build)",
            hyperOsVersionOf("", "", "OS2.0.201.0.VNPMIXM", "Xiaomi", "POCO"),
        )
        assertEquals("OS3.1 (build)", hyperOsVersionOf("", "", "OS3.1", null, "redmi"))
        assertNull(hyperOsVersionOf("", "", "OS2.0.201.0", "Google", "google"))
    }

    @Test
    fun `MIUI and AOSP builds on Xiaomi are not HyperOS`() {
        assertNull(hyperOsVersionOf("", "", "V14.0.6.0.TKFMIXM", "Xiaomi", "Redmi"))
        assertNull(hyperOsVersionOf("", "", "eng.root.20260101", "Xiaomi", "Xiaomi"))
    }

    @Test
    fun `only Huawei and Honor get the underlying network set by hand`() {
        assertTrue(needsExplicitUnderlying("HUAWEI"))
        assertTrue(needsExplicitUnderlying("Honor"))
        assertFalse(needsExplicitUnderlying("Xiaomi"))
        assertFalse(needsExplicitUnderlying("Google"))
    }

    @Test
    fun `memory log warns once per doubling`() {
        val gb = 1024L * 1024 * 1024
        val watch = MemoryWatch()
        assertEquals(emptyList<String>(), watch.alarms(500L * 1024 * 1024))
        assertEquals(listOf("now above 1024 MB", "grew by 524 MB since last time"), watch.alarms(gb + 0))
        assertEquals(emptyList<String>(), watch.alarms(gb + 100L * 1024 * 1024))
        assertEquals(
            listOf("now above 4096 MB", "grew by 3996 MB since last time"),
            watch.alarms(5 * gb),
        )
    }

    @Test
    fun `memory log warns about a jump even below the threshold`() {
        val mb = 1024L * 1024
        val watch = MemoryWatch()
        watch.alarms(100 * mb)
        assertEquals(listOf("grew by 300 MB since last time"), watch.alarms(400 * mb))
        assertEquals(emptyList<String>(), watch.alarms(600 * mb))
    }

    @Test
    fun `proc status fields are read by key`() {
        val status = sequenceOf("Name:\tkeqdroid", "Threads:\t57", "VmRSS:\t  183456 kB")
        assertEquals(57L, statusField(status, "Threads"))
        assertEquals(183456L, statusField(status, "VmRSS"))
        assertNull(statusField(status, "VmSwap"))
        assertNull(statusField(status, "Name"))
    }

    @Test
    fun `speeds and uptime read the same in every locale`() {
        assertEquals("512 B/s", formatSpeed(512))
        assertEquals("1.0 KB/s", formatSpeed(1024))
        assertEquals("1.5 MB/s", formatSpeed(1536L * 1024))
        assertEquals("59s", formatUptime(59_999))
        assertEquals("1m 0s", formatUptime(60_000))
        assertEquals("2h 5m", formatUptime((2 * 3600 + 5 * 60 + 9) * 1000L))
        assertEquals("3 MB", megabytes(3L * 1024 * 1024 + 1))
    }

    @Test
    fun `notification shows what the settings ask for`() {
        assertEquals("1m 5s  ·  ↓ 2.0 KB/s  ·  ↑ 10 B/s", notificationBody(true, true, 65_000, 2048, 10, "Подключено"))
        assertEquals("1m 5s", notificationBody(true, false, 65_000, 2048, 10, "Подключено"))
        assertEquals("↓ 2.0 KB/s  ·  ↑ 10 B/s", notificationBody(false, true, 65_000, 2048, 10, "Подключено"))
        assertEquals("Подключено", notificationBody(false, false, 65_000, 2048, 10, "Подключено"))
    }

    @Test
    fun `proxy mode notification keeps local proxy address alongside speed and uptime`() {
        val prefix = "Прокси · 127.0.0.1:2080"
        assertEquals(
            "Прокси · 127.0.0.1:2080",
            notificationBody(false, false, 65_000, 2048, 10, prefix, proxyPrefix = prefix),
        )
        assertEquals(
            "Прокси · 127.0.0.1:2080  ·  1m 5s  ·  ↓ 2.0 KB/s  ·  ↑ 10 B/s",
            notificationBody(true, true, 65_000, 2048, 10, prefix, proxyPrefix = prefix),
        )
        assertEquals(
            "Прокси · 127.0.0.1:2080  ·  1m 5s",
            notificationBody(true, false, 65_000, 2048, 10, prefix, proxyPrefix = prefix),
        )
    }

    @Test
    fun `the core log says why a session came back by itself`() {
        assertEquals(
            "the app was updated while the VPN was on, reconnecting",
            resumeNote(Intent.ACTION_MY_PACKAGE_REPLACED),
        )
        assertEquals(
            "the phone restarted while the VPN was on, reconnecting",
            resumeNote(Intent.ACTION_BOOT_COMPLETED),
        )
        assertNull(resumeNote(Intent.ACTION_PACKAGE_REPLACED))
        assertNull(resumeNote(null))
    }

    @Test
    fun `a carrier whitelist that drops INTERNET keeps the physical link visible until the route goes away`() {
        val watch = PhysicalNetworkWatch<String>()
        assertEquals(-1, watch.count)

        assertFalse(watch.onInternetAvailable("lte"))
        watch.onRouteChanged("lte", isVpn = false, hasDefaultRoute = true, hasAddress = true)
        assertEquals(1, watch.count)

        assertEquals("lte", watch.onInternetLost("lte"))
        assertEquals("lte", watch.fallbackUnderlying)
        assertEquals(1, watch.count)

        watch.onNetworkLost("lte")
        assertNull(watch.fallbackUnderlying)
        assertEquals(0, watch.count)
    }

    @Test
    fun `coming out of a dead zone onto a whitelisted link wakes Auto while IMS and VPN links are ignored`() {
        val watch = PhysicalNetworkWatch<String>()
        watch.onInternetAvailable("lte")
        watch.onInternetLost("lte")
        watch.onNetworkLost("lte")
        assertEquals(0, watch.count)
        val deadMark = watch.changes

        watch.onRouteChanged("ims", isVpn = false, hasDefaultRoute = false, hasAddress = true)
        watch.onRouteChanged("tun0", isVpn = true, hasDefaultRoute = true, hasAddress = true)
        assertEquals(0, watch.count)
        assertEquals(deadMark, watch.changes)
        assertFalse(watch.onInternetAvailable("wifi0"))
        watch.onInternetLost("wifi0")
        watch.onNetworkLost("wifi0")

        watch.onRouteChanged("lte2", isVpn = false, hasDefaultRoute = true, hasAddress = true)
        assertEquals(1, watch.count)
        assertTrue(watch.changes > deadMark)

        // поднявшийся рядом с белым списком LTE Wi-Fi обязан запустить переключение сети
        assertTrue(watch.onInternetAvailable("wifi"))
        assertEquals("lte2", watch.onInternetLost("wifi"))
    }

    @Test
    fun `underlying network never picks VPN itself and falls back to physical link even under carrier whitelist`() {
        val candidates = listOf(
            UnderlyingCandidate("tun0", isVpn = true, hasInternet = true, hasDefaultRoute = true, hasAddress = true, isValidated = true),
            UnderlyingCandidate("ims", isVpn = false, hasInternet = false, hasDefaultRoute = false, hasAddress = true),
            UnderlyingCandidate("lte_wl", isVpn = false, hasInternet = false, hasDefaultRoute = true, hasAddress = true),
        )
        // Reconnect while tun0 is activeNetwork: must skip tun0 and ims, picking routed physical lte_wl.
        assertEquals("lte_wl", pickPhysicalUnderlying(active = "tun0", candidates = candidates))

        // Normal dual-link reconnect: prefers non-VPN network with INTERNET over unvalidated link.
        val withWifi = candidates + UnderlyingCandidate(
            "wifi0", isVpn = false, hasInternet = true, hasDefaultRoute = true, hasAddress = true,
        )
        assertEquals("wifi0", pickPhysicalUnderlying(active = "tun0", candidates = withWifi))
        assertEquals("wifi0", pickPhysicalUnderlying(active = "wifi0", candidates = withWifi))
    }

    @Test
    fun `validated cellular beats dead unvalidated Wi-Fi, while validated Wi-Fi beats validated cellular`() {
        val deadWifiLiveLte = listOf(
            UnderlyingCandidate(
                "wifi_dead",
                isVpn = false,
                hasInternet = true,
                hasDefaultRoute = true,
                hasAddress = true,
                transportRank = TRANSPORT_RANK_WIFI,
                isValidated = false,
            ),
            UnderlyingCandidate(
                "lte_live",
                isVpn = false,
                hasInternet = true,
                hasDefaultRoute = true,
                hasAddress = true,
                transportRank = TRANSPORT_RANK_OTHER,
                isValidated = true,
            ),
        )
        assertEquals("lte_live", pickPhysicalUnderlying(active = null, candidates = deadWifiLiveLte))
        assertEquals("lte_live", pickPhysicalUnderlying(active = "wifi_dead", candidates = deadWifiLiveLte))

        val bothValidated = listOf(
            deadWifiLiveLte[0].copy(network = "wifi_live", isValidated = true),
            deadWifiLiveLte[1],
        )
        assertEquals("wifi_live", pickPhysicalUnderlying(active = null, candidates = bothValidated))
    }

    @Test
    fun `callback tracker keeps whitelisted cellular without INTERNET after Wi-Fi loss and rejects IMS`() {
        val tracker = CallbackNetworkTracker<String>()
        tracker.onCapabilities("ims", isVpn = false, hasInternet = false, transportRank = TRANSPORT_RANK_OTHER, debounceMs = 2000L)
        tracker.onLinkProperties("ims", hasDefaultRoute = false, hasAddress = true)
        assertNull(tracker.pickBest())

        tracker.onCapabilities("lte_wl", isVpn = false, hasInternet = false, transportRank = TRANSPORT_RANK_OTHER, debounceMs = 2000L)
        tracker.onLinkProperties("lte_wl", hasDefaultRoute = true, hasAddress = true)
        tracker.onCapabilities("wifi", isVpn = false, hasInternet = true, transportRank = TRANSPORT_RANK_WIFI, debounceMs = 2000L, isValidated = true)
        tracker.onLinkProperties("wifi", hasDefaultRoute = true, hasAddress = true)
        assertEquals("wifi", tracker.pickBest())

        tracker.onInternetLost("wifi")
        assertEquals("lte_wl", tracker.onNetworkLost("wifi"))
    }

    @Test
    fun `split capabilities and link properties callbacks build route and DNS cache regardless of arrival order`() {
        val watch = PhysicalNetworkWatch<String>()

        // LinkProperties arrives before Capabilities on lte0
        assertNull(watch.onLinkPropertiesReported("lte0", hasDefaultRoute = true, hasAddress = true, dnsServers = listOf("83.149.24.2", "127.0.0.1")))
        assertEquals(-1, watch.count)
        assertEquals("lte0", watch.onCapabilitiesReported("lte0", isVpn = false, hasInternet = false))
        assertEquals(1, watch.count)
        assertEquals(listOf("83.149.24.2"), watch.cachedPhysicalDns())

        // Capabilities arrives before LinkProperties on wifi0 (with INTERNET -> prioritized ahead of lte0 DNS)
        watch.onInternetAvailable("wifi0")
        watch.onCapabilitiesReported("wifi0", isVpn = false, hasInternet = true)
        watch.onLinkPropertiesReported("wifi0", hasDefaultRoute = true, hasAddress = true, dnsServers = listOf("192.168.1.1"))
        assertEquals(listOf("192.168.1.1", "83.149.24.2"), watch.cachedPhysicalDns())

        // VPN network tun0 is ignored in both underlying and DNS cache
        watch.onCapabilitiesReported("tun0", isVpn = true, hasInternet = true)
        watch.onLinkPropertiesReported("tun0", hasDefaultRoute = true, hasAddress = true, dnsServers = listOf("172.19.0.2", "1.1.1.1"))
        assertEquals(true, watch.isKnownVpn("tun0"))
        assertEquals(false, watch.isKnownVpn("wifi0"))
        assertEquals(listOf("192.168.1.1", "83.149.24.2"), watch.cachedPhysicalDns())

        // Losing wifi0 removes its cached DNS
        watch.onInternetLost("wifi0")
        watch.onNetworkLost("wifi0")
        assertEquals(listOf("83.149.24.2"), watch.cachedPhysicalDns())
    }

    @Test
    fun `when activeNetwork is tun0, Ethernet beats Wi-Fi and Wi-Fi beats older cellular in allNetworks order`() {
        val candidates = listOf(
            UnderlyingCandidate("tun0", isVpn = true, hasInternet = true, hasDefaultRoute = true, hasAddress = true),
            UnderlyingCandidate("lte0", isVpn = false, hasInternet = true, hasDefaultRoute = true, hasAddress = true, transportRank = TRANSPORT_RANK_OTHER),
            UnderlyingCandidate("wifi0", isVpn = false, hasInternet = true, hasDefaultRoute = true, hasAddress = true, transportRank = TRANSPORT_RANK_WIFI),
        )
        assertEquals("wifi0", pickPhysicalUnderlying(active = "tun0", candidates = candidates))
        assertEquals("lte0", pickPhysicalUnderlying(active = "lte0", candidates = candidates))

        val withEth = candidates + UnderlyingCandidate(
            "eth0", isVpn = false, hasInternet = true, hasDefaultRoute = true, hasAddress = true, transportRank = TRANSPORT_RANK_ETHERNET,
        )
        assertEquals("eth0", pickPhysicalUnderlying(active = "tun0", candidates = withEth))
    }

    @Test
    fun `per-app whitelist always excludes our own package so un-protected core sockets never loop into tun0`() {
        assertEquals(
            listOf("org.telegram.messenger", "com.android.chrome"),
            filterIncludeApps(
                "com.keqdroid.keqdroid",
                listOf("org.telegram.messenger", "com.keqdroid.keqdroid", "", "com.android.chrome"),
            ),
        )
        assertEquals(
            emptyList<String>(),
            filterIncludeApps("com.keqdroid.keqdroid", listOf("com.keqdroid.keqdroid")),
        )
    }

    @Test
    fun `background cellular flap while Wi-Fi remains live does not trigger handover, while LTE to Wi-Fi and Wi-Fi to Ethernet do`() {
        assertFalse(
            shouldHandoverOnNetworkUp(
                newRank = TRANSPORT_RANK_OTHER,
                maxOtherInternetRank = TRANSPORT_RANK_WIFI,
                hadOtherLive = true,
                elapsedSinceWatchStartMs = 5_000L,
                debounceMs = 1_500L,
            ),
        )
        assertTrue(
            shouldHandoverOnNetworkUp(
                newRank = TRANSPORT_RANK_WIFI,
                maxOtherInternetRank = TRANSPORT_RANK_OTHER,
                hadOtherLive = true,
                elapsedSinceWatchStartMs = 5_000L,
                debounceMs = 1_500L,
            ),
        )
        assertTrue(
            shouldHandoverOnNetworkUp(
                newRank = TRANSPORT_RANK_ETHERNET,
                maxOtherInternetRank = TRANSPORT_RANK_WIFI,
                hadOtherLive = true,
                elapsedSinceWatchStartMs = 5_000L,
                debounceMs = 1_500L,
            ),
        )
        assertFalse(
            shouldHandoverOnNetworkUp(
                newRank = TRANSPORT_RANK_WIFI,
                maxOtherInternetRank = TRANSPORT_RANK_OTHER,
                hadOtherLive = true,
                elapsedSinceWatchStartMs = 500L,
                debounceMs = 1_500L,
            ),
        )
    }

    @Test
    fun `physical network tag separates cellular, hotspot Wi-Fi, and home Wi-Fi while staying stable across DHCP renewals`() {
        assertEquals(
            "cell",
            physicalNetworkTagOf(
                kind = "cell",
                metered = true,
                iface = "rmnet_data0",
                ipv4Subnets = listOf("10.120.0.0/16"),
                ipv4Gateways = emptyList(),
                ipv4Dns = listOf("83.149.24.2"),
            ),
        )

        val sub1 = ipv4SubnetOf(byteArrayOf(192.toByte(), 168.toByte(), 1, 104), 24)!!
        val sub2 = ipv4SubnetOf(byteArrayOf(192.toByte(), 168.toByte(), 1, 219.toByte()), 24)!!
        assertEquals("192.168.1.0/24", sub1)
        assertEquals(sub1, sub2)

        val home1 = physicalNetworkTagOf(
            kind = "wifi",
            metered = false,
            iface = "wlan0",
            ipv4Subnets = listOf(sub1),
            ipv4Gateways = listOf("192.168.1.1"),
            ipv4Dns = listOf("192.168.1.1"),
            ipv6Prefixes = listOf("2a00111122223333/64"),
        )
        val homeAfterDhcpAndIpv6Rotation = physicalNetworkTagOf(
            kind = "wifi",
            metered = false,
            iface = "wlan0",
            ipv4Subnets = listOf(sub2),
            ipv4Gateways = listOf("192.168.1.1"),
            ipv4Dns = listOf("192.168.1.1"),
            ipv6Prefixes = listOf("2a00999988887777/64"),
        )
        assertEquals(home1, homeAfterDhcpAndIpv6Rotation)

        val hotspotSameSubnet = physicalNetworkTagOf(
            kind = "wifi",
            metered = true,
            iface = "wlan0",
            ipv4Subnets = listOf("192.168.1.0/24"),
            ipv4Gateways = listOf("192.168.1.1"),
            ipv4Dns = listOf("192.168.1.1"),
        )
        assertTrue(home1 != hotspotSameSubnet)
    }
}
