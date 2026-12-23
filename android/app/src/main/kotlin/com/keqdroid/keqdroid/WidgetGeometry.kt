package com.keqdroid.keqdroid

import android.appwidget.AppWidgetManager
import android.graphics.PointF
import android.os.Build
import android.os.Bundle
import android.os.Parcelable
import android.util.SizeF
import com.keqdroid.keqdroid.HomeWidget.Layout
import kotlin.math.abs

internal object WidgetGeometry {
    internal data class Box(val left: Float, val top: Float, val width: Float, val height: Float, val sp: Float) {
        val right: Float get() = left + width
        val bottom: Float get() = top + height
        val centerY: Float get() = (top + bottom) / 2f
    }

    internal class Content(
        val name: Box,
        val status: Box,
        val clock: Box,
        val ping: Box,
        val btn: Box,
        val logoSize: Float,
        val refresh: Box,
    )

    // ширина строки в dp на экране при данном размере в sp
    internal fun interface TextWidth {
        fun dp(text: String, sp: Float, medium: Boolean): Float
    }

    private const val TIMER_SAMPLE = "88:88:88"
    private const val TEXT_LINE_RATIO = 1.2f

    // Пороги стоят в разрывах между сетками лаунчеров: 1 ряд бывает 55-118dp, квадрат 120-203dp
    fun layoutFor(w: Float, h: Float): Layout = when {
        w <= 0f || h <= 0f -> Layout.GLASS
        w < 108f -> if (h < 134f) Layout.DROP else Layout.COLUMN
        h < 120f && w >= h * 1.15f -> when {
            w < 175f -> Layout.STRIP
            w < 262f -> Layout.SHORT
            else -> Layout.PLAQUE
        }
        h >= 222f && w < h * 1.2f -> Layout.TALL
        else -> Layout.GLASS
    }

    // Все размеры в options уже без системного отступа хоста (AppWidgetHostView.updateAppWidgetSize)
    // Старый updateAppWidgetSize кладёт пустой ArrayList<PointF>, новый ArrayList<SizeF>
    fun reportedSizes(options: Bundle): List<Pair<Float, Float>> {
        val raw: List<*>? = runCatching {
            if (Build.VERSION.SDK_INT >= 33) {
                options.getParcelableArrayList(AppWidgetManager.OPTION_APPWIDGET_SIZES, Parcelable::class.java)
            } else {
                @Suppress("DEPRECATION")
                options.getParcelableArrayList<Parcelable>(AppWidgetManager.OPTION_APPWIDGET_SIZES)
            }
        }.getOrNull()
        val found = mutableListOf<Pair<Float, Float>>()
        fun add(w: Float, h: Float) {
            if (w <= 0f || h <= 0f) return
            if (found.none { abs(it.first - w) < 1f && abs(it.second - h) < 1f }) found.add(w to h)
        }
        raw?.forEach { item ->
            when (item) {
                is SizeF -> add(item.width, item.height)
                is PointF -> add(item.x, item.y)
            }
        }
        return found
    }

