package com.keqdroid.keqdroid

import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.res.Configuration
import android.graphics.PointF
import android.graphics.Rect
import android.os.Bundle
import android.os.Looper
import android.os.SystemClock
import android.util.SizeF
import android.view.View
import android.view.ViewGroup
import android.widget.Chronometer
import android.widget.FrameLayout
import android.widget.RemoteViews
import android.widget.TextView
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import kotlin.math.abs
import kotlin.math.roundToInt

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], qualifiers = "ru-rRU-night-xxhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class HomeWidgetAdaptiveTest {
    @After
    fun reset() {
        RoboSession.setConnectedSince(0L)
        RoboSession.setLiveStatus("stopped")
        RoboSession.prefs().edit().clear().commit()
        RoboSession.context.getSharedPreferences("keqdis_widget", Context.MODE_PRIVATE)
            .edit().clear().commit()
    }

    private fun nightContext(): Context {
        val base = RoboSession.context
        val cfg = Configuration(base.resources.configuration)
        cfg.uiMode = (cfg.uiMode and Configuration.UI_MODE_NIGHT_MASK.inv()) or Configuration.UI_MODE_NIGHT_YES
        return base.createConfigurationContext(cfg)
    }

    private fun setState(status: String) {
        when (status) {
            "connected" -> {
                RoboSession.saveSnapshot(serverName = "Финляндия")
                RoboSession.prefs().edit().putString(KeqdisVpnService.KEY_QS_STATUS, "connected").commit()
                RoboSession.setLiveStatus("running")
                RoboSession.setConnectedSince(SystemClock.elapsedRealtime() - 44648000L)
            }
            "connecting" -> {
                RoboSession.saveSnapshot(serverName = "Финляндия")
                RoboSession.prefs().edit().putString(KeqdisVpnService.KEY_QS_STATUS, "connecting").commit()
                RoboSession.setLiveStatus("starting")
            }
            "error" -> {
                RoboSession.prefs().edit().putString(KeqdisVpnService.KEY_QS_STATUS, "error").commit()
                RoboSession.setLiveStatus("error")
            }
            else -> {
                RoboSession.prefs().edit().putString(KeqdisVpnService.KEY_QS_STATUS, "disconnected").commit()
                RoboSession.setLiveStatus("stopped")
            }
        }
    }

    private fun optionsFor(w: Float, h: Float): Bundle {
        val portrait = arrayListOf<SizeF>(SizeF(w, h), SizeF(w * 1.6f, (h * 0.6f).coerceAtLeast(50f)))
        return Bundle().apply {
            putParcelableArrayList(AppWidgetManager.OPTION_APPWIDGET_SIZES, portrait)
            putInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, w.toInt())
            putInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT, h.toInt())
            putInt(AppWidgetManager.OPTION_APPWIDGET_MAX_WIDTH, (w * 1.6f).toInt())
            putInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT, h.toInt())
        }
    }

    private fun singleOption(w: Float, h: Float): Bundle = Bundle().apply {
        putParcelableArrayList(AppWidgetManager.OPTION_APPWIDGET_SIZES, arrayListOf(SizeF(w, h)))
        putInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, w.toInt())
        putInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT, h.toInt())
        putInt(AppWidgetManager.OPTION_APPWIDGET_MAX_WIDTH, w.toInt())
        putInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT, h.toInt())
    }

    private fun inflateSized(app: Context, rv: RemoteViews, wDp: Float, hDp: Float): View {
        val parent = FrameLayout(app)
        val applySized = RemoteViews::class.java.methods.first {
            it.name == "apply" && it.parameterTypes.size == 4 && it.parameterTypes[3] == SizeF::class.java
        }
        return applySized.invoke(rv, app, parent as ViewGroup, null, SizeF(wDp, hDp)) as View
    }

    private fun extractLastRemoteViews(manager: AppWidgetManager, id: Int): RemoteViews {
        val shadow = Shadows.shadowOf(manager)
        val field = shadow.javaClass.getDeclaredField("widgetInfos").apply { isAccessible = true }
        val map = field.get(shadow) as Map<*, *>
        val info = map[id] ?: error("no widget $id")
        val rvField = info.javaClass.getDeclaredField("lastRemoteViews").apply { isAccessible = true }
        return rvField.get(info) as RemoteViews
    }

    private class Rendered(val view: View, val rv: RemoteViews, val wDp: Float, val hDp: Float)

    private fun renderAt(
        id: Int,
        manager: AppWidgetManager,
        w: Float,
        h: Float,
        state: String = "connected",
        legacyPointF: Boolean = false,
    ): Rendered {
        val app = RoboSession.context
        setState(state)
        HomeWidget.store(app, null, mapOf(
            "key" to "Финляндия", "name" to "Финляндия", "flag" to "FI", "ping" to "128 ms",
            "id" to "a", "subscriptionId" to "one", "allowPing" to true,
        ))
        val opts = if (legacyPointF) {
            Bundle().apply {
                @Suppress("DEPRECATION")
                val list = arrayListOf(PointF(w, h))
                putParcelableArrayList(AppWidgetManager.OPTION_APPWIDGET_SIZES, list)
                putInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, w.toInt())
                putInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT, h.toInt())
                putInt(AppWidgetManager.OPTION_APPWIDGET_MAX_WIDTH, w.toInt())
                putInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT, h.toInt())
            }
        } else {
            singleOption(w, h)
        }
        HomeWidget.forget(app, intArrayOf(id))
        manager.updateAppWidgetOptions(id, opts)
        HomeWidgetProvider().onAppWidgetOptionsChanged(app, manager, id, opts)
        val rv = extractLastRemoteViews(manager, id)
        val ctx = nightContext()
        val view = inflateSized(ctx, rv, w, h)
        val d = ctx.resources.displayMetrics.density
        val wpx = (w * d).roundToInt()
        val hpx = (h * d).roundToInt()
        view.measure(
            View.MeasureSpec.makeMeasureSpec(wpx, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(hpx, View.MeasureSpec.EXACTLY),
        )
        view.layout(0, 0, wpx, hpx)
        return Rendered(view, rv, w, h)
    }

    private fun sourceLayout(view: View): Int = Shadows.shadowOf(view).sourceLayoutResId

    private fun bounds(root: View, v: View): Rect {
        val r = Rect()
        v.getDrawingRect(r)
        (root as ViewGroup).offsetDescendantRectToMyCoords(v, r)
        return r
    }

    @Test
    fun `five column tall row launcher maps one row to bars and three rows to tall`() {
        val app = RoboSession.context
        val manager = AppWidgetManager.getInstance(app)
        val id = Shadows.shadowOf(manager).createWidget(HomeWidgetProvider::class.java, R.layout.widget_glass)
        val cases = listOf(
            Triple(62.9f, 95.6f, R.layout.widget_drop),
            Triple(140.6f, 95.6f, R.layout.widget_strip),
            Triple(218.3f, 95.6f, R.layout.widget_short),
            Triple(296f, 95.6f, R.layout.widget_plaque),
            Triple(373.3f, 95.6f, R.layout.widget_plaque),
            Triple(62.9f, 203.4f, R.layout.widget_column),
            Triple(140.6f, 203.4f, R.layout.widget_glass),
            Triple(140.6f, 311.6f, R.layout.widget_tall),
            Triple(218.3f, 311.6f, R.layout.widget_tall),
            Triple(62.9f, 311.6f, R.layout.widget_column),
        )
        for ((w, h, expected) in cases) {
            val r = renderAt(id, manager, w, h)
            assertEquals("$w x $h", expected, sourceLayout(r.view))
        }
    }

    @Test
    fun `mockup sizes map to mockup layouts`() {
        val app = RoboSession.context
        val manager = AppWidgetManager.getInstance(app)
        val id = Shadows.shadowOf(manager).createWidget(HomeWidgetProvider::class.java, R.layout.widget_glass)
        val cases = listOf(
            Triple(162f, 156f, R.layout.widget_glass),
            Triple(162f, 244f, R.layout.widget_tall),
            Triple(60f, 156f, R.layout.widget_column),
            Triple(60f, 332f, R.layout.widget_column),
            Triple(146f, 60f, R.layout.widget_strip),
            Triple(210f, 68f, R.layout.widget_short),
            Triple(363f, 76f, R.layout.widget_plaque),
        )
        for ((w, h, expected) in cases) {
            val r = renderAt(id, manager, w, h)
            assertEquals("$w x $h", expected, sourceLayout(r.view))
        }
    }

    @Test
    fun `provider posts one layout for current size not a distance matched map`() {
        val app = RoboSession.context
        val manager = AppWidgetManager.getInstance(app)
        val id = Shadows.shadowOf(manager).createWidget(HomeWidgetProvider::class.java, R.layout.widget_glass)
        renderAt(id, manager, 140.6f, 203.4f)
        val rv = extractLastRemoteViews(manager, id)
        val view = inflateSized(nightContext(), rv, 373f, 95.6f)
        assertEquals(R.layout.widget_glass, sourceLayout(view))
    }

    @Test
    fun `legacy PointF sizes list and empty options never crash`() {
        val app = RoboSession.context
        val manager = AppWidgetManager.getInstance(app)
        val id = Shadows.shadowOf(manager).createWidget(HomeWidgetProvider::class.java, R.layout.widget_glass)
        val r = renderAt(id, manager, 218.3f, 95.6f, legacyPointF = true)
        assertNotNull(r.view)
        manager.updateAppWidgetOptions(id, Bundle())
        HomeWidget.render(app, intArrayOf(id))
        assertNotNull(extractLastRemoteViews(manager, id))
    }

    @Test
    fun `content never overlaps or leaves bounds across grids and states`() {
        val app = RoboSession.context
        val manager = AppWidgetManager.getInstance(app)
        val id = Shadows.shadowOf(manager).createWidget(HomeWidgetProvider::class.java, R.layout.widget_glass)
        val sizes = listOf(
            44f to 44f, 63f to 96f, 76f to 63f, 108f to 119f, 140.6f to 95.6f, 162f to 156f,
            146f to 60f, 210f to 68f, 363f to 76f, 218.3f to 95.6f, 296f to 95.6f, 373.3f to 95.6f,
            60f to 156f, 60f to 332f, 63f to 138f, 63f to 203.4f, 63f to 311.6f, 85f to 140f,
            140.6f to 203.4f, 140.6f to 311.6f, 218.3f to 311.6f, 166f to 134f, 256f to 134f,
            346f to 134f, 186f to 224f, 320f to 125f, 400f to 160f, 110f to 220f, 120f to 120f,
            108f to 93f, 175f to 100f, 261f to 95f, 175f to 119f,
        )
        val states = listOf("connected", "disconnected", "connecting", "error")
        val d = app.resources.displayMetrics.density
        for ((w, h) in sizes) for (state in states) {
            val r = renderAt(id, manager, w, h, state)
            val root = r.view
            val wpx = w * d
            val hpx = h * d
            val tag = "$w x $h $state"
            val ids = listOf(
                "name" to R.id.w_a_name, "status" to R.id.w_a_status, "clock" to R.id.w_a_clock,
                "ping" to R.id.w_a_ping, "btn" to R.id.w_a_btn, "refresh" to R.id.w_a_refresh,
            )
            val visible = mutableListOf<Pair<String, Rect>>()
            for ((name, vid) in ids) {
                val v = root.findViewById<View>(vid) ?: continue
                if (v.visibility != View.VISIBLE) continue
                val b = bounds(root, v)
                assertTrue("$tag $name outside: $b vs ${wpx}x${hpx}", b.left >= -2 && b.top >= -2 && b.right <= wpx + 2 && b.bottom <= hpx + 2)
                assertTrue("$tag $name empty box: $b", b.width() > 0 && b.height() > 0)
                if (v is TextView && (name == "ping" || name == "clock")) {
                    if (name == "clock") (v as Chronometer).base = SystemClock.elapsedRealtime() - 44648000L
                    v.measure(
                        View.MeasureSpec.makeMeasureSpec(b.width(), View.MeasureSpec.EXACTLY),
                        View.MeasureSpec.makeMeasureSpec(b.height(), View.MeasureSpec.EXACTLY),
                    )
                    v.layout(0, 0, v.measuredWidth, v.measuredHeight)
                    val ell = v.layout?.getEllipsisCount(0) ?: 0
                    assertEquals("$tag $name ellipsized '${v.text}'", 0, ell)
                }
                visible.add(name to b)
            }
            for (i in visible.indices) for (j in i + 1 until visible.size) {
                val (n1, b1) = visible[i]
                val (n2, b2) = visible[j]
                assertFalse("$tag overlap $n1 $b1 with $n2 $b2", Rect.intersects(b1, b2))
            }
        }
    }

    @Test
    fun `glass name stays at top and button in water at stretched heights`() {
        val app = RoboSession.context
        val manager = AppWidgetManager.getInstance(app)
        val id = Shadows.shadowOf(manager).createWidget(HomeWidgetProvider::class.java, R.layout.widget_glass)
        val d = app.resources.displayMetrics.density
        for ((w, h) in listOf(162f to 156f, 140.6f to 203.4f, 218f to 203f, 120f to 122f)) {
            val r = renderAt(id, manager, w, h, "connected")
            val name = r.view.findViewById<TextView>(R.id.w_a_name)
            val ping = r.view.findViewById<TextView>(R.id.w_a_ping)
            val btn = r.view.findViewById<View>(R.id.w_a_btn)
            val clock = r.view.findViewById<Chronometer>(R.id.w_a_clock)
            val nb = bounds(r.view, name)
            val pb = bounds(r.view, ping)
            val bb = bounds(r.view, btn)
            val cb = bounds(r.view, clock)
            val tag = "$w x $h"
            val nameCenterDp = (nb.top + nb.bottom) / 2f / d
            assertTrue("$tag name floated down: center $nameCenterDp dp", nameCenterDp in 14f..28f)
            val waterMeanPx = 0.58f * h * d
            assertTrue("$tag clock below water line", cb.bottom <= waterMeanPx + 4f)
            assertTrue("$tag button above water", bb.top >= waterMeanPx - 2f * d)
            assertTrue("$tag ping and button misaligned", abs((pb.top + pb.bottom) - (bb.top + bb.bottom)) <= 2f * d)
        }
    }

    @Test
    fun `tall ping stays near wave and button centered in water at any height`() {
        val app = RoboSession.context
        val manager = AppWidgetManager.getInstance(app)
        val id = Shadows.shadowOf(manager).createWidget(HomeWidgetProvider::class.java, R.layout.widget_glass)
        val d = app.resources.displayMetrics.density
        for ((w, h) in listOf(162f to 244f, 140.6f to 311.6f, 218.3f to 311.6f, 186f to 224f, 160f to 420f)) {
            val r = renderAt(id, manager, w, h, "connected")
            val ping = r.view.findViewById<TextView>(R.id.w_a_ping)
            val btn = r.view.findViewById<View>(R.id.w_a_btn)
            val pb = bounds(r.view, ping)
            val bb = bounds(r.view, btn)
            val waterMeanPx = 0.58f * h * d
            val gapDp = (waterMeanPx - pb.bottom) / d
            assertTrue("$w x $h ping gap from wave $gapDp dp", gapDp in 8f..22f)
            val btnCenterX = (bb.left + bb.right) / 2f
            assertTrue("$w x $h btn not centered horizontally", abs(btnCenterX - w * d / 2f) <= 2f * d)
            assertTrue("$w x $h btn not inside water body", bb.top >= waterMeanPx && bb.bottom <= h * d - 6f * d)
        }
    }

    @Test
    fun `both transition slots get identical geometry`() {
        val app = RoboSession.context
        val manager = AppWidgetManager.getInstance(app)
        val id = Shadows.shadowOf(manager).createWidget(HomeWidgetProvider::class.java, R.layout.widget_glass)
        val opts = singleOption(140.6f, 311.6f)
        manager.updateAppWidgetOptions(id, opts)
        setState("disconnected")
        HomeWidget.render(app, intArrayOf(id))
        setState("connected")
        HomeWidget.render(app, intArrayOf(id))
        val rv = extractLastRemoteViews(manager, id)
        val view = inflateSized(nightContext(), rv, 140.6f, 311.6f)
        val d = view.resources.displayMetrics.density
        val wpx = (140.6f * d).roundToInt()
        val hpx = (311.6f * d).roundToInt()
        view.measure(
            View.MeasureSpec.makeMeasureSpec(wpx, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(hpx, View.MeasureSpec.EXACTLY),
        )
        view.layout(0, 0, wpx, hpx)
        val pairs = listOf(
            "btn" to (R.id.w_a_btn to R.id.w_b_btn),
            "ping" to (R.id.w_a_ping to R.id.w_b_ping),
            "clock" to (R.id.w_a_clock to R.id.w_b_clock),
            "name" to (R.id.w_a_name to R.id.w_b_name),
        )
        for ((label, pair) in pairs) {
            val (a, b) = pair
            val va = view.findViewById<View>(a)
            val vb = view.findViewById<View>(b)
            val la = va.layoutParams as ViewGroup.MarginLayoutParams
            val lb = vb.layoutParams as ViewGroup.MarginLayoutParams
            assertTrue("$label lp mismatch ${la.width}x${la.height}@${la.marginStart},${la.topMargin} vs ${lb.width}x${lb.height}@${lb.marginStart},${lb.topMargin}",
                abs(la.width - lb.width) <= 2 && abs(la.height - lb.height) <= 2 && abs(la.marginStart - lb.marginStart) <= 2 && abs(la.topMargin - lb.topMargin) <= 2)
            if (va.visibility == View.VISIBLE && vb.visibility == View.VISIBLE) {
                val ra = bounds(view, va)
                val rb = bounds(view, vb)
                assertTrue("$label slot mismatch $ra vs $rb", abs(ra.left - rb.left) <= 2 && abs(ra.top - rb.top) <= 2 && abs(ra.width() - rb.width()) <= 2)
            }
        }
    }

    @Test
    fun `every layout inflates on a background thread without a looper`() {
        val app = RoboSession.context
        val manager = AppWidgetManager.getInstance(app)
        val id = Shadows.shadowOf(manager).createWidget(HomeWidgetProvider::class.java, R.layout.widget_glass)
        val layouts = listOf(
            Triple(60f, 60f, R.layout.widget_drop),
            Triple(60f, 156f, R.layout.widget_column),
            Triple(146f, 60f, R.layout.widget_strip),
            Triple(210f, 68f, R.layout.widget_short),
            Triple(363f, 76f, R.layout.widget_plaque),
            Triple(162f, 156f, R.layout.widget_glass),
            Triple(162f, 244f, R.layout.widget_tall),
        )
        for (state in listOf("connected", "disconnected", "connecting")) {
            for ((w, h, res) in layouts) {
                val r = renderAt(id, manager, w, h, state)
                val executor = java.util.concurrent.Executors.newSingleThreadExecutor()
                try {
                    val future = executor.submit<View> {
                        check(Looper.myLooper() == null) { "test thread unexpectedly has a looper" }
                        val view = r.rv.apply(nightContext(), FrameLayout(nightContext()))
                        assertEquals(res, sourceLayout(view))
                        view
                    }
                    try {
                        future.get(20, java.util.concurrent.TimeUnit.SECONDS)
                    } catch (e: java.util.concurrent.ExecutionException) {
                        throw AssertionError("inflate $res ($w x $h $state) failed off main thread: ${e.cause}", e.cause)
                    }
                } finally {
                    executor.shutdownNow()
                }
            }
        }
    }

    private fun oriented(orientation: Int): Context {
        val cfg = Configuration(nightContext().resources.configuration)
        cfg.orientation = orientation
        return RoboSession.context.createConfigurationContext(cfg)
    }

    private fun sizesOption(vararg sizes: SizeF): Bundle = Bundle().apply {
        putParcelableArrayList(AppWidgetManager.OPTION_APPWIDGET_SIZES, arrayListOf(*sizes))
        putInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, sizes.minOf { it.width }.toInt())
        putInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT, sizes.minOf { it.height }.toInt())
        putInt(AppWidgetManager.OPTION_APPWIDGET_MAX_WIDTH, sizes.maxOf { it.width }.toInt())
        putInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT, sizes.maxOf { it.height }.toInt())
    }

    private fun postedFor(options: Bundle): RemoteViews {
        val app = RoboSession.context
        val manager = AppWidgetManager.getInstance(app)
        val id = Shadows.shadowOf(manager).createWidget(HomeWidgetProvider::class.java, R.layout.widget_glass)
        setState("connected")
        manager.updateAppWidgetOptions(id, options)
        HomeWidgetProvider().onAppWidgetOptionsChanged(app, manager, id, options)
        return extractLastRemoteViews(manager, id)
    }

    @Test
    fun `turning the screen switches the layout without a new update`() {
        val rv = postedFor(sizesOption(SizeF(140.6f, 311.6f), SizeF(300f, 70f)))
        val portrait = inflateSized(oriented(Configuration.ORIENTATION_PORTRAIT), rv, 140.6f, 311.6f)
        val landscape = inflateSized(oriented(Configuration.ORIENTATION_LANDSCAPE), rv, 300f, 70f)
        assertEquals(R.layout.widget_tall, sourceLayout(portrait))
        assertEquals(R.layout.widget_plaque, sourceLayout(landscape))
    }

    @Test
    @Config(sdk = [28], qualifiers = "ru-rRU-night-xxhdpi")
    fun `turning the screen on Android 9 switches the layout from the four bounds`() {
        val options = sizesOption(SizeF(140f, 311f), SizeF(300f, 70f))
        options.remove(AppWidgetManager.OPTION_APPWIDGET_SIZES)
        val rv = postedFor(options)
        val portrait = rv.apply(oriented(Configuration.ORIENTATION_PORTRAIT), FrameLayout(RoboSession.context))
        val landscape = rv.apply(oriented(Configuration.ORIENTATION_LANDSCAPE), FrameLayout(RoboSession.context))
        assertEquals(R.layout.widget_tall, sourceLayout(portrait))
        assertEquals(R.layout.widget_plaque, sourceLayout(landscape))
    }

    @Test
    fun `a foldable gets its own layout for every reported size`() {
        val expected = mapOf(
            SizeF(140f, 311f) to R.layout.widget_tall,
            SizeF(300f, 70f) to R.layout.widget_plaque,
            SizeF(170f, 160f) to R.layout.widget_glass,
            SizeF(210f, 90f) to R.layout.widget_short,
        )
        val rv = postedFor(sizesOption(*expected.keys.toTypedArray()))
        for ((size, layout) in expected) {
            assertEquals("$size", layout, sourceLayout(inflateSized(nightContext(), rv, size.width, size.height)))
        }
    }

    @Test
    fun `status fits the narrow column in every language`() {
        for (lang in listOf("ru-rRU", "en-rUS", "de-rDE", "fa-rIR", "zh-rCN")) {
            RuntimeEnvironment.setQualifiers("$lang-night-xxhdpi")
            RuntimeEnvironment.setFontScale(1.15f)
            val app = RoboSession.context
            val manager = AppWidgetManager.getInstance(app)
            val id = Shadows.shadowOf(manager).createWidget(HomeWidgetProvider::class.java, R.layout.widget_glass)
            for (state in listOf("connecting", "disconnected", "error")) for (h in listOf(204.57f, 312.38f)) {
                val status = renderAt(id, manager, 62.86f, h, state).view.findViewById<TextView>(R.id.w_a_status)
                assertEquals("$lang $state $h '${status.text}' ${status.textSize}", 0, status.layout.getEllipsisCount(0))
            }
        }
    }

    @Test
    fun `sizeFromOptions picks current orientation from two entry sizes list`() {
        val portrait = 140.6f to 203.4f
        val landscape = 218.3f to 140.6f
        for (list in listOf(
            arrayListOf(SizeF(portrait.first, portrait.second), SizeF(landscape.first, landscape.second)),
            arrayListOf(SizeF(landscape.first, landscape.second), SizeF(portrait.first, portrait.second)),
        )) {
            val opts = Bundle().apply {
                putParcelableArrayList(AppWidgetManager.OPTION_APPWIDGET_SIZES, list)
                putInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, 140)
                putInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT, 140)
                putInt(AppWidgetManager.OPTION_APPWIDGET_MAX_WIDTH, 218)
                putInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT, 203)
            }
            assertEquals(portrait, WidgetGeometry.sizeFromOptions(opts, false))
            assertEquals(landscape, WidgetGeometry.sizeFromOptions(opts, true))
        }
        @Suppress("DEPRECATION")
        val points = Bundle().apply {
            putParcelableArrayList(AppWidgetManager.OPTION_APPWIDGET_SIZES, arrayListOf(PointF(portrait.first, portrait.second), PointF(landscape.first, landscape.second)))
            putInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, 140)
            putInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT, 140)
            putInt(AppWidgetManager.OPTION_APPWIDGET_MAX_WIDTH, 218)
            putInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT, 203)
        }
        assertEquals(portrait, WidgetGeometry.sizeFromOptions(points, false))
        assertEquals(landscape, WidgetGeometry.sizeFromOptions(points, true))

        val oldFourInts = Bundle().apply {
            putInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, 140)
            putInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT, 140)
            putInt(AppWidgetManager.OPTION_APPWIDGET_MAX_WIDTH, 218)
            putInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT, 203)
        }
        assertEquals(140f to 203f, WidgetGeometry.sizeFromOptions(oldFourInts, false))
        assertEquals(218f to 140f, WidgetGeometry.sizeFromOptions(oldFourInts, true))
    }

    @Test
    fun `geometry never overlaps or clips text even when font scale grows by 1_4x`() {
        val app = RoboSession.context
        val density = app.resources.displayMetrics.density
        val scaled = density * 1.4f
        val paint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG)
        val mediumTf = android.graphics.Typeface.create("sans-serif-medium", android.graphics.Typeface.NORMAL)
        val regularTf = android.graphics.Typeface.create("sans-serif", android.graphics.Typeface.NORMAL)
        val m = WidgetGeometry.TextWidth { text, sp, medium ->
            paint.typeface = if (medium) mediumTf else regularTf
            paint.textSize = sp * scaled
            paint.measureText(text) / density
        }
        val cases = mapOf(
            HomeWidget.Layout.GLASS to listOf(162f to 156f, 140.6f to 203.4f, 120f to 120f, 218f to 130f),
            HomeWidget.Layout.TALL to listOf(162f to 244f, 140.6f to 311.6f, 218.3f to 311.6f, 186f to 224f),
            HomeWidget.Layout.COLUMN to listOf(60f to 156f, 60f to 332f, 63f to 138f),
            HomeWidget.Layout.STRIP to listOf(146f to 60f, 140.6f to 95.6f, 175f to 60f),
            HomeWidget.Layout.SHORT to listOf(210f to 68f, 218.3f to 95.6f, 261f to 60f),
            HomeWidget.Layout.PLAQUE to listOf(363f to 76f, 296f to 95.6f, 262f to 60f),
        )
        val plaqueClock = String.format(java.util.Locale("ru"), app.getString(R.string.widget_clock_format), "88:88:88")
        for ((layout, dims) in cases) for ((w, h) in dims) {
            val flagOnly = layout == HomeWidget.Layout.STRIP || layout == HomeWidget.Layout.COLUMN
            val c = WidgetGeometry.compute(
                layout, w, h, hasRefresh = true,
                nameText = if (flagOnly) "🇫🇮" else "🇫🇮 Финляндия", pingText = "128 мс",
                statusText = "Подключается…", clockSample = plaqueClock, m = m, fontScale = 1.4f,
            )
            val groups = listOf(
                listOf("name" to c.name, "clock" to c.clock, "ping" to c.ping, "btn" to c.btn, "refresh" to c.refresh),
                listOf("name" to c.name, "status" to c.status, "btn" to c.btn, "refresh" to c.refresh),
                listOf("name" to c.name, "status" to c.status, "ping" to c.ping, "btn" to c.btn, "refresh" to c.refresh),
            )
            val hasChip = layout == HomeWidget.Layout.GLASS || layout == HomeWidget.Layout.TALL
            for (g in groups) {
                val filtered = g.filter { (name, _) ->
                    when (name) {
                        "refresh" -> hasChip
                        "ping" -> g.any { it.first == "clock" } || hasChip
                        else -> true
                    }
                }
                for ((n1, b1) in filtered) {
                    assertTrue("$layout $w x $h $n1 out of bounds: $b1", b1.left >= -0.01f && b1.top >= -0.01f && b1.right <= w + 0.01f && b1.bottom <= h + 0.01f)
                    if (n1 == "clock" || n1 == "ping") {
                        val sample = when (n1) {
                            "ping" -> "128 мс"
                            else -> if (layout == HomeWidget.Layout.PLAQUE) plaqueClock else "88:88:88"
                        }
                        paint.typeface = if (n1 == "ping") mediumTf else regularTf
                        paint.textSize = b1.sp * scaled
                        val boxPxW = b1.width * density
                        val boxPxH = b1.height * density
                        assertTrue("$layout $w x $h $n1 text wider than box: ${paint.measureText(sample)} > $boxPxW (sp=${b1.sp})", paint.measureText(sample) <= boxPxW * 0.98f)
                        val fm = paint.fontMetrics
                        assertTrue("$layout $w x $h $n1 glyphs taller than box: ${fm.descent - fm.ascent} > $boxPxH (sp=${b1.sp})", fm.descent - fm.ascent <= boxPxH * 1.05f)
                    }
                }
                for (i in filtered.indices) for (j in i + 1 until filtered.size) {
                    val (n1, b1) = filtered[i]
                    val (n2, b2) = filtered[j]
                    fun rect(b: WidgetGeometry.Box) = android.graphics.Rect(
                        (b.left * density).roundToInt(), (b.top * density).roundToInt(),
                        ((b.left + b.width) * density).roundToInt(), ((b.top + b.height) * density).roundToInt(),
                    )
                    assertFalse("$layout $w x $h overlap $n1 ${rect(b1)} with $n2 ${rect(b2)}", Rect.intersects(rect(b1), rect(b2)))
                }
            }
        }
    }
}
