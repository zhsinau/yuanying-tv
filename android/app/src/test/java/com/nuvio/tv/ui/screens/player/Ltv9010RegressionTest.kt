package com.nuvio.tv.ui.screens.player

import org.junit.Assert.*
import org.junit.Test
import org.junit.After
import io.mockk.*
import android.net.Uri
import androidx.media3.common.C
import androidx.media3.common.Format
import androidx.media3.common.ByteBufferDataReader
import androidx.media3.common.DataReader
import androidx.media3.exoplayer.source.ProgressiveMediaExtractor
import androidx.media3.extractor.ExtractorOutput
import androidx.media3.extractor.TrackOutput
import androidx.media3.extractor.PositionHolder
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

class Ltv9010RegressionTest {
    @After fun cleanup() { unmockkAll() }
    @Test fun windowUsesCallerPositionAndCopiesOnlyTheValidatedExtent() {
        val w = LtvCompletedReadWindow(); val token = Any(); val out = ByteArray(10)
        val at = (1L shl 34)+5; var fills = 0
        try {
            val fill: (ByteArray, Int) -> Boolean = { bytes, n -> fills++; repeat(n) { bytes[it]=(it%127).toByte() }; true }
            assertEquals(1,w.read(out,2,1,at,1,token,100,fill));assertEquals(1,fills)
            assertEquals(1,w.readCached(out,0,1,at+1,1,token,99));assertEquals(1,fills)
            assertEquals(4,w.read(out,1,4,at+1,1,token,99,fill));assertEquals(1,fills)
            assertEquals(1,out[1].toInt());assertEquals(4,out[4].toInt())
            assertEquals(at,w.snapshot()["start"]);assertEquals(at+100,w.snapshot()["endExclusive"])
            assertEquals(1,w.read(out,0,5,at+99,1,token,1,fill))
            w.invalidate() // ByteBuffer/big reads use the unchanged real position in the production source.
            assertEquals(1,w.read(out,0,1,at+50,1,token,50,fill));assertEquals(2,fills)
            assertEquals(1,w.read(out,0,1,at+50,2,token,50,fill));assertEquals(3,fills)
            assertEquals(1,w.read(out,0,1,at+50,2,Any(),50,fill));assertEquals(4,fills)
            assertEquals(0,w.read(out,0,1,at+50,2,token,0,fill))
        } finally { w.close() }
    }
    @Test fun closedOrFailedWindowsNeverServeStaleDataAndReopenCanFillAgain() {
        val w=LtvCompletedReadWindow();val b=ByteArray(1);val token=Any()
        assertEquals(0,w.read(b,0,1,0,1,token,8){_,_->false})
        w.close();assertEquals(0,w.read(b,0,1,0,1,token,8){_,_->error("closed")})
        w.reset();assertEquals(1,w.read(b,0,1,0,2,token,1){bytes,_->bytes[0]=42;true})
        assertEquals(42,b[0].toInt());w.close();w.close()
    }
    @Test fun concurrentCloseDuringFillDoesNotPublishOrLeakAWindow() {
        val w=LtvCompletedReadWindow();val entered=CountDownLatch(1);val resume=CountDownLatch(1)
        val pool=Executors.newSingleThreadExecutor()
        try {
            val f=pool.submit<Int> { w.read(ByteArray(1),0,1,0,1,Any(),8) { _,_->
                entered.countDown();assertTrue(resume.await(2,TimeUnit.SECONDS));true } }
            assertTrue(entered.await(2,TimeUnit.SECONDS));w.close();resume.countDown()
            assertEquals(0,f.get(2,TimeUnit.SECONDS).toInt());assertEquals(0,w.snapshot()["capacityBytes"])
            assertNull(w.javaClass.getDeclaredField("owner").apply {isAccessible=true}.get(w))
        } finally { resume.countDown();w.close();pool.shutdownNow() }
    }
    @Test fun windowCapacityIsBoundedAndLargeReadsDoNotFill() {
        val ws=(0..16).map { LtvCompletedReadWindow() };val token=Any()
        try {
            ws.take(16).forEach { assertEquals(1,it.read(ByteArray(1),0,1,0,1,token,1){b,_->b[0]=1;true}) }
            assertEquals(0,ws.last().read(ByteArray(1),0,1,0,1,token,1){_,_->error("budget exhausted")})
            ws.first().close();assertEquals(1,ws.last().read(ByteArray(1),0,1,0,1,token,1){b,_->b[0]=1;true})
            assertEquals(0,ws.last().read(ByteArray(1),0,65536,0,1,token,1){_,_->error("large read")})
        } finally { ws.forEach {it.close()} }
    }
    @Test fun activeHttpStillMeasuresWhileExoRestsButPressureAndMissingExecutionDoNot() {
        val rows=(0..8).map { AutoSpeedupPolicy.Sample(it*1000L,2000,false,0,it*1_000_000L,
            bodyReaders=10,executingRequests=12,bufferFull=true,admissionLimited=true) }
        assertEquals(1_000_000L,AutoSpeedupPolicy.executedWindowRate(rows,0,8000,12))
        assertEquals(0L,AutoSpeedupPolicy.executedWindowRate(rows.map {it.copy(executingRequests=8)},0,8000,12))
        assertEquals(0L,AutoSpeedupPolicy.executedWindowRate(rows.map {it.copy(memoryShort=true)},0,8000,12))
    }
    private fun sample(p: AutoSpeedupPolicy,t:Long,fast:Boolean,allowed:Boolean=true) = AutoSpeedupPolicy.Sample(
        t*1000,2000,true,0,t*5_000_000L,fileBitrate=83_000_000,memoryHealthy=true,
        bodyReaders=p.downloads,executingRequests=p.downloads,readyAtMs=0,
        canAddUsefulTask=if(fast) allowed else null,supplyReason="frontier_completed",frontChunk=t)
    @Test fun earlyUsefulWorkGetsShorterComparableTrialsWithoutJumpingToTheCeiling() {
        val fast=AutoSpeedupPolicy(24,2L*1024*1024,false);val old=AutoSpeedupPolicy(24,2L*1024*1024,false)
        fast.preset(12);old.preset(12)
        var firstFast=0L;var firstOld=0L
        for(t in 0L..55L) {
            val before=fast.downloads;fast.onSample(sample(fast,t,true))
            assertTrue(fast.downloads<=before+1)
            old.onSample(sample(old,t,false))
            if(fast.downloads>=14 && firstFast==0L)firstFast=t
            if(old.downloads>=14 && firstOld==0L)firstOld=t
        }
        assertTrue(firstFast>0 && firstOld>firstFast)
        assertTrue(fast.downloads<24)
    }
    @Test fun fullFrontierAndExoOrPressureCannotPromoteEvenWithGoodHttp() {
        for(reason in listOf("frontier_completed","range_budget","exo_load_control","device_pressure")) {
            val p=AutoSpeedupPolicy(24,2L*1024*1024,false);p.preset(12)
            for(t in 0L..100L)p.onSample(sample(p,t,true,false).copy(supplyReason=reason))
            assertTrue(reason,p.downloads<=12)
        }
        val p=AutoSpeedupPolicy(24,2L*1024*1024,false);p.preset(12)
        for(t in 0L..30L)p.onSample(sample(p,t,true).copy(memoryShort=true))
        assertTrue(p.downloads<12)
    }
    @Test fun aSlowRequiredChunkOrReadyCacheStopsTheEarlyLadder() {
        for(ready in listOf(0,40)) {
            val p=AutoSpeedupPolicy(24,2L*1024*1024,false);p.preset(12)
            for(t in 0L..60L)p.onSample(sample(p,t,true).copy(frontChunk=10,completedChunks=60,
                contiguousCompletedChunks=ready,waitingForRequired=ready==0))
            assertTrue(p.downloads<=12)
            assertTrue(p.diagnosticLimit!!.contains(if(ready==0) "required_range_wait" else "consumer_slow"))
        }
    }
    @Test fun deliveryCountersDistinguishBothApisAndCountFailuresWithoutInventingBytes() {
        val m=LtvDeliveryReadMetrics();m.record(false,1,1,100);m.record(true,65536,4096,200);m.record(false,8,-1,50)
        val row=m.snapshot();val array=row["byteArray"] as Map<*,*>;val direct=row["byteBuffer"] as Map<*,*>
        assertEquals(2L,array["calls"]);assertEquals(1L,array["bytes"]);assertEquals(1L,array["nonPositive"])
        assertEquals(4096L,direct["bytes"]);assertEquals(true,row["consistent"])
    }
    @Test fun extractorDelegationKeepsReaderAndTrackOutputsAndRecordsOnlyMetadata() {
        val delegate=mockk<ProgressiveMediaExtractor>(relaxed=true)
        val output=mockk<ExtractorOutput>(relaxed=true);val target=mockk<TrackOutput>(relaxed=true)
        val input=mockk<DataReader>(moreInterfaces=arrayOf(ByteBufferDataReader::class))
        every {(input as ByteBufferDataReader).supportsByteBufferRead()} returns true
        every {delegate.currentInputPosition} returnsMany listOf(1L shl 34,(1L shl 34)+10)
        every {delegate.read(any())} returns 0
        every {output.track(7,C.TRACK_TYPE_VIDEO)} returns target
        val format=Format.Builder().setId("7").setSampleMimeType("video/hevc").build()
        val stats=LtvTransportStats();stats.selectedFormats=setOf(LtvExtractorDiagnostics.key(format))
        val diagnostic=LtvExtractorDiagnostics(delegate,stats)
        var wrapped:TrackOutput?=null
        every {delegate.init(any(),any(),any(),any(),any(),any())} answers {
            assertSame(input,firstArg<DataReader>())
            assertTrue((firstArg<DataReader>() as ByteBufferDataReader).supportsByteBufferRead())
            wrapped=arg<ExtractorOutput>(5).track(7,C.TRACK_TYPE_VIDEO)
        }
        diagnostic.init(input,mockk<Uri>(),emptyMap(),1L shl 34,Long.MAX_VALUE,output)
        wrapped!!.format(format)
        every {target.sampleData(input,8,true,0)} returns 8
        assertEquals(8,wrapped!!.sampleData(input,8,true,0))
        wrapped!!.sampleMetadata(123_000,1,8,0,null)
        assertEquals(0,diagnostic.read(PositionHolder()))
        diagnostic.seek(1L shl 35,100_000)
        verify(exactly=1) {target.sampleData(input,8,true,0)}
        verify(exactly=1) {target.sampleMetadata(123_000,1,8,0,null)}
        verify(exactly=1) {delegate.seek(1L shl 35,100_000)}
        val snapshot=diagnostic.snapshot();assertEquals((1L shl 34)+10,snapshot["inputAfter"])
        val track=(snapshot["tracks"] as List<*>).single() as Map<*,*>
        assertEquals(true,track["selected"]);assertEquals(1L,track["samples"]);assertEquals(123_000L,track["lastTimeUs"])
        diagnostic.release();verify(exactly=1) {delegate.release()}
    }
    @Test fun diagnosticStagesAndTaskRoutesKeepOnlySafeIdentifiers() {
        val stats=LtvTransportStats();stats.stage("source_ready");stats.stage("configured");stats.stage("prepare")
        stats.stage("prepare");stats.stage("ready");stats.stage("first_frame")
        val call=mockk<okhttp3.Call>(relaxed=true);val listener=stats.create(call)
        stats.beginRangeTask(42,496);listener.callStart(call);stats.endRangeTask()
        val address=java.net.InetSocketAddress("192.0.2.1",443)
        listener.connectStart(call,address,java.net.Proxy.NO_PROXY)
        listener.connectFailed(call,address,java.net.Proxy.NO_PROXY,null,java.io.IOException("secret URL must never escape"))
        val snapshot=stats.snapshot();val events=snapshot["recentEvents"] as List<*>
        val failure=events.map { it as Map<*,*> }.last {it["event"]=="http_stage"}
        assertEquals(42L,failure["task"]);assertEquals(496L,failure["chunk"])
        assertEquals("IOException",failure["exceptionType"]);assertEquals("192.0.2.1",failure["address"])
        assertFalse(snapshot.toString().contains("secret URL"))
        assertEquals(5,(snapshot["playbackStages"] as Map<*,*>).size)
        for(key in listOf("playbackStages","source_ready","configured","prepare","ready","first_frame",
            "deliveryReads","rangeReader","smallReadWindow","extractors","inputBefore","inputAfter","lastTimeUs","address"))
            assertFalse("export must retain $key",com.leanbitlab.evidence.NuvioDiagnosticExport.sensitiveKey(key))
    }
    @Test fun extractorFailureAndPositionDiagnosticsCannotReplaceTheOriginalException() {
        val delegate=mockk<ProgressiveMediaExtractor>(relaxed=true);val stats=LtvTransportStats()
        val error=java.io.IOException("controlled")
        every {delegate.currentInputPosition} throws IllegalStateException("diagnostic position unavailable")
        every {delegate.read(any())} throws error
        val wrapped=LtvExtractorDiagnostics(delegate,stats)
        try {wrapped.read(PositionHolder());fail("must propagate")} catch(actual:java.io.IOException) {assertSame(error,actual)}
        assertEquals("idle",wrapped.snapshot()["phase"])
        assertTrue(stats.snapshot()["recentEvents"].toString().contains("IOException"))
    }
}
