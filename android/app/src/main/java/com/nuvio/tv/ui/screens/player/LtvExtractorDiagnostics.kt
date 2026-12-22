package com.nuvio.tv.ui.screens.player

import android.net.Uri
import androidx.media3.common.C
import androidx.media3.common.DataReader
import androidx.media3.common.Format
import androidx.media3.common.Tracks
import androidx.media3.common.util.ParsableByteArray
import androidx.media3.exoplayer.source.ProgressiveMediaExtractor
import androidx.media3.extractor.ExtractorOutput
import androidx.media3.extractor.PositionHolder
import androidx.media3.extractor.TrackOutput
import java.util.concurrent.CopyOnWriteArrayList

/** Delegates every media operation unchanged; only the existing diagnostic worker takes snapshots/stacks. */
@androidx.annotation.OptIn(markerClass = [androidx.media3.common.util.UnstableApi::class])
internal class LtvExtractorDiagnostics(private val delegate: ProgressiveMediaExtractor,
                                     private val stats: LtvTransportStats) : ProgressiveMediaExtractor by delegate {
    private class Track(val id: Int, val type: Int) {
        @Volatile var format: Format? = null
        @Volatile var samples = 0L
        @Volatile var timeUs = C.TIME_UNSET
        val timing = LtvTrackTiming()
    }
    private val tracks = CopyOnWriteArrayList<Track>()
    @Volatile private var thread: Thread? = null
    @Volatile private var since = 0L
    @Volatile private var phase = "idle"
    @Volatile private var reads = 0L
    @Volatile private var readNanos = 0L
    private var outputNonReadNanos = 0L
    @Volatile private var readNestedNanos = 0L
    @Volatile private var readOutputNanos = 0L
    @Volatile private var seekNanos = 0L
    @Volatile private var initNanos = 0L
    @Volatile private var beforePosition = -1L
    @Volatile private var afterPosition = -1L
    @Volatile private var phaseVersion = 0L
    private val cpu = LtvLoadingCpu()
    private fun begin(name: String): Long {
        phaseVersion++
        thread = Thread.currentThread(); phase = name
        return System.nanoTime().also { since = it; phaseVersion++ }
    }
    private fun end() { since = 0; phase = "idle"; phaseVersion++ }
    override fun init(reader: DataReader, uri: Uri, headers: Map<String, List<String>>, position: Long,
                      length: Long, output: ExtractorOutput) {
        val start = begin("init")
        try {
            delegate.init(reader, uri, headers, position, length, object : ExtractorOutput by output {
                override fun track(id: Int, type: Int): TrackOutput {
                    val target = output.track(id, type)
                    val row = tracks.firstOrNull { it.id == id } ?: if(tracks.size < 32)
                        Track(id, type).also { tracks.add(it) } else return target
                    return object : TrackOutput by target {
                        override fun format(format: Format) { target.format(format); row.format = format }
                        override fun sampleData(input: DataReader, length: Int, allowEndOfInput: Boolean, sampleDataPart: Int): Int {
                            if (!stats.detailedReadsEnabled) return target.sampleData(input, length, allowEndOfInput, sampleDataPart)
                            val nested = stats.threadDeliveryNanos(); val start = System.nanoTime()
                            var returned = 0; var failed = true
                            try { return target.sampleData(input, length, allowEndOfInput, sampleDataPart).also { returned = it; failed = false } }
                            finally {
                                val wall = System.nanoTime()-start; val inputTime = stats.threadDeliveryNanos()-nested
                                outputNonReadNanos += (wall-inputTime).coerceAtLeast(0)
                                row.timing.record(0, returned.toLong(), wall, inputTime, failed)
                            }
                        }
                        override fun sampleData(data: ParsableByteArray, length: Int, sampleDataPart: Int) {
                            if (!stats.detailedReadsEnabled) { target.sampleData(data, length, sampleDataPart); return }
                            val start = System.nanoTime(); var failed = true
                            try { target.sampleData(data, length, sampleDataPart); failed = false }
                            finally { val wall = System.nanoTime()-start; outputNonReadNanos += wall
                                row.timing.record(1, if(failed) 0 else length.toLong(), wall, failed = failed) }
                        }
                        override fun sampleMetadata(timeUs: Long, flags: Int, size: Int, offset: Int, crypto: TrackOutput.CryptoData?) {
                            val enabled = stats.detailedReadsEnabled
                            val start = if(enabled) System.nanoTime() else 0L; var failed = true
                            try { target.sampleMetadata(timeUs, flags, size, offset, crypto)
                                row.timeUs = timeUs; row.samples++; failed = false
                            } finally { if(enabled) { val wall = System.nanoTime()-start; outputNonReadNanos += wall
                                row.timing.record(2, if(failed) 0 else size.toLong(), wall, failed = failed) } }
                        }
                    }
                }
            })
        } catch(error: Exception) { failure(error); throw error }
        finally { phaseVersion++; initNanos += System.nanoTime()-start; end() }
    }
    override fun read(positionHolder: PositionHolder): Int {
        if (!stats.detailedReadsEnabled) return delegate.read(positionHolder)
        beforePosition = runCatching { delegate.currentInputPosition }.getOrDefault(-1L)
        val start = begin("read")
        val deliveryBefore = stats.threadDeliveryNanos(); val outputBefore = outputNonReadNanos
        if (cpu.due(start)) cpu.observe(start, stats.elapsedMs(), reads, beforePosition)
        try { return delegate.read(positionHolder) }
        catch(error: Exception) { failure(error); throw error }
        finally { phaseVersion++; afterPosition = runCatching { delegate.currentInputPosition }.getOrDefault(-1L)
            readNanos += System.nanoTime()-start; reads++
            readNestedNanos += stats.threadDeliveryNanos()-deliveryBefore
            readOutputNanos += outputNonReadNanos-outputBefore
            end() }
    }
    override fun seek(position: Long, seekTimeUs: Long) {
        val start = begin("seek")
        try { delegate.seek(position, seekTimeUs) }
        catch(error: Exception) { failure(error); throw error }
        finally { phaseVersion++; seekNanos += System.nanoTime()-start; end() }
    }
    private fun failure(error: Exception) { stats.event("extractor_failure", mapOf("phase" to phase, "exceptionType" to error.javaClass.simpleName)) }
    override fun release() { try { delegate.release() } finally { phaseVersion++; since = 0; thread = null; phase = "released"; phaseVersion++ } }
    fun snapshot(): Map<String, Any> {
        val version = phaseVersion; val start = since; val currentPhase = phase
        val c = longArrayOf(reads, readNanos, initNanos, seekNanos, beforePosition, afterPosition, readNestedNanos, readOutputNanos)
        val after = phaseVersion
        val pending = LtvPhaseTiming.pendingMs(version, after, currentPhase, start, System.nanoTime())
        val result = mapOf("phase" to currentPhase, "calls" to c[0], "readMs" to c[1]/1e6,
        "initMs" to c[2]/1e6, "seekMs" to c[3]/1e6, "inputBefore" to c[4],
        "inputAfter" to c[5], "loadingCpu" to cpu.snapshot(),
        "readTiming" to mapOf("nestedDeliveryWrapperMs" to c[6]/1e6, "outputNonReadMs" to c[7]/1e6,
            "unattributedWallMs" to (c[1]-c[6]-c[7])/1e6, "scope" to "completed_extractor_read_calls_only"),
        "tracks" to tracks.map { mapOf("track" to it.id, "type" to it.type, "samples" to it.samples,
            "mime" to (it.format?.sampleMimeType ?: "unknown"), "codecs" to (it.format?.codecs ?: "unknown"),
            "lastTimeUs" to it.timeUs, "selected" to stats.isSelected(it.format), "outputTiming" to it.timing.snapshot()) })
        return result + mapOf("phaseConsistent" to (version == after && version and 1L == 0L),
            "pendingMs" to pending)
    }
    /** The existing diagnostic worker grants a bounded, symptom-driven capture. */
    fun observeDelay(reason: String) {
        if (!stats.detailedReadsEnabled) return
        val worker = thread ?: return
        if (phase == "released") return
        val state = snapshot()
        stats.event("extractor_delay", mapOf("phase" to (state["phase"] ?: "unknown"), "pendingMs" to (state["pendingMs"] ?: 0L),
            "phaseConsistent" to (state["phaseConsistent"] ?: false), "inputBefore" to (state["inputBefore"] ?: -1L),
            "inputAfter" to (state["inputAfter"] ?: -1L), "readCalls" to (state["calls"] ?: 0L),
            "trigger" to reason, "threadId" to worker.id,
            "threadState" to worker.state.name,
            "stack" to worker.stackTrace.take(24).map { "${it.className}.${it.methodName}:${it.lineNumber}" }))
    }
    companion object {
        fun selectedKeys(tracks: Tracks): Set<String> = tracks.groups.flatMap { group ->
            (0 until group.length).filter { group.isTrackSelected(it) }.map { key(group.getTrackFormat(it)) }
        }.toSet()
        fun key(format: Format): String = "${format.id}|${format.sampleMimeType}|${format.codecs}"
    }
}
