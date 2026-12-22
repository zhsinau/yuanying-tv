package com.nuvio.tv.core.network

import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.SocketTimeoutException
import java.util.concurrent.ConcurrentHashMap

/**
 * Download servers whose TCP connection never opens from this network.
 *
 * Quark resolves one CDN host to a different group of servers per lookup; from
 * some home networks one group does not connect at all, and every play that
 * lands on it waits out a connect timeout. An address is skipped for [TTL]
 * after a connect to it timed out.
 *
 * Nothing is checked at record time, so playback never waits. A whole-network
 * outage is judged once, after every copy failed: then [forgetSince] undoes
 * what that round recorded. A lookup whose every address is listed is
 * returned whole. Only addresses are kept, in memory.
 */
object UnreachableAddresses {
    const val TTL = 24L * 60 * 60 * 1000
    const val CAPACITY = 256

    /** ip -> (recorded at, skipped until). */
    private val listed = ConcurrentHashMap<String, Pair<Long, Long>>()

    /** Test seam. */
    @Volatile internal var now: () -> Long = { System.currentTimeMillis() }
    @Volatile internal var online: () -> Boolean = { NetworkWatch.online }

    /** Kept for the listeners. */
    fun connected() {}

    /** Only a connect timeout counts: refused, reset or cancelled says nothing about the node. */
    fun connectFailed(address: InetSocketAddress, error: Exception) {
        val ip = address.address?.hostAddress ?: return
        if (error !is SocketTimeoutException || error.message?.contains("connect", true) != true) return
        // Android already knows the internet is gone: that is no node's fault.
        if (!online()) return
        if (listed.size >= CAPACITY) listed.keys.firstOrNull()?.let(listed::remove)
        val t = now()
        listed[ip] = t to t + TTL
        try { android.util.Log.i("LtvVerify", "{\"unreachable\":\"$ip\",\"listed\":${listed.size}}") } catch (_: RuntimeException) {}
    }

    fun listed(address: InetAddress): Boolean {
        val ip = address.hostAddress ?: return false
        val row = listed[ip] ?: return false
        if (row.second > now()) return true
        listed.remove(ip, row)
        return false
    }

    /** Listed addresses are dropped unless that would leave none. */
    fun filter(addresses: List<InetAddress>): List<InetAddress> {
        val open = addresses.filterNot(::listed)
        return if (open.isEmpty()) addresses else open
    }

    /** Undo everything recorded at or after [since]: those timeouts were an outage. */
    fun forgetSince(since: Long): Int {
        val gone = listed.filterValues { it.first >= since }.keys
        gone.forEach(listed::remove)
        return gone.size
    }

    internal fun clear() = listed.clear()
}
