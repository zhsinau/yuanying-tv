package com.nuvio.tv.ui.screens.player

import org.junit.Assert.*
import org.junit.Test

class LtvTwoPlacesTest {
    @Test fun aFileReadAtTwoPlacesKeepsBoth() {
        val two = LtvTwoPlaces()
        // 25 December, 00:39: picture near 361 MB, sound near 622 MB, in turn.
        two.opened(296, 172); assertEquals(-1L, two.other(296))
        two.opened(172, 297); assertEquals("once back is not yet a habit", -1L, two.other(172))
        two.opened(297, 173); assertEquals(173L, two.other(297))
        two.opened(173, 298); assertEquals(298L, two.other(174))
        // After a seek the first way back is enough.
        two.opened(400, 174); assertEquals(-1L, two.other(400))
        two.opened(560, 400); assertEquals(-1L, two.other(560))
        two.opened(400, 561); assertEquals(561L, two.other(400))
        // Reading on without going back ends it.
        assertEquals(-1L, two.other(417))
    }
    @Test fun onlyWhatTheFirstSecondsNeedIsUrgent() {
        val piece = 2L * 1024 * 1024
        assertEquals("3.4 GB in 90 minutes", 4, LtvPipelineConfig.urgent(5_000_000, 0, piece))
        assertEquals("60 GB in two hours: the whole window", 22, LtvPipelineConfig.urgent(66_000_000, 0, piece))
        assertEquals(Int.MAX_VALUE, LtvPipelineConfig.urgent(5_000_000, 5_000, piece))
        assertEquals(Int.MAX_VALUE, LtvPipelineConfig.urgent(0, 0, piece))
    }
    @Test fun ordinaryUseNeverGetsThere() {
        val two = LtvTwoPlaces()
        // The index at the end of the file, then the start.
        two.opened(0, -1); two.opened(1600, 0); two.opened(0, 1600)
        assertEquals(-1L, two.other(0))
        // Fast forward several times, and back once.
        two.opened(100, 5); two.opened(200, 103); two.opened(300, 204); two.opened(150, 301)
        assertEquals(-1L, two.other(150))
        // Short jumps.
        two.opened(152, 150); two.opened(150, 152); two.opened(153, 150)
        assertEquals(-1L, two.other(153))
    }
}