    fun sizeFromOptions(options: Bundle, isLandscape: Boolean): Pair<Float, Float> {
        val minW = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, 0)
        val minH = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT, 0)
        val maxW = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_WIDTH, 0)
        val maxH = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT, 0)
        if (minW == maxW && minW > 0 && minH == maxH) return minW.toFloat() to minH.toFloat()
        val expectedW = (if (isLandscape && maxW > 0) maxW else if (minW > 0) minW else 0).toFloat()
        val expectedH = (if (isLandscape && minH > 0) minH else if (maxH > 0) maxH else 0).toFloat()
        val unique = reportedSizes(options)
        if (unique.isEmpty()) {
            if (expectedW <= 0f || expectedH <= 0f) return 0f to 0f
            return expectedW to expectedH
        }
        if (unique.size == 1) return unique[0]
        val ew = if (expectedW > 0f) expectedW else unique.first().first
        val eh = if (expectedH > 0f) expectedH else unique.first().second
        return unique.minByOrNull {
            val dx = it.first - ew
            val dy = it.second - eh
            dx * dx + dy * dy
        } ?: unique[0]
    }

    private fun fitSp(text: String, capSp: Float, maxWidthDp: Float, minSp: Float, medium: Boolean, m: TextWidth): Float {
        val cap = capSp.coerceAtLeast(1f)
        if (maxWidthDp <= 2f || text.isEmpty()) return minOf(minSp, cap).coerceAtLeast(1f)
        val target = maxWidthDp * 0.93f
        val w = m.dp(text, cap, medium)
        if (w <= 0f || w <= target) return cap
        return (cap * target / w).coerceIn(minOf(minSp, cap), cap)
    }

    // Коробка строго внутри полосы [bandTop, bandBottom] и внутри ширины w, полосы не пересекаются
    private fun place(
        left: Float, width: Float, bandTop: Float, bandBottom: Float,
        desiredCenterY: Float, desiredHeight: Float, sp: Float, w: Float, h: Float,
    ): Box {
        val bw = width.coerceIn(1f, w)
        val l = left.coerceIn(0f, w - bw)
        val bTop = bandTop.coerceIn(0f, (h - 1f).coerceAtLeast(0f))
        val bBot = bandBottom.coerceIn(bTop + 1f, h)
        val bandH = bBot - bTop
        val mh = (bandH * 0.1f).coerceIn(0.5f, 1.5f)
        val innerTop = bTop + mh
        val availH = (bandH - 2f * mh).coerceAtLeast(1f)
        val bh = desiredHeight.coerceIn(minOf(1f, availH), availH)
        val maxTop = (innerTop + availH - bh).coerceAtLeast(innerTop)
        val top = (desiredCenterY - bh / 2f).coerceIn(innerTop, maxTop)
        return Box(l, top, bw, bh, sp)
    }

    private fun placeSp(
        left: Float, width: Float, bandTop: Float, bandBottom: Float, desiredCenterY: Float,
        sp0: Float, fontScale: Float, w: Float, h: Float,
    ): Box {
        val lineH = TEXT_LINE_RATIO * fontScale.coerceIn(0.8f, 3f)
        val b = place(left, width, bandTop, bandBottom, desiredCenterY, sp0 * lineH, sp0, w, h)
        return b.copy(sp = minOf(sp0, b.height / lineH))
    }

    private fun textInBand(
        left: Float, width: Float, bandTop: Float, bandBottom: Float, desiredCenterY: Float,
        capSp: Float, minSp: Float, sample: String, medium: Boolean,
        w: Float, h: Float, fontScale: Float, m: TextWidth,
    ): Box {
        val sp0 = fitSp(sample, capSp, width, minSp, medium, m)
        return placeSp(left, width, bandTop, bandBottom, desiredCenterY, sp0, fontScale, w, h)
    }

    private fun fixedBox(left: Float, width: Float, top: Float, height: Float, sp: Float, w: Float, h: Float): Box {
        val bw = width.coerceIn(1f, w)
        val bh = height.coerceIn(1f, h)
        return Box(left.coerceIn(0f, w - bw), top.coerceIn(0f, h - bh), bw, bh, sp)
    }

    // В чипе горизонтальные поля по 10dp: ширина и высота коробки оставляют тексту место с запасом
    private fun chip(
        left: Float, maxWidth: Float, centerY: Float, height: Float, capSp: Float,
        text: String, w: Float, h: Float, fontScale: Float, m: TextWidth,
    ): Box {
        val maxW = maxWidth.coerceAtLeast(8f)
        val pad = 20f
        val spFit = fitSp(text, capSp, maxW - pad - 1f, 4f, true, m)
        val spLine = (height / (TEXT_LINE_RATIO * fontScale.coerceIn(0.8f, 3f))).coerceAtLeast(1f)
        var sp = minOf(spFit, spLine)
        var textW = m.dp(text, sp, true)
        val minBoxW = minOf(18f, maxW)
        val bw0 = (textW + pad + 2f).coerceIn(minBoxW, maxW)
        val innerW = (bw0 - pad).coerceAtLeast(2f)
        if (textW > innerW) {
            sp = (sp * innerW / textW).coerceAtLeast(2f)
            textW = m.dp(text, sp, true)
        }
        val bw = (textW + pad + 1f).coerceIn(minBoxW, maxW)
        return fixedBox(left, bw, centerY - height / 2f, height, sp, w, h)
    }

    fun compute(
        layout: Layout,
        w0: Float,
        h0: Float,
        hasRefresh: Boolean,
        nameText: String,
        pingText: String,
        statusText: String,
        clockSample: String,
        m: TextWidth,
        fontScale: Float = 1f,
    ): Content {
        val w = w0.coerceAtLeast(16f)
        val h = h0.coerceAtLeast(16f)
        return when (layout) {
            Layout.GLASS -> glass(w, h, hasRefresh, nameText, pingText, statusText, fontScale, m)
            Layout.TALL -> tall(w, h, hasRefresh, nameText, pingText, statusText, fontScale, m)
            Layout.COLUMN -> column(w, h, nameText, pingText, statusText, fontScale, m)
            Layout.STRIP -> strip(w, h, nameText, pingText, statusText, fontScale, m)
            Layout.SHORT -> short(w, h, nameText, pingText, statusText, fontScale, m)
            Layout.PLAQUE -> plaque(w, h, nameText, pingText, statusText, clockSample, fontScale, m)
            Layout.DROP -> {
                val b = Box(0f, 0f, w, h, 0f)
                Content(b, b, b, b, b, 40f, b)
            }
        }
    }

    private fun glass(w: Float, h: Float, hasRefresh: Boolean, nameText: String, pingText: String, statusText: String, fontScale: Float, m: TextWidth): Content {
        val waterMeanY = 0.58f * h
        val btnSize = (w * 48f / 162f).coerceIn(24f, 60f).coerceAtMost((h - 72f).coerceAtLeast(16f))
        val pingH = (btnSize * 28f / 48f).coerceAtMost(btnSize).coerceIn(10f, 30f)
        val rowHalf = btnSize / 2f
        val minCenter = 62f + rowHalf
        val maxCenter = h - rowHalf - 6f
        val bottomCenter = if (minCenter <= maxCenter) {
            (waterMeanY + btnSize * 0.51f).coerceIn(minCenter, maxCenter)
        } else {
            (h - rowHalf - 6f).coerceAtLeast(rowHalf)
        }
        val btn = fixedBox(w - (w * 9f / 162f).coerceIn(8f, 14f) - btnSize, btnSize, bottomCenter - btnSize / 2f, btnSize, 0f, w, h)

        val pingLeft = (w * 10f / 162f).coerceIn(6f, 12f)
        val pingMaxW = (btn.left - pingLeft - 8f).coerceAtLeast(8f)
        val ping = chip(pingLeft, pingMaxW, bottomCenter, pingH, 13f, pingText, w, h, fontScale, m)

        val bandTop = 36f
        val bandBottom = minOf(minOf(btn.top, ping.top), waterMeanY).coerceAtLeast(bandTop + 4f)
        val clockW = (w - 24f).coerceAtLeast(12f)
        val clock = textInBand(12f, clockW, bandTop, bandBottom, waterMeanY - 30f, 32f, 6f, TIMER_SAMPLE, false, w, h, fontScale, m)
        val status = textInBand(12f, clockW, bandTop, bandBottom, clock.centerY, 16f, 7f, statusText, false, w, h, fontScale, m)

        val refresh = fixedBox(w - 42f, 32f, 8f, 28f, 0f, w, h)
        val nameRight = if (hasRefresh) refresh.left - 4f else w - 12f
        val nameW = (nameRight - 12f).coerceAtLeast(8f).coerceAtMost(w - 12f)
        val nameSp = minOf(fitSp(nameText, 15f, nameW, 10f, true, m), 26f / (TEXT_LINE_RATIO * fontScale.coerceIn(0.8f, 3f)))
        val name = fixedBox(12f, nameW, 10f, 26f, nameSp, w, h)
        return Content(name, status, clock, ping, btn, btnSize * (29f / 48f), refresh)
    }

    private fun tall(w: Float, h: Float, hasRefresh: Boolean, nameText: String, pingText: String, statusText: String, fontScale: Float, m: TextWidth): Content {
        val waterMeanY = 0.58f * h
        val ping = chip(8f, w - 16f, waterMeanY - 29f, 28f, 13f, pingText, w, h, fontScale, m)
        val centeredPing = ping.copy(left = ((w - ping.width) / 2f).coerceIn(0f, w - ping.width))

        val btnBandTop = centeredPing.bottom + 2f
        val btnSize0 = (w * 68f / 162f).coerceIn(32f, 84f).coerceAtMost(w - 8f).coerceAtMost(h * 0.38f)
        val btnSize = btnSize0.coerceAtMost((h - btnBandTop - 10f).coerceAtLeast(20f))
        val minBtnTop = btnBandTop + 2f
        val maxBtnTop = (h - btnSize - 8f).coerceAtLeast(minBtnTop)
        val desiredBtnCenter = waterMeanY + (h - waterMeanY) * 0.48f
        val btnTop = (desiredBtnCenter - btnSize / 2f).coerceIn(minBtnTop, maxBtnTop)
        val btn = fixedBox((w - btnSize) / 2f, btnSize, btnTop, btnSize, 0f, w, h)

        val clockBandTop = 38f
        val clockBandBottom = centeredPing.top.coerceAtLeast(clockBandTop + 4f)
        val clockW = (w - 16f).coerceAtLeast(12f)
        val clockCap = (w * 42f / 162f).coerceIn(20f, 44f)
        val clock = textInBand(8f, clockW, clockBandTop, clockBandBottom, clockBandTop + (clockBandBottom - clockBandTop) * 0.42f, clockCap, 6f, TIMER_SAMPLE, false, w, h, fontScale, m)
        val status = textInBand(8f, clockW, clockBandTop, clockBandBottom, clock.centerY, 16f, 7f, statusText, false, w, h, fontScale, m)

        val refresh = fixedBox(w - 42f, 32f, 8f, 28f, 0f, w, h)
        val nameRight = if (hasRefresh) refresh.left - 4f else w - 12f
        val nameW = (nameRight - 12f).coerceAtLeast(8f).coerceAtMost(w - 12f)
        val nameSp = minOf(fitSp(nameText, 15f, nameW, 10f, true, m), 26f / (TEXT_LINE_RATIO * fontScale.coerceIn(0.8f, 3f)))
        val name = fixedBox(12f, nameW, 10f, 26f, nameSp, w, h)
        return Content(name, status, clock, centeredPing, btn, btnSize * (40f / 68f), refresh)
    }

    private fun column(w: Float, h: Float, nameText: String, pingText: String, statusText: String, fontScale: Float, m: TextWidth): Content {
        val btnSize = (w * 42f / 60f).coerceIn(26f, 46f).coerceAtMost(h * 0.27f).coerceAtMost(w - 6f)
        val desiredBtnCenter = 31f + (h - 31f) * 0.75f
        val btnTop = (desiredBtnCenter - btnSize / 2f).coerceIn(0f, (h - btnSize - 8f).coerceAtLeast(0f))
        val btn = fixedBox((w - btnSize) / 2f, btnSize, btnTop, btnSize, 0f, w, h)

        val pingMaxW = (w - 6f).coerceAtLeast(10f)
        val pingBandBottom = (btn.top - 3f).coerceAtLeast(34f)
        val desiredPingCenter = 31f + (h - 31f) * 3f / 8f
        val rawPing = chip(4f, pingMaxW, desiredPingCenter, 28f, 13f, pingText, w, h, fontScale, m)
        val placedPing = place((w - rawPing.width) / 2f, rawPing.width, 32f, pingBandBottom, desiredPingCenter, rawPing.height, rawPing.sp, w, h)
        val ping = placedPing.copy(sp = minOf(rawPing.sp, placedPing.height / (TEXT_LINE_RATIO * fontScale.coerceIn(0.8f, 3f))))

        val bandTop = 31f
        val bandBottom = ping.top.coerceAtLeast(bandTop + 2f)
        val clockW = (w - 6f).coerceAtLeast(10f)
        val clock = textInBand(3f, clockW, bandTop, bandBottom, 31f + (h - 31f) / 8f, 18f, 6f, TIMER_SAMPLE, false, w, h, fontScale, m)
        val status = textInBand(3f, clockW, bandTop, bandBottom, clock.centerY, 13f, 5f, statusText, false, w, h, fontScale, m)

        val name = textInBand(2f, w - 4f, 8f, 30f, 19f, 17f, 10f, nameText, false, w, h, fontScale, m)
        val refresh = fixedBox(0f, 1f, 0f, 1f, 0f, w, h)
        return Content(name, status, clock, ping, btn, btnSize * (25f / 42f), refresh)
    }

    private fun strip(w: Float, h: Float, nameText: String, pingText: String, statusText: String, fontScale: Float, m: TextWidth): Content {
        val btnSize = (h * 0.70f).coerceIn(24f, 48f).coerceAtMost((h - 8f).coerceAtLeast(16f)).coerceAtMost(w * 0.36f)
        val btnLeft = (h * 0.10f).coerceIn(4f, 12f)
        val btn = fixedBox(btnLeft, btnSize, (h - btnSize) / 2f, btnSize, 0f, w, h)

        val lStart = btn.left + btnSize + 4f
        val availW = (w - lStart - 6f).coerceAtLeast(8f)
        val midY = h / 2f
        val r1Top = (midY - 20.67f).coerceAtLeast(2f).coerceAtMost(midY)
        val r2Bot = (h - 3f).coerceAtLeast(midY)
        val flagW = minOf(18f, availW)
        val clockLeft = lStart + flagW + 6f
        val clockW = (w - 6f - clockLeft).coerceAtLeast(6f)
        val clock = textInBand(clockLeft, clockW, r1Top, midY, midY - 10f, 14f, 5f, TIMER_SAMPLE, false, w, h, fontScale, m)
        val name = textInBand(lStart, flagW, r1Top, midY, midY - 10f, 14f, 9f, nameText, false, w, h, fontScale, m)

        val ping = textInBand(lStart, availW, midY, r2Bot, midY + 10f, 13f, 6f, pingText, false, w, h, fontScale, m)
        val status = textInBand(lStart, availW, midY, r2Bot, midY + 10f, 13f, 7f, statusText, false, w, h, fontScale, m)
        val refresh = fixedBox(0f, 1f, 0f, 1f, 0f, w, h)
        return Content(name, status, clock, ping, btn, btnSize * (25f / 42f), refresh)
    }

    private fun short(w: Float, h: Float, nameText: String, pingText: String, statusText: String, fontScale: Float, m: TextWidth): Content {
        val btnSize = (h * 48f / 68f).coerceIn(24f, 52f).coerceAtMost((h - 8f).coerceAtLeast(16f)).coerceAtMost(w * 0.3f)
        val btnLeft = (h * 10f / 68f).coerceIn(5f, 14f)
        val btn = fixedBox(btnLeft, btnSize, (h - btnSize) / 2f, btnSize, 0f, w, h)

        val lStart = btn.left + btnSize + 10f
        val right = w - 8f
        val availW = (right - lStart).coerceAtLeast(10f)
        val midY = h / 2f
        val r1Top = (midY - 21.67f).coerceAtLeast(2f).coerceAtMost(midY)
        val r2Bot = (h - 3f).coerceAtLeast(midY)
        val name = textInBand(lStart, availW, r1Top, midY, r1Top + 11f, 15f, 10f, nameText, true, w, h, fontScale, m)

        val pingMaxW = (availW * 0.52f).coerceAtLeast(12f)
        val pingSp0 = fitSp(pingText, 13f, (pingMaxW - 4f).coerceAtLeast(6f), 6f, true, m)
        val pingW = (m.dp(pingText, pingSp0, true) + 4f).coerceIn(minOf(24f, pingMaxW), pingMaxW)
        val pingLeft = (right - pingW).coerceAtLeast(lStart)
        val ping = placeSp(pingLeft, (right - pingLeft).coerceAtLeast(6f), midY, r2Bot, midY + 10f, pingSp0, fontScale, w, h)

        val clockW = (ping.left - 3f - lStart).coerceAtLeast(6f)
        val clock = textInBand(lStart, clockW, midY, r2Bot, midY + 10f, 14f, 6f, TIMER_SAMPLE, false, w, h, fontScale, m)
        val status = textInBand(lStart, availW, midY, r2Bot, midY + 10f, 13f, 7f, statusText, false, w, h, fontScale, m)
        val refresh = fixedBox(0f, 1f, 0f, 1f, 0f, w, h)
        return Content(name, status, clock, ping, btn, btnSize * (29f / 48f), refresh)
    }

    private fun plaque(w: Float, h: Float, nameText: String, pingText: String, statusText: String, clockSample: String, fontScale: Float, m: TextWidth): Content {
        val btnSize = (h * 48f / 76f).coerceIn(24f, 52f).coerceAtMost((h - 8f).coerceAtLeast(16f)).coerceAtMost(w * 0.3f)
        val btnLeft = (h * 10f / 76f).coerceIn(5f, 14f)
        val btn = fixedBox(btnLeft, btnSize, (h - btnSize) / 2f, btnSize, 0f, w, h)

        val lStart = btn.left + btnSize + 10f
        val right = w - 12f
        val maxChipW = (right - lStart - 24f).coerceAtLeast(24f)
        val chipH = (h * 28f / 76f).coerceIn(20f, 30f)
        val rawPing = chip(0f, maxChipW, h / 2f, chipH, 13f, pingText, w, h, fontScale, m)
        val ping = fixedBox(right - rawPing.width, rawPing.width, h / 2f - chipH / 2f, chipH, rawPing.sp, w, h)

        val midW = (ping.left - 6f - lStart).coerceAtLeast(6f).coerceAtMost((right - lStart).coerceAtLeast(6f))
        val midY = h / 2f
        val r1Top = (midY - 21.67f).coerceAtLeast(2f).coerceAtMost(midY)
        val r2Bot = (h - 3f).coerceAtLeast(midY)
        val name = textInBand(lStart, midW, r1Top, midY, r1Top + 11f, 15f, 10f, nameText, true, w, h, fontScale, m)
        val clock = textInBand(lStart, midW, midY, r2Bot, midY + 10f, 14f, 6f, clockSample, false, w, h, fontScale, m)
        val status = textInBand(lStart, (right - lStart).coerceAtLeast(6f), midY, r2Bot, midY + 10f, 14f, 7f, statusText, false, w, h, fontScale, m)
        val refresh = fixedBox(0f, 1f, 0f, 1f, 0f, w, h)
        return Content(name, status, clock, ping, btn, btnSize * (29f / 48f), refresh)
    }
}
