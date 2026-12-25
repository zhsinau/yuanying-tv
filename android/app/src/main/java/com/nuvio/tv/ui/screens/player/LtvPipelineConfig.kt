package com.nuvio.tv.ui.screens.player

/** Live bounds for the existing session scheduler, not a separate download owner. */
internal class LtvPipelineConfig(
    val fileLength: Long,
    val parallelism: () -> Int,
    val horizonChunks: () -> Int,
    val budgetBytes: () -> Long,
    val onReservedBytes: (Long) -> Unit = {},
    val reclaimForPressure: () -> Boolean = { true },
    val reclaimReason: () -> String = { "memory_pressure" },
    /** While playback has nothing to play: how many pieces, from the first missing one, may be on their way. */
    val urgentChunks: () -> Int = { Int.MAX_VALUE }
) {
    companion object {
        const val COMFORT_MS = 5_000L
        /**
         * What a file of this [bitrate] needs for its first seconds after a start or a jump, plus two.
         * All pieces at once share the line equally, and the one that is needed first comes no sooner than the last.
         * A file with a high bitrate needs them all. Unknown: no limit.
         */
        fun urgent(bitrate: Long, aheadMs: Long, pieceBytes: Long): Int =
            if (bitrate <= 0L || aheadMs >= COMFORT_MS) Int.MAX_VALUE
            else ((bitrate / 8 * COMFORT_MS / 1000 + pieceBytes - 1) / pieceBytes).toInt() + 2
    }
}
