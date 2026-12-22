package com.nuvio.tv.ui.screens.player

import android.net.Uri
import androidx.media3.common.C
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.okhttp.OkHttpDataSource
import io.mockk.*
import okhttp3.Call
import okhttp3.Request
import org.junit.Assert.*
import org.junit.Test
import java.net.SocketTimeoutException
import java.util.concurrent.*
import java.util.concurrent.atomic.*

/** Real production Range workers/Futures; virtual time and a withheld-header transport. */
class LtvRequiredHeadersTest {
    private fun field(o:Any,n:String)=o.javaClass.getDeclaredField(n).apply{isAccessible=true}.get(o)
    @Test fun requiredHeadersAreRecoveredWhileLaterChunksFinish()=exercise(false,false)
    @Test fun repeatedHeaderFailureIsBoundedAcrossWarmReopen()=exercise(true,false)
    @Test fun closingDuringHeaderRecoveryDoesNotPublishOldBytes()=exercise(false,true)
    @Test fun seekDuringHeaderRecoveryKeepsNewPositionWhenOldAttemptCompletesLate()=exercise(false,true,true)
    private fun exercise(failAgain:Boolean,closeDuringRetry:Boolean,seekAfterClose:Boolean=false){
        val fixture=LtvChunkRecoveryTest();fixture.setup()
        val clock=AtomicLong(1_000);val attempts=AtomicInteger();val cancelled=AtomicInteger();val later=AtomicInteger()
        val started=CountDownLatch(1);val retry=CountDownLatch(1);val release=CountDownLatch(1);val failRetry=CountDownLatch(1)
        var source:ParallelRangeDataSource?=null
        try{
            val stats=field(fixture,"stats") as LtvTransportStats
            val factory=field(fixture,"factory") as OkHttpDataSource.Factory
            val uri=field(fixture,"uri") as Uri
            val chunk=128L*1024
            every {factory.createDataSource()} answers {
                val ds=mockk<OkHttpDataSource>(relaxed=true);var pos=0L;var end=0L;var spec:DataSpec?=null
                every {ds.open(any())} answers {
                    spec=firstArg();pos=spec!!.position;end=pos+spec!!.length
                    if(pos==chunk){
                        val n=attempts.incrementAndGet()
                        if(n==1 || failAgain){
                            val call=mockk<Call>(relaxed=true);val stopped=CountDownLatch(1)
                            val req=Request.Builder().url("https://example.invalid/test").header("Range","bytes=$pos-${end-1}").build()
                            every {call.request()} returns req
                            every {call.cancel()} answers {cancelled.incrementAndGet();stopped.countDown()}
                            val listener=stats.create(call);listener.callStart(call);listener.requestHeadersEnd(call,req)
                            if(n==1)started.countDown() else {retry.countDown();failRetry.countDown()}
                            check(stopped.await(3,TimeUnit.SECONDS)) {"required headers never cancelled"}
                            listener.canceled(call)
                            throw SocketTimeoutException("Required Range response headers deadline")
                        }else{retry.countDown();check(release.await(3,TimeUnit.SECONDS))}
                    }else later.incrementAndGet()
                    end-pos
                }
                every {ds.uri} returns uri
                every {ds.responseCode} returns 206
                every {ds.responseHeaders} answers {mapOf("Content-Range" to listOf("bytes ${spec!!.position}-${end-1}/${8*chunk}"))}
                every {ds.read(any<ByteArray>(),any(),any())} answers {
                    if(pos>=end) C.RESULT_END_OF_INPUT else {val n=minOf(thirdArg<Int>().toLong(),end-pos,1024).toInt();val bytes=firstArg<ByteArray>();val off=secondArg<Int>();repeat(n){bytes[off+it]=((pos+it)%127).toByte()};pos+=n;n}
                }
                ds
            }
            val ds=ParallelRangeDataSource(factory,parallelConnections=2,chunkSize=chunk,useNativeMemory=false,
                prefetchDepthChunks=4,shouldAllowBackgroundPrefetch={true},allowContinuationReopen=false,diagnostics=stats,
                pipeline=LtvPipelineConfig(8*chunk,{2},{4},{4*chunk},{},{false}))
            source=ds
            @Suppress("UNCHECKED_CAST") (field(fixture,"sources") as MutableList<ParallelRangeDataSource>).add(ds)
            ds.open(DataSpec.Builder().setUri(uri).setPosition(chunk).build())
            val session=field(ds,"session")!!
            session.javaClass.getDeclaredField("frontierRecovery").apply{isAccessible=true}.set(session,LtvFrontierRecovery{clock.get()})
            val pool=field(fixture,"readers") as ExecutorService
            val result=pool.submit<Int>{ds.read(ByteArray(1),0,1)}
            assertTrue(started.await(2,TimeUnit.SECONDS))
            repeat(30){if(retry.count>0){clock.addAndGet(1_000);Thread.sleep(25)}}
            assertTrue("frontier must retry without a real 60 second wait",retry.await(50,TimeUnit.MILLISECONDS))
            assertTrue("later work made progress",later.get()>0)
            assertEquals(2,attempts.get());assertTrue(cancelled.get()>=1)
            if(closeDuringRetry){
                ds.close();assertEquals(C.RESULT_END_OF_INPUT,result.get(2,TimeUnit.SECONDS).toInt())
                if(seekAfterClose){
                    ds.open(DataSpec.Builder().setUri(uri).setPosition(2*chunk).build())
                    val bytes=ByteArray(1);assertEquals(1,ds.read(bytes,0,1));assertEquals(((2*chunk)%127).toByte(),bytes[0])
                }
                release.countDown()
            }
            else if(failAgain){
                repeat(30){if(!result.isDone){clock.addAndGet(1_000);Thread.sleep(25)}}
                try{result.get(2,TimeUnit.SECONDS);fail("final header error must surface")}catch(_:ExecutionException){}
                ds.close();ds.open(DataSpec.Builder().setUri(uri).setPosition(chunk).build())
                try{ds.read(ByteArray(1),0,1);fail("warm reopen must not mint budget")}catch(_:java.io.IOException){}
                assertEquals(2,attempts.get())
            }else{release.countDown();assertEquals(1,result.get(2,TimeUnit.SECONDS).toInt())}
        }finally{release.countDown();source?.close();fixture.teardown()}
    }
}
