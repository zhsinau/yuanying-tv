package com.nuvio.tv.ui.screens.player

import android.util.Log
import android.content.ComponentCallbacks2
import androidx.media3.exoplayer.upstream.DefaultAllocator
import com.nuvio.tv.core.player.BufferBudgetControl
import com.nuvio.tv.core.player.BufferMemoryKeeper
import io.mockk.*
import org.junit.*
import org.junit.Assert.*

class LtvSharedBudgetTest {
    private val mb = 1024L * 1024L
    private val allocator = mockk<DefaultAllocator>(relaxed = true)
    private val control = mockk<BufferBudgetControl>(relaxed = true)
    private var cap = -1L
    private var footprint = 128 * mb
    private lateinit var keeper: BufferMemoryKeeper
    @Before fun setup() {
        mockkStatic(Log::class)
        every { Log.i(any(), any()) } returns 0
        every { allocator.memoryFootprint } answers { footprint.toInt() }
        every { allocator.availableBytes } returns 0
        every { control.bufferAllocator } returns allocator
        every { control.uncappedBudgetBytes } returns 360 * mb
        every { control.backBufferBytes } returns 0L
        every { control.setPressureCapBytes(any()) } answers { cap = firstArg(); Unit }
        every { control.allocatorTargetBytes() } answers { (if (cap < 0) 360 * mb else cap).toInt() }
        keeper = BufferMemoryKeeper(control, { null }, clock = { 1000L }, worker = object: BufferMemoryKeeper.Worker {
            override fun run(task: () -> Unit) = task()
            override fun runLater(delayMs: Long, task: () -> Unit) = Unit
        })
    }
    @After fun cleanup() { unmockkAll() }
    @Test fun actualReservationsCanExceedOldLentButNeverExpandTotalBudget() {
        val oldLent = AutoSpeedupPolicy.lentBytes(5, 8 * mb)
        assertEquals(48 * mb, oldLent)
        assertEquals(232 * mb, keeper.coordinateDownloads(oldLent))
        keeper.coordinateDownloads(oldLent + 8 * mb)
        assertEquals(56 * mb, keeper.lentBytes)
        assertEquals(304 * mb, cap)
        assertEquals(360 * mb, cap + keeper.lentBytes)
        keeper.coordinateDownloads(0L)
        assertEquals(0L, keeper.lentBytes)
        assertEquals(-1L, cap)
    }
    @Test fun occupiedExoMemoryCannotBeAssumedToReturnImmediately() {
        footprint = 340 * mb
        assertEquals(20 * mb, keeper.coordinateDownloads(16 * mb))
        assertEquals(344 * mb, cap)
    }
    @Test fun pressureCapIncludesBothRangeAndExoAndBlocksFurtherAdmission() {
        keeper.coordinateDownloads(48 * mb)
        keeper.onTrimMemory(ComponentCallbacks2.TRIM_MEMORY_RUNNING_CRITICAL)
        assertEquals(BufferMemoryKeeper.LEVEL_CRITICAL, keeper.pressureLevel)
        assertEquals(0L, keeper.coordinateDownloads(48 * mb))
        assertEquals(78 * mb, cap)
        assertEquals(126 * mb, cap + keeper.lentBytes)
    }
    @Test fun stableSplitDoesNotFollowOrdinaryAllocatorOrReservationSwings() {
        keeper.configureSharedDownloads(8*mb)
        keeper.coordinateDownloads(64*mb)
        val fixed = cap
        assertEquals(56*mb, fixed)
        assertEquals(224*mb, keeper.downloadBudgetBytes()) // occupied Exo is not assumed free
        footprint = 56*mb
        assertEquals(296*mb, keeper.downloadBudgetBytes())
        keeper.coordinateDownloads(128*mb)
        assertEquals(fixed, cap)
        keeper.coordinateDownloads(0L)
        assertEquals(fixed, cap)
        verify(exactly=0) { allocator.trim() }
    }
    @Test fun stableAdmissionLeavesHandoffRoomInsideOriginalBudget() {
        every { control.uncappedBudgetBytes } returns 148*mb
        footprint = 0L
        keeper.configureSharedDownloads(8*mb)
        keeper.coordinateDownloads(8*mb)
        assertEquals(52*mb, cap)
        assertEquals(88*mb, keeper.downloadBudgetBytes())
        assertEquals(148*mb, cap + keeper.downloadBudgetBytes() + 8*mb)
        footprint = 60*mb
        assertEquals(80*mb, keeper.downloadBudgetBytes())
        assertEquals(52*mb, cap)
    }
    @Test fun configuredSinglePathKeepsOriginalTargetUntilRangeActuallyAdmitted() {
        keeper.configureSharedDownloads(8*mb)
        keeper.coordinateDownloads(0L)
        assertEquals(-1L, cap)
    }

    @Test fun allocatorBurstBeyondHandoffStillRequiresReclamation() {
        every { control.uncappedBudgetBytes } returns 148*mb
        footprint = 52*mb
        keeper.configureSharedDownloads(8*mb)
        keeper.coordinateDownloads(88*mb)
        assertFalse(keeper.sharedBudgetOverdrawn())
        footprint=60*mb
        assertFalse(keeper.sharedBudgetOverdrawn())
        footprint=61*mb
        assertTrue(keeper.sharedBudgetOverdrawn())
    }

}
