package com.livenet.l1ne.push

import com.google.firebase.FirebaseApp
import com.google.firebase.FirebaseOptions
import com.google.firebase.messaging.FirebaseMessaging
import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage
import com.livenet.l1ne.BuildConfig
import com.livenet.l1ne.L1neApplication

/** The Google build (./gradlew -Pl1ne.fcm=true ...): FCM through Firebase Cloud Messaging, started from the project values given as Gradle properties (no google-services file). */
object FcmBridge {
    val available get() = BuildConfig.FCM_PROJECT_ID.isNotEmpty() && BuildConfig.FCM_APP_ID.isNotEmpty() && BuildConfig.FCM_API_KEY.isNotEmpty()
    private fun init(ctx: android.content.Context) {
        if (FirebaseApp.getApps(ctx).isEmpty()) FirebaseApp.initializeApp(ctx, FirebaseOptions.Builder().setApplicationId(BuildConfig.FCM_APP_ID).setApiKey(BuildConfig.FCM_API_KEY)
            .setProjectId(BuildConfig.FCM_PROJECT_ID).setGcmSenderId(BuildConfig.FCM_SENDER_ID).build())
    }
    fun token(ctx: android.content.Context, done: (String?) -> Unit) {
        if (!available) return done(null)
        runCatching { init(ctx); FirebaseMessaging.getInstance().token.addOnCompleteListener { done(if (it.isSuccessful) it.result else null) } }.onFailure { done(null) }
    }
}

/** FCM delivers a data-only message for a call (the relay sends a call id and nothing else) and sometimes a new token. */
class FcmService : FirebaseMessagingService() {
    private val push get() = (application as L1neApplication).push
    override fun onNewToken(token: String) { if (push.transport == PushTransport.FCM) push.onAddress(token) }
    override fun onMessageReceived(message: RemoteMessage) { push.onWake(Push.eventOf(message.data)) }
}
