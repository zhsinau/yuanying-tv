package com.nuvio.tv.ui.screens.player

import android.net.Uri
import android.os.SystemClock
import android.util.Log
import androidx.media3.common.C
import androidx.media3.common.NuvioEngineConfig
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.okhttp.OkHttpDataSource
import androidx.media3.exoplayer.upstream.Allocation
import io.mockk.*
import org.junit.*
import org.junit.Assert.*
import java.io.IOException
import java.net.SocketTimeoutException
import java.nio.ByteBuffer
import java.util.concurrent.*
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong

/** Controlled production DataSource workers, retained sessions, futures and pooled buffers. No account/device. */
class LtvChunkRecoveryTest {
    private val chunk=128L*1024
    private var total=chunk*8
    private val clock=AtomicLong(1)
    private val allocated=AtomicInteger()
    private val freed=AtomicInteger()
    private val live=ConcurrentHashMap.newKeySet<Allocation>()
    private lateinit var oldAllocate:(Int)->Allocation?
    private lateinit var oldFree:(Allocation)->Unit
    private val readers=Executors.newCachedThreadPool()
    private val sources=CopyOnWriteArrayList<ParallelRangeDataSource>()
    private val holds=CopyOnWriteArrayList<CountDownLatch>()
    private val opened=CopyOnWriteArrayList<Long>()
    private val attempts=AtomicInteger()
    private val entered=CountDownLatch(1)
    private val resume=CountDownLatch(1)
    private val stats=LtvTransportStats()
    private var mode="normal"
    private lateinit var uri:Uri
    private lateinit var factory:OkHttpDataSource.Factory

    @Before fun setup() {
        mockkStatic(SystemClock::class, Log::class)
        every {SystemClock.elapsedRealtime()} answers {clock.get()}
        every {SystemClock.uptimeMillis()} answers {clock.get()}
        every {Log.d(any(),any())} returns 0
        every {Log.i(any(),any())} returns 0
        every {Log.w(any(),any<String>())} returns 0
        NuvioEngineConfig.set(NuvioEngineConfig.stockMode())
        oldAllocate=ParallelRangeDataSource.allocateChunk;oldFree=ParallelRangeDataSource.freeChunk
        ParallelRangeDataSource.allocateChunk={ size -> Allocation(ByteBuffer.allocate(size),0).also {allocated.incrementAndGet();live.add(it)} }
        ParallelRangeDataSource.freeChunk={ memory -> assertTrue("free once",live.remove(memory));freed.incrementAndGet() }
        uri=uri("one")
        factory=mockk()
        every {factory.createDataSource()} answers {
            val ds=mockk<OkHttpDataSource>(relaxed=true)
            var spec:DataSpec?=null;var cursor=0L;var end=0L;var closed=false;var localReads=0
            every {ds.open(any())} answers {
                spec=firstArg();cursor=spec!!.position;end=minOf(total,cursor+spec!!.length.takeIf {it>=0}.let {it ?: (total-cursor)})
                closed=false;localReads=0
                if(cursor>=chunk) {opened.add(cursor);attempts.incrementAndGet()}
                end-cursor
            }
            every {ds.uri} answers {spec?.uri ?: uri}
            every {ds.responseCode} returns 206
            every {ds.responseHeaders} answers {mapOf("Content-Range" to listOf("bytes ${spec!!.position}-${end-1}/$total"))}
            every {ds.read(any<ByteArray>(),any(),any())} answers {
                if(closed) throw IOException("controlled closed")
                if(cursor>=end) C.RESULT_END_OF_INPUT else {
                    val worker=spec!!.position>=chunk
                    if(worker) {
                        localReads++
                        if(mode=="slow") clock.addAndGet(3000)
                        if(mode=="timeout" && attempts.get()==1 && localReads==2) throw SocketTimeoutException("controlled idle")
                        if(mode=="alwaysTimeout") throw SocketTimeoutException("controlled idle")
                        if((mode=="holdAll" && localReads==1) || (mode=="hold" && localReads==2) || (mode=="late" && localReads==1) ||
                            (mode=="holdFirst" && spec!!.position==chunk && localReads==2)) {
                            entered.countDown()
                            if(!resume.await(5,TimeUnit.SECONDS)) throw IOException("test hold expired")
                        }
                    }
                    if(closed) throw IOException("controlled closed")
                    val count=minOf(thirdArg<Int>().toLong(),end-cursor,1024).toInt()
                    val bytes=firstArg<ByteArray>();val offset=secondArg<Int>()
                    val salt=if(spec!!.uri.toString().endsWith("two")) 17 else 0
                    for(i in 0 until count) bytes[offset+i]=((cursor+i+salt)%127).toByte()
                    cursor+=count;count
                }
            }
            every {ds.close()} answers {closed=true; if(entered.count==0L) resume.countDown();Unit}
            ds
        }
    }

