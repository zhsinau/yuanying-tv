package com.nuvio.tv.ui.screens.player

import android.view.KeyEvent
import kotlin.math.exp

/**
 * Moving through a film with LEFT and RIGHT: a press moves ten seconds, a hold moves smoothly and
 * faster the longer it lasts. The player itself jumps once, shortly after the keys are left alone,
 * so a long way costs one reload. It only decides; the activity draws and seeks.
 */
internal class LtvScrub(private val clock: () -> Long) {
    enum class Action { PASS, SWALLOW, STARTED, JUMP, CANCEL, RETURN }
    var active = false
        private set
    /** Where the film would continue. */
    var targetMs = 0L
        private set
    var originMs = 0L
        private set
    private var durationMs = 0L
    private var exact = 0.0
    private var direction = 0
    private var heldSince = 0L
    private var lastKeyAt = 0L
    private var movedAt = 0L
    private var swallowUp = -1
    private var jumpedAt = Long.MIN_VALUE / 2
    /** Still held although the movement ended with OK or BACK. */
    private var ignored = 0

    /** [usable]: LEFT and RIGHT belong to the film now, not to the buttons on screen. */
    fun onKey(code: Int, down: Boolean, repeat: Int, usable: Boolean, positionMs: Long, lengthMs: Long): Action {
        if (!down && code == swallowUp) { swallowUp = -1; return Action.SWALLOW }
        val way = when (code) {
            KeyEvent.KEYCODE_DPAD_RIGHT, KeyEvent.KEYCODE_MEDIA_FAST_FORWARD -> 1
            KeyEvent.KEYCODE_DPAD_LEFT, KeyEvent.KEYCODE_MEDIA_REWIND -> -1
            else -> 0
        }
        if (way != 0 && way == ignored) {
            if (!down || repeat == 0) ignored = 0
            if (!down || repeat > 0) return Action.SWALLOW
        }
        if (way == 0) {
            if (!active) {
                // BACK a moment too late to cancel must not close the film.
                if (code != KeyEvent.KEYCODE_BACK || !down || clock() - jumpedAt >= RETURN_MS) return Action.PASS
                swallowUp = code; jumpedAt = Long.MIN_VALUE / 2
                return Action.RETURN
            }
            return when (code) {
                in CONFIRM -> if (down) { swallowUp = code; ignored = direction; finish(); jumpedAt = clock(); Action.JUMP } else Action.SWALLOW
                KeyEvent.KEYCODE_BACK -> if (down) { swallowUp = code; ignored = direction; finish(); Action.CANCEL } else Action.SWALLOW
                in VOLUME -> Action.PASS
                else -> Action.SWALLOW
            }
        }
        if (!down) {
            if (!active) return Action.PASS
            if (way == direction) { direction = 0; lastKeyAt = clock() }
            return Action.SWALLOW
        }
        if (repeat > 0) {
            // A hold that began on something else, such as a button, is not ours.
            if (!active) return Action.PASS
            lastKeyAt = clock()
            return Action.SWALLOW
        }
        if (!active && (!usable || lengthMs <= 0)) return Action.PASS
        val started = !active
        if (started) {
            active = true; jumpedAt = Long.MIN_VALUE / 2; originMs = positionMs.coerceIn(0, lengthMs); durationMs = lengthMs; exact = originMs.toDouble()
        }
        val now = clock()
        direction = way; heldSince = now; lastKeyAt = now; movedAt = now
        move(way * STEP_MS.toDouble())
        return if (started) Action.STARTED else Action.SWALLOW
    }

    /** Called for every drawn frame while [active]. True when it is time to jump to [targetMs]. */
    fun onFrame(): Boolean {
        if (!active) return false
        val now = clock()
        if (direction != 0) {
            // Android repeats a held key about twenty times a second; without repeats it was let go unseen.
            if (now - lastKeyAt > LOST_KEY_MS) direction = 0
            else {
                val held = now - heldSince - HOLD_AFTER_MS
                if (held > 0) move(direction * speed(held) * (now - maxOf(movedAt, heldSince + HOLD_AFTER_MS)))
                movedAt = now
                return false
            }
        }
        if (now - lastKeyAt < SETTLE_MS) return false
        finish()
        jumpedAt = now
        return true
    }

    fun stop() { finish(); swallowUp = -1; ignored = 0 }
    private fun finish() { active = false; direction = 0 }

    private fun move(by: Double) {
        // Never onto the very end by itself: that would close the film as watched.
        val last = maxOf(originMs, durationMs - END_MARGIN_MS)
        exact = (exact + by).coerceIn(0.0, last.toDouble())
        targetMs = exact.toLong()
    }

    /** Film time per real time after [heldMs] of smooth movement. */
    private fun speed(heldMs: Long): Double {
        val most = (durationMs / 1000.0 / WHOLE_FILM_SECONDS).coerceIn(30.0, 600.0)
        return (START_SPEED * exp(GROWTH * maxOf(0L, heldMs - 1000L) / 1000.0)).coerceAtMost(most)
    }

    companion object {
        const val STEP_MS = 10_000L
        const val SETTLE_MS = 500L
        /** The target stays on screen this long after the jump. */
        const val RETURN_MS = 1_000L
        const val HOLD_AFTER_MS = 350L
        const val LOST_KEY_MS = 1_000L
        const val END_MARGIN_MS = 10_000L
        private const val START_SPEED = 10.0
        private const val GROWTH = .9
        /** At full speed a whole film takes this long. */
        private const val WHOLE_FILM_SECONDS = 20.0
        private val CONFIRM = setOf(KeyEvent.KEYCODE_DPAD_CENTER, KeyEvent.KEYCODE_ENTER, KeyEvent.KEYCODE_NUMPAD_ENTER,
            KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE, KeyEvent.KEYCODE_MEDIA_PLAY)
        private val VOLUME = setOf(KeyEvent.KEYCODE_VOLUME_UP, KeyEvent.KEYCODE_VOLUME_DOWN, KeyEvent.KEYCODE_VOLUME_MUTE)

        fun time(ms: Long): String {
            val s = ms / 1000
            return if (s >= 3600) "%d:%02d:%02d".format(s / 3600, s % 3600 / 60, s % 60) else "%02d:%02d".format(s / 60, s % 60)
        }
    }
}
