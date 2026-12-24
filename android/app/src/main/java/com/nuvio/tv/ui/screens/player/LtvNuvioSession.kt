package com.nuvio.tv.ui.screens.player

import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodChannel
import okhttp3.Interceptor
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.Protocol
import okhttp3.Dispatcher
import com.nuvio.tv.core.network.IPv4FirstDns
import com.nuvio.tv.core.network.PlaybackSocketFactory
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import java.io.IOException
import java.util.concurrent.CompletableFuture
import java.util.concurrent.TimeUnit

/** Only one in-memory capability per play; never persists signed URLs or headers. */
object LtvNuvioSession {
    private val cleanup=LtvSessionCleanup()
    @Volatile internal var current: Session? = null
        private set

    @JvmStatic @Synchronized fun begin(id: String, values: Map<String, Any>, channel: MethodChannel) {
        end(current?.id)
        val snapshot=Snapshot.parse(values)
        val lease=cleanup.reserve() ?: throw IllegalStateException("PLAYBACK_CLEANUP_BUSY")
        try{current = Session(id, snapshot, channel,lease)}catch(error:Throwable){lease.abandon();throw error}
    }

    @JvmStatic @Synchronized fun end(id: String?) {
        val session = current ?: return
        if (session.id != id) return
        current = null
        session.closed = true
        session.stats.connectionGate.close()
        try{session.onClose?.invoke()}finally{
            // cancel() invalidates requests immediately; TLS close_notify belongs off the UI thread.
            try{session.client.dispatcher.cancelAll()}finally{
                session.cleanupLease?.close({session.client.connectionPool.evictAll()},{error ->
                    session.stats.event("session_cleanup_failed",mapOf("type" to error.javaClass.simpleName))
                    android.util.Log.w("LtvPlayback","session_cleanup_failed type=${error.javaClass.simpleName}")
                })
            }
        }
    }

    internal data class Snapshot(val url: String, val headers: Map<String, String>, val identity: String, val size: Long, val matroska: Boolean = false) {
        companion object {
            fun parse(values: Map<*, *>): Snapshot {
                val url = values["url"] as? String ?: throw IllegalArgumentException("URL_REQUIRED")
                require(url.toHttpUrlOrNull()?.isHttps == true) { "HTTPS_REQUIRED" }
                val headers = (values["headers"] as? Map<*, *>)?.entries?.associate { (k, v) ->
                    require(k is String && v is String) { "HEADERS_INVALID" }
                    k to v
                } ?: emptyMap()
                val identity = values["identity"] as? String ?: throw IllegalArgumentException("IDENTITY_REQUIRED")
                val size = (values["size"] as? Number)?.toLong() ?: 0L
                require(identity.isNotBlank() && size > 0L) { "IDENTITY_INVALID" }
                return Snapshot(url, headers, identity, size, values["matroska"] == true)
            }
        }
    }

