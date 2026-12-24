package com.nuvio.tv.ui.screens.player

import android.view.KeyEvent.*
import com.nuvio.tv.ui.screens.player.LtvScrub.Action
import org.junit.Assert.*
import org.junit.Test

class LtvScrubTest {
    private var now = 0L
    private val hour = 3_600_000L
    private val scrub = LtvScrub { now }
    private fun key(code: Int, down: Boolean, repeat: Int = 0, usable: Boolean = true, at: Long = hour / 2, length: Long = 2 * hour) =
        scrub.onKey(code, down, repeat, usable, at, length)
    /** Holds for [ms] with the repeats Android sends; returns the way moved. */
    private fun hold(code: Int, ms: Long): Long {
        val before = scrub.targetMs; val until = now + ms; var n = 0
        while (now < until) { now += 16; if (now % 48 < 16) key(code, true, ++n); assertFalse(scrub.onFrame()) }
        return Math.abs(scrub.targetMs - before)
    }

    @Test fun aPressMovesTenSecondsAndJumpsByItself() {
        assertEquals(Action.STARTED, key(KEYCODE_DPAD_RIGHT, true))
        now += 80; assertEquals(Action.SWALLOW, key(KEYCODE_DPAD_RIGHT, false))
        assertFalse(scrub.onFrame())
        now += 200; assertEquals(Action.SWALLOW, key(KEYCODE_DPAD_RIGHT, true)); now += 80; key(KEYCODE_DPAD_RIGHT, false)
        now += LtvScrub.SETTLE_MS - 1; assertFalse(scrub.onFrame())
        now += 1; assertTrue(scrub.onFrame())
        assertEquals(hour / 2 + 20_000, scrub.targetMs)
        assertFalse(scrub.active)
    }
    @Test fun aHoldIsSmoothAndGetsFaster() {
        key(KEYCODE_DPAD_LEFT, true)
        hold(KEYCODE_DPAD_LEFT, LtvScrub.HOLD_AFTER_MS)
        assertEquals((hour / 2 - 10_000).toDouble(), scrub.targetMs.toDouble(), 200.0)
        val first = hold(KEYCODE_DPAD_LEFT, 1_000)
        assertTrue("first second $first", first in 9_000..11_500)
        hold(KEYCODE_DPAD_LEFT, 2_000)
        val fourth = hold(KEYCODE_DPAD_LEFT, 1_000)
        assertTrue("fourth second $fourth", fourth in 80_000..180_000)
        // One frame never jumps far compared with the one before it.
        key(KEYCODE_DPAD_LEFT, false)
        val stopped = scrub.targetMs; now += 100; scrub.onFrame(); assertEquals(stopped, scrub.targetMs)
    }
    @Test fun aLongFilmIsCrossedInLessThanHalfAMinuteAndNotLeftAtItsEnd() {
        key(KEYCODE_DPAD_RIGHT, true, at = 0)
        hold(KEYCODE_DPAD_RIGHT, 27_000)
        assertEquals(2 * hour - LtvScrub.END_MARGIN_MS, scrub.targetMs)
    }
    @Test fun nearTheEndRightNeverGoesBack() {
        key(KEYCODE_DPAD_RIGHT, true, at = 2 * hour - 3_000)
        assertEquals(2 * hour - 3_000, scrub.targetMs)
    }
    @Test fun okJumpsAtOnceAndBackReturns() {
        key(KEYCODE_DPAD_RIGHT, true); hold(KEYCODE_DPAD_RIGHT, 1_000)
        assertEquals(Action.JUMP, key(KEYCODE_DPAD_CENTER, true))
        assertEquals(Action.SWALLOW, key(KEYCODE_DPAD_CENTER, false))
        // RIGHT is still down: it does nothing until pressed anew.
        assertEquals(Action.SWALLOW, key(KEYCODE_DPAD_RIGHT, true, 30))
        assertEquals(Action.SWALLOW, key(KEYCODE_DPAD_RIGHT, false))
        assertEquals(Action.STARTED, key(KEYCODE_DPAD_RIGHT, true))
        assertEquals(Action.CANCEL, key(KEYCODE_BACK, true))
        assertEquals(Action.SWALLOW, key(KEYCODE_BACK, false))
        assertEquals(Action.PASS, key(KEYCODE_BACK, true))
    }
    @Test fun backJustAfterTheJumpReturnsInsteadOfClosing() {
        key(KEYCODE_DPAD_RIGHT, true); key(KEYCODE_DPAD_RIGHT, false)
        now += LtvScrub.SETTLE_MS; assertTrue(scrub.onFrame())
        now += 300; assertEquals(Action.RETURN, key(KEYCODE_BACK, true)); assertEquals(hour / 2, scrub.originMs)
        assertEquals(Action.SWALLOW, key(KEYCODE_BACK, false))
        assertEquals(Action.PASS, key(KEYCODE_BACK, true))
    }
    @Test fun keysForTheButtonsOnScreenAreLeftAlone() {
        assertEquals(Action.PASS, key(KEYCODE_DPAD_RIGHT, true, usable = false))
        assertEquals(Action.PASS, key(KEYCODE_DPAD_RIGHT, true, 3))
        assertEquals(Action.PASS, key(KEYCODE_DPAD_RIGHT, false))
        assertEquals(Action.PASS, key(KEYCODE_DPAD_RIGHT, true, length = -1))
        assertEquals(Action.PASS, key(KEYCODE_DPAD_CENTER, true))
    }
    @Test fun aLostKeyUpDoesNotRunAway() {
        key(KEYCODE_DPAD_RIGHT, true); hold(KEYCODE_DPAD_RIGHT, 1_000)
        now += LtvScrub.LOST_KEY_MS + 1
        val at = scrub.targetMs
        assertTrue(scrub.onFrame())
        assertEquals(at, scrub.targetMs)
    }
    @Test fun theTimeIsReadable() {
        assertEquals("1:23:40", LtvScrub.time(5_020_000)); assertEquals("09:05", LtvScrub.time(545_000))
    }
}
