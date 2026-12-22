package com.keqdroid.keqdroid

import android.app.Application
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import java.nio.ByteBuffer

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class WidgetActionActivityTest {
    private val app get() = RoboSession.context as Application

    @After
    fun reset() {
        WidgetActionActivity.channel = null
    }

    private fun tap(action: String, target: String) {
        val intent = WidgetActionActivity.intent(app, action, target)
        val controller = Robolectric.buildActivity(WidgetActionActivity::class.java, intent).create()
        assertTrue(controller.get().isFinishing)
        controller.destroy()
    }

    @Test
    fun `cold widget commands go through the private alias without triggering a VPN toggle`() {
        tap(MainActivity.WIDGET_REFRESH, "sub")
        val next = shadowOf(app).nextStartedActivity
        val command = next.getStringExtra(MainActivity.EXTRA_LAUNCH_ACTION)
        assertEquals("widget_refresh:sub", launchActionFrom(next.component?.className) { command })
        assertNull(launchActionFrom(MainActivity::class.java.name) { command })
        tap(MainActivity.WIDGET_PING, "")
        tap(MainActivity.LAUNCH_ACTION_CONNECT, "sub")
        assertNull(shadowOf(app).nextStartedActivity)
    }

    @Test
    fun `warm widget commands reach Flutter once without opening the main window`() {
        val received = mutableListOf<String>()
        val messenger = object : BinaryMessenger {
            override fun setMessageHandler(channel: String, handler: BinaryMessenger.BinaryMessageHandler?) = Unit
            override fun send(channel: String, message: ByteBuffer?) = send(channel, message, null)
            override fun send(channel: String, message: ByteBuffer?, callback: BinaryMessenger.BinaryReply?) {
                requireNotNull(message).flip()
                val call = StandardMethodCodec.INSTANCE.decodeMethodCall(message)
                assertEquals("onWidgetAction", call.method)
                received.add(call.arguments as String)
            }
        }
        WidgetActionActivity.channel = MethodChannel(messenger, MainActivity.METHOD_CHANNEL)
        tap(MainActivity.WIDGET_PING, "server")
        tap(MainActivity.WIDGET_REFRESH, "sub")
        assertEquals(listOf("widget_ping:server", "widget_refresh:sub"), received)
        assertNull(shadowOf(app).nextStartedActivity)
    }
}
