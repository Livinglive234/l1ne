package com.livenet.l1ne.data

import android.content.Context
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow

enum class Appearance(val label: String) { SYSTEM("System"), LIGHT("Light"), DARK("Dark") }

/** App-wide settings (not tied to one account), kept in SharedPreferences. Same list as iOS's AppSettings. */
class AppSettings(context: Context) {
    private val p = context.getSharedPreferences("settings", Context.MODE_PRIVATE)
    init { if (!p.getBoolean("earlyMediaV2", false)) p.edit().putBoolean("acceptEarlyMedia", false).putBoolean("earlyMediaV2", true).apply() }   // off by default now: L1ne plays its own ringback
    private fun bool(key: String, def: Boolean) = MutableStateFlow(p.getBoolean(key, def))
    private fun <T> StateFlow<T>.save(key: String, v: T) { (this as MutableStateFlow<T>).value = v
        p.edit().apply { when (v) { is Boolean -> putBoolean(key, v); is String -> putString(key, v); else -> {} } }.apply() }

    val autoRecordF = bool("autoRecord", false); var autoRecord get() = autoRecordF.value; set(v) = autoRecordF.save("autoRecord", v)
    val acceptEarlyMediaF = bool("acceptEarlyMedia", false); var acceptEarlyMedia get() = acceptEarlyMediaF.value; set(v) { acceptEarlyMediaF.save("acceptEarlyMedia", v); com.livenet.l1ne.sip.Native.nEarlyMedia(v) }
    val outEarlyMediaF = bool("outEarlyMedia", false); var allowOutgoingEarlyMedia get() = outEarlyMediaF.value; set(v) = outEarlyMediaF.save("outEarlyMedia", v)
    val wifiOnlyF = bool("wifiOnly", false); var wifiOnly get() = wifiOnlyF.value; set(v) = wifiOnlyF.save("wifiOnly", v)
    val allowIPv6F = bool("allowIPv6", true); var allowIPv6 get() = allowIPv6F.value; set(v) = allowIPv6F.save("allowIPv6", v)
    val keepAliveF = bool("keepAlive", true); var keepAlive get() = keepAliveF.value; set(v) = keepAliveF.save("keepAlive", v)
    /** What you hear while the other phone rings (the PBX usually sends nothing, so L1ne plays it). */
    val ringbackF = MutableStateFlow(com.livenet.l1ne.sip.RingbackTone.entries.firstOrNull { it.name == p.getString("ringback", "") } ?: com.livenet.l1ne.sip.RingbackTone.UK)
    var ringback get() = ringbackF.value; set(v) { ringbackF.value = v; p.edit().putString("ringback", v.name).apply() }
    /** Show whether people are free or on a call: for the contacts (on by default) and for the people in Recents (off by default). */
    val presenceContactsF = bool("presenceContacts", true); var presenceContacts get() = presenceContactsF.value; set(v) = presenceContactsF.save("presenceContacts", v)
    val presenceRecentsF = bool("presenceRecents", false); var presenceRecents get() = presenceRecentsF.value; set(v) = presenceRecentsF.save("presenceRecents", v)
    /** Push for the whole app (docs/PUSH.md): on by default. With it off no account registers with a relay (records already made are removed); each account still has its own push switch, off for a new account. */
    val pushEnabledF = bool("pushEnabled", true); var pushEnabled get() = pushEnabledF.value; set(v) = pushEnabledF.save("pushEnabled", v)
    val vmTabF = bool("vmTab", false); var showVoicemailTab get() = vmTabF.value; set(v) = vmTabF.save("vmTab", v)
    val vmKeypadF = bool("vmKeypad", true); var showKeypadVoicemail get() = vmKeypadF.value; set(v) = vmKeypadF.save("vmKeypad", v)
    /** Notifications for what arrives while L1ne is in the background (on by default). */
    val notifyMessagesF = bool("notifyMessages", true); var notifyMessages get() = notifyMessagesF.value; set(v) = notifyMessagesF.save("notifyMessages", v)
    val notifyMissedF = bool("notifyMissed", true); var notifyMissed get() = notifyMissedF.value; set(v) = notifyMissedF.save("notifyMissed", v)
    val vmNotifyF = bool("vmNotify", true); var voicemailNotify get() = vmNotifyF.value; set(v) = vmNotifyF.save("vmNotify", v)
    val provisioningF = MutableStateFlow(p.getString("provisioningURL", "") ?: ""); var provisioningURL get() = provisioningF.value; set(v) = provisioningF.save("provisioningURL", v)
    val appearanceF = MutableStateFlow(Appearance.entries.firstOrNull { it.name == p.getString("appearance", "") } ?: Appearance.SYSTEM)
    var appearance get() = appearanceF.value; set(v) { appearanceF.value = v; p.edit().putString("appearance", v.name).apply() }

    /** Codec ids ("PCMU/8000/1") in the order they are offered, and the ones switched off. */
    val codecOrderF = MutableStateFlow(p.getString("codecOrder", "")!!.split(",").filter { it.isNotEmpty() })
    val codecsOffF = MutableStateFlow(p.getString("codecsOff", "")!!.split(",").filter { it.isNotEmpty() }.toSet())
    var codecOrder get() = codecOrderF.value; set(v) { codecOrderF.value = v; p.edit().putString("codecOrder", v.joinToString(",")).apply() }
    var codecsOff get() = codecsOffF.value; set(v) { codecsOffF.value = v; p.edit().putString("codecsOff", v.joinToString(",")).apply() }
}
