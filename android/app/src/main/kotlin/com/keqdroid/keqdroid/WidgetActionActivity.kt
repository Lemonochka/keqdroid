package com.keqdroid.keqdroid

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.os.Bundle
import io.flutter.plugin.common.MethodChannel

class WidgetActionActivity : Activity() {
    companion object {
        internal var channel: MethodChannel? = null

        fun intent(context: Context, action: String, target: String) =
            Intent(context, WidgetActionActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                .setAction("$action:$target")
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        try {
            val action = intent.action ?: return
            if (savedInstanceState != null || !isWidgetAction(action)) return
            val bridge = channel
            if (bridge == null) {
                startActivity(MainActivity.launchActionIntent(this, action))
            } else {
                bridge.invokeMethod("onWidgetAction", action)
            }
        } finally {
            finish()
        }
    }
}

internal fun isWidgetAction(action: String): Boolean =
    (action.startsWith("${MainActivity.WIDGET_PING}:") || action.startsWith("${MainActivity.WIDGET_REFRESH}:")) &&
        action.substringAfter(':').isNotBlank()
