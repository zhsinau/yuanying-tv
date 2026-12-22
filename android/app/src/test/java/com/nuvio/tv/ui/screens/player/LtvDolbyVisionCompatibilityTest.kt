package com.nuvio.tv.ui.screens.player

import android.media.MediaCodecInfo.CodecCapabilities
import android.media.MediaCodecInfo.CodecProfileLevel
import android.media.MediaFormat
import android.net.Uri
import androidx.media3.common.ByteBufferDataReader
import androidx.media3.common.C
import androidx.media3.common.DataReader
import androidx.media3.common.Format
import androidx.media3.common.MimeTypes
import androidx.media3.common.ParserException
import androidx.media3.common.util.ParsableByteArray
import androidx.media3.exoplayer.mediacodec.MediaCodecAdapter
import androidx.media3.exoplayer.mediacodec.MediaCodecInfo
import androidx.media3.exoplayer.mediacodec.MediaCodecSelector
import androidx.media3.exoplayer.mediacodec.MediaCodecUtil
import androidx.media3.exoplayer.source.SampleQueue
import androidx.media3.exoplayer.upstream.DefaultAllocator
import androidx.media3.extractor.DefaultExtractorInput
import androidx.media3.extractor.Extractor
import androidx.media3.extractor.ExtractorOutput
import androidx.media3.extractor.PositionHolder
import androidx.media3.extractor.SeekMap
import androidx.media3.extractor.TrackOutput
import io.mockk.mockk
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.RandomAccessFile
import java.nio.ByteBuffer

