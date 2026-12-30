package com.livenet.l1ne.data

import okhttp3.OkHttpClient
import okhttp3.Request
import java.util.concurrent.TimeUnit

/** A small file from a link: given up after 15 seconds in all (as on the iPhone), refused when larger than `max`, and never followed from https down to http. */
object Fetch {
    private val client = OkHttpClient.Builder().callTimeout(15, TimeUnit.SECONDS).followSslRedirects(false).build()

    fun bytes(url: String, max: Int = 1_000_000, http: OkHttpClient = client): ByteArray =
        http.newCall(Request.Builder().url(url).build()).execute().use { r ->
            if (!r.isSuccessful) throw IllegalStateException("The server answered ${r.code}.")
            val body = r.body ?: throw IllegalStateException("The server sent nothing.")
            val source = body.source()
            if (source.request(max + 1L)) throw IllegalStateException("That file is too large to be a setup file.")
            source.buffer.readByteArray()
        }
}
