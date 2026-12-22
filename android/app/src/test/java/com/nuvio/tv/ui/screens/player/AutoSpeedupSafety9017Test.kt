package com.nuvio.tv.ui.screens.player

import org.junit.Assert.*
import org.junit.Test

class AutoSpeedupSafety9017Test {
    private val policy = AutoSpeedupPolicy(24, 2L * 1024 * 1024)
    private var now = 0L
    private var bytes = 0L
    private var ahead = 50_000L
    private val reasons = mutableListOf<String>()
    private fun step(seconds: Int, mbps: Long, delta: Long = 0L, playing: Boolean = true,
                     pressure: Boolean = false, opening: Int = 0, ready: Int = 0, waiting: Boolean = false,
                     useful: Boolean = true, fileMbps: Long = 20L) {
        repeat(seconds) {
            now += 1000; bytes += mbps * 1_000_000 / 8
            ahead = (ahead + delta).coerceAtLeast(0)
            policy.onSample(AutoSpeedupPolicy.Sample(now, ahead, true, 0, bytes,
                playing = playing, memoryShort = pressure, fileBitrate = fileMbps * 1_000_000,
                memoryHealthy = !pressure, roomBytes = 1000L * 1024 * 1024,
                canAddUsefulTask = useful, readyAtMs = 0L, bodyReaders = policy.downloads,
                executingRequests = policy.downloads, openingRequests = opening,
                contiguousCompletedChunks = ready, waitingForRequired = waiting,
                completedChunks = if(waiting) 24 else ready, frontChunk = if(ready > 0 || waiting) 1 else now))
            policy.lastChange?.let { reasons.add(it) }
        }
    }
    @Test fun `moderate film recovers before fifteen second danger zone`() {
        step(10, 40)
        step(8, 10, -500)
        assertTrue(ahead > 15_000)
        assertTrue(policy.downloads > 1)
    }
    @Test fun `local bitrate peak can outgrow the whole file average`() {
        step(10, 40); step(8, 30, -500)
        assertTrue(policy.downloads > 1)
    }
    @Test fun `comfort alone cannot certify single lane from parallel average`() {
        policy.preset(2); step(150, 30)
        assertEquals(2, policy.downloads)
    }
    @Test fun `one sufficient lane can remain one without a fixed floor`() {
        step(160, 40)
        assertEquals(1, policy.downloads)
    }
    @Test fun `pause keeps useful capacity and resume discards stale underfeed window`() {
        policy.preset(4); step(20, 100)
        val before = policy.downloads
        step(200, 0, playing = false)
        assertEquals(before, policy.downloads)
        step(1, 0)
        assertEquals(before, policy.downloads)
        assertTrue(reasons.any { it == "resumed demand rebaseline" })
    }
    @Test fun `memory pressure takes precedence even during pause`() {
        policy.preset(4); step(10, 100)
        step(10, 0, playing = false, pressure = true)
        assertEquals(1, policy.downloads)
    }
    @Test fun `zero supply connections and ready cache are not predictive bandwidth shortages`() {
        step(10, 40); step(10, 0, -500, opening = 1)
        assertEquals(1, policy.downloads)
        step(10, 5, -500, ready = 20)
        assertEquals(1, policy.downloads)
    }
    @Test fun `admission ceiling cannot be bypassed by falling buffer`() {
        step(10, 40); step(10, 5, -500, useful = false)
        assertEquals(1, policy.downloads)
    }
    @Test fun `high bitrate gains still retain useful parallel capacity`() {
        policy.preset(12); step(20, 180, fileMbps = 90)
        assertEquals(12, policy.downloads)
        step(8, 60, -500, fileMbps = 90)
        assertTrue(policy.downloads >= 12)
    }
    @Test fun `recent underfeed holds recovered capacity instead of oscillating`() {
        step(10, 40); step(8, 10, -500)
        step(20, 60, 1000)
        val effective = policy.downloads
        assertTrue(effective > 1)
        step(100, 60)
        assertEquals(effective, policy.downloads)
    }
    @Test fun `resume restores established capacity only within current room cap`() {
        policy.preset(4); step(20, 100)
        step(10, 0, playing = false, pressure = true)
        assertEquals(1, policy.downloads)
        step(20, 0, playing = false)
        policy.roomCap = 2
        step(1, 0)
        assertEquals(2, policy.downloads)
        assertTrue(reasons.any { it.contains("resume recent effective capacity") })
    }

    @Test fun `fresh slowdown revokes old single lane proof before buffer begins falling`() {
        policy.preset(2)
        step(45, 100)
        assertEquals(2, policy.downloads)
        step(100, 30)
        assertEquals(2, policy.downloads)
    }

}
