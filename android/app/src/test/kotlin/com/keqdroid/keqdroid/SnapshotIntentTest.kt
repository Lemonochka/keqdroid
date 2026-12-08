package com.keqdroid.keqdroid

import android.app.Notification
import android.content.ComponentName
import android.content.Intent
import com.keqdroid.keqdroid.RoboSession.context
import com.keqdroid.keqdroid.RoboSession.prefs
import com.keqdroid.keqdroid.RoboSession.saveSnapshot
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows

@RunWith(RobolectricTestRunner::class)
class SnapshotIntentTest {

    @Test
    fun `nothing saved means no start intent`() {
        assertNull(KeqdisVpnService.snapshotStartIntent(context))
    }

    @Test
    fun `the start intent carries the whole last session`() {
        val config = saveSnapshot(
            tunnelMode = KeqdisVpnService.TUNNEL_MODE_PROXY,
            backend = KeqdisVpnService.VPN_BACKEND_MIHOMO,
            exclude = setOf("com.bank.app"),
        )
        prefs().edit().putString(KeqdisVpnService.KEY_QS_LAST_SERVER_ID, "srv-de-1").commit()
        val intent = KeqdisVpnService.snapshotStartIntent(context)!!

        assertEquals(ComponentName(context, KeqdisVpnService::class.java), intent.component)
        assertEquals(KeqdisVpnService.ACTION_START, intent.action)
        assertEquals(KeqdisVpnService.VPN_BACKEND_MIHOMO, intent.getStringExtra(KeqdisVpnService.EXTRA_VPN_BACKEND))
        assertEquals(KeqdisVpnService.TUNNEL_MODE_PROXY, intent.getStringExtra(KeqdisVpnService.EXTRA_TUNNEL_MODE))
        assertEquals(config.path, intent.getStringExtra(KeqdisVpnService.EXTRA_XRAY_CONFIG))
        assertEquals(10808, intent.getIntExtra("socks_port", -1))
        assertEquals(listOf("com.bank.app"), intent.getStringArrayListExtra("exclude_packages"))
        assertEquals(emptyList<String>(), intent.getStringArrayListExtra("include_packages"))
        assertEquals("user", intent.getStringExtra(KeqdisVpnService.EXTRA_SOCKS_USERNAME))
        assertEquals("pass", intent.getStringExtra(KeqdisVpnService.EXTRA_SOCKS_PASSWORD))
        assertEquals("Frankfurt", intent.getStringExtra(KeqdisVpnService.EXTRA_SERVER_NAME))
        assertEquals("srv-de-1", intent.getStringExtra(KeqdisVpnService.EXTRA_SERVER_ID))
        assertFalse(KeqdisVpnService.startsTunnel(intent))
    }

    @Test
    fun `a record left with the old keqrnel engine reconnects with chain`() {
        saveSnapshot()
        prefs().edit().putString(KeqdisVpnService.KEY_QS_LAST_CORE_ENGINE, KeqdisVpnService.CORE_ENGINE_KEQRNEL).commit()
        assertEquals(
            KeqdisVpnService.CORE_ENGINE_CHAIN,
            KeqdisVpnService.snapshotStartIntent(context)!!.getStringExtra(KeqdisVpnService.EXTRA_CORE_ENGINE),
        )
    }

    @Test
    fun `a blank server name is not sent, the notification then says VPN`() {
        saveSnapshot(serverName = " ")
        assertFalse(KeqdisVpnService.snapshotStartIntent(context)!!.hasExtra(KeqdisVpnService.EXTRA_SERVER_NAME))
    }

    @Test
    fun `a config wiped together with app data means no start intent`() {
        saveSnapshot().delete()
        assertNull(KeqdisVpnService.snapshotStartIntent(context))
    }

    @Test
    fun `only proxy mode skips the tunnel`() {
        assertTrue(KeqdisVpnService.startsTunnel(Intent()))
        assertTrue(
            KeqdisVpnService.startsTunnel(
                Intent().putExtra(KeqdisVpnService.EXTRA_TUNNEL_MODE, KeqdisVpnService.TUNNEL_MODE_VPN),
            ),
        )
        assertFalse(
            KeqdisVpnService.startsTunnel(
                Intent().putExtra(KeqdisVpnService.EXTRA_TUNNEL_MODE, KeqdisVpnService.TUNNEL_MODE_PROXY),
            ),
        )
    }

    @Test
    fun `notification connect action preserves proxy tunnel mode`() {
        val config = saveSnapshot(
            tunnelMode = KeqdisVpnService.TUNNEL_MODE_PROXY,
            backend = KeqdisVpnService.VPN_BACKEND_MIHOMO,
        )
        val service = Robolectric.buildService(KeqdisVpnService::class.java).create().get()
        fun setField(name: String, value: Any?) {
            KeqdisVpnService::class.java.getDeclaredField(name).apply {
                isAccessible = true
                set(service, value)
            }
        }
        setField("lastXrayConfigPath", config.path)
        setField("socksUsername", "user")
        setField("socksPassword", "pass")
        setField("lastCoreKind", KeqdisVpnService.CORE_KIND_MIHOMO)
        setField("lastTunnelMode", KeqdisVpnService.TUNNEL_MODE_PROXY)

        val buildNotif = KeqdisVpnService::class.java.getDeclaredMethod(
            "buildControlNotification",
            String::class.java,
            Boolean::class.javaPrimitiveType,
            Boolean::class.javaPrimitiveType,
        ).apply { isAccessible = true }
        val notification = buildNotif.invoke(service, "Disconnected", false, false) as Notification
        val pending = notification.actions.single().actionIntent
        val connectIntent = Shadows.shadowOf(pending).savedIntent

        assertEquals(
            KeqdisVpnService.TUNNEL_MODE_PROXY,
            connectIntent.getStringExtra(KeqdisVpnService.EXTRA_TUNNEL_MODE),
        )
        assertFalse(KeqdisVpnService.startsTunnel(connectIntent))
    }

    @Test
    fun `clearing snapshot when all servers are deleted routes tile tap to opening app`() {
        saveSnapshot()
        SessionSnapshot.clearFrom(prefs().edit()).commit()
        assertNull(KeqdisVpnService.snapshotStartIntent(context))
        assertEquals(QuickConnect.Tap.OpenApp, QuickConnect.decide(context, "TEST", click = false))
    }

    @Test
    fun `deepLinkFrom rejects VIEW intents launched from Recents history`() {
        val fresh = Intent(Intent.ACTION_VIEW, android.net.Uri.parse("keqdroid://import/sub"))
        assertEquals("keqdroid://import/sub", deepLinkFrom(fresh))

        val fromHistory = Intent(fresh).addFlags(Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY)
        assertNull(deepLinkFrom(fromHistory))
    }
}
