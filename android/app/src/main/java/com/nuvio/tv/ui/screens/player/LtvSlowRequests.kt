package com.nuvio.tv.ui.screens.player

/**
 * Picks Range requests worth replacing: the server left them unanswered, or sends them far slower
 * than the requests around them. A slow network slows every request alike and picks none.
 * Not thread safe; the owner holds its own lock.
 */
internal class LtvSlowRequests {
    /** Times in ms on one clock. [firstByteAt] is negative until a body byte arrived. */
    data class Request(val id: Long, val task: Long, val chunk: Long, val startedAt: Long,
        val firstByteAt: Long, val received: Long, val expected: Long,
        /** Since when the server owes an answer to the request or the TLS handshake; negative otherwise. */
        val askedAt: Long = -1L, val handshake: Boolean = false)
    private class Finished(val startedAt: Long, val endedAt: Long)
    private val finished = java.util.ArrayDeque<Finished>()
    private val replacements = object : LinkedHashMap<Long, Int>() {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<Long, Int>?) = size > 256
    }
    private var fullSize = 0L
    /** What each request had received at the last checks, as time and bytes: a server may stop halfway. */
    private val seen = HashMap<Long, java.util.ArrayDeque<LongArray>>()

    /** A request that delivered its whole range. Resumed tails are too short to compare with. */
    fun finished(startedAt: Long, endedAt: Long, bytes: Long) {
        if (bytes > fullSize) fullSize = bytes
        if (bytes * 2 < fullSize) return
        if (finished.size == 64) finished.removeFirst()
        finished.addLast(Finished(startedAt, endedAt))
    }

    /** [front] is the piece playback waits for, or negative. */
    fun choose(now: Long, active: List<Request>, front: Long = -1L): List<Request> {
        while (finished.isNotEmpty() && now - finished.first.endedAt > HISTORY_MS) finished.removeFirst()
        seen.keys.retainAll(active.mapTo(HashSet()) { it.id })
        for (r in active) if (r.firstByteAt >= 0) seen.getOrPut(r.id) { java.util.ArrayDeque() }.let {
            it.addLast(longArrayOf(now, r.received))
            // The first one kept is the newest that is old enough to measure from.
            while (it.size > 1 && now - it.elementAt(1)[0] >= TRICKLE_MS) it.removeFirst()
        }
        if (finished.size < MIN_SAMPLES) return leaveSlowStart(now, active, front)
        val recent = finished.toList().takeLast(TYPICAL_OF).map { it.endedAt - it.startedAt }.sorted()
        val typical = recent[recent.size / 2]
        val limit = maxOf(SLOW_MS, typical * 5 / 2)
        // Playback stands behind this one while the others arrive: leave its server early, and as often as it takes.
        val held = active.filter { front >= 0 && it.chunk == front && it.askedAt >= 0 &&
            now - it.askedAt >= (if (it.handshake) HANDSHAKE_MS else maxOf(FRONT_MS, typical * 3 / 2)) && finished.count { f -> now - f.endedAt <= FRONT_COMPARE_MS } >= MIN_FASTER }
        val trickling = active.filter { front >= 0 && it.chunk == front && it !in held && trickles(it, active, now, typical) }
            .onEach { replacements[it.task] = (replacements[it.task] ?: 0) + 1 }
        // Others of its group often stop with it, and playback would wait for them next.
        val stopped = if (trickling.isEmpty()) emptyList() else active.filter { it !in held && it !in trickling && it.received > 0 &&
            now - it.firstByteAt >= TRICKLE_MS && rate(it, now) == 0.0 && (replacements[it.task] ?: 0) < MAX_PER_TASK }
            .sortedBy { it.chunk }.take(MAX_PER_CHECK).onEach { replacements[it.task] = (replacements[it.task] ?: 0) + 1 }
        return held + trickling + stopped + active.asSequence().filter { it !in held && it !in trickling && it !in stopped }
            .filter { now - it.startedAt >= limit && (replacements[it.task] ?: 0) < MAX_PER_TASK }
            .filter { r -> finished.count { it.startedAt >= r.startedAt - SAME_TIME_MS } >= MIN_FASTER }
            .filterNot { nearlyDone(it, now, typical) }
            .sortedBy { it.chunk }.take(MAX_PER_CHECK).toList()
            .onEach { replacements[it.task] = (replacements[it.task] ?: 0) + 1 }
    }

    private var starts = 0

    /**
     * Playback has just begun, so there is nothing to compare with. When the piece it waits for would take
     * many seconds more, its servers are left, and with them the other requests that fare no better.
     * What has arrived is kept. If the network itself is slow, two rounds are all it costs.
     */
    private fun leaveSlowStart(now: Long, active: List<Request>, front: Long): List<Request> {
        fun slow(r: Request): Boolean {
            if (r.expected <= 0 || now - r.startedAt < START_MS) return false
            val left = (r.expected - r.received).coerceAtLeast(0)
            return left > 0 && left / rate(r, now) > START_LEFT_MS
        }
        if (front < 0 || starts >= MAX_STARTS || active.none { it.chunk == front && slow(it) }) return emptyList()
        starts++
        return active.filter(::slow)
    }

    /** Bytes per ms over the last seconds. */
    private fun rate(x: Request, now: Long): Double {
        val from = seen[x.id]?.firstOrNull()?.takeIf { now - it[0] >= TRICKLE_MS }
        return when {
            from != null -> (x.received - from[1]).toDouble() / (now - from[0])
            x.firstByteAt < 0 -> 0.0
            else -> x.received.toDouble() / (now - x.firstByteAt).coerceAtLeast(1)
        }
    }

    /**
     * The piece playback waits for does arrive, but so slowly next to the others that even a new
     * request for the rest, from another server, would be done in half the time.
     */
    private fun trickles(r: Request, active: List<Request>, now: Long, typical: Long): Boolean {
        if (r.firstByteAt < 0 || r.received <= 0 || r.expected <= 0 || now - r.firstByteAt < TRICKLE_MS) return false
        if ((replacements[r.task] ?: 0) >= MAX_FRONT) return false
        val others = active.filter { it.chunk != r.chunk && it.received > 0 && it.firstByteAt >= 0 && now - it.firstByteAt >= RATE_MS }.map { rate(it, now) }.sorted()
        // Those that stopped as well say nothing about the network, as long as some go on.
        val moving = others.filter { it > 0.0 }
        val usual = when {
            moving.size >= RATE_OF -> moving[moving.size / 2]
            others.size >= RATE_OF && moving.isEmpty() -> return false
            finished.count { now - it.endedAt <= FRONT_COMPARE_MS } >= MIN_FASTER -> fullSize.toDouble() / typical.coerceAtLeast(1)
            else -> return false
        }
        val left = (r.expected - r.received).coerceAtLeast(0)
        return left / rate(r, now) > 2 * (NEW_REQUEST_MS + left / usual)
    }

    /** At its own speed the rest arrives sooner than a new request would deliver it. */
    private fun nearlyDone(r: Request, now: Long, typical: Long): Boolean {
        if (r.firstByteAt < 0 || r.received <= 0 || r.expected <= 0) return false
        val left = (r.expected - r.received).coerceAtLeast(0)
        return left.toDouble() * (now - r.firstByteAt).coerceAtLeast(1) / r.received <= typical
    }

    companion object {
        const val SLOW_MS = 8_000L
        const val FRONT_MS = 4_000L
        /** A handshake takes two round trips, a third of a second here. */
        const val HANDSHAKE_MS = 2_000L
        /** How long the front piece's own speed is watched, and the others' that it is compared with. */
        const val TRICKLE_MS = 2_000L
        /** At the start: how long a request is given, and how much longer it may still need. */
        const val START_MS = 4_000L
        private const val START_LEFT_MS = 6_000L
        private const val MAX_STARTS = 2
        private const val RATE_MS = 1_000L
        private const val RATE_OF = 3
        private const val NEW_REQUEST_MS = 700L
        private const val MAX_FRONT = 5
        private const val FRONT_COMPARE_MS = 10_000L
        const val SAME_TIME_MS = 1_000L
        const val MIN_FASTER = 3
        const val MIN_SAMPLES = 6
        const val MAX_PER_TASK = 2
        const val MAX_PER_CHECK = 4
        private const val TYPICAL_OF = 24
        private const val HISTORY_MS = 120_000L
    }
}
