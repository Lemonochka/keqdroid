package com.keqdroid.keqdroid

import android.content.res.Configuration
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class WatchModeTest {
    @Test
    fun `detects Wear OS via watch hardware feature even when uiMode reports normal notnight`() {
        assertTrue(
            isWatchMode(
                uiMode = Configuration.UI_MODE_TYPE_NORMAL or Configuration.UI_MODE_NIGHT_NO,
                currentModeType = Configuration.UI_MODE_TYPE_NORMAL,
                hasWatchFeature = true,
            ),
        )
    }

    @Test
    fun `detects Wear OS via UI_MODE_TYPE_WATCH when night bit is undefined or no`() {
        assertTrue(
            isWatchMode(
                uiMode = Configuration.UI_MODE_TYPE_WATCH or Configuration.UI_MODE_NIGHT_UNDEFINED,
                currentModeType = null,
                hasWatchFeature = false,
            ),
        )
        assertTrue(
            isWatchMode(
                uiMode = Configuration.UI_MODE_TYPE_NORMAL or Configuration.UI_MODE_NIGHT_NO,
                currentModeType = Configuration.UI_MODE_TYPE_WATCH,
                hasWatchFeature = false,
            ),
        )
    }

    @Test
    fun `does not treat phone or television as watch`() {
        assertFalse(
            isWatchMode(
                uiMode = Configuration.UI_MODE_TYPE_NORMAL or Configuration.UI_MODE_NIGHT_YES,
                currentModeType = Configuration.UI_MODE_TYPE_NORMAL,
                hasWatchFeature = false,
            ),
        )
        assertFalse(
            isWatchMode(
                uiMode = Configuration.UI_MODE_TYPE_TELEVISION or Configuration.UI_MODE_NIGHT_YES,
                currentModeType = Configuration.UI_MODE_TYPE_TELEVISION,
                hasWatchFeature = false,
            ),
        )
    }
}
