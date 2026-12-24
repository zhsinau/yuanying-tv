package com.nuvio.tv.ui.screens.player

import android.view.KeyEvent
import com.nuvio.tv.ui.screens.player.LtvNextEpisode.Action
import org.junit.Assert.*
import org.junit.Test

class LtvNextEpisodeTest {
    private val hour = 3_600_000L
    private val right = KeyEvent.KEYCODE_DPAD_RIGHT
    private fun LtvNextEpisode.right(down: Boolean, at: Long, repeat: Int = 0) = onKey(right, down, repeat, at, hour)

    @Test fun nearEndMatchesTheWatchedRule() {
        assertFalse(LtvNextEpisode.nearEnd(hour * 91 / 100, hour))
        assertTrue(LtvNextEpisode.nearEnd(hour * 92 / 100, hour))
        val short = 40 * 60_000L
        assertTrue(LtvNextEpisode.nearEnd(short - 300_000, short))
        assertFalse(LtvNextEpisode.nearEnd(short - 301_000, short))
        assertFalse(LtvNextEpisode.nearEnd(0, 60_000))
        assertFalse(LtvNextEpisode.nearEnd(5, -1))
    }
    @Test fun beforeTheEndAndWithoutANextEpisodeRightIsUntouched() {
        for (next in listOf(LtvNextEpisode(true) to hour / 2, LtvNextEpisode(false) to hour - 1000)) {
            assertEquals(Action.PASS, next.first.right(true, next.second))
            assertEquals(Action.PASS, next.first.right(true, next.second, 1))
            assertFalse(next.first.onHeld())
            assertEquals(Action.PASS, next.first.right(false, next.second))
        }
    }
    @Test fun shortPressNearTheEndStillSeeksOnce() {
        val next = LtvNextEpisode(true)
        assertEquals(Action.WAIT_FOR_HOLD, next.right(true, hour - 1000))
        assertEquals(Action.REPLAY_PRESS, next.right(false, hour - 1000))
        assertFalse(next.onHeld())
    }
    @Test fun aHoldThatBeganEarlierKeepsSeekingPastTheMark() {
        val next = LtvNextEpisode(true)
        assertEquals(Action.PASS, next.right(true, hour / 2))
        assertEquals(Action.PASS, next.right(true, hour - 1000, 5))
        assertEquals(Action.PASS, next.right(false, hour - 1000))
    }
    @Test fun holdingAsksAndOkPlaysTheNext() {
        val next = LtvNextEpisode(true)
        next.right(true, hour - 1000)
        assertEquals(Action.SWALLOW, next.right(true, hour - 1000, 1))
        assertTrue(next.onHeld())
        assertEquals(Action.SWALLOW, next.right(true, hour - 1000, 2))
        assertEquals(Action.SWALLOW, next.right(false, hour - 1000))
        assertEquals(Action.PLAY_NEXT, next.onKey(KeyEvent.KEYCODE_DPAD_CENTER, true, 0, hour - 1000, hour))
    }
    @Test fun backClosesTheQuestionAndPlaybackKeysWorkAgain() {
        val next = LtvNextEpisode(true)
        next.right(true, hour - 1000); next.onHeld(); next.right(false, hour - 1000)
        assertEquals(Action.SWALLOW, next.onKey(KeyEvent.KEYCODE_BACK, true, 0, hour - 1000, hour))
        assertEquals(Action.CLOSE, next.onKey(KeyEvent.KEYCODE_BACK, false, 0, hour - 1000, hour))
        assertFalse(next.showing)
        assertEquals(Action.PASS, next.onKey(KeyEvent.KEYCODE_BACK, true, 0, hour - 1000, hour))
        assertEquals(Action.WAIT_FOR_HOLD, next.right(true, hour - 1000))
    }
    @Test fun releasingAfterTheQuestionTimedOutDoesNotSeek() {
        val next = LtvNextEpisode(true)
        next.right(true, hour - 1000); next.onHeld(); next.hide()
        assertEquals(Action.SWALLOW, next.right(true, hour - 1000, 40))
        assertEquals(Action.SWALLOW, next.right(false, hour - 1000))
        assertEquals(Action.WAIT_FOR_HOLD, next.right(true, hour - 1000))
    }
}
