package com.nuvio.tv.ui.screens.player

import android.app.ActivityManager
import android.content.Context
import android.os.Debug
import android.os.SystemClock
import java.io.File

/** Owned by the existing diagnostic worker. No system/process scan on the loading thread. */
internal class LtvMemoryProbe(context: Context, private val stats: LtvTransportStats,
                             private val clock: () -> Long = { stats.elapsedMs() },
                             private val proc: () -> String = { File("/proc/meminfo").readText() }) {
    private val app = context.applicationContext
    private var nextSystemMs = 0L
    private var nextProcessMs = 0L
    fun sample(force: Boolean = false) {
        val now = clock()
        if (force || now >= nextSystemMs) {
            nextSystemMs = now+5000
            val row = linkedMapOf<String, Any>("sampleElapsedMs" to now, "units" to "bytes",
                "source" to "proc_meminfo_and_ActivityManager")
            val parsed = try { LtvMemoryFields.parse(proc()) }
                catch (error: Exception) { row["procExceptionType"] = error.javaClass.simpleName; LtvMemoryFields.parse("") }
            row["proc"] = parsed
            row["unavailableFields"] = parsed.filterValues { it == null }.keys.toList()
            try {
                val info = ActivityManager.MemoryInfo()
                (app.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager).getMemoryInfo(info)
                row["amAvailBytes"] = info.availMem; row["amTotalBytes"] = info.totalMem
                row["amThresholdBytes"] = info.threshold; row["amLowMemory"] = info.lowMemory
            } catch (error: Exception) { row["amExceptionType"] = error.javaClass.simpleName }
            stats.systemMemorySnapshot = row
        }
        if (!force && now < nextProcessMs) return
        nextProcessMs = now+30_000
        val row = linkedMapOf<String, Any>("processSampleAtMs" to SystemClock.elapsedRealtime(),
            "processSampleElapsedMs" to now, "processMemoryUnits" to "KiB_unless_Bytes_suffix",
            "processMemoryScope" to "self_PSS_RSS_not_additive_with_heap_summaries")
        try {
            val info = Debug.MemoryInfo()
            Debug.getMemoryInfo(info)
            row["processPssKiB"] = info.totalPss; row["processPrivateDirtyKiB"] = info.totalPrivateDirty
            row["nativeHeapAllocatedBytes"] = Debug.getNativeHeapAllocatedSize()
            for (key in listOf("summary.java-heap", "summary.native-heap", "summary.graphics", "summary.system"))
                info.getMemoryStat(key)?.toLongOrNull()?.let { row[key+"KiB"] = it }
        } catch (error: Exception) { row["processSampleExceptionType"] = error.javaClass.simpleName }
        try {
            File("/proc/self/status").useLines { lines -> lines.forEach { line ->
                if (line.startsWith("VmRSS:") || line.startsWith("VmSwap:"))
                    line.substringAfter(':').trim().substringBefore(' ').toLongOrNull()?.let { row[line.substringBefore(':')+"KiB"] = it }
            } }
        } catch (error: Exception) { row["statusExceptionType"] = error.javaClass.simpleName }
        try {
            val runtime = Debug.getRuntimeStats()
            row["gcRuntimeStats"] = listOf("art.gc.gc-count", "art.gc.gc-time", "art.gc.blocking-gc-count",
                "art.gc.blocking-gc-time", "art.gc.bytes-allocated", "art.gc.bytes-freed").associateWith { runtime[it]?.toLongOrNull() }
            row["gcUnits"] = "counts_bytes_and_milliseconds_as_named_by_ART"
        } catch (error: Exception) { row["gcExceptionType"] = error.javaClass.simpleName }
        stats.processMemorySnapshot = row
    }
}
