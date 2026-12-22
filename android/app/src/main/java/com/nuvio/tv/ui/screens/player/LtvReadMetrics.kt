package com.nuvio.tv.ui.screens.player

import java.util.concurrent.atomic.AtomicLongArray

/** Counters only; no logging, allocation, CPU query or shared monitor in record(). */
internal class LtvReadMetrics {
    private val values = AtomicLongArray(12)
    fun record(bytes: Long, readNanos: Long, processingNanos: Long, gapNanos: Long, cpuNanos: Long) {
        values.incrementAndGet(0)
        if (bytes > 0) {
            values.addAndGet(1, bytes)
            values.incrementAndGet(when { bytes <= 1024 -> 6; bytes <= 4096 -> 7; bytes <= 8192 -> 8; else -> 9 })
        } else values.incrementAndGet(10)
        values.addAndGet(2, readNanos.coerceAtLeast(0))
        values.addAndGet(3, processingNanos.coerceAtLeast(0))
        values.addAndGet(4, gapNanos.coerceAtLeast(0))
        if (cpuNanos >= 0) { values.addAndGet(5,cpuNanos); values.incrementAndGet(11) }
    }
    fun add(other: LtvReadMetrics) { for (i in 0 until values.length()) values.addAndGet(i,other.values.get(i)) }
    fun snapshot(): Map<String,Any> = mapOf(
        "calls" to values.get(0), "bytes" to values.get(1),
        "readMs" to values.get(2)/1e6, "processingMs" to values.get(3)/1e6,
        "interReadMs" to values.get(4)/1e6, "sampledThreadCpuMs" to values.get(5)/1e6,
        "cpuSamples" to values.get(11), "nonPositiveReads" to values.get(10),
        "returnedBytesBuckets" to mapOf("1_1024" to values.get(6), "1025_4096" to values.get(7),
            "4097_8192" to values.get(8), "8193_plus" to values.get(9)))
}
