package com.keqdroid.keqdroid

internal fun statusName(status: VpnRunStatus): String = when (status) {
    VpnRunStatus.STOPPED -> "disconnected"
    VpnRunStatus.STARTING -> "connecting"
    VpnRunStatus.RUNNING -> "connected"
    VpnRunStatus.ERROR -> "error"
}

internal fun statusNeedsHealing(persisted: String?): Boolean =
    persisted != "disconnected" && persisted != "error"

internal fun sessionTunnelMode(extra: String?): String =
    if (extra == KeqdisVpnService.TUNNEL_MODE_PROXY) {
        KeqdisVpnService.TUNNEL_MODE_PROXY
    } else {
        KeqdisVpnService.TUNNEL_MODE_VPN
    }

// startsTunnel null: снимка нет
internal fun restoreRefusal(
    startsTunnel: Boolean?,
    alwaysOn: Boolean,
    consentMissing: () -> Boolean,
): String? = when {
    startsTunnel == null -> "there is no server to reconnect to, connect from the app once"
    // Постоянный VPN ждёт интерфейс, и система висела бы в подключается
    alwaysOn && !startsTunnel -> "the last session was a local proxy, and always-on VPN needs a tunnel"
    startsTunnel && consentMissing() -> "the VPN permission was taken away"
    else -> null
}

// ядро, прожившее дольше 30 с, поднимаем всегда; трижды подряд умершее сразу сломано само,
// и круг перезапусков прятал бы это за подключено
internal const val CORE_QUICK_DEATH_MS = 30_000L
internal const val CORE_MAX_QUICK_DEATHS = 3

internal fun quickDeathsAfter(previous: Int, livedMs: Long): Int =
    if (livedMs < CORE_QUICK_DEATH_MS) previous + 1 else 0

internal fun hyperOsVersionOf(
    name: String,
    code: String,
    build: String,
    manufacturer: String?,
    brand: String?,
): String? {
    val xiaomi = listOf(manufacturer, brand).any { it.orEmpty().lowercase() in setOf("xiaomi", "redmi", "poco") }
    return when {
        name.isNotEmpty() -> "$name (name)"
        code.isNotEmpty() -> "code $code"
        xiaomi && Regex("^OS\\d").containsMatchIn(build) -> "$build (build)"
        else -> null
    }
}

internal fun needsExplicitUnderlying(manufacturer: String): Boolean {
    val upper = manufacturer.uppercase()
    return upper == "HUAWEI" || upper == "HONOR"
}

internal const val TRANSPORT_RANK_ETHERNET = 3
internal const val TRANSPORT_RANK_WIFI = 2
internal const val TRANSPORT_RANK_OTHER = 1

internal data class UnderlyingCandidate<K>(
    val network: K,
    val isVpn: Boolean,
    val hasInternet: Boolean,
    val hasDefaultRoute: Boolean,
    val hasAddress: Boolean,
    val transportRank: Int = TRANSPORT_RANK_OTHER,
    val isValidated: Boolean = false,
)

internal fun filterIncludeApps(ownPackage: String, include: List<String>): List<String> =
    include.filter { it.isNotBlank() && it != ownPackage }

internal fun shouldHandoverOnNetworkUp(
    newRank: Int,
    maxOtherInternetRank: Int,
    hadOtherLive: Boolean,
    elapsedSinceWatchStartMs: Long,
    debounceMs: Long,
): Boolean =
    hadOtherLive &&
        elapsedSinceWatchStartMs >= debounceMs &&
        newRank >= maxOtherInternetRank

// при переподключении activeNetwork часто указывает на наш же tun0; живой VALIDATED бьёт мёртвый Wi-Fi без WAN,
// а при белых списках без INTERNET берём физический маршрут по умолчанию, отсекая IMS/MMS
internal fun <K> pickPhysicalUnderlying(
    active: K?,
    candidates: List<UnderlyingCandidate<K>>,
): K? {
    val physical = candidates.filter { !it.isVpn }
    if (physical.isEmpty()) return null

    fun pickTier(tier: List<UnderlyingCandidate<K>>): K? {
        if (tier.isEmpty()) return null
        if (active != null && tier.any { it.network == active }) return active
        return tier.maxWithOrNull(
            compareBy<UnderlyingCandidate<K>>(
                { it.transportRank },
                { it.hasDefaultRoute && it.hasAddress },
            ),
        )?.network
    }

    pickTier(physical.filter { it.hasInternet && it.isValidated })?.let { return it }
    pickTier(physical.filter { it.hasInternet })?.let { return it }
    return pickTier(physical.filter { !it.hasInternet && it.hasDefaultRoute && it.hasAddress })
}

internal fun ipv4SubnetOf(raw: ByteArray, prefixLength: Int): String? {
    if (raw.size != 4) return null
    val a = raw[0].toInt() and 0xff
    val b = raw[1].toInt() and 0xff
    if (a == 127 || (a == 169 && b == 254)) return null
    val bits = prefixLength.coerceIn(0, 32)
    val addr = (a shl 24) or
        (b shl 16) or
        ((raw[2].toInt() and 0xff) shl 8) or
        (raw[3].toInt() and 0xff)
    val mask = if (bits == 0) 0 else (-1 shl (32 - bits))
    val net = addr and mask
    return "${(net ushr 24) and 0xff}.${(net ushr 16) and 0xff}.${(net ushr 8) and 0xff}.${net and 0xff}/$bits"
}