@RunWith(RobolectricTestRunner::class)
@Config(sdk=[28])
class LtvDolbyVisionCompatibilityTest {
    private val hevc=Format.Builder().setId("video").setSampleMimeType(MimeTypes.VIDEO_H265).setCodecs("hvc1.2.6.H150.90").build()
    private fun rpu()=javaClass.getResourceAsStream("/dv9015/profile5.nal")!!.use { it.readBytes() }
    private fun annex(nal: ByteArray)=byteArrayOf(0,0,0,1)+nal
    private class Sink : TrackOutput {
        val formats=ArrayList<Format>();val bytes=ByteArrayOutputStream();var samples=0;var sawByteBuffer=false
        override fun format(format: Format) { formats.add(format) }
        override fun sampleData(input: DataReader,length: Int,allowEndOfInput: Boolean,sampleDataPart: Int): Int {
            if(input is ByteBufferDataReader && input.supportsByteBufferRead()) {
                sawByteBuffer=true;val b=ByteBuffer.allocateDirect(length);val n=input.read(b,length)
                if(n>0) { b.flip();val a=ByteArray(n);b.get(a);bytes.write(a) };return n
            }
            val b=ByteArray(length);val n=input.read(b,0,length);if(n>0)bytes.write(b,0,n);return n
        }
        override fun sampleData(data: ParsableByteArray,length: Int,sampleDataPart: Int) {
            val b=ByteArray(length);data.readBytes(b,0,length);bytes.write(b)
        }
        override fun sampleMetadata(timeUs: Long,flags: Int,size: Int,offset: Int,cryptoData: TrackOutput.CryptoData?) {
            assertTrue("Format must precede the first committed sample",formats.isNotEmpty());samples++
        }
    }
    @Test fun realRpuHasValidatedProfile5ButCorruptionAndTruncationDoNot() {
        val bytes=rpu();assertTrue(LtvDv5Rpu.validate(bytes))
        assertFalse(LtvDv5Rpu.validate(bytes.copyOf(12)))
        val corrupt=bytes.clone();corrupt[20]=(corrupt[20].toInt() xor 1).toByte()
        assertFalse(LtvDv5Rpu.validate(corrupt));assertFalse(LtvDv5Rpu.validate(ByteArray(286)))
    }
    @Test fun firstSamplePublishesDvBeforeMetadataAndDoesNotChangeBytesOrInventLevel() {
        val sink=Sink();val video=LtvDolbyVisionCompatibility({true}).Video(sink)
        val bytes=annex(byteArrayOf(0x28,1,22,0,2))+annex(rpu())
        video.format(hevc);assertTrue(sink.formats.isEmpty())
        // Split start codes, NAL header and RPU across arbitrary calls.
        bytes.forEach { video.sampleData(ParsableByteArray(byteArrayOf(it)),1,0) }
        assertTrue(sink.formats.isEmpty())
        video.sampleMetadata(1,1,bytes.size,0,null)
        val f=sink.formats.single();assertEquals(MimeTypes.VIDEO_DOLBY_VISION,f.sampleMimeType)
        assertNull(f.codecs);assertTrue(LtvDolbyVisionCompatibility.recovered(f.buildUpon().build()))
        assertNull("Missing DV level must not enable a HEVC alternative",MediaCodecUtil.getAlternativeCodecMimeType(f))
        assertEquals(hevc.id,f.id);assertSame(hevc.colorInfo,f.colorInfo)
        assertArrayEquals(bytes,sink.bytes.toByteArray());assertEquals(1,sink.samples)
        val d=org.json.JSONObject(LtvVideoDiagnostics.formatFields(f));assertEquals(5,d.getInt("dvProfile"))
        assertTrue(d.isNull("dvLevel"));assertTrue(d.isNull("compatibilityId"))
    }
    @Test fun ordinaryHevcAndStandardDvRemainUnchanged() {
        val sink=Sink();val video=LtvDolbyVisionCompatibility({error("not DV")}).Video(sink)
        val b=annex(byteArrayOf(0x28,1,12,34))
        video.format(hevc);video.sampleData(ParsableByteArray(b),b.size,0);video.sampleMetadata(1,1,b.size,0,null)
        assertSame(hevc,sink.formats.single());assertArrayEquals(b,sink.bytes.toByteArray())
        val dv=hevc.buildUpon().setSampleMimeType(MimeTypes.VIDEO_DOLBY_VISION).setCodecs("dvhe.05.06").build()
        video.format(dv);assertSame(dv,sink.formats.last())
        video.sampleData(ParsableByteArray(b),b.size,0);video.sampleMetadata(2,1,b.size,0,null)
        assertEquals(2,sink.formats.size)
    }
    @Test fun invalidRpuAndUnsupportedDeviceFailBeforeVideoMetadata() {
        for(supported in listOf(true,false)) {
            val sink=Sink();val video=LtvDolbyVisionCompatibility({supported}).Video(sink)
            val nal=rpu();if(supported)nal[20]=(nal[20].toInt() xor 1).toByte()
            val b=annex(nal);video.format(hevc);video.sampleData(ParsableByteArray(b),b.size,0)
            try {video.sampleMetadata(0,1,b.size,0,null);fail("must not publish false HEVC")}
            catch(e:ParserException) {assertNotNull(LtvDolbyVisionCompatibility.failureMessage(e))}
            assertEquals(0,sink.samples);assertTrue(sink.formats.isEmpty())
        }
    }
    @Test fun byteBufferCapabilityAndMixedReadsPreserved() {
        val sink=Sink();val video=LtvDolbyVisionCompatibility({true}).Video(sink)
        val b=annex(rpu());video.format(hevc)
        video.sampleData(ParsableByteArray(b.copyOfRange(0,3)),3,0)
        val source=object:ByteBufferDataReader {
            override fun supportsByteBufferRead()=true
            override fun read(buffer: ByteArray,offset: Int,length: Int):Int=error("ByteBuffer must stay direct")
            override fun read(buffer: ByteBuffer,length: Int):Int {buffer.put(b,3,b.size-3);return b.size-3}
        }
        assertEquals(b.size-3,video.sampleData(source,b.size-3,false,0))
        video.sampleMetadata(3,1,b.size,0,null)
        assertTrue(sink.sawByteBuffer);assertArrayEquals(b,sink.bytes.toByteArray())
        assertTrue(LtvDolbyVisionCompatibility.recovered(sink.formats.single()))
    }
    @Test fun seekDropsPartialProbeAndDoesNotTurnAnOrdinarySampleIntoDv() {
        val sink=Sink();val video=LtvDolbyVisionCompatibility({true}).Video(sink)
        val b=annex(rpu());video.format(hevc);video.sampleData(ParsableByteArray(b.copyOf(20)),20,0)
        video.seek();sink.bytes.reset()
        val normal=annex(byteArrayOf(0x28,1,22));video.sampleData(ParsableByteArray(normal),normal.size,0)
        video.sampleMetadata(0,1,normal.size,0,null);assertSame(hevc,sink.formats.single())
    }
    @Test fun largeOrdinaryAccessUnitDoesNotFailOrAllocateFrameSizedProbe() {
        val scan=LtvDv5Rpu.Scan();annex(byteArrayOf(0x28,1)).forEach {scan.accept(it.toInt() and 255)}
        repeat(5*1024*1024){scan.accept(7)};scan.finish();assertFalse(scan.invalid);assertFalse(scan.found)
    }
    @Test fun realSampleQueueAcceptsBytesBeforeFormatAndCommitsOnlyAfterDvPublication() {
        val q=SampleQueue.createWithoutDrm(DefaultAllocator(true,64*1024,0,false))
        try {
            val video=LtvDolbyVisionCompatibility({true}).Video(q);val b=annex(rpu())
            video.format(hevc);assertNull(q.upstreamFormat)
            video.sampleData(ParsableByteArray(b),b.size,0)
            assertEquals(0,q.writeIndex);assertNull(q.upstreamFormat)
            video.sampleMetadata(0,C.BUFFER_FLAG_KEY_FRAME,b.size,0,null)
            assertEquals(1,q.writeIndex);assertTrue(LtvDolbyVisionCompatibility.recovered(q.upstreamFormat!!))
        } finally {q.release()}
    }
    @Test fun unknownProfileWithCorrectCrcIsNotAcceptedAsProfile5() {
        val input=rpu();val rb=ByteArrayOutputStream();var zeros=0
        for(i in 2 until input.size) {
            val v=input[i].toInt() and 255
            if(zeros>=2 && v==3) {zeros=0;continue}
            rb.write(v);zeros=if(v==0)zeros+1 else 0
        }
        val raw=rb.toByteArray();raw[3]=(raw[3].toInt() or 8).toByte() // vdr_rpu_profile=1, not profile 5.
        var crc=-1
        for(i in 1 until raw.size-5) {
            crc=crc xor ((raw[i].toInt() and 255) shl 24)
            repeat(8){crc=if(crc<0)(crc shl 1) xor 0x04c11db7 else crc shl 1}
        }
        for(i in 0..3)raw[raw.size-5+i]=(crc ushr ((3-i)*8)).toByte()
        val out=ByteArrayOutputStream();out.write(byteArrayOf(0x7c,1));zeros=0
        for(b in raw) {
            val v=b.toInt() and 255
            if(zeros>=2 && v<=3){out.write(3);zeros=0}
            out.write(v);zeros=if(v==0)zeros+1 else 0
        }
        assertFalse(LtvDv5Rpu.validate(out.toByteArray()))
        val scan=LtvDv5Rpu.Scan();annex(out.toByteArray()).forEach {scan.accept(it.toInt() and 255)}
        scan.finish();assertTrue(scan.invalid);assertFalse(scan.found)
    }
    @Test fun profile5AdapterSetsOnlyKnownProfileAndKeepsOriginalConfigurationOwnership() {
        val sink=Sink();val c=LtvDolbyVisionCompatibility({true});val video=c.Video(sink);val b=annex(rpu())
        video.format(hevc);video.sampleData(ParsableByteArray(b),b.size,0);video.sampleMetadata(0,1,b.size,0,null)
        val f=sink.formats.single();val codec=info(CodecProfileLevel.DolbyVisionProfileDvheStn,"arbitrary.dv5")
        val media=MediaFormat.createVideoFormat(MimeTypes.VIDEO_DOLBY_VISION,1920,1080)
        val config=MediaCodecAdapter.Configuration.createForVideoDecoding(codec,media,f,null,null)
        val adapter=mockk<MediaCodecAdapter>();var called=0
        val wrapped=c.adapter(MediaCodecAdapter.Factory {actual ->assertSame(config,actual);called++;adapter})
        assertSame(adapter,wrapped.createAdapter(config));assertEquals(1,called)
        assertEquals(CodecProfileLevel.DolbyVisionProfileDvheStn,media.getInteger(MediaFormat.KEY_PROFILE))
        assertFalse(media.containsKey(MediaFormat.KEY_LEVEL));assertFalse(media.containsKey("color-transfer"))
        val wrong=MediaCodecAdapter.Configuration.createForVideoDecoding(info(CodecProfileLevel.DolbyVisionProfileDvheSt,"only.dv8"),media,f,null,null)
        try {wrapped.createAdapter(wrong);fail("no unsupported decoder")}
        catch(e:ParserException){assertEquals(1,called)}
        try {c.adapter(MediaCodecAdapter.Factory {throw java.io.IOException("codec init failed")}).createAdapter(config);fail()}
        catch(e:ParserException){assertTrue(e.message!!.contains("DECODER_CONFIGURATION"))}
    }
    private fun element(id: String, bytes: ByteArray): ByteArray {
        val prefix=id.chunked(2).map { it.toInt(16).toByte() }.toByteArray()
        var n=1;while(bytes.size >= (1L shl (7*n))-1)n++
        val value=(1L shl (7*n)) or bytes.size.toLong()
        return prefix+ByteArray(n){(value ushr (8*(n-1-it))).toByte()}+bytes
    }
    private fun mkv(standardDv: Boolean, payload: ByteArray):ByteArray {
        fun e(id:String,vararg bytes:Int)=element(id,bytes.map{it.toByte()}.toByteArray())
        val hvcc=javaClass.getResourceAsStream("/dv9015/hevc.hvcc")!!.use {it.readBytes()}
        val header=element("1a45dfa3",e("4286",1)+e("42f7",1)+e("42f2",4)+e("42f3",8)+
            element("4282","matroska".toByteArray())+e("4287",4)+e("4285",2))
        // Synthetic declared Level 6 tests standard signalling only; it is NOT the user's unknown DV level.
        val mapping=if(standardDv)element("41e4",element("41e7","dvcC".toByteArray())+
            e("41ed",1,0,10,0x35,0))else byteArrayOf()
        val track=e("d7",1)+e("83",1)+element("86","V_MPEGH/ISO/HEVC".toByteArray())+
            element("63a2",hvcc)+element("e0",e("b0",0x0f,0)+e("ba",6,0x48))+mapping
        val sample=byteArrayOf(0x81.toByte(),0,0,0x80.toByte())+
            ByteBuffer.allocate(4).putInt(payload.size).array()+payload
        val body=element("1549a966",e("2ad7b1",0x0f,0x42,0x40))+
            element("1654ae6b",element("ae",track))+element("1f43b675",e("e7",0)+element("a3",sample))
        return header+element("18538067",body)
    }
    @Test fun portableMkvWithStandardDvKeepsNativeSignallingAndMissingConfigRecoversOnlyValidRpu() {
        for(standard in listOf(true,false)) {
            val sink=Sink();val bytes=mkv(standard,rpu());var at=0
            val c=LtvDolbyVisionCompatibility({if(standard)error("native DV must not use recovery") else true})
            val extractor=c.factory(LtvPgsSubtitles.extractors()).createExtractors(Uri.parse("file:///fixture.mkv"),emptyMap()).first()
            extractor.init(object:ExtractorOutput {
                override fun track(id:Int,type:Int)=sink
                override fun endTracks(){}
                override fun seekMap(seekMap:SeekMap){}
            })
            val reader=DataReader { b,o,l -> if(at==bytes.size)-1 else minOf(l,bytes.size-at).also{System.arraycopy(bytes,at,b,o,it);at+=it} }
            val input=DefaultExtractorInput(reader,0,bytes.size.toLong());val pos=PositionHolder()
            try {
                var steps=0;while(sink.samples==0 && steps++<1000)assertNotEquals(Extractor.RESULT_SEEK,extractor.read(input,pos))
                assertEquals(1,sink.samples);val f=sink.formats.single()
                assertEquals(MimeTypes.VIDEO_DOLBY_VISION,f.sampleMimeType)
                if(standard){assertEquals("dvhe.05.06",f.codecs);assertFalse(LtvDolbyVisionCompatibility.recovered(f))}
                else {assertNull(f.codecs);assertTrue(LtvDolbyVisionCompatibility.recovered(f))}
                assertArrayEquals(annex(rpu()),sink.bytes.toByteArray())
            } finally {extractor.release()}
        }
    }
    private fun info(profile: Int, name: String):MediaCodecInfo {
        val caps=CodecCapabilities();caps.profileLevels=arrayOf(CodecProfileLevel().also { it.profile=profile;it.level=1 })
        return MediaCodecInfo.newInstance(name,MimeTypes.VIDEO_DOLBY_VISION,MimeTypes.VIDEO_DOLBY_VISION,caps,false,true,false,false,false)
    }
    @Test fun standardSelectorUnchangedAndRecoveredSelectorUsesProfileCapabilityNotName() {
        val p5=info(CodecProfileLevel.DolbyVisionProfileDvheStn,"arbitrary.vendor.dv")
        val p8=info(CodecProfileLevel.DolbyVisionProfileDvheSt,"arbitrary.other.dv")
        val all=listOf(p8,p5);val c=LtvDolbyVisionCompatibility({true});val selector=c.selector(MediaCodecSelector { _,_,_->all })
        assertSame(all,selector.getDecoderInfos(MimeTypes.VIDEO_DOLBY_VISION,false,false))
        val sink=Sink();val video=c.Video(sink);val b=annex(rpu());video.format(hevc)
        video.sampleData(ParsableByteArray(b),b.size,0);video.sampleMetadata(0,1,b.size,0,null)
        assertEquals(listOf(p5),selector.getDecoderInfos(MimeTypes.VIDEO_DOLBY_VISION,false,false))
        val standard=hevc.buildUpon().setSampleMimeType(MimeTypes.VIDEO_DOLBY_VISION).setCodecs("dvhe.08.06").build()
        video.format(standard);assertSame(all,selector.getDecoderInfos(MimeTypes.VIDEO_DOLBY_VISION,false,false))
    }
    @Test fun realLocalMkvUsesUnmodifiedExtractorAndPublishesDvBeforeFirstVideoSample() {
        val file=File(System.getenv("LTV_LOCAL_MKV") ?: "missing")
        // Local evidence fixture is optional on restored machines; the small RPU fixture above is portable.
        org.junit.Assume.assumeTrue("User local MKV is not part of the application",file.isFile)
        val c=LtvDolbyVisionCompatibility({true});val extractor=c.factory(LtvPgsSubtitles.extractors())
            .createExtractors(Uri.fromFile(file),emptyMap()).first()
        val sink=Sink();val dummy=Sink()
        extractor.init(object:ExtractorOutput {
            override fun track(id:Int,type:Int)=if(type==C.TRACK_TYPE_VIDEO)sink else dummy
            override fun endTracks(){}
            override fun seekMap(seekMap:SeekMap){}
        })
        RandomAccessFile(file,"r").use { raf ->
            val reader=DataReader { buffer,offset,length ->raf.read(buffer,offset,length) }
            var input=DefaultExtractorInput(reader,0,raf.length());val holder=PositionHolder();var steps=0
            try {
                while(sink.samples==0 && steps++<20000) {
                    when(extractor.read(input,holder)) {
                        Extractor.RESULT_SEEK -> {raf.seek(holder.position);input=DefaultExtractorInput(reader,holder.position,raf.length())}
                        Extractor.RESULT_END_OF_INPUT -> break
                    }
                }
                assertEquals(1,sink.samples)
                assertTrue(LtvDolbyVisionCompatibility.recovered(sink.formats.single()))
                assertEquals(MimeTypes.VIDEO_DOLBY_VISION,sink.formats.single().sampleMimeType)
                assertEquals(3840,sink.formats.single().width)
                assertTrue(sink.bytes.size()>1_000_000)
            } finally {extractor.release()}
        }
    }
}
