package com.nuvio.tv.ui.screens.player

import org.junit.Assert.assertEquals
import org.junit.Test

class AutoSpeedupPolicyTest {

    @Test fun `memory limitation reports candidate without changing the legacy decision log`() {
        val policy = AutoSpeedupPolicy(8, 8L * 1024 * 1024)
        policy.preset(5)
        policy.onSample(AutoSpeedupPolicy.Sample(1000, 0, true, 0, 0, memoryShort = true))
        assertEquals(4, policy.downloads)
        assertEquals(4, policy.candidateDownloads)
        assertEquals("held memory short", policy.diagnosticLimit)
        assertEquals(true, policy.lastChange!!.contains("5->4 memory short"))
    }

    private var now = 0L
    private var bytes = 0L
    private var ahead = 5_000L
    private var rebuffers = 0
    private val mb = 1024L * 1024L
    private val log = mutableListOf<String>()

    /** Plays [seconds] at [kbps] delivered, half-second samples, buffer moving by [aheadPerSecondMs]. */
    private fun AutoSpeedupPolicy.play(
        seconds: Int,
        kbps: Long,
        loading: Boolean = true,
        aheadPerSecondMs: Long = 0L,
        memoryShort: Boolean = false,
        playing: Boolean = true,
        bufferFull: Boolean = false,
        multiActive: Boolean = true,
        roomMb: Long? = null,
        swapLow: Boolean = false,
        fileMbps: Long = 0L,
        idleMb: Long = 0L,
        userBudget: Boolean = false,
        maxBufferMs: Long = 0L,
        memoryHealthy: Boolean = false
    ): Int {
        repeat(seconds * 2) {
            now += 500L
            bytes += kbps * 1000L / 8L / 2L
            ahead = (ahead + aheadPerSecondMs / 2L).coerceAtLeast(0L)
            onSample(
                AutoSpeedupPolicy.Sample(
                    now, ahead, loading, rebuffers, bytes, memoryShort, playing, bufferFull, multiActive,
                    roomBytes = roomMb?.let { it * mb } ?: Long.MAX_VALUE,
                    swapLow = swapLow,
                    fileBitrate = fileMbps * 1_000_000L,
                    idleBytes = idleMb * mb,
                    userBudget = userBudget,
                    maxBufferMs = maxBufferMs,
                    memoryHealthy = memoryHealthy
                )
            )
            lastChange?.let { log += it }
        }
        return downloads
    }

    @Test
    fun `steady film with a growing buffer never adds a download`() {
        val policy = AutoSpeedupPolicy(3)
        assertEquals(1, policy.play(60, 80_000, aheadPerSecondMs = 200))
    }

    @Test
    fun `starving film tries a second download`() {
        val policy = AutoSpeedupPolicy(3)
        assertEquals(2, policy.play(9, 30_000))
    }

    @Test
    fun `second download is kept when it is 15 percent faster`() {
        val policy = AutoSpeedupPolicy(3)
        policy.play(9, 30_000)
        assertEquals(2, policy.play(11, 36_000))
    }

    @Test
    fun `second download is handed back when it does not help`() {
        val policy = AutoSpeedupPolicy(3)
        policy.play(9, 30_000)
        assertEquals(1, policy.play(11, 32_000))
        // Blocked for two minutes after a failed try, even while still short.
        assertEquals(1, policy.play(60, 30_000))
    }

    @Test
    fun `a growing buffer during the try counts as a gain`() {
        val policy = AutoSpeedupPolicy(3)
        policy.play(9, 30_000)
        assertEquals(2, policy.play(11, 30_000, aheadPerSecondMs = 400))
    }

    @Test
    fun `keeps climbing while each step helps, up to the box limit`() {
        val policy = AutoSpeedupPolicy(3)
        policy.play(9, 20_000)
        assertEquals(2, policy.play(11, 30_000))
        assertEquals(3, policy.play(11, 40_000))
        assertEquals(3, policy.play(30, 40_000))
    }

    @Test
    fun `a rebuffer starts a try even with buffer left`() {
        val policy = AutoSpeedupPolicy(3)
        ahead = 20_000L
        policy.play(9, 60_000, aheadPerSecondMs = 100)
        rebuffers = 1
        assertEquals(2, policy.play(1, 60_000))
    }

    @Test
    fun `memory pressure goes straight back to one download`() {
        val policy = AutoSpeedupPolicy(3)
        policy.play(9, 30_000)
        policy.play(11, 40_000)
        assertEquals(1, policy.play(1, 40_000, memoryShort = true))
    }

    @Test
    fun `comfortable buffer hands a download back after a minute`() {
        val policy = AutoSpeedupPolicy(3)
        policy.play(9, 30_000)
        policy.play(11, 40_000)
        ahead = 35_000L
        assertEquals(2, policy.play(50, 40_000, loading = false))
        assertEquals(1, policy.play(15, 40_000, loading = false))
    }

