package com.livenet.l1ne.push

import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONObject
import java.util.concurrent.TimeUnit

/** Talks to a push relay (relay/README.md). Blocking: call it off the main thread. Nothing here logs an address, a token or a secret. */
object RelayClient {
    class Registered(val pushId: String, val secret: String)
    class Failure(val gone: Boolean, val text: String) : Exception(text)

    private val http = OkHttpClient.Builder().connectTimeout(10, TimeUnit.SECONDS).readTimeout(15, TimeUnit.SECONDS).followRedirects(false).build()
    private val json = "application/json".toMediaType()

    private fun body(platform: String, token: String, sandbox: Boolean = false, id: String? = null, secret: String? = null) =
        JSONObject().put("platform", platform).put("token", token).put("sandbox", sandbox).apply { if (id != null) put("push_id", id); if (secret != null) put("secret", secret) }.toString().toRequestBody(json)

    private fun run(req: Request): JSONObject {
        val resp = try { http.newCall(req).execute() } catch (e: java.io.IOException) { throw Failure(false, "The relay could not be reached.") }
        resp.use { r ->
            val text = r.body?.string().orEmpty()
            if (r.code in 200..299) return runCatching { JSONObject(text) }.getOrDefault(JSONObject())
            val why = runCatching { JSONObject(text).optString("error") }.getOrDefault("")
            throw Failure(r.code == 404 || r.code == 410, if (why.isNotEmpty()) "The relay says: $why" else "The relay answered ${r.code}.")
        }
    }

    /** A new record for this phone and account. [platform] is "unifiedpush" (token = the endpoint) or "fcm". */
    fun register(relay: String, platform: String, token: String): Registered {
        val j = run(Request.Builder().url("$relay/v1/devices").post(body(platform, token)).build())
        return Registered(j.getString("push_id"), j.getString("secret"))
    }
    /** The phone's own id and secret (derived from the PBX push key). The same id and secret again just update the token. */
    fun registerChosen(relay: String, platform: String, token: String, id: String, secret: String) {
        run(Request.Builder().url("$relay/v1/devices").post(body(platform, token, false, id, secret)).build())
    }
    /** The phone's token or endpoint changed. A [Failure] with gone = true means the relay no longer knows this record (register again). */
    fun update(relay: String, pushId: String, secret: String, platform: String, token: String) {
        run(Request.Builder().url("$relay/v1/devices/$pushId").header("Authorization", "Bearer $secret").put(body(platform, token)).build())
    }
    /** "Remove this device": the relay forgets it at once. Already gone counts as done. */
    fun delete(relay: String, pushId: String, secret: String) {
        try { run(Request.Builder().url("$relay/v1/devices/$pushId").header("Authorization", "Bearer $secret").delete().build()) } catch (f: Failure) { if (!f.gone) throw f }
    }
}
