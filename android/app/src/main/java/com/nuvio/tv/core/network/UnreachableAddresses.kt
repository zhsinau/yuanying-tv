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
 *
 * The other side is kept too: servers that did connect lately are offered
 * first for the host that named them ([arrange]), so a seek or a long pause,
 * which need new connections, do not depend on the group of the latest lookup.
 */
object UnreachableAddresses {
    const val TTL = 24L * 60 * 60 * 1000
    const val CAPACITY = 256
    /** After a short connect timeout: long enough to skip the group now, short enough to forgive a bad moment. */
    const val SHORT_TTL = 30L * 60 * 1000
    /** How long a server that connected is preferred. */
    const val GOOD_FOR = 2L * 60 * 60 * 1000
    /** A server that left a request hanging is not preferred for this long. */
    const val AVOID_FOR = 2L * 60 * 1000
    /** Its whole group steps back briefly, so the replacement leaves the group... */
    const val GROUP_PAUSE = 20L * 1000
    /** ...and for longer once two servers of the group hung or did not connect within [AVOID_FOR]. */
    const val GROUP_AVOID = 10L * 60 * 1000
    /** Servers that sent a whole piece this recently go before those that only connected. */
    const val DELIVERING_FOR = 2L * 60 * 1000
    private const val SLOW_CONNECT_MS = 2_000L
    private const val SLOW_FOR = 10L * 60 * 1000
    private const val MANY_FAILURES = 4
    private const val LEFT_FOR = 60L * 1000
    private const val HOSTS = 16
    private const val PER_HOST = 64

    /** ip -> (recorded at, skipped until). */
    private val listed = ConcurrentHashMap<String, Pair<Long, Long>>()

    /** Test seam. */
    @Volatile internal var now: () -> Long = { System.currentTimeMillis() }
    @Volatile internal var online: () -> Boolean = { NetworkWatch.online }

    /** ip -> last connected at. */
    private val good = ConcurrentHashMap<String, Long>()
    /** ip -> not preferred until. */
    private val avoided = ConcurrentHashMap<String, Long>()
    /** group -> its servers that hung lately, and when. Guarded by itself. */
    private val hungIn = HashMap<String, MutableMap<String, Long>>()
    /** group -> not preferred until. */
    private val avoidedGroups = ConcurrentHashMap<String, Long>()
    /** ip -> last sent a whole piece at. */
    private val delivering = ConcurrentHashMap<String, Long>()
    /** Servers of one group stand together and fail together. */
    private fun group(ip: String) = if (ip.contains(':')) ip.split(':').take(4).joinToString(":") else ip.substringBeforeLast('.')

