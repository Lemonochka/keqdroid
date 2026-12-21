package com.keqdroid.keqdroid

import org.json.JSONException
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

// org.json тут настоящий андроидный: на чистой JVM другая реализация, она слэш не экранирует
@RunWith(RobolectricTestRunner::class)
class CoreConfigJsonTest {

    @Test
    fun `android's JSON writer escapes slashes, the reason mihomo needs yamlSafeJson`() {
        assertEquals("""{"u":"a\/b"}""", JSONObject().put("u", "a/b").toString())
    }

    @Test
    fun `the tunnel descriptor goes into a mihomo config that go-yaml can still read`() {
        val config = """{"mixed-port":2080,"external-controller":"127.0.0.1:9090",""" +
            """"rule-providers":{"ru":{"type":"http","url":"https://example.com/lists/ru.yaml",""" +
            """"path":"./rules/ru.yaml"}},"tun":{"enable":true,"stack":"system"}}"""
        val out = mihomoConfigWithTunFd(config, 42)

        assertFalse(out, out.contains("\\/"))
        val back = JSONObject(out)
        val tun = back.getJSONObject("tun")
        assertEquals(42, tun.getInt("file-descriptor"))
        assertEquals(KeqdisVpnService.TUN_MTU, tun.getInt("mtu"))
        assertTrue(tun.getBoolean("enable"))
        assertEquals("system", tun.getString("stack"))
        val ru = back.getJSONObject("rule-providers").getJSONObject("ru")
        assertEquals("https://example.com/lists/ru.yaml", ru.getString("url"))
        assertEquals("./rules/ru.yaml", ru.getString("path"))
    }

    @Test
    fun `a backslash before a slash in a value survives the rewrite`() {
        val value = "geosite\\/x"
        val config = JSONObject().put("tun", JSONObject()).put("rule", value).toString()
        assertEquals(value, JSONObject(mihomoConfigWithTunFd(config, 7)).getString("rule"))
    }

    @Test
    fun `a mihomo config without a tun section cannot take the tunnel`() {
        assertThrows(IllegalStateException::class.java) { mihomoConfigWithTunFd("""{"mode":"rule"}""", 42) }
    }

    @Test
    fun `xray gets the interface MTU on its tun inbound only`() {
        val config = """{"inbounds":[{"tag":"socks-in","protocol":"socks","port":2080},""" +
            """{"tag":"tun-in","protocol":"tun","settings":{"name":"xray0"}}],"outbounds":[]}"""
        val inbounds = JSONObject(xrayConfigWithTunMtu(config)).getJSONArray("inbounds")
        assertFalse(inbounds.getJSONObject(0).has("settings"))
        val settings = inbounds.getJSONObject(1).getJSONObject("settings")
        assertEquals(KeqdisVpnService.TUN_MTU, settings.getInt("mtu"))
        assertEquals("xray0", settings.getString("name"))
    }

    @Test
    fun `a tun inbound without settings gets them`() {
        val out = JSONObject(xrayConfigWithTunMtu("""{"inbounds":[{"protocol":"tun"}]}"""))
        assertEquals(
            KeqdisVpnService.TUN_MTU,
            out.getJSONArray("inbounds").getJSONObject(0).getJSONObject("settings").getInt("mtu"),
        )
    }

    @Test
    fun `xray config without a tun inbound is refused`() {
        assertThrows(IllegalStateException::class.java) {
            xrayConfigWithTunMtu("""{"inbounds":[{"protocol":"socks"}]}""")
        }
        assertThrows(IllegalStateException::class.java) { xrayConfigWithTunMtu("""{"outbounds":[]}""") }
    }

    @Test
    fun `the tunnel is xray's own only when the config has a tun inbound`() {
        assertTrue(xrayHasTunInbound("""{"inbounds":[{"protocol":"socks"},{"protocol":"tun"}]}"""))
        assertFalse(xrayHasTunInbound("""{"inbounds":[{"protocol":"socks"}]}"""))
        assertFalse(xrayHasTunInbound("""{"outbounds":[]}"""))
        assertFalse(xrayHasTunInbound("""{"inbounds":[1,"tun",null]}"""))
    }

    @Test
    fun `a broken config is reported, not read as having no tunnel`() {
        assertThrows(JSONException::class.java) { xrayHasTunInbound("{inbounds:") }
        assertThrows(JSONException::class.java) { xraySessionLogLevel("not json") }
    }

    @Test
    fun `xray session log is raised to info and the rest of the config is kept`() {
        val raised = xraySessionLogLevel("""{"log":{"loglevel":"error","access":"none"},"inbounds":[]}""")!!
        assertEquals(3, raised.floor)
        val back = JSONObject(raised.config)
        assertEquals("info", back.getJSONObject("log").getString("loglevel"))
        assertEquals("none", back.getJSONObject("log").getString("access"))
        assertEquals(0, back.getJSONArray("inbounds").length())
    }

    @Test
    fun `xray without a log section is raised from its default warning`() {
        val raised = xraySessionLogLevel("""{"inbounds":[]}""")!!
        assertEquals(2, raised.floor)
        assertEquals("info", JSONObject(raised.config).getJSONObject("log").getString("loglevel"))
    }

