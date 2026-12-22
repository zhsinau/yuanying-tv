package com.nuvio.tv.ui.screens.player

import android.net.Uri
import android.util.Log
import androidx.media3.common.C
import androidx.media3.common.ByteBufferDataReader
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.TransferListener
import java.io.IOException
import java.nio.ByteBuffer
import java.util.concurrent.Executors
import java.util.concurrent.Future
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong

/**
 * One progressive stream with Custom network off: a single download while [downloads] says 1, the chunk session
 * (limited live to [downloads]) while it says more. Upshifts open at the next unread byte, without waiting for a
 * slow single connection to reach a piece boundary. Downshifts retain the sequential-run and boundary guards.
 * [received] counts what arrives on the
 * single path; the chunk session counts its own. [multiOpen] counts instances reading from the chunk session.
 */
@UnstableApi
internal class AutoSpeedupDataSource(
    private val single: DataSource.Factory,
    private val multi: DataSource.Factory,
    private val pieceBytes: () -> Long,
    private val downloads: () -> Int,
    private val received: AtomicLong,
    private val onMultiClosed: () -> Unit = {},
    private val multiOpen: AtomicInteger = AtomicInteger(),
    private val onFirstByte: (Long) -> Unit = {},
    private val onOpened: (String?) -> Unit = {},
    private val retainRange: () -> Boolean = { false }
) : DataSource, ByteBufferDataReader {
    private class Pending(val multi: Boolean, val atRead: Long, val source: DataSource, val opened: Future<*>)

    private val listeners = mutableListOf<TransferListener>()
    private var spec: DataSpec? = null
    private var current: DataSource? = null
    private var multiActive = false
    private var readThisOpen = 0L
    private var switchAfter = MIN_RUN_BYTES
    private var switchFailed = false
    private var pending: Pending? = null
    private var byteBufferScratch: ByteArray? = null

    override fun addTransferListener(transferListener: TransferListener) {
        listeners += transferListener
    }

    override fun open(dataSpec: DataSpec): Long {
        dropPending()
        spec = dataSpec
        readThisOpen = 0L
        switchAfter = MIN_RUN_BYTES
        switchFailed = false
        val wantMulti = downloads() > 1 || retainRange()
        if (!wantMulti) onMultiClosed()
        val source = create(wantMulti)
        current = source
        val startNs = System.nanoTime()
        val length = source.open(dataSpec)
        if (length >= 0L && dataSpec.length == C.LENGTH_UNSET.toLong()) {
            spec = dataSpec.buildUpon().setLength(length).build()
        }
        if (!wantMulti) onFirstByte((System.nanoTime() - startNs) / 1_000_000L)
        onOpened(source.uri?.toString())
        setMulti(wantMulti)
        return length
    }

    override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
        val toBoundary = maybeSwitch()
        val source = current ?: throw IOException("Not open")
        val capped = if (toBoundary in 1L until length.toLong()) toBoundary.toInt() else length
        val read = source.read(buffer, offset, capped)
        if (read > 0) {
            readThisOpen += read
            if (!multiActive) received.addAndGet(read.toLong())
        }
        return read
    }

    override fun supportsByteBufferRead(): Boolean = true

    override fun read(buffer: ByteBuffer, length: Int): Int {
        require(length >= 0 && length <= buffer.remaining())
        if (length == 0) return 0
        val toBoundary = maybeSwitch()
        val source = current ?: throw IOException("Not open")
        val capped = if (toBoundary in 1L until length.toLong()) toBoundary.toInt() else length
        val read = if (source is ByteBufferDataReader && source.supportsByteBufferRead()) {
            source.read(buffer, capped)
        } else {
            // A generic single-source factory may not implement the custom Media3 capability.
            val scratch = byteBufferScratch ?: ByteArray(64 * 1024).also { byteBufferScratch = it }
            source.read(scratch, 0, minOf(capped, scratch.size)).also { if (it > 0) buffer.put(scratch, 0, it) }
        }
        if (read > 0) {
            readThisOpen += read
            if (!multiActive) received.addAndGet(read.toLong())
        }
        return read
    }

    /** Upshifts immediately; a downshift still finishes the current piece. */
    private fun maybeSwitch(): Long {
        val wantMulti = downloads() > 1 || retainRange()
        if (wantMulti == multiActive) {
            dropPending()
            return 0L
        }
        // Upshift at the exact next unread byte; a slow single path must not earn an 8MiB boundary first.
        val upshift = wantMulti && !multiActive
        if ((!upshift || switchFailed) && readThisOpen < switchAfter) return 0L
        val open = spec ?: return 0L
        val position = Math.addExact(open.position, readThisOpen)
        val piece = pieceBytes()
        require(piece in 1L..Int.MAX_VALUE.toLong())
        val toBoundary = if (upshift) 0L else (piece - position % piece) % piece
        if (toBoundary > Long.MAX_VALUE - position) return 0L
        val boundaryRead = readThisOpen + toBoundary
        if (open.length != C.LENGTH_UNSET.toLong() && boundaryRead >= open.length) return 0L
        var next = pending
        if (next != null && (next.multi != wantMulti || next.atRead != boundaryRead)) {
            dropPending()
            next = null
        }
        if (next == null) {
            val source = create(wantMulti)
            val nextSpec = open.subrange(boundaryRead)
            next = Pending(wantMulti, boundaryRead, source, OPENER.submit { source.open(nextSpec) })
            pending = next
        }
        if (toBoundary > 0L) return toBoundary
        pending = null
        try {
            next.opened.get()
        } catch (e: Exception) {
            Log.w(TAG, "AUTO_SPEEDUP: switch to ${pathName(wantMulti)} failed, staying", e)
            runCatching { next.source.close() }
            switchAfter = readThisOpen + minOf(RETRY_AFTER_BYTES, Long.MAX_VALUE - readThisOpen)
            switchFailed = true
            return 0L
        }
        val old = current
        val oldWasMulti = multiActive
        current = next.source
        spec = open.subrange(readThisOpen)
        readThisOpen = 0L
        switchAfter = MIN_RUN_BYTES
        switchFailed = false
        setMulti(wantMulti)
        Log.i(TAG, "AUTO_SPEEDUP: path=${pathName(wantMulti)} at=$position")
        runCatching { old?.close() }
        if (oldWasMulti) onMultiClosed()
        return 0L
    }

    /** A path opened ahead that is no longer wanted is closed after its open finishes, on the same thread. */
    private fun dropPending() {
        val stale = pending ?: return
        pending = null
        OPENER.execute { runCatching { stale.opened.get() }; runCatching { stale.source.close() } }
    }

    private fun setMulti(on: Boolean) {
        if (on != multiActive) {
            if (on) multiOpen.incrementAndGet() else multiOpen.decrementAndGet()
        }
        multiActive = on
    }

    private fun create(multiPath: Boolean): DataSource =
        (if (multiPath) multi else single).createDataSource()
            .also { source -> listeners.forEach(source::addTransferListener) }

    private fun pathName(multiPath: Boolean) = if (multiPath) "multi" else "single"

    override fun getUri(): Uri? = current?.uri ?: spec?.uri

    override fun getResponseHeaders(): Map<String, List<String>> = current?.responseHeaders ?: emptyMap()

    override fun close() {
        dropPending()
        val source = current
        val wasMulti = multiActive
        current = null
        byteBufferScratch = null
        setMulti(false)
        try {
            source?.close()
        } finally {
            if (wasMulti && downloads() <= 1 && !retainRange()) onMultiClosed()
        }
    }

    class Factory(
        private val single: DataSource.Factory,
        private val multi: DataSource.Factory,
        private val pieceBytes: () -> Long,
        private val downloads: () -> Int,
        private val received: AtomicLong,
        private val onMultiClosed: () -> Unit = {},
        private val multiOpen: AtomicInteger = AtomicInteger(),
        private val onFirstByte: (Long) -> Unit = {},
        private val onOpened: (String?) -> Unit = {},
        private val retainRange: () -> Boolean = { false }
    ) : DataSource.Factory {
        override fun createDataSource(): DataSource =
            AutoSpeedupDataSource(single, multi, pieceBytes, downloads, received, onMultiClosed, multiOpen, onFirstByte,
                onOpened, retainRange)
    }

    companion object {
        private const val TAG = "AutoSpeedup"
        const val MIN_RUN_BYTES = 4L * 1024L * 1024L
        const val RETRY_AFTER_BYTES = 16L * 1024L * 1024L
        private val OPENER = Executors.newSingleThreadExecutor { r ->
            Thread(r, "auto-speedup-open").apply { isDaemon = true }
        }
    }
}
