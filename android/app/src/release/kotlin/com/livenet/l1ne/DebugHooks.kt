package com.livenet.l1ne

import android.app.Activity
import android.content.Intent

/** Release builds: nothing. The debug version (src/debug) seeds a test account for tests/mock/run-ui-goclear.sh. */
object DebugHooks {
    @Suppress("UNUSED_PARAMETER")
    fun onStart(activity: Activity, intent: Intent, app: L1neApplication) {}
}
