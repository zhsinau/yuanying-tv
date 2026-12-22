package com.nuvio.tv.ui.screens.player

import android.graphics.SurfaceTexture
import android.media.MediaFormat
import android.view.Surface
import androidx.media3.common.ColorInfo
import androidx.media3.common.Format
import androidx.media3.exoplayer.mediacodec.MediaCodecAdapter
import androidx.media3.exoplayer.mediacodec.MediaCodecInfo
import androidx.media3.exoplayer.mediacodec.MediaCodecSelector
import com.leanbitlab.evidence.NuvioDiagnosticExport
import io.mockk.mockk
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.io.ByteArrayOutputStream
import java.nio.file.Files
import java.util.concurrent.Executor
import java.util.zip.ZipInputStream

@RunWith(RobolectricTestRunner::class)
@Config(sdk=[34])
@androidx.annotation.OptIn(markerClass=[androidx.media3.common.util.UnstableApi::class])
class LtvVideoDiagnosticsTest {
    private val dv = Format.Builder().setSampleMimeType("video/dolby-vision").setCodecs("dvhe.05.06")
        .setColorInfo(ColorInfo.Builder().setColorSpace(6).setColorRange(1).setColorTransfer(6).build()).build()
    private val executor = Executor { it.run() }
    @Test fun formatReportsOnlyObservedProfileAndNeverInventsCompatibility() {
        val row=JSONObject(LtvVideoDiagnostics.formatFields(dv))
        assertEquals(5,row.getInt("dvProfile"));assertEquals(6,row.getInt("dvLevel"))
        assertTrue(row.isNull("compatibilityId"));assertFalse(row.getBoolean("rawDvConfigAvailable"))
        assertEquals("format_codecs",row.getString("dvProfileSource"));assertEquals(6,row.getInt("colorSpace"))
        val ordinary=JSONObject(LtvVideoDiagnostics.formatFields(Format.Builder().setSampleMimeType("video/hevc").build()))
        assertTrue(ordinary.isNull("dvProfile"));assertTrue(ordinary.isNull("colorTransfer"))
    }
    @Test fun labelsAndMalformedSensitiveCodecStringsAreNeverSerialized() {
        val f=dv.buildUpon().setId("private-file").setLabel("private-label").setCodecs("https://private/token=secret").build()
        val row=JSONObject(LtvVideoDiagnostics.formatFields(f)).toString()
        for(s in listOf("private-file","private-label","https://","secret"))assertFalse(row.contains(s))
        assertTrue(JSONObject(row).isNull("codecs"))
    }
    @Test fun selectorPreservesOriginalListIdentityOrderingAndExceptions() {
        val rows=mutableListOf<String>();val probe=LtvVideoDiagnostics("test",executor,{rows.add(it);true})
        val candidates=mutableListOf<MediaCodecInfo>()
        val selected=probe.selector(MediaCodecSelector { _,_,_->candidates }).getDecoderInfos("video/hevc",false,false)
        assertSame(candidates,selected)
        val error=IllegalStateException("original error")
        try { probe.selector(MediaCodecSelector { _,_,_->throw error }).getDecoderInfos("video/hevc",false,false);fail() }
        catch(actual:IllegalStateException){assertSame(error,actual)}
        probe.close();assertTrue(rows.any { it.contains("decoder_candidates") })
    }
    @Test fun adapterGetsIdenticalConfigurationAndReturnsOriginalAdapter() {
        val rows=mutableListOf<String>();val probe=LtvVideoDiagnostics("test",executor,{rows.add(it);true})
        val info=MediaCodecInfo.newInstance("c2.test.hevc.decoder","video/hevc","video/hevc",null,false,true,false,false,false)
        val format=MediaFormat.createVideoFormat("video/hevc",3840,1608)
        val texture=SurfaceTexture(0);val surface=Surface(texture)
        try {
            val config=MediaCodecAdapter.Configuration.createForVideoDecoding(info,format,dv,surface,null)
            probe.selector(MediaCodecSelector { _,_,_->listOf(info) }).getDecoderInfos("video/hevc",false,false)
            val adapter=mockk<MediaCodecAdapter>(relaxed=true);var calls=0
            val observed=probe.adapter(MediaCodecAdapter.Factory { actual->assertSame(config,actual);calls++;adapter }).createAdapter(config)
            assertSame(adapter,observed);assertEquals(1,calls)
            val event=rows.map(::JSONObject).first { it.getString("event")=="codec_input_configuration" }
            assertEquals("video/hevc",event.getJSONObject("codecInput").getString("mime"))
            assertEquals("video/dolby-vision",event.getJSONObject("sourceFormat").getString("sampleMimeType"))
            assertEquals(1,event.getJSONArray("candidateCapabilities").length())
            val error=IllegalStateException("original adapter failure")
            try {probe.adapter(MediaCodecAdapter.Factory {throw error}).createAdapter(config);fail()}
            catch(actual:IllegalStateException){assertSame(error,actual)}
        } finally {probe.close();surface.release();texture.release()}
    }
    @Test fun eventLimitDeadlineAndClosePreventLongRunningDiagnostics() {
        var now=0L;val rows=mutableListOf<String>();val probe=LtvVideoDiagnostics("test",executor,{rows.add(it);true},{now})
        val selector=probe.selector(MediaCodecSelector { _,_,_->emptyList() })
        repeat(100){selector.getDecoderInfos("video/hevc",false,false)}
        now=LtvVideoDiagnostics.WINDOW_MS+1
        selector.getDecoderInfos("video/hevc",false,false)
        probe.close();probe.close();selector.getDecoderInfos("video/hevc",false,false)
        assertEquals(LtvVideoDiagnostics.MAX_EVENTS,rows.size)
        assertTrue(JSONObject(rows.last()).getInt("droppedByLimit")>0)
    }
    @Test fun actualExportKeepsStructuredFormatAndConfigurationFields() {
        val root=Files.createTempDirectory("video-diag").toFile().canonicalFile;val id="0123456789abcdef"
        val file=java.io.File(root,"nuvio-metrics/$id-video.http.jsonl");file.parentFile!!.mkdirs()
        try {
            val probe=LtvVideoDiagnostics(id,executor,{NuvioDiagnosticExport.append(file,it)})
            probe.onVideoInputFormatChanged(mockk(relaxed=true),dv,null);probe.close()
            assertTrue("Diagnostic append must succeed before export",file.isFile && file.length()>0)
            java.io.File(file.parentFile,"different-video.http.jsonl").writeText("{\"privateOtherSession\":true}\n")
            val output=ByteArrayOutputStream();NuvioDiagnosticExport.export(root,output,id)
            val strings=mutableListOf<String>()
            ZipInputStream(output.toByteArray().inputStream()).use { zip->
                while(true){val e=zip.nextEntry?:break;if(e.name.endsWith(".jsonl"))strings.add(zip.readBytes().toString(Charsets.UTF_8))}
            }
            val exported=strings.joinToString("\n")
            assertTrue("DV codec retained in exported JSONL",exported.contains("dvhe.05.06"))
            assertTrue("Missing compatibility remains explicit",exported.contains("compatibilityId"))
            assertTrue("Raw availability remains explicit",exported.contains("rawDvConfigAvailable"))
            assertFalse(exported.contains("https://"));assertFalse(exported.contains("privateOtherSession"))
        } finally {root.deleteRecursively()}
    }
}
