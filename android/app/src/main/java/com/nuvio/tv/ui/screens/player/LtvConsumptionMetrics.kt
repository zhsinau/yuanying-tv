package com.nuvio.tv.ui.screens.player

/** Loading-thread counters only; readers never acquire a monitor used by playback. */
internal class LtvTrackTiming {
    private val values = LongArray(18)
    @Volatile private var version = 0L
    private var last: Map<String, Any> = emptyMap()
    fun record(kind: Int, bytes: Long, wall: Long, nested: Long = 0, failed: Boolean = false) {
        version++
        val i = kind * 6
        values[i]++; values[i+1] += bytes.coerceAtLeast(0); values[i+2] += wall.coerceAtLeast(0)
        values[i+3] = maxOf(values[i+3], wall); values[i+4] += nested.coerceIn(0, wall.coerceAtLeast(0))
        if (failed) values[i+5]++
        version++
    }
    fun snapshot(): Map<String, Any> {
        repeat(3) {
            val v = version
            if (v and 1L != 0L) return@repeat
            val c = values.copyOf()
            if (v != version) return@repeat
            fun row(i: Int) = mapOf("calls" to c[i], "bytes" to c[i+1], "wallMs" to c[i+2]/1e6,
                "maxMs" to c[i+3]/1e6, "nestedDeliveryWrapperMs" to c[i+4]/1e6,
                "nonReadWallMs" to (c[i+2]-c[i+4])/1e6, "failures" to c[i+5])
            return mapOf("reader" to row(0), "array" to row(6), "metadata" to row(12),
                "consistent" to true).also { last = it }
        }
        return last + ("consistent" to false)
    }
}

/** CPU samples are taken by the loading thread itself, never by the snapshot worker. */
internal class LtvLoadingCpu(private val cpu: () -> Long = { android.os.Debug.threadCpuTimeNanos() }) {
    private var owner: Thread? = null
    private var next = 0L
    private var previousCpu = -1L
    private var previousWall = 0L
    @Volatile private var row: Map<String, Any> = emptyMap()
    private var totalCpu = 0L
    private var totalWall = 0L
    private var samples = 0L
    private var resets = 0L
    fun due(now: Long) = owner !== Thread.currentThread() || now >= next
    fun observe(now: Long, elapsedMs: Long, calls: Long = 0L, position: Long = -1L) {
        val thread = Thread.currentThread()
        if (thread === owner && now < next) return
        val value = try { cpu() } catch (_: RuntimeException) { -1L }
        val changed = owner !== thread || value < previousCpu || value < 0
        if (!changed && previousCpu >= 0 && now >= previousWall) {
            totalCpu += value-previousCpu; totalWall += now-previousWall
        } else resets++
        owner = thread; previousCpu = value; previousWall = now; next = now+1_000_000_000L; samples++
        // This is a low-frequency boundary, not an allocation on every extractor call.
        row = mapOf("threadId" to thread.id, "sampleElapsedMs" to elapsedMs, "samples" to samples,
            "baselineResets" to resets, "available" to (value >= 0), "cpuMs" to totalCpu/1e6,
            "boundaryWallMs" to totalWall/1e6, "extractorCallsAtBoundary" to calls, "inputPositionAtBoundary" to position,
            "scope" to "loading_thread_between_boundaries_includes_loader_rest")
    }
    fun snapshot() = row
}

internal object LtvPhaseTiming {
    fun pendingMs(before: Long, after: Long, phase: String, since: Long, now: Long): Long =
        if (before == after && before and 1L == 0L && phase in setOf("read", "init", "seek") && since > 0 && now >= since)
            (now-since)/1_000_000 else 0L
}

/** Worker-owned: sustained symptoms, at most one capture/sec and 30 captures/session. */
internal class LtvConsumptionStackGate {
    private var since = -1L
    private var last = -1000L
    var captures = 0; private set
    fun acquire(nowMs: Long, eligible: Boolean): Boolean {
        if (!eligible) { since = -1; return false }
        if (since < 0 || nowMs < since) since = nowMs
        if (captures >= 30 || nowMs-since < 3000 || nowMs-last < 1000) return false
        last = nowMs; captures++; return true
    }
}

internal object LtvConsumptionSymptoms {
    fun eligible(aheadMs: Long, allowed: Boolean, contiguous: Long, readerChunk: Long, frontChunk: Long,
                 deliveredMbps: Double, bitrateBps: Long, playing: Boolean, fresh: Boolean): Boolean =
        fresh && playing && aheadMs in 0..4000 && allowed && contiguous > 0 && readerChunk >= 0 &&
            readerChunk == frontChunk && bitrateBps > 0 && deliveredMbps >= 0 && deliveredMbps < bitrateBps/1e6*0.9
}

internal object LtvMemoryFields {
    val names = listOf("MemTotal", "MemAvailable", "MemFree", "Cached", "Buffers", "SwapTotal", "SwapFree")
    fun parse(text: String): Map<String, Long?> {
        val fields = text.lineSequence().mapNotNull { line ->
            val name = line.substringBefore(':')
            if (name !in names || ':' !in line) return@mapNotNull null
            val parts = line.substringAfter(':').trim().split(Regex("\\s+"))
            val n = parts.firstOrNull()?.toLongOrNull()
            val bytes = if (n != null && n >= 0 && parts.getOrNull(1) == "kB" && n <= Long.MAX_VALUE/1024) n*1024 else null
            name to bytes
        }.toMap()
        return names.associate { it+"Bytes" to fields[it] }
    }
}
