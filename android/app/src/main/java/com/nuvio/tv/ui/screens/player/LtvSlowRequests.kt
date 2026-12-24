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
        if (finished.size < MIN_SAMPLES) return emptyList()
        val recent = finished.toList().takeLast(TYPICAL_OF).map { it.endedAt - it.startedAt }.sorted()
        val typical = recent[recent.size / 2]
        val limit = maxOf(SLOW_MS, typical * 5 / 2)
        // Playback stands behind this one while the others arrive: leave its server early, and as often as it takes.
        val held = active.filter { front >= 0 && it.chunk == front && it.askedAt >= 0 &&
            now - it.askedAt >= (if (it.handshake) HANDSHAKE_MS else maxOf(FRONT_MS, typical * 3 / 2)) && finished.count { f -> now - f.endedAt <= FRONT_COMPARE_MS } >= MIN_FASTER }
        return held + active.asSequence().filter { it !in held }
            .filter { now - it.startedAt >= limit && (replacements[it.task] ?: 0) < MAX_PER_TASK }
            .filter { r -> finished.count { it.startedAt >= r.startedAt - SAME_TIME_MS } >= MIN_FASTER }
            .filterNot { nearlyDone(it, now, typical) }
            .sortedBy { it.chunk }.take(MAX_PER_CHECK).toList()
            .onEach { replacements[it.task] = (replacements[it.task] ?: 0) + 1 }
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
