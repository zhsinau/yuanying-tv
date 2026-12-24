package com.nuvio.tv.ui.screens.player

import org.junit.Assert.*
import org.junit.Test
import java.io.IOException

class LtvVerifyTraceTest {
    @Test fun unusedPhasesAreUnavailableNotZero() {
        val row=LtvVerifyTrace().snapshot(null)
        for(key in listOf("dnsMs","connectMs","tlsMs","headersMs","bodyMs","firstByteMs","queueMs"))
            assertEquals("N/A",row[key])
        assertTrue(row["totalMs"] is Long)
    }
    @Test fun errorsNeverExposeMessagesOrCredentials() {
        val row=LtvVerifyTrace().snapshot(IOException("https://private.invalid/?token=SECRET",IllegalStateException("COOKIE")))
        assertEquals(listOf("IOException","IllegalStateException"),row["errors"])
        assertFalse(row.toString().contains("SECRET"));assertFalse(row.toString().contains("COOKIE"))
    }
    @Test fun actualReadEventsSupplyBodyAndFirstByteWithoutInventingDns() {
        val trace=LtvVerifyTrace();trace.execute();trace.reading();trace.received();trace.readDone()
        val row=trace.snapshot(null)
        assertTrue(row["firstByteMs"] is Long);assertTrue(row["bodyMs"] is Long);assertEquals("N/A",row["dnsMs"])
    }
    @Test fun parallelDnsAttemptsRetainIndependentTimingWithoutExposingUrlKeys() {
        val trace=LtvVerifyTrace()
        val call=okhttp3.OkHttpClient().newCall(okhttp3.Request.Builder().url("https://private.invalid/file?key=secret").build())
        val barrier=java.util.concurrent.CountDownLatch(2)
        val threads=(1..2).map {
            Thread {
                trace.dnsStart(call,"private.invalid")
                barrier.countDown();barrier.await(1,java.util.concurrent.TimeUnit.SECONDS)
                trace.dnsEnd(call,"private.invalid",listOf(java.net.InetAddress.getLoopbackAddress()))
            }.also {it.start()}
        }
        threads.forEach {it.join(2000);assertFalse(it.isAlive)}
        val row=trace.snapshot(null)
        assertEquals(2,(row["dnsMs"] as List<*>).size)
        // The download host is kept on purpose, to tell which server failed.
        assertEquals(listOf("private.invalid"),row["hosts"])
        assertFalse(row.toString().contains("secret"))
    }}
