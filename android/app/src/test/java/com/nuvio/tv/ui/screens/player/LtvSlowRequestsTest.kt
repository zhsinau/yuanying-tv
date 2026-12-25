package com.nuvio.tv.ui.screens.player

import org.junit.Assert.*
import org.junit.Test

class LtvSlowRequestsTest {
    private val full = 2L * 1024 * 1024
    private fun request(chunk: Long, startedAt: Long, firstByteAt: Long = -1, received: Long = 0) =
        LtvSlowRequests.Request(chunk, 1000 + chunk, chunk, startedAt, firstByteAt, received, full)
    /** Eight normal requests of 2.5 s, four of them sent together with or after [at]. */
    private fun warm(at: Long, duration: Long = 2_500) = LtvSlowRequests().apply {
        for (i in 0 until 4) finished(at - 6_000 + i, at - 6_000 + i + duration, full)
        for (i in 0 until 4) finished(at + i, at + i + duration, full)
    }
    @Test fun unansweredRequestIsReplacedAfterEightSeconds() {
        val slow = warm(100_000)
        assertTrue(slow.choose(107_900, listOf(request(1, 100_000))).isEmpty())
        assertEquals(listOf(1L), slow.choose(108_000, listOf(request(1, 100_000))).map { it.chunk })
    }
    @Test fun nothingIsReplacedWithoutEnoughComparison() {
        assertTrue("nobody waits for it", LtvSlowRequests().choose(500_000, listOf(request(1, 0))).isEmpty())
        val onlyEarlier = LtvSlowRequests().apply { repeat(10) { finished(80_000L + it, 82_500L + it, full) } }
        assertTrue("whole network silent since then", onlyEarlier.choose(110_000, listOf(request(1, 100_000))).isEmpty())
    }
    @Test fun aSlowNetworkRaisesTheLimitForEveryone() {
        val slow = warm(100_000, duration = 9_000)
        assertTrue(slow.choose(120_000, listOf(request(1, 100_000))).isEmpty())
        assertEquals(1, slow.choose(122_500, listOf(request(1, 100_000))).size)
    }
    @Test fun aRequestAboutToFinishIsKeptAndATrickleIsNot() {
        val slow = warm(100_000)
        val nearly = request(1, 100_000, firstByteAt = 107_000, received = full / 2)
        val trickle = request(2, 100_000, firstByteAt = 101_000, received = full / 10)
        assertEquals(listOf(2L), slow.choose(108_500, listOf(nearly, trickle)).map { it.chunk })
    }
    @Test fun nearestFourPerCheckAndTwicePerChunk() {
        val slow = warm(100_000)
        val hanging = (14L downTo 1L).map { request(it, 100_000) }
        assertEquals(listOf(1L, 2L, 3L, 4L), slow.choose(108_000, hanging).map { it.chunk })
        assertEquals(listOf(1L, 2L, 3L, 4L), slow.choose(109_000, hanging).map { it.chunk })
        assertEquals(listOf(5L, 6L, 7L, 8L), slow.choose(110_000, hanging).map { it.chunk })
    }
    @Test fun thePiecePlaybackWaitsForLeavesATricklingServer() {
        // 25 December, 00:58: the front piece came at 100 KB/s, those around it five times as fast.
        val kb = 1024L
        fun others(at: Long) = (2L..9L).map { request(it, 100_000, 100_500, (at - 100_500) / 1000 * 500 * kb) }
        fun chosen(at: Long, rate: Long, slow: LtvSlowRequests = warm(100_000), beside: List<LtvSlowRequests.Request> = others(at), front: Long = 1) =
            slow.choose(at, listOf(request(1, 100_000, 100_500, (at - 100_500) / 1000 * rate * kb)) + beside, front).map { it.chunk }
        assertTrue("too early to tell", chosen(102_000, 100).isEmpty())
        assertEquals(listOf(1L), chosen(102_500, 100))
        assertTrue("a little slower is not worth it", chosen(103_500, 350).isEmpty())
        assertTrue("nobody waits for it", chosen(103_500, 100, front = 2).isEmpty())
        // The others are done already: their pace is known.
        assertEquals(listOf(1L), chosen(104_500, 100, beside = emptyList()))
        // The whole network is slow or silent: nobody else is faster.
        assertTrue(chosen(103_500, 100, beside = others(103_500).map { it.copy(received = 300 * kb) }).isEmpty())
        val old = LtvSlowRequests().apply { repeat(8) { finished(80_000L + it, 82_500L + it, full) } }
        assertTrue(chosen(103_500, 100, old, emptyList()).isEmpty())
        // Again and again, but not for ever.
        val slow = warm(100_000)
        assertEquals(5, (0 until 8).count { chosen(102_500, 100, slow).isNotEmpty() })
    }
    @Test fun aSlowGroupIsLeftAtTheStartOfPlayback() {
        // 25 December, 02:03: every request came at 50 KB/s for forty seconds.
        val kb = 1024L
        fun at(slow: LtvSlowRequests, now: Long, rate: Long, front: Long = 1) = slow.choose(now,
            (1L..4L).map { request(it, 100_000, 100_500, (now - 100_500) * rate * kb / 1000) }, front).map { it.chunk }
        val slow = LtvSlowRequests()
        for (now in listOf(101_000L, 102_000L, 103_000L)) assertTrue(at(slow, now, 50).isEmpty())
        assertEquals(listOf(1L, 2L, 3L, 4L), at(slow, 104_000, 50))
        assertEquals(4, at(slow, 105_000, 50).size)
        assertTrue("the network itself is slow", at(slow, 106_000, 50).isEmpty())
        assertTrue("fast enough", (101_000L..105_000L step 1_000).all { at(LtvSlowRequests(), it, 300).isEmpty() })
        assertTrue(at(LtvSlowRequests(), 104_000, 50, front = -1).isEmpty())
        // No answer at all.
        assertEquals(1, LtvSlowRequests().choose(104_000, listOf(request(1, 100_000)), 1).size)
    }
    @Test fun aServerThatStopsHalfwayIsLeftSoon() {
        // 25 December, 01:53: a third came at once, then nothing for six seconds.
        val slow = warm(100_000)
        fun at(now: Long, got: Long, others: Long) = slow.choose(now, listOf(request(1, 100_000, 100_500, got)) +
            (2L..4L).map { request(it, 100_000, 100_500, others) }, 1).size
        assertEquals(0, at(101_000, full / 3, full / 10))
        assertEquals(0, at(102_000, full / 3, full / 4))
        assertEquals(1, at(103_000, full / 3, full / 2))
        // Every server stopped: the network did.
        val all = warm(100_000)
        for (now in 101_000L..106_000L step 1_000) assertEquals(0, all.choose(now, (1L..4L).map { request(it, 100_000, 100_500, full / 3) }, 1).size)
    }
    @Test fun aGroupThatStopsTogetherIsLeftTogether() {
        // 25 December, 07:51: four of eight got 31 KB each and no more; the others went on, piece after piece.
        val slow = warm(100_000)
        fun at(now: Long, front: Long = 1) = slow.choose(now, listOf(1L, 2L, 3L, 4L).map { request(it, 100_000, 100_500, 31_612) } +
            (5L..6L).map { request(it + now, now - 1_500, now - 1_200, full / 2) }, front).map { it.chunk }
        assertTrue(at(101_000).isEmpty())
        assertTrue(at(102_000).isEmpty())
        assertEquals(listOf(1L, 2L, 3L, 4L), at(103_000).sorted())
        val nobodyWaits = warm(100_000)
        for (now in 101_000L..106_000L step 1_000) assertTrue(nobodyWaits.choose(now, (1L..4L).map { request(it, 100_000, 100_500, 31_612) }, 9).isEmpty())
    }
    @Test fun shortTailsDoNotSetThePace() {
        val slow = warm(100_000)
        repeat(30) { slow.finished(103_000, 103_050, 4_096) }
        assertTrue(slow.choose(107_000, listOf(request(1, 100_000))).isEmpty())
        assertEquals(1, slow.choose(108_000, listOf(request(1, 100_000))).size)
    }
    @Test fun thePiecePlaybackWaitsForLeavesASilentServerAfterFourSecondsEachTime() {
        val slow = warm(100_000)
        fun held(at: Long, asked: Long) = slow.choose(at, listOf(request(1, 100_000).copy(askedAt = asked)), front = 1).size
        assertEquals(0, held(103_900, 100_000))
        assertEquals(1, held(104_000, 100_000))
        assertEquals(1, held(108_000, 104_000))
        assertEquals(1, held(112_000, 108_000))
        // Nothing arrives any more: the network itself is silent.
        assertEquals(0, slow.choose(130_000, listOf(request(9, 126_500).copy(askedAt = 125_000)), front = 9).size)
        // Not the piece playback waits for: the usual limit.
        assertEquals(0, warm(100_000).choose(104_000, listOf(request(2, 100_000).copy(askedAt = 100_000)), front = 1).size)
        assertEquals(1, warm(100_000).choose(102_500, listOf(request(1, 100_000).copy(askedAt = 100_400, handshake = true)), front = 1).size)
    }
}
