package com.nuvio.tv.ui.screens.player

/** Single loading-thread writer; bounded snapshots never lock that thread or allocate in record(). */
internal class LtvDeliveryReadMetrics {
    private val counts = LongArray(2 * 16)
    @Volatile private var version = 0L
    private var last: Map<String, Any> = emptyMap()
    private fun bucket(n: Int) = when { n <= 8 -> 0; n <= 64 -> 1; n <= 1024 -> 2; n <= 8192 -> 3; else -> 4 }
    fun record(direct: Boolean, requested: Int, returned: Int, nanos: Long, wrapperStart: Long = 0L): Long {
        version++
        val at = if (direct) 16 else 0
        counts[at]++; counts[at + 1] += returned.coerceAtLeast(0).toLong()
        counts[at + 2] += nanos.coerceAtLeast(0)
        counts[at + 3 + bucket(requested)]++
        if (returned > 0) counts[at + 8 + bucket(returned)]++ else counts[at + 13]++
        val full = if (wrapperStart > 0) (System.nanoTime()-wrapperStart).coerceAtLeast(nanos) else nanos
        counts[at+14] += full.coerceAtLeast(0)
        version++
        return full
    }
    fun snapshot(): Map<String, Any> {
        repeat(3) {
            val before = version
            if (before and 1L != 0L) return@repeat
            val copy = counts.copyOf()
            if (before != version) return@repeat
            fun row(at: Int) = mapOf("calls" to copy[at], "bytes" to copy[at+1], "wallMs" to copy[at+2]/1e6,
                "requestedBuckets_8_64_1024_8192_larger" to copy.slice(at+3..at+7),
                "returnedBuckets_8_64_1024_8192_larger" to copy.slice(at+8..at+12), "nonPositive" to copy[at+13],
                "wrapperWallMs" to copy[at+14]/1e6, "wrapperUncountedMs" to (copy[at+14]-copy[at+2])/1e6)
            return mapOf("byteArray" to row(0), "byteBuffer" to row(16), "consistent" to true).also { last = it }
        }
        return last + ("consistent" to false)
    }
}
