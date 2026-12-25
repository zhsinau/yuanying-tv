package com.nuvio.tv.ui.screens.player

/**
 * Some MP4 files keep the sound hundreds of megabytes away from the picture of the same moment. The
 * extractor then reads a little here, a little there, and back. With a window at one place only,
 * every jump threw away what the other place had ready, and playback stopped every few seconds.
 *
 * Says where the other place is once a file has gone back and forth. A file read in order, a seek,
 * or the one look at the index at the end of a file never gets there.
 */
internal class LtvTwoPlaces {
    private var other = -1L
    private var returns = 0
    private var known = false
    private var arrivedAt = -1L

    /** The reader opens at piece [at] after it last read piece [left]. */
    @Synchronized fun opened(at: Long, left: Long) {
        if (left < 0 || at - left in -NEAR..NEAR) return
        returns = if (other >= 0 && at - other in -1..NEAR) returns + 1 else 0
        if (returns >= 2) known = true
        other = left
        arrivedAt = at
    }

    /** The piece to go on from at the other place while the reader is at [front], or negative. */
    @Synchronized fun other(front: Long): Long {
        if (other < 0 || returns < (if (known) 1 else 2)) return -1L
        // It reads on here without going back: an ordinary stretch of the file.
        if (front - arrivedAt !in -1..STAYED || other - front in -NEAR..NEAR) return -1L
        return other
    }

    companion object {
        const val NEAR = 8L
        const val STAYED = 16L
    }
}
