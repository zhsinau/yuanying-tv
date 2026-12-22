package com.nuvio.tv.ui.screens.player

import android.net.Uri
import android.util.Log
import androidx.media3.common.ByteBufferDataReader
import androidx.media3.common.C
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.TransferListener
import androidx.media3.extractor.DefaultExtractorInput
import com.nuvio.tv.core.player.BufferMemoryKeeper
import io.mockk.*
import org.junit.After
import org.junit.Assert.*
import org.junit.Test
import java.io.IOException
import java.nio.ByteBuffer
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong

class Ltv9009RegressionTest {
    private class DirectSource : DataSource, ByteBufferDataReader {
        var at=0L; var openedAt=0L; var closed=false; var fail:IOException?=null
        var directCalls=0; var arrayCalls=0; var maxRead=7; var available=100L
        override fun open(spec:DataSpec):Long {at=spec.position;openedAt=at;closed=false;return available}
        override fun getUri():Uri?=null
        override fun addTransferListener(listener:TransferListener) {}
        override fun supportsByteBufferRead()=true
        override fun read(buffer:ByteArray,offset:Int,length:Int):Int {arrayCalls++;throw AssertionError("unexpected byte[] path")}
        override fun read(buffer:ByteBuffer,length:Int):Int {
            directCalls++;fail?.let {throw it}
            if(available==0L)return C.RESULT_END_OF_INPUT
            val n=minOf(length,maxRead,available.toInt())
            repeat(n){buffer.put((at++%127).toByte())};available-=n;return n
        }
        override fun close(){closed=true}
    }
    @After fun cleanup(){unmockkAll()}
    private fun spec(at:Long=0)=DataSpec.Builder().setUri(mockk<Uri>(relaxed=true)).setPosition(at).build()
    private fun auto(single:DataSource,multi:DataSource=single,n:()->Int={2},received:AtomicLong=AtomicLong())=
        AutoSpeedupDataSource(DataSource.Factory{single},DataSource.Factory{multi},{8L*1024*1024},n,received)

    @Test fun customExtractorSeesDirectCapabilityThroughBothWrappersAndNeverCallsArrayRead(){
        val upstream=DirectSource();val stats=LtvTransportStats();val ds=stats.delivered(auto(upstream))
        ds.open(spec(1L shl 34))
        try {
            val input=DefaultExtractorInput(ds,1L shl 34,Long.MAX_VALUE)
            assertTrue(input.supportsByteBufferRead())
            val target=ByteBuffer.allocateDirect(32);target.position(3)
            assertEquals(7,input.read(target,12));assertEquals(10,target.position())
            assertEquals(7L,stats.deliveredBytes.get());assertEquals(7L,stats.byteBufferDeliveredBytes.get())
            assertEquals(1L,stats.byteBufferReadCalls.get());assertEquals(0,upstream.arrayCalls)
            for(i in 0..6)assertEquals((((1L shl 34)+i)%127).toByte(),target.get(3+i))
        } finally {ds.close()}
        assertTrue(upstream.closed)
    }
    @Test fun directUpshiftUsesExactUnreadLongPositionAndSingleCounterOnlyCountsSingleBytes(){
        mockkStatic(Log::class);every {Log.i(any(),any())} returns 0
        val single=DirectSource();val multi=DirectSource();val n=AtomicInteger(1);val received=AtomicLong()
        val ds=auto(single,multi,{n.get()},received);val at=(1L shl 33)+123
        ds.open(spec(at))
        try {
            val b=ByteBuffer.allocateDirect(64)
            assertEquals(7,ds.read(b,32));n.set(12);assertEquals(7,ds.read(b,32))
            assertEquals(at+7,multi.openedAt);assertEquals(7L,received.get());assertTrue(single.closed)
            assertEquals(0,single.arrayCalls+multi.arrayCalls)
        } finally {ds.close()}
    }
    @Test fun directExceptionsEofAndZeroLengthKeepCountersAndPendingStateCorrect(){
        val upstream=DirectSource();val stats=LtvTransportStats();val ds=stats.delivered(auto(upstream))
        ds.open(spec())
        try {
            val reader=ds as ByteBufferDataReader;val b=ByteBuffer.allocateDirect(8)
            assertEquals(0,reader.read(b,0));assertEquals(0,upstream.directCalls)
            val failure=IOException("controlled read failure");upstream.fail=failure
            try {reader.read(b,8);fail("must throw")}catch(e:IOException){assertSame(failure,e)}
            assertEquals(0L,stats.deliveredBytes.get());assertEquals(0L,stats.readSinceNanos)
            upstream.fail=null;upstream.available=0
            assertEquals(C.RESULT_END_OF_INPUT,reader.read(b,8));assertEquals(0,b.position())
        } finally {ds.close()}
    }
    @Test fun genericByteArrayOnlyFactoryStillWorksWithoutClaimingItsOwnDirectSupport(){
        val upstream=mockk<DataSource>(relaxed=true)
        every {upstream.open(any())} returns 20L
        every {upstream.read(any(),any(),any())} answers {firstArg<ByteArray>()[0]=42;1}
        val ds=auto(upstream);ds.open(spec())
        try {val b=ByteBuffer.allocateDirect(8);assertEquals(1,ds.read(b,8));assertEquals(42,b.get(0).toInt())}
        finally {ds.close()}
        assertFalse((LtvTransportStats().delivered(upstream) as ByteBufferDataReader).supportsByteBufferRead())
    }
    @Test fun allProfilesKeepBudgetSplitAndScaleTheByteHorizon(){
        val mb=LtvExperimentConfig.MB
        for(c in LtvExperimentConfig.values()) {
            val exo=BufferMemoryKeeper.sharedExoBudget(300*mb,LtvExperimentConfig.HANDOFF_BYTES,LtvExperimentConfig.RANGE_BYTES)
            assertEquals(92*mb,exo);assertEquals(300*mb,exo+200*mb+8*mb)
            assertEquals(200*mb,c.prefetchDepth*c.pieceBytes)
            var ahead=0;repeat(30){ahead=c.readAhead(ahead,500*mb,c.maxDownloads)}
            assertTrue((c.maxDownloads+ahead+1L)*c.pieceBytes>=194*mb)
            assertTrue(c.maxDownloads*c.pieceBytes<=200*mb)
            assertEquals(6,c.deviceMax(true))
        }
        assertEquals(100,LtvExperimentConfig.C.prefetchDepth)
        assertEquals(8,LtvExperimentConfig.B.readAhead(0,500*mb,6))
    }
    @Test fun samePolicyCanReachAllApprovedTargetsButPressureStillDownshifts(){
        for(c in LtvExperimentConfig.values()) {
            val p=AutoSpeedupPolicy(c.maxDownloads,c.pieceBytes,false)
            p.preset(if(c.initialDownloads>0)c.initialDownloads else 4)
            for(t in 0..600)p.onSample(AutoSpeedupPolicy.Sample(t*1000L,2000,true,0,t*5_000_000L,
                fileBitrate=83_000_000,memoryHealthy=true,roomBytes=500*LtvExperimentConfig.MB,
                bodyReaders=p.downloads-2,executingRequests=p.downloads))
            assertEquals(c.name,c.maxDownloads,p.downloads)
            p.onSample(AutoSpeedupPolicy.Sample(700_000,0,true,0,3_000_000_000L,memoryShort=true))
            assertTrue(p.downloads<c.maxDownloads)
        }
    }
}