    @Test
    fun `an idle loader with little buffer ahead keeps the download`() {
        val policy = AutoSpeedupPolicy(3)
        policy.play(9, 30_000)
        policy.play(11, 40_000)
        ahead = 5_000L
        assertEquals(2, policy.play(120, 40_000, loading = false))
        ahead = 12_000L
        assertEquals(1, policy.play(65, 40_000, loading = false))
    }

    @Test
    fun `running short soon after a hand-back keeps the count for the film`() {
        val policy = AutoSpeedupPolicy(3)
        policy.play(9, 30_000)
        policy.play(11, 40_000)
        ahead = 35_000L
        policy.play(65, 40_000, loading = false)
        ahead = 5_000L
        policy.play(9, 30_000)
        policy.play(11, 40_000)
        ahead = 35_000L
        assertEquals(2, policy.play(120, 40_000, loading = false))
    }

    @Test
    fun `never above the limit`() {
        val policy = AutoSpeedupPolicy(2)
        policy.play(9, 20_000)
        policy.play(11, 40_000)
        assertEquals(2, policy.play(30, 40_000))
    }

    @Test
    fun `a seek that empties the buffer is not taken for a film running short`() {
        val policy = AutoSpeedupPolicy(3)
        ahead = 14_000L
        policy.play(20, 80_000, loading = false)
        ahead = 0L
        assertEquals(1, policy.play(12, 80_000, aheadPerSecondMs = 500))
    }

    @Test
    fun `a try during an outage is not kept`() {
        val policy = AutoSpeedupPolicy(3)
        policy.play(9, 0)
        assertEquals(1, policy.play(11, 0))
    }

    @Test
    fun `a buffer growing only because playback stopped is not a gain`() {
        val policy = AutoSpeedupPolicy(3)
        policy.play(9, 30_000)
        assertEquals(1, policy.play(11, 30_000, aheadPerSecondMs = 1_000, playing = false))
    }

    @Test
    fun `a full buffer is never taken for a film running short`() {
        val policy = AutoSpeedupPolicy(3)
        assertEquals(1, policy.play(30, 60_000, bufferFull = true))
    }

    @Test
    fun `the try is timed from the switch, not from the decision`() {
        val policy = AutoSpeedupPolicy(3)
        policy.play(9, 30_000, multiActive = false)
        // Still waiting for the piece boundary: slower, but not judged yet.
        assertEquals(2, policy.play(8, 20_000, multiActive = false))
        assertEquals(2, policy.play(11, 40_000))
    }

    @Test
    fun `a switch that never happens is given up`() {
        val policy = AutoSpeedupPolicy(3)
        policy.play(9, 30_000, multiActive = false)
        assertEquals(1, policy.play(31, 30_000, multiActive = false))
    }

    @Test
    fun `slow links get a longer try`() {
        // 32 MB pieces at 30 Mbit/s: two pieces take about 17 s, so the try runs about 20 s.
        val policy = AutoSpeedupPolicy(3, pieceBytes = 32L * 1024 * 1024)
        policy.play(9, 30_000)
        assertEquals(2, policy.play(15, 30_000))
        assertEquals(1, policy.play(10, 30_000))
    }

    @Test
    fun `no second download without room for its pieces`() {
        val policy = AutoSpeedupPolicy(4, pieceBytes = 16L * mb)
        // The first extra download holds three 16 MB pieces.
        assertEquals(1, policy.play(30, 30_000, roomMb = 47))
        assertEquals(2, policy.play(1, 30_000, roomMb = 48))
    }

    @Test
    fun `each further download needs room for one more piece`() {
        val policy = AutoSpeedupPolicy(4, pieceBytes = 16L * mb)
        policy.play(9, 80_000, roomMb = 200)
        assertEquals(2, policy.play(11, 100_000, roomMb = 200))
        assertEquals(2, policy.play(11, 100_000, roomMb = 15))
        assertEquals(3, policy.play(1, 100_000, roomMb = 16))
    }

    @Test
    fun `below the low-memory line a download is handed back one at a time`() {
        val policy = AutoSpeedupPolicy(3, pieceBytes = 16L * mb)
        policy.play(9, 80_000, roomMb = 500)
        policy.play(11, 100_000, roomMb = 500)
        assertEquals(3, policy.play(12, 125_000, roomMb = 500))
        policy.play(3, 125_000, roomMb = 500)
        assertEquals(2, policy.play(1, 125_000, roomMb = -1))
        assertEquals(1, policy.play(3, 125_000, roomMb = -1))
    }

    @Test
    fun `after a low-memory hand-back no try for 15 s even with room again`() {
        val policy = AutoSpeedupPolicy(4, pieceBytes = 16L * mb)
        policy.play(9, 80_000, roomMb = 500)
        assertEquals(1, policy.play(2, 80_000, roomMb = -1))
        assertEquals(1, policy.play(12, 80_000, roomMb = 500))
        assertEquals(2, policy.play(5, 80_000, roomMb = 500))
    }

    @Test
    fun `a box that stays short of memory never adds a download`() {
        val policy = AutoSpeedupPolicy(4, pieceBytes = 16L * mb)
        assertEquals(1, policy.play(300, 20_000, roomMb = -60))
    }

