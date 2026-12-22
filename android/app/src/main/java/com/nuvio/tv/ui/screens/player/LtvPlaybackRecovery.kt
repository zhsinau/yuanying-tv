package com.nuvio.tv.ui.screens.player

/**
 * Bounded in-place recovery for an already started player, so a dead read or a wedged
 * rebuffer no longer needs "exit and reopen". It only decides; the activity re-prepares
 * at the current position. Range, connection pool, chunk size, concurrency and memory
 * budgets are untouched.
 *
 * Budget: [maxAttempts] recoveries without real progress. The budget refills only after
 * playback has advanced [progressResetMs] past the position of the last recovery, so a
 * permanently broken source still ends in the existing failure message.
 */
internal class LtvPlaybackRecovery(
    private val maxAttempts: Int = 3,
    private val progressResetMs: Long = 30_000L,
    private val stallMs: Long = 45_000L,
) {
    private var attempts = 0
    private var anchorPositionMs = -1L
    private var stallSinceMs = -1L
    private var lastDelivered = -1L
    private var lastBufferedMs = -1L

    val used: Int get() = attempts

    private fun refill(positionMs: Long) {
        if (anchorPositionMs >= 0L && positionMs - anchorPositionMs >= progressResetMs) {
            attempts = 0
            anchorPositionMs = -1L
        }
    }

    private fun take(positionMs: Long): Boolean {
        refill(positionMs)
        if (attempts >= maxAttempts) return false
        attempts++
        anchorPositionMs = positionMs
        return true
    }

    /** Network-caused player error: delay before re-prepare, or null when the budget is spent. */
    fun takeErrorRetry(positionMs: Long): Long? =
        if (take(positionMs)) 1_000L shl (attempts - 1).coerceIn(0, 3) else null

    /**
     * Called once per UI tick. True once when a rebuffer after first READY has delivered no
     * byte to the extractor and moved no buffered position for [stallMs].
     */
    fun stalled(nowMs: Long, rebuffering: Boolean, deliveredBytes: Long, bufferedPositionMs: Long, positionMs: Long): Boolean {
        if (!rebuffering) { stallSinceMs = -1L; return false }
        if (stallSinceMs < 0L || deliveredBytes != lastDelivered || bufferedPositionMs != lastBufferedMs) {
            stallSinceMs = nowMs; lastDelivered = deliveredBytes; lastBufferedMs = bufferedPositionMs
            return false
        }
        if (nowMs - stallSinceMs < stallMs) return false
        stallSinceMs = -1L
        return take(positionMs)
    }
}
