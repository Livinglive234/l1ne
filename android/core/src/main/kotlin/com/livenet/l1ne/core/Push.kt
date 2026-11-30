package com.livenet.l1ne.core

/** Whether calls wake this account's phone while the app is closed (docs/PUSH.md). Off for a new account; a setup file or the account editor turns it on. Push is also an app-wide switch (on by default):
 *  with that off no account registers. With a PBX push key the PBX's one hook serves every extension; without one the account gets its own wake-up address and secret. (Older versions also saved
 *  "webhook", "proxy" and "key": all of them mean On.) */
enum class PushMode(val wire: String) {
    NONE("none"), ON("on");
    companion object { fun of(s: String?) = if (s == "on" || s == "webhook" || s == "proxy" || s == "key") ON else NONE }
}

/** What the apps accept as the address of a push relay. */
object RelayUrl {
    /** The address without spaces or a trailing slash, or null when it is not a usable relay address. Plain http is accepted only when [localHttp] is on (the apps pass it
     *  for debug builds: Android refuses cleartext traffic otherwise, and a secret should not cross even a home network unprotected) and only for an address on your own network. */
    fun clean(input: String, localHttp: Boolean = false): String? {
        val s = input.trim().trimEnd('/')
        val m = Regex("^(https?)://([^/:?#\\s]+|\\[[0-9a-fA-F:]+\\])(:\\d{1,5})?(/[^?#\\s]*)?$").matchEntire(s) ?: return null
        return if (allowed(m.groupValues[1], m.groupValues[2], localHttp)) s else null
    }
    private fun allowed(scheme: String, host: String, localHttp: Boolean): Boolean = scheme == "https" || (localHttp && isLocal(host.trim('[', ']')))
    fun isLocal(host: String): Boolean {
        val h = host.lowercase()
        if (h == "localhost" || h.endsWith(".local") || h.endsWith(".lan") || h.endsWith(".home.arpa") || h == "::1") return true
        val p = h.split('.').mapNotNull { it.toIntOrNull() }
        if (p.size == 4 && h.all { it.isDigit() || it == '.' }) return p[0] == 10 || p[0] == 127 || (p[0] == 192 && p[1] == 168) || (p[0] == 172 && p[1] in 16..31) || (p[0] == 169 && p[1] == 254)
        return h.startsWith("fc") && h.contains(':') || h.startsWith("fd") && h.contains(':') || h.startsWith("fe80")
    }
    /** The address the PBX (or your proxy) calls when a call arrives. */
    fun wakeUrl(relay: String, pushId: String) = "${relay.trimEnd('/')}/v1/wake/$pushId"
}

/** The PBX push key (docs/PUSH.md, "One hook for the whole PBX"): the push id and the wake-up secret of an extension are SHA-1 of the key, a label and the extension. The PBX dialplan computes the same
 *  values with its own SHA1() function, so it needs no list of extensions, and the relay only ever sees the derived values (never the key, never an extension number). */
object PushKey {
    const val MIN_LENGTH = 20            // 20 characters of a random string is more than 100 bits
    fun usable(key: String) = key.trim().length >= MIN_LENGTH
    private fun sha1(s: String) = java.security.MessageDigest.getInstance("SHA-1").digest(s.toByteArray()).joinToString("") { "%02x".format(it) }
    fun pushId(key: String, extension: String) = sha1("${key.trim()}:id:${extension.trim()}")
    fun secret(key: String, extension: String) = sha1("${key.trim()}:secret:${extension.trim()}")
}