    @Test
    fun `no new download while swap is nearly used up`() {
        val policy = AutoSpeedupPolicy(4, pieceBytes = 16L * mb)
        assertEquals(1, policy.play(60, 30_000, roomMb = 500, swapLow = true))
        assertEquals(listOf("held downloads=1 swap low"), log.filter { "swap" in it })
        assertEquals(2, policy.play(1, 30_000, roomMb = 500))
    }

    @Test fun `verified headroom allows one step with low swap and no gain still rolls back`() {
        val policy = AutoSpeedupPolicy(8, 8L * mb)
        assertEquals(2, policy.play(9, 800, roomMb = 500, swapLow = true, memoryHealthy = true, fileMbps = 83))
        assertEquals(1, policy.play(35, 800, roomMb = 500, swapLow = true, memoryHealthy = true, fileMbps = 83))
        assertEquals(true, log.any { "no gain" in it })
    }

    @Test fun `low swap still blocks a trial without sufficient actual headroom`() {
        val policy = AutoSpeedupPolicy(8, 8L * mb)
        assertEquals(1, policy.play(20, 800, roomMb = 20, swapLow = true, memoryHealthy = true))
        assertEquals(2, policy.play(1, 800, roomMb = 500, swapLow = true, memoryHealthy = true))
    }

    @Test fun `actual pressure overrides healthy swap promotion and recovers only after memory block`() {
        val policy = AutoSpeedupPolicy(8, 8L * mb)
        assertEquals(2, policy.play(9, 800, roomMb = 500, swapLow = true, memoryHealthy = true))
        assertEquals(1, policy.play(3, 800, roomMb = 500, swapLow = true, memoryHealthy = true, memoryShort = true))
        assertEquals(1, policy.play(5, 800, roomMb = 500, swapLow = true, memoryHealthy = true))
        assertEquals(2, policy.play(11, 800, roomMb = 500, swapLow = true, memoryHealthy = true))
    }

    @Test
    fun `low swap keeps the downloads already running`() {
        val policy = AutoSpeedupPolicy(4, pieceBytes = 16L * mb)
        policy.play(9, 80_000, roomMb = 500)
        assertEquals(2, policy.play(11, 100_000, roomMb = 500))
        assertEquals(2, policy.play(30, 100_000, roomMb = 500, swapLow = true))
        assertEquals(3, policy.play(1, 100_000, roomMb = 500))
    }

    @Test
    fun `a 4K remux starts on three downloads on boxes with 3 GB or more`() {
        assertEquals(3, AutoSpeedupPolicy(6, 16L * mb).play(9, 30_000, fileMbps = 80))
        assertEquals(listOf("downloads 1->3 start heavy fileKbps=80000"), log)
        assertEquals(3, AutoSpeedupPolicy(5, 16L * mb).play(9, 30_000, fileMbps = 60))
    }

    @Test
    fun `a lighter remux starts on two`() {
        assertEquals(2, AutoSpeedupPolicy(6, 16L * mb).play(9, 30_000, fileMbps = 50))
        assertEquals(2, AutoSpeedupPolicy(5, 16L * mb).play(9, 30_000, fileMbps = 40))
    }

    @Test
    fun `a 2 GB box starts a remux on two`() {
        assertEquals(2, AutoSpeedupPolicy(4, 16L * mb).play(9, 30_000, fileMbps = 80))
        assertEquals(2, AutoSpeedupPolicy(4, 16L * mb).play(9, 30_000, fileMbps = 45))
    }

    @Test
    fun `1080p and streaming 4K start on one`() {
        val policy = AutoSpeedupPolicy(6, 16L * mb)
        assertEquals(1, policy.play(60, 60_000, aheadPerSecondMs = 200, fileMbps = 25))
        assertEquals(1, AutoSpeedupPolicy(6, 16L * mb).play(1, 30_000, fileMbps = 39))
    }

    @Test
    fun `an unknown bitrate starts on one`() {
        assertEquals(1, AutoSpeedupPolicy(6, 16L * mb).play(5, 30_000, aheadPerSecondMs = 500))
    }

    @Test
    fun `the start never goes above three`() {
        for (max in 5..6) assertEquals(3, AutoSpeedupPolicy.startDownloads(200_000_000L, max))
        assertEquals(2, AutoSpeedupPolicy.startDownloads(200_000_000L, 4))
        assertEquals(2, AutoSpeedupPolicy.startDownloads(200_000_000L, 4, 16L * mb))
        assertEquals(2, AutoSpeedupPolicy.startDownloads(200_000_000L, 2))
        assertEquals(1, AutoSpeedupPolicy.startDownloads(200_000_000L, 1))
    }

    @Test
    fun `the start fits the free memory`() {
        // Three downloads hold four 16 MB pieces, two hold three.
        assertEquals(2, AutoSpeedupPolicy(6, 16L * mb).play(9, 30_000, roomMb = 50, fileMbps = 80))
        assertEquals(1, AutoSpeedupPolicy(6, 16L * mb).play(9, 30_000, roomMb = 40, fileMbps = 80, aheadPerSecondMs = 500))
    }

