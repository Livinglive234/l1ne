package com.livenet.l1ne.sip

import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.IBinder
import androidx.core.app.NotificationManagerCompat
import com.livenet.l1ne.L1neApplication

/** Keeps L1ne's process and registrations alive in the background, with a small notification, so calls reach you while the app is closed. */
class KeepAliveService : Service() {
    override fun onBind(i: Intent?): IBinder? = null
    override fun onCreate() { super.onCreate(); running = true }
    override fun onDestroy() { running = false; super.onDestroy() }
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val app = application as L1neApplication
        app.engine.start(); app.engine.registerMissing()
        val call = app.engine.currentCall
        val n = CallNotifications.service(this, call?.let { app.engine.displayName(it.id) }, call?.id, always = app.settings.keepAlive)
        // ServiceCompat, not Service.startForeground(id, n, type): that three-argument form does not exist before Android 10, so on
        // Android 8 and 9 the call threw (and was swallowed), the service never went foreground, and Android killed the app for it.
        val type = ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE or (if (call != null) ServiceInfo.FOREGROUND_SERVICE_TYPE_PHONE_CALL else 0)
        runCatching { androidx.core.app.ServiceCompat.startForeground(this, NOTE, n, type) }
            .onFailure { runCatching { androidx.core.app.ServiceCompat.startForeground(this, NOTE, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE) } }
            .onFailure { runCatching { startForeground(NOTE, n) } }
        return START_STICKY
    }
    companion object {
        private const val NOTE = 4002
        fun start(ctx: Context) { runCatching { ctx.startForegroundService(Intent(ctx, KeepAliveService::class.java)) } }
        /** True while the service is running (tests read this). */
        @Volatile var running = false
        /** A push wake-up keeps it up until this time (milliseconds since the epoch), so the call or message that follows can arrive. */
        @Volatile var wakeUntil = 0L
        /** Brings the service in line with what is needed: it runs while "Keep L1ne connected" is on, while a call is live, and for the few seconds after a push wake-up, and otherwise it is stopped.
         *  (Starting it unconditionally after every call left its notification on for good, as if the setting had switched itself back on.) */
        fun update(ctx: Context) {
            val app = ctx.applicationContext as L1neApplication
            val keep = app.settings.keepAlive && app.store.accounts.value.isNotEmpty()
            if (keep || app.engine.calls.value.isNotEmpty() || System.currentTimeMillis() < wakeUntil) start(ctx) else stop(ctx)
        }
        fun stop(ctx: Context) { ctx.stopService(Intent(ctx, KeepAliveService::class.java)) }
        /** Refresh the notification (a call began or ended). */
    }
}
