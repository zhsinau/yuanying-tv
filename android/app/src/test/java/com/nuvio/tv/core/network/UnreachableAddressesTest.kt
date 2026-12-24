package com.nuvio.tv.core.network

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Before
import org.junit.Test
import java.io.IOException
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.SocketTimeoutException

class UnreachableAddressesTest {
    private var clock = 1_000L
    private val bad = InetAddress.getByAddress(byteArrayOf(192.toByte(), 0, 2, 20))
    private val other = InetAddress.getByAddress(byteArrayOf(192.toByte(), 0, 2, 21))
    private val good = InetAddress.getByAddress(byteArrayOf(198.toByte(), 51, 100, 97))
    private fun timeout() = SocketTimeoutException("failed to connect to /192.0.2.20 (port 443) after 6000ms")

    private var up = true
    @Before fun setUp() { UnreachableAddresses.clear(); UnreachableAddresses.now = { clock }; UnreachableAddresses.online = { up } }
    @After fun tearDown() {
        UnreachableAddresses.clear(); UnreachableAddresses.now = { System.currentTimeMillis() }; UnreachableAddresses.online = { NetworkWatch.online }
    }

    @Test fun aServerThatNeverConnectsIsSkippedForADay() {
        UnreachableAddresses.connectFailed(InetSocketAddress(bad, 443), timeout())
        assertEquals(listOf(good), UnreachableAddresses.filter(listOf(bad, good)))
        clock += UnreachableAddresses.TTL + 1
        assertEquals(listOf(bad, good), UnreachableAddresses.filter(listOf(bad, good)))
    }

    @Test fun onlyAConnectTimeoutCounts() {
        UnreachableAddresses.connectFailed(InetSocketAddress(bad, 443), IOException("Canceled"))
        UnreachableAddresses.connectFailed(InetSocketAddress(bad, 443), SocketTimeoutException("timeout"))
        assertEquals(listOf(bad, good), UnreachableAddresses.filter(listOf(bad, good)))
    }

    @Test fun everyAddressListedReturnsThemAll() {
        UnreachableAddresses.connectFailed(InetSocketAddress(bad, 443), timeout())
        assertEquals(listOf(bad), UnreachableAddresses.filter(listOf(bad)))
    }

    @Test fun anOutageUndoesOnlyItsOwnRecords() {
        UnreachableAddresses.connectFailed(InetSocketAddress(bad, 443), timeout())
        clock += 60_000
        val round = clock
        UnreachableAddresses.connectFailed(InetSocketAddress(other, 443), timeout())
        assertEquals(1, UnreachableAddresses.forgetSince(round))
        assertEquals(listOf(other, good), UnreachableAddresses.filter(listOf(bad, other, good)))
    }

    @Test fun serversThatConnectedGoFirstAndTakeTurns() {
        val second = InetAddress.getByAddress(byteArrayOf(198.toByte(), 51, 100, 98))
        UnreachableAddresses.arrange("h", listOf(good, second))
        UnreachableAddresses.connected(InetSocketAddress(good, 443)); UnreachableAddresses.connected(InetSocketAddress(second, 443))
        // The name moved to another group: the working ones still lead, and one new one follows.
        assertEquals(listOf(good, bad, second, other), UnreachableAddresses.arrange("h", listOf(bad, other)))
        assertEquals(listOf(second, bad, good, other), UnreachableAddresses.arrange("h", listOf(bad, other)))
        // Never offered for a host that did not name them.
        assertEquals(listOf(bad, other), UnreachableAddresses.arrange("else", listOf(bad, other)))
        clock += UnreachableAddresses.GOOD_FOR
        assertEquals(listOf(bad, other), UnreachableAddresses.arrange("h", listOf(bad, other)))
    }

    @Test fun aServerThatLeftARequestHangingYieldsForAWhile() {
        UnreachableAddresses.arrange("h", listOf(good, other))
        UnreachableAddresses.connected(InetSocketAddress(good, 443)); UnreachableAddresses.connected(InetSocketAddress(other, 443))
        UnreachableAddresses.avoid(InetSocketAddress(good, 443))
        repeat(3) { assertEquals(listOf(other, bad, good), UnreachableAddresses.arrange("h", listOf(bad))) }
        clock += UnreachableAddresses.AVOID_FOR
        assertEquals(setOf(good, other), UnreachableAddresses.arrange("h", listOf(bad)).filter { it != bad }.toSet())
    }

