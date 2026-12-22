package com.nuvio.tv.ui.screens.player

import org.junit.Assert.*
import org.junit.Test

class LtvReadMetricsTest {
    @Test fun bucketsAndRetirementPreserveCountsWithoutDoubleCounting() {
        val request=LtvReadMetrics()
        for(n in listOf(1L,1024L,1025L,4096L,4097L,8192L,8193L)) request.record(n,2_000_000,1_000_000,3_000_000,-1)
        request.record(-1,2_000_000,0,0,500_000)
        val total=LtvReadMetrics();total.add(request)
        val row=total.snapshot()
        assertEquals(8L,row["calls"])
        assertEquals(26628L,row["bytes"])
        assertEquals(16.0,row["readMs"])
        assertEquals(1L,row["cpuSamples"])
        assertEquals(mapOf("1_1024" to 2L,"1025_4096" to 2L,"4097_8192" to 2L,"8193_plus" to 1L),row["returnedBytesBuckets"])
    }
    private fun window(readers: (Int)->Int, limited: (Int)->Boolean = {false}) = (0..8).map {
        AutoSpeedupPolicy.Sample(it*1000L,2000,true,0,it*1_000_000L,bodyReaders=readers(it),admissionLimited=limited(it))
    }
    @Test fun turnoverUsesCoverageAndConnectionSeconds() {
        assertEquals(1_000_000L,AutoSpeedupPolicy.executedWindowRate(window({if(it%4==0)7 else 8}),0,8000,8))
        assertEquals(0L,AutoSpeedupPolicy.executedWindowRate(window({7}),0,8000,8))
        // Admission can stop while eight already-running requests still carry measurable bytes.
        assertEquals(1_000_000L,AutoSpeedupPolicy.executedWindowRate(window({8},{it>=3}),0,8000,8))
        assertEquals(0L,AutoSpeedupPolicy.executedWindowRate(window({7},{it>=3}),0,8000,8))
    }
    @Test fun partialOrMissingTelemetryCannotEstablishGain() {
        assertEquals(0L,AutoSpeedupPolicy.executedWindowRate(window({8}).take(4),0,8000,8))
        assertEquals(0L,AutoSpeedupPolicy.executedWindowRate(window({8}).filter {it.nowMs%4000L==0L},0,8000,8))
        assertEquals(0L,AutoSpeedupPolicy.executedWindowRate(window({8}).map {it.copy(playing=false)},0,8000,8))
    }
}
