package com.nuvio.tv.ui.screens.player

import android.graphics.Bitmap
import android.graphics.Canvas
import android.os.Handler
import android.os.Looper
import androidx.media3.common.C
import androidx.media3.common.DataReader
import androidx.media3.common.Format
import androidx.media3.common.MimeTypes
import androidx.media3.common.text.Cue
import androidx.media3.common.text.CueGroup
import androidx.media3.common.util.ParsableByteArray
import androidx.media3.exoplayer.audio.AudioRendererEventListener
import androidx.media3.exoplayer.text.SubtitleDecoderFactory
import androidx.media3.exoplayer.text.TextOutput
import androidx.media3.exoplayer.text.TextRenderer
import androidx.media3.exoplayer.video.VideoRendererEventListener
import androidx.media3.extractor.*
import androidx.media3.extractor.text.SubtitleTranscodingExtractorOutput
import androidx.media3.ui.SubtitleView
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows
import org.robolectric.annotation.Config
import java.io.ByteArrayOutputStream
import java.util.concurrent.TimeUnit

@RunWith(RobolectricTestRunner::class)
@Config(sdk=[35],manifest=Config.NONE)
@androidx.annotation.OptIn(markerClass=[androidx.media3.common.util.UnstableApi::class])
class Ltv9011P6BSubtitlesTest {
    @Test fun selectedRendererSwitchesPgsTextPgsAndClearsOnDisableAndSeek() {
        val groups=mutableListOf<CueGroup>()
        val renderers=LtvPgsSubtitles.Renderers(RuntimeEnvironment.getApplication()).createRenderers(
            Handler(Looper.getMainLooper()),object:VideoRendererEventListener {},object:AudioRendererEventListener {},
            object:TextOutput { override fun onCues(cues:CueGroup) { groups.add(cues) } }, { })
        val renderer=renderers.filterIsInstance<TextRenderer>().single()
        val text=Format.Builder().setSampleMimeType(MimeTypes.APPLICATION_MEDIA3_CUES)
            .setCueReplacementBehavior(Format.CUE_REPLACEMENT_BEHAVIOR_REPLACE).build()
        val textBytes=androidx.media3.extractor.text.CueEncoder().encode(listOf(Cue.Builder().setText("text").build()),1_000_000)
        try {
            for ((format,payload) in listOf(pgs to sample(),text to textBytes,pgs.buildUpon().setId("other").build() to sample())) {
                var step=0
                val stream=object:androidx.media3.exoplayer.source.SampleStream {
                    override fun isReady()=true
                    override fun maybeThrowError() {}
                    override fun skipData(positionUs:Long)=0
                    override fun readData(holder:androidx.media3.exoplayer.FormatHolder,
                                          buffer:androidx.media3.decoder.DecoderInputBuffer,flags:Int):Int = when(step++) {
                        0 -> { holder.format=format;C.RESULT_FORMAT_READ }
                        1 -> { buffer.ensureSpaceForWrite(payload.size);buffer.data!!.put(payload)
                            buffer.timeUs=0;buffer.addFlag(C.BUFFER_FLAG_KEY_FRAME);C.RESULT_BUFFER_READ }
                        else -> C.RESULT_NOTHING_READ
                    }
                }
                renderer.enable(androidx.media3.exoplayer.RendererConfiguration.DEFAULT,arrayOf(format),stream,
                    0,false,false,0,0,androidx.media3.exoplayer.source.MediaSource.MediaPeriodId("test"))
                renderer.start();groups.clear()
                val deadline=System.nanoTime()+TimeUnit.SECONDS.toNanos(3)
                while(groups.none{it.cues.isNotEmpty()} && System.nanoTime()<deadline) {
                    renderer.render(0,0);Shadows.shadowOf(Looper.getMainLooper()).idle();Thread.yield()
                }
                val cues=groups.last{it.cues.isNotEmpty()}.cues
                if(format.sampleMimeType==MimeTypes.APPLICATION_PGS) assertNotNull(cues.single().bitmap)
                else assertEquals("text",cues.single().text.toString())
                renderer.resetPosition(1_000_000);Shadows.shadowOf(Looper.getMainLooper()).idle()
                assertTrue(groups.last().cues.isEmpty())
                renderer.stop();renderer.disable();Shadows.shadowOf(Looper.getMainLooper()).idle()
                assertTrue(groups.last().cues.isEmpty())
            }
        } finally {renderers.forEach{it.release()}}
    }
    private val pgs=Format.Builder().setId("pgs").setSampleMimeType(MimeTypes.APPLICATION_PGS).build()
    // One palette entry, one 1x1 bitmap, a display position and end segment; no network/media fixture.
    private fun sample():ByteArray {
        val out=ByteArrayOutputStream()
        fun segment(type:Int, bytes:ByteArray) { out.write(type);out.write(bytes.size shr 8);out.write(bytes.size);out.write(bytes) }
        segment(0x14,byteArrayOf(0,0,1,235.toByte(),128.toByte(),128.toByte(),255.toByte()))
        segment(0x16,byteArrayOf(0,1,0,1)+ByteArray(15))
        segment(0x15,byteArrayOf(0,0,0,128.toByte(),0,0,5,0,1,0,1,1))
        segment(0x80,byteArrayOf());return out.toByteArray()
    }
    @Test fun extractorFactoryKeepsPgsRawAndOtherSubtitlesTranscoded() {
        val bytes=sample();var format:Format?=null;val written=ByteArrayOutputStream();var at=-1L
        val target=object:TrackOutput {
            override fun format(value:Format) { format=value }
            override fun sampleData(input:DataReader,length:Int,allowEndOfInput:Boolean,sampleDataPart:Int):Int = error("array fixture")
            override fun sampleData(data:ParsableByteArray,length:Int,sampleDataPart:Int) {
                val b=ByteArray(length);data.readBytes(b,0,length);written.write(b)
            }
            override fun sampleMetadata(timeUs:Long,flags:Int,size:Int,offset:Int,crypto:TrackOutput.CryptoData?) { at=timeUs }
        }
        val sink=object:ExtractorOutput {
            override fun track(id:Int,type:Int)=target
            override fun endTracks() {}
            override fun seekMap(seekMap:SeekMap) {}
        }
        val mkv=LtvPgsSubtitles.extractors().createExtractors().first{it is androidx.media3.extractor.mkv.MatroskaExtractor}
        mkv.init(sink)
        val field=mkv.javaClass.getDeclaredField("extractorOutput").apply{isAccessible=true}
        val actual=field.get(mkv) as SubtitleTranscodingExtractorOutput
        val output=actual.track(5,C.TRACK_TYPE_TEXT)
        output.format(pgs);output.sampleData(ParsableByteArray(bytes),bytes.size)
        output.sampleMetadata(123_000,C.BUFFER_FLAG_KEY_FRAME,bytes.size,0,null)
        assertEquals(MimeTypes.APPLICATION_PGS,format!!.sampleMimeType)
        assertArrayEquals(bytes,written.toByteArray());assertEquals(123_000L,at)
        output.format(Format.Builder().setSampleMimeType(MimeTypes.APPLICATION_SUBRIP).build())
        assertEquals(MimeTypes.APPLICATION_MEDIA3_CUES,format!!.sampleMimeType)
        assertEquals(MimeTypes.APPLICATION_SUBRIP,format!!.codecs)
        mkv.seek(0,0);mkv.release()
    }
    @Test fun stockAsyncDecoderProducesBitmapAndFlushesForSeekAndTrackReplacement() {
        val decoder=SubtitleDecoderFactory.DEFAULT.createDecoder(pgs)
        try {
            assertEquals("PgsParserDecoder",decoder.name)
            repeat(2) { pass ->
                val input=decoder.dequeueInputBuffer()!!;val bytes=sample()
                input.ensureSpaceForWrite(bytes.size);input.data!!.put(bytes);input.timeUs=pass*1_000_000L;input.flip()
                decoder.queueInputBuffer(input)
                val deadline=System.nanoTime()+TimeUnit.SECONDS.toNanos(3)
                var output=decoder.dequeueOutputBuffer()
                while(output==null && System.nanoTime()<deadline) { Thread.yield();output=decoder.dequeueOutputBuffer() }
                assertNotNull(output)
                val cue=output!!.getCues(pass*1_000_000L).single()
                assertNotNull(cue.bitmap);assertEquals(1,cue.bitmap!!.width);assertEquals(1,cue.bitmap!!.height)
                output.release();decoder.flush();decoder.setOutputStartTimeUs(0)
            }
        } finally { decoder.release() }
    }
    @Test fun productionRendererEnablesLegacyAndSubtitleViewAcceptsBitmapTextAndClear() {
        val context=RuntimeEnvironment.getApplication()
        val renderers=LtvPgsSubtitles.Renderers(context).createRenderers(Handler(Looper.getMainLooper()),
            object:VideoRendererEventListener {},object:AudioRendererEventListener {},object:TextOutput {
                override fun onCues(cues: CueGroup) {}
            }, { })
        val renderer=renderers.filterIsInstance<TextRenderer>().single()
        assertEquals(true,TextRenderer::class.java.getDeclaredField("legacyDecodingEnabled").apply{isAccessible=true}.get(renderer))
        val view=SubtitleView(context);view.layout(0,0,1920,1080)
        val bitmap=Bitmap.createBitmap(1,1,Bitmap.Config.ARGB_8888)
        val cues=listOf(Cue.Builder().setBitmap(bitmap).setPosition(0.5f).setSize(0.2f).build(),Cue.Builder().setText("test").build())
        val canvas=Canvas(Bitmap.createBitmap(1920,1080,Bitmap.Config.ARGB_8888))
        view.setCues(cues);view.draw(canvas)
        view.setCues(emptyList());view.draw(canvas)
        view.setCues(cues);view.draw(canvas)
        renderers.forEach{it.release()}
    }
}
