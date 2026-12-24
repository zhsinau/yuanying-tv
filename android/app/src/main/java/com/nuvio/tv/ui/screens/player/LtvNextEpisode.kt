package com.nuvio.tv.ui.screens.player

import android.view.KeyEvent

/**
 * Near the end of an episode, holding RIGHT asks whether to play the next one. A short press
 * still seeks: it is passed on when the key comes up, because the first press alone would
 * already move the position by minutes.
 */
internal class LtvNextEpisode(private val available: Boolean) {
    enum class Action { PASS, SWALLOW, WAIT_FOR_HOLD, REPLAY_PRESS, PLAY_NEXT, CLOSE }
    private var held = false
    private var asked = false
    var showing = false
        private set

    fun onKey(code: Int, down: Boolean, repeat: Int, positionMs: Long, durationMs: Long): Action {
        if (showing) return when {
            code == KeyEvent.KEYCODE_DPAD_RIGHT && !down -> { asked = false; Action.SWALLOW }
            down && repeat == 0 && code in CONFIRM -> Action.PLAY_NEXT
            !down && code == KeyEvent.KEYCODE_BACK -> { showing = false; Action.CLOSE }
            code in SYSTEM -> Action.PASS
            else -> Action.SWALLOW
        }
        if (code != KeyEvent.KEYCODE_DPAD_RIGHT) { held = false; return Action.PASS }
        if (down) {
            if (held || asked) return Action.SWALLOW
            if (repeat > 0 || !available || !nearEnd(positionMs, durationMs)) return Action.PASS
            held = true
            return Action.WAIT_FOR_HOLD
        }
        if (asked) { asked = false; return Action.SWALLOW }
        if (!held) return Action.PASS
        held = false
        return Action.REPLAY_PRESS
    }

    /** The key stayed down for [HOLD_MS]. True when the question is to be shown. */
    fun onHeld(): Boolean {
        if (!held) return false
        held = false; asked = true; showing = true
        return true
    }

    fun hide() { showing = false }

    companion object {
        const val HOLD_MS = 600L
        const val SHOWN_MS = 8_000L
        private val CONFIRM = setOf(KeyEvent.KEYCODE_DPAD_CENTER, KeyEvent.KEYCODE_ENTER, KeyEvent.KEYCODE_NUMPAD_ENTER)
        private val SYSTEM = setOf(KeyEvent.KEYCODE_VOLUME_UP, KeyEvent.KEYCODE_VOLUME_DOWN, KeyEvent.KEYCODE_VOLUME_MUTE)

        /** The same point from which an episode counts as watched (watchedThrough in Dart). */
        fun nearEnd(positionMs: Long, durationMs: Long): Boolean {
            if (durationMs <= 0 || positionMs < 0 || positionMs > durationMs) return false
            val seen = positionMs.toDouble() / durationMs
            return seen >= .92 || (durationMs - positionMs <= 300_000 && seen >= .75)
        }
    }
}