    @Test
    fun `low swap holds the start until it recovers`() {
        val policy = AutoSpeedupPolicy(6, 16L * mb)
        assertEquals(1, policy.play(9, 30_000, aheadPerSecondMs = 500, swapLow = true, fileMbps = 80))
        assertEquals(3, policy.play(1, 30_000, aheadPerSecondMs = 500, fileMbps = 80))
    }

    @Test
    fun `start downloads that help are kept`() {
        val policy = AutoSpeedupPolicy(6, 16L * mb)
        policy.play(8, 40_000, aheadPerSecondMs = 500)
        assertEquals(3, policy.play(1, 40_000, fileMbps = 80))
        assertEquals(3, policy.play(11, 60_000, fileMbps = 80))
    }

    @Test
    fun `start downloads that do not help are handed back and the start is not repeated`() {
        val policy = AutoSpeedupPolicy(6, 16L * mb)
        policy.play(8, 40_000, aheadPerSecondMs = 500)
        assertEquals(2, policy.play(1, 40_000, fileMbps = 50))
        assertEquals(1, policy.play(11, 42_000, fileMbps = 50))
        assertEquals(true, log.last().startsWith("downloads 2->1 no gain"))
        assertEquals(1, policy.play(60, 42_000, aheadPerSecondMs = 2_000, fileMbps = 50))
    }

    @Test
    fun `after a start that did not help a film running short climbs the usual way`() {
        val policy = AutoSpeedupPolicy(6, 16L * mb)
        policy.play(8, 40_000, aheadPerSecondMs = 500)
        policy.play(1, 40_000, fileMbps = 50)
        assertEquals(1, policy.play(11, 42_000, fileMbps = 50))
        assertEquals(2, policy.play(3, 42_000, fileMbps = 50))
        assertEquals(true, log.last().startsWith("downloads 1->2 trial"))
    }

    @Test
    fun `a remux start stays even below the film's bitrate, one download being slower still`() {
        val fast = AutoSpeedupPolicy(6, 16L * mb)
        assertEquals(3, fast.play(14, 90_000, fileMbps = 80, aheadPerSecondMs = 1_000))
        assertEquals(true, log.any { it.startsWith("kept downloads=3") })
        val slow = AutoSpeedupPolicy(6, 16L * mb)
        assertEquals(3, slow.play(14, 50_000, fileMbps = 80, aheadPerSecondMs = 1_000))
    }

    @Test
    fun `an early try with little buffer left is judged sooner`() {
        val early = AutoSpeedupPolicy(3)
        ahead = 2_000L
        early.play(9, 30_000)
        assertEquals(1, early.play(8, 30_000))
        // The same with a normal buffer is still running its 10 s try.
        now = 0L
        bytes = 0L
        ahead = 6_000L
        val normal = AutoSpeedupPolicy(3)
        normal.play(9, 30_000)
        assertEquals(2, normal.play(8, 30_000))
    }

    @Test
    fun `the swap hold is logged again after swap recovers`() {
        val policy = AutoSpeedupPolicy(4, pieceBytes = 16L * mb)
        policy.play(20, 30_000, roomMb = -60, swapLow = true)
        assertEquals(emptyList<String>(), log.filter { "swap" in it })
        policy.play(5, 30_000, roomMb = 500, swapLow = true)
        policy.play(1, 30_000, roomMb = -60)
        policy.play(5, 30_000, roomMb = 500, swapLow = true)
        assertEquals(listOf("held downloads=1 swap low", "held downloads=1 swap low"), log.filter { "swap" in it })
    }

    /** Starts a 70 Mbit/s film on two downloads, fills the buffer and hands one back as comfortable. */
    private fun AutoSpeedupPolicy.startFillAndDrop() {
        assertEquals(2, play(9, 250_000, roomMb = 500, fileMbps = 70))
        assertEquals(2, play(11, 250_000, roomMb = 500, fileMbps = 70, aheadPerSecondMs = 2_000))
        ahead = 40_000L
        assertEquals(1, play(65, 60_000, loading = false, roomMb = 500, fileMbps = 70))
        assertEquals(true, log.last().startsWith("downloads 2->1 comfortable"))
        ahead = 5_000L
    }

    @Test
    fun `a film running short after the buffer filled adds a download using the buffer's idle memory`() {
        val policy = AutoSpeedupPolicy(4, pieceBytes = 16L * mb)
        policy.startFillAndDrop()
        assertEquals(2, policy.play(9, 40_000, roomMb = 30, idleMb = 100, fileMbps = 70))
        assertEquals(true, log.last().startsWith("downloads 1->2 trial"))
    }

    @Test
    fun `no download is added when free and idle memory together are still short`() {
        val policy = AutoSpeedupPolicy(4, pieceBytes = 16L * mb)
        policy.startFillAndDrop()
        log.clear()
        assertEquals(1, policy.play(60, 40_000, roomMb = 30, idleMb = 10, fileMbps = 70))
        assertEquals(listOf("held downloads=1 roomMb=30 idleMb=10 needMb=48 blockedS=0 userBudget=false"), log)
    }

