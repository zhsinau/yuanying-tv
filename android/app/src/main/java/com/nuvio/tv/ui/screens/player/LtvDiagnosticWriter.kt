package com.nuvio.tv.ui.screens.player

import java.io.File
import java.util.concurrent.Executor
import java.util.concurrent.Semaphore
import java.util.concurrent.atomic.AtomicLong
import com.leanbitlab.evidence.NuvioDiagnosticExport as Limits

/** One runner and one replaceable pending snapshot; never falls back to the caller thread. */
internal class LtvDiagnosticQueue<T>(private val executor: Executor, private val consume: (T) -> Unit) {
    companion object { private val runners = Semaphore(4) }
    private var pending: T? = null
    private var running = false
    private var closed = false
    val dropped = AtomicLong()
    val failures = AtomicLong()
    @Synchronized fun submit(value: T, final: Boolean = false) {
        if (closed) return
        if (pending != null) dropped.incrementAndGet()
        pending = value
        if (final) closed = true
        if (running) return
        if (!runners.tryAcquire()) { pending = null; dropped.incrementAndGet(); return }
        running = true
        try { executor.execute { drain() } } catch (_: java.util.concurrent.RejectedExecutionException) {
            running = false; pending = null; failures.incrementAndGet(); runners.release()
        }
    }
    private fun drain() {
        try {
            while (true) {
                val value = synchronized(this) {
                    val next = pending
                    pending = null
                    if (next == null) { running = false; return }
                    next
                }
                try { consume(value) } catch (_: Exception) { failures.incrementAndGet() }
            }
        } finally { runners.release() }
    }
}

/** Bounded append-only segments. No history deletion and no IO on the player thread. */
internal class LtvBoundedDiagnosticFiles(private val first: File, private val maxParts: Int = Limits.DETAIL_PARTS,
    private val reserveSession: Boolean = true) {
    private var part = 0
    private var row = 0L
    private var admitted = false
    private var recovered = false
    var failure: String = "none"; private set
    var failures = 0L; private set
    val session = first.name.removeSuffix(".http.jsonl")
    private fun target(index: Int) = if(index == 0) first else File(first.parentFile,"$session-p4-${index+1}.http.jsonl")
    private fun recover() {
        // Recover a completed sequence after a writer/process restart; never scan the whole history.
        part=(0 until maxParts).lastOrNull { target(it).length()>0 } ?: 0
        for(index in part downTo 0) {
            val file=target(index)
            if(file.isFile) java.io.RandomAccessFile(file,"r").use { input ->
                val size=minOf(input.length(),Limits.LINE_LIMIT.toLong()*2).toInt()
                input.seek(input.length()-size);val tail=ByteArray(size);input.readFully(tail)
                val lines=String(tail,Charsets.UTF_8).split('\n')
                for(i in lines.lastIndex-1 downTo 0) try {
                    val previous=org.json.JSONObject(lines[i])
                    row=previous.optLong("diagnosticRow",0);break
                } catch (_:org.json.JSONException) { }
            }
            if(row>0) break
        }
    }
    fun snapshot(): Map<String,Any> = mapOf("session" to session,"segment" to part+1,"rowsWritten" to row,
        "detailCapacityBytes" to com.leanbitlab.evidence.NuvioDiagnosticExport.DETAIL_PARTS * com.leanbitlab.evidence.NuvioDiagnosticExport.FILE_LIMIT,
        "sessionCapacityBytes" to com.leanbitlab.evidence.NuvioDiagnosticExport.SESSION_LIMIT,
        "writeFailures" to failures,"lastFailure" to failure,"storageAdmitted" to admitted)
    fun append(json: String): Boolean {
        fun fail(reason: String): Boolean { failure=reason;failures++;return false }
        if(!recovered) {
            try {recover();recovered=true} catch(_:java.io.IOException) {return fail("recovery_io")}
        }
        val directory=first.parentFile ?: return fail("invalid_directory")
        directory.mkdirs()
        if(!admitted) {
            val ownBytes=(0 until maxParts).sumOf { target(it).length() }
            val remaining=(if(reserveSession) Limits.SESSION_LIMIT else maxParts*Limits.FILE_LIMIT)-ownBytes
            if(!Limits.storageReady(directory.usableSpace,Limits.directoryBytes(directory),remaining))
                return fail("storage_admission")
            admitted=true
        }
        val objectRow=org.json.JSONObject(json).put("diagnosticSession",session).put("diagnosticRow",row+1)
        while(part < maxParts) {
            val line=objectRow.put("diagnosticSegment",part+1).toString()
            val bytes=line.toByteArray(Charsets.UTF_8).size+1
            if(bytes>Limits.LINE_LIMIT) return fail("row_limit")
            val file=target(part)
            if(file.length()+bytes>Limits.FILE_LIMIT) {part++;continue}
            if(!Limits.append(file.canonicalFile,line)) return fail("disk_or_write_failure")
            row++;failure="none";return true
        }
        return fail("session_capacity")
    }
}

