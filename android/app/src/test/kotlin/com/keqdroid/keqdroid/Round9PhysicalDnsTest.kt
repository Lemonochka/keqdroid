package com.keqdroid.keqdroid

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

@RunWith(RobolectricTestRunner::class)
class Round9PhysicalDnsTest {
    private fun rewrite(body: String, vararg dns: String): JSONObject {
        val raw = """{"dns":{$body}}"""
        return JSONObject(mihomoConfigWithPhysicalDns(raw, dns.toList())).getJSONObject("dns")
    }

    @Test fun scalarAndArrayPoliciesUseSamePhysicalResolver() {
        val dns = rewrite(
            """"nameserver-policy":{"one.test":"system","two.test":["system"],"vpn.test":"https://1.1.1.1/dns-query#VPN"}""",
            "172.19.0.2", "198.19.10.11", "2001:2::1", "fc00::1", "10.1.2.3", "10.1.2.3", "2001:db8::1"
        )
        val policy = dns.getJSONObject("nameserver-policy")
        val hosts = policy.getJSONArray("one.test")
        assertEquals(2, hosts.length())
        assertEquals("10.1.2.3#DIRECT", hosts.getString(0))
        assertEquals("[2001:db8::1]#DIRECT", hosts.getString(1))
        assertEquals(hosts.toString(), policy.getJSONArray("two.test").toString())
        assertEquals("https://1.1.1.1/dns-query#VPN", policy.getString("vpn.test"))
    }

    @Test fun bootstrapAndDirectPoliciesAreNotSentBackThroughRules() {
        val dns = rewrite(
            """"proxy-server-nameserver":["system"],"proxy-server-nameserver-policy":{"proxy.test":"system"},"direct-nameserver":["system"]""",
            "192.168.10.1"
        )
        val policy = dns.getJSONObject("proxy-server-nameserver-policy")
        assertEquals("192.168.10.1", policy.getJSONArray("proxy.test").getString(0))
        assertEquals("192.168.10.1", dns.getJSONArray("proxy-server-nameserver").getString(0))
        assertEquals("192.168.10.1", dns.getJSONArray("direct-nameserver").getString(0))
    }

    @Test fun noPhysicalResolverDoesNotSelectAnImplicitThirdParty() {
        val dns = rewrite(
            """"nameserver-policy":{"one.test":"system","two.test":["system","https://1.1.1.1/dns-query#DIRECT"]}""",
            "172.19.0.2", "127.0.0.1", "::", "198.18.6.1"
        )
        val policy = dns.getJSONObject("nameserver-policy")
        assertEquals("rcode://server_failure", policy.getJSONArray("one.test").getString(0))
        assertEquals(1, policy.getJSONArray("two.test").length())
        assertEquals("https://1.1.1.1/dns-query#DIRECT", policy.getJSONArray("two.test").getString(0))
    }

    @Test fun explicitEncryptedListsAreUntouched() {
        val config = """{"dns":{"nameserver-policy":{"one.test":["https://1.1.1.1/dns-query#DIRECT"],"two.test":"https://8.8.8.8/dns-query#VPN"}}}"""
        assertEquals(config, mihomoConfigWithPhysicalDns(config, listOf("10.10.0.1")))
    }

    @Test fun noFakeDnsOrShortNumericAddressAccepted() {
        for (ip in listOf("1", "1.1", "192.168", "123", "001.002.003.004", "0x1", "127.0.0.1", "::ffff:198.18.0.9")) {
            assertNull(ip, usablePhysicalDnsServer(ip))
        }
    }

    @Test fun activePrivateDnsMustNotDowngradeToPlaintext() {
        val ips = listOf("172.19.0.2", "10.1.2.3")
        assertTrue(plainPhysicalDns(true, ips).isEmpty())
        assertEquals(listOf("10.1.2.3"), plainPhysicalDns(false, ips))
        val row = rewrite(""""nameserver":["system"]""").getJSONArray("nameserver")
        assertEquals("rcode://server_failure", row.getString(0))
    }

    @Test fun noSilentPlainFallbackInUnavailableSystemGroup() {
        val dns = rewrite(
            """"nameserver-policy":{"one.test":["system","8.8.8.8","udp://8.8.4.4","https://1.1.1.1/dns-query#DIRECT"],"two.test":"dhcp://system","three.test":"system://"}"""
        )
        val policy = dns.getJSONObject("nameserver-policy")
        assertEquals(1, policy.getJSONArray("one.test").length())
        assertEquals("https://1.1.1.1/dns-query#DIRECT", policy.getJSONArray("one.test").getString(0))
        assertEquals("rcode://server_failure", policy.getJSONArray("two.test").getString(0))
        assertEquals("rcode://server_failure", policy.getJSONArray("three.test").getString(0))
    }

    @Test fun explicitSystemUriNeverDropsProxyScope() {
        val dns = rewrite(
            """"nameserver-policy":{"one.test":"system://#DIRECT","two.test":"system://#VPN","three.test":["system://#VPN","https://1.1.1.1/dns-query#VPN"],"four.test":"system#DIRECT"}""",
            "10.1.2.3",
        )
        val policy = dns.getJSONObject("nameserver-policy")
        assertEquals("10.1.2.3#DIRECT", policy.getJSONArray("one.test").getString(0))
        assertEquals("rcode://server_failure", policy.getJSONArray("two.test").getString(0))
        assertEquals("https://1.1.1.1/dns-query#VPN", policy.getJSONArray("three.test").getString(0))
        // With no URI scheme the core parses this as UDP to a host called "system".
        assertEquals("system#DIRECT", policy.getString("four.test"))
    }

    @Test fun ipv6PhysicalDnsIsFilteredWhenConfigDisablesIpv6ExceptBootstrapFallback() {
        val rawDual = """{"ipv6":false,"dns":{"ipv6":false,"nameserver":["system"],"proxy-server-nameserver":["system"],"direct-nameserver":["system"],"nameserver-policy":{"ru.test":"system"}}}"""
        val dualOut = JSONObject(mihomoConfigWithPhysicalDns(rawDual, listOf("10.1.2.3", "2001:db8::1"))).getJSONObject("dns")
        assertEquals(listOf("10.1.2.3#DIRECT"), (0 until dualOut.getJSONArray("nameserver").length()).map { dualOut.getJSONArray("nameserver").getString(it) })
        assertEquals(listOf("10.1.2.3"), (0 until dualOut.getJSONArray("direct-nameserver").length()).map { dualOut.getJSONArray("direct-nameserver").getString(it) })
        assertEquals(listOf("10.1.2.3"), (0 until dualOut.getJSONArray("proxy-server-nameserver").length()).map { dualOut.getJSONArray("proxy-server-nameserver").getString(it) })
        assertEquals(listOf("10.1.2.3#DIRECT"), (0 until dualOut.getJSONObject("nameserver-policy").getJSONArray("ru.test").length()).map { dualOut.getJSONObject("nameserver-policy").getJSONArray("ru.test").getString(it) })

        val v6OnlyOut = JSONObject(mihomoConfigWithPhysicalDns(rawDual, listOf("2001:db8::1"))).getJSONObject("dns")
        assertEquals("rcode://server_failure", v6OnlyOut.getJSONArray("nameserver").getString(0))
        assertEquals("rcode://server_failure", v6OnlyOut.getJSONArray("direct-nameserver").getString(0))
        assertEquals("[2001:db8::1]", v6OnlyOut.getJSONArray("proxy-server-nameserver").getString(0))
    }
}