    @Test
    fun `the start does not count the buffer's idle memory`() {
        assertEquals(1, AutoSpeedupPolicy(6, 16L * mb).play(9, 30_000, roomMb = 40, idleMb = 500, fileMbps = 80, aheadPerSecondMs = 500))
    }

    @Test
    fun `a held download is logged once per change of reason`() {
        val policy = AutoSpeedupPolicy(3)
        policy.play(9, 30_000)
        assertEquals(1, policy.play(11, 32_000))
        log.clear()
        assertEquals(1, policy.play(20, 30_000))
        assertEquals(1, log.size)
        assertEquals(true, log.single().startsWith("held downloads=1 roomMb="))
        assertEquals(true, log.single().contains("blockedS="))
        log.clear()
        assertEquals(1, policy.play(5, 30_000))
        assertEquals(emptyList<String>(), log)
    }

    @Test
    fun `with the user's own buffer target a download is added and kept without checking free memory`() {
        val policy = AutoSpeedupPolicy(4, pieceBytes = 16L * mb)
        assertEquals(2, policy.play(9, 30_000, roomMb = -60, userBudget = true))
        assertEquals(true, log.last().startsWith("downloads 1->2 trial"))
        assertEquals(true, log.last().endsWith("userBudget=true"))
        assertEquals(2, policy.play(11, 36_000, roomMb = -60, userBudget = true))
        assertEquals(2, policy.play(30, 36_000, roomMb = -60, userBudget = true))
    }

    @Test
    fun `without the user's own buffer target the same box hands the download back`() {
        val policy = AutoSpeedupPolicy(4, pieceBytes = 16L * mb)
        assertEquals(2, policy.play(9, 30_000, roomMb = 500))
        assertEquals(1, policy.play(3, 36_000, roomMb = -60))
        assertEquals(true, log.last().startsWith("downloads 2->1 memory low"))
    }

    @Test
    fun `with the user's own buffer target memory short still drops to one`() {
        val policy = AutoSpeedupPolicy(4, pieceBytes = 16L * mb)
        assertEquals(2, policy.play(9, 30_000, roomMb = -60, userBudget = true))
        assertEquals(1, policy.play(3, 36_000, roomMb = -60, memoryShort = true, userBudget = true))
        assertEquals(1, policy.play(30, 30_000, roomMb = -60, userBudget = true))
    }

    @Test
    fun `memory short hands downloads back one at a time`() {
        val policy = AutoSpeedupPolicy(6, 8L * mb, smallBox = true)
        policy.preset(4)
        policy.play(12, 150_000, roomMb = 500, fileMbps = 96, aheadPerSecondMs = 1_000)
        assertEquals(3, policy.play(1, 150_000, roomMb = 500, memoryShort = true, fileMbps = 96))
        assertEquals(2, policy.play(2, 150_000, roomMb = 500, memoryShort = true, fileMbps = 96))
    }

    @Test
    fun `with the user's own buffer target low swap still holds a download back`() {
        val policy = AutoSpeedupPolicy(4, pieceBytes = 16L * mb)
        assertEquals(1, policy.play(60, 30_000, roomMb = -60, swapLow = true, userBudget = true))
        assertEquals(listOf("held downloads=1 swap low"), log)
    }

    @Test
    fun `with the user's own buffer target the start does not check free memory`() {
        assertEquals(3, AutoSpeedupPolicy(6, 16L * mb).play(9, 30_000, roomMb = 40, fileMbps = 80, userBudget = true))
        assertEquals(listOf("downloads 1->3 start heavy fileKbps=80000 userBudget=true"), log)
    }

    @Test
    fun `a remux starts on several at once, a lighter film measures one download first`() {
        assertEquals(2, AutoSpeedupPolicy(4, 16L * mb).play(1, 0, roomMb = 500, fileMbps = 90))
        assertEquals(listOf("downloads 1->2 start heavy fileKbps=90000"), log)
        // 50 Mbit/s: one download carrying 1.3 x the film's rate is enough.
        log.clear()
        val fast = AutoSpeedupPolicy(4, 16L * mb)
        assertEquals(1, fast.play(1, 0, roomMb = 500, fileMbps = 50))
        assertEquals(1, fast.play(8, 150_000, roomMb = 500, fileMbps = 50, aheadPerSecondMs = 500))
        assertEquals(listOf("start not needed fileKbps=50000 singleKbps=150000 loading=100%"), log)
        log.clear()
        val slow = AutoSpeedupPolicy(4, 16L * mb)
        assertEquals(1, slow.play(1, 0, roomMb = 500, fileMbps = 50))
        assertEquals(2, slow.play(8, 55_000, roomMb = 500, fileMbps = 50))
        assertEquals(listOf("downloads 1->2 start fileKbps=50000 singleKbps=55000"), log)
        log.clear()
        val resting = AutoSpeedupPolicy(4, 16L * mb)
        assertEquals(1, resting.play(9, 40_000, loading = false, roomMb = 500, fileMbps = 50))
        assertEquals(true, log.single().startsWith("start not needed"))
    }

