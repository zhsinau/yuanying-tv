package com.nuvio.tv.ui.screens.player

import android.net.Uri
import android.util.Log
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSpec
import io.mockk.*
import org.junit.After
import org.junit.Assert.*
import org.junit.Test
import java.io.IOException
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference

class LtvSpeedupSwitchTest {
    @After fun cleanup() { unmockkAll() }
    @Test fun confirmedRangeStaysOpenAtOneAndResumesWithoutReopeningOrLosingLongPosition() {
        val uri=mockk<Uri>(relaxed=true)
        val single=mockk<DataSource>(relaxed=true); val multi=mockk<DataSource>(relaxed=true)
        val target=AtomicInteger(12); val active=AtomicInteger(); val base=1L shl 36
        every { multi.open(any()) } returns (1L shl 38)
        every { multi.read(any(),any(),any()) } returns 65536
        val ds=AutoSpeedupDataSource(DataSource.Factory{single},DataSource.Factory{multi},
            {2L*1024*1024},{target.get()},AtomicLong(),multiOpen=active,retainRange={true})
        try {
            ds.open(DataSpec.Builder().setUri(uri).setPosition(base).build())
            val bytes=ByteArray(65536)
            target.set(1); repeat(70) { ds.read(bytes,0,bytes.size) }
            assertEquals(1,active.get())
            target.set(12); ds.read(bytes,0,bytes.size)
            verify(exactly=1){multi.open(any())}; verify(exactly=0){single.open(any())}
        } finally { ds.close() }
        assertEquals(0,active.get()); verify(exactly=1){multi.close()}
    }
    @Test fun downshiftToSingleAndRecoveryKeepExactPositionAndActiveReaderCount() {
        mockkStatic(Log::class);every{Log.i(any(),any())} returns 0
        val uri=mockk<Uri>(relaxed=true);val single=mockk<DataSource>(relaxed=true);val multi=mockk<DataSource>(relaxed=true)
        val target=AtomicInteger(12);val active=AtomicInteger();val opens=mutableListOf<Pair<String,Long>>()
        every{single.open(any())} answers{opens.add("single" to firstArg<DataSpec>().position);100L*1024*1024}
        every{multi.open(any())} answers{opens.add("multi" to firstArg<DataSpec>().position);100L*1024*1024}
        every{single.read(any(),any(),any())} answers{arg<Int>(2)}
        every{multi.read(any(),any(),any())} answers{arg<Int>(2)}
        val ds=AutoSpeedupDataSource(DataSource.Factory{single},DataSource.Factory{multi},
            {2L*1024*1024},{target.get()},AtomicLong(),multiOpen=active)
        val base=1L shl 34;val b=ByteArray(65536)
        try {
            ds.open(DataSpec.Builder().setUri(uri).setPosition(base).build());assertEquals(1,active.get())
            target.set(1)
            repeat(65){assertEquals(b.size,ds.read(b,0,b.size))}
            assertEquals(0,active.get())
            target.set(12);assertEquals(b.size,ds.read(b,0,b.size));assertEquals(1,active.get())
            assertEquals(listOf("multi" to base,"single" to base+4L*1024*1024,
                "multi" to base+4L*1024*1024+65536),opens)
        } finally {ds.close()}
        assertEquals(0,active.get());verify(exactly=1){single.close()};verify(exactly=2){multi.close()}
    }
    @Test fun switchesBeforeFourMiBAtExactUnreadLongOffset() = exercise(false)
    @Test fun failedSwitchDoesNotRetryOnEveryRead() = exercise(true)
    private fun exercise(fail:Boolean) {
        mockkStatic(Log::class)
        every {Log.i(any(),any())} returns 0
        every {Log.w(any(),any(),any<Throwable>())} returns 0
        val uri=mockk<Uri>(relaxed=true)
        val at=(1L shl 33)+123L
        val single=mockk<DataSource>(relaxed=true)
        val multi=mockk<DataSource>(relaxed=true)
        val count=AtomicInteger(1)
        val attempts=AtomicInteger()
        val opened=AtomicReference<DataSpec>()
        every {single.open(any())} returns (1L shl 34)
        every {single.read(any(),any(),any())} returns 37
        every {multi.open(any())} answers {
            attempts.incrementAndGet();opened.set(firstArg())
            if(fail) throw IOException("controlled open failure")
            1L shl 34
        }
        every {multi.read(any(),any(),any())} returns 1
        val ds=AutoSpeedupDataSource(DataSource.Factory{single},DataSource.Factory{multi},
            {8L*1024*1024},{count.get()},AtomicLong())
        try {
            ds.open(DataSpec.Builder().setUri(uri).setPosition(at).build())
            assertEquals(37,ds.read(ByteArray(64),0,64))
            count.set(2)
            ds.read(ByteArray(64),0,64)
            assertEquals(at+37,opened.get().position)
            assertEquals(1,attempts.get())
            if(fail) {
                repeat(3){ds.read(ByteArray(64),0,64)}
                assertEquals(1,attempts.get())
            } else verify(exactly=1){single.close()}
        } finally {ds.close()}
    }
}