    private fun uri(label:String):Uri {
        val result=mockk<Uri>(relaxed=true)
        every {result.toString()} returns "https://example.invalid/$label"
        every {result.host} returns "example.invalid"
        every {result.path} returns "/$label"
        every {result.getQueryParameter(any())} returns null
        return result
    }
    private fun source(requestUri:Uri=uri)=ParallelRangeDataSource(factory,parallelConnections=1,chunkSize=chunk,
        useNativeMemory=false,shouldAllowBackgroundPrefetch={false},allowContinuationReopen=false,diagnostics=stats)
        .also {sources.add(it);it.open(DataSpec.Builder().setUri(requestUri).build())}
    private fun warm():ParallelRangeDataSource {
        val ds=source();ds.close();ds.open(DataSpec.Builder().setUri(uri).setPosition(chunk).build());return ds
    }
    private fun read(ds:ParallelRangeDataSource,direct:Boolean=false):Int = if(direct) {
        val b=ByteBuffer.allocateDirect(1);val n=ds.read(b,1);if(n>0) assertEquals((chunk%127).toInt(),b.get(0).toInt());n
    } else {val b=ByteArray(1);val n=ds.read(b,0,1);if(n>0) assertEquals((chunk%127).toInt(),b[0].toInt());n}
    private fun future(ds:ParallelRangeDataSource):CompletableFuture<*> {
        val session=ds.javaClass.getDeclaredField("session").apply{isAccessible=true}.get(ds)
        @Suppress("UNCHECKED_CAST") val futures=session.javaClass.getDeclaredField("futures").apply{isAccessible=true}.get(session) as Map<Long,CompletableFuture<*>>
        return futures[1]!!
    }
    private fun waitPrefixWait() {
        val end=System.nanoTime()+TimeUnit.SECONDS.toNanos(1)
        while(stats.prefixWaits.get()==0L && System.nanoTime()<end) Thread.yield()
        assertTrue(stats.prefixWaits.get()>0)
    }

