package com.nuvio.tv.core.player

import android.content.ComponentCallbacks2
import android.os.SystemClock
import android.util.Log
import androidx.media3.common.util.UnstableApi
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.TimeUnit

/**
 * Gives idle buffer memory back to the box and lowers the buffer budget while the box is short of memory.
 * All work runs on its own thread, never on the playback thread.
 */
@UnstableApi
class BufferMemoryKeeper(
    val control: BufferBudgetControl,
    private val freeMemory: () -> BufferSizing.FreeMemory?,
    private val clock: () -> Long = SystemClock::elapsedRealtime,
    private val worker: Worker = SharedWorker,
    budgetManaged: Boolean = true,
) {
    interface Worker {
        fun run(task: () -> Unit)
        fun runLater(delayMs: Long, task: () -> Unit)
    }

    @Volatile var pressureLevel: Int = LEVEL_NONE
        private set
    @Volatile private var lastPressureAtMs = 0L
    @Volatile private var levelSetAtMs = 0L
    @Volatile private var lastSeekAtMs = 0L
    @Volatile private var seekTrimQueued = false
    @Volatile private var detached = false
    @Volatile var lentBytes: Long = 0L
        private set
    /** Off: a size the user set is only cut when memory is critical; idle memory is still given back. */
    @Volatile var budgetManaged: Boolean = budgetManaged
        private set

    @Volatile private var sharedDownloads = false

    @Volatile private var sharedPieceBytes = 0L
    @Volatile private var sharedMaxRangeBytes = Long.MAX_VALUE
    @Volatile private var sharedActive = false
    @Volatile var lastTrimLevel = 0
        private set
    @Volatile var trimEvents = 0L
        private set

    fun sharedBudgetOverdrawn(): Boolean = sharedActive &&
        lentBytes + control.bufferAllocator.memoryFootprint.toLong() > capBytes(pressureLevel)

    /** Establish a stable split before Exo allocates; one piece stays free for extractor handoff. */
    @Synchronized fun configureSharedDownloads(pieceBytes: Long, maxRangeBytes: Long = Long.MAX_VALUE) {
        require(pieceBytes > 0L)
        sharedMaxRangeBytes = maxRangeBytes.coerceAtLeast(0L)
        sharedPieceBytes = pieceBytes
        sharedDownloads = true
    }

    /** Pure admission query: never trims the allocator or changes its target on the read path. */
    fun downloadBudgetBytes(): Long {
        if (detached) return 0L
        val total = capBytes(pressureLevel)
        val piece = sharedPieceBytes
        val handoff = minOf(piece, (total - BufferSizing.MIN_SIZED_BUFFER_MB * MB).coerceAtLeast(0L))
        val exo = maxOf(sharedExoTarget(total), control.bufferAllocator.memoryFootprint.toLong())
        return (total - handoff - exo).coerceAtLeast(0L)
    }

    private fun sharedExoTarget(total: Long): Long = sharedExoBudget(total, sharedPieceBytes, sharedMaxRangeBytes)

    /** Reservation ownership changes only; the stable Exo target does not follow each completed block. */
    @Synchronized fun coordinateDownloads(reservedBytes: Long): Long {
        if (detached) return 0L
        sharedDownloads = true
        val reserved = reservedBytes.coerceAtLeast(0L)
        val activating = reserved > 0L && sharedPieceBytes > 0L && !sharedActive
        if (activating) sharedActive = true
        if (lentBytes != reserved || (control is ReservableLoadControl && control.sharedDownloadBytes != reserved)) {
            lentBytes = reserved
            if (control is ReservableLoadControl) control.sharedDownloadBytes = reserved
            if (sharedPieceBytes <= 0L || activating) applyTarget()
        }
        return downloadBudgetBytes()
    }

    private val trimListener: (Int) -> Unit = ::onTrimMemory

    fun attach() {
        MemoryPressure.addListener(ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW, trimListener)
    }

    fun detach() {
        detached = true
        MemoryPressure.removeListener(trimListener)
    }

    fun onTrimMemory(level: Int) {
        if (detached) return
        lastTrimLevel = level
        trimEvents++
        val wanted = when {
            level == ComponentCallbacks2.TRIM_MEMORY_UI_HIDDEN -> LEVEL_NONE
            level >= ComponentCallbacks2.TRIM_MEMORY_RUNNING_CRITICAL -> LEVEL_CRITICAL
            level >= ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW -> LEVEL_LOW
            else -> LEVEL_NONE
        }
        worker.run {
            if (wanted > LEVEL_NONE) raise(wanted, "trim:$level") else trimIdle("trim:$level")
        }
    }

    fun setBudgetManaged(enabled: Boolean) {
        if (detached || enabled == budgetManaged) return
        budgetManaged = enabled
        worker.run {
            if (!budgetManaged && pressureLevel == LEVEL_LOW) {
                pressureLevel = LEVEL_NONE
                applyTarget()
                Log.i(TAG, "BUFFER_MEMORY: pressure lifted level=0 capMb=${capOrBudgetMb()} managed=false")
            }
        }
    }

    /** A seek drops the buffer it leaves; what the new position does not refill is given back. */
    fun onSeek() {
        if (detached) return
        lastSeekAtMs = clock()
        if (seekTrimQueued) return
        seekTrimQueued = true
        worker.runLater(SEEK_SETTLE_MS) { seekTrim() }
    }

    private fun seekTrim() {
        val sinceSeek = clock() - lastSeekAtMs
        if (sinceSeek < SEEK_SETTLE_MS) {
            worker.runLater(SEEK_SETTLE_MS - sinceSeek) { seekTrim() }
            return
        }
        seekTrimQueued = false
        trimIdle("seek")
    }

    /** The budget went down (for example DV7 conversion): the allocator's pool follows. */
    fun onBudgetLowered() {
        if (detached) return
        worker.run { applyTarget(); trimIdle("budget") }
    }

    /** Memory the extra downloads of the Automatic speed-up hold; the buffer gives the same amount up. */
    fun setLentBytes(bytes: Long) {
        if (detached) return
        val lent = bytes.coerceAtLeast(0L)
        worker.run {
            if (lent == lentBytes) return@run
            val returned = lent < lentBytes
            lentBytes = lent
            applyTarget()
            if (!returned) trimIdle("lent")
            Log.i(TAG, "BUFFER_MEMORY: lent to downloads mb=${lent / MB} capMb=${capOrBudgetMb()}")
        }
    }

    /** About every 10 s while playing: Android 14 and later no longer sends RUNNING_LOW to visible apps. */
    fun onTick() {
        if (detached) return
        worker.run { check() }
    }

    internal fun check() {
        if (detached) return
        val free = freeMemory()
        val now = clock()
        if (free != null && free.lowMemory) {
            val level = if (pressureLevel == LEVEL_LOW && now - levelSetAtMs >= ESCALATE_AFTER_MS) LEVEL_CRITICAL
                else maxOf(pressureLevel, LEVEL_LOW)
            raise(level, "lowMemory availMb=${free.availMb} thresholdMb=${free.thresholdMb}")
            return
        }
        if (pressureLevel == LEVEL_NONE || now - lastPressureAtMs < RESTORE_QUIET_MS) {
            if (pressureLevel > LEVEL_NONE) trimIdle("pressure")
            return
        }
        val next = if (budgetManaged) pressureLevel - 1 else LEVEL_NONE
        val addedMb = (capBytes(next) - capBytes(pressureLevel)) / MB
        val roomMb = free?.let { it.availMb - it.thresholdMb - BufferSizing.SYSTEM_MARGIN_MB } ?: 0L
        if (free == null || (budgetManaged && roomMb < addedMb)) {
            lastPressureAtMs = now
            return
        }
        pressureLevel = next
        lastPressureAtMs = now
        levelSetAtMs = now
        applyTarget()
        Log.i(TAG, "BUFFER_MEMORY: pressure eased level=$next capMb=${capOrBudgetMb()} availMb=${free.availMb}")
    }

    private fun raise(level: Int, reason: String) {
        if (detached) return
        lastPressureAtMs = clock()
        val changed = level > pressureLevel && (budgetManaged || level == LEVEL_CRITICAL)
        if (changed) {
            pressureLevel = level
            levelSetAtMs = lastPressureAtMs
            applyTarget()
        }
        val freed = trimIdle(null)
        if (changed || freed > 0) {
            Log.i(TAG, "BUFFER_MEMORY: pressure level=$pressureLevel reason=$reason capMb=${capOrBudgetMb()} " +
                "uncappedMb=${control.uncappedBudgetBytes / MB} freedMb=${freed / MB} managed=$budgetManaged")
        }
    }

    internal fun capBytes(level: Int): Long {
        val budget = control.uncappedBudgetBytes
        val share = when (level) {
            LEVEL_LOW -> LOW_SHARE_PERCENT
            LEVEL_CRITICAL -> CRITICAL_SHARE_PERCENT
            else -> return budget
        }
        val floor = minOf(budget, BufferSizing.MIN_SIZED_BUFFER_MB * MB)
        val back = control.backBufferBytes.coerceIn(0L, budget.coerceAtLeast(0L))
        return (back + (budget - back) * share / 100).coerceAtLeast(floor)
    }

    private fun capOrBudgetMb(): Long =
        effectiveCapBytes().takeIf { it >= 0L }?.let { it / MB } ?: (control.uncappedBudgetBytes / MB)

    /** The pressure cap, lowered further by what the extra downloads hold; -1 when neither applies. */
    internal fun effectiveCapBytes(): Long {
        if (sharedActive) return sharedExoTarget(capBytes(pressureLevel))
        val pressure = if (pressureLevel == LEVEL_NONE) -1L else capBytes(pressureLevel)
        val budget = control.uncappedBudgetBytes
        if (lentBytes <= 0L || budget <= 0L) return pressure
        val floor = minOf(budget, BufferSizing.MIN_SIZED_BUFFER_MB * MB)
        val lent = ((if (sharedDownloads) capBytes(pressureLevel) else budget) - lentBytes).coerceAtLeast(floor)
        return if (pressure < 0L) lent else minOf(pressure, lent)
    }

    @Synchronized private fun applyTarget() {
        control.setPressureCapBytes(effectiveCapBytes())
        control.bufferAllocator.setTargetBufferSize(control.allocatorTargetBytes())
    }

    /** Frees idle allocations beyond [KEEP_IDLE_BYTES], a step at a time so the loader never waits long. */
    internal fun trimIdle(reason: String?): Long {
        if (detached) return 0L
        val allocator = control.bufferAllocator
        var freed = 0L
        for (step in 0 until MAX_TRIM_STEPS) {
            val dropped = synchronized(allocator) {
                val idle = allocator.availableBytes
                if (idle <= KEEP_IDLE_BYTES) return@synchronized 0
                val drop = minOf(idle - KEEP_IDLE_BYTES, TRIM_STEP_BYTES)
                val before = allocator.memoryFootprint
                allocator.setTargetBufferSize(allocator.totalBytesAllocated + idle - drop)
                allocator.trim()
                allocator.setTargetBufferSize(control.allocatorTargetBytes())
                before - allocator.memoryFootprint
            }
            if (dropped <= 0) break
            freed += dropped
        }
        if (reason != null && freed > 0) {
            Log.i(TAG, "BUFFER_MEMORY: gave back idle buffer reason=$reason freedMb=${freed / MB} " +
                "heldMb=${allocator.totalBytesAllocated / MB}")
        }
        return freed
    }

    private object SharedWorker : Worker {
        private val executor: ScheduledExecutorService = Executors.newSingleThreadScheduledExecutor { r ->
            Thread(r, "buffer-memory").apply { isDaemon = true }
        }

        override fun run(task: () -> Unit) {
            executor.execute { runCatching(task) }
        }

        override fun runLater(delayMs: Long, task: () -> Unit) {
            executor.schedule({ runCatching(task) }, delayMs, TimeUnit.MILLISECONDS)
        }
    }

    companion object {
        /** The same stable split is used before constructing Exo's fixed back buffer and at runtime. */
        fun sharedExoBudget(total: Long, piece: Long, maxRangeBytes: Long): Long {
            if (piece <= 0L) return minOf(total, BufferSizing.MIN_SIZED_BUFFER_MB * MB)
            val spare = (total - BufferSizing.MIN_SIZED_BUFFER_MB * MB - piece).coerceAtLeast(0L)
            return total - minOf(spare, maxRangeBytes.coerceAtLeast(0L)) / piece * piece - minOf(piece, spare)
        }

        /** Only a Target buffer size set by hand counts as unmanaged. */
        fun budgetManaged(customBuffers: Boolean, budgetManaged: Boolean): Boolean = !customBuffers || budgetManaged

        private const val TAG = "BufferMemory"
        private const val MB = 1024L * 1024L
        const val LEVEL_NONE = 0
        const val LEVEL_LOW = 1
        const val LEVEL_CRITICAL = 2
        const val LOW_SHARE_PERCENT = 60L
        const val CRITICAL_SHARE_PERCENT = 35L
        const val SEEK_SETTLE_MS = 2_000L
        /** After a quiet minute pressure eases one level if the box has room, or straight off for a hand-set size. */
        const val RESTORE_QUIET_MS = 60_000L
        /** Still short of memory this long after the first cut: cut further. */
        const val ESCALATE_AFTER_MS = 30_000L
        const val KEEP_IDLE_BYTES = 2 * 1024 * 1024
        /** 256 allocations of 64 KB per step. */
        const val TRIM_STEP_BYTES = 16 * 1024 * 1024
        private const val MAX_TRIM_STEPS = 256
    }
}