/** Files, large JSON and process memory queries belong exclusively to the existing process IO pool. */
internal class LtvDiagnosticWriter(private val file: File, private val stats: LtvTransportStats, context: android.content.Context) {
    private val detailedFiles = LtvBoundedDiagnosticFiles(file)
    private var persistedSequence = 0L
    private var persistedEventLoss = 0L
    private val memoryProbe = LtvMemoryProbe(context, stats)
    private val stackGate = stats.consumptionStackGate
    private val memoryFile = File(file.parentFile, file.name.removeSuffix(".http.jsonl")+"-memory.http.jsonl")
    private val memoryFiles = LtvBoundedDiagnosticFiles(memoryFile,2,false)
    private var nextTrendMs = 0L
    private var lastContext: Map<String, Any> = emptyMap()
    private var lastDeliveryMs = -1L
    private var lastDeliveryBytes = 0L
    private var lastWriteMs = 0L
    private val queue = LtvDiagnosticQueue<Pair<Long,Map<String,Any>>>(
        Executor { com.leanbitlab.ltvL.MainActivity.executeNuvioDiagnostic(it) }, ::write)
    fun submit(extra: Map<String,Any>) = queue.submit(System.nanoTime() to extra.toMap())
    fun close(extra: Map<String,Any>) = queue.submit(System.nanoTime() to extra.toMap(), final = true)

    private fun write(request: Pair<Long,Map<String,Any>>) {
        val started = System.nanoTime()
        val queueMs = (started-request.first)/1_000_000.0
        val phases = linkedMapOf<String,Double>()
        var stage = "memory_probe"
        var mark = started
        fun finishStage() { val now=System.nanoTime(); phases[stage]=(now-mark)/1e6; mark=now }
        try {
            lastContext = lastContext + request.second
            val final = request.second["sessionClosed"] == true
            memoryProbe.sample(final)
            observeConsumption(lastContext, final)
            finishStage(); stage = "snapshot"
            val snapshot = stats.snapshot()
            @Suppress("UNCHECKED_CAST")
            val events = (snapshot["recentEvents"] as? List<Map<String,Any>>).orEmpty()
                .filter { (it["sequence"] as Number).toLong() > persistedSequence }
            val first = events.firstOrNull()?.get("sequence") as? Number
            val gap = if(first != null) (first.toLong()-persistedSequence-1).coerceAtLeast(0) else 0L
            val sequence = (snapshot["eventSequence"] as Number).toLong()
            val row = snapshot + lastContext + mapOf("recentEvents" to events,
                "eventGapBefore" to gap, "persistedSequenceBefore" to persistedSequence,
                "eventLossTotal" to persistedEventLoss+gap,"diagnosticStorage" to detailedFiles.snapshot(),
                "diagnosticQueueMs" to queueMs, "diagnosticDroppedSnapshots" to queue.dropped.get(),
                "diagnosticWorkerFailures" to queue.failures.get(), "previousWriteMs" to lastWriteMs)
            writeMemoryTrend(row, final)
            // Capture only when a queued snapshot is exceptionally late, no periodic stack polling.
            val delayed = if(queueMs >= 5000) mapOf("lateUiStack" to
                android.os.Looper.getMainLooper().thread.stackTrace.take(16).map { "${it.className}.${it.methodName}:${it.lineNumber}" }) else emptyMap()
            finishStage(); stage = "serialize"
            val json = org.json.JSONObject(row + delayed + mapOf("diagnosticStagesMs" to phases.toMap())).toString()
            finishStage(); stage = "append"
            file.parentFile?.mkdirs()
            if (detailedFiles.append(json)) {persistedSequence=sequence;persistedEventLoss+=gap}
            else stats.diagnosticWriteFailures.incrementAndGet()
            finishStage(); stage = "logcat"
            // Full fidelity remains in the restricted provider. Keep adb lines below logcat truncation limits.
            val keys = setOf("elapsedMs","httpBodyBytes","validRangeBodyBytes","duplicateBodyBytes","deliveredBytes",
                "experiment","pieceBytes","maxDownloads","byteBufferReadCalls","byteBufferDeliveredBytes",
                "httpBodyMbps","deliveredMbps","targetDownloads","activeBodyReaders","aheadMs","playWhenReady",
                "isPlaying","playbackState","loading","allocatorFootprintBytes","allocatorTargetBytes","rangeBudgetBytes",
                "backBufferMs","pipeline","uiHealth","eventSequence","eventGapBefore","eventLossTotal","diagnosticStorage","diagnosticDroppedSnapshots",
                "diagnosticWriteFailures","policyReason","final","sessionClosed")
            val report = row + mapOf("diagnosticStorage" to detailedFiles.snapshot())
            val compact = org.json.JSONObject(report.filterKeys { it in keys || it=="diagnosticStorage" }).toString()
            android.util.Log.i("LtvNetwork9002", if(compact.toByteArray(Charsets.UTF_8).size<=3500) compact else
                org.json.JSONObject(report.filterKeys { it in keys && it != "pipeline" }).toString())
            finishStage()
            lastWriteMs=(System.nanoTime()-started)/1_000_000
            if(lastWriteMs>=1000 || queueMs>=5000) stats.event("diagnostic_slow",mapOf(
                "queueMs" to queueMs,"durationMs" to lastWriteMs,"stagesMs" to phases.toMap()))
        } catch (error: Exception) {
            stats.diagnosticWriteFailures.incrementAndGet()
            stats.event("diagnostic_failed",mapOf("stage" to stage,"exceptionType" to error.javaClass.simpleName))
        }
    }

