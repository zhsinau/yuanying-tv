package com.nuvio.tv.ui.screens.player

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class LtvAudioSpeedTest {
    /** Undecoded sound resets every speed to 1x, as the player does. */
    private class Player(var undecoded: Boolean, val decodable: Boolean = true) : LtvAudioSpeed.Output {
        val notices = ArrayList<String>()
        var reselects = 0
        override var speedNow = 1f
        override fun apply(speed: Float) { speedNow = if (undecoded) 1f else speed }
        override fun reselect() { reselects++ }
        override fun canDecode() = decodable
        override fun notice(text: String) { notices.add(text) }
        override fun checkLater() {}
    }

    @Test fun decodedSoundIsLeftAlone() {
        val p = Player(false); val s = LtvAudioSpeed(p)
        s.audioOutput(false); s.choose(1.5f); s.check()
        assertEquals(1.5f, p.speedNow); assertFalse(s.decode); assertEquals(0, p.reselects); assertTrue(p.notices.isEmpty())
    }

    @Test fun undecodedSoundIsDecodedForSpeedAndGoesBack() {
        val p = Player(true); val s = LtvAudioSpeed(p)
        s.audioOutput(true)
        assertFalse(s.decode)
        s.choose(1.5f)
        assertTrue(s.decode); assertEquals(1, p.reselects)
        p.undecoded = false; s.audioOutput(false); s.check()
        assertEquals(1.5f, p.speedNow)
        s.choose(2f); assertEquals(2f, p.speedNow); assertEquals(1, p.reselects)
        s.choose(1f)
        assertEquals(1f, p.speedNow); assertFalse(s.decode); assertEquals(2, p.reselects)
        p.undecoded = true; s.audioOutput(true); s.check()
        assertFalse(s.decode); assertEquals(1, p.notices.size)
    }

    @Test fun aTrackThatCannotBeDecodedSaysSo() {
        val p = Player(true, decodable = false); val s = LtvAudioSpeed(p)
        s.audioOutput(true); s.choose(1.5f); s.check()
        assertEquals(1f, p.speedNow); assertFalse(s.decode); assertEquals(1, p.notices.size)
        s.check(); assertEquals(1, p.notices.size)
    }

    @Test fun losingTheTrackGoesBackToIt() {
        val p = Player(true); val s = LtvAudioSpeed(p)
        s.audioOutput(true); s.choose(1.25f); s.trackLost()
        assertFalse(s.decode); assertEquals(2, p.reselects); assertEquals(2, p.notices.size)
        s.trackLost(); assertEquals(2, p.reselects)
    }
}
