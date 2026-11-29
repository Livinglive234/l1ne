package com.livenet.l1ne.core

/** How calls reach an account while the app is closed (docs/PUSH.md). */
enum class PushMode(val wire: String) {
    NONE("none"), WEBHOOK("webhook"), PROXY("proxy");
    companion object { fun of(s: String?) = entries.firstOrNull { it.wire == s } ?: NONE }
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