    /** host -> every address its lookups gave; the newest last. Guarded by itself. */
    private val named = object : LinkedHashMap<String, LinkedHashMap<String, InetAddress>>(16, .75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, LinkedHashMap<String, InetAddress>>?) = size > HOSTS
    }
    private val turn = java.util.concurrent.atomic.AtomicInteger()

    /** Timeouts since the last connection, and until when connects are known to be slow here. */
    private val failures = java.util.concurrent.atomic.AtomicInteger()
    @Volatile private var slowUntil = 0L

    fun connected(address: InetSocketAddress, tookMs: Long = 0) {
        val ip = address.address?.hostAddress ?: return
        failures.set(0)
        if (tookMs >= SLOW_CONNECT_MS) slowUntil = now() + SLOW_FOR
        // Its failure to connect no longer counts against the group; one that hung may well connect.
        if (listed.remove(ip) != null) synchronized(hungIn) {
            val g = group(ip); val row = hungIn[g]
            row?.remove(ip)
            if (row.isNullOrEmpty()) { hungIn.remove(g); avoidedGroups.remove(g) }
        }
        if (good.size >= CAPACITY) good.minByOrNull { it.value }?.key?.let(good::remove)
        good[ip] = now()
    }

    /** The server accepted a connection but left its request hanging: another one goes first for a while. */
    fun avoid(address: InetSocketAddress) {
        val ip = address.address?.hostAddress ?: return
        if (avoided.size >= CAPACITY) avoided.keys.firstOrNull()?.let(avoided::remove)
        avoided[ip] = now() + AVOID_FOR
        delivering.remove(ip)
        groupFailed(ip)
    }

    fun sameGroup(a: InetSocketAddress, b: InetSocketAddress): Boolean {
        return group(a.address?.hostAddress ?: return false) == group(b.address?.hostAddress ?: return false)
    }

    private fun groupFailed(ip: String) {
        val t = now(); val g = group(ip)
        val servers = synchronized(hungIn) {
            if (hungIn.size >= CAPACITY) hungIn.clear()
            hungIn.getOrPut(g) { HashMap() }.let { row -> row.values.removeIf { t - it >= AVOID_FOR }; row[ip] = t; row.size }
        }
        if (avoidedGroups.size >= CAPACITY) avoidedGroups.clear()
        avoidedGroups[g] = maxOf(avoidedGroups[g] ?: 0L, t + if (servers >= 2) GROUP_AVOID else GROUP_PAUSE)
    }

    /** The server sent a whole piece. */
    fun delivered(address: InetSocketAddress) {
        val ip = address.address?.hostAddress ?: return
        if (delivering.size >= CAPACITY) delivering.minByOrNull { it.value }?.key?.let(delivering::remove)
        delivering[ip] = now()
    }

    private fun isAvoided(ip: String) = (avoided[ip] ?: 0L) > now() || (avoidedGroups[group(ip)] ?: 0L) > now()
    private fun isAvoided(a: InetAddress) = isAvoided(a.hostAddress!!)
    private fun knownGood(host: String): List<InetAddress> {
        val all = synchronized(named) { named[host]?.values?.toList() } ?: return emptyList()
        return all.filter { a -> !listed(a) && good[a.hostAddress!!]?.let { now() - it < GOOD_FOR } == true }
    }

    /** host -> until when a fresh link that leads elsewhere replaces it. */
    private val left = ConcurrentHashMap<String, Long>()

    /** The link was renewed and now uses [next]: requests still waiting to connect to [host] move on at once unless one of its servers works. */
    fun leave(host: String, next: String) { left[host] = now() + LEFT_FOR; left.remove(next) }

    class HostLeft(host: String) : java.net.UnknownHostException("$host: no server connects")

    /** Whether a server of [host] connected lately and is still trusted. */
    fun hasGood(host: String) = knownGood(host).any { !isAvoided(it) }

    /**
     * Whether a connect to [host] deserves the long limit: this network is slow, nothing connects
     * at all, or every server the lookups gave has already failed the short one.
     */
    fun needsPatience(host: String): Boolean {
        return now() < slowUntil || failures.get() >= MANY_FAILURES || exhausted(host)
    }

    /** Whether every server the lookups of [host] gave is known not to connect. */
    fun exhausted(host: String): Boolean {
        val all = synchronized(named) { named[host]?.values?.toList() }
        return !all.isNullOrEmpty() && all.all(::listed)
    }

    /** Whether [found] only leads to servers that did not connect, and no other server of [host] is known to work. */
    fun noneConnects(host: String, found: List<InetAddress>): Boolean {
        if (found.isEmpty() || failures.get() == 0 || hasGood(host)) return false
        val bad = found.count { listed(it) }
        return bad == found.size || bad >= 2 && found.all { listed(it) || isAvoided(it) }
    }

    /** Whether [found] only leads to a group that just left a request hanging, and no better server of [host] is known. */
    fun allAvoided(host: String, found: List<InetAddress>) =
        !hasGood(host) && found.any { (avoided[it.hostAddress!!] ?: 0L) > now() } && found.all { listed(it) || isAvoided(it) }

    /** Whether every server the lookups of [host] gave failed lately, by not connecting or by hanging. */
    fun nothingLeft(host: String): Boolean {
        val all = synchronized(named) { named[host]?.values?.toList() }
        return !all.isNullOrEmpty() && all.all { listed(it) || isAvoided(it) }
    }

    /**
     * A server that worked, then a new one, then the rest. The first changes from call to call, so
     * connections spread as they did; the new one only wins when the first does not connect.
     * Those that send data now go before those that only connected lately, and one that left a
     * request hanging comes after a new one. The first two are of different groups where possible,
     * because a try reaches no further. Nothing is ever left out.
     */
    fun arrange(host: String, found: List<InetAddress>): List<InetAddress> {
        synchronized(named) {
            val row = named.getOrPut(host) { LinkedHashMap() }
            for (a in found) { val ip = a.hostAddress ?: continue; row.remove(ip); row[ip] = a }
            while (row.size > PER_HOST) row.remove(row.keys.first())
        }
        val known = knownGood(host)
        if (known.isEmpty()) {
            if (now() < (left[host] ?: 0L)) throw HostLeft(host)
            return apart(filter(found).sortedBy { isAvoided(it) })
        }
        val (hung, best) = known.partition { isAvoided(it) }
        val (sending, idle) = best.partition { a -> delivering[a.hostAddress!!]?.let { now() - it < DELIVERING_FOR } == true }
        val step = turn.getAndIncrement()
        fun List<InetAddress>.turned() = if (isEmpty()) this else Math.floorMod(step, size).let { drop(it) + take(it) }
        val first = sending.turned() + idle.turned()
        val (late, fresh) = found.filter { it !in known && !listed(it) }.partition { isAvoided(it) }
        return apart(first.take(1) + fresh.take(1) + first.drop(1) + (if (first.isEmpty()) fresh.drop(1) else emptyList()) +
            hung + (if (first.isEmpty()) emptyList() else fresh.drop(1)) + late)
    }

    /** Moves the first usable server of another group to the second place. */
    private fun apart(all: List<InetAddress>): List<InetAddress> {
        if (all.size < 3) return all
        val one = group(all[0].hostAddress!!)
        if (group(all[1].hostAddress!!) != one) return all
        val other = all.firstOrNull { group(it.hostAddress!!) != one && !isAvoided(it) && !listed(it) } ?: return all
        return listOf(all[0], other) + all.drop(1).filter { it != other }
    }

    /** Only a connect timeout counts: refused, reset or cancelled says nothing about the node. */
    fun connectFailed(address: InetSocketAddress, error: Exception, ttl: Long = TTL) {
        val ip = address.address?.hostAddress ?: return
        if (error !is SocketTimeoutException || error.message?.contains("connect", true) != true) return
        // Counted even then: some working networks never pass Android's check.
        failures.incrementAndGet()
        // Android already knows the internet is gone: that is no node's fault.
        if (!online()) return
        if (listed.size >= CAPACITY) listed.keys.firstOrNull()?.let(listed::remove)
        val t = now()
        good.remove(ip); delivering.remove(ip)
        groupFailed(ip)
        listed[ip] = t to maxOf(t + ttl, listed[ip]?.second ?: 0L)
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
        // The groups were judged by the same timeouts.
        if (gone.isNotEmpty()) { synchronized(hungIn) { hungIn.clear() }; avoidedGroups.clear() }
        return gone.size
    }

    internal fun clear() {
        listed.clear(); left.clear(); good.clear(); avoided.clear(); avoidedGroups.clear(); delivering.clear()
        synchronized(hungIn) { hungIn.clear() }; synchronized(named) { named.clear() }; turn.set(0)
        failures.set(0); slowUntil = 0L
    }
}