    internal class Session(val id: String, initial: Snapshot, private val channel: MethodChannel,
        internal val cleanupLease:LtvSessionCleanup.Lease?=null) : Interceptor {
        @Volatile var snapshot = initial
            private set
        @Volatile var closed = false
        var onClose: (() -> Unit)? = null
        private val refreshLock = Any()
        @Volatile var rangeConfirmed = false
            private set
        val stats = LtvTransportStats()
        init { stats.stage("source_ready") } // Native URL handoff; resolution itself happened in Dart.
        private val dns = IPv4FirstDns(limit = LtvConnectRetry.SERVERS)
        val client: OkHttpClient = OkHttpClient.Builder()
            .dispatcher(Dispatcher().apply { maxRequests = 64; maxRequestsPerHost = 32 })
            .dns(dns).socketFactory(PlaybackSocketFactory)
            .sslSocketFactory(LtvHandshakeLimit.system(), LtvHandshakeLimit.trust)
            .protocols(listOf(Protocol.HTTP_1_1)).fastFallback(true)
            .connectTimeout(15, TimeUnit.SECONDS).readTimeout(60, TimeUnit.SECONDS)
            .eventListenerFactory(stats).addNetworkInterceptor(stats)
            .addInterceptor(this).build()
        val chunkClient: OkHttpClient = client.newBuilder().addNetworkInterceptor(stats.bodyIdleInterceptor()).build()

        private fun refresh(old: Snapshot, seconds: Long = 45): Snapshot = synchronized(refreshLock) {
            if (closed) throw IOException("SESSION_CLOSED")
            if (snapshot !== old) return@synchronized snapshot
            val future = CompletableFuture<Snapshot>()
            Handler(Looper.getMainLooper()).post {
                if (closed || current !== this) future.completeExceptionally(IOException("SESSION_CLOSED"))
                else channel.invokeMethod("nuvioRefresh", mapOf("sessionId" to id), object : MethodChannel.Result {
                    override fun success(result: Any?) {
                        try { future.complete(Snapshot.parse(result as Map<*, *>)) }
                        catch (e: Exception) { future.completeExceptionally(IOException("RENEWAL_INVALID")) }
                    }
                    override fun error(code: String, message: String?, details: Any?) { future.completeExceptionally(IOException("RENEWAL_FAILED")) }
                    override fun notImplemented() { future.completeExceptionally(IOException("RENEWAL_UNAVAILABLE")) }
                })
            }
            val renewed = try { future.get(seconds, TimeUnit.SECONDS) } catch (e: Exception) { throw IOException("RENEWAL_FAILED", e) }
            if (closed || current !== this || renewed.identity != old.identity || renewed.size != old.size) {
                throw IOException("RENEWAL_IDENTITY_MISMATCH")
            }
            snapshot = renewed
            renewed
        }

        private var renewedAt = 0L
        /** A fresh link can lead to other servers. Asked once a minute at most; parallel requests share the answer. */
        private fun renewUnreachable(old: Snapshot): Snapshot = synchronized(refreshLock) {
            if (closed || snapshot !== old) return@synchronized snapshot
            val now = System.nanoTime()
            if (renewedAt != 0L && now - renewedAt < TimeUnit.MINUTES.toNanos(1)) return@synchronized old
            renewedAt = now
            try { refresh(old, 10) } catch (_: IOException) { old }
                .also { stats.event("link_renewed", mapOf("ageMs" to (System.nanoTime() - now) / 1_000_000)) }
        }

        override fun intercept(chain: Interceptor.Chain): Response {
            val original = chain.request()
            fun prepare(source: Snapshot): Request {
                if (closed || current !== this) throw IOException("SESSION_CLOSED")
                // This client belongs exclusively to this file. Reopens use the latest URL and headers.
                val request = original.newBuilder().url(source.url)
                stats.connectionTicket(chain.call())?.let { request.tag(okhttp3.RangeConnectionGate.Ticket::class.java,it) }
                source.headers.forEach { (name, value) ->
                    if (!name.equals("range", true) && !name.equals("accept-encoding", true)) request.header(name, value)
                }
                request.header("Accept-Encoding", "identity")
                return request.build()
            }
            var source = snapshot
            fun open(from: Snapshot): Response = LtvConnectRetry.proceed(chain, prepare(from), { dns.lookup(it) }, { stats.takeHandshakeFailure(chain.call()) }) {
                source = renewUnreachable(from)
                prepare(source)
            }
            var response = open(source)
            if (response.code in setOf(401, 403, 404, 410)) {
                response.close()
                val renewalStart = System.nanoTime()
                try { source = refresh(source) }
                finally { stats.event("auth_renewal", mapOf("elapsedMs" to (System.nanoTime()-renewalStart)/1_000_000)) }
                response = open(source)
            }
            try {
                // Let OkHttpDataSource create typed HTTP failures, retaining 429/503 and Retry-After
                // for the fork's existing backoff and parallel-depth controller.
                if (!response.isSuccessful) return response
                if (response.header("Content-Encoding")?.let { !it.equals("identity", true) } == true) throw IOException("ENCODING_INVALID")
                if (response.headers.values("Content-Range").size > 1 || response.headers.values("Content-Length").size > 1) throw IOException("DUPLICATE_LENGTH")
                LtvRangeValidation.validate(original.header("Range"), response.code, response.header("Content-Range"), response.body?.contentLength() ?: -1L, source.size)
                if (response.code == 206 && original.header("Range") != null && response.header("Content-Range") != null) rangeConfirmed = true
                return response
            } catch (e: Exception) { response.close(); throw e }
        }
    }
}