    @Test
    fun `xray already at info or debug runs its own config`() {
        assertNull(xraySessionLogLevel("""{"log":{"loglevel":"Info"}}"""))
        assertNull(xraySessionLogLevel("""{"log":{"loglevel":"debug"}}"""))
    }

    @Test
    fun `IPv6 of the tunnel comes from the config Dart wrote, for either core`() {
        val xray = """{"inbounds":[{"tag":"socks-in","protocol":"socks"},""" +
            """{"tag":"tun-in","protocol":"tun","settings":{"name":"tun0","gateway":["fdfe:dcba:9876::1/126"]}}]}"""
        assertEquals("fdfe:dcba:9876::1" to 126, tunIpv6Of(xray, mihomo = false))

        val mihomo = """{"tun":{"enable":true,"inet6-address":["fdfe:dcba:9876::1/126"]}}"""
        assertEquals("fdfe:dcba:9876::1" to 126, tunIpv6Of(mihomo, mihomo = true))
    }

    @Test
    fun `no IPv6 in the config leaves the tunnel IPv4 only, as before`() {
        assertNull(tunIpv6Of("""{"inbounds":[{"tag":"tun-in","protocol":"tun","settings":{"name":"tun0","mtu":9000}}]}""", mihomo = false))
        assertNull(tunIpv6Of("""{"tun":{"enable":true}}""", mihomo = true))
        // пустой список у mihomo отправляет IPv6 мимо VPN; на телефоне его не бывает, но и адреса из него нет
        assertNull(tunIpv6Of("""{"tun":{"enable":true,"inet6-address":[]}}""", mihomo = true))
        assertNull(tunIpv6Of("""{"inbounds":[{"protocol":"tun","settings":{"gateway":["172.19.0.1/30"]}}]}""", mihomo = false))
        assertNull(tunIpv6Of("""{"ipv6":false,"tun":{"enable":true,"inet6-address":["fdfe:dcba:9876::1/126"]}}""", mihomo = true))
        assertNull(tunIpv6Of("""{"ipv6":true,"keqdroid-tun-close-ipv6":true,"tun":{"enable":true,"inet6-address":["fdfe:dcba:9876::1/126"]}}""", mihomo = true))
    }

    @Test
    fun `mihomoConfigWithPhysicalDns replaces Android broken system token and appends direct fallback`() {
        val raw = """
            {
              "dns": {
                "enable": true,
                "nameserver": ["system", "https://1.1.1.1/dns-query"],
                "direct-nameserver": ["https://1.1.1.1/dns-query", "1.1.1.1", "system"],
                "nameserver-policy": {
                  "+.corp.example": ["system"]
                }
              }
            }
        """.trimIndent()
        val out = mihomoConfigWithPhysicalDns(raw, listOf("83.149.24.2", "[2a02:6b8::feed:0ff]"))
        assertFalse(out, out.contains("\\/"))
        val updated = JSONObject(out).getJSONObject("dns")

        val ns = updated.getJSONArray("nameserver")
        assertEquals(
            listOf("83.149.24.2#DIRECT", "[2a02:6b8::feed:0ff]#DIRECT", "https://1.1.1.1/dns-query"),
            (0 until ns.length()).map { ns.getString(it) },
        )
        val direct = updated.getJSONArray("direct-nameserver")
        assertEquals(
            listOf("https://1.1.1.1/dns-query", "1.1.1.1", "83.149.24.2", "[2a02:6b8::feed:0ff]"),
            (0 until direct.length()).map { direct.getString(it) },
        )
        val policy = updated.getJSONObject("nameserver-policy").getJSONArray("+.corp.example")
        assertEquals(
            listOf("83.149.24.2#DIRECT", "[2a02:6b8::feed:0ff]#DIRECT"),
            (0 until policy.length()).map { policy.getString(it) },
        )
    }

    @Test
    fun `mihomoConfigWithPhysicalDns does not leak plain physical DNS into custom direct-nameserver without system`() {
        val raw = """
            {
              "dns": {
                "enable": true,
                "nameserver": ["https://dns.quad9.net/dns-query"],
                "direct-nameserver": ["https://dns.quad9.net/dns-query"]
              }
            }
        """.trimIndent()
        val out = mihomoConfigWithPhysicalDns(raw, listOf("83.149.24.2"))
        assertEquals(raw, out)
    }

    @Test
    fun `handover config fails closed instead of falling back to 114 when physical DNS disappears`() {
        val raw = """{"dns":{"enable":true,"nameserver":["system"]}}"""
        val onWifi = mihomoConfigWithPhysicalDns(raw, listOf("192.168.1.1"))
        val afterWifiLost = mihomoConfigWithPhysicalDns(raw, emptyList())

        assertEquals("""{"dns":{"enable":true,"nameserver":["rcode://server_failure"]}}""", afterWifiLost)
        assertTrue(shouldApplyMihomoHandoverConfig(lastApplied = onWifi, nextFinal = afterWifiLost))
        assertFalse(shouldApplyMihomoHandoverConfig(lastApplied = afterWifiLost, nextFinal = afterWifiLost))
    }
}
