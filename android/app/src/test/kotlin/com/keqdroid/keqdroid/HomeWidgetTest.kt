package com.keqdroid.keqdroid

import android.appwidget.AppWidgetHostView
import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.res.Configuration
import android.graphics.drawable.AnimatedStateListDrawable
import android.os.SystemClock
import android.util.SizeF
import android.view.View
import android.view.ViewGroup
import android.widget.Chronometer
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.RemoteViews
import android.widget.TextView
import com.keqdroid.keqdroid.HomeWidget.Layout
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import org.robolectric.shadow.api.Shadow
import org.robolectric.shadows.ShadowSystemClock
import org.robolectric.util.ReflectionHelpers.ClassParameter
import java.time.Duration

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class HomeWidgetTest {

    @After
    fun reset() {
        RoboSession.setConnectedSince(0L)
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

    private fun sizeOptions(w: Float, h: Float): android.os.Bundle = android.os.Bundle().apply {
        putParcelableArrayList(AppWidgetManager.OPTION_APPWIDGET_SIZES, arrayListOf(SizeF(w, h)))
        putInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, w.toInt())
        putInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT, h.toInt())
        putInt(AppWidgetManager.OPTION_APPWIDGET_MAX_WIDTH, w.toInt())
        putInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT, h.toInt())
    }

    @Test
    fun `connected strips and columns keep ping and time separate and fit the button`() {
        val app = RoboSession.context
        val manager = AppWidgetManager.getInstance(app)
        setVpnConnected("Finland")
        RoboSession.setConnectedSince(SystemClock.elapsedRealtime() - 44648000L)
        val id = Shadows.shadowOf(manager).createWidget(HomeWidgetProvider::class.java, R.layout.widget_glass)
        HomeWidget.store(app, null, mapOf("key" to "Finland", "name" to "Finland", "flag" to "FI", "ping" to "128 ms"))
        val sizes = listOf(146 to 60, 210 to 68, 363 to 76, 60 to 156, 60 to 332,
            140 to 140, 162 to 156, 162 to 244, 162 to 332, 218 to 95, 296 to 95)
        for ((w, h) in sizes) {
            val opts = sizeOptions(w.toFloat(), h.toFloat())
            manager.updateAppWidgetOptions(id, opts)
            HomeWidgetProvider().onAppWidgetOptionsChanged(app, manager, id, opts)
            val rv = extractLastRemoteViews(manager, id)!!
            val view = inflateSized(app, rv, w.toFloat(), h.toFloat())
            val density = app.resources.displayMetrics.density
            fun exact(dp: Int) = View.MeasureSpec.makeMeasureSpec((dp * density).toInt(), View.MeasureSpec.EXACTLY)
            view.measure(exact(w), exact(h))
            view.layout(0, 0, view.measuredWidth, view.measuredHeight)
            val ping = view.findViewById<TextView>(R.id.w_a_ping)
            val clock = view.findViewById<Chronometer>(R.id.w_a_clock)
            assertNotNull("$w x $h", ping)
            assertEquals("$w x $h", View.VISIBLE, ping.visibility)
            assertTrue("$w x $h", ping.text.startsWith("128 "))
            assertEquals("$w x $h: ${ping.text}", 0, ping.layout.getEllipsisCount(0))
            assertTrue("$w x $h", clock.width > 0 && clock.height > 0)
            assertEquals("$w x $h: ${clock.text}", 0, clock.layout.getEllipsisCount(0))
            val button = view.findViewById<View>(R.id.w_a_btn)
            fun bounds(child: View) = android.graphics.Rect().also {
                child.getDrawingRect(it)
                (view as ViewGroup).offsetDescendantRectToMyCoords(child, it)
            }
            val box = bounds(view)
            for (child in listOf(button, clock, ping)) assertTrue("$w x $h: ${bounds(child)}", box.contains(bounds(child)))
            assertFalse("$w x $h", android.graphics.Rect.intersects(bounds(button), bounds(ping)))
            assertFalse("$w x $h", android.graphics.Rect.intersects(bounds(clock), bounds(ping)))
        }
    }

    @Test
    @Config(qualifiers = "ru-rRU-night-xxhdpi")
    @GraphicsMode(GraphicsMode.Mode.NATIVE)
    fun `launcher can stretch one widget into a column and back after an hour online`() {
        val app = RoboSession.context
        val manager = AppWidgetManager.getInstance(app)
        setVpnConnected("Finland")
        RoboSession.setConnectedSince(SystemClock.elapsedRealtime() - 5048000L)
        val id = Shadows.shadowOf(manager).createWidget(HomeWidgetProvider::class.java, R.layout.widget_glass)
        HomeWidget.store(app, null, mapOf(
            "key" to "Finland", "name" to "Финляндия", "flag" to "FI", "ping" to "128 ms",
            "id" to "a", "subscriptionId" to "one", "allowPing" to true,
        ))
        HomeWidget.forget(app, intArrayOf(id))
        val host = AppWidgetHostView(app)
        host.setPadding(0, 0, 0, 0)
        // ShadowAppWidgetHostView 4.17 всегда берёт самый маленький макет и не обрабатывает смену размера
        val sizes = listOf(60 to 60, 44 to 156, 60 to 156, 60 to 332, 146 to 60, 210 to 68,
            363 to 76, 140 to 140, 162 to 156, 162 to 244, 162 to 332, 278 to 156, 60 to 332, 60 to 60)
        for ((w, h) in sizes) {
            val opts = sizeOptions(w.toFloat(), h.toFloat())
            manager.updateAppWidgetOptions(id, opts)
            HomeWidgetProvider().onAppWidgetOptionsChanged(app, manager, id, opts)
            Shadow.directlyOn<Void?, AppWidgetHostView>(
                host, AppWidgetHostView::class.java, "updateAppWidget",
                ClassParameter.from(RemoteViews::class.java, extractLastRemoteViews(manager, id)!!),
            )
            val density = app.resources.displayMetrics.density
            fun exact(dp: Int) = View.MeasureSpec.makeMeasureSpec((dp * density).toInt(), View.MeasureSpec.EXACTLY)
            fun resize() {
                host.measure(exact(w), exact(h))
                host.layout(0, 0, host.measuredWidth, host.measuredHeight)
            }
            resize()
            assertNotNull("$w x $h", host.findViewById<View>(R.id.w_root))
            if (w == 60 && h == 60) continue
            val clock = checkNotNull(host.findViewById<Chronometer>(R.id.w_a_clock)) { "$w x $h" }
            clock.base = SystemClock.elapsedRealtime() - 5048000L
            resize()
            val ping = host.findViewById<TextView>(R.id.w_a_ping)
            if (w >= 162) {
                val title = host.findViewById<TextView>(R.id.w_a_name)
                assertEquals("$w x $h: ${title.text}", 0, title.layout.getEllipsisCount(0))
            }
            assertEquals("$w x $h", "128 мс", ping.text.toString())
            for (field in listOf(clock, ping)) {
                assertEquals("$w x $h: ${field.text}", 0, field.layout.getEllipsisCount(0))
            }
            clock.base = SystemClock.elapsedRealtime() - 44648000L
            resize()
            assertEquals("$w x $h: ${clock.text}", 0, clock.layout.getEllipsisCount(0))
        }
    }

    @Test
    fun `launcher size from options selects its layout resource at every size`() {
        val app = RoboSession.context
        val manager = AppWidgetManager.getInstance(app)
        val id = Shadows.shadowOf(manager).createWidget(HomeWidgetProvider::class.java, R.layout.widget_glass)
        val host = themedContext(night = true)
        val sizes = mapOf(
            Layout.DROP to listOf(55 to 55, 57 to 50, 96 to 48, 102 to 98, 105 to 100, 20 to 20, 63 to 96),
            Layout.COLUMN to listOf(60 to 156, 76 to 174, 76 to 332, 63 to 203, 63 to 311),
            Layout.STRIP to listOf(145 to 60, 120 to 76, 146 to 60, 140 to 96),
            Layout.SHORT to listOf(210 to 68, 250 to 76, 218 to 96),
            Layout.PLAQUE to listOf(363 to 76, 296 to 96, 373 to 96),
            Layout.GLASS to listOf(174 to 174, 268 to 174, 363 to 174, 363 to 260, 140 to 203, 162 to 156, 120 to 120, 256 to 134),
            Layout.TALL to listOf(162 to 244, 162 to 332, 140 to 311, 218 to 311, 186 to 224),
        )
        for ((layout, dims) in sizes) for ((w, h) in dims) {
            assertEquals("$w x $h", layout, HomeWidget.layoutFor(w, h))
            val opts = sizeOptions(w.toFloat(), h.toFloat())
            manager.updateAppWidgetOptions(id, opts)
            HomeWidgetProvider().onAppWidgetOptionsChanged(app, manager, id, opts)
            val rv = extractLastRemoteViews(manager, id)!!
            val view = inflateSized(host, rv, w.toFloat(), h.toFloat())
            assertEquals("$w x $h", layout.resource, Shadows.shadowOf(view).sourceLayoutResId)
        }
    }

    @Test
    @Config(sdk = [28], qualifiers = "ru-rRU-night-xxhdpi")
    fun `Android 9 options size picks layout and skips API 31 layout actions`() {
        val app = RoboSession.context
        val manager = AppWidgetManager.getInstance(app)
        val id = Shadows.shadowOf(manager).createWidget(HomeWidgetProvider::class.java, R.layout.widget_glass)
        setVpnConnected("Finland")
        HomeWidget.store(app, null, mapOf("key" to "Finland", "name" to "Finland", "flag" to "FI", "ping" to "128 ms"))
        val cases = listOf(
            Triple(146f, 60f, R.layout.widget_strip),
            Triple(210f, 68f, R.layout.widget_short),
            Triple(363f, 76f, R.layout.widget_plaque),
            Triple(60f, 156f, R.layout.widget_column),
            Triple(60f, 60f, R.layout.widget_drop),
            Triple(162f, 156f, R.layout.widget_glass),
            Triple(162f, 244f, R.layout.widget_tall),
        )
        for ((w, h, expected) in cases) {
            val opts = sizeOptions(w, h)
            manager.updateAppWidgetOptions(id, opts)
            HomeWidgetProvider().onAppWidgetOptionsChanged(app, manager, id, opts)
            val view = extractLastRemoteViews(manager, id)!!.apply(app, FrameLayout(app))
            assertEquals("$w x $h", expected, Shadows.shadowOf(view).sourceLayoutResId)
        }
    }

    @Test
    fun `a manual server can be measured before connecting without an update arrow`() {
        val app = RoboSession.context
        val manager = AppWidgetManager.getInstance(app)
        val id = Shadows.shadowOf(manager).createWidget(HomeWidgetProvider::class.java, R.layout.widget_glass)
        HomeWidget.store(app, null, mapOf("id" to "a", "key" to "Manual", "name" to "Manual", "allowPing" to true))
        HomeWidget.render(app, intArrayOf(id))
        val view = inflateSized(app, extractLastRemoteViews(manager, id)!!, 162f, 156f)
        val ping = view.findViewById<TextView>(R.id.w_a_ping)
        assertEquals(View.VISIBLE, ping.visibility)
        assertEquals(app.getString(R.string.widget_ping_label), ping.text)
        assertEquals(View.VISIBLE, view.findViewById<View>(R.id.w_a_status).visibility)
        assertEquals(View.GONE, view.findViewById<View>(R.id.w_a_refresh).visibility)
        assertTrue(ping.performClick())
        assertEquals("widget_ping:a", Shadows.shadowOf(app as android.app.Application).nextStartedActivity.action)
    }

    @Test
    fun `only the current subscription and server receive widget actions`() {
        val app = RoboSession.context
        val manager = AppWidgetManager.getInstance(app)
        setVpnConnected("Finland")
        val id = Shadows.shadowOf(manager).createWidget(HomeWidgetProvider::class.java, R.layout.widget_glass)
        val server = mapOf("id" to "a", "key" to "Finland", "name" to "Finland",
            "subscriptionId" to "one", "allowPing" to true)
        fun screen(): View {
            HomeWidget.render(app, intArrayOf(id))
            return inflateSized(app, extractLastRemoteViews(manager, id)!!, 162f, 244f)
        }
        HomeWidget.store(app, null, server)
        manager.updateAppWidgetOptions(id, sizeOptions(162f, 244f))
        val view = screen()
        val refresh = view.findViewById<View>(R.id.w_a_refresh)
        val ping = view.findViewById<View>(R.id.w_a_ping)
        assertEquals(View.VISIBLE, refresh.visibility)
        assertEquals(View.VISIBLE, ping.visibility)
        assertTrue(ping.performClick())
        assertEquals("widget_ping:a", Shadows.shadowOf(app as android.app.Application).nextStartedActivity.action)
        assertTrue(refresh.performClick())
        assertEquals("widget_refresh:one", Shadows.shadowOf(app).nextStartedActivity.action)
        HomeWidget.store(app, null, server - "subscriptionId")
        assertEquals(View.GONE, screen().findViewById<View>(R.id.w_a_refresh).visibility)
        RoboSession.prefs().edit().putString(KeqdisVpnService.KEY_QS_LAST_SERVER_ID, "b").commit()
        HomeWidget.store(app, null, server)
        assertEquals(View.GONE, screen().findViewById<View>(R.id.w_a_refresh).visibility)
        assertEquals(View.GONE, screen().findViewById<View>(R.id.w_a_ping).visibility)
    }

    @Test
    fun `pour wave and logo animations use ImageView tinting with active Sakura palette`() {
        val app = RoboSession.context
        val manager = AppWidgetManager.getInstance(app)
        val id = Shadows.shadowOf(manager)
            .createWidget(HomeWidgetProvider::class.java, R.layout.widget_glass)

        val sakuraDark = mapOf(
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
            colors = sakuraDark,
            server = mapOf("key" to "🇳🇱 Нидерланды", "name" to "Нидерланды", "flag" to "NL", "ping" to "67 ms"),
            lightColors = sakuraDark,
            darkColors = sakuraDark,
        )

        setVpnConnected("🇳🇱 Нидерланды")
        HomeWidget.render(app, intArrayOf(id))

        val postedRv = extractLastRemoteViews(manager, id) ?: error("No RemoteViews posted for $id")
        val nightView = inflateSized(themedContext(night = true), postedRv, 174f, 174f)

        val pourBack = nightView.findViewById<ImageView>(R.id.w_b_pour_on_b)
        val pourFront = nightView.findViewById<ImageView>(R.id.w_b_pour_on_f)
        val settleLogo = nightView.findViewById<ImageView>(R.id.w_b_settle)

        assertEquals(View.VISIBLE, pourBack.visibility)
        assertEquals(View.VISIBLE, pourFront.visibility)
        assertEquals(View.VISIBLE, settleLogo.visibility)
        assertTrue(pourFront.isEnabled)
        assertTrue(settleLogo.isEnabled)
        assertTrue(pourFront.drawable is AnimatedStateListDrawable)
        assertTrue(settleLogo.drawable is AnimatedStateListDrawable)
        assertEquals(0xFFFFB0CF.toInt(), pourBack.imageTintList?.defaultColor)
        assertEquals(0xFF6F3350.toInt(), pourFront.imageTintList?.defaultColor)
        assertEquals(0xFF541D39.toInt(), settleLogo.imageTintList?.defaultColor)
    }

    @Test
    fun `consecutive transitions keep active state in top XML child and never reset disconnect timer`() {
        val app = RoboSession.context
        val manager = AppWidgetManager.getInstance(app)
        val id = Shadows.shadowOf(manager)
            .createWidget(HomeWidgetProvider::class.java, R.layout.widget_glass)
        val host = themedContext(night = true)

        // 1. OFF -> CONNECTING
        RoboSession.saveSnapshot(serverName = "🇳🇱 Нидерланды")
        RoboSession.prefs().edit().putString(KeqdisVpnService.KEY_QS_STATUS, "connecting").commit()
        RoboSession.setLiveStatus("starting")
        HomeWidget.render(app, intArrayOf(id))
        val connectingView = inflateSized(host, extractLastRemoteViews(manager, id)!!, 174f, 174f)
        assertEquals(View.VISIBLE, connectingView.findViewById<View>(R.id.w_b_slot).visibility)
        assertEquals(
            app.getString(R.string.widget_status_connecting),
            connectingView.findViewById<TextView>(R.id.w_b_status).text.toString(),
        )

        // 2. CONNECTING -> ON (must still put ON in w_b on top of w_a, never behind w_b!)
        ShadowSystemClock.advanceBy(Duration.ofSeconds(30))
        val connectedBase = SystemClock.elapsedRealtime() - 12_000L
        setVpnConnected("🇳🇱 Нидерланды")
        RoboSession.setConnectedSince(connectedBase)
        HomeWidget.render(app, intArrayOf(id))
        val onView = inflateSized(host, extractLastRemoteViews(manager, id)!!, 174f, 174f)
        assertEquals(View.VISIBLE, onView.findViewById<View>(R.id.w_b_slot).visibility)
        assertEquals(View.VISIBLE, onView.findViewById<View>(R.id.w_b_clock).visibility)
        assertEquals(connectedBase, onView.findViewById<Chronometer>(R.id.w_b_clock).base)

        // 3. ON -> OFF (service clears connectedSince = 0L before widget refreshes)
        ShadowSystemClock.advanceBy(Duration.ofSeconds(5))
        RoboSession.setConnectedSince(0L)
        RoboSession.prefs().edit().putString(KeqdisVpnService.KEY_QS_STATUS, "disconnected").commit()
        RoboSession.setLiveStatus("stopped")
        HomeWidget.render(app, intArrayOf(id))
        val offView = inflateSized(host, extractLastRemoteViews(manager, id)!!, 174f, 174f)
        assertEquals(View.VISIBLE, offView.findViewById<View>(R.id.w_b_slot).visibility)
        assertEquals(View.VISIBLE, offView.findViewById<View>(R.id.w_b_status).visibility)
        assertEquals(
            app.getString(R.string.widget_status_off),
            offView.findViewById<TextView>(R.id.w_b_status).text.toString(),
        )
        // Under layer w_a preserves previous connectedBase instead of resetting to elapsedRealtime()
        assertEquals(connectedBase, offView.findViewById<Chronometer>(R.id.w_a_clock).base)
    }

    @Test
    fun `unknown size defaults to glass without guessing the number of cells`() {
        assertEquals(Layout.GLASS, HomeWidget.layoutFor(0, 0))
        assertEquals(Layout.GLASS, HomeWidget.layoutFor(200, 0))
    }
}