    @Test
    fun `a comfortable buffer never hands back to one download that is too slow for the film`() {
        val policy = AutoSpeedupPolicy(4, 16L * mb)
        assertEquals(2, policy.play(20, 150_000, roomMb = 500, fileMbps = 90, maxBufferMs = 12_000, aheadPerSecondMs = 1_000))
        ahead = 11_500L
        assertEquals(2, policy.play(120, 150_000, loading = false, bufferFull = true, roomMb = 500, fileMbps = 90,
            maxBufferMs = 12_000))
        assertEquals(emptyList<String>(), log.filter { "->1" in it })
    }

    @Test
    fun `a fast link hands the downloads back at a 12 s max buffer held short by memory`() {
        // 12 s Max buffer, but the pieces the downloads hold cap the buffer at about 9.5 s.
        val policy = AutoSpeedupPolicy(4, 16L * mb)
        assertEquals(2, policy.play(9, 300_000, roomMb = 500, fileMbps = 90, maxBufferMs = 12_000, aheadPerSecondMs = 1_000))
        assertEquals(2, policy.play(11, 300_000, roomMb = 500, fileMbps = 90, maxBufferMs = 12_000, aheadPerSecondMs = 1_000))
        ahead = 9_500L
        assertEquals(2, policy.play(50, 150_000, loading = false, bufferFull = true, roomMb = 500, fileMbps = 90,
            maxBufferMs = 12_000))
        assertEquals(1, policy.play(15, 150_000, loading = false, bufferFull = true, roomMb = 500, fileMbps = 90,
            maxBufferMs = 12_000))
        assertEquals(true, log.last().startsWith("downloads 2->1 comfortable"))
    }

    @Test
    fun `a buffer at the user's short Max buffer with a resting loader hands the downloads back`() {
        val policy = AutoSpeedupPolicy(4, 16L * mb)
        policy.play(9, 300_000, roomMb = 500, fileMbps = 90, maxBufferMs = 8_000, aheadPerSecondMs = 1_000)
        policy.play(11, 300_000, roomMb = 500, fileMbps = 90, maxBufferMs = 8_000, aheadPerSecondMs = 1_000)
        ahead = 7_500L
        assertEquals(1, policy.play(65, 150_000, loading = false, roomMb = 500, fileMbps = 90, maxBufferMs = 8_000))
    }

    @Test
    fun `a slow link still adds a download and keeps it`() {
        val policy = AutoSpeedupPolicy(4, 16L * mb)
        assertEquals(2, policy.play(9, 60_000, roomMb = 500, fileMbps = 90, maxBufferMs = 12_000, aheadPerSecondMs = 600))
        assertEquals(2, policy.play(11, 80_000, roomMb = 500, fileMbps = 90, maxBufferMs = 12_000, aheadPerSecondMs = 600))
        // Short of buffer with the loader busy all the time: never handed back.
        ahead = 4_000L
        assertEquals(true, policy.play(120, 80_000, roomMb = 500, fileMbps = 90, maxBufferMs = 12_000) >= 2)
        assertEquals(emptyList<String>(), log.filter { "->1" in it })
    }

    @Test
    fun `running short after a hand-back at a full buffer adds a download back for the film`() {
        val policy = AutoSpeedupPolicy(4, 16L * mb)
        policy.play(9, 300_000, roomMb = 500, fileMbps = 90, maxBufferMs = 12_000, aheadPerSecondMs = 1_000)
        policy.play(11, 300_000, roomMb = 500, fileMbps = 90, maxBufferMs = 12_000, aheadPerSecondMs = 1_000)
        ahead = 9_500L
        assertEquals(1, policy.play(65, 150_000, loading = false, bufferFull = true, roomMb = 500, fileMbps = 90,
            maxBufferMs = 12_000))
        ahead = 4_000L
        assertEquals(2, policy.play(9, 60_000, roomMb = 500, fileMbps = 90, maxBufferMs = 12_000))
        assertEquals(true, log.last().startsWith("downloads 1->2 trial"))
        assertEquals(2, policy.play(11, 80_000, roomMb = 500, fileMbps = 90, maxBufferMs = 12_000))
        ahead = 9_500L
        assertEquals(2, policy.play(120, 150_000, loading = false, bufferFull = true, roomMb = 500, fileMbps = 90,
            maxBufferMs = 12_000))
    }

    @Test
    fun `a memory warning with room left does not stop the extra downloads`() {
        val mb = 1024L * 1024L
        assertEquals(false, AutoSpeedupPolicy.memoryShort(warned = true, warnedCritical = true, roomBytes = 150 * mb, lowMemory = false))
        assertEquals(false, AutoSpeedupPolicy.memoryShort(warned = true, warnedCritical = false, roomBytes = -10 * mb, lowMemory = false))
        assertEquals(false, AutoSpeedupPolicy.memoryShort(warned = false, warnedCritical = false, roomBytes = -10 * mb, lowMemory = false))
    }

