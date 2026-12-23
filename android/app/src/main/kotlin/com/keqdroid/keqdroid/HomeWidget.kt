package com.keqdroid.keqdroid

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.content.res.ColorStateList
import android.content.res.Configuration
import android.graphics.Paint
import android.graphics.Typeface
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.SizeF
import android.util.TypedValue
import android.view.View
import android.widget.RemoteViews
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap

class HomeWidgetProvider : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        HomeWidget.render(context, ids)
    }

    override fun onAppWidgetOptionsChanged(
        context: Context,
        manager: AppWidgetManager,
        id: Int,
        options: Bundle,
    ) {
        HomeWidget.render(context, intArrayOf(id), mapOf(id to options))
    }

    override fun onDeleted(context: Context, ids: IntArray) {
        HomeWidget.forget(context, ids)
    }
}

// провайдер виджета обязан быть exported, и через него кто угодно включал бы VPN. нажатие идёт сюда, наружу закрыто
class HomeWidgetToggleReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        HomeWidget.toggle(context, goAsync())
    }
}

internal object HomeWidget {
    private const val TAG = "KEQDIS_WIDGET"
    private const val PREFS = "keqdis_widget"

    private const val REQ_TOGGLE = 1
    private const val REQ_WINDOW = 2
    private const val REQ_CONNECT = 3
    private const val REQ_OPEN = 4

    // налив идёт 2,4 с с появления слоя, и только после него налив и доворот меняются на стоячие картинки;
    // оставленная на виду анимация повторялась бы при каждом возврате на рабочий стол
    private const val SETTLE_MS = 2700L
    private const val FADE_SETTLE_MS = 400L
    private const val REQ_PING = 5
    private const val REQ_REFRESH = 6

    // MAX_INIT_VIEW_COUNT в RemoteViews
    private const val MAX_SIZED_VIEWS = 16

    internal enum class Look { OFF, CONNECTING, ON, ERROR }

    // стоячая вода: задний и передний слой на каждый уровень
    internal enum class Kind(val layout: Int, val idle: IntArray, val busy: IntArray, val on: IntArray) {
        DROP(
            R.layout.widget_drop,
            intArrayOf(R.drawable.widget_water_drop_idle_back, R.drawable.widget_water_drop_idle_front),
            intArrayOf(R.drawable.widget_water_drop_busy_back, R.drawable.widget_water_drop_busy_front),
            intArrayOf(R.drawable.widget_water_drop_on_back, R.drawable.widget_water_drop_on_front),
        ),
        GLASS(
            R.layout.widget_glass,
            intArrayOf(R.drawable.widget_water_glass_idle_back, R.drawable.widget_water_glass_idle_front),
            intArrayOf(R.drawable.widget_water_glass_busy_back, R.drawable.widget_water_glass_busy_front),
            intArrayOf(R.drawable.widget_water_glass_on_back, R.drawable.widget_water_glass_on_front),
        ),
        PLAQUE(
            R.layout.widget_plaque,
            intArrayOf(R.drawable.widget_water_plaque_idle_back, R.drawable.widget_water_plaque_idle_front),
            intArrayOf(R.drawable.widget_water_plaque_busy_back, R.drawable.widget_water_plaque_busy_front),
            intArrayOf(R.drawable.widget_water_plaque_on_back, R.drawable.widget_water_plaque_on_front),
        ),
    }

    internal enum class Layout(val kind: Kind, val resource: Int = kind.layout) {
        DROP(Kind.DROP),
        COLUMN(Kind.GLASS, R.layout.widget_column),
        STRIP(Kind.PLAQUE, R.layout.widget_strip),
        SHORT(Kind.PLAQUE, R.layout.widget_short),
        PLAQUE(Kind.PLAQUE),
        GLASS(Kind.GLASS),
        TALL(Kind.GLASS, R.layout.widget_tall),
    }

    private class Slot(
        val fade: Int, val slot: Int, val bg: Int,
        val stillB: Int, val stillF: Int,
        val pourBusyB: Int, val pourBusyF: Int, val pourOnB: Int, val pourOnF: Int,
        val btn: Int, val btnBg: Int, val logo: Int, val load: Int, val settle: Int,
        val name: Int, val status: Int, val clock: Int, val ping: Int,
        val refresh: Int,
    )

