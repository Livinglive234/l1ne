package com.livenet.l1ne.push

/** The build without Google's libraries (the default): no FCM. UnifiedPush works on every phone, with or without Google services. */
object FcmBridge {
    const val available = false
    fun token(ctx: android.content.Context, done: (String?) -> Unit) = done(null)
}

/** Declared in the manifest by both builds; only the Google build does anything with it. */
class FcmService : android.app.Service() { override fun onBind(i: android.content.Intent?): android.os.IBinder? = null }
