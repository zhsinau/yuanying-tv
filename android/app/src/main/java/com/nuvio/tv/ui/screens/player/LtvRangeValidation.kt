package com.nuvio.tv.ui.screens.player

import java.io.IOException

/** The known Launcher file size is also required on every renewed URL. All offsets remain Long. */
internal object LtvRangeValidation {
    fun validate(requestRange: String?, code: Int, contentRange: String?, length: Long, total: Long) {
        if (total <= 0) throw IOException("FILE_SIZE_UNKNOWN")
        if (requestRange == null) {
            if (code != 200 || length != total) throw IOException("FILE_LENGTH_MISMATCH")
            return
        }
        val wanted = Regex("bytes=(\\d+)-(\\d*)").matchEntire(requestRange)
            ?: throw IOException("REQUEST_RANGE_INVALID")
        val start = wanted.groupValues[1].toLongOrNull() ?: throw IOException("RANGE_OVERFLOW")
        val endText = wanted.groupValues[2]
        val end = if (endText.isEmpty()) total - 1 else endText.toLongOrNull() ?: throw IOException("RANGE_OVERFLOW")
        val actual = contentRange?.let { Regex("bytes (\\d+)-(\\d+)/(\\d+)", RegexOption.IGNORE_CASE).matchEntire(it) }
            ?: throw IOException("CONTENT_RANGE_MISSING")
        val values = actual.groupValues.drop(1).map { it.toLongOrNull() ?: throw IOException("RANGE_OVERFLOW") }
        val expectedEnd = minOf(end, total - 1)
        if (code != 206 || start < 0 || start >= total || expectedEnd < start ||
            values != listOf(start, expectedEnd, total) || (length >= 0 && length != expectedEnd - start + 1)) {
            throw IOException("CONTENT_RANGE_MISMATCH")
        }
    }
}

/** Absolute positions and cache keys are Long; only offsets inside a bounded piece become Int. */
internal object LtvByteGeometry {
    fun chunkStart(index: Long, piece: Long): Long {
        if (index < 0 || piece <= 0 || index > Long.MAX_VALUE / piece) throw IOException("CHUNK_OVERFLOW")
        return index * piece
    }
    fun chunkEnd(start: Long, piece: Long, total: Long): Long {
        if (start < 0 || piece <= 0 || total <= start) throw IOException("CHUNK_RANGE_INVALID")
        return start + minOf(piece, total - start)
    }
    fun boundary(position: Long, piece: Long, remaining: Long): Long {
        if (position < 0 || piece <= 0 || remaining < 0 || remaining > Long.MAX_VALUE - position) throw IOException("CHUNK_RANGE_INVALID")
        return position + minOf(piece - position % piece, remaining)
    }
}
