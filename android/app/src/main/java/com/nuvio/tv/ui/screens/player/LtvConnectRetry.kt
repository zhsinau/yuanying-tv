package com.nuvio.tv.ui.screens.player

import com.nuvio.tv.core.network.UnreachableAddresses
import okhttp3.Interceptor
import okhttp3.Request
import okhttp3.Response
import java.io.IOException
import java.util.concurrent.TimeUnit

/**
 * Gives a server [CONNECT_MS] to open a connection, and the same again for the TLS handshake. When none of the offered servers did, the
 * request is sent again to newly looked-up ones; if no server of the host is known to work, the
 * link is asked for again first. The last try, and every try on a network where connects are slow,
 * gets the long limit. All tries together take about as long as one connect deadline did before.
 */
internal object LtvConnectRetry {
    const val CONNECT_MS = 3_000
    /** Covers three lost packets in a row. */
    const val PATIENT_MS = 8_000
    /** Servers per try: as many as are tried at a time, so a try never holds servers in reserve. */
    const val SERVERS = 2
    private const val TRIES = 8
    private const val KEEP_TRYING_MS = 20_000L

    /**
     * [renew] returns the request on a fresh link, or null when there is none. [lookUp] asks for the
     * servers of a host again. [handshakeFailed] tells whether a server of this call hung in the handshake.
     */
    fun proceed(chain: Interceptor.Chain, first: Request, lookUp: (String) -> Unit = {},
                handshakeFailed: () -> Boolean = { false }, renew: () -> Request?): Response {
        val began = System.nanoTime()
        var request = first
        var renewed = false
        fun renewOnce() {
            if (renewed || UnreachableAddresses.hasGood(request.url.host)) return
            renewed = true
            val fresh = renew() ?: return
            if (fresh.url.host != request.url.host) UnreachableAddresses.leave(request.url.host, fresh.url.host)
            request = fresh
        }
        // Nothing left to try on this host: do not wait for its servers first. The name may lead to others by now.
        if (UnreachableAddresses.nothingLeft(request.url.host)) {
            try { lookUp(request.url.host) } catch (_: IOException) {}
            if (UnreachableAddresses.nothingLeft(request.url.host)) renewOnce()
        }
        var tries = 0
        while (true) {
            tries++
            val last = tries == TRIES || (System.nanoTime() - began) / 1_000_000L >= KEEP_TRYING_MS
            val limit = if (last || UnreachableAddresses.needsPatience(request.url.host)) PATIENT_MS else CONNECT_MS
            try {
                return chain.withConnectTimeout(limit, TimeUnit.MILLISECONDS).proceed(request)
            } catch (failure: IOException) {
                val error = if (handshakeFailed() && !PlaybackNetworkFailure.isConnectFailure(failure))
                    java.net.SocketTimeoutException("failed to connect: no TLS handshake").apply { initCause(failure) } else failure
                if (last || chain.call().isCanceled() || !PlaybackNetworkFailure.isConnectFailure(error)) throw error
                // The name itself does not resolve: nothing to try.
                if (error is java.net.UnknownHostException && error !is UnreachableAddresses.HostLeft) throw error
                renewOnce()
                if (chain.call().isCanceled()) throw error
            }
        }
    }
}
