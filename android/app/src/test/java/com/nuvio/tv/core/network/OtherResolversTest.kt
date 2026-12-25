package com.nuvio.tv.core.network

import okhttp3.Dns
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.SocketTimeoutException
import java.util.concurrent.atomic.AtomicInteger

class OtherResolversTest {
    private val host = "dl-pc-zb.drive.quark.cn"
    private fun ip(text: String) = InetAddress.getByName(text)
    private val bad = (48..53).map { ip("220.113.153.$it") }
    private val asked = AtomicInteger()
    private val dns = IPv4FirstDns(object : Dns { override fun lookup(hostname: String) = bad }, 2)
    private fun fail(a: InetAddress) = UnreachableAddresses.connectFailed(InetSocketAddress(a, 443),
        SocketTimeoutException("failed to connect"), UnreachableAddresses.SHORT_TTL)
    @Before fun setup() {
        UnreachableAddresses.clear(); OtherResolvers.clear()
        UnreachableAddresses.online = { true }
        OtherResolvers.ask = { server, _ -> asked.incrementAndGet(); if (server == "1.1.1.1") listOf(ip("210.38.3.50"), ip("210.38.3.53")) else emptyList() }
    }
    @After fun teardown() { UnreachableAddresses.clear(); OtherResolvers.clear(); UnreachableAddresses.online = { NetworkWatch.online } }

    @Test fun anotherGroupIsNamedOnceTwoServersOfTheOnlyOneDoNotConnect() {
        assertEquals(bad.take(2), dns.lookup(host))
        fail(bad[0])
        dns.lookup(host)
        assertEquals("one server says nothing about its group", 0, asked.get())
        fail(bad[1])
        assertEquals(setOf("210.38.3.50", "210.38.3.53"), dns.lookup(host).map { it.hostAddress }.toSet())
        assertEquals(4, asked.get())
        dns.lookup(host)
        assertEquals("kept for a minute", 4, asked.get())
        // One of them works: nobody is asked any more.
        UnreachableAddresses.connected(InetSocketAddress(ip("210.38.3.50"), 443))
        assertEquals("210.38.3.50", dns.lookup(host)[0].hostAddress)
        assertEquals(4, asked.get())
    }
    @Test fun anotherGroupIsNamedWhenTheOnlyOneConnectsButDoesNotDeliver() {
        for (a in bad.take(2)) UnreachableAddresses.connected(InetSocketAddress(a, 443))
        dns.lookup(host)
        assertEquals(0, asked.get())
        UnreachableAddresses.avoid(InetSocketAddress(bad[0], 443))
        assertEquals(setOf("210.38.3.50", "210.38.3.53"), dns.lookup(host).map { it.hostAddress }.toSet())
    }
    @Test fun otherHostsAreNeverAskedAbout() {
        val other = IPv4FirstDns(object : Dns { override fun lookup(hostname: String) = bad }, 2)
        bad.forEach(::fail)
        assertEquals(2, other.lookup("cdn.example.com").size)
        assertEquals(0, asked.get())
    }
    @Test fun noAnswerLeavesTheUsualServers() {
        OtherResolvers.ask = { _, _ -> throw SocketTimeoutException() }
        bad.forEach(::fail)
        assertEquals(bad.take(2), dns.lookup(host))
    }
    @Test fun aReplyIsRead() {
        val q = OtherResolvers.question(0x1234, "a.quark.cn")
        val reply = q.copyOf().also { it[2] = 0x81.toByte(); it[3] = 0x80.toByte(); it[7] = 2 } +
            byteArrayOf(0xc0.toByte(), 12, 0, 5, 0, 1, 0, 0, 0, 60, 0, 2, 0xc0.toByte(), 12) +
            byteArrayOf(0xc0.toByte(), 12, 0, 1, 0, 1, 0, 0, 0, 60, 0, 4, 1, 2, 3, 4)
        assertEquals(listOf("1.2.3.4"), OtherResolvers.answers(reply, 0x1234, "a.quark.cn").map { it.hostAddress })
        assertTrue(OtherResolvers.answers(reply, 1, "a.quark.cn").isEmpty())
        assertTrue(OtherResolvers.answers(reply.copyOf(40), 0x1234, "a.quark.cn").isEmpty())
    }
}
