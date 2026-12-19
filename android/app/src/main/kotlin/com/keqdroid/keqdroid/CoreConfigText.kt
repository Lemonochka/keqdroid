package com.keqdroid.keqdroid

import org.json.JSONObject

// JSONStringer экранирует слэш, а такого escape go-yaml не знает (scannerc.go): yaml: found unknown escape character.
// Слэши есть в любом конфиге, поэтому ломался любой. \\ копируем парой, чтобы следующий слэш не сошёл за экранированный
internal fun yamlSafeJson(json: String): String {
    if (!json.contains("\\/")) return json
    val out = StringBuilder(json.length)
    var i = 0
    while (i < json.length) {
        val c = json[i]
        if (c == '\\' && i + 1 < json.length) {
            val next = json[i + 1]
            if (next == '/') out.append('/') else out.append(c).append(next)
            i += 2
            continue
        }
        out.append(c)
        i++
    }
    return out.toString()
}

internal class SessionLogLevel(val config: String, val floor: Int)

// строку о поднятом TUN mihomo пишет на info, и при warning подключение ждало её четыре секунды;
// без поля он и так пишет на info
internal fun mihomoSessionLogLevel(text: String): SessionLogLevel? {
    val levels = listOf("debug", "info", "warning", "error", "silent")
    val value = (Regex(""""log-level"\s*:\s*"(\w+)"""").find(text)
        ?: Regex("""(?m)^log-level:\s*['"]?(\w+)""").find(text))
        ?.groups?.get(1)
        ?: return null
    val chosen = levels.indexOf(value.value.lowercase())
    if (chosen <= levels.indexOf("info")) return null
    return SessionLogLevel(text.replaceRange(value.range, "info"), chosen)
}

internal fun xrayLogFloor(loglevel: String): Int? {
    val levels = listOf("debug", "info", "warning", "error", "none")
    val chosen = levels.indexOf(loglevel.lowercase())
        .let { if (it < 0) levels.indexOf("warning") else it }
    return chosen.takeIf { it > levels.indexOf("info") }
}

internal fun xraySessionLogLevel(text: String): SessionLogLevel? {
    val json = JSONObject(text)
    val log = json.optJSONObject("log") ?: JSONObject().also { json.put("log", it) }
    // без поля xray пишет с warning
    val chosen = xrayLogFloor(log.optString("loglevel", "warning")) ?: return null
    log.put("loglevel", "info")
    return SessionLogLevel(json.toString(), chosen)
}

internal fun xrayHasTunInbound(text: String): Boolean {
    val inbounds = JSONObject(text).optJSONArray("inbounds") ?: return false
    for (i in 0 until inbounds.length()) {
        if (inbounds.optJSONObject(i)?.optString("protocol") == "tun") return true
    }
    return false
}

// MTU fd-устройства ядру спросить неоткуда, а при расхождении с интерфейсом ядро ОС отбросит пакеты при записи в tun
internal fun xrayConfigWithTunMtu(text: String): String {
    val root = JSONObject(text)
    val inbounds = root.optJSONArray("inbounds")
        ?: throw IllegalStateException("xray config has no inbounds")
    for (i in 0 until inbounds.length()) {
        val inbound = inbounds.optJSONObject(i) ?: continue
        if (inbound.optString("protocol") != "tun") continue
        val settings = inbound.optJSONObject("settings") ?: JSONObject()
        settings.put("mtu", KeqdisVpnService.TUN_MTU)
        inbound.put("settings", settings)
        return root.toString()
    }
    throw IllegalStateException("xray config has no tun inbound")
}

// IPv6 у интерфейса только если Dart пустил его через VPN; адрес лежит в конфиге, чтобы плитка и перезапуск
// подняли интерфейс так же. Без адреса/маршрута и allowFamily(AF_INET6) Android сам закрывает IPv6 для VPN
internal fun configAllowsIpv6(root: JSONObject): Boolean {
    if (root.optBoolean("keqdroid-tun-close-ipv6", false)) return false
    if (root.has("ipv6") && (root.isNull("ipv6") || !root.optBoolean("ipv6", false))) return false
    val dns = root.optJSONObject("dns")
    if (dns != null && dns.has("ipv6") && (dns.isNull("ipv6") || !dns.optBoolean("ipv6", false))) {
        return false
    }
    return true
}

internal fun tunIpv6Of(text: String, mihomo: Boolean): Pair<String, Int>? {
    val root = JSONObject(text)
    if (mihomo) {
        if (root.optBoolean("keqdroid-tun-close-ipv6", false) ||
            (root.has("ipv6") && (root.isNull("ipv6") || !root.optBoolean("ipv6", false)))
        ) {
            return null
        }
    } else {
        val dns = root.optJSONObject("dns")
        val queryStrategy = dns?.optString("queryStrategy", "")?.trim()?.lowercase()
        val rules = root.optJSONObject("routing")?.optJSONArray("rules")
        val closesIpv6 = (0 until (rules?.length() ?: 0)).any { idx ->
            val r = rules?.optJSONObject(idx) ?: return@any false
            r.optString("ruleTag") == "tun-ipv6"
        }
        if (closesIpv6 && queryStrategy == "useipv4") return null
    }
    val addresses = if (mihomo) {
        root.optJSONObject("tun")?.optJSONArray("inet6-address")
    } else {
        val inbounds = root.optJSONArray("inbounds")
        (0 until (inbounds?.length() ?: 0))
            .mapNotNull { inbounds?.optJSONObject(it) }
            .firstOrNull { it.optString("protocol") == "tun" }
            ?.optJSONObject("settings")
            ?.optJSONArray("gateway")
    } ?: return null
    for (i in 0 until addresses.length()) {
        val entry = addresses.optString(i)
        if (!entry.contains(':')) continue
        val address = entry.substringBefore('/')
        val prefix = entry.substringAfter('/', "128").toIntOrNull() ?: continue
        if (prefix in 0..128) return address to prefix
    }
    return null
}

internal fun mihomoConfigWithTunFd(text: String, tunFd: Int): String {
    val root = JSONObject(text)
    val tun = root.optJSONObject("tun")
        ?: throw IllegalStateException(
            "mihomo config has no `tun` section — the core cannot take over " +
                "the tunnel without it"
        )
    tun.put("file-descriptor", tunFd)
    tun.put("mtu", KeqdisVpnService.TUN_MTU)
    root.put("tun", tun)
    return yamlSafeJson(root.toString())
}

// файл обнуляется по размеру: если он стал короче метки, новое в нём всё
internal fun textSince(bytes: ByteArray, from: Long): String {
    val start = if (from in 0..bytes.size.toLong()) from.toInt() else 0
    return String(bytes, start, bytes.size - start, Charsets.UTF_8)
}

internal fun logTail(lines: List<String>, maxLines: Int, maxChars: Int): String {
    val tail = lines
        .filter { it.isNotBlank() }
        .takeLast(maxLines)
        .joinToString("\n")
        .takeLast(maxChars)
    return if (tail.isBlank()) "" else "\n$tail"
}

internal fun mihomoTunFailure(log: String): String? =
    log.lineSequence()
        .lastOrNull { it.contains(KeqdisVpnService.MIHOMO_TUN_FAILED) }
        ?.substringAfter(KeqdisVpnService.MIHOMO_TUN_FAILED)
        ?.trim()
        ?.take(300)

internal fun mihomoApiOf(controller: String, secret: String): Pair<Int, String>? {
    val port = controller.substringAfterLast(':', "").toIntOrNull() ?: 0
    return if (port <= 0 || secret.isEmpty()) null else port to secret
}

private val IP_LITERAL_CHARS = Regex("^[0-9a-fA-F:.]+$")

// отсекаем петлю, адрес нашего TUN и пулы Fake IP, чтобы ядро не зациклило резолв на себя
internal fun usablePhysicalDnsServer(raw: String?): String? {
    val trimmed = raw?.trim()?.removePrefix("[")?.removeSuffix("]") ?: return null
    if (trimmed.isEmpty() || '%' in trimmed || !IP_LITERAL_CHARS.matches(trimmed)) return null
    // getByName("1.1") принимает сокращённую запись 1.0.0.1 и может полезть в DNS на мусорной строке
    if (':' !in trimmed) {
        val parts = trimmed.split('.')
        if (parts.size != 4 || parts.any {
                it.length !in 1..3 || (it.length > 1 && it.startsWith('0')) ||
                    (it.toIntOrNull() ?: -1) !in 0..255
            }) return null
    }
    if (trimmed == "0.0.0.0" || trimmed == "::") return null
    val addr = runCatching { java.net.InetAddress.getByName(trimmed) }.getOrNull() ?: return null
    if (addr.isAnyLocalAddress || addr.isLoopbackAddress || addr.isLinkLocalAddress || addr.isMulticastAddress) {
        return null
    }
    val b = addr.address
    if (b.size == 4) {
        val b0 = b[0].toInt() and 0xff
        val b1 = b[1].toInt() and 0xff
        val b2 = b[2].toInt() and 0xff
        val b3 = b[3].toInt() and 0xff
        if (b0 == 0 || b0 == 127 || b0 >= 224) return null
        if (b0 == 169 && b1 == 254) return null
        if (b0 == 172 && b1 == 19 && b2 == 0 && b3 in 0..3) return null
        if (b0 == 198 && (b1 == 18 || b1 == 19)) return null
        return "$b0.$b1.$b2.$b3"
    }
    if (b.size == 16) {
        val b0 = b[0].toInt() and 0xff
        val b1 = b[1].toInt() and 0xff
        val b2 = b[2].toInt() and 0xff
        val b3 = b[3].toInt() and 0xff
        val b4 = b[4].toInt() and 0xff
        val b5 = b[5].toInt() and 0xff
        val v4Mapped = (0 until 10).all { b[it].toInt() == 0 } &&
            (b[10].toInt() and 0xff) == 0xff &&
            (b[11].toInt() and 0xff) == 0xff
        if (v4Mapped) {
            val v4 = "${b[12].toInt() and 0xff}.${b[13].toInt() and 0xff}." +
                "${b[14].toInt() and 0xff}.${b[15].toInt() and 0xff}"
            return usablePhysicalDnsServer(v4)
        }
        if (b0 == 0x20 && b1 == 0x01 && b2 == 0x00 && b3 == 0x02 && b4 == 0x00 && b5 == 0x00) return null
        if (b0 == 0xfc && b1 == 0x00 && (b2 and 0xc0) == 0) return null
        if (b0 == 0xfd && b1 == 0xfe && b2 == 0xdc && b3 == 0xba && b4 == 0x98 && b5 == 0x76) return null
        return "[${trimmed.lowercase()}]"
    }
    return null
}

internal fun plainPhysicalDns(privateDns: Boolean, addresses: List<String>): List<String> =
    if (privateDns) emptyList() else addresses.mapNotNull(::usablePhysicalDnsServer).distinct()

// на Android у mihomo нет /etc/resolv.conf, и system уезжает на 114.114.114.114; подставляем живые DNS сети под туннелем
internal fun mihomoConfigWithPhysicalDns(text: String, physicalDns: List<String>): String {
    val trimmed = text.trimStart()
    if (!trimmed.startsWith("{")) return text
    val root = runCatching { JSONObject(text) }.getOrNull() ?: return text
    val dns = root.optJSONObject("dns") ?: return text
    val usable = physicalDns.mapNotNull(::usablePhysicalDnsServer).distinct()
    val ipv6Allowed = configAllowsIpv6(root)
    val usableV4 = usable.filterNot { it.startsWith("[") }
    val generalServers = if (ipv6Allowed) usable else usableV4
    // для разрешения адреса самого прокси-сервера сохраняем IPv6 fallback на IPv6-only/NAT64 сетях
    val bootstrapServers = if (ipv6Allowed || usableV4.isNotEmpty()) generalServers else usable
    var changed = false

    // parseNameServerPolicy принимает и строку, и массив; при отсутствии безопасного физического DNS строку не удаляем, иначе запрос уйдёт в чужой резолвер
    fun rewrite(
        obj: JSONObject,
        key: String,
        directSuffix: Boolean,
        scalar: Boolean = false,
        servers: List<String> = generalServers,
    ) {
        fun directSystem(value: Any?): Boolean = value == "system" || value == "system://" ||
            value == "system://#DIRECT" || value == "dhcp://system"
        // transform() в ядре отбрасывает селектор прокси у system-клиента, поэтому system://#VPN нельзя молча превращать в DIRECT
        fun system(value: Any?): Boolean = directSystem(value) ||
            (value is String && value.startsWith("system://", ignoreCase = true))
        val current = when (val value = obj.opt(key)) {
            is org.json.JSONArray -> (0 until value.length()).map { value.opt(it) }
            else -> if (scalar && system(value)) listOf(value) else return
        }
        if (current.none(::system)) return
        val usableGroup = servers.isNotEmpty() && current.none { system(it) && !directSystem(it) }
        val out = LinkedHashSet<Any?>()
        for (entry in current) {
            if (system(entry)) {
                if (usableGroup) {
                    for (ip in servers) out.add(if (directSuffix) "$ip#DIRECT" else ip)
                }
            } else if (usableGroup || (entry is String &&
                    entry.substringBefore("://").lowercase() in setOf("https", "tls", "quic", "rcode") &&
                    "://" in entry)
            ) {
                out.add(entry)
            }
        }
        if (out.isEmpty()) out.add("rcode://server_failure")
        obj.put(key, org.json.JSONArray(out.toList()))
        changed = true
    }

    rewrite(dns, "nameserver", directSuffix = true, servers = generalServers)
    rewrite(dns, "fallback", directSuffix = true, servers = generalServers)
    rewrite(dns, "proxy-server-nameserver", directSuffix = false, servers = bootstrapServers)
    rewrite(dns, "direct-nameserver", directSuffix = false, servers = generalServers)
    for (section in listOf("nameserver-policy", "proxy-server-nameserver-policy")) {
        val policy = dns.optJSONObject(section) ?: continue
        val isBootstrap = section == "proxy-server-nameserver-policy"
        val keys = policy.keys().asSequence().filterIsInstance<String>().toList()
        for (key in keys) {
            rewrite(
                policy,
                key,
                directSuffix = !isBootstrap,
                scalar = true,
                servers = if (isBootstrap) bootstrapServers else generalServers,
            )
        }
    }
    if (!changed) return text
    root.put("dns", dns)
    return yamlSafeJson(root.toString())
}

internal fun shouldApplyMihomoHandoverConfig(lastApplied: String?, nextFinal: String): Boolean =
    lastApplied != nextFinal