    private fun observeConsumption(context: Map<String,Any>, final: Boolean) {
        val now = stats.elapsedMs(); val delivered = stats.deliveredBytes.get()
        val dt = now-lastDeliveryMs
        val rate = if(lastDeliveryMs >= 0 && dt > 0) (delivered-lastDeliveryBytes)*8.0/dt/1000 else -1.0
        lastDeliveryMs = now; lastDeliveryBytes = delivered
        val pipeline = stats.pipelineSnapshot; val reader = stats.rangeReaderSnapshot()
        fun number(row: Map<String,Any>, key: String, fallback: Long = -1) = (row[key] as? Number)?.toLong() ?: fallback
        val age = android.os.SystemClock.elapsedRealtime()-number(context,"uiCapturedAtMs",Long.MIN_VALUE/2)
        val eligible = !final && stats.detailedReadsEnabled && reader["closed"] != true &&
            LtvConsumptionSymptoms.eligible(number(context,"aheadMs"), stats.lastLoadDecision["allowed"] == true,
                number(pipeline,"contiguousCompletedChunks"), number(reader,"chunk"), number(pipeline,"frontChunk"),
                rate, number(context,"estimatedBitrateBps"), context["playWhenReady"] == true, age in 0..2500)
        if(stackGate.acquire(now, eligible)) stats.extractors.lastOrNull()?.observeDelay(
            "low_buffer_ready_frontier_load_allowed_delivery_below_demand capture=${stackGate.captures}")
    }

    private fun writeMemoryTrend(row: Map<String,Any>, final: Boolean) {
        val now = stats.elapsedMs()
        if(!final && now < nextTrendMs) return
        nextTrendMs = now+5000
        val keys = setOf("elapsedMs","memory","systemMemory","startupBudget","playbackStages","pipeline","loadControl",
            "allocatorFootprintBytes","allocatorTargetBytes","allocatedBytes","aheadMs","rebuffers","rebufferTimeMs",
            "positionMs","playWhenReady","isPlaying","playbackState","foreground","sessionLifecycle","diagnosticPhase",
            "targetDownloads","activeBodyReaders","httpBodyBytes","validRangeBodyBytes","duplicateBodyBytes","deliveredBytes",
            "httpBodyMbps","deliveredMbps","final","sessionClosed","rangeReader")
        val trend = row.filterKeys { it in keys } + mapOf("event" to "memory_trend", "schema" to 1,
            "sampleElapsedMs" to now, "samplePeriodsMs" to mapOf("light" to 1000,"system" to 5000,"process" to 30000))
        val json = org.json.JSONObject(trend).toString()
        memoryFile.parentFile?.mkdirs()
        if(!memoryFiles.append(json))
            stats.diagnosticWriteFailures.incrementAndGet()
    }
}
