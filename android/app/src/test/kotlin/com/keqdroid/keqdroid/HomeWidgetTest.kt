package com.keqdroid.keqdroid

import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.res.Configuration
import android.util.SizeF
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.RemoteViews
import android.widget.TextView
import com.keqdroid.keqdroid.HomeWidget.Kind
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class HomeWidgetTest {

    @After
    fun reset() {
        RoboSession.setLiveStatus("stopped")
        RoboSession.prefs().edit().clear().commit()
        RoboSession.context.getSharedPreferences("keqdis_widget", Context.MODE_PRIVATE)
            .edit()
            .clear()
            .commit()
    }

    private fun setVpnConnected(serverName: String) {
        RoboSession.saveSnapshot(serverName = serverName)
        RoboSession.prefs().edit().putString(KeqdisVpnService.KEY_QS_STATUS, "connected").commit()
        RoboSession.setLiveStatus("running")
    }

    private fun themedContext(night: Boolean): Context {
        val base = RoboSession.context
        val config = Configuration(base.resources.configuration)
        config.uiMode = (config.uiMode and Configuration.UI_MODE_NIGHT_MASK.inv()) or
            if (night) Configuration.UI_MODE_NIGHT_YES else Configuration.UI_MODE_NIGHT_NO
        return base.createConfigurationContext(config)
    }

    private fun inflateSized(hostContext: Context, rv: RemoteViews, wDp: Float, hDp: Float): View {
        val parent = FrameLayout(hostContext)
        val applySized = RemoteViews::class.java.methods.first {
            it.name == "apply" && it.parameterTypes.size == 4 && it.parameterTypes[3] == SizeF::class.java
        }
        return applySized.invoke(rv, hostContext, parent as ViewGroup, null, SizeF(wDp, hDp)) as View
    }

    @Test
    fun `dark theme updates ImageView tint list and disables Force Dark on API 31+`() {
        val app = RoboSession.context
        val manager = AppWidgetManager.getInstance(app)
        val id = Shadows.shadowOf(manager)
            .createWidget(HomeWidgetProvider::class.java, R.layout.widget_glass)
        setVpnConnected("🇩🇪 Германия")

        val darkColors = mapOf(
            "surfaceContainer" to 0xFF1E1F25.toInt(),
            "surfaceContainerHighest" to 0xFF33353A.toInt(),
            "onSurface" to 0xFFE2E2E9.toInt(),
            "onSurfaceVariant" to 0xFFC4C6D0.toInt(),
            "primary" to 0xFFADC6FF.toInt(),
            "onPrimary" to 0xFF112F60.toInt(),
            "primaryContainer" to 0xFF2B4678.toInt(),
            "onPrimaryContainer" to 0xFFD8E2FF.toInt(),
            "secondaryContainer" to 0xFF3E4759.toInt(),
            "onSecondaryContainer" to 0xFFDAE2F9.toInt(),
            "error" to 0xFFFFB4AB.toInt(),
            "errorContainer" to 0xFF93000A.toInt(),
            "onErrorContainer" to 0xFFFFDAD6.toInt(),
        )
        HomeWidget.store(
            app,
            darkColors,
            mapOf("key" to "🇩🇪 Германия", "name" to "Германия", "flag" to "DE", "ping" to "42 ms"),
        )
        HomeWidget.render(app, intArrayOf(id))

        val postedRv = extractLastRemoteViews(manager, id) ?: error("No RemoteViews posted for $id")
        val host = inflateSized(themedContext(night = true), postedRv, 140f, 140f)

        val root = host.findViewById<View>(R.id.w_root)
        // createWidget сначала рисует OFF в слоте A, затем переход в ON проявляется в слоте B поверх A
        assertEquals(0xFF1E1F25.toInt(), host.findViewById<ImageView>(R.id.w_a_bg).imageTintList?.defaultColor)
        assertEquals(0xFF33353A.toInt(), host.findViewById<ImageView>(R.id.w_a_btn_bg).imageTintList?.defaultColor)
        assertEquals(0xFF1E1F25.toInt(), host.findViewById<ImageView>(R.id.w_b_bg).imageTintList?.defaultColor)
        assertEquals(0xFFADC6FF.toInt(), host.findViewById<ImageView>(R.id.w_b_btn_bg).imageTintList?.defaultColor)
        assertEquals(0xFFADC6FF.toInt(), host.findViewById<ImageView>(R.id.w_b_still_b).imageTintList?.defaultColor)
        assertEquals(0xFF2B4678.toInt(), host.findViewById<ImageView>(R.id.w_b_still_f).imageTintList?.defaultColor)
        assertEquals(0xFF112F60.toInt(), host.findViewById<ImageView>(R.id.w_b_logo).imageTintList?.defaultColor)
        assertEquals(0xFFE2E2E9.toInt(), host.findViewById<TextView>(R.id.w_b_name).currentTextColor)
        assertEquals(0xFFDAE2F9.toInt(), host.findViewById<TextView>(R.id.w_b_ping).currentTextColor)
        assertEquals(
            0xFF3E4759.toInt(),
            host.findViewById<TextView>(R.id.w_b_ping).backgroundTintList?.defaultColor,
        )
        assertFalse(root.isForceDarkAllowed)
    }

    private fun extractLastRemoteViews(manager: AppWidgetManager, id: Int): RemoteViews? {
        val shadow = Shadows.shadowOf(manager)
        val field = shadow.javaClass.getDeclaredField("widgetInfos").apply { isAccessible = true }
        val map = field.get(shadow) as Map<*, *>
        val info = map[id] ?: return null
        val rvField = info.javaClass.getDeclaredField("lastRemoteViews").apply { isAccessible = true }
        return rvField.get(info) as? RemoteViews
    }

    @Test
    fun `before first app launch night mode uses dark widget color resources`() {
        val app = RoboSession.context
        val manager = AppWidgetManager.getInstance(app)
        val id = Shadows.shadowOf(manager)
            .createWidget(HomeWidgetProvider::class.java, R.layout.widget_glass)
        setVpnConnected("🇩🇪 Германия")
        HomeWidget.render(app, intArrayOf(id))

        val postedRv = extractLastRemoteViews(manager, id) ?: error("No RemoteViews posted for $id")
        val night = themedContext(night = true)
        assertEquals(0xFF1E1F25.toInt(), night.getColor(R.color.widget_surface_container))
        assertEquals(0xFFE2E2E9.toInt(), night.getColor(R.color.widget_on_surface))

        val nightHost = inflateSized(night, postedRv, 140f, 140f)
        assertEquals(0xFF1E1F25.toInt(), nightHost.findViewById<ImageView>(R.id.w_a_bg).imageTintList?.defaultColor)
        assertEquals(0xFFE2E2E9.toInt(), nightHost.findViewById<TextView>(R.id.w_a_name).currentTextColor)

        val dayHost = inflateSized(themedContext(night = false), postedRv, 140f, 140f)
        assertEquals(0xFFEEEDF4.toInt(), dayHost.findViewById<ImageView>(R.id.w_a_bg).imageTintList?.defaultColor)
        assertEquals(0xFF1A1B20.toInt(), dayHost.findViewById<TextView>(R.id.w_a_name).currentTextColor)
    }

    @Test
    fun `system brightness toggle switches widget between light and dark without reopening app`() {
        val app = RoboSession.context
        val manager = AppWidgetManager.getInstance(app)
        val id = Shadows.shadowOf(manager)
            .createWidget(HomeWidgetProvider::class.java, R.layout.widget_glass)
        setVpnConnected("🇩🇪 Германия")

        val lightPalette = mapOf(
            "surfaceContainer" to 0xFFF7ECF2.toInt(),
            "surfaceContainerHighest" to 0xFFECE0E6.toInt(),
            "onSurface" to 0xFF22191E.toInt(),
            "onSurfaceVariant" to 0xFF514349.toInt(),
            "primary" to 0xFF8C4A68.toInt(),
            "onPrimary" to 0xFFFFFFFF.toInt(),
            "primaryContainer" to 0xFFFFD8E6.toInt(),
            "onPrimaryContainer" to 0xFF3A0723.toInt(),
            "secondaryContainer" to 0xFFFAD8E6.toInt(),
            "onSecondaryContainer" to 0xFF2B1520.toInt(),
            "error" to 0xFFBA1A1A.toInt(),
            "errorContainer" to 0xFFFFDAD6.toInt(),
            "onErrorContainer" to 0xFF410002.toInt(),
        )
        val darkPalette = mapOf(
            "surfaceContainer" to 0xFF261D22.toInt(),
            "surfaceContainerHighest" to 0xFF3C3237.toInt(),
            "onSurface" to 0xFFEFDFE5.toInt(),
            "onSurfaceVariant" to 0xFFD5C2C8.toInt(),
            "primary" to 0xFFFFB0CF.toInt(),
            "onPrimary" to 0xFF541D39.toInt(),
            "primaryContainer" to 0xFF6F3350.toInt(),
            "onPrimaryContainer" to 0xFFFFD8E6.toInt(),
            "secondaryContainer" to 0xFF5A3F4B.toInt(),
            "onSecondaryContainer" to 0xFFFAD8E6.toInt(),
            "error" to 0xFFFFB4AB.toInt(),
            "errorContainer" to 0xFF93000A.toInt(),
            "onErrorContainer" to 0xFFFFDAD6.toInt(),
        )

        HomeWidget.store(
            app,
            colors = lightPalette,
            server = mapOf("key" to "🇩🇪 Германия", "name" to "Германия", "flag" to "DE", "ping" to "35 ms"),
            lightColors = lightPalette,
            darkColors = darkPalette,
        )
        HomeWidget.store(
            app,
            colors = null,
            server = mapOf("key" to "🇩🇪 Германия", "name" to "Германия", "flag" to "DE", "ping" to ""),
        )
        HomeWidget.render(app, intArrayOf(id))

        val postedRv = extractLastRemoteViews(manager, id) ?: error("No RemoteViews posted for $id")

        val dayView = inflateSized(themedContext(night = false), postedRv, 140f, 140f)
        assertEquals(0xFFF7ECF2.toInt(), dayView.findViewById<ImageView>(R.id.w_b_bg).imageTintList?.defaultColor)
        assertEquals(0xFF8C4A68.toInt(), dayView.findViewById<ImageView>(R.id.w_b_btn_bg).imageTintList?.defaultColor)
        assertEquals(0xFFECE0E6.toInt(), dayView.findViewById<ImageView>(R.id.w_a_btn_bg).imageTintList?.defaultColor)
        assertEquals(0xFF22191E.toInt(), dayView.findViewById<TextView>(R.id.w_b_name).currentTextColor)
        assertEquals(View.GONE, dayView.findViewById<View>(R.id.w_b_ping).visibility)

        val nightView = inflateSized(themedContext(night = true), postedRv, 140f, 140f)
        assertEquals(0xFF261D22.toInt(), nightView.findViewById<ImageView>(R.id.w_b_bg).imageTintList?.defaultColor)
        assertEquals(0xFFFFB0CF.toInt(), nightView.findViewById<ImageView>(R.id.w_b_btn_bg).imageTintList?.defaultColor)
        assertEquals(0xFF3C3237.toInt(), nightView.findViewById<ImageView>(R.id.w_a_btn_bg).imageTintList?.defaultColor)
        assertEquals(0xFFEFDFE5.toInt(), nightView.findViewById<TextView>(R.id.w_b_name).currentTextColor)
    }

    @Test
    @Config(sdk = [28], qualifiers = "night")
    fun `API 28 night mode falls back to dark palette color filter and text`() {
        val app = RoboSession.context
        val manager = AppWidgetManager.getInstance(app)
        val id = Shadows.shadowOf(manager)
            .createWidget(HomeWidgetProvider::class.java, R.layout.widget_glass)
        setVpnConnected("🇩🇪 Германия")
        HomeWidget.render(app, intArrayOf(id))

        val postedRv = extractLastRemoteViews(manager, id) ?: error("No RemoteViews posted for $id")
        val view = postedRv.apply(app, FrameLayout(app))
        org.junit.Assert.assertNotNull(view.findViewById<ImageView>(R.id.w_a_bg).colorFilter)
        assertEquals(0xFFE2E2E9.toInt(), view.findViewById<TextView>(R.id.w_a_name).currentTextColor)
    }

    @Test
    fun `legacy light snapshot from 0_43_0 does not force white background in night mode`() {
        val app = RoboSession.context
        val manager = AppWidgetManager.getInstance(app)
        val id = Shadows.shadowOf(manager)
            .createWidget(HomeWidgetProvider::class.java, R.layout.widget_glass)
        setVpnConnected("🇩🇪 Германия")
        app.getSharedPreferences("keqdis_widget", Context.MODE_PRIVATE)
            .edit()
            .putInt("color_surfaceContainer", 0xFFEEEDF4.toInt())
            .commit()
        HomeWidget.render(app, intArrayOf(id))

        val postedRv = extractLastRemoteViews(manager, id) ?: error("No RemoteViews posted for $id")
        val nightView = inflateSized(themedContext(night = true), postedRv, 140f, 140f)
        assertEquals(0xFF1E1F25.toInt(), nightView.findViewById<ImageView>(R.id.w_b_bg).imageTintList?.defaultColor)
    }

    @Test
    @Config(sdk = [28])
    fun `API 28 forced dark theme in light OS keeps ping and connecting logo visible`() {
        val app = RoboSession.context
        val manager = AppWidgetManager.getInstance(app)
        val id = Shadows.shadowOf(manager)
            .createWidget(HomeWidgetProvider::class.java, R.layout.widget_glass)
        val darkOnly = mapOf(
            "surfaceContainer" to 0xFF1E1F25.toInt(),
            "surfaceContainerHighest" to 0xFF33353A.toInt(),
            "onSurface" to 0xFFE2E2E9.toInt(),
            "onSurfaceVariant" to 0xFFC4C6D0.toInt(),
            "primary" to 0xFFADC6FF.toInt(),
            "onPrimary" to 0xFF112F60.toInt(),
            "primaryContainer" to 0xFF2B4678.toInt(),
            "onPrimaryContainer" to 0xFFD8E2FF.toInt(),
            "secondaryContainer" to 0xFF3E4759.toInt(),
            "onSecondaryContainer" to 0xFFDAE2F9.toInt(),
            "error" to 0xFFFFB4AB.toInt(),
            "errorContainer" to 0xFF93000A.toInt(),
            "onErrorContainer" to 0xFFFFDAD6.toInt(),
        )
        HomeWidget.store(
            app,
            colors = darkOnly,
            server = mapOf("key" to "🇩🇪 Германия", "name" to "Германия", "flag" to "DE", "ping" to "42 ms"),
            lightColors = darkOnly,
            darkColors = darkOnly,
        )

        RoboSession.saveSnapshot(serverName = "🇩🇪 Германия")
        RoboSession.prefs().edit().putString(KeqdisVpnService.KEY_QS_STATUS, "connecting").commit()
        RoboSession.setLiveStatus("starting")
        HomeWidget.render(app, intArrayOf(id))
        val connectingView = extractLastRemoteViews(manager, id)!!.apply(app, FrameLayout(app))
        assertEquals(View.VISIBLE, connectingView.findViewById<View>(R.id.w_a_logo).visibility)
        assertEquals(View.GONE, connectingView.findViewById<View>(R.id.w_a_load).visibility)

        setVpnConnected("🇩🇪 Германия")
        HomeWidget.render(app, intArrayOf(id))
        val onView = extractLastRemoteViews(manager, id)!!.apply(app, FrameLayout(app))
        assertEquals(
            app.getColor(R.color.widget_on_secondary_container),
            onView.findViewById<TextView>(R.id.w_a_ping).currentTextColor,
        )
    }

    @Test
    fun `country codes become flag emoji`() {
        assertEquals("🇩🇪", HomeWidget.flagEmoji("DE"))
        assertEquals("🇳🇱", HomeWidget.flagEmoji("NL"))
    }

    @Test
    fun `anything that is not two capital letters gets no flag`() {
        assertNull(HomeWidget.flagEmoji("de"))
        assertNull(HomeWidget.flagEmoji("DEU"))
        assertNull(HomeWidget.flagEmoji(""))
        assertNull(HomeWidget.flagEmoji("Д1"))
    }

    @Test
    fun `the widget shows the app's name, flag and ping for the server it will connect to`() {
        val server = HomeWidget.widgetServer(
            last = "Frankfurt",
            key = "Frankfurt",
            flag = "DE",
            name = "Frankfurt 1",
            ping = "42 ms",
        )
        assertEquals("🇩🇪 Frankfurt 1", server.name)
        assertEquals("42 ms", server.ping)
    }

    @Test
    fun `after a reconnect from the tile to another server the app's ping is not shown`() {
        val server = HomeWidget.widgetServer(
            last = "Amsterdam",
            key = "Frankfurt",
            flag = "DE",
            name = "Frankfurt 1",
            ping = "42 ms",
        )
        assertEquals("Amsterdam", server.name)
        assertNull(server.ping)
    }

    @Test
    fun `before the first session the app's choice is shown as is`() {
        val server = HomeWidget.widgetServer(last = null, key = "x", flag = null, name = "Warsaw", ping = null)
        assertEquals("Warsaw", server.name)
        assertEquals("", HomeWidget.widgetServer(null, null, null, null, null).name)
    }

    @Test
    fun `without a name from the app the server of the last session is named`() {
        assertEquals("Riga", HomeWidget.widgetServer("Riga", "Riga", flag = "xx", name = null, ping = null).name)
    }

    @Test
    fun `syncing idle snapshot to a newly selected server updates widget flag and ping`() {
        val updated = HomeWidget.widgetServer(
            last = "DE · Berlin #2",
            key = "DE · Berlin #2",
            flag = "DE",
            name = "Berlin #2",
            ping = "19 ms",
        )
        assertEquals("🇩🇪 Berlin #2", updated.name)
        assertEquals("19 ms", updated.ping)
    }

    @Test
    fun `widget size picks the nearest layout that fits`() {
        assertEquals(Kind.DROP, HomeWidget.kindFor(57, 50))
        assertEquals(Kind.GLASS, HomeWidget.kindFor(130, 120))
        assertEquals(Kind.PLAQUE, HomeWidget.kindFor(250, 50))
        assertEquals(Kind.PLAQUE, HomeWidget.kindFor(330, 110))
    }

    @Test
    fun `a launcher one dp short still gets the layout`() {
        assertEquals(Kind.GLASS, HomeWidget.kindFor(109, 109))
        assertEquals(Kind.PLAQUE, HomeWidget.kindFor(219, 39))
    }

    @Test
    fun `unknown size gets the glass, a size too small for anything gets the drop`() {
        assertEquals(Kind.GLASS, HomeWidget.kindFor(0, 0))
        assertEquals(Kind.GLASS, HomeWidget.kindFor(200, 0))
        assertEquals(Kind.DROP, HomeWidget.kindFor(20, 20))
    }
}
