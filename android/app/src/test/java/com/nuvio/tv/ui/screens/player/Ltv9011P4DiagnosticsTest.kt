package com.nuvio.tv.ui.screens.player

import android.app.ActivityManager
import android.content.Context
import android.net.Uri
import android.os.Debug
import android.os.SystemClock
import androidx.media3.common.C
import androidx.media3.common.DataReader
import androidx.media3.common.util.ParsableByteArray
import androidx.media3.exoplayer.source.ProgressiveMediaExtractor
import androidx.media3.extractor.ExtractorOutput
import androidx.media3.extractor.PositionHolder
import androidx.media3.extractor.TrackOutput
import androidx.media3.datasource.DataSource
import io.mockk.*
import org.junit.After
import org.junit.Assert.*
import org.junit.Test
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

class Ltv9011P4DiagnosticsTest {
    @After fun cleanup() = unmockkAll()
    @Test fun nestedReadIsDeductedOnceAndMetadataAndArrayRemainSeparate() {
        val m = LtvTrackTiming()
        m.record(0, 8, 100, 30); m.record(1, 4, 20); m.record(2, 12, 10)
        m.record(0, 0, 15, 5, true)
        val r = m.snapshot(); val reader = r["reader"] as Map<*,*>
        assertEquals(2L, reader["calls"]); assertEquals(8L,reader["bytes"])
        assertEquals(35/1e6, reader["nestedDeliveryWrapperMs"])
        assertEquals(80/1e6, reader["nonReadWallMs"]); assertEquals(1L,reader["failures"])
        assertEquals(4L,(r["array"] as Map<*,*>)["bytes"])
        assertEquals(10/1e6,(r["metadata"] as Map<*,*>)["maxMs"])
    }
    @Test fun cpuIsLowFrequencyAndThreadChangeAndCounterResetRebaseline() {
        var value = 100L; var queries = 0
        val cpu = LtvLoadingCpu { queries++; value }
        cpu.observe(1,0,1,1L shl 40); repeat(1000) { cpu.observe(2,0) }; assertEquals(1,queries)
        assertEquals(1L,cpu.snapshot()["extractorCallsAtBoundary"])
        assertEquals(1L shl 40,cpu.snapshot()["inputPositionAtBoundary"])
        value = 150; cpu.observe(1_000_000_001,1000)
        assertEquals(50/1e6,cpu.snapshot()["cpuMs"])
        val worker = Thread { value=10; cpu.observe(2_000_000_001,2000) }; worker.start(); worker.join()
        assertEquals(2L,cpu.snapshot()["baselineResets"])
        value=5; cpu.observe(3_000_000_001,3000)
        assertEquals(50/1e6,cpu.snapshot()["cpuMs"])
        assertEquals(Thread.currentThread().id,cpu.snapshot()["threadId"])
    }
    @Test fun phaseVersionCannotTurnAZeroedStartIntoBootUptime() {
        assertEquals(0L,LtvPhaseTiming.pendingMs(2,4,"read",0,155_000_000_000_000))
        assertEquals(0L,LtvPhaseTiming.pendingMs(3,3,"read",1,155_000_000_000_000))
        assertEquals(0L,LtvPhaseTiming.pendingMs(4,4,"idle",1,155_000_000_000_000))
        assertEquals(3L,LtvPhaseTiming.pendingMs(2,2,"read",10,3_000_010))
    }
    @Test fun symptomsMustPersistAndStopAndHaveASessionWideThirtyStackCap() {
        val gate=LtvConsumptionStackGate()
        assertFalse(gate.acquire(0,true)); assertFalse(gate.acquire(2000,true))
        assertFalse(gate.acquire(2500,false)); assertFalse(gate.acquire(3000,true))
        assertTrue(gate.acquire(6000,true)); assertFalse(gate.acquire(6500,true))
        for(t in 7L..60L) gate.acquire(t*1000,true)
        assertEquals(30,gate.captures); assertFalse(gate.acquire(100_000,true))
    }
    @Test fun readyFrontierAloneOrNetworkStarvationDoesNotTriggerStacks() {
        fun eligible(ready:Long=5,reader:Long=10,allowed:Boolean=true,rate:Double=20.0,fresh:Boolean=true) =
            LtvConsumptionSymptoms.eligible(1000,allowed,ready,reader,10,rate,83_000_000,true,fresh)
        assertTrue(eligible()); assertFalse(eligible(ready=0)); assertFalse(eligible(reader=11))
        assertFalse(eligible(allowed=false)); assertFalse(eligible(rate=90.0)); assertFalse(eligible(fresh=false))
    }
    @Test fun procFieldsUseBytesAndDistinguishZeroMissingAndMalformed() {
        val r = LtvMemoryFields.parse("MemTotal: 2451272 kB\nMemFree: 0 kB\nSwapTotal: 0 kB\nSwapFree: bad kB\nCached: 9000000000000000000 kB\nBuffers: 8 MB\n")
        assertEquals(2451272L*1024,r["MemTotalBytes"]); assertEquals(0L,r["MemFreeBytes"])
        assertEquals(0L,r["SwapTotalBytes"]); assertNull(r["SwapFreeBytes"])
        assertNull(r["MemAvailableBytes"]); assertNull(r["CachedBytes"]); assertNull(r["BuffersBytes"])
    }
    @Test fun deliveryKeepsOldCountsAndProvidesFullWrapperAndSameThreadTiming() {
        val stats=LtvTransportStats(); val source=mockk<DataSource>(relaxed=true)
        every {source.read(any(),any(),any())} returns 8
        val wrapped=stats.delivered(source); val before=stats.threadDeliveryNanos()
        assertEquals(8,wrapped.read(ByteArray(8),0,8)); assertTrue(stats.threadDeliveryNanos()>before)
        val row=(stats.snapshot()["deliveryReads"] as List<*>).single() as Map<*,*>
        val bytes=row["byteArray"] as Map<*,*>
        assertEquals(1L,bytes["calls"]); assertEquals(8L,bytes["bytes"])
        assertTrue((bytes["wrapperWallMs"] as Double)>=(bytes["wallMs"] as Double))
        var other = -1L; val thread=Thread { other=stats.threadDeliveryNanos() };thread.start();thread.join()
        assertEquals(0L,other)
    }
    @Test fun trackDelegatesPreservePayloadPositionExceptionsAndNestedTiming() {
        val stats=LtvTransportStats();val source=mockk<DataSource>(relaxed=true)
        every {source.read(any(),any(),any())} returns 8
        val input=stats.delivered(source)
        val delegate=mockk<ProgressiveMediaExtractor>(relaxed=true)
        val output=mockk<ExtractorOutput>(relaxed=true);val target=mockk<TrackOutput>(relaxed=true)
        every {output.track(1,C.TRACK_TYPE_VIDEO)} returns target
        var track:TrackOutput?=null
        every {delegate.init(any(),any(),any(),any(),any(),any())} answers { track=arg<ExtractorOutput>(5).track(1,C.TRACK_TYPE_VIDEO) }
        every {target.sampleData(input,8,true,0)} answers { firstArg<DataReader>().read(ByteArray(8),0,8) }
        val array=mockk<ParsableByteArray>(relaxed=true)
        val diagnostic=LtvExtractorDiagnostics(delegate,stats)
        diagnostic.init(input,mockk<Uri>(),emptyMap(),0,100,output)
        assertEquals(8,track!!.sampleData(input,8,true,0));track!!.sampleData(array,4,0)
        track!!.sampleMetadata(100,1,12,0,null)
        val err=java.io.IOException("must propagate"); every {target.sampleData(input,8,true,0)} throws err
        try {track!!.sampleData(input,8,true,0); fail()} catch(e:java.io.IOException) {assertSame(err,e)}
        val tr=(diagnostic.snapshot()["tracks"] as List<*>).single() as Map<*,*>
        val timing=tr["outputTiming"] as Map<*,*>;val reader=timing["reader"] as Map<*,*>
        assertEquals(8L,reader["bytes"]);assertEquals(1L,reader["failures"])
        assertTrue((reader["nestedDeliveryWrapperMs"] as Double)>0)
        assertEquals(4L,(timing["array"] as Map<*,*>)["bytes"])
        assertEquals(1L,tr["samples"]);verify(exactly=1){target.sampleData(array,4,0)}
    }
    @Test fun snapshotDuringReadAndAfterReleaseNeverFabricatesPending() {
        val delegate=mockk<ProgressiveMediaExtractor>(relaxed=true); val entered=CountDownLatch(1);val exit=CountDownLatch(1)
        every {delegate.read(any())} answers { entered.countDown(); assertTrue(exit.await(2,TimeUnit.SECONDS));0 }
        val diagnostic=LtvExtractorDiagnostics(delegate,LtvTransportStats())
        val worker=Thread { diagnostic.read(PositionHolder()) };worker.start()
        try { assertTrue(entered.await(2,TimeUnit.SECONDS)); repeat(100) {
            val pending=diagnostic.snapshot()["pendingMs"] as Long;assertTrue(pending in 0..2000)
        } } finally {exit.countDown();worker.join()}
        assertEquals(0L,diagnostic.snapshot()["pendingMs"]);diagnostic.release()
        assertEquals("released",diagnostic.snapshot()["phase"])
    }
    @Test fun extractorAccountingIncludesOnlyCompletedReadCallsAndNotInitOrOutsideOutput() {
        val stats=LtvTransportStats();val source=mockk<DataSource>(relaxed=true)
        every {source.read(any(),any(),any())} returns 8
        val input=stats.delivered(source);val delegate=mockk<ProgressiveMediaExtractor>(relaxed=true)
        val output=mockk<ExtractorOutput>(relaxed=true);val target=mockk<TrackOutput>(relaxed=true)
        every {output.track(1,C.TRACK_TYPE_VIDEO)} returns target
        var track:TrackOutput?=null
        every {delegate.init(any(),any(),any(),any(),any(),any())} answers {
            track=arg<ExtractorOutput>(5).track(1,C.TRACK_TYPE_VIDEO);input.read(ByteArray(8),0,8)
        }
        every {target.sampleData(input,8,true,0)} answers { input.read(ByteArray(8),0,8) }
        every {delegate.read(any())} answers { track!!.sampleData(input,8,true,0);track!!.sampleMetadata(1,1,8,0,null);0 }
        val diagnostic=LtvExtractorDiagnostics(delegate,stats)
        diagnostic.init(input,mockk<Uri>(),emptyMap(),0,100,output)
        assertEquals(0.0,(diagnostic.snapshot()["readTiming"] as Map<*,*>)["nestedDeliveryWrapperMs"])
        diagnostic.read(PositionHolder());val row=diagnostic.snapshot();val split=row["readTiming"] as Map<*,*>
        val nested=split["nestedDeliveryWrapperMs"] as Double
        val outputTime=split["outputNonReadMs"] as Double
        val residual=split["unattributedWallMs"] as Double
        assertTrue(nested>0);assertTrue(outputTime>0);assertTrue(residual>=0)
        assertEquals(row["readMs"] as Double,nested+outputTime+residual,0.000001)
    }
    @Test fun heavyMemoryProbesRunOnlyAtThirtySecondBoundariesAndFinalClose() {
        val context=mockk<Context>();val am=mockk<ActivityManager>(relaxed=true)
        every {context.applicationContext} returns context;every {context.getSystemService(Context.ACTIVITY_SERVICE)} returns am
        mockkStatic(Debug::class);mockkStatic(SystemClock::class)
        every {Debug.getMemoryInfo(any<Debug.MemoryInfo>())} just Runs
        every {Debug.getNativeHeapAllocatedSize()} returns 100L
        every {Debug.getRuntimeStats()} returns mapOf("art.gc.gc-count" to "2")
        every {SystemClock.elapsedRealtime()} returns 1L
        var now=0L;var procReads=0;val stats=LtvTransportStats()
        val probe=LtvMemoryProbe(context,stats,{now}) {procReads++;"MemAvailable: 1000 kB\nSwapTotal: 0 kB\n"}
        for(t in 0L..29L) {now=t*1000;probe.sample()}
        assertEquals(6,procReads);verify(exactly=1){Debug.getMemoryInfo(any<Debug.MemoryInfo>())}
        now=30_000;probe.sample();verify(exactly=2){Debug.getMemoryInfo(any<Debug.MemoryInfo>())}
        now=31_000;probe.sample(true);verify(exactly=3){Debug.getMemoryInfo(any<Debug.MemoryInfo>())}
        assertEquals(31_000L,stats.processMemorySnapshot["processSampleElapsedMs"])
        assertEquals(31_000L,stats.systemMemorySnapshot["sampleElapsedMs"])
    }
    @Test fun memoryProbeFailureIsStructuredAndNewKeysPassExistingRestrictedExport() {
        val context=mockk<Context>();every {context.applicationContext} returns context
        every {context.getSystemService(any<String>())} throws IllegalStateException("private details")
        val stats=LtvTransportStats();val probe=LtvMemoryProbe(context,stats,{0}) {throw java.io.IOException("private details")}
        probe.sample()
        assertEquals("IOException",stats.systemMemorySnapshot["procExceptionType"])
        assertFalse(stats.systemMemorySnapshot.toString().contains("private details"))
        for(key in listOf("memory","systemMemory","proc","MemAvailableBytes","outputTiming","loadingCpu",
            "nonReadWallMs","wrapperWallMs","processSampleElapsedMs","gcRuntimeStats"))
            assertFalse(com.leanbitlab.evidence.NuvioDiagnosticExport.sensitiveKey(key))
        assertTrue(com.leanbitlab.evidence.NuvioDiagnosticExport.safeName("session-memory.http.jsonl"))
    }
    @Test fun storageAdmissionRequiresSessionRoomAndReserveWithoutDeletingHistory() {
        val limits=com.leanbitlab.evidence.NuvioDiagnosticExport.SESSION_LIMIT
        val reserve=com.leanbitlab.evidence.NuvioDiagnosticExport.FREE_RESERVE
        assertTrue(com.leanbitlab.evidence.NuvioDiagnosticExport.storageReady(limits+reserve,0,limits))
        assertFalse(com.leanbitlab.evidence.NuvioDiagnosticExport.storageReady(limits+reserve-1,0,limits))
        assertFalse(com.leanbitlab.evidence.NuvioDiagnosticExport.storageReady(Long.MAX_VALUE,
            com.leanbitlab.evidence.NuvioDiagnosticExport.DIRECTORY_LIMIT-limits+1,limits))
    }
}