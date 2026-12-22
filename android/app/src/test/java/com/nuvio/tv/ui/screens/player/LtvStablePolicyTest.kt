package com.nuvio.tv.ui.screens.player

import org.junit.Assert.*
import org.junit.Test

class LtvStablePolicyTest {
    private fun row(p: AutoSpeedupPolicy, t: Int, bytes: Long, ahead: Long = 10_000) = AutoSpeedupPolicy.Sample(
        nowMs = t * 1000L, aheadMs = ahead, loading = true, rebuffers = 0, bytes = bytes,
        fileBitrate = 83_127_657, userBudget = true, memoryHealthy = true,
        bodyReaders = p.downloads, executingRequests = p.downloads, multiActive = true,
        readyAtMs = 0L, canAddUsefulTask = true, supplyReason = "useful_work_available")

    @Test fun decliningBufferAboveWholeFileAverageDoesNotBounceOnFifteenPercentGain() {
        val p = AutoSpeedupPolicy(24, 2L * 1024 * 1024, false)
        p.preset(14)
        var bytes = 0L
        val changes = mutableListOf<String>()
        for (t in 0..100) {
            bytes += 11_000_000 // 88Mbps, above the whole-file average but not this local VBR demand.
            p.onSample(row(p, t, bytes, (14_000L - t * 50L).coerceAtLeast(0)))
            p.lastChange?.let(changes::add)
        }
        assertTrue(changes.joinToString("\n"), p.downloads > 15)
        assertFalse(changes.joinToString("\n"), changes.any { it.contains("no gain") })
    }

    @Test fun realThroughputLossStillRejectsTrialAndPressureStillReducesDownloads() {
        val p = AutoSpeedupPolicy(24, 2L * 1024 * 1024, false)
        p.preset(14)
        var bytes = 0L
        var rejected = false
        for (t in 0..90) {
            bytes += if (p.downloads > 14) 6_000_000 else 11_000_000
            p.onSample(row(p, t, bytes))
            if (p.lastChange?.contains("no gain") == true) rejected = true
        }
        assertTrue("a materially slower executed trial must still roll back", rejected)
        val before = p.downloads
        p.onSample(row(p, 91, bytes).copy(memoryShort = true))
        assertTrue(p.downloads < before)
    }
}
