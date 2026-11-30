package com.livenet.l1ne

import android.app.Application
import kotlinx.coroutines.launch
import com.livenet.l1ne.data.AccountStore
import com.livenet.l1ne.sip.SipEngine

class L1neApplication : Application() {
    lateinit var store: AccountStore
    lateinit var engine: SipEngine
    lateinit var callLog: com.livenet.l1ne.data.CallLogStore
    lateinit var contacts: com.livenet.l1ne.data.ContactsStore
    lateinit var messages: com.livenet.l1ne.data.MessageStore
    lateinit var directories: com.livenet.l1ne.data.DirectoryStore
    lateinit var dirSync: com.livenet.l1ne.data.DirectorySync
    /** For work that must finish even when the screen that started it closes (a dialog's own scope is cancelled with it): the first contact sync after a setup code is scanned. */
    val appScope = kotlinx.coroutines.CoroutineScope(kotlinx.coroutines.SupervisorJob() + kotlinx.coroutines.Dispatchers.Main.immediate)
    lateinit var telecom: com.livenet.l1ne.sip.CallTelecom
    /** A sip: link opened from another app: the Keypad tab shows it, ready to call. It never dials by itself. */
    /** A setup link (https, l1ne-config: or linphone-config:) opened from another app: L1ne shows what it contains and asks before adding anything. */
    val pendingSetup = kotlinx.coroutines.flow.MutableStateFlow<String?>(null)
    val pendingDial = kotlinx.coroutines.flow.MutableStateFlow<String?>(null)
    /** "sip:7001@pbx.example.com;transport=tls" -> "7001" when that is one of your servers, else "7001@pbx.example.com". */
    fun dialTarget(uri: android.net.Uri): String? {
        var t = uri.toString().replaceFirst(Regex("^sips?:", RegexOption.IGNORE_CASE), "")
        t = runCatching { java.net.URLDecoder.decode(t, "UTF-8") }.getOrDefault(t).substringBefore(';').substringBefore('?').trim()
        if (t.isEmpty()) return null
        val p = t.split('@', limit = 2)
        if (p.size == 2 && store.accounts.value.any { it.domain.equals(p[1].substringBefore(':'), true) }) return p[0]
        return t
    }
    lateinit var settings: com.livenet.l1ne.data.AppSettings
    lateinit var push: com.livenet.l1ne.push.Push
    /** True while one of L1ne's screens is on show: notifications for messages, voicemail and missed calls are only for when it is not. */
    @Volatile var inForeground = false; private var started = 0
    /** A tap on a notification: the screen it asks for (L1neApp opens it, then clears this). */
    val pendingNav = kotlinx.coroutines.flow.MutableStateFlow<com.livenet.l1ne.sip.Nav?>(null)
    /** Takes an account out for good: its registration, its chats and call history on this phone, and the account itself.
     *  The editor and the swipe in the Accounts list both end here, so they always do the same thing. */
    /** Takes an account out for good: its registration, chats and call history, the contacts and directory sources it brought in (its vCard link, CardDAV or LDAP), and the account itself. */
    fun removeAccountCompletely(id: String) {
        store.account(id)?.let { push.removeAccount(it) }
        engine.unregister(id); messages.removeAccount(id); callLog.removeAccount(id)
        directories.sources.value.filter { it.accountID == id }.forEach { contacts.deleteSource(it.tag); directories.remove(it.id) }
        contacts.removeImports(id)
        store.remove(id)
    }

    override fun onCreate() {
        super.onCreate()
        settings = com.livenet.l1ne.data.AppSettings(this); callLog = com.livenet.l1ne.data.CallLogStore(this); contacts = com.livenet.l1ne.data.ContactsStore(this); messages = com.livenet.l1ne.data.MessageStore(this)
        store = AccountStore(this); engine = SipEngine(this, store, settings)
        directories = com.livenet.l1ne.data.DirectoryStore(this, store); dirSync = com.livenet.l1ne.data.DirectorySync(directories, contacts, store)
        telecom = com.livenet.l1ne.sip.CallTelecom(this); telecom.register(); com.livenet.l1ne.sip.CallNotifications.channels(this)
        engine.telecom = telecom; engine.contactResolver = { u, d -> contacts.name(u, d) }
        engine.callLog = callLog; engine.messages = messages
        push = com.livenet.l1ne.push.Push(this)
        com.livenet.l1ne.sip.Alerts.channels(this); engine.isForeground = { inForeground }
        registerActivityLifecycleCallbacks(object : android.app.Application.ActivityLifecycleCallbacks {
            override fun onActivityStarted(activity: android.app.Activity) { started++; inForeground = true; com.livenet.l1ne.sip.Alerts.cancelMissed(this@L1neApplication) }
            override fun onActivityStopped(activity: android.app.Activity) { started = maxOf(0, started - 1); inForeground = started > 0 }
            override fun onActivityCreated(a: android.app.Activity, s: android.os.Bundle?) {}
            override fun onActivityResumed(a: android.app.Activity) {}
            override fun onActivityPaused(a: android.app.Activity) {}
            override fun onActivitySaveInstanceState(a: android.app.Activity, s: android.os.Bundle) {}
            override fun onActivityDestroyed(a: android.app.Activity) {}
        })
        // push follows the accounts: registered with the relay when an account turns it on, removed when it turns it off; the transport (UnifiedPush or FCM) is asked for an address only when some account wants push
        kotlinx.coroutines.MainScope().launch { kotlinx.coroutines.flow.combine(store.accounts, settings.pushEnabledF) { list, on -> on && list.any { it.pushMode != com.livenet.l1ne.core.PushMode.NONE } }.collect { wanted -> if (wanted) push.registerTransport() else push.sync() } }
        engine.watchedContacts = { (if (settings.presenceContacts) contacts.contacts.value.map { it.address } else emptyList()) + (if (settings.presenceRecents) callLog.records.value.take(100).map { it.peer } else emptyList()) }
        // follows the contacts, the recent calls and the two Presence switches
        kotlinx.coroutines.MainScope().let { it.launch { kotlinx.coroutines.flow.combine(contacts.contacts, callLog.records, settings.presenceContactsF, settings.presenceRecentsF) { _, _, _, _ -> }.collect { engine.syncPresence() } } }
    }
}
