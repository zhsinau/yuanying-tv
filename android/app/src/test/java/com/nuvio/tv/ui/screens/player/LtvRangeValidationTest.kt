package com.nuvio.tv.ui.screens.player

import org.junit.Test
import org.junit.Assert.assertEquals
import java.io.IOException

class LtvRangeValidationTest {
    private val total = 90L * 1024 * 1024 * 1024
    @Test fun acceptsRangeBeyond32BitAndLastByte() {
        val start = 70L * 1024 * 1024 * 1024
        LtvRangeValidation.validate("bytes=$start-${start + 1023}", 206, "bytes $start-${start + 1023}/$total", 1024, total)
        LtvRangeValidation.validate("bytes=${total-1}-", 206, "bytes ${total-1}-${total-1}/$total", 1, total)
    }
    @Test(expected=IOException::class) fun rejectsIgnoredRange() {
        LtvRangeValidation.validate("bytes=4294967296-4294968319", 200, null, total, total)
    }
    @Test(expected=IOException::class) fun rejectsShiftedRange() {
        LtvRangeValidation.validate("bytes=4294967296-4294968319", 206, "bytes 0-1023/$total", 1024, total)
    }
    @Test(expected=IOException::class) fun rejectsRenewedDifferentSize() {
        LtvRangeValidation.validate("bytes=0-1023", 206, "bytes 0-1023/${total+1}", 1024, total)
    }
    @Test(expected=IOException::class) fun rejectsTruncatedDeclaredBody() {
        LtvRangeValidation.validate("bytes=0-1023", 206, "bytes 0-1023/$total", 1023, total)
    }
    @Test(expected=IOException::class) fun rejectsOverflowingContentRange() {
        LtvRangeValidation.validate("bytes=0-1023", 206, "bytes 0-1023/99999999999999999999999", 1024, total)
    }
    @Test fun acceptsFullFileOnlyAtKnownSize() {
        LtvRangeValidation.validate(null, 200, null, total, total)
    }
    @Test fun covers32BitEdgesSampleAndLargerFiles() {
        val sizes = listOf(Int.MAX_VALUE.toLong(), Int.MAX_VALUE.toLong() + 1, 1L shl 32, total, 1L shl 40, 1L shl 50, Long.MAX_VALUE)
        val piece = 8L * 1024 * 1024
        for (size in sizes) {
            val last = size - 1
            LtvRangeValidation.validate("bytes=$last-", 206, "bytes $last-$last/$size", 1L, size)
            val index = last / piece
            val start = LtvByteGeometry.chunkStart(index, piece)
            assertEquals(size, LtvByteGeometry.chunkEnd(start, piece, size))
            assertEquals(size, LtvByteGeometry.boundary(last, piece, 1))
        }
    }
    @Test fun cacheIndexMayExceedIntRange() {
        val piece = 8L * 1024 * 1024
        val index = Int.MAX_VALUE.toLong() + 1
        val start = LtvByteGeometry.chunkStart(index, piece)
        assertEquals(index, start / piece)
        assertEquals(start + piece, LtvByteGeometry.chunkEnd(start, piece, start + 2 * piece))
    }
    @Test(expected=IOException::class) fun rejectsChunkMultiplicationOverflow() {
        LtvByteGeometry.chunkStart(Long.MAX_VALUE, 8L * 1024 * 1024)
    }
    @Test(expected=IOException::class) fun rejectsOverflowingRequestEnd() {
        LtvRangeValidation.validate("bytes=0-99999999999999999999999", 206, "bytes 0-1023/$total", 1024, total)
    }
}
