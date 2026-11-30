package com.livenet.l1ne.push

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import com.livenet.l1ne.L1neApplication
import com.livenet.l1ne.core.Account
import com.livenet.l1ne.core.PushMode
import com.livenet.l1ne.core.RelayUrl
import com.livenet.l1ne.core.SipLog
import com.livenet.l1ne.sip.KeepAliveService
import kotlinx.coroutines.flow.MutableStateFlow
import java.util.concurrent.Executors

/** How this phone is reached: UnifiedPush (any phone, a distributor app such as ntfy brings the wake-ups) or FCM (Google services; only in the build that includes it). */
enum class PushTransport(val wire: String, val relayPlatform: String) { UNIFIEDPUSH("unifiedpush", "unifiedpush"), FCM("fcm", "fcm") }

/**
 * Push for incoming calls (docs/PUSH.md). The phone gets an endpoint (UnifiedPush) or a token (FCM); every account whose push mode is on is registered with its relay under that
 * address and gets a wake-up address and a secret for the PBX webhook or your own proxy. When a wake-up arrives L1ne registers again at once, and the call that follows rings as usual.
 */
class Push(private val app: L1neApplication) {
    private val prefs = app.getSharedPreferences("push", Context.MODE_PRIVATE)
    private val io = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    /** The transport this phone uses. In the Google edition Google's push, unless a UnifiedPush app was chosen on purpose; otherwise UnifiedPush (the only way without Google's libraries). */
    var transport: PushTransport
        get() = when (prefs.getString("transport", "")) {
            "unifiedpush" -> PushTransport.UNIFIEDPUSH
            else -> if (FcmBridge.available) PushTransport.FCM else PushTransport.UNIFIEDPUSH
        }
        set(v) { prefs.edit().putString("transport", v.wire).apply(); registerTransport() }

    /** The address this phone is reached at through the current transport, or "" until the distributor or Google has given one. */
    var address: String
        get() = prefs.getString("address.${transport.wire}", "") ?: ""
        private set(v) { prefs.edit().putString("address.${transport.wire}", v).apply() }

    /** The relay this build uses by default, and the one that always applies with FCM (only this project holds the Firebase key). */
    val defaultRelay: String get() = com.livenet.l1ne.BuildConfig.DEFAULT_RELAY
    /** Whether an account may name its own relay: only with UnifiedPush, which needs no key of ours. */
    val relayEditable: Boolean get() = transport == PushTransport.UNIFIEDPUSH
    /** The relay an account uses: ours with FCM; with UnifiedPush the one it names, else ours. Null when what it names is not usable. */
    fun relayFor(a: Account): String? {
        val custom = a.pushRelay.trim()
        return if (!relayEditable || custom.isEmpty()) RelayUrl.clean(defaultRelay, com.livenet.l1ne.BuildConfig.DEBUG) else RelayUrl.clean(custom, com.livenet.l1ne.BuildConfig.DEBUG)
    }

    /** Per account: what the Push section of the account editor says. */
    val status = MutableStateFlow<Map<String, String>>(emptyMap())
    private fun say(id: String, text: String) { status.value = status.value + (id to text) }

    /** Wake-ups seen since L1ne started (tests and the Settings screen read this), and what the last one was for ("call", "message", "voicemail" or "missed"). */
    val wakeups = MutableStateFlow(0); val lastEvent = MutableStateFlow("")

    // ---- the transport ----
    /** Asks the transport for this phone's address. UnifiedPush needs a distributor app (the first one is chosen when there is one and none was picked). */
    fun registerTransport() {
        when (transport) {
            PushTransport.UNIFIEDPUSH -> org.unifiedpush.android.connector.UnifiedPush.tryUseCurrentOrDefaultDistributor(app) { ok ->
                if (ok) org.unifiedpush.android.connector.UnifiedPush.register(app) else sync()
            }
            PushTransport.FCM -> FcmBridge.token(app) { t -> if (t != null) onAddress(t) }
        }
        sync()
    }
    fun distributors(): List<String> = org.unifiedpush.android.connector.UnifiedPush.getDistributors(app)
    fun distributor(): String? = org.unifiedpush.android.connector.UnifiedPush.getSavedDistributor(app)
    fun chooseDistributor(pkg: String) { org.unifiedpush.android.connector.UnifiedPush.saveDistributor(app, pkg); org.unifiedpush.android.connector.UnifiedPush.register(app) }

