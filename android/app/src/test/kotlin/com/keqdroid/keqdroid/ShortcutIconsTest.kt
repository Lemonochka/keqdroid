package com.keqdroid.keqdroid

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.AdaptiveIconDrawable
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import java.io.File

// ColorOS рисует ярлыки кнопками без подписей: различить их можно только по значку
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class ShortcutIconsTest {
    private fun draw(res: Int, monochrome: Boolean = false): Bitmap {
        val icon = RoboSession.context.getDrawable(res)!!
        val shown = if (monochrome) (icon as AdaptiveIconDrawable).monochrome!! else icon
        val out = Bitmap.createBitmap(SIZE, SIZE, Bitmap.Config.ARGB_8888)
        shown.setBounds(0, 0, SIZE, SIZE)
        shown.draw(Canvas(out))
        System.getenv("SHORTCUT_ICONS_OUT")?.let { dir ->
            val name = RoboSession.context.resources.getResourceEntryName(res)
            File(dir, "$name-$monochrome.png").outputStream().use {
                out.compress(Bitmap.CompressFormat.PNG, 100, it)
            }
        }
        return out
    }

    private fun differing(a: Bitmap, b: Bitmap): Double {
        var n = 0
        for (x in 0 until SIZE) for (y in 0 until SIZE) if (a.getPixel(x, y) != b.getPixel(x, y)) n++
        return n.toDouble() / (SIZE * SIZE)
    }

    @Test
    @Config(sdk = [34])
    fun `connect and disconnect are told apart in colour and in one tint`() {
        assertTrue(
            differing(draw(R.drawable.ic_shortcut_connect), draw(R.drawable.ic_shortcut_disconnect)) > 0.3,
        )
        assertTrue(
            differing(
                draw(R.drawable.ic_shortcut_connect, monochrome = true),
                draw(R.drawable.ic_shortcut_disconnect, monochrome = true),
            ) > 0.05,
        )
    }

    private companion object {
        const val SIZE = 192
    }
}