    private val SLOTS = arrayOf(
        Slot(
            R.id.w_a_fade, R.id.w_a_slot, R.id.w_a_bg,
            R.id.w_a_still_b, R.id.w_a_still_f,
            R.id.w_a_pour_busy_b, R.id.w_a_pour_busy_f, R.id.w_a_pour_on_b, R.id.w_a_pour_on_f,
            R.id.w_a_btn, R.id.w_a_btn_bg, R.id.w_a_logo, R.id.w_a_load, R.id.w_a_settle,
            R.id.w_a_name, R.id.w_a_status, R.id.w_a_clock, R.id.w_a_ping, R.id.w_a_refresh,
        ),
        Slot(
            R.id.w_b_fade, R.id.w_b_slot, R.id.w_b_bg,
            R.id.w_b_still_b, R.id.w_b_still_f,
            R.id.w_b_pour_busy_b, R.id.w_b_pour_busy_f, R.id.w_b_pour_on_b, R.id.w_b_pour_on_f,
            R.id.w_b_btn, R.id.w_b_btn_bg, R.id.w_b_logo, R.id.w_b_load, R.id.w_b_settle,
            R.id.w_b_name, R.id.w_b_status, R.id.w_b_clock, R.id.w_b_ping, R.id.w_b_refresh,
        ),
    )

    // до первого запуска приложения цвета из ресурсов, потом те, что прислал Dart
    private val DEFAULT_COLORS = mapOf(
        "surfaceContainer" to R.color.widget_surface_container,
        "surfaceContainerHighest" to R.color.widget_surface_container_highest,
        "onSurface" to R.color.widget_on_surface,
        "onSurfaceVariant" to R.color.widget_on_surface_variant,
        "primary" to R.color.widget_primary,
        "onPrimary" to R.color.widget_on_primary,
        "primaryContainer" to R.color.widget_primary_container,
        "onPrimaryContainer" to R.color.widget_on_primary_container,
        "secondaryContainer" to R.color.widget_secondary_container,
        "onSecondaryContainer" to R.color.widget_on_secondary_container,
        "error" to R.color.widget_error,
        "errorContainer" to R.color.widget_error_container,
        "onErrorContainer" to R.color.widget_on_error_container,
    )

    private class Data(
        val lightColors: Map<String, Int>,
        val darkColors: Map<String, Int>,
        val isNight: Boolean,
        val name: String,
        val flag: String?,
        val ping: String?,
        val measure: PendingIntent?,
        val refresh: PendingIntent?,
        val refreshing: Boolean,
        val since: Long,
        val tap: PendingIntent,
        val open: PendingIntent,
    ) {
        fun light(role: String) = lightColors.getValue(role)
        fun dark(role: String) = darkColors.getValue(role)
        fun active(role: String) = if (isNight) dark(role) else light(role)
    }

    private class Frame(
        val look: Look,
        val prev: Look?,
        val below: Boolean,
        val fadeIn: Boolean,
        val underPour: Boolean,
    )

    private val handler by lazy { Handler(Looper.getMainLooper()) }
    private val settling = ConcurrentHashMap.newKeySet<Int>()
    // старый слой ещё наливался, когда пришёл новый вид: под новым он должен остаться ровно таким,
    // иначе налив сменится стоячей картинкой посреди проявления
    private val underPouring = ConcurrentHashMap.newKeySet<Int>()
    private val tokens = ConcurrentHashMap<Int, Any>()

    fun refresh(context: Context) {
        val app = context.applicationContext
        val ids = runCatching {
            AppWidgetManager.getInstance(app)
                .getAppWidgetIds(ComponentName(app, HomeWidgetProvider::class.java))
        }.getOrNull() ?: return
        if (ids.isNotEmpty()) render(app, ids)
    }

    @Synchronized
    fun render(context: Context, ids: IntArray, optionsById: Map<Int, Bundle> = emptyMap()) {
        val app = context.applicationContext
        runCatching {
            val manager = AppWidgetManager.getInstance(app)
            val prefs = app.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            val look = lookOf(QuickConnect.effectiveStatus(app))
            val data = data(app, prefs, look)
            for (id in ids) {
                runCatching { renderOne(app, manager, prefs, id, look, data, optionsById[id]) }
                    .onFailure { NativeLog.e(TAG, "render $id failed: $it", it) }
            }
        }.onFailure { NativeLog.e(TAG, "render failed: $it", it) }
    }

    fun forget(context: Context, ids: IntArray) {
        val edit = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
        for (id in ids) {
            settling.remove(id)
            underPouring.remove(id)
            tokens.remove(id)?.let { handler.removeCallbacksAndMessages(it) }
            edit.remove("w${id}_look").remove("w${id}_prev").remove("w${id}_front")
        }
        edit.apply()
    }