    /** The transport gave this phone a new address. Every account is registered (or updated) with it. */
    fun onAddress(a: String) { if (a != address) address = a; sync() }
    fun onUnregistered() { address = ""; sync() }

    // ---- the relay ----
    /** Brings every account in line with its push mode: registered with its relay when on (and the phone has an address), removed from it when off. */
    fun sync() = io.execute {
        for (a in app.store.accounts.value) runCatching { syncOne(a) }.onFailure { SipLog.add("[push] ${a.label.ifEmpty { a.username }}: ${it.message}") }
    }
    private fun syncOne(a: Account) {
        val relay = relayFor(a)
        val secret = app.store.secret("push.${a.id}")
        if (a.pushMode == PushMode.NONE || !app.settings.pushEnabled) {         // off for this account, or for the whole app
            if (a.pushId.isNotEmpty()) { if (relay != null && secret.isNotEmpty()) runCatching { RelayClient.delete(relay, a.pushId, secret) }; forget(a) }
            say(a.id, if (a.pushMode == PushMode.ON && !app.settings.pushEnabled) "Push is switched off for the whole app (Settings, Push)." else ""); return
        }
        if (relay == null) { say(a.id, "That is not a usable relay address (https, or your own network in a debug build)."); return }
        val addr = address
        if (addr.isEmpty()) { say(a.id, if (transport == PushTransport.UNIFIEDPUSH) "Install a push app (such as ntfy) and choose it in Settings, Push." else "Waiting for Google to give this phone a push address."); return }
        val known = prefs.getString("sent.${a.id}", "")
        val key = app.store.secret("pushkey.${a.id}").trim()
        if (key.isNotEmpty()) {                                                          // a PBX push key: the id and the secret are worked out from it
            if (!com.livenet.l1ne.core.PushKey.usable(key)) { say(a.id, "The PBX push key is too short (at least ${com.livenet.l1ne.core.PushKey.MIN_LENGTH} characters)."); return }
            syncDerived(a, relay, addr, key, secret, known ?: ""); return
        }
        if (prefs.getBoolean("derived.${a.id}", false) && a.pushId.isNotEmpty()) {          // the key was taken away: the record made from it goes, and the account gets its own
            if (secret.isNotEmpty()) runCatching { RelayClient.delete(relay, a.pushId, secret) }
            forget(a); prefs.edit().remove("derived.${a.id}").apply(); syncOne(app.store.account(a.id) ?: return); return
        }
        try {
            if (a.pushId.isEmpty() || secret.isEmpty()) {
                val r = RelayClient.register(relay, transport.relayPlatform, addr)
                app.store.putSecret("push.${a.id}", r.secret); prefs.edit().putString("sent.${a.id}", transport.wire + addr).apply()
                app.store.save(app.store.account(a.id)?.copy(pushId = r.pushId) ?: return, null)
            } else if (known != transport.wire + addr) {
                try { RelayClient.update(relay, a.pushId, secret, transport.relayPlatform, addr); prefs.edit().putString("sent.${a.id}", transport.wire + addr).apply() }
                catch (f: RelayClient.Failure) { if (!f.gone) throw f; forget(a); syncOne(app.store.account(a.id) ?: return); return }      // the relay lost it (purged after 60 days): a new record
            }
            say(a.id, "Registered. A call can wake this phone.")
        } catch (f: RelayClient.Failure) { say(a.id, f.text) }
    }
    /** The PBX-key mode: the id and the secret come from the key and the extension, not from the relay. The PBX computes the same two values, so its one hook reaches every extension. */
    private fun syncDerived(a: Account, relay: String, addr: String, key: String, stored: String, known: String) {
        val id = com.livenet.l1ne.core.PushKey.pushId(key, a.username); val sec = com.livenet.l1ne.core.PushKey.secret(key, a.username)
        try {
            if (a.pushId.isNotEmpty() && a.pushId != id && stored.isNotEmpty()) runCatching { RelayClient.delete(relay, a.pushId, stored) }          // the key or the extension changed: the old record goes
            if (a.pushId != id || stored != sec || known != transport.wire + addr) {
                RelayClient.registerChosen(relay, transport.relayPlatform, addr, id, sec)
                app.store.putSecret("push.${a.id}", sec); prefs.edit().putString("sent.${a.id}", transport.wire + addr).putBoolean("derived.${a.id}", true).apply()
                app.store.save(app.store.account(a.id)?.copy(pushId = id) ?: return, null)
            }
            say(a.id, "Registered. The PBX's push hook can wake this phone.")
        } catch (f: RelayClient.Failure) { say(a.id, f.text) }
    }
    private fun forget(a: Account) {
        app.store.putSecret("push.${a.id}", ""); prefs.edit().remove("sent.${a.id}").remove("derived.${a.id}").apply()
        app.store.account(a.id)?.let { app.store.save(it.copy(pushId = ""), null) }
    }
    /** The account is being removed: the relay forgets its record too. */
    fun removeAccount(a: Account) {
        val relay = relayFor(a); val secret = app.store.secret("push.${a.id}")
        if (a.pushId.isNotEmpty() && relay != null && secret.isNotEmpty()) io.execute { runCatching { RelayClient.delete(relay, a.pushId, secret) } }
        prefs.edit().remove("sent.${a.id}").remove("derived.${a.id}").apply(); app.store.putSecret("pushkey.${a.id}", "")
    }
    /** For the account editor: the wake-up address and the secret to put in the PBX webhook or your own proxy; null until the account is registered. */
    fun wakeInfo(a: Account): Pair<String, String>? {
        val relay = relayFor(a) ?: return null; val s = app.store.secret("push.${a.id}")
        return if (a.pushId.isNotEmpty() && s.isNotEmpty()) RelayUrl.wakeUrl(relay, a.pushId) to s else null
    }