internal fun ipv6Prefix64Of(raw: ByteArray, prefixLength: Int): String? {
    if (raw.size != 16) return null
    val b0 = raw[0].toInt() and 0xff
    val b1 = raw[1].toInt() and 0xff
    // loopback ::1, unspecified :: и link-local fe80::/10 не годятся в признак сети
    if (raw.all { it.toInt() == 0 }) return null
    if (raw.take(15).all { it.toInt() == 0 } && (raw[15].toInt() and 0xff) == 1) return null
    if (b0 == 0xfe && (b1 and 0xc0) == 0x80) return null
    val bits = prefixLength.coerceIn(0, 64)
    val out = ByteArray(8)
    for (i in 0 until 8) {
        val rem = bits - i * 8
        out[i] = when {
            rem >= 8 -> raw[i]
            rem <= 0 -> 0
            else -> (raw[i].toInt() and (0xff shl (8 - rem))).toByte()
        }
    }
    val hex = out.joinToString("") { "%02x".format(it.toInt() and 0xff) }
    return "$hex/$bits"
}

// без SSID и геолокации: сотовые вышки идут одной меткой cell, а разные Wi-Fi различаются подсетью, шлюзом и тарификацией
internal fun physicalNetworkTagOf(
    kind: String,
    metered: Boolean,
    iface: String,
    ipv4Subnets: Collection<String>,
    ipv4Gateways: Collection<String>,
    ipv4Dns: Collection<String>,
    ipv6Prefixes: Collection<String> = emptyList(),
): String? {
    if (kind.isEmpty()) return null
    if (kind == "cell") return "cell"
    val body = if (ipv4Subnets.isNotEmpty() || ipv4Gateways.isNotEmpty()) {
        "$kind|m=${if (metered) 1 else 0}|if=$iface" +
            "|sub=${ipv4Subnets.toSortedSet().joinToString(",")}" +
            "|gw=${ipv4Gateways.toSortedSet().joinToString(",")}" +
            "|dns=${ipv4Dns.toSortedSet().joinToString(",")}"
    } else if (ipv6Prefixes.isNotEmpty()) {
        "$kind|m=${if (metered) 1 else 0}|if=$iface|v6=${ipv6Prefixes.toSortedSet().joinToString(",")}"
    } else {
        "$kind|m=${if (metered) 1 else 0}|if=$iface"
    }
    val digest = java.security.MessageDigest.getInstance("SHA-256")
        .digest(body.toByteArray(Charsets.UTF_8))
    val shortHex = digest.take(5).joinToString("") { "%02x".format(it.toInt() and 0xff) }
    return "$kind:$shortHex"
}

internal class MemoryWatch {
    private var last = 0L
    private var threshold = 1024L * 1024 * 1024

    fun alarms(total: Long): List<String> {
        val alarms = ArrayList<String>(2)
        if (total >= threshold) {
            while (total >= threshold) threshold *= 2
            alarms.add("now above ${megabytes(threshold / 2)}")
        }
        if (last > 0 && total - last >= GROWTH_ALARM) {
            alarms.add("grew by ${megabytes(total - last)} since last time")
        }
        last = total
        return alarms
    }

    private companion object {
        const val GROWTH_ALARM = 256L * 1024 * 1024
    }
}

// у VmRSS килобайты, у Threads штуки
internal fun statusField(lines: Sequence<String>, key: String): Long? =
    lines.firstOrNull { it.startsWith("$key:") }
        ?.substringAfter(':')?.trim()?.substringBefore(' ')?.toLongOrNull()

internal fun megabytes(bytes: Long): String = "${bytes / (1024 * 1024)} MB"

internal fun formatSpeed(bytesPerSec: Long): String = when {
    bytesPerSec >= 1024 * 1024 ->
        String.format(java.util.Locale.US, "%.1f MB/s", bytesPerSec / (1024.0 * 1024.0))
    bytesPerSec >= 1024 ->
        String.format(java.util.Locale.US, "%.1f KB/s", bytesPerSec / 1024.0)
    else -> "$bytesPerSec B/s"
}

internal fun formatUptime(ms: Long): String {
    val s = ms / 1000
    val h = s / 3600
    val m = (s % 3600) / 60
    val sec = s % 60
    return when {
        h > 0 -> "${h}h ${m}m"
        m > 0 -> "${m}m ${sec}s"
        else -> "${sec}s"
    }
}

internal fun notificationBody(
    showUptime: Boolean,
    showSpeed: Boolean,
    uptimeMs: Long,
    downloadSpeed: Long,
    uploadSpeed: Long,
    connected: String,
    proxyPrefix: String? = null,
): String {
    val parts = ArrayList<String>(4)
    if (!proxyPrefix.isNullOrEmpty()) parts.add(proxyPrefix)
    if (showUptime) parts.add(formatUptime(uptimeMs))
    if (showSpeed) {
        parts.add("↓ ${formatSpeed(downloadSpeed)}")
        parts.add("↑ ${formatSpeed(uploadSpeed)}")
    }
    return if (parts.isEmpty()) connected else parts.joinToString("  ·  ")
}