    private fun putColors(edit: SharedPreferences.Editor, prefix: String, colors: Map<*, *>?) {
        colors?.forEach { (role, argb) ->
            if (role is String && argb is Number) edit.putInt("$prefix$role", argb.toInt())
        }
    }

    fun store(
        context: Context,
        colors: Map<*, *>?,
        server: Map<*, *>?,
        lightColors: Map<*, *>? = null,
        darkColors: Map<*, *>? = null,
    ) {
        val edit = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
        putColors(edit, "color_", colors)
        putColors(edit, "light_", lightColors)
        putColors(edit, "dark_", darkColors)
        if (colors != null && lightColors == null && darkColors == null) {
            DEFAULT_COLORS.keys.forEach { role ->
                edit.remove("light_$role").remove("dark_$role")
            }
        }
        if (server != null) {
            edit.putString("server_key", server["key"] as? String)
                .putString("server_id", server["id"] as? String)
                .putString("subscription_id", server["subscriptionId"] as? String)
                .putBoolean("allow_ping", server["allowPing"] == true)
                .putBoolean("refreshing", server["refreshing"] == true)
                .putString("server_name", server["name"] as? String)
                .putString("server_flag", server["flag"] as? String)
                .putString("server_ping", if (server["allowPing"] == false) null else server["ping"] as? String)
        }
        edit.apply()
        refresh(context)
    }

    fun toggle(context: Context, pending: BroadcastReceiver.PendingResult) {
        val app = context.applicationContext
        var waiting = false
        try {
            NativeLog.i(TAG, "tap: status=${QuickConnect.persistedStatus(app)}")
            when (val tap = QuickConnect.decide(app, TAG)) {
                QuickConnect.Tap.Stop -> {
                    val stop = QuickConnect.stopIntent(app)
                    runCatching { app.startService(stop) }
                        .onFailure { runCatching { app.stopService(stop) } }
                }
                QuickConnect.Tap.OpenApp -> open(app, QuickConnect.openAppIntent(app, connect = true))
                QuickConnect.Tap.Window -> open(app, QuickConnect.quickConnectIntent(app))
                is QuickConnect.Tap.Start -> {
                    val sentAt = SystemClock.elapsedRealtime()
                    try {
                        if (Build.VERSION.SDK_INT >= 26) app.startForegroundService(tap.intent) else app.startService(tap.intent)
                    } catch (e: Exception) {
                        NativeLog.e(TAG, "tap: service start refused by system: $e")
                        QuickConnect.rememberDirectStartBlocked(app)
                        open(app, QuickConnect.quickConnectIntent(app))
                        refresh(app)
                        return
                    }
                    // прошивка глотает старт и без исключения; запомненный отказ перерисует кнопку на окно, потому что окно
                    // из приёмника система откроет не всегда, а из нажатия на виджет откроет
                    waiting = true
                    handler.postDelayed({
                        runCatching {
                            if (QuickConnect.startSwallowed(sentAt)) {
                                NativeLog.e(TAG, "tap: service never got the start, likely blocked by the OEM")
                                QuickConnect.rememberDirectStartBlocked(app)
                                refresh(app)
                            }
                        }
                        pending.finish()
                    }, 2500)
                }
            }
        } catch (t: Throwable) {
            NativeLog.e(TAG, "tap failed: $t", t)
        } finally {
            if (!waiting) pending.finish()
        }
    }

    private fun open(app: Context, intent: Intent) {
        runCatching { app.startActivity(intent) }
            .onFailure { NativeLog.w(TAG, "tap: could not open ${intent.component}: $it") }
    }

    internal fun lookOf(status: String) = when (status) {
        "connected", "running" -> Look.ON
        "connecting", "starting" -> Look.CONNECTING
        "error" -> Look.ERROR
        else -> Look.OFF
    }

