package com.livenet.l1ne.data

import okhttp3.OkHttpClient
import okhttp3.Request
import java.util.concurrent.TimeUnit

/** A file from a link: given up after a time limit, refused when too large, and never followed from https down to http. */
object Fetch {
    private val client = OkHttpClient.Builder().callTimeout(15, TimeUnit.SECONDS).followSslRedirects(false).build()

    private val bookClient = client.newBuilder().callTimeout(60, TimeUnit.SECONDS).build()

    /** A contacts file (vCard): much larger than a setup file may be, since cards can carry photos. */
    fun addressBook(url: String): ByteArray = bytes(url, max = 20_000_000, http = bookClient)

    /** A setup file, or anything as small: 15 seconds (as on the iPhone) and 1 MB. */
    fun bytes(url: String, max: Int = 1_000_000, http: OkHttpClient = client): ByteArray =
        http.newCall(Request.Builder().url(url).build()).execute().use { r ->
            if (!r.isSuccessful) throw IllegalStateException("The server answered ${r.code}.")
            val body = r.body ?: throw IllegalStateException("The server sent nothing.")
            val source = body.source()
            if (source.request(max + 1L)) throw IllegalStateException("That file is too large.")
            source.buffer.readByteArray()
        }
}
