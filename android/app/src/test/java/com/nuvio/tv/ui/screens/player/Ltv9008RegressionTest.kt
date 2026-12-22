package com.nuvio.tv.ui.screens.player

import androidx.media3.common.Player
import com.nuvio.tv.core.player.BufferMemoryKeeper
import com.nuvio.tv.core.player.BufferSizing
import org.junit.Assert.*
import org.junit.Test
import java.util.concurrent.Executor
import java.util.concurrent.RejectedExecutionException

class Ltv9008RegressionTest {
    @Test fun backBufferFitsOnlyTheExoShareWithoutChangingTheSplit() {
        val mb=1024L*1024
        for(total in listOf(148L,214L,307L,600L)) {
            val spare=(total*mb-50*mb-8*mb).coerceAtLeast(0)
            val old=total*mb-minOf(spare,200*mb)/(8*mb)*(8*mb)-minOf(8*mb,spare)
            assertEquals(old,BufferMemoryKeeper.sharedExoBudget(total*mb,8*mb,200*mb))
        }
        val exo=BufferMemoryKeeper.sharedExoBudget(307*mb,8*mb,200*mb)
        assertEquals(99*mb,exo)
        val rate=10_391_489L
        assertTrue(BufferSizing.backBufferMsForTarget(25_000,307*mb,rate,60_000,280_000)>0)
        assertEquals(0,BufferSizing.backBufferMsForTarget(25_000,exo,rate,60_000,280_000))
        // Lower bitrate / larger Exo share may retain back buffer: this is not a hardcoded zero.
        assertTrue(BufferSizing.backBufferMsForTarget(25_000,400*mb,1_000_000,60_000,280_000)>0)
    }
    @Test fun bufferingIsDemandButPauseSuppressionIdleAndEndAreNot() {
        assertTrue(AutoSpeedupPolicy.playbackDemand(true,Player.STATE_BUFFERING))
        assertTrue(AutoSpeedupPolicy.playbackDemand(true,Player.STATE_READY))
        assertFalse(AutoSpeedupPolicy.playbackDemand(false,Player.STATE_BUFFERING))
        assertFalse(AutoSpeedupPolicy.playbackDemand(true,Player.STATE_BUFFERING,true))
        assertFalse(AutoSpeedupPolicy.playbackDemand(true,Player.STATE_IDLE))
        assertFalse(AutoSpeedupPolicy.playbackDemand(true,Player.STATE_ENDED))
    }
    @Test fun headersAndTurnoverCountButMissingExecutionOrPressureCannotVouchForGain() {
        val rows=(0..8).map { AutoSpeedupPolicy.Sample(it*1000L,2000,true,0,it*1_000_000L,
            bodyReaders=if(it%2==0)6 else 8,executingRequests=8) }
        assertEquals(1_000_000L,AutoSpeedupPolicy.executedWindowRate(rows,0,8000,8))
        assertEquals(0L,AutoSpeedupPolicy.executedWindowRate(rows.map { it.copy(executingRequests=7) },0,8000,8))
        assertEquals(0L,AutoSpeedupPolicy.executedWindowRate(rows.map { it.copy(memoryShort=true) },0,8000,8))
        assertEquals(0L,AutoSpeedupPolicy.executedWindowRate(rows.map { it.copy(playing=false) },0,8000,8))
        assertEquals(0L,AutoSpeedupPolicy.executedWindowRate(rows.map { it.copy(bytes=0) },0,8000,8))
    }
    @Test fun bufferingAndNormalHandoverCanProduceKeptTrials() {
        val policy=AutoSpeedupPolicy(8,8L*1024*1024)
        policy.preset(5)
        val decisions=mutableSetOf<String>()
        for(t in 0..100) {
            policy.onSample(AutoSpeedupPolicy.Sample(t*1000L,2000,true,0,t*5_000_000L,
                fileBitrate=83_000_000,memoryHealthy=true,roomBytes=300L*1024*1024,
                playing=AutoSpeedupPolicy.playbackDemand(true,Player.STATE_BUFFERING),
                bodyReaders=policy.downloads-2,executingRequests=policy.downloads))
            policy.lastChange?.let { decisions.add(it) }
        }
        assertEquals(8,policy.downloads)
        assertTrue(decisions.count { it.startsWith("kept downloads=") }>=2)
    }
    @Test fun realPressureStillOverridesExecutionCoverage() {
        val policy=AutoSpeedupPolicy(8,8L*1024*1024)
        policy.preset(5)
        for(t in 0..10) policy.onSample(AutoSpeedupPolicy.Sample(t*1000L,2000,true,0,t*1_000_000L,
            memoryShort=true,roomBytes=-100L*1024*1024,bodyReaders=8,executingRequests=8))
        assertTrue(policy.downloads<5)
    }
    @Test fun asyncQueueIsBoundedAndCloseRetainsOnlyTheLatestFinalSnapshot() {
        val scheduled=mutableListOf<Runnable>();val received=mutableListOf<Int>()
        val queue=LtvDiagnosticQueue<Int>(Executor { scheduled.add(it) }) { received.add(it) }
        queue.submit(1);queue.submit(2);queue.submit(3,final=true);queue.submit(4)
        assertEquals(1,scheduled.size)
        assertEquals(2L,queue.dropped.get())
        assertTrue(received.isEmpty())
        scheduled.removeAt(0).run()
        assertEquals(listOf(3),received)
    }
    @Test fun submissionsDuringAWriteCoalesceWithoutBlockingTheProducer() {
        val scheduled=mutableListOf<Runnable>();val received=mutableListOf<Int>()
        lateinit var queue:LtvDiagnosticQueue<Int>
        queue=LtvDiagnosticQueue(Executor { scheduled.add(it) }) { value ->
            received.add(value)
            if(value==1) { queue.submit(2);queue.submit(3) }
        }
        queue.submit(1);scheduled.removeAt(0).run()
        assertEquals(listOf(1,3),received)
        assertEquals(1L,queue.dropped.get())
    }
    @Test fun executorRejectionAndConsumerFailureDoNotLeakAdmission() {
        val rejected=LtvDiagnosticQueue<Int>(Executor { throw RejectedExecutionException() }) { fail("must not run inline") }
        repeat(8) { rejected.submit(it) }
        assertEquals(8L,rejected.failures.get())
        val tasks=mutableListOf<Runnable>()
        val faulty=LtvDiagnosticQueue<Int>(Executor { tasks.add(it) }) { throw IllegalStateException() }
        repeat(8) { faulty.submit(it);tasks.removeAt(0).run() }
        assertEquals(8L,faulty.failures.get())
    }
    @Test fun blockedSessionsCannotCreateAnUnboundedExecutorQueue() {
        val tasks=mutableListOf<Runnable>()
        val queues=(0..7).map { LtvDiagnosticQueue<Int>(Executor { tasks.add(it) }) { } }
        queues.forEach { it.submit(1) }
        assertEquals(4,tasks.size)
        assertEquals(4L,queues.sumOf { it.dropped.get() })
        tasks.forEach { it.run() }
    }
}
