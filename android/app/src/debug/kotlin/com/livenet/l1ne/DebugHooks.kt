package com.livenet.l1ne

import android.app.Activity
import android.content.Intent

/** Debug builds only (this file is not in release builds; see src/release for the empty version). tests/mock/run-ui-goclear.sh starts the app with `--es l1ne_seed mock-zrtp`:
 *  one live account on the mock PBX (this computer, as the emulator sees it), ZRTP with the switch to unencrypted allowed, and a call to 1001 a few seconds later. */
object DebugHooks {
    fun onStart(activity: Activity, intent: Intent, app: L1neApplication) {
        if (intent.getStringExtra("l1ne_seed") != "mock-zrtp") return
        val m = com.livenet.l1ne.core.Account(label = "Mock PBX", domain = "10.0.2.2", username = "7100", media = com.livenet.l1ne.core.Media.ZRTP, mediaMandatory = false, zrtpAllowClear = true, pushMode = com.livenet.l1ne.core.PushMode.NONE)
            .withTransport(com.livenet.l1ne.core.Transport.TCP)
        app.store.accounts.value.filter { it.label == "Mock PBX" }.forEach { app.store.remove(it.id) }
        app.store.save(m, "secret")
        app.engine.start(); app.engine.registerMissing()
        activity.window.decorView.postDelayed({ app.engine.call("1001", m) }, 3000)
    }
}
