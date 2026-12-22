package com.nuvio.tv.ui.screens.player

import java.util.concurrent.Semaphore

/** A copy of already validated bytes, never an upstream reader or a second consumption cursor. */
internal class LtvCompletedReadWindow {
    companion object {
        const val CAPACITY = 64 * 1024
        // At most 1MiB process-wide, charged to the existing 8MiB delivery reserve.
        private val permits = Semaphore(16)
    }
    @Volatile private var closed = false
    private var bytes: ByteArray? = null
    private var owner: Any? = null
    private var generation = -1L
    private var start = -1L
    private var size = 0
    var hits = 0L; private set
    var fills = 0L; private set
    var invalidations = 0L; private set

    fun invalidate() {
        if (size > 0) invalidations++
        size = 0; owner = null; start = -1L
    }
    @Synchronized fun reset() { closed = false; invalidate() }
    @Synchronized fun close() {
        closed = true
        // A concurrent close must not change the loading thread's copy offsets.
        owner = null
        if (bytes != null) { bytes = null; permits.release() }
    }
    @Synchronized private fun storage(): ByteArray? {
        if (closed) return null
        if (bytes == null) {
            if (!permits.tryAcquire()) return null
            try { bytes = ByteArray(CAPACITY) } catch (_: OutOfMemoryError) { permits.release(); return null }
        }
        return bytes
    }
    /** No fill lambda, allocation, lease or monitor on a hit. */
    fun readCached(target: ByteArray, offset: Int, length: Int, position: Long, generation: Long,
                   owner: Any, available: Int): Int {
        if (closed || length <= 0 || length >= CAPACITY || this.owner !== owner || this.generation != generation ||
            position < start || position-start >= size) return 0
        val data = bytes ?: return 0
        val at = (position-start).toInt()
        val count = minOf(length, size-at, available)
        if (count <= 0) return 0
        System.arraycopy(data, at, target, offset, count)
        hits++
        return count
    }
    /** fill must copy under a short lease; it must not change the DataSource's real position. */
    fun read(target: ByteArray, offset: Int, length: Int, position: Long, generation: Long,
             owner: Any, available: Int, fill: (ByteArray, Int) -> Boolean): Int {
        if (closed || length <= 0 || length >= CAPACITY) { invalidate(); return 0 }
        val data = bytes ?: storage() ?: return 0
        if (this.owner !== owner || this.generation != generation || position < start || position - start >= size) {
            invalidate()
            val count = minOf(CAPACITY, available)
            if (count <= 0 || !fill(data, count)) return 0
            this.owner = owner; this.generation = generation; start = position; size = count; fills++
        } else hits++
        if (closed) { this.owner = null; return 0 }
        val at = (position - start).toInt()
        val count = minOf(length, size - at, available)
        if (count <= 0) return 0
        System.arraycopy(data, at, target, offset, count)
        return count
    }
    fun snapshot(): Map<String, Any> = mapOf("hits" to hits, "fills" to fills,
        "invalidations" to invalidations, "start" to start, "endExclusive" to if(size>0) start+size else -1L,
        "capacityBytes" to if(bytes != null) CAPACITY else 0)
}