// при белых списках прошивка снимает INTERNET с живой сотовой сети, смотрим и маршрут по умолчанию
internal class PhysicalNetworkWatch<K> {
    private data class ReportedCaps(
        val isVpn: Boolean,
        val hasInternet: Boolean,
    )

    private data class ReportedLink(
        val hasDefaultRoute: Boolean,
        val hasAddress: Boolean,
        val dnsServers: List<String>,
    )

    private val internet = LinkedHashSet<K>()
    private val routed = LinkedHashSet<K>()
    private val current = LinkedHashSet<K>()
    private val capsByNet = LinkedHashMap<K, ReportedCaps>()
    private val linkByNet = LinkedHashMap<K, ReportedLink>()
    private var seenRealLink = false

    var count: Int = -1
        private set

    var changes: Int = 0
        private set

    val fallbackUnderlying: K?
        @Synchronized get() = internet.lastOrNull() ?: routed.lastOrNull()

    @Synchronized
    fun isKnownVpn(network: K): Boolean? = capsByNet[network]?.isVpn

    @Synchronized
    fun cachedPhysicalDns(): List<String> {
        val withInternet = LinkedHashSet<String>()
        val whitelistRouted = LinkedHashSet<String>()
        val nets = LinkedHashSet<K>()
        nets.addAll(internet)
        nets.addAll(routed)
        nets.addAll(linkByNet.keys)
        for (net in nets) {
            val caps = capsByNet[net] ?: continue
            if (caps.isVpn) continue
            val link = linkByNet[net] ?: continue
            val hasRoute = link.hasDefaultRoute && link.hasAddress
            if (!caps.hasInternet && !hasRoute) continue
            val bucket = if (caps.hasInternet) withInternet else whitelistRouted
            for (raw in link.dnsServers) {
                usablePhysicalDnsServer(raw)?.let { bucket.add(it) }
            }
        }
        return (withInternet + whitelistRouted).toList()
    }

    @Synchronized
    fun reset() {
        internet.clear()
        routed.clear()
        current.clear()
        capsByNet.clear()
        linkByNet.clear()
        seenRealLink = false
        count = -1
    }

    @Synchronized
    fun onInternetAvailable(network: K): Boolean {
        val hadOther = current.any { it != network }
        internet.add(network)
        sync()
        return hadOther
    }

    @Synchronized
    fun onInternetLost(network: K): K? {
        internet.remove(network)
        sync()
        return internet.lastOrNull() ?: routed.lastOrNull()
    }

    @Synchronized
    fun onCapabilitiesReported(
        network: K,
        isVpn: Boolean,
        hasInternet: Boolean = false,
    ): K? {
        capsByNet[network] = ReportedCaps(isVpn = isVpn, hasInternet = hasInternet)
        recomputeRoute(network)
        sync()
        return fallbackUnderlying
    }

    @Synchronized
    fun onLinkPropertiesReported(
        network: K,
        hasDefaultRoute: Boolean,
        hasAddress: Boolean,
        dnsServers: List<String> = emptyList(),
    ): K? {
        linkByNet[network] = ReportedLink(
            hasDefaultRoute = hasDefaultRoute,
            hasAddress = hasAddress,
            dnsServers = dnsServers,
        )
        recomputeRoute(network)
        sync()
        return fallbackUnderlying
    }

    @Synchronized
    fun onRouteChanged(
        network: K,
        isVpn: Boolean,
        hasDefaultRoute: Boolean,
        hasAddress: Boolean,
    ) {
        capsByNet[network] = ReportedCaps(
            isVpn = isVpn,
            hasInternet = capsByNet[network]?.hasInternet ?: false,
        )
        linkByNet[network] = ReportedLink(
            hasDefaultRoute = hasDefaultRoute,
            hasAddress = hasAddress,
            dnsServers = linkByNet[network]?.dnsServers ?: emptyList(),
        )
        recomputeRoute(network)
        sync()
    }

    @Synchronized
    fun onNetworkLost(network: K) {
        internet.remove(network)
        routed.remove(network)
        capsByNet.remove(network)
        linkByNet.remove(network)
        sync()
    }

    private fun recomputeRoute(network: K) {
        val caps = capsByNet[network]
        val link = linkByNet[network]
        if (caps != null && !caps.isVpn && link != null && link.hasDefaultRoute && link.hasAddress) {
            routed.add(network)
        } else {
            routed.remove(network)
        }
    }

    private fun sync() {
        val live = LinkedHashSet<K>(internet.size + routed.size)
        live.addAll(internet)
        live.addAll(routed)
        if (live.isNotEmpty()) seenRealLink = true
        if (!seenRealLink || live == current) return
        current.clear()
        current.addAll(live)
        count = current.size
        changes++
    }
}
