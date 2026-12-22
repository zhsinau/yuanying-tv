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
    private val bad = InetAddress.getByAddress(byteArrayOf(124, 14, 23, 20))
    private val other = InetAddress.getByAddress(byteArrayOf(124, 14, 23, 21))
    private val good = InetAddress.getByAddress(byteArrayOf(111, 31, 56, 97))
    private fun timeout() = SocketTimeoutException("failed to connect to /124.14.23.20 (port 443) after 6000ms")

    private var up = true
    @Before fun setUp() { UnreachableAddresses.clear(); UnreachableAddresses.now = { clock }; UnreachableAddresses.online = { up } }
    @After fun tearDown() = UnreachableAddresses.clear()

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

    @Test fun nothingIsRecordedWhileAndroidSaysOffline() {
        up = false
        UnreachableAddresses.connectFailed(InetSocketAddress(bad, 443), timeout())
        assertEquals(listOf(bad, good), UnreachableAddresses.filter(listOf(bad, good)))
    }
}
