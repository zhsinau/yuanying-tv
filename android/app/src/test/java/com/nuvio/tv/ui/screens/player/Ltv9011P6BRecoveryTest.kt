package com.nuvio.tv.ui.screens.player

import org.junit.Assert.*
import org.junit.Test

class Ltv9011P6BRecoveryTest {
    private val mb=1024L*1024
    private val stale=mapOf<String,Any>("limit" to "memory", "admissionSlots" to 0, "unscheduledChunks" to 0)
    private fun row(p:AutoSpeedupPolicy, t:Int, ahead:Long=2000, playing:Boolean=true,
                    executing:Int=0, full:Boolean=false, room:Boolean=true) = AutoSpeedupPolicy.Sample(
        t*1000L,ahead,true,0,t*125_000L,fileBitrate=12_000_000,memoryHealthy=true,
        roomBytes=300*mb,bodyReaders=1,executingRequests=executing,multiActive=p.downloads>1,
        readyAtMs=0,canAddUsefulTask=room,bufferFull=full,playing=playing,
        supplyReason=if(room) "useful_work_available" else "range_budget",frontChunk=t.toLong())

    @Test fun singleIgnoresDetachedFrontierButKeepsRealDeviceAndBudgetLimits() {
        assertEquals("useful_work_available",AutoSpeedupPolicy.supplyReason(false,stale,false,false,true))
        assertEquals("range_budget",AutoSpeedupPolicy.supplyReason(true,stale,false,false,true))
        assertEquals("single_budget",AutoSpeedupPolicy.supplyReason(false,stale,false,false,false))
        assertEquals("device_pressure",AutoSpeedupPolicy.supplyReason(false,stale,true,false,true))
        assertEquals("exo_load_control",AutoSpeedupPolicy.supplyReason(false,stale,false,true,true))
    }
    @Test fun lowBitrateCanDescendFromTwelveToOneAndRecoverDespiteMissingExecutionCoverage() {
        val p=AutoSpeedupPolicy(24,2*mb,false);p.preset(12)
        // Comfort without executed bytes is not evidence for lowering capacity (9017).
        var delivered=0L
        for(t in 0..740) {
            delivered += p.downloads * 4_000_000L
            p.onSample(row(p,t,35_000,executing=p.downloads).copy(
                loading=false,bytes=delivered,bodyReaders=p.downloads))
        }
        assertEquals(1,p.downloads)
        var recovered=false
        for(t in 741..790) {
            p.onSample(row(p,t, (35_000L-(t-740)*1000L).coerceAtLeast(0)))
            if(p.downloads>1) recovered=true
        }
        assertTrue("a slow single reader must regain parallel service",recovered)
    }
    @Test fun unmeasuredRecoveryIsBoundedAndNeverOverridesFrontierPressureOrFullBuffer() {
        val p=AutoSpeedupPolicy(24,2*mb,false)
        val probes=mutableListOf<Int>()
        for(t in 0..100) {
            p.onSample(row(p,t))
            if(p.lastChange?.contains("recovery probe")==true) probes.add(t)
        }
        assertTrue(probes.isNotEmpty());assertTrue(probes.zipWithNext().all{(a,b)->b-a>=30})
        for(reason in listOf("range_budget","frontier_completed","device_pressure")) {
            val held=AutoSpeedupPolicy(24,2*mb,false)
            for(t in 0..90) held.onSample(row(held,t,room=false).copy(multiActive=true,supplyReason=reason))
            assertEquals(reason,1,held.downloads)
        }
        val full=AutoSpeedupPolicy(24,2*mb,false)
        for(t in 0..90) full.onSample(row(full,t,full=true))
        assertEquals(1,full.downloads)
        val pressured=AutoSpeedupPolicy(24,2*mb,false)
        for(t in 0..90) pressured.onSample(row(pressured,t).copy(memoryShort=true))
        assertEquals(1,pressured.downloads)
    }
    @Test fun shortAndLongPausesRebaselineAndDoNotPermanentlySuppressRecovery() {
        for(pauseSeconds in listOf(3,720)) {
            val p=AutoSpeedupPolicy(24,2*mb,false);p.preset(12)
            for(t in 0..30) p.onSample(row(p,t,35_000,executing=12))
            for(t in 31..31+pauseSeconds) p.onSample(row(p,t,35_000,playing=false).copy(loading=false))
            val base=32+pauseSeconds;val pausedTarget=p.downloads
            var recovered=false
            for(t in base..base+80) {
                p.onSample(row(p,t,(35_000L-(t-base)*1000L).coerceAtLeast(0)))
                if(p.downloads>pausedTarget) recovered=true
            }
            assertTrue("pause=$pauseSeconds target=$pausedTarget",recovered)
        }
    }
    @Test fun retiredOwnersCannotPublishOrEraseTheNewReaderFrontier() {
        val stats=LtvTransportStats();val old=Any();val next=Any()
        stats.attachPipeline(old);stats.publishPipeline(old,stale);assertFalse(stats.pipelineSnapshot.isEmpty())
        stats.detachPipeline(old);assertTrue(stats.pipelineSnapshot.isEmpty())
        stats.attachPipeline(next);stats.publishPipeline(next,mapOf("running" to 2))
        stats.publishPipeline(old,stale);stats.detachPipeline(old)
        assertEquals(2,stats.pipelineSnapshot["running"])
        stats.detachPipeline(next);assertTrue(stats.pipelineSnapshot.isEmpty())
    }
}