    @Test
    fun `memory is short past the box's own line, or close to it when Android says critical`() {
        val mb = 1024L * 1024L
        assertEquals(true, AutoSpeedupPolicy.memoryShort(warned = false, warnedCritical = false, roomBytes = -30 * mb, lowMemory = false))
        assertEquals(true, AutoSpeedupPolicy.memoryShort(warned = true, warnedCritical = true, roomBytes = -10 * mb, lowMemory = false))
        assertEquals(true, AutoSpeedupPolicy.memoryShort(warned = null, warnedCritical = false, roomBytes = 500 * mb, lowMemory = true))
        assertEquals(false, AutoSpeedupPolicy.memoryShort(warned = null, warnedCritical = false, roomBytes = -120 * mb, lowMemory = false))
    }

    @Test
    fun `read-ahead grows two pieces at a time with free memory and shrinks first when it runs low`() {
        val mb = 1024L * 1024L
        val piece = 8L * mb
        assertEquals(0, AutoSpeedupPolicy.readAheadPieces(0, 500 * mb, piece, 1))
        assertEquals(2, AutoSpeedupPolicy.readAheadPieces(0, 81 * mb, piece, 3))
        assertEquals(1, AutoSpeedupPolicy.readAheadPieces(0, 34 * mb, piece, 3))
        assertEquals(8, AutoSpeedupPolicy.readAheadPieces(7, 500 * mb, piece, 6))
        assertEquals(9, AutoSpeedupPolicy.readAheadPieces(8, 500 * mb, piece, 3))
        assertEquals(4, AutoSpeedupPolicy.readAheadPieces(6, 10 * mb, piece, 3))
        assertEquals(0, AutoSpeedupPolicy.readAheadPieces(3, -40 * mb, piece, 3))
        assertEquals(5, AutoSpeedupPolicy.readAheadPieces(4, 500 * mb, 16L * mb, 2))
    }

    @Test
    fun `a 2 GB box starts a remux on five small downloads`() {
        val mb = 1024L * 1024L
        assertEquals(5, AutoSpeedupPolicy.startDownloads(90_000_000L, 6, 8L * mb, smallBox = true))
        assertEquals(2, AutoSpeedupPolicy.startDownloads(50_000_000L, 6, 8L * mb, smallBox = true))
        assertEquals(2, AutoSpeedupPolicy.startDownloads(90_000_000L, 6, 16L * mb, smallBox = true))
        assertEquals(3, AutoSpeedupPolicy.startDownloads(90_000_000L, 6, 16L * mb, smallBox = false))
    }

    @Test
    fun `a 2 GB box starts a remux on as many 8 MB downloads as it may, holding less than two 16 MB ones`() {
        assertEquals(4, AutoSpeedupPolicy.startDownloads(90_000_000L, 4, 8L * mb))
        assertEquals(2, AutoSpeedupPolicy.startDownloads(50_000_000L, 4, 8L * mb))
        assertEquals(true, AutoSpeedupPolicy.lentBytes(3, 8L * mb) < AutoSpeedupPolicy.lentBytes(2, 16L * mb))
    }

    @Test
    fun `a guessed remux runs its start downloads from the first sample and keeps them`() {
        val policy = AutoSpeedupPolicy(6, 8L * mb, smallBox = true)
        policy.preset(3)
        assertEquals(3, policy.downloads)
        assertEquals(3, policy.play(14, 100_000, roomMb = 500, fileMbps = 96, aheadPerSecondMs = 1_000))
        assertEquals(true, log.any { it.startsWith("kept downloads=3") })
    }

    @Test
    fun `free memory just under the margin keeps the downloads a remux needs`() {
        val policy = AutoSpeedupPolicy(6, 8L * mb, smallBox = true)
        policy.preset(3)
        policy.play(12, 150_000, roomMb = 500, fileMbps = 96, aheadPerSecondMs = 1_000)
        assertEquals(2, policy.play(10, 150_000, roomMb = -3, fileMbps = 96))
        assertEquals(true, log.none { "->1" in it })
    }

    @Test
    fun `an unmeasured remux keeps two downloads when the buffer is comfortable`() {
        val policy = AutoSpeedupPolicy(6, 8L * mb, smallBox = true)
        policy.preset(3)
        // Memory short cancels the first measurement.
        assertEquals(2, policy.play(1, 150_000, roomMb = 500, memoryShort = true, fileMbps = 96))
        ahead = 11_500L
        assertEquals(2, policy.play(120, 150_000, loading = false, bufferFull = true, roomMb = 500, fileMbps = 96,
            maxBufferMs = 12_000))
        assertEquals(true, log.none { "->1" in it })
    }

