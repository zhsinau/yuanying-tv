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
        assertTrue(LtvSlowRequests().choose(500_000, listOf(request(1, 0))).isEmpty())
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
