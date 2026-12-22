package com.nuvio.tv.ui.screens.player

import androidx.media3.common.C
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.okhttp.OkHttpDataSource
import android.net.Uri
import io.mockk.*
import org.junit.Test
import org.junit.Assert.*
import java.net.SocketTimeoutException
import java.util.concurrent.*
import java.util.concurrent.atomic.*

/** Executes the existing, compiled production DataSource; only transport and scheduling barrier are mocked. */
class LtvDev9ActualFrontierTest {
    private fun field(obj: Any,name: String): Any = obj.javaClass.getDeclaredField(name).apply {isAccessible=true}.get(obj)
    private fun until(condition: ()->Boolean) {
        val deadline=System.nanoTime()+TimeUnit.SECONDS.toNanos(3)
        while(!condition() && System.nanoTime()<deadline) Thread.yield()
        assertTrue("bounded deterministic worker condition",condition())
    }
    @Test fun acquisitionDeadlineRecoversInsideSameFutureWithoutExposingOldError() = exercise(false,false)
    @Test fun secondFailureAndWarmReopenCannotMintNewRecovery() = exercise(true,false)
    @Test fun seekDuringRecoveryAbortsOldReaderWithoutPublishingWrongBytes() = exercise(false,true)
    @Test fun oldFailedFutureAdoptsAnAlreadyStartedReplacement() = exercise(false,false,true)
    private fun exercise(failSecond:Boolean,seekDuringRetry:Boolean,adopt:Boolean=false) {
        val fixture=LtvChunkRecoveryTest()
        fixture.setup()
        val chunk=128L*1024
        val release=CountDownLatch(1)
        val nextStarted=CountDownLatch(1)
        val initialEntered=CountDownLatch(1)
        val allowFailure=CountDownLatch(1)
        val attempts=AtomicInteger()
        val events=CopyOnWriteArrayList<String>()
        var ds: ParallelRangeDataSource?=null
        try {
            val factory=field(fixture,"factory") as OkHttpDataSource.Factory
            val uri=field(fixture,"uri") as Uri
            val clock=field(fixture,"clock") as AtomicLong
            every {factory.createDataSource()} answers {
                val source=mockk<OkHttpDataSource>(relaxed=true)
                var position=0L
                var end=0L
                var spec:DataSpec?=null
                every {source.open(any())} answers {
                    spec=firstArg(); position=spec!!.position;end=position+spec!!.length
                    if(position==chunk) {
                        val n=attempts.incrementAndGet();events.add("open-front-$n")
                        if(n==1) {
                            initialEntered.countDown();check(allowFailure.await(3,TimeUnit.SECONDS))
                            clock.addAndGet(30_000)
                            throw SocketTimeoutException("Range connection acquisition deadline")
                        }
                        nextStarted.countDown();check(release.await(3,TimeUnit.SECONDS))
                        if(failSecond)throw SocketTimeoutException("Range connection acquisition deadline")
                    }
                    end-position
                }
                every {source.uri} returns uri
                every {source.responseCode} returns 206
                every {source.responseHeaders} answers {mapOf("Content-Range" to listOf("bytes ${spec!!.position}-${end-1}/${8*chunk}"))}
                every {source.read(any<ByteArray>(),any(),any())} answers {
                    if(position>=end) C.RESULT_END_OF_INPUT else {
                        val n=minOf(thirdArg<Int>().toLong(),end-position,1024).toInt()
                        val bytes=firstArg<ByteArray>();val offset=secondArg<Int>()
                        for(i in 0 until n)bytes[offset+i]=((position+i)%127).toByte()
                        position+=n;n
                    }
                }
                source
            }
            val source=ParallelRangeDataSource(factory,parallelConnections=2,chunkSize=chunk,useNativeMemory=false,
                prefetchDepthChunks=4,shouldAllowBackgroundPrefetch={true},allowContinuationReopen=false,
                diagnostics=field(fixture,"stats") as LtvTransportStats,
                pipeline=LtvPipelineConfig(8*chunk,{2},{4},{4*chunk},{},{false}))
            ds=source
            @Suppress("UNCHECKED_CAST")
            (field(fixture,"sources") as MutableList<ParallelRangeDataSource>).add(source)
            source.open(DataSpec.Builder().setUri(uri).setPosition(chunk).build())
            val session=field(source,"session")
            val lock=field(session,"pipelineLock")
            @Suppress("UNCHECKED_CAST") val running=field(session,"runningChunks") as MutableSet<Long>
            @Suppress("UNCHECKED_CAST") var map=field(session,"futures") as ConcurrentHashMap<Long,CompletableFuture<Any>>
            var injected:CompletableFuture<Any>?=null
            if(adopt) {
                attempts.set(1)
                map=object:ConcurrentHashMap<Long,CompletableFuture<Any>>() {
                    override fun remove(key:Long,value:CompletableFuture<Any>):Boolean {
                        val removed=super.remove(key,value)
                        if(removed && key==1L && value===injected) {
                            source.javaClass.getDeclaredMethod("refillPipeline").apply{isAccessible=true}.invoke(source)
                            check(nextStarted.await(3,TimeUnit.SECONDS))
                        }
                        return removed
                    }
                }
                injected=CompletableFuture<Any>().also{it.completeExceptionally(SocketTimeoutException("Range connection acquisition deadline"))}
                map[1L]=injected!!
                session.javaClass.getDeclaredField("futures").apply{isAccessible=true}.set(session,map)
            }
            @Suppress("UNCHECKED_CAST") val readers=field(fixture,"readers") as ExecutorService
            val read=readers.submit<Int> {source.read(ByteArray(1),0,1)}
            if(!adopt) {
                assertTrue(initialEntered.await(3,TimeUnit.SECONDS))
                // This case injects a REQUIRED-frontier failure, not an earlier optional-prefetch failure.
                until { field(session,"lastReadChunkIndex") == 1L }
            }
            val old=if(adopt)injected!! else map[1L]!!
            allowFailure.countDown()
            assertTrue(nextStarted.await(3,TimeUnit.SECONDS))
            assertFalse("read stays pending while bounded retry acquires",read.isDone)
            if(adopt)assertNotSame(old,map[1L]) else assertSame("same logical Future owns retry",old,map[1L])
            assertEquals(2,attempts.get())
            if(seekDuringRetry) {
                source.close();assertEquals(C.RESULT_END_OF_INPUT,read.get(3,TimeUnit.SECONDS).toInt())
                source.open(DataSpec.Builder().setUri(uri).setPosition(2*chunk).build())
                assertEquals(1,source.read(ByteArray(1),0,1));release.countDown()
            }else if(failSecond){
                release.countDown()
                try{read.get(3,TimeUnit.SECONDS);fail("must terminate after second failure")}catch(_:ExecutionException){}
                source.close();source.open(DataSpec.Builder().setUri(uri).setPosition(chunk).build())
                try{source.read(ByteArray(1),0,1);fail("same frontier budget survives reopen")}catch(_:java.io.IOException){}
                assertEquals(2,attempts.get())
            }else{
                release.countDown()
                assertEquals(1,read.get(3,TimeUnit.SECONDS).toInt())
                if(!adopt)assertFalse(old.isCompletedExceptionally)
            }
            events.add("replacement-success-and-read")
            println("ACTUAL_DATASOURCE_TRACE "+events.joinToString(" -> "))
        } finally {
            allowFailure.countDown();release.countDown()
            ds?.close()
            fixture.teardown()
        }
    }
}