    private fun renderOne(
        app: Context,
        manager: AppWidgetManager,
        prefs: SharedPreferences,
        id: Int,
        look: Look,
        data: Data,
        optionsOverride: Bundle?,
    ) {
        val last = prefs.getString("w${id}_look", null)
            ?.let { runCatching { Look.valueOf(it) }.getOrNull() }
        val transition = Build.VERSION.SDK_INT >= 31 && last != null && last != look
        if (transition) {
            prefs.edit()
                .putString("w${id}_look", look.name)
                .putString("w${id}_prev", last.name)
                .apply()
            if (id in settling) underPouring.add(id) else underPouring.remove(id)
            settling.add(id)
            val token = tokens.getOrPut(id) { Any() }
            val delay = if (look == Look.OFF || look == Look.ERROR) FADE_SETTLE_MS else SETTLE_MS
            handler.removeCallbacksAndMessages(token)
            handler.postAtTime({
                settling.remove(id)
                underPouring.remove(id)
                render(app, intArrayOf(id))
            }, token, SystemClock.uptimeMillis() + delay)
        } else if (last != look) {
            prefs.edit().putString("w${id}_look", look.name).apply()
        }
        val prev = prefs.getString("w${id}_prev", null)
            ?.let { runCatching { Look.valueOf(it) }.getOrNull() }
        val frame = Frame(
            look = look,
            prev = prev,
            below = id in settling && prev != null,
            fadeIn = transition,
            underPour = id in underPouring,
        )
        manager.updateAppWidget(id, views(app, manager, id, frame, data, optionsOverride))
    }

    private fun themedContext(app: Context, night: Boolean): Context {
        val config = Configuration(app.resources.configuration)
        config.uiMode = (config.uiMode and Configuration.UI_MODE_NIGHT_MASK.inv()) or
            if (night) Configuration.UI_MODE_NIGHT_YES else Configuration.UI_MODE_NIGHT_NO
        return app.createConfigurationContext(config)
    }

    private fun isDarkArgb(argb: Int): Boolean {
        val r = (argb ushr 16) and 0xFF
        val g = (argb ushr 8) and 0xFF
        val b = argb and 0xFF
        return 2126 * r + 7152 * g + 722 * b < 1280000
    }

