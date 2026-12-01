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

internal data class UnderlyingCandidate<K>(
    val network: K,
    val isVpn: Boolean,
    val hasInternet: Boolean,
    val hasDefaultRoute: Boolean,
    val hasAddress: Boolean,
    val isWifiOrEthernet: Boolean = false,
)

internal fun filterIncludeApps(ownPackage: String, include: List<String>): List<String> =
    include.filter { it.isNotBlank() && it != ownPackage }

internal fun <K> shouldHandoverPrimaryNetwork(
    previousPrimary: K?,
    nextPrimary: K?,
    hadOtherLive: Boolean,
    elapsedSinceWatchStartMs: Long,
    debounceMs: Long,
): Boolean =
    hadOtherLive &&
        elapsedSinceWatchStartMs >= debounceMs &&
        (nextPrimary == null || nextPrimary != previousPrimary)

// при переподключении activeNetwork часто указывает на наш же tun0; при белых списках берём живой маршрут без INTERNET
internal fun <K> pickPhysicalUnderlying(
    active: K?,
    candidates: List<UnderlyingCandidate<K>>,
): K? {
    val byNet = candidates.associateBy { it.network }
    active?.let { net ->
        val c = byNet[net]
        if (c != null && !c.isVpn && (c.hasInternet || (c.hasDefaultRoute && c.hasAddress))) {
            return net
        }
    }
    return candidates.firstOrNull { !it.isVpn && it.hasInternet && it.isWifiOrEthernet }?.network
        ?: candidates.firstOrNull { !it.isVpn && it.hasInternet }?.network
        ?: candidates.firstOrNull { !it.isVpn && it.hasDefaultRoute && it.hasAddress && it.isWifiOrEthernet }?.network
        ?: candidates.firstOrNull { !it.isVpn && it.hasDefaultRoute && it.hasAddress }?.network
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
): String {
    val parts = ArrayList<String>(3)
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
