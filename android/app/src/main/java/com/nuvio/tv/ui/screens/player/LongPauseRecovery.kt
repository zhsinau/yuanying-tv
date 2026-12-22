package com.nuvio.tv.ui.screens.player

/** One retry of an IO-failed existing player after a genuinely long pause. */
internal class LongPauseRecovery {
    private var pausedAt = -1L
    private var resumedAt = -1L
    private var available = false
    var lastPauseDurationMs = 0L
        private set
    fun playWhenReady(ready: Boolean, now: Long) {
        if (!ready) { if (pausedAt < 0) pausedAt = now; return }
        if (pausedAt >= 0) {
            lastPauseDurationMs = (now - pausedAt).coerceAtLeast(0L)
            available = lastPauseDurationMs >= 60_000L
            resumedAt = now
            pausedAt = -1L
        }
    }
    fun takeIoRetry(errorCode: Int, now: Long): Boolean {
        if (!available || errorCode !in setOf(2000,2001,2002) || now-resumedAt !in 0L..120_000L) return false
        available = false
        return true
    }
    fun seek() { available = false }
}
