package com.nuvio.tv.ui.screens.player

import androidx.media3.datasource.DataSource
import androidx.media3.common.ByteBufferDataReader
import java.nio.ByteBuffer
import okhttp3.*
import okio.Buffer
import okio.BufferedSource
import okio.ForwardingSource
import okio.buffer
import java.io.IOException
import java.net.InetSocketAddress
import java.util.TreeMap
import java.util.WeakHashMap
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicLong

/** Per-file counters only: no URL, request headers, Cookie, token, host name or file identity is retained. */
@androidx.annotation.OptIn(markerClass = [androidx.media3.common.util.UnstableApi::class])
internal class LtvTransportStats(private val nanos: () -> Long = System::nanoTime) : Interceptor, EventListener.Factory {
    companion object {
        const val BODY_IDLE_MS = 2_000L
        const val KEEP_AFTER_JUMP = 4
        private const val RACE_LOST = -1L
        private const val EPISODE = 1L shl 40
        private const val KEEP_NANOS = 2_000_000_000L
        private const val KEEP_SILENT_NANOS = 500_000_000L
    }
    val anomaly = LtvAnomalyRecorder()
    val connectionGate = RangeConnectionGate()
    private var requiredTask = -1L
    private var requiredChunk = -1L
    private var requiredSince = 0L
    private var requiredGeneration = 0L
    private val requiredStarts = object : LinkedHashMap<Long,Long>() {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<Long,Long>?) = size > 128
    }
    @Synchronized fun connectionTicket(call: Call): RangeConnectionGate.Ticket? =
        phases[call]?.takeIf { it.chunk >= 0 }?.let { RangeConnectionGate.Ticket(connectionGate,it.task,it.chunk) }
    @Synchronized fun requireChunk(chunk: Long, generation: Long) {
        if (requiredTask >= 0 && !connectionGate.yielding()) endRequiredChunk(requiredChunk,"yield_expired")
        val p=phases.values.firstOrNull { it.chunk == chunk && it.bytes == 0L && it.node == "unacquired" && it.stage !in setOf("cancelled","failed") } ?: return
        requiredStarts.putIfAbsent(p.task,System.nanoTime())
        // A replaced request is a new episode: the next free connection is for it, not for the pieces after it.
        if(connectionGate.require(RangeConnectionGate.Ticket(connectionGate,p.task,chunk),generation+(replacedTimes[p.task] ?: 0)*EPISODE)) {
            requiredTask=p.task;requiredChunk=chunk;requiredSince=System.nanoTime();requiredGeneration=generation
            event("required_connection_wait",mapOf("task" to p.task,"chunk" to chunk,"call" to p.id,"generation" to generation,"yieldMaxMs" to 8000))
        }
    }
    @Synchronized fun endRequiredChunk(chunk: Long, reason: String, generation: Long? = null) {
        if(requiredTask < 0 || requiredChunk != chunk) return
        if(generation != null && generation != requiredGeneration) return
        connectionGate.clear(requiredTask)
        event("remote_yield_end",mapOf("task" to requiredTask,"chunk" to chunk,"generation" to requiredGeneration,
            "elapsedMs" to (System.nanoTime()-requiredSince)/1_000_000.0,"reason" to reason))
        requiredTask = -1L;requiredChunk = -1L
    }
    private data class Attempt(val id: Long,val since: Long)
    private val attempts=mutableMapOf<String,Attempt>()
    private var nextAttempt=0L
    private val released=WeakHashMap<Connection,Long>()
    private fun attemptKey(call: Call,address: InetSocketAddress,proxy: java.net.Proxy) =
        "${System.identityHashCode(call)}:${address}:${proxy.type()}:${proxy.address()}"
    @Synchronized private fun attempt(call: Call,address: InetSocketAddress,proxy: java.net.Proxy,result: String,error: IOException?=null): Long {
        val key=attemptKey(call,address,proxy)
        val a=if(result=="start") Attempt(++nextAttempt,System.nanoTime()).also { attempts[key]=it } else attempts.remove(key)
        val ticket=connectionTicket(call)
        if(result=="start" && ticket!=null) connectionGate.consumeRaceCancelled(ticket,address.toString())
        val cancelledRace=error!=null && ticket!=null && connectionGate.consumeRaceCancelled(ticket,address.toString())
        event("tcp_attempt",mapOf("call" to (phases[call]?.id ?: -1L),"task" to (ticket?.task ?: -1L),"chunk" to (ticket?.chunk ?: -1L),
            "attempt" to (a?.id ?: -1L),"address" to (address.address?.hostAddress ?: "unresolved"),"port" to address.port,
            "result" to (if(cancelledRace) "race_cancelled" else if(call.isCanceled()) "call_cancelled" else result),
            "exceptionType" to (error?.javaClass?.simpleName ?: "none"),"elapsedMs" to (System.nanoTime()-(a?.since ?: System.nanoTime()))/1_000_000.0,
            "activeAttempts" to attempts.size,"sessionPeakConnecting" to connectionGate.peakConnecting))
        return if(cancelledRace) RACE_LOST else (System.nanoTime()-(a?.since ?: System.nanoTime()))/1_000_000L
    }
    @Volatile var detailedReadsEnabled = true
    @Volatile var rangeReaderSnapshot: () -> Map<String, Any> = { emptyMap() }
    private val deliveryReads = java.util.concurrent.CopyOnWriteArrayList<LtvDeliveryReadMetrics>()
    private val deliveryThreadTime = object : ThreadLocal<LongArray>() { override fun initialValue() = LongArray(1) }
    internal fun threadDeliveryNanos(): Long = deliveryThreadTime.get()!![0]
    val extractors = java.util.concurrent.CopyOnWriteArrayList<LtvExtractorDiagnostics>()
    val consumptionStackGate = LtvConsumptionStackGate()
    @Volatile var selectedFormats: Set<String> = emptySet()
    fun isSelected(format: androidx.media3.common.Format?): Boolean = format != null && LtvExtractorDiagnostics.key(format) in selectedFormats
    private val taskContext = ThreadLocal<Pair<Long, Long>>()
    fun beginRangeTask(task: Long, chunk: Long) { taskContext.set(task to chunk) }
    fun endRangeTask() {
        taskContext.get()?.let { synchronized(this) { replacing.remove(it.first) } }
        taskContext.remove()
    }
    private val milestones = linkedMapOf<String, Long>()
    fun elapsedMs(): Long = (System.nanoTime()-born)/1_000_000
    @Synchronized fun stage(name: String) {
        if (name in milestones) return
        milestones[name] = elapsedMs()
        event("playback_stage", mapOf("stage" to name))
    }
    val bodyBytes = AtomicLong()
    val deliveredBytes = AtomicLong()
    val readCalls = AtomicLong()
    val byteBufferReadCalls = AtomicLong()
    val byteBufferDeliveredBytes = AtomicLong()
    @Volatile var readSinceNanos = 0L
    @Volatile var prefixWaitingSinceNanos = 0L
    @Volatile var pendingPrefixChunk = -1L
    @Volatile var neededChunkReady = false
    @Volatile private var lastReadEndNanos = 0L
    @Volatile var lastLoadDecision: Map<String, Any> = emptyMap()
    @Volatile var startupBudget: Map<String, Any> = emptyMap()
    @Volatile var memorySnapshot: Map<String, Any> = emptyMap()
    @Volatile var processMemorySnapshot: Map<String, Any> = emptyMap()
    @Volatile var systemMemorySnapshot: Map<String, Any> = emptyMap()
    @Volatile var uiPhase = "initializing"
    @Volatile private var uiStartedMs = 0L
    @Volatile private var uiThread: Thread? = null
    private val nextUiCheckMs = AtomicLong()
    private val capturedUiStartMs = AtomicLong(-1L)
    fun uiSampleStarted(now: Long) { uiThread = Thread.currentThread(); uiStartedMs = now; uiStages.clear(); uiStageAtMs=now; uiPhase = "sample" }
    fun stopUiMonitoring() { uiStartedMs = 0L; uiThread = null }
    private fun observeUiDelay() {
        val started = uiStartedMs
        if(started == 0L) return
        val now = android.os.SystemClock.elapsedRealtime()
        if(now-started<5000) return
        val deadline=nextUiCheckMs.get()
        if(now<deadline || !nextUiCheckMs.compareAndSet(deadline,now+1000)) return
        if(capturedUiStartMs.getAndSet(started)==started) return
        val main=uiThread ?: return
        event("ui_unresponsive_observed",mapOf("durationMs" to now-started,"phase" to uiPhase,
            "mainState" to main.state.name,"observer" to "body_progress",
            "mainStack" to main.stackTrace.take(16).map { "${it.className}.${it.methodName}:${it.lineNumber}" },
            "workerStack" to Thread.currentThread().stackTrace.take(16).map { "${it.className}.${it.methodName}:${it.lineNumber}" }))
    }
    @Volatile private var uiLastFinishedMs = 0L
    @Volatile private var uiLastDurationMs = 0L
    private val uiStages = linkedMapOf<String,Long>()
    private var uiStageAtMs = 0L
    @Volatile private var lastUiStages: Map<String,Long> = emptyMap()
    fun uiCheckpoint(name: String) {
        val now=android.os.SystemClock.elapsedRealtime()
        if(uiStageAtMs>0) uiStages[uiPhase]=(uiStages[uiPhase]?:0)+(now-uiStageAtMs)
        uiPhase=name; uiStageAtMs=now
    }
    fun uiSampleFinished(started: Long) {
        val now = android.os.SystemClock.elapsedRealtime()
        uiCheckpoint("idle")
        lastUiStages=uiStages.toMap()
        uiLastDurationMs = now - started
        uiLastFinishedMs = now
        if (uiLastDurationMs > 1000) event("ui_slow_sample", mapOf("durationMs" to uiLastDurationMs, "phase" to uiPhase))
        uiPhase = "idle"
    }
    fun uiHealth(): Map<String,Any> = mapOf("phase" to uiPhase,
        "sinceFinishedMs" to if(uiLastFinishedMs>0) android.os.SystemClock.elapsedRealtime()-uiLastFinishedMs else 0L,
        "lastDurationMs" to uiLastDurationMs, "lastStagesMs" to lastUiStages)
    @Synchronized fun executingRangeRequests(): Int = phases.values.count {
        it.rangeStart >= 0 && it.stage != "queued" && it.stage != "failed" && it.stage != "cancelled" &&
            System.nanoTime()-it.since <= BODY_IDLE_MS * 1_000_000L
    }
    // UI diagnostic only: stalled/connecting requests remain genuinely in flight.
    // Policy's recent-progress execution window intentionally remains separate.
    @Synchronized fun inFlightRangeRequests(): Int = phases.entries.count {
        (it.value.chunk >= 0 || it.key.request().header("Range")?.startsWith("bytes=") == true) &&
            it.value.stage !in setOf("queued", "failed", "cancelled")
    }
    @Synchronized fun effectiveBodyRequests():Int = phases.values.count {it.stage=="body" && System.nanoTime()-it.since<=BODY_IDLE_MS*1_000_000L}
    @Synchronized fun anomalyCalls():List<Map<String,Any>> = phases.values.filter{it.chunk>=0 || it.rangeStart>=0}.take(64).map{
        mapOf("call" to it.id,"task" to it.task,"chunk" to it.chunk,"stage" to it.stage,"bodyBytes" to it.bytes,
            "stageAgeMs" to (System.nanoTime()-it.since)/1_000_000L)
    }
    @Synchronized fun uniqueBytes(): Long = validBodyBytes - duplicateBytes
    @Synchronized fun openingRangeRequests(): Int = phases.values.count {
        it.chunk >= 0 && it.stage !in setOf("body", "await_body", "failed", "cancelled")
    }
    private data class Phase(val id: Long, val created: Long, val task: Long = -1L, val chunk: Long = -1L, var stage: String = "queued",
        var since: Long = created, var bytes: Long = 0L, var node: String = "unacquired", var rangeStart: Long = -1L, var rangeEnd: Long = -1L, var firstByteAt: Long = -1L,
        var server: InetSocketAddress? = null, var askedAt: Long = -1L, var handshake: Boolean = false)
    private val phases = WeakHashMap<Call, Phase>()
    private val headerDeadlines=WeakHashMap<Call,Boolean>()
    @Synchronized fun awaitingHeaders(task:Long,chunk:Long):Long? = phases.entries.firstOrNull {
        it.value.task==task && it.value.chunk==chunk && it.value.bytes==0L &&
            it.value.stage in setOf("await_headers","response_headers") && headerDeadlines[it.key]!=true && it.value.task !in replacing
    }?.value?.id
    fun cancelRequiredHeaders(task:Long,chunk:Long,callId:Long,arm:()->Boolean):Boolean {
        val call=synchronized(this){
            val entry=phases.entries.firstOrNull {it.value.id==callId && it.value.task==task && it.value.chunk==chunk &&
                it.value.bytes==0L && it.value.stage in setOf("await_headers","response_headers") && headerDeadlines[it.key]!=true && it.value.task !in replacing}
            if(entry==null || !arm())return false
            headerDeadlines[entry.key]=true
            event("required_headers_deadline",mapOf("call" to callId,"task" to task,"chunk" to chunk))
            entry.key
        }
        call.cancel()
        return true
    }
    @Synchronized private fun consumeHeaderDeadline(call:Call):Boolean = headerDeadlines.remove(call)==true
    private val slowRequests = LtvSlowRequests()
    /** Tasks whose request was cancelled only to be sent again. */
    private val replacing = HashSet<Long>()
    private val replacedTimes = object : LinkedHashMap<Long, Long>() {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<Long, Long>?) = size > 128
    }
    /** Called once per second: cancels requests the server left hanging; their tasks ask again. */
    fun replaceSlowRequests(): Int {
        val hungServers = ArrayList<InetSocketAddress>()
        val calls = synchronized(this) {
            val now = nanos() / 1_000_000L
            val active = phases.entries.filter { (call, p) -> p.task >= 0 && p.chunk >= 0 && p.task !in replacing &&
                headerDeadlines[call] != true && p.stage != "queued" && p.stage != "failed" && p.stage != "cancelled" }
            slowRequests.choose(now, active.map { (_, p) -> LtvSlowRequests.Request(p.id, p.task, p.chunk, p.created / 1_000_000L,
                if (p.firstByteAt < 0) -1L else p.firstByteAt / 1_000_000L, p.bytes, if (p.rangeEnd >= p.rangeStart && p.rangeStart >= 0) p.rangeEnd - p.rangeStart + 1 else 0L,
                if (p.askedAt < 0 || p.node == "unacquired" && !p.handshake || p.bytes > 0) -1L else p.askedAt / 1_000_000L, p.handshake)
            }, if (prefixWaitingSinceNanos != 0L) pendingPrefixChunk else -1L).mapNotNull { slow ->
                val (call, p) = active.firstOrNull { it.value.id == slow.id } ?: return@mapNotNull null
                replacing.add(p.task)
                replacedTimes[p.task] = (replacedTimes[p.task] ?: 0L) + 1
                // The new request must not go straight back to the server that left this one hanging.
                p.server?.let { com.nuvio.tv.core.network.UnreachableAddresses.avoid(it); hungServers += it }
                event("slow_request_replaced", mapOf("call" to p.id, "task" to p.task, "chunk" to p.chunk, "stage" to p.stage,
                    "bodyBytes" to p.bytes, "ageMs" to now - p.created / 1_000_000L,
                    "address" to (p.server?.address?.hostAddress ?: "")))
                call
            }
        }
        // An idle connection to the same group would take the next request at once.
        for (old in idleBeside(hungServers)) runCatching { old.socket().close() }
        calls.forEach { it.cancel() }
        return calls.size
    }
    /** Connections no request uses now. */
    private val idle = java.util.Collections.newSetFromMap(WeakHashMap<Connection, Boolean>())
    @Synchronized private fun idleBeside(servers: List<InetSocketAddress>): List<Connection> = if (servers.isEmpty()) emptyList() else
        idle.filter { c -> servers.any { com.nuvio.tv.core.network.UnreachableAddresses.sameGroup(it, c.route().socketAddress) } }.onEach(idle::remove)
    /** For the worker thread that owns the task: its request ended because it is being replaced. */
    @Synchronized fun takeReplacement(): Boolean = taskContext.get()?.let { replacing.remove(it.first) } == true
    @Synchronized fun replacementPending(): Boolean = taskContext.get()?.let { it.first in replacing } == true
    /** A retired task must not keep its slot until a connect or header timeout. */
    fun cancelTask(task: Long) {
        val calls = synchronized(this) {
            replacing.remove(task)
            phases.entries.filter { it.value.task == task && it.value.chunk >= 0 }.map { it.key }
        }
        calls.forEach { it.cancel() }
    }
    private val handshakeFailures = WeakHashMap<Call, Boolean>()
    /** Whether a server of [call] accepted the connection but never finished the TLS handshake. */
    @Synchronized fun takeHandshakeFailure(call: Call): Boolean = handshakeFailures.remove(call) == true
    /** Calls of a left position that may still finish, so that their connections live on. */
    private val finishing = WeakHashMap<Call, Boolean>()
    /**
     * After a jump: of the [tasks] no longer needed, those about to be complete. They are not cancelled;
     * the rest of their piece is read and dropped, and the open connection serves the new position.
     */
    @Synchronized fun keepNearlyDone(tasks: Collection<Long>, most: Int = KEEP_AFTER_JUMP): Set<Long> {
        val now = nanos()
        val free = minOf(most, KEEP_AFTER_JUMP) - finishing.size
        if (free <= 0) return emptySet()
        return phases.entries.filter { (_, p) -> p.task in tasks && p.task !in replacing && p.stage == "body" && p.firstByteAt >= 0 &&
                p.bytes > 0 && p.rangeStart >= 0 && p.rangeEnd >= p.rangeStart && now - p.since <= KEEP_SILENT_NANOS }
            .map { (call, p) -> Triple(call, p.task, (p.rangeEnd - p.rangeStart + 1 - p.bytes).coerceAtLeast(0).toDouble() * (now - p.firstByteAt) / p.bytes) }
            .filter { it.third <= KEEP_NANOS }.sortedBy { it.third }.take(free)
            .onEach { finishing[it.first] = true }.map { it.second }.toSet()
    }
    private var nextCall = 0L
    val diagnosticWriteFailures = AtomicLong()
    private var eventSequence = 0L
    private var overwrittenEvents = 0L
    private val completedReads = LtvReadMetrics()
    private val bodyMetrics = mutableMapOf<Long, LtvReadMetrics>()
    private val statsLockWaitNanos = AtomicLong()
    @Synchronized private fun retireRead(id: Long) {
        bodyMetrics.remove(id)?.let { completedReads.add(it); event("http_read_summary", mapOf("call" to id,"read" to it.snapshot())) }
    }
    @Synchronized private fun readSnapshot(): Map<String,Any> {
        val total = LtvReadMetrics(); total.add(completedReads)
        bodyMetrics.values.forEach { total.add(it) }
        return total.snapshot()
    }
    @Synchronized private fun phase(call: Call, stage: String, extra: Map<String, Any> = emptyMap()) {
        val now = System.nanoTime()
        val p = phases[call] ?: return
        event("http_stage", mapOf("call" to p.id, "task" to p.task, "chunk" to p.chunk, "stage" to stage,
            "previousStage" to p.stage, "previousMs" to (now-p.since)/1_000_000.0) + extra)
        p.stage = stage; p.since = now
    }
    private fun bodyProgress(call: Call, count: Long) {
        val waiting = System.nanoTime()
        synchronized(this) {
        statsLockWaitNanos.addAndGet(System.nanoTime()-waiting)
        val p = phases[call] ?: return
        if (p.stage != "body") phase(call, "body")
        if (p.firstByteAt < 0) p.firstByteAt = nanos()
        p.bytes += count
        p.since = System.nanoTime()
        }
        observeUiDelay()
    }
    val prefixWaits = AtomicLong()
    val prefixWaitNanos = AtomicLong()
    val recoveries = AtomicLong()
    val backoffWaits = AtomicLong()
    val backoffNanos = AtomicLong()
    val requests = AtomicLong()
    val rangeRequests = AtomicLong()
    val requestedRangeBytes = AtomicLong()
    val sameRangeRequests = AtomicLong()
    val cancelledCalls = AtomicLong()
    val failedCalls = AtomicLong()
    val activeBodies = AtomicLong()
    val acquiredConnections = AtomicLong()
    val reusedConnections = AtomicLong()
    val firstBodyCount = AtomicLong()
    val firstBodyNanos = AtomicLong()
    val lastFirstBodyNanos = AtomicLong()
    val firstBodyMaxNanos = AtomicLong()
    private val spans = TreeMap<Long, Long>()
    private var validBodyBytes = 0L
    private var duplicateBytes = 0L
    private val seenRanges = object : LinkedHashMap<String, Unit>(128, .75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, Unit>?) = size > 1024
    }
    private val connections = WeakHashMap<Connection, Long>()
    private var nextConnection = 0L
    private val nodes = object : LinkedHashMap<String, Long>() {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, Long>?) = size > 32
    }
    private val callTimes = WeakHashMap<Call, Long>()
    @Volatile private var lastFailureNanos = 0L
    @Volatile private var lastCancelNanos = 0L
    @Volatile private var lastRequestNanos = 0L
    private val born = System.nanoTime()
    private val events = java.util.ArrayDeque<Map<String,Any>>()
    @Synchronized fun event(name:String, fields:Map<String,Any> = emptyMap()) {
        anomaly.event(name,fields)
        if(events.size==256) { events.removeFirst(); overwrittenEvents++ }
        events.addLast(mapOf("sequence" to ++eventSequence,"event" to name,"atMs" to (System.nanoTime()-born)/1_000_000)+fields)
    }

    /** Merge received byte intervals. Counts rereads (including deliberate Seek), not guessed 'wasted bandwidth'. */
    internal fun received(start: Long, count: Long) {
        val waiting = System.nanoTime()
        synchronized(this) {
        statsLockWaitNanos.addAndGet(System.nanoTime()-waiting)
        if (count <= 0 || start < 0 || count > Long.MAX_VALUE - start) return
        var from = start
        var to = start + count
        var overlap = 0L
        var entry = spans.floorEntry(from)?.takeIf { it.value >= from } ?: spans.ceilingEntry(from)
        while (entry != null && entry.key <= to) {
            overlap += (minOf(to, entry.value) - maxOf(from, entry.key)).coerceAtLeast(0)
            from = minOf(from, entry.key); to = maxOf(to, entry.value)
            spans.remove(entry.key)
            entry = spans.ceilingEntry(from)
        }
        spans[from] = to
        validBodyBytes += count
        duplicateBytes += overlap
        }
    }

    override fun intercept(chain: Interceptor.Chain): Response {
        val range = chain.request().header("Range")
        if (range != null) synchronized(this) {
            rangeRequests.incrementAndGet()
            if (seenRanges.put(range, Unit) != null) sameRangeRequests.incrementAndGet()
            Regex("bytes=(\\d+)-(\\d*)").matchEntire(range)?.let {
                val a=it.groupValues[1].toLongOrNull();val b=it.groupValues[2].toLongOrNull()
                if(a!=null && (it.groupValues[2].isEmpty() || (b!=null && b>=a && b-a<Long.MAX_VALUE))) {
                    if (b!=null) requestedRangeBytes.addAndGet(b-a+1)
                    phases[chain.call()]?.let { p ->
                        p.rangeStart=a; p.rangeEnd=b ?: -1L
                        event("http_range",mapOf("call" to p.id,"start" to a,"end" to (b ?: -1L)))
                    }
                }
            }
        }
        val response = chain.proceed(chain.request())
        val body = response.body ?: return response
        val servedStart = when(response.code) {
            200 -> 0L
            206 -> response.header("Content-Range")?.let { Regex("bytes (\\d+)-\\d+/\\d+",RegexOption.IGNORE_CASE).matchEntire(it) }
                ?.groupValues?.get(1)?.toLongOrNull()
            else -> null
        }
        var position = servedStart
        var first = true
        var active = false
        var ended = false
        val callId = synchronized(this) { phases[chain.call()]?.id ?: -(++nextCall) }
        val metrics = LtvReadMetrics()
        // callEnd comes before the last bytes are counted, so the whole range is recognised here.
        val tracked = synchronized(this) { bodyMetrics[callId] = metrics
            phases[chain.call()]?.takeIf { it.chunk >= 0 && it.rangeStart >= 0 && it.rangeEnd >= it.rangeStart && it.rangeStart == servedStart } }
        var previousReturn = 0L
        var readNumber = 0L
        val source = object : ForwardingSource(body.source()) {
            @Synchronized private fun end() { if (!ended) { ended=true; if(active) activeBodies.decrementAndGet(); retireRead(callId) } }
            @Synchronized private fun begin() {
                if(ended) throw IOException("Body closed")
                if(!active) { active=true; activeBodies.incrementAndGet() }
            }
            override fun read(sink: Buffer, byteCount: Long): Long {
                begin()
                // Sample thread CPU once per 64 reads; never query process memory in the read loop.
                val cpuStart = if(readNumber++ % 64L == 0L) runCatching { android.os.Debug.threadCpuTimeNanos() }.getOrDefault(-1L) else -1L
                val started = System.nanoTime()
                val gap = if(previousReturn==0L) 0L else started-previousReturn
                var returned = started
                var n = 0L
                var terminal = false
                try {
                    n = super.read(sink,byteCount)
                    returned = System.nanoTime()
                    if (n > 0) {
                        if (first) {
                            first=false
                            val sent = synchronized(this@LtvTransportStats) { callTimes[chain.call()] } ?: returned
                            val wait = (returned-sent).coerceAtLeast(0)
                            firstBodyCount.incrementAndGet();firstBodyNanos.addAndGet(wait);lastFirstBodyNanos.set(wait)
                            firstBodyMaxNanos.updateAndGet { maxOf(it,wait) }
                            val identity=synchronized(this@LtvTransportStats) { phases[chain.call()]?.let { p ->
                                mapOf("task" to p.task,"chunk" to p.chunk,"createdToBodyMs" to (returned-p.created)/1_000_000.0,
                                    "requiredToBodyMs" to (requiredStarts.remove(p.task)?.let { (returned-it)/1_000_000.0 } ?: -1.0))
                            } ?: emptyMap() }
                            event("first_body",mapOf("call" to callId,"waitMs" to wait/1_000_000.0,"status" to response.code)+identity)
                        }
                        bodyProgress(chain.call(), n)
                        bodyBytes.addAndGet(n)
                        position?.let { at -> received(at,n); position=at+n
                            if (tracked != null && at <= tracked.rangeEnd && at+n > tracked.rangeEnd) synchronized(this@LtvTransportStats) {
                                tracked.server?.let(com.nuvio.tv.core.network.UnreachableAddresses::delivered)
                                slowRequests.finished(tracked.created/1_000_000L, nanos()/1_000_000L, tracked.rangeEnd-tracked.rangeStart+1)
                            } }
                    } else if(n == -1L) terminal=true
                    return n
                } catch(error: IOException) {
                    returned=System.nanoTime(); terminal=true
                    event("body_failed",mapOf("call" to callId,"position" to (position ?: -1L), "exceptionType" to error.javaClass.simpleName));throw error
                } finally {
                    val finished = System.nanoTime()
                    val cpu = if(cpuStart>=0) runCatching { android.os.Debug.threadCpuTimeNanos()-cpuStart }.getOrDefault(-1L) else -1L
                    metrics.record(n,returned-started,finished-returned,gap,cpu)
                    previousReturn=finished
                    if(terminal) end()
                }
            }
            override fun close() { try { finishForReuse(); super.close() } finally { synchronized(this@LtvTransportStats) { finishing.remove(chain.call()) }; end() } }
            /** Memory of the piece is already given back here; this only empties the connection. */
            private fun finishForReuse() {
                if (ended || synchronized(this@LtvTransportStats) { finishing[chain.call()] } != true) return
                val until = System.nanoTime() + KEEP_NANOS
                val drop = Buffer()
                try { while (System.nanoTime() < until && !chain.call().isCanceled()) { if (super.read(drop, 65_536L) < 0) break; drop.clear() } }
                catch (_: IOException) {}
            }
        }.buffer()
        return response.newBuilder().body(object: ResponseBody() {
            override fun contentType() = body.contentType()
            override fun contentLength() = body.contentLength()
            override fun source(): BufferedSource = source
        }).build()
    }

    override fun create(call: Call): EventListener = object : EventListener() {
        override fun callStart(call: Call) {
            requests.incrementAndGet();lastRequestNanos=System.nanoTime()
            synchronized(this@LtvTransportStats) { phases[call] = Phase(++nextCall, nanos(),
                taskContext.get()?.first ?: -1L, taskContext.get()?.second ?: -1L) }
            phase(call, "queued")
        }
        override fun dnsStart(call: Call, domainName: String) { phase(call, "dns") }
        override fun dnsEnd(call: Call, domainName: String, inetAddressList: List<java.net.InetAddress>) {
            phase(call, "dns_end", mapOf("addresses" to inetAddressList.mapNotNull { it.hostAddress }))
        }
        override fun connectStart(call: Call, address: java.net.InetSocketAddress, proxy: java.net.Proxy) {
            attempt(call,address,proxy,"start")
            phase(call, "connect", mapOf("address" to (address.address?.hostAddress ?: "unresolved"), "port" to address.port))
        }
        override fun connectEnd(call: Call, address: java.net.InetSocketAddress, proxy: java.net.Proxy, protocol: Protocol?) {
            com.nuvio.tv.core.network.UnreachableAddresses.connected(address,attempt(call,address,proxy,"success"))
            phase(call, "connect_success", mapOf("address" to (address.address?.hostAddress ?: "unresolved"), "protocol" to (protocol?.toString() ?: "unknown")))
        }
        override fun connectFailed(call: Call, address: java.net.InetSocketAddress, proxy: java.net.Proxy, protocol: Protocol?, ioe: IOException) {
            // Connected, then silent in the handshake: as bad as not connecting.
            val silent = generateSequence<Throwable>(ioe) { it.cause }.take(4).any { it is java.net.SocketTimeoutException } &&
                ioe.message?.contains("connect", true) != true
            if (silent) synchronized(this@LtvTransportStats) { handshakeFailures[call] = true }
            com.nuvio.tv.core.network.UnreachableAddresses.connectFailed(address,
                if (silent) java.net.SocketTimeoutException("failed to connect: no TLS handshake") else ioe,
                com.nuvio.tv.core.network.UnreachableAddresses.SHORT_TTL)
            val lost = attempt(call,address,proxy,"failed",ioe) == RACE_LOST
            // Cancelled in the handshake because another server is to answer instead.
            val left = !lost && !silent && synchronized(this@LtvTransportStats) { phases[call]?.let { it.handshake && it.task in replacing } == true }
            if (left) com.nuvio.tv.core.network.UnreachableAddresses.avoid(address)
            phase(call, "connect_failed", mapOf("address" to (address.address?.hostAddress ?: "unresolved"), "exceptionType" to ioe.javaClass.simpleName))
        }
        override fun secureConnectStart(call: Call) { phase(call, "tls"); synchronized(this@LtvTransportStats) { phases[call]?.let { it.askedAt = nanos(); it.handshake = true } } }
        override fun requestHeadersStart(call: Call) { phase(call, "request_headers") }
        override fun responseHeadersStart(call: Call) { phase(call, "response_headers") }
        override fun responseHeadersEnd(call: Call, response: Response) { phase(call, "await_body"); synchronized(this@LtvTransportStats) { phases[call]?.askedAt = -1L } }
        override fun callEnd(call: Call) { synchronized(this@LtvTransportStats) { phases.remove(call)?.let { event("http_end",mapOf("call" to it.id,"bodyBytes" to it.bytes,"node" to it.node)) } } }
        override fun requestHeadersEnd(call: Call, request: Request) { synchronized(this@LtvTransportStats) { callTimes[call]=System.nanoTime(); phases[call]?.let { it.askedAt = nanos(); it.handshake = false } }; phase(call, "await_headers") }
        override fun connectionReleased(call: Call, connection: Connection) {
            synchronized(this@LtvTransportStats) {
                released[connection]=System.nanoTime(); idle.add(connection)
                event("connection_released",mapOf("call" to (phases[call]?.id ?: -1L),"connection" to (connections[connection] ?: -1L)))
            }
        }
        override fun connectionAcquired(call: Call, connection: Connection) {
            phase(call, "connection_acquired")
            acquiredConnections.incrementAndGet()
            synchronized(this@LtvTransportStats) {
                val ticket=connectionTicket(call)
                if(ticket?.task==requiredTask && ticket.chunk==requiredChunk) {
                    event(if(released.containsKey(connection)) "required_pool_acquired" else "required_new_connection_acquired",mapOf("call" to (phases[call]?.id ?: -1L),"task" to ticket.task,"chunk" to ticket.chunk,
                        "requiredWaitMs" to (System.nanoTime()-requiredSince)/1_000_000.0,
                        "releaseToAcquireMs" to (released[connection]?.let { (System.nanoTime()-it)/1_000_000.0 } ?: -1.0)))
                    endRequiredChunk(ticket.chunk,"connection_acquired")
                }
                idle.remove(connection)
                val old = connections[connection]
                if(old!=null) reusedConnections.incrementAndGet()
                val id = old ?: (++nextConnection).also { connections[connection]=it }
                val socket = connection.socket().remoteSocketAddress as? InetSocketAddress
                val address = socket?.address?.hostAddress ?: "unknown"
                val key = "$address:${socket?.port ?: 0}/${connection.protocol()}/c$id"
                nodes[key]=(nodes[key] ?: 0)+1
                phases[call]?.node = key
                phases[call]?.server = connection.route().socketAddress
                handshakeFailures.remove(call)
                event("connection",mapOf("call" to (phases[call]?.id ?: -1L),"node" to key,"reused" to (old!=null)))
            }
        }
        override fun canceled(call: Call) { phase(call, "cancelled"); cancelledCalls.incrementAndGet();lastCancelNanos=System.nanoTime();event("cancelled") }
        override fun callFailed(call: Call, ioe: IOException) { phase(call, "failed"); synchronized(this@LtvTransportStats) { phases.remove(call)?.let { event("http_failed_end",mapOf("call" to it.id,"bodyBytes" to it.bytes,"node" to it.node)) } }; failedCalls.incrementAndGet();lastFailureNanos=System.nanoTime();event("call_failed",mapOf("exceptionType" to ioe.javaClass.simpleName)) }
    }

    /** A genuine body-read idle timeout, after headers. The default connection count and header timeout stay unchanged. */
    fun bodyIdleInterceptor(): Interceptor = Interceptor { chain ->
        val response=try{chain.proceed(chain.request())}catch(error:IOException){
            if(consumeHeaderDeadline(chain.call()))throw java.net.SocketTimeoutException("Required Range response headers deadline").apply{initCause(error)}
            throw error
        }
        // A late successful response remains owned by the same Future; never publish a second response.
        consumeHeaderDeadline(chain.call())
        response.body?.source()?.timeout()?.timeout(BODY_IDLE_MS,TimeUnit.MILLISECONDS)
        response
    }

    fun delivered(upstream: DataSource): DataSource {
        val metrics = if(deliveryReads.size < 64) LtvDeliveryReadMetrics().also { deliveryReads.add(it) } else null
        return object: DataSource by upstream, ByteBufferDataReader {
        override fun supportsByteBufferRead(): Boolean =
            upstream is ByteBufferDataReader && upstream.supportsByteBufferRead()
        override fun read(buffer: ByteBuffer, length: Int): Int {
            readCalls.incrementAndGet(); byteBufferReadCalls.incrementAndGet(); readSinceNanos = System.nanoTime()
            val start = readSinceNanos
            var returned = -1
            try {
                return (upstream as ByteBufferDataReader).read(buffer, length).also {
                    returned = it
                    if (it > 0) { deliveredBytes.addAndGet(it.toLong()); byteBufferDeliveredBytes.addAndGet(it.toLong()) }
                }
            } finally { val ended = System.nanoTime(); lastReadEndNanos = ended; readSinceNanos = 0L
                if(detailedReadsEnabled) {
                    val full = metrics?.record(true, length, returned, ended-start, start) ?: (ended-start)
                    deliveryThreadTime.get()!![0] += full
                } }
        }
        override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
            readCalls.incrementAndGet(); readSinceNanos = System.nanoTime()
            val start = readSinceNanos
            var returned = -1
            try { return upstream.read(buffer,offset,length).also { returned = it; if(it>0) deliveredBytes.addAndGet(it.toLong()) } }
            finally { val ended = System.nanoTime(); lastReadEndNanos = ended; readSinceNanos = 0L
                if(detailedReadsEnabled) {
                    val full = metrics?.record(false, length, returned, ended-start, start) ?: (ended-start)
                    deliveryThreadTime.get()!![0] += full
                } }
        }
        }
    }

    @Volatile var pipelineSnapshot: Map<String, Any> = emptyMap()
        private set
    private var pipelineOwner: Any? = null
    @Synchronized fun attachPipeline(owner: Any) { pipelineOwner=owner; pipelineSnapshot=emptyMap() }
    @Synchronized fun detachPipeline(owner: Any) {
        if (pipelineOwner === owner) { pipelineOwner=null; pipelineSnapshot=emptyMap() }
    }
    @Synchronized fun publishPipeline(owner: Any, row: Map<String,Any>) {
        if (pipelineOwner === owner) pipelineSnapshot=row + mapOf("owner" to System.identityHashCode(owner),
            "publishedAtMs" to elapsedMs())
    }
    @Synchronized fun snapshot(): Map<String, Any> = linkedMapOf(
        "playbackStages" to milestones.toMap(), "deliveryReads" to deliveryReads.map { it.snapshot() },
        "rangeReader" to rangeReaderSnapshot(), "extractors" to extractors.map { it.snapshot() },
        "pipeline" to pipelineSnapshot,
        "httpRead" to readSnapshot(), "statsLockWaitMs" to statsLockWaitNanos.get()/1e6,
        "eventSequence" to eventSequence, "eventRingOverwrites" to overwrittenEvents,
        "eventRingCapacity" to 256, "diagnosticWriteFailures" to diagnosticWriteFailures.get(),
        "readCalls" to readCalls.get(), "readPendingMs" to age(readSinceNanos),
        "byteBufferReadCalls" to byteBufferReadCalls.get(), "byteBufferDeliveredBytes" to byteBufferDeliveredBytes.get(),
        "sinceLastReadMs" to age(lastReadEndNanos), "prefixPendingMs" to age(prefixWaitingSinceNanos),
        "neededChunk" to pendingPrefixChunk, "neededChunkReady" to neededChunkReady, "waitingForPrefix" to (prefixWaitingSinceNanos != 0L),
        "loadControl" to lastLoadDecision, "memory" to (memorySnapshot + processMemorySnapshot),
        "systemMemory" to systemMemorySnapshot, "uiHealth" to uiHealth(), "startupBudget" to startupBudget,
        "httpStages" to phases.values.map { mapOf("call" to it.id, "stage" to it.stage, "node" to it.node, "rangeStart" to it.rangeStart, "rangeEnd" to it.rangeEnd, "read" to (bodyMetrics[it.id]?.snapshot() ?: emptyMap<String,Any>()),
            "ageMs" to (System.nanoTime()-it.since)/1_000_000, "totalMs" to (System.nanoTime()-it.created)/1_000_000, "bodyBytes" to it.bytes) },
        "elapsedMs" to (System.nanoTime()-born)/1_000_000,
        "httpBodyBytes" to bodyBytes.get(), "deliveredBytes" to deliveredBytes.get(),
        "validRangeBodyBytes" to validBodyBytes, "duplicateBodyBytes" to duplicateBytes,
        "duplicateRatio" to if(validBodyBytes>0) duplicateBytes.toDouble()/validBodyBytes else 0.0,
        "requestCount" to requests.get(), "rangeRequestCount" to rangeRequests.get(),
        "boundedRangeRequestedBytes" to requestedRangeBytes.get(), "sameRangeRequestsLast1024" to sameRangeRequests.get(),
        "activeBodyReaders" to activeBodies.get(), "connectionsAcquired" to acquiredConnections.get(),
        "connectionsReused" to reusedConnections.get(), "targetNodes" to nodes.toMap(),
        "firstBodySamples" to firstBodyCount.get(),
        "firstBodyAverageMs" to if(firstBodyCount.get()>0) firstBodyNanos.get()/firstBodyCount.get()/1_000_000.0 else 0.0,
        "firstBodyLastMs" to lastFirstBodyNanos.get()/1_000_000.0, "firstBodyMaxMs" to firstBodyMaxNanos.get()/1_000_000.0,
        "prefixWaitCount" to prefixWaits.get(), "prefixWaitMs" to prefixWaitNanos.get()/1_000_000.0,
        // No pending-future whole-chunk wait remains in either read API.
        "fullChunkWaitCount" to 0, "fullChunkWaitMs" to 0,
        "suffixRecoveries" to recoveries.get(), "cancelledCalls" to cancelledCalls.get(), "failedCalls" to failedCalls.get(),
        "backoffCount" to backoffWaits.get(), "backoffMs" to backoffNanos.get()/1_000_000.0, "recentEvents" to events.toList(),
        "lastRequestMs" to relative(lastRequestNanos), "lastFailureMs" to relative(lastFailureNanos), "lastCancelMs" to relative(lastCancelNanos)
    )
    private fun age(time:Long) = if(time==0L) 0L else (System.nanoTime()-time)/1_000_000
    private fun relative(time:Long) = if(time==0L) -1L else (time-born)/1_000_000
}
