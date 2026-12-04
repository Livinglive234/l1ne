package com.livenet.l1ne.sip

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import com.livenet.l1ne.MainActivity
import com.livenet.l1ne.R

/** Where a tap on a notification takes you. */
sealed class Nav {
    data class Thread(val accountID: String, val peer: String) : Nav()
    object Recents : Nav()
    object Voicemail : Nav()
}

/**
 * The notifications for what arrives while L1ne is not on screen: a chat message, new voicemail and a missed call (calls themselves are CallNotifications). They are shown only when L1ne
 * is in the background: with it open, the screen already shows it. A push wake-up (docs/PUSH.md) makes these arrive on a sleeping phone: it registers L1ne again, and the PBX delivers
 * the message or the voicemail notice, which ends here.
 */
object Alerts {
    const val MESSAGES = "l1ne_messages"; const val VOICEMAIL = "l1ne_voicemail"; const val MISSED = "l1ne_missed"
    private const val ID_VOICEMAIL = 4100; private const val ID_MISSED = 4101

    fun channels(ctx: Context) {
        val nm = ctx.getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(NotificationChannel(MESSAGES, "Messages", NotificationManager.IMPORTANCE_HIGH).apply { description = "New chat messages" })
        nm.createNotificationChannel(NotificationChannel(VOICEMAIL, "Voicemail", NotificationManager.IMPORTANCE_DEFAULT).apply { description = "New voicemail" })
        nm.createNotificationChannel(NotificationChannel(MISSED, "Missed calls", NotificationManager.IMPORTANCE_DEFAULT).apply { description = "Calls you did not answer" })
    }

    private fun open(ctx: Context, nav: Nav, code: Int): PendingIntent {
        val i = Intent(ctx, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP).putExtra("l1ne_nav", when (nav) { is Nav.Thread -> "thread"; Nav.Recents -> "recents"; Nav.Voicemail -> "voicemail" })
        if (nav is Nav.Thread) i.putExtra("l1ne_account", nav.accountID).putExtra("l1ne_peer", nav.peer)
        return PendingIntent.getActivity(ctx, code, i, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
    }
    private fun show(ctx: Context, id: Int, n: Notification) { runCatching { NotificationManagerCompat.from(ctx).notify(id, n) } }       // refused without the notification permission: nothing to do

    /** A chat message. One notification per conversation, so a second message from the same person replaces the first (with both texts when they fit). */
    fun message(ctx: Context, accountID: String, peer: String, name: String, text: String) {
        val n = NotificationCompat.Builder(ctx, MESSAGES).setSmallIcon(R.drawable.ic_stat_l1ne).setContentTitle(name).setContentText(text)
            .setStyle(NotificationCompat.BigTextStyle().bigText(text)).setCategory(Notification.CATEGORY_MESSAGE).setAutoCancel(true)
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE).setPublicVersion(publicVersion(ctx, MESSAGES, "New message"))    // the lock screen shows no sender and no text
            .setContentIntent(open(ctx, Nav.Thread(accountID, peer), (accountID + peer).hashCode())).build()
        show(ctx, (accountID + peer).hashCode(), n)
    }
    private fun publicVersion(ctx: Context, channel: String, title: String) = NotificationCompat.Builder(ctx, channel).setSmallIcon(R.drawable.ic_stat_l1ne).setContentTitle(title).build()
    fun cancelMessages(ctx: Context, accountID: String, peer: String) { NotificationManagerCompat.from(ctx).cancel((accountID + peer).hashCode()) }

    /** New voicemail: how many are waiting. 0 takes the notice away. */
    fun voicemail(ctx: Context, count: Int) {
        if (count <= 0) { NotificationManagerCompat.from(ctx).cancel(ID_VOICEMAIL); return }
        val n = NotificationCompat.Builder(ctx, VOICEMAIL).setSmallIcon(R.drawable.ic_stat_l1ne).setContentTitle(if (count == 1) "New voicemail" else "$count new voicemails")
            .setAutoCancel(true).setOnlyAlertOnce(true).setContentIntent(open(ctx, Nav.Voicemail, ID_VOICEMAIL)).build()
        show(ctx, ID_VOICEMAIL, n)
    }

    /** A missed call, with the caller's name or number when L1ne saw the call, or just "Missed call" when only the PBX's push said so (a push carries no caller). */
    fun missed(ctx: Context, who: String?) {
        val n = NotificationCompat.Builder(ctx, MISSED).setSmallIcon(R.drawable.ic_stat_l1ne).setContentTitle("Missed call").apply { if (who != null) setContentText(who) }
            .setCategory(Notification.CATEGORY_MISSED_CALL).setAutoCancel(true)
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE).setPublicVersion(publicVersion(ctx, MISSED, "Missed call")).setContentIntent(open(ctx, Nav.Recents, ID_MISSED)).build()
        show(ctx, if (who != null) (ID_MISSED + who.hashCode()) else ID_MISSED, n)
    }
    fun cancelMissed(ctx: Context) { NotificationManagerCompat.from(ctx).cancel(ID_MISSED) }
}
