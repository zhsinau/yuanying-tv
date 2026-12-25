package com.nuvio.tv.ui.screens.player

import androidx.media3.common.ParserException
import androidx.media3.common.PlaybackException
import java.io.EOFException
import java.net.SocketTimeoutException
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class LtvBrokenMediaTest {
    private val stuck = "Playback stuck buffering and not loading"

    @Test fun missingSoundIsABrokenFile() {
        assertTrue(LtvBrokenMedia.isBroken(RuntimeException("Unexpected runtime error", IllegalStateException(stuck))))
    }

    @Test fun aFileThisDeviceCannotPlaySaysWhy() {
        fun error(code: Int, cause: Throwable? = null) = PlaybackException("", cause, code)
        assertNull(LtvBrokenMedia.unplayable(error(PlaybackException.ERROR_CODE_DECODER_INIT_FAILED), false))
        assertNotNull(LtvBrokenMedia.unplayable(error(PlaybackException.ERROR_CODE_DECODING_FORMAT_UNSUPPORTED), true))
        assertTrue(LtvBrokenMedia.unplayable(error(PlaybackException.ERROR_CODE_PARSING_CONTAINER_UNSUPPORTED,
            RuntimeException("DV_COMPAT:UNSUPPORTED_DEVICE")), false)!!.contains("杜比视界"))
        assertNotNull(LtvBrokenMedia.unplayable(error(PlaybackException.ERROR_CODE_PARSING_CONTAINER_MALFORMED), false))
        assertNull(LtvBrokenMedia.unplayable(error(PlaybackException.ERROR_CODE_PARSING_CONTAINER_MALFORMED), true))
        assertNull(LtvBrokenMedia.unplayable(error(PlaybackException.ERROR_CODE_PARSING_CONTAINER_MALFORMED,
            SocketTimeoutException("timeout")), false))
    }

    @Test fun onlyAProblemOfTheFormatIsSharedByOtherFiles() {
        fun error(code: Int, cause: Throwable? = null) = PlaybackException("", cause, code)
        val malformed = PlaybackException.ERROR_CODE_PARSING_CONTAINER_MALFORMED
        val reason = LtvBrokenMedia.formatProblem(error(malformed,
            ParserException.createForMalformedContainer("ContentCompAlgo 0 not supported", null)))
        assertTrue(reason!!.startsWith("ContentCompAlgo 0"))
        assertNotNull(LtvBrokenMedia.formatProblem(error(PlaybackException.ERROR_CODE_DECODING_FORMAT_UNSUPPORTED)))
        assertTrue(LtvBrokenMedia.formatProblem(error(PlaybackException.ERROR_CODE_PARSING_CONTAINER_UNSUPPORTED,
            RuntimeException("DV_COMPAT:UNSUPPORTED_DEVICE"))) == "dolby-vision")
        // Damaged, cut off or not loaded: that file or that moment alone.
        assertNull(LtvBrokenMedia.formatProblem(error(malformed, ParserException.createForMalformedContainer("Invalid EBML", null))))
        assertNull(LtvBrokenMedia.formatProblem(error(PlaybackException.ERROR_CODE_UNSPECIFIED, IllegalStateException(stuck))))
        assertNull(LtvBrokenMedia.formatProblem(error(PlaybackException.ERROR_CODE_DECODING_FORMAT_UNSUPPORTED, SocketTimeoutException("timeout"))))
    }

    @Test fun aFileCutOffInItsLastSecondsHasEnded() {
        fun eof(where: String, cause: Throwable? = null) = PlaybackException("", EOFException().apply {
            stackTrace = arrayOf(StackTraceElement(where, "readFromUpstream", null, 2)); cause?.let(::initCause)
        }, PlaybackException.ERROR_CODE_IO_UNSPECIFIED)
        val cut = eof("androidx.media3.extractor.DefaultExtractorInput")
        assertTrue(LtvBrokenMedia.endsHere(cut, 2_014_000, 2_015_000))
        assertFalse(LtvBrokenMedia.endsHere(cut, 1_200_000, 2_015_000))
        assertFalse(LtvBrokenMedia.endsHere(cut, 2_014_000, -1))
        assertNotNull(LtvBrokenMedia.unplayable(cut, true))
        assertNull(LtvBrokenMedia.unplayable(cut, false))
        // A connection that closes early is not the end of the file.
        for (lost in listOf(eof("okhttp3.internal.http1.Http1ExchangeCodec"),
            eof("androidx.media3.extractor.DefaultExtractorInput", SocketTimeoutException("timeout")))) {
            assertFalse(LtvBrokenMedia.endsHere(lost, 2_014_000, 2_015_000))
            assertNull(LtvBrokenMedia.unplayable(lost, true))
        }
    }

    @Test fun networkAndOtherErrorsAreNot() {
        assertFalse(LtvBrokenMedia.isBroken(null))
        assertFalse(LtvBrokenMedia.isBroken(RuntimeException(SocketTimeoutException("timeout"))))
        assertFalse(LtvBrokenMedia.isBroken(IllegalStateException(stuck, SocketTimeoutException("timeout"))))
        assertFalse(LtvBrokenMedia.isBroken(RuntimeException(IllegalStateException("other"))))
    }
}