    @Test fun aServerThatStopsConnectingLosesItsPlaceForHalfAnHour() {
        UnreachableAddresses.arrange("h", listOf(good))
        UnreachableAddresses.connected(InetSocketAddress(good, 443))
        UnreachableAddresses.connectFailed(InetSocketAddress(good, 443), timeout(), UnreachableAddresses.SHORT_TTL)
        assertEquals(false, UnreachableAddresses.hasGood("h"))
        assertEquals(true, UnreachableAddresses.needsPatience("h"))
        assertEquals(listOf(bad), UnreachableAddresses.arrange("h", listOf(good, bad)))
        clock += UnreachableAddresses.SHORT_TTL + 1
        assertEquals(listOf(good, bad), UnreachableAddresses.arrange("h", listOf(good, bad)))
        // Connecting after all clears the record at once.
        UnreachableAddresses.connectFailed(InetSocketAddress(good, 443), timeout())
        UnreachableAddresses.connected(InetSocketAddress(good, 443))
        assertEquals(listOf(good, bad), UnreachableAddresses.arrange("h", listOf(bad)))
    }

    @Test fun aHostTheLinkNoLongerUsesFailsAtOnceUnlessAServerWorksThere() {
        UnreachableAddresses.leave("h", "new")
        assertEquals(UnreachableAddresses.HostLeft::class.java, runCatching { UnreachableAddresses.arrange("h", listOf(bad)) }.exceptionOrNull()?.javaClass)
        UnreachableAddresses.connected(InetSocketAddress(good, 443))
        assertEquals(listOf(good, bad), UnreachableAddresses.arrange("h", listOf(bad, good)))
        UnreachableAddresses.leave("new", "back")
        UnreachableAddresses.leave("back", "new")
        assertEquals(listOf(other), UnreachableAddresses.arrange("new", listOf(other)))
    }

    @Test fun nothingIsRecordedWhileAndroidSaysOffline() {
        up = false
        UnreachableAddresses.connectFailed(InetSocketAddress(bad, 443), timeout())
        assertEquals(listOf(bad, good), UnreachableAddresses.filter(listOf(bad, good)))
    }

    private fun at(vararg b: Int) = InetAddress.getByAddress(b.map { it.toByte() }.toByteArray())
    private fun InetAddress.port() = InetSocketAddress(this, 443)

    @Test fun twoHangingServersPutTheirWholeGroupBehindOthers() {
        val group = (19..22).map { at(203, 0, 113, it) }
        UnreachableAddresses.arrange("h", group + good)
        (group + good).forEach { UnreachableAddresses.connected(it.port()) }
        UnreachableAddresses.avoid(group[0].port())
        // One: a short pause for the group, so the next request goes elsewhere.
        assertEquals(good, UnreachableAddresses.arrange("h", group).first())
        clock += UnreachableAddresses.GROUP_PAUSE
        assertEquals(false, (1..4).all { UnreachableAddresses.arrange("h", group).first() == good })
        UnreachableAddresses.avoid(group[1].port())
        clock += UnreachableAddresses.AVOID_FOR
        repeat(4) { assertEquals(good, UnreachableAddresses.arrange("h", group).first()) }
        assertEquals(5, UnreachableAddresses.arrange("h", group).toSet().size)
        clock += UnreachableAddresses.GROUP_AVOID
        assertEquals(false, (1..5).all { UnreachableAddresses.arrange("h", group).first() == good })
    }
    @Test fun withEveryGroupAvoidedAllAreStillOffered() {
        val group = listOf(at(203, 0, 113, 19), at(203, 0, 113, 20))
        UnreachableAddresses.arrange("h", group)
        assertEquals(false, UnreachableAddresses.nothingLeft("h"))
        group.forEach { UnreachableAddresses.connected(it.port()); UnreachableAddresses.avoid(it.port()) }
        assertEquals(true, UnreachableAddresses.nothingLeft("h"))
        assertEquals(false, UnreachableAddresses.hasGood("h"))
        assertEquals(group.toSet(), UnreachableAddresses.arrange("h", group).toSet())
        // A lookup that leads elsewhere is enough.
        assertEquals(good, UnreachableAddresses.arrange("h", listOf(good)).first())
        assertEquals(false, UnreachableAddresses.nothingLeft("h"))
    }
    @Test fun serversSendingDataGoFirstAndTheSecondIsOfAnotherGroup() {
        val sending = at(198, 51, 100, 98); val beside = at(198, 51, 100, 99)
        UnreachableAddresses.arrange("h", listOf(good, sending, beside, other))
        listOf(good, sending, beside, other).forEach { UnreachableAddresses.connected(it.port()) }
        UnreachableAddresses.delivered(sending.port())
        repeat(4) { assertEquals(listOf(sending, other), UnreachableAddresses.arrange("h", listOf(good, beside)).take(2)) }
    }
    @Test fun anOutageAlsoClearsWhatItSaidAboutGroups() {
        val since = clock
        UnreachableAddresses.arrange("h", listOf(bad, other))
        UnreachableAddresses.connectFailed(bad.port(), timeout()); UnreachableAddresses.connectFailed(other.port(), timeout())
        assertEquals(true, UnreachableAddresses.nothingLeft("h"))
        UnreachableAddresses.forgetSince(since)
        assertEquals(false, UnreachableAddresses.nothingLeft("h"))
    }
}
