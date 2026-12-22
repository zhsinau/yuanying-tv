package com.nuvio.tv.ui.screens.player

import androidx.media3.common.ParserException
import androidx.media3.extractor.DefaultExtractorInput
import androidx.media3.extractor.DummyTrackOutput
import androidx.media3.extractor.Extractor
import androidx.media3.extractor.ExtractorOutput
import androidx.media3.extractor.PositionHolder
import androidx.media3.extractor.SeekMap
import androidx.media3.extractor.TrackOutput
import androidx.media3.extractor.mkv.MatroskaExtractor
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], manifest = Config.NONE)
class LtvMatroskaNalBoundaryTest {
    private fun bytes(vararg values: Int) = ByteArray(values.size) { values[it].toByte() }
    private fun element(id: ByteArray, payload: ByteArray): ByteArray {
        require(payload.size < 127)
        return id + bytes(0x80 or payload.size) + payload
    }

    private fun block(nal: ByteArray) = element(bytes(0xa3), bytes(0x81, 0, 0, 0x80) + nal)
    private fun fixture(nal: ByteArray): Pair<ByteArray, Int> {
        val track = element(bytes(0xae),
            element(bytes(0xd7), bytes(1)) + element(bytes(0x83), bytes(1)) +
                element(bytes(0x86), "V_MPEG4/ISO/AVC".toByteArray()) +
                element(bytes(0x63, 0xa2), bytes(1, 66, 0, 30, 255, 224, 0)) +
                element(bytes(0xe0), element(bytes(0xb0), bytes(16)) +
                    element(bytes(0xba), bytes(16))))
        val tracks = element(bytes(0x16, 0x54, 0xae, 0x6b), track)
        val cluster = bytes(0x1f, 0x43, 0xb6, 0x75, 0xff) + element(bytes(0xe7), bytes(0))
        val info = element(bytes(0x15, 0x49, 0xa9, 0x66),
            element(bytes(0x2a, 0xd7, 0xb1), bytes(0x0f, 0x42, 0x40)))
        val head = bytes(0x18, 0x53, 0x80, 0x67, 0xff) + info + tracks + cluster
        val first = block(nal)
        val sibling = block(bytes(0, 0, 0, 2, 0x65, 0x80))
        return Pair(head + first + sibling, head.size + first.size)
    }

    private class Reader(data: ByteArray) {
        var offset = 0
        val input = DefaultExtractorInput({ buffer, start, length ->
            val count = minOf(length, data.size - offset)
            if (count == 0) -1 else {
                data.copyInto(buffer, start, offset, offset + count)
                offset += count
                count
            }
        }, 0, data.size.toLong())
    }

    private fun read(extractor: MatroskaExtractor, reader: Reader) {
        val holder = PositionHolder()
        repeat(32) {
            val result = extractor.read(reader.input, holder)
            if (result == Extractor.RESULT_END_OF_INPUT) return
            assertEquals(Extractor.RESULT_CONTINUE, result)
        }
        fail("Extractor did not terminate")
    }

    private fun extractor() = MatroskaExtractor().apply {
        init(object : ExtractorOutput {
            override fun track(id: Int, type: Int): TrackOutput = DummyTrackOutput()
            override fun endTracks() {}
            override fun seekMap(seekMap: SeekMap) {}
        })
    }

    @Test fun validNalPreservesTheFollowingBlockAndReachesEos() {
        val data = fixture(bytes(0, 0, 0, 2, 0x65, 0x80)).first
        val reader = Reader(data)
        read(extractor(), reader)
        assertEquals(data.size.toLong(), reader.input.position)
    }

    @Test fun oversizedUnsignedAndTruncatedPrefixesDoNotReadTheNextBlock() {
        val bad = listOf(bytes(0, 0, 0, 21, 0x65, 0x80),
            bytes(0xff, 0xff, 0xff, 0xff, 0x65, 0x80), bytes(0, 0, 0))
        for (nal in bad) {
            val (data, boundary) = fixture(nal)
            val reader = Reader(data)
            val failed = extractor()
            try {
                read(failed, reader)
                fail("Expected a malformed-container failure")
            } catch (error: ParserException) {
                assertTrue(error.contentIsMalformed)
                assertTrue(error.message, error.message!!.startsWith("Matroska NAL length exceeds sample boundary"))
                assertTrue("Read past the EBML Block", reader.input.position <= boundary)
                assertTrue("Consumed input beyond the EBML Block", reader.offset <= boundary)
            } finally {
                failed.release()
            }
            read(extractor(), Reader(fixture(bytes(0, 0, 0, 2, 0x65, 0x80)).first))
        }
    }
}