    private fun until(condition:()->Boolean) {
        val end=System.nanoTime()+TimeUnit.SECONDS.toNanos(3)
        while(!condition() && System.nanoTime()<end) Thread.yield()
        assertTrue("bounded worker progress",condition())
    }
    private fun pipelineSource(budget:AtomicLong=AtomicLong(4*chunk), horizon:Int=6,
        allow:()->Boolean={true}, reserved:(Long)->Unit={}, pressure:()->Boolean={true}):ParallelRangeDataSource {
        return ParallelRangeDataSource(factory,parallelConnections=2,chunkSize=chunk,useNativeMemory=false,
            prefetchDepthChunks=6,shouldAllowBackgroundPrefetch=allow,allowContinuationReopen=false,diagnostics=stats,
            pipeline=LtvPipelineConfig(total,{2},{horizon},{budget.get()},reserved,pressure))
            .also {sources.add(it);it.open(DataSpec.Builder().setUri(uri).setPosition(chunk).build())}
    }
    @Test fun twentyFourConfiguredRequestsActuallyRunAndRemainBudgeted() {
        total=chunk*100;mode="holdAll"
        val charged=AtomicLong()
        val ds=ParallelRangeDataSource(factory,parallelConnections=24,chunkSize=chunk,useNativeMemory=false,
            prefetchDepthChunks=100,shouldAllowBackgroundPrefetch={true},allowContinuationReopen=false,diagnostics=stats,
            pipeline=LtvPipelineConfig(total,{24},{97},{100*chunk},{charged.set(it)}))
        sources.add(ds);ds.open(DataSpec.Builder().setUri(uri).setPosition(chunk).build())
        val waiting=readers.submit<Int>{read(ds)}
        until {opened.distinct().size==24}
        assertEquals(24,stats.pipelineSnapshot["running"])
        assertEquals(24*chunk,charged.get())
        assertTrue(charged.get()<=100*chunk)
        resume.countDown();assertEquals(1,waiting.get(3,TimeUnit.SECONDS))
    }
    @Test fun criticalConnectionYieldDefersOnlyNewDistantWorkAndCompletionResumesSupply() {
        total=chunk*100;mode="holdAll"
        val ticket=okhttp3.RangeConnectionGate.Ticket(stats.connectionGate,999,1)
        stats.connectionGate.require(ticket)
        val ds=ParallelRangeDataSource(factory,parallelConnections=6,chunkSize=chunk,useNativeMemory=false,
            prefetchDepthChunks=12,shouldAllowBackgroundPrefetch={true},allowContinuationReopen=false,diagnostics=stats,
            pipeline=LtvPipelineConfig(total,{6},{12},{12*chunk}))
        sources.add(ds);ds.open(DataSpec.Builder().setUri(uri).setPosition(chunk).build())
        val waiting=readers.submit<Int>{read(ds)}
        until {opened.distinct().size==2}
        assertFalse(future(ds).isCancelled)
        assertEquals(setOf(chunk,2*chunk),opened.toSet())
        stats.connectionGate.clear(ticket.task)
        resume.countDown();assertEquals(1,waiting.get(3,TimeUnit.SECONDS))
        until {opened.distinct().size>2}
        assertFalse(future(ds).isCancelled)
    }
    @Test fun completedWindowMixesSmallArrayAndDirectReadsWithoutChangingReservationsOrPosition() {
        val ds=pipelineSource(AtomicLong(4*chunk),pressure={false})
        assertEquals(1,read(ds));until {(stats.pipelineSnapshot["completed"] as? Int)==4}
        val charged=stats.pipelineSnapshot["reservedBytes"]
        val b=ByteArray(3);assertEquals(3,ds.read(b,0,3))
        for(i in b.indices)assertEquals(((chunk+1+i)%127).toByte(),b[i])
        val reader=stats.rangeReaderSnapshot();assertEquals(chunk+4,reader["position"])
        assertEquals(charged,stats.pipelineSnapshot["reservedBytes"])
        val w=reader["smallReadWindow"] as Map<*,*>;assertEquals(1L,w["fills"])
        val direct=ByteBuffer.allocateDirect(7);assertEquals(7,ds.read(direct,7))
        for(i in 0..6)assertEquals(((chunk+4+i)%127).toByte(),direct.get(i))
        assertEquals(3,ds.read(b,0,3));for(i in b.indices)assertEquals(((chunk+11+i)%127).toByte(),b[i])
        assertEquals(chunk+14,stats.rangeReaderSnapshot()["position"])
        ds.close();assertEquals(C.RESULT_END_OF_INPUT,ds.read(b,0,1))
        ds.open(DataSpec.Builder().setUri(uri).setPosition(2*chunk).build())
        assertEquals(3,ds.read(b,0,3));for(i in b.indices)assertEquals(((2*chunk+i)%127).toByte(),b[i])
    }
    @Test fun windowCannotCopyBeyondTheDataspecOrReturnDataAfterEof() {
        val ds=pipelineSource(AtomicLong(4*chunk),pressure={false})
        assertEquals(1,read(ds));until {(stats.pipelineSnapshot["completed"] as? Int)==4}
        ds.close();ds.open(DataSpec.Builder().setUri(uri).setPosition(2*chunk+17).setLength(5).build())
        val b=ByteArray(8);assertEquals(5,ds.read(b,0,8))
        for(i in 0..4)assertEquals(((2*chunk+17+i)%127).toByte(),b[i])
        assertEquals(C.RESULT_END_OF_INPUT,ds.read(b,0,1));assertEquals(0,ds.read(b,0,0))
        val row=stats.rangeReaderSnapshot();assertEquals(2*chunk+22,row["position"])
        assertEquals(2*chunk+22,(row["smallReadWindow"] as Map<*,*>)["endExclusive"])
    }
    @Test fun completedChunksRefillBehindSlowFrontWithoutAnotherPlayerRead() {
        mode="holdFirst";val ds=pipelineSource()
        assertEquals(1,read(ds));assertTrue(entered.await(1,TimeUnit.SECONDS))
        until {opened.contains(4*chunk)}
        until {(stats.pipelineSnapshot["reservedBytes"] as? Long)==4*chunk}
        assertFalse("finite byte budget",opened.contains(5*chunk))
        assertEquals("memory",stats.pipelineSnapshot["limit"])
        assertTrue((stats.pipelineSnapshot["running"] as Int)<=2)
    }
    @Test fun refillExceedsOldPolicyLentAndChargesReservationBeforeOpeningRequest() {
        val charged=AtomicLong()
        val ds=pipelineSource(AtomicLong(5*chunk),reserved={bytes->charged.set(bytes)})
        assertEquals(1,read(ds))
        until {(stats.pipelineSnapshot["completed"] as? Int)==5}
        assertTrue("two downloads used to hard-cap all cache at three pieces",opened.contains(5*chunk))
        assertEquals(5*chunk,charged.get())
        assertFalse(opened.contains(6*chunk))
    }
    @Test fun realPressureStopsBackgroundRefillAndRecoveryIsBounded() {
        val allow=java.util.concurrent.atomic.AtomicBoolean(false)
        val ds=pipelineSource(AtomicLong(5*chunk),allow={allow.get()})
        assertEquals(1,read(ds))
        until {(stats.pipelineSnapshot["completed"] as? Int)==1}
        assertEquals(setOf(chunk),opened.toSet())
        allow.set(true);ParallelRangeDataSource.refillRetainedPipeline()
        until {(stats.pipelineSnapshot["completed"] as? Int)==5}
        allow.set(false);ParallelRangeDataSource.refillRetainedPipeline()
        until {(stats.pipelineSnapshot["reservedBytes"] as? Long)==chunk}
        assertEquals(0,stats.pipelineSnapshot["running"])
    }
    @Test fun pausedReaderFillsOnlyFiniteHorizon() {
        val ds=pipelineSource(AtomicLong(6*chunk),horizon=3)
        assertEquals(1,read(ds))
        until {(stats.pipelineSnapshot["completed"] as? Int)==3}
        assertEquals(setOf(chunk,2*chunk,3*chunk),opened.toSet())
        assertEquals(0,stats.pipelineSnapshot["running"])
        assertTrue((stats.pipelineSnapshot["reservedBytes"] as Long)<=6*chunk)
    }
    @Test fun increasedBudgetResumesPausedPipelineAndSmallerBudgetReclaimsCache() {
        val budget=AtomicLong(2*chunk);val ds=pipelineSource(budget)
        assertEquals(1,read(ds));until {(stats.pipelineSnapshot["completed"] as? Int)==2}
        budget.set(4*chunk);ParallelRangeDataSource.refillRetainedPipeline()
        until {(stats.pipelineSnapshot["completed"] as? Int)==4}
        budget.set(chunk);ParallelRangeDataSource.refillRetainedPipeline()
        until {(stats.pipelineSnapshot["reservedBytes"] as? Long)==chunk}
        assertEquals(1,stats.pipelineSnapshot["completed"])
    }
    @Test fun seekCancelsOldPipelineAndReusesStillRelevantChunk() {
        // Worker 4 may start before worker 3; establish the target request before counting reuse.
        mode="holdFirst";val ds=pipelineSource();assertEquals(1,read(ds));until {opened.contains(3*chunk) && opened.contains(4*chunk)}
        val previous=opened.count {it==3*chunk}
        ds.close();ds.open(DataSpec.Builder().setUri(uri).setPosition(3*chunk).build())
        val b=ByteArray(1);assertEquals(1,ds.read(b,0,1));assertEquals(((3*chunk)%127).toByte(),b[0])
        assertEquals(previous,opened.count {it==3*chunk})
        until {!stats.pipelineSnapshot.isEmpty() && (stats.pipelineSnapshot["frontChunk"] as? Long)==3L}
    }
    @Test fun closedPipelineDoesNotRefillAndReleasesAllReservations() {
        mode="holdFirst";val ds=pipelineSource();assertEquals(1,read(ds));until {opened.contains(4*chunk)}
        ds.close();ParallelRangeDataSource.releaseRetainedSession()
        until {live.isEmpty() && allocated.get()==freed.get()}
        assertFalse(opened.contains(5*chunk))
    }
    @Test fun onePieceBudgetStillServesFollowingDemandAfterCacheTrim() {
        val budget=AtomicLong(4*chunk);val ds=pipelineSource(budget)
        val bytes=ByteArray(chunk.toInt());var at=0
        while(at<bytes.size) {val n=ds.read(bytes,at,bytes.size-at);assertTrue(n>0);at+=n}
        budget.set(chunk);ParallelRangeDataSource.refillRetainedPipeline()
        val b=ByteArray(1);assertEquals(1,ds.read(b,0,1))
        assertEquals(((2*chunk)%127).toByte(),b[0])
        until {(stats.pipelineSnapshot["reservedBytes"] as? Long)==chunk}
    }
    @Test fun ordinaryBudgetSwingPreservesCompletedNearChunksWithoutRedownload() {
        val budget=AtomicLong(4*chunk)
        val ds=pipelineSource(budget, pressure={false})
        assertEquals(1,read(ds))
        until {(stats.pipelineSnapshot["completed"] as? Int)==4}
        val starts=opened.toList()
        budget.set(chunk);ParallelRangeDataSource.refillRetainedPipeline()
        until {(stats.pipelineSnapshot["budgetBytes"] as? Long)==chunk}
        assertEquals(4*chunk,stats.pipelineSnapshot["reservedBytes"])
        budget.set(4*chunk);ParallelRangeDataSource.refillRetainedPipeline()
        until {(stats.pipelineSnapshot["budgetBytes"] as? Long)==4*chunk}
        assertEquals(starts,opened.toList())
        val bytes=ByteArray(chunk.toInt()); var at=0
        while(at<bytes.size) {val n=ds.read(bytes,at,bytes.size-at); assertTrue(n>0);at+=n}
        assertEquals(1,opened.count {it==2*chunk})
    }
    @Test fun realPressureStillReclaimsWhenOrdinaryBudgetRetirementIsDisabled() {
        val budget=AtomicLong(4*chunk)
        val pressure=java.util.concurrent.atomic.AtomicBoolean(false)
        val ds=pipelineSource(budget,pressure={pressure.get()})
        assertEquals(1,read(ds));until {(stats.pipelineSnapshot["completed"] as? Int)==4}
        pressure.set(true);budget.set(chunk);ParallelRangeDataSource.refillRetainedPipeline()
        until {(stats.pipelineSnapshot["reservedBytes"] as? Long)==chunk}
    }
    @After fun teardown() {
        resume.countDown();holds.forEach{it.countDown()};sources.forEach{it.close()}
        ParallelRangeDataSource.releaseRetainedSession()
        readers.shutdownNow();readers.awaitTermination(2,TimeUnit.SECONDS)
        val limit=System.nanoTime()+TimeUnit.SECONDS.toNanos(2)
        // The worker removes the live entry before incrementing freed; await both observations.
        while((live.isNotEmpty() || freed.get()!=allocated.get()) && System.nanoTime()<limit) Thread.yield()
        try {assertEquals("all buffers released",allocated.get(),freed.get());assertTrue(live.isEmpty())}
        finally {ParallelRangeDataSource.allocateChunk=oldAllocate;ParallelRangeDataSource.freeChunk=oldFree;unmockkAll()}
    }
    @Test fun slowButProgressingNeverRestartsAndAllBytesMatch() {
        mode="slow";val ds=warm();val out=ByteArray(chunk.toInt());var at=0
        while(at<out.size) {val n=ds.read(out,at,out.size-at);assertTrue(n>0);at+=n}
        assertEquals(1,attempts.get());assertEquals(0L,stats.recoveries.get())
        for(i in out.indices) assertEquals(((chunk+i)%127).toByte(),out[i])
    }
    @Test fun timeoutResumesExactlyAfterPublishedPrefix() {
        mode="timeout";val ds=warm();val bytes=ByteArray(chunk.toInt());var at=0
        while(at<bytes.size) {val n=ds.read(bytes,at,bytes.size-at);assertTrue(n>0);at+=n}
        assertEquals(listOf(chunk,chunk+1024),opened.toList());assertEquals(1L,stats.recoveries.get())
        for(i in bytes.indices) assertEquals(((chunk+i)%127).toByte(),bytes[i])
    }
    @Test fun recoveryWithoutBenefitStopsAfterThreeRetries() {
        mode="alwaysTimeout";val ds=warm()
        val result=readers.submit<Int>{read(ds)}
        try {result.get(2,TimeUnit.SECONDS);fail("expected bounded failure")}
        catch(e:ExecutionException){assertTrue(e.cause is IOException)}
        assertEquals(4,attempts.get());assertEquals(3L,stats.recoveries.get())
    }
    @Test fun byteArrayGetsPrefixBeforeChunkCompletes() {
        mode="hold";val ds=warm();val result=readers.submit<Int>{read(ds)}
        assertTrue(entered.await(1,TimeUnit.SECONDS));assertEquals(1,result.get(1,TimeUnit.SECONDS));assertFalse(future(ds).isDone)
    }
    @Test fun byteBufferGetsPrefixBeforeChunkCompletes() {
        mode="hold";val ds=warm();val result=readers.submit<Int>{read(ds,true)}
        assertTrue(entered.await(1,TimeUnit.SECONDS));assertEquals(1,result.get(1,TimeUnit.SECONDS));assertFalse(future(ds).isDone)
    }
    @Test fun latePrefixDoesNotFallBackToWholeChunkWait() {
        mode="late";val ds=warm();val result=readers.submit<Int>{read(ds)}
        assertTrue(entered.await(1,TimeUnit.SECONDS));waitPrefixWait();clock.addAndGet(20_000)
        resume.countDown();assertEquals(1,result.get(1,TimeUnit.SECONDS))
    }
    @Test fun seekReopenRetainsDownloadingChunk() {
        mode="hold";val ds=warm();assertEquals(1,read(ds));assertTrue(entered.await(1,TimeUnit.SECONDS))
        ds.close();ds.open(DataSpec.Builder().setUri(uri).setPosition(chunk+512).build())
        val b=ByteArray(1);assertEquals(1,ds.read(b,0,1));assertEquals(((chunk+512)%127).toByte(),b[0])
        assertEquals(1,attempts.get())
    }
    @Test fun closeWakesReaderWithoutCancellingSharedDownload() {
        mode="late";val ds=warm();val result=readers.submit<Int>{read(ds)}
        assertTrue(entered.await(1,TimeUnit.SECONDS));waitPrefixWait();val pending=future(ds)
        ds.close();assertEquals(C.RESULT_END_OF_INPUT,result.get(1,TimeUnit.SECONDS));assertFalse(pending.isCancelled)
    }
    @Test fun futureCancellationWakesReader() {
        mode="late";val ds=warm();val result=readers.submit<Int>{read(ds)}
        assertTrue(entered.await(1,TimeUnit.SECONDS));waitPrefixWait();future(ds).cancel(true)
        assertEquals(C.RESULT_END_OF_INPUT,result.get(1,TimeUnit.SECONDS))
    }
    @Test fun switchingFileInvalidatesOldWaiterAndNeverPublishesOldBytes() {
        mode="late";val old=warm();val result=readers.submit<Int>{read(old)}
        assertTrue(entered.await(1,TimeUnit.SECONDS));waitPrefixWait()
        val fresh=source(uri("two"));assertEquals(C.RESULT_END_OF_INPUT,result.get(1,TimeUnit.SECONDS))
        val b=ByteArray(1);assertEquals(1,fresh.read(b,0,1));assertEquals(17.toByte(),b[0])
    }
}