    @Test
    fun `read-ahead leaves generating thumbnails their memory floor and returns to the normal rule after`() {
        val piece = 8L * mb
        val floor = 235L * mb
        // Fire Stick: 200 MB available, 115 MB above Android's line and the margin.
        val room = AutoSpeedupPolicy.readAheadRoom(115L * mb, 200L * mb, floor)
        assertEquals(-35L * mb, room)
        assertEquals(0, AutoSpeedupPolicy.readAheadPieces(6, room, piece, 3))
        assertEquals(8, AutoSpeedupPolicy.readAheadPieces(6, 115L * mb, piece, 3))
        // Well above the floor the normal rule is the tighter one.
        assertEquals(115L * mb, AutoSpeedupPolicy.readAheadRoom(115L * mb, 500L * mb, floor))
        // No session generating, or MemAvailable unknown.
        assertEquals(115L * mb, AutoSpeedupPolicy.readAheadRoom(115L * mb, 200L * mb, 0L))
        assertEquals(115L * mb, AutoSpeedupPolicy.readAheadRoom(115L * mb, -1L, floor))
        // Read-ahead stops 25 MB above the floor: 268 MB available leaves room for one more piece.
        val near = AutoSpeedupPolicy.readAheadRoom(Long.MAX_VALUE, 268L * mb, floor)
        assertEquals(1, AutoSpeedupPolicy.readAheadPieces(0, near, piece, 3))
    }
    @Test
    fun `a known rate per download starts the film on what carries it with a margin`() {
        val mb = 1024L * 1024L
        assertEquals(4, AutoSpeedupPolicy.startDownloads(90_000_000L, 10, 16L * mb, false, 30_000_000L / 8))
        assertEquals(6, AutoSpeedupPolicy.startDownloads(90_000_000L, 10, 16L * mb, false, 20_000_000L / 8))
        assertEquals(10, AutoSpeedupPolicy.startDownloads(90_000_000L, 10, 16L * mb, false, 5_000_000L / 8))
        assertEquals(1, AutoSpeedupPolicy.startDownloads(15_000_000L, 10, 8L * mb, false, 100_000_000L / 8))
    }

    @Test
    fun `a 2 GB box with a known rate still keeps the start within its memory`() {
        val mb = 1024L * 1024L
        assertEquals(5, AutoSpeedupPolicy.startDownloads(90_000_000L, 6, 8L * mb, true, 15_000_000L / 8))
        assertEquals(2, AutoSpeedupPolicy.startDownloads(90_000_000L, 6, 16L * mb, true, 15_000_000L / 8))
    }

    @Test
    fun `the read-ahead follows the box's own cap`() {
        val mb = 1024L * 1024L
        assertEquals(12, AutoSpeedupPolicy.readAheadPieces(10, 500 * mb, 8L * mb, 6, 256L * mb))
        assertEquals(8, AutoSpeedupPolicy.readAheadPieces(8, 500 * mb, 8L * mb, 6))
    }
    @Test fun `high bitrate verified memory starts at four even with low swap`() {
        val policy=AutoSpeedupPolicy(8,8*mb)
        policy.onSample(AutoSpeedupPolicy.Sample(1000,0,true,0,0, fileBitrate=83_000_000,
            swapLow=true,memoryHealthy=true,roomBytes=300*mb,bodyReaders=1))
        assertEquals(4,policy.downloads)
    }
    @Test fun `short supply keeps modest gain and can explore beyond six`() {
        val policy=AutoSpeedupPolicy(8,8*mb)
        policy.preset(5)
        var n=0L
        for(t in 0..90) {
            n+=if(policy.downloads<=5) 5_000_000L else 5_500_000L
            policy.onSample(AutoSpeedupPolicy.Sample(t*1000L,2000,true,0,n,
                fileBitrate=83_000_000,memoryHealthy=true,roomBytes=300*mb,
                bodyReaders=policy.downloads))
        }
        assertEquals(8,policy.downloads)
    }
    @Test fun `unexecuted target is not mistaken for failed network gain`() {
        val policy=AutoSpeedupPolicy(8,8*mb)
        policy.preset(5)
        for(t in 0..60) policy.onSample(AutoSpeedupPolicy.Sample(t*1000L,2000,true,0,t*1_000_000L,
            fileBitrate=83_000_000,memoryHealthy=true,roomBytes=300*mb,bodyReaders=1,admissionLimited=true))
        assertEquals(5,policy.downloads)
        assertEquals("held effective_execution_insufficient window=target_not_executed",policy.diagnosticLimit)
    }

    @Test fun `small budget retains single source instead of waiting for an unadmittable chunk`() {
        assertEquals(1,AutoSpeedupPolicy.budgetConnectionCap(50*mb,8*mb,8))
        assertEquals(1,AutoSpeedupPolicy.budgetConnectionCap(65*mb,8*mb,8))
        assertEquals(2,AutoSpeedupPolicy.budgetConnectionCap(74*mb,8*mb,8))
        assertEquals(8,AutoSpeedupPolicy.budgetConnectionCap(148*mb,8*mb,8))
    }

    @Test fun `normal chunk turnover produces comparable kept trials`() {
        val policy=AutoSpeedupPolicy(8,8*mb)
        policy.preset(5)
        val decisions=mutableSetOf<String>()
        for(t in 0..100) {
            policy.onSample(AutoSpeedupPolicy.Sample(t*1000L,2000,true,0,t*5_000_000L,
                fileBitrate=83_000_000,memoryHealthy=true,roomBytes=300*mb,
                bodyReaders=policy.downloads-if(t%4==0)1 else 0))
            policy.lastChange?.let { decisions.add(it) }
        }
        assertEquals(8,policy.downloads)
        assertEquals(true,decisions.count {it.startsWith("kept downloads=")}>=2)
    }

}