    companion object {
        /** What a wake-up is for, from the relay's message ({"call_id": ..., "event": "message"}). Anything unreadable is a call, which is what every older relay sent. */
        fun eventOf(content: ByteArray?): String = runCatching { org.json.JSONObject(String(content ?: ByteArray(0))).optString("event", "call") }.getOrDefault("call").let { if (it in setOf("call", "message", "voicemail", "missed")) it else "call" }
        fun eventOf(data: Map<String, String>): String = data["event"].let { if (it in setOf("call", "message", "voicemail", "missed")) it!! else "call" }
    }
    // ---- a wake-up ----
    /** A wake-up arrived (from the distributor or from FCM). The relay sends no caller and no number, so there is nothing to read: L1ne registers again and the call that
     *  follows (the PBX holds it for a few seconds) rings like any other. */
    fun onWake(event: String = "call") {
        wakeups.value = wakeups.value + 1; lastEvent.value = event
        SipLog.add("[push] wake-up ($event)")
        val lock = (app.getSystemService(Context.POWER_SERVICE) as PowerManager).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "l1ne:wake").apply { setReferenceCounted(false); acquire(45_000) }
        main.post {
            app.engine.start()
            app.engine.refreshRegistrations()
            if (event == "missed" && app.settings.notifyMissed && !app.inForeground) com.livenet.l1ne.sip.Alerts.missed(app, null)         // all the PBX said: no caller, no number
            val window = if (event == "call") 40_000L else 25_000L
            KeepAliveService.wakeUntil = System.currentTimeMillis() + window
            KeepAliveService.start(app)                          // keeps the process (and the registration) up while the call rings, or while the message or the voicemail notice arrives
            main.postDelayed({
                KeepAliveService.update(app)                     // stops it again unless "Keep L1ne connected" is on or a call is live
                if (lock.isHeld) lock.release()
            }, window)
        }
    }
}
