package com.nuvio.tv.ui.screens.player

private const val EXPERIMENT_MB = 1024L * 1024L

/** Only the four approved configurations; no arbitrary parameter input or persisted override. */
internal enum class LtvExperimentConfig(val label: String, val pieceBytes: Long, val initialDownloads: Int, val maxDownloads: Int) {
    BASELINE("基线：8MiB，原升档策略 → 8路", 8 * EXPERIMENT_MB, 0, 8),
    A("实验A：8MiB，6 → 12路", 8 * EXPERIMENT_MB, 6, 12),
    B("实验B：2MiB，6 → 12路", 2 * EXPERIMENT_MB, 6, 12),
    C("实验C：2MiB，12 → 24路", 2 * EXPERIMENT_MB, 12, 24);

    val prefetchDepth: Int get() = (RANGE_BYTES / pieceBytes).toInt()
    fun deviceMax(small: Boolean): Int = if (small) minOf(6, maxDownloads) else maxDownloads
    fun readAhead(current: Int, roomBytes: Long, downloads: Int): Int =
        AutoSpeedupPolicy.readAheadPieces(current, roomBytes, pieceBytes, downloads,
            RANGE_BYTES - HANDOFF_BYTES, referencePieceBytes = HANDOFF_BYTES)

    companion object {
        const val MB = EXPERIMENT_MB
        const val SESSION_BYTES = 300 * MB
        const val RANGE_BYTES = 200 * MB
        const val HANDOFF_BYTES = 8 * MB
    }
}
