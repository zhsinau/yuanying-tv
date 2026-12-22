package com.nuvio.tv.ui.screens.player

import org.junit.Assert.*
import org.junit.Test

class LtvPlaybackRecoveryTest {
    @Test fun errorRetriesAreBoundedWithoutProgressAndBackOff() {
        val r = LtvPlaybackRecovery()
        assertEquals(1_000L, r.takeErrorRetry(100_000L))
        assertEquals(2_000L, r.takeErrorRetry(100_500L))
        assertEquals(4_000L, r.takeErrorRetry(101_000L))
        assertNull(r.takeErrorRetry(101_500L))
    }

    @Test fun realPlaybackProgressRefillsTheBudget() {
        val r = LtvPlaybackRecovery()
        repeat(3) { assertNotNull(r.takeErrorRetry(10_000L)) }
        assertNull(r.takeErrorRetry(20_000L))
        assertEquals(1_000L, r.takeErrorRetry(40_000L))
    }

    @Test fun stallNeedsFullWindowWithoutDeliveryOrBufferProgress() {
        val r = LtvPlaybackRecovery()
        assertFalse(r.stalled(0L, true, 10L, 5_000L, 5_000L))
        assertFalse(r.stalled(30_000L, true, 10L, 5_000L, 5_000L))
        // A delivered byte restarts the window.
        assertFalse(r.stalled(40_000L, true, 11L, 5_000L, 5_000L))
        assertFalse(r.stalled(84_000L, true, 11L, 5_000L, 5_000L))
        assertTrue(r.stalled(85_000L, true, 11L, 5_000L, 5_000L))
        // Fires once, then needs a fresh window.
        assertFalse(r.stalled(86_000L, true, 11L, 5_000L, 5_000L))
    }

    @Test fun notRebufferingNeverStallsAndSharesTheBudget() {
        val r = LtvPlaybackRecovery()
        assertFalse(r.stalled(0L, false, 0L, 0L, 0L))
        assertFalse(r.stalled(100_000L, false, 0L, 0L, 0L))
        repeat(3) { assertNotNull(r.takeErrorRetry(1_000L)) }
        assertFalse(r.stalled(200_000L, true, 0L, 0L, 1_000L))
        assertFalse(r.stalled(300_000L, true, 0L, 0L, 1_000L))
    }
}