    private fun data(app: Context, prefs: SharedPreferences, look: Look): Data {
        val lightCtx by lazy { themedContext(app, night = false) }
        val darkCtx by lazy { themedContext(app, night = true) }
        val hasLegacy = prefs.contains("color_surfaceContainer")
        val legacyDark = hasLegacy && isDarkArgb(prefs.getInt("color_surfaceContainer", 0))
        val lightColors = DEFAULT_COLORS.mapValues { (role, res) ->
            when {
                prefs.contains("light_$role") -> prefs.getInt("light_$role", 0)
                !legacyDark && prefs.contains("color_$role") -> prefs.getInt("color_$role", 0)
                else -> lightCtx.getColor(res)
            }
        }
        val darkColors = DEFAULT_COLORS.mapValues { (role, res) ->
            when {
                prefs.contains("dark_$role") -> prefs.getInt("dark_$role", 0)
                legacyDark && prefs.contains("color_$role") -> prefs.getInt("color_$role", 0)
                else -> darkCtx.getColor(res)
            }
        }
        val isNight = (app.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) ==
            Configuration.UI_MODE_NIGHT_YES
        val session = app.getSharedPreferences(KeqdisVpnService.PREFS_QS, Context.MODE_PRIVATE)
        val last = session.getString(KeqdisVpnService.KEY_QS_LAST_SERVER_NAME, null)
        val lastId = session.getString(KeqdisVpnService.KEY_QS_LAST_SERVER_ID, null)
        val id = prefs.getString("server_id", null)
        val server = widgetServer(
            last = last,
            key = prefs.getString("server_key", null),
            flag = prefs.getString("server_flag", null),
            name = prefs.getString("server_name", null),
            ping = prefs.getString("server_ping", null),
            lastId = lastId,
            id = id,
        )
        val now = SystemClock.elapsedRealtime()
        val liveSince = KeqdisVpnService.connectedSince
        val since = when {
            look == Look.ON && liveSince > 0L -> {
                prefs.edit().putLong("last_since", liveSince).apply()
                liveSince
            }
            else -> prefs.getLong("last_since", 0L).takeIf { it in 1L..now } ?: now
        }
        val tap = when (QuickConnect.decide(app, TAG, click = false)) {
            QuickConnect.Tap.OpenApp ->
                activity(app, REQ_CONNECT, QuickConnect.openAppIntent(app, connect = true))
            QuickConnect.Tap.Window -> activity(app, REQ_WINDOW, QuickConnect.quickConnectIntent(app))
            else -> PendingIntent.getBroadcast(
                app,
                REQ_TOGGLE,
                Intent(app, HomeWidgetToggleReceiver::class.java),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
        }
        fun command(request: Int, action: String, target: String?): PendingIntent? {
            if (!server.known || target.isNullOrBlank()) return null
            return activity(app, request, WidgetActionActivity.intent(app, action, target))
        }
        return Data(
            lightColors = lightColors,
            darkColors = darkColors,
            isNight = isNight,
            name = server.name,
            flag = if (server.known) prefs.getString("server_flag", null)?.let(::flagEmoji) else null,
            ping = server.ping?.let {
                if (it.endsWith(" ms")) it.dropLast(2) + app.getString(R.string.widget_ms) else it
            },
            measure = if (prefs.getBoolean("allow_ping", false)) command(REQ_PING, MainActivity.WIDGET_PING, id) else null,
            refresh = command(REQ_REFRESH, MainActivity.WIDGET_REFRESH, prefs.getString("subscription_id", null)),
            refreshing = prefs.getBoolean("refreshing", false),
            since = since,
            tap = tap,
            open = activity(app, REQ_OPEN, QuickConnect.openAppIntent(app, connect = false)),
        )
    }

    private fun activity(app: Context, request: Int, intent: Intent): PendingIntent =
        PendingIntent.getActivity(
            app,
            request,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

    internal fun flagEmoji(code: String): String? {
        if (code.length != 2 || !code.all { it in 'A'..'Z' }) return null
        return code.map { String(Character.toChars(0x1F1E6 + (it - 'A'))) }.joinToString("")
    }

    internal class WidgetServer(val name: String, val ping: String?, val known: Boolean)

    // виджет, как плитка, подключает сервер последней сессии; имя без флага и пинг от приложения берём,
    // только если приложение прислало тот же сервер
    internal fun widgetServer(
        last: String?, key: String?, flag: String?, name: String?, ping: String?,
        lastId: String? = null, id: String? = null,
    ): WidgetServer {
        val known = if (lastId != null && id != null) lastId == id else last == null || last == key
        if (!known) return WidgetServer(last ?: "", null, false)
        return WidgetServer(listOfNotNull(flag?.let(::flagEmoji), name ?: last).joinToString(" "), ping, true)
    }

    // при повороте и раскладывании лаунчер нас не зовёт: он заранее шлёт все размеры и выбирает макет сам.
    // в RemoteViews(Map) только размеры самого лаунчера: по нашим порогам он растягивал бы чужой макет
    private fun views(app: Context, manager: AppWidgetManager, id: Int, frame: Frame, data: Data, optionsOverride: Bundle?): RemoteViews {
        val options = optionsOverride ?: runCatching { manager.getAppWidgetOptions(id) }.getOrNull()
        fun viewsAt(size: Pair<Float, Float>): RemoteViews {
            val (w, h) = size
            return kindViews(app, layoutFor(w, h), w, h, frame, data)
        }
        if (options == null) return viewsAt(0f to 0f)
        val sizes = WidgetGeometry.reportedSizes(options)
        if (Build.VERSION.SDK_INT >= 31 && sizes.size in 3..MAX_SIZED_VIEWS) {
            return RemoteViews(sizes.associate { SizeF(it.first, it.second) to viewsAt(it) })
        }
        val portrait = WidgetGeometry.sizeFromOptions(options, isLandscape = false)
        val landscape = WidgetGeometry.sizeFromOptions(options, isLandscape = true)
        if (portrait == landscape) return viewsAt(portrait)
        return RemoteViews(viewsAt(landscape), viewsAt(portrait))
    }

    internal fun layoutFor(w: Float, h: Float): Layout = WidgetGeometry.layoutFor(w, h)

    internal fun layoutFor(w: Int, h: Int): Layout = layoutFor(w.toFloat(), h.toFloat())

    // на части лаунчеров setTranslationZ не поднимает первый дочерний слой над вторым:
    // при переходе нижний слой всегда в SLOTS[0], а проявляющийся верхний в SLOTS[1]
    private fun kindViews(app: Context, layout: Layout, w: Float, h: Float, frame: Frame, data: Data): RemoteViews {
        val rv = RemoteViews(app.packageName, layout.resource)
        val base = SLOTS[0]
        val over = SLOTS[1]
        if (frame.below && frame.prev != null) {
            fill(rv, app, layout, w, h, base, frame.prev, data, pour = frame.underPour, underLayer = true)
            rv.setViewVisibility(base.fade, View.VISIBLE)
            rv.setViewVisibility(base.slot, View.VISIBLE)
            startAnimations(rv, base, frame.prev, pour = frame.underPour)

            fill(rv, app, layout, w, h, over, frame.look, data, pour = true, underLayer = false)
            rv.setViewVisibility(over.fade, View.VISIBLE)
            if (frame.fadeIn) rv.setViewVisibility(over.slot, View.GONE)
            rv.setViewVisibility(over.slot, View.VISIBLE)
            startAnimations(rv, over, frame.look, pour = true)
        } else {
            resetAnimations(rv, over)
            rv.setViewVisibility(over.fade, View.GONE)
            rv.setViewVisibility(over.slot, View.GONE)

            fill(rv, app, layout, w, h, base, frame.look, data, pour = false, underLayer = false)
            rv.setViewVisibility(base.fade, View.VISIBLE)
            rv.setViewVisibility(base.slot, View.VISIBLE)
            startAnimations(rv, base, frame.look, pour = false)
        }
        return rv
    }

    private fun shown(on: Boolean) = if (on) View.VISIBLE else View.GONE

    // на Android 12+ меняем imageTintList из макета сразу парой для светлой и тёмной темы
    private fun imageRole(rv: RemoteViews, id: Int, d: Data, role: String) {
        if (Build.VERSION.SDK_INT >= 31) {
            rv.setColorStateList(
                id,
                "setImageTintList",
                ColorStateList.valueOf(d.light(role)),
                ColorStateList.valueOf(d.dark(role)),
            )
        } else {
            rv.setInt(id, "setColorFilter", d.active(role))
        }
    }

    private fun backgroundRole(rv: RemoteViews, id: Int, d: Data, role: String) {
        if (Build.VERSION.SDK_INT >= 31) {
            rv.setColorStateList(
                id,
                "setBackgroundTintList",
                ColorStateList.valueOf(d.light(role)),
                ColorStateList.valueOf(d.dark(role)),
            )
        }
    }

    private fun textRole(rv: RemoteViews, id: Int, d: Data, role: String) {
        if (Build.VERSION.SDK_INT >= 31) {
            rv.setColorInt(id, "setTextColor", d.light(role), d.dark(role))
        } else {
            rv.setTextColor(id, d.active(role))
        }
    }

    private fun resetAnimations(rv: RemoteViews, s: Slot) {
        rv.setBoolean(s.pourBusyB, "setEnabled", false)
        rv.setBoolean(s.pourBusyF, "setEnabled", false)
        rv.setBoolean(s.pourOnB, "setEnabled", false)
        rv.setBoolean(s.pourOnF, "setEnabled", false)
        rv.setBoolean(s.load, "setEnabled", false)
        rv.setBoolean(s.settle, "setEnabled", false)
    }

    // включать animated-selector нужно только после VISIBLE у держателей, иначе View прыгает в конец без анимации
    private fun startAnimations(rv: RemoteViews, s: Slot, look: Look, pour: Boolean) {
        val pouring = pour && look != Look.OFF && look != Look.ERROR
        val canAnimateLogo = Build.VERSION.SDK_INT >= 31
        if (pouring && look == Look.CONNECTING) {
            rv.setBoolean(s.pourBusyB, "setEnabled", true)
            rv.setBoolean(s.pourBusyF, "setEnabled", true)
        }
        if (pouring && look == Look.ON) {
            rv.setBoolean(s.pourOnB, "setEnabled", true)
            rv.setBoolean(s.pourOnF, "setEnabled", true)
        }
        if (look == Look.CONNECTING && canAnimateLogo) {
            rv.setBoolean(s.load, "setEnabled", true)
        }
        if (look == Look.ON && pour && canAnimateLogo) {
            rv.setBoolean(s.settle, "setEnabled", true)
        }
    }

    // pour: слой только что появился, вода наливается и логотип доворачивается; без него всё стоит
    private fun fill(
        rv: RemoteViews,
        app: Context,
        layout: Layout,
        w: Float,
        h: Float,
        s: Slot,
        look: Look,
        d: Data,
        pour: Boolean,
        underLayer: Boolean,
    ) {
        val kind = layout.kind
        resetAnimations(rv, s)
        imageRole(rv, s.bg, d, "surfaceContainer")

        val error = look == Look.ERROR
        val idle = look == Look.OFF || error
        val front = if (error) "errorContainer" else "primaryContainer"
        val back = if (error) "error" else "primary"
        val pouring = pour && !idle
        val still = when (look) {
            Look.CONNECTING -> kind.busy
            Look.ON -> kind.on
            else -> kind.idle
        }
        rv.setImageViewResource(s.stillB, still[0])
        rv.setImageViewResource(s.stillF, still[1])
        imageRole(rv, s.stillB, d, back)
        imageRole(rv, s.stillF, d, front)
        imageRole(rv, s.pourBusyB, d, back)
        imageRole(rv, s.pourBusyF, d, front)
        imageRole(rv, s.pourOnB, d, back)
        imageRole(rv, s.pourOnF, d, front)
        rv.setViewVisibility(s.stillB, shown(!pouring))
        rv.setViewVisibility(s.stillF, shown(!pouring))
        rv.setViewVisibility(s.pourBusyB, shown(pouring && look == Look.CONNECTING))
        rv.setViewVisibility(s.pourBusyF, shown(pouring && look == Look.CONNECTING))
        rv.setViewVisibility(s.pourOnB, shown(pouring && look == Look.ON))
        rv.setViewVisibility(s.pourOnF, shown(pouring && look == Look.ON))

        val (fill, glyph) = when (look) {
            Look.OFF -> "surfaceContainerHighest" to "onSurfaceVariant"
            Look.CONNECTING -> "primaryContainer" to "onPrimaryContainer"
            Look.ON -> "primary" to "onPrimary"
            Look.ERROR -> "errorContainer" to "onErrorContainer"
        }
        // у капли кнопки нет, логотип стоит прямо на воде
        val logo = if (kind != Kind.DROP) glyph else when (look) {
            Look.OFF -> "onSurfaceVariant"
            Look.CONNECTING, Look.ON -> "primary"
            Look.ERROR -> "onErrorContainer"
        }
        val canAnimateLogo = Build.VERSION.SDK_INT >= 31
        imageRole(rv, s.logo, d, logo)
        imageRole(rv, s.load, d, logo)
        imageRole(rv, s.settle, d, logo)
        rv.setViewVisibility(
            s.logo,
            shown(idle || (look == Look.ON && !pour) || (look == Look.CONNECTING && !canAnimateLogo)),
        )
        rv.setViewVisibility(s.load, shown(look == Look.CONNECTING && canAnimateLogo))
        rv.setViewVisibility(s.settle, shown(look == Look.ON && pour && canAnimateLogo))
        rv.setOnClickPendingIntent(s.btn, d.tap)
        rv.setContentDescription(
            s.btn,
            app.getString(
                if (look == Look.CONNECTING || look == Look.ON) R.string.shortcut_disconnect_short
                else R.string.shortcut_connect_short,
            ),
        )
        if (kind == Kind.DROP) {
            applyDropGeometry(app, rv, w, h, s)
            return
        }

        imageRole(rv, s.btnBg, d, fill)
        rv.setOnClickPendingIntent(s.slot, d.open)
        val flagOnly = layout == Layout.COLUMN || layout == Layout.STRIP
        val nameText = if (flagOnly) d.flag else d.name
        rv.setTextViewText(s.name, nameText)
        if (flagOnly) {
            rv.setViewVisibility(s.name, shown(d.flag != null))
            rv.setContentDescription(s.name, d.name)
        }
        textRole(rv, s.name, d, "onSurface")
        val on = look == Look.ON
        val runningClock = on && !underLayer
        rv.setViewVisibility(s.status, shown(!on))
        val statusText = app.getString(
            when (look) {
                Look.CONNECTING -> R.string.widget_status_connecting
                Look.ERROR -> R.string.widget_status_error
                else -> R.string.widget_status_off
            },
        )
        rv.setTextViewText(s.status, statusText)
        textRole(rv, s.status, d, if (error) "error" else "onSurfaceVariant")
        val large = layout == Layout.GLASS || layout == Layout.TALL
        val clockFormat = if (layout == Layout.PLAQUE) app.getString(R.string.widget_clock_format) else null
        rv.setViewVisibility(s.clock, shown(on))
        textRole(rv, s.clock, d, if (kind == Kind.PLAQUE) "onSurfaceVariant" else "onSurface")
        rv.setChronometer(s.clock, d.since, clockFormat, runningClock)

        if (large) {
            rv.setViewVisibility(s.refresh, shown(d.refresh != null))
            rv.setOnClickPendingIntent(s.refresh, d.refresh)
            imageRole(rv, s.refresh, d, "primary")
            rv.setInt(s.refresh, "setImageAlpha", if (d.refreshing) 100 else 255)
            rv.setOnClickPendingIntent(s.ping, d.measure)
            val label = listOfNotNull(d.ping, app.getString(R.string.widget_ping)).joinToString(", ")
            rv.setContentDescription(s.ping, if (d.measure == null) null else label)
        }
        val value = d.ping?.takeIf { it.isNotBlank() }
        val hasPing = (on && value != null) || (large && d.measure != null)
        val pingText = value ?: app.getString(R.string.widget_ping_label)
        rv.setViewVisibility(s.ping, shown(hasPing))
        rv.setTextViewText(s.ping, pingText)
        if (layout == Layout.STRIP || layout == Layout.SHORT) {
            textRole(rv, s.ping, d, "onSurfaceVariant")
        } else if (Build.VERSION.SDK_INT >= 31) {
            textRole(rv, s.ping, d, "onSecondaryContainer")
            backgroundRole(rv, s.ping, d, "secondaryContainer")
        } else {
            rv.setTextColor(s.ping, app.getColor(R.color.widget_on_secondary_container))
        }
        applyGeometry(app, rv, layout, w, h, s, large && d.refresh != null, nameText ?: "", pingText, statusText, clockFormat)
    }

    private val textPaint by lazy { Paint(Paint.ANTI_ALIAS_FLAG) }
    private val mediumTypeface by lazy { Typeface.create("sans-serif-medium", Typeface.NORMAL) }
    private val regularTypeface by lazy { Typeface.create("sans-serif", Typeface.NORMAL) }

    private fun applyDropGeometry(app: Context, rv: RemoteViews, w: Float, h: Float, s: Slot) {
        if (Build.VERSION.SDK_INT < 31 || w <= 0f || h <= 0f) return
        val logoSize = (minOf(w, h) * 40f / 76f).coerceIn(18f, 42f)
        for (id in listOf(s.logo, s.load, s.settle)) {
            rv.setViewLayoutWidth(id, logoSize, TypedValue.COMPLEX_UNIT_DIP)
            rv.setViewLayoutHeight(id, logoSize, TypedValue.COMPLEX_UNIT_DIP)
        }
    }

    // setViewLayoutWidth/Height и Margin добавлены в API 31, на более старых остаются размеры из XML
    private fun applyGeometry(
        app: Context,
        rv: RemoteViews,
        layout: Layout,
        w: Float,
        h: Float,
        s: Slot,
        hasRefresh: Boolean,
        nameText: String,
        pingText: String,
        statusText: String,
        clockFormat: String?,
    ) {
        if (Build.VERSION.SDK_INT < 31 || w <= 0f || h <= 0f) return
        val dm = app.resources.displayMetrics
        val m = WidgetGeometry.TextWidth { text, sp, medium ->
            textPaint.typeface = if (medium) mediumTypeface else regularTypeface
            textPaint.textSize = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, sp, dm)
            textPaint.measureText(text) / dm.density
        }
        val clockSample = if (clockFormat != null) {
            runCatching { String.format(Locale.getDefault(), clockFormat, "88:88:88") }
                .getOrDefault(clockFormat.replace("%s", "88:88:88"))
        } else {
            "88:88:88"
        }
        val fontScale = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, 1f, dm) / dm.density
        val c = WidgetGeometry.compute(layout, w, h, hasRefresh, nameText, pingText, statusText, clockSample, m, fontScale)

        fun box(id: Int, b: WidgetGeometry.Box) {
            rv.setViewLayoutWidth(id, b.width, TypedValue.COMPLEX_UNIT_DIP)
            rv.setViewLayoutHeight(id, b.height, TypedValue.COMPLEX_UNIT_DIP)
            rv.setViewLayoutMargin(id, RemoteViews.MARGIN_START, b.left, TypedValue.COMPLEX_UNIT_DIP)
            rv.setViewLayoutMargin(id, RemoteViews.MARGIN_TOP, b.top, TypedValue.COMPLEX_UNIT_DIP)
        }
        fun text(id: Int, b: WidgetGeometry.Box) {
            box(id, b)
            rv.setTextViewTextSize(id, TypedValue.COMPLEX_UNIT_SP, b.sp)
        }
        text(s.name, c.name)
        text(s.status, c.status)
        text(s.clock, c.clock)
        text(s.ping, c.ping)
        box(s.btn, c.btn)
        box(s.refresh, c.refresh)
        for (id in listOf(s.logo, s.load, s.settle)) {
            rv.setViewLayoutWidth(id, c.logoSize, TypedValue.COMPLEX_UNIT_DIP)
            rv.setViewLayoutHeight(id, c.logoSize, TypedValue.COMPLEX_UNIT_DIP)
        }
    }
}
