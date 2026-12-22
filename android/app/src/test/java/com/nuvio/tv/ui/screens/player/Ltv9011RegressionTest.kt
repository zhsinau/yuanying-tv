package com.nuvio.tv.ui.screens.player

import okhttp3.*
import org.junit.Assert.*
import org.junit.Test
import java.net.*

class Ltv9011RegressionTest {
    @Test fun requiredGenerationAndAttemptIdentityAreRecordedWithoutSecrets() {
        val client=OkHttpClient()
        val call=client.newCall(Request.Builder().url("https://example.invalid/private?token=never-export").build())
        val stats=LtvTransportStats();val listener=stats.create(call)
        stats.beginRangeTask(42,601);listener.callStart(call);stats.endRangeTask()
        val a=InetSocketAddress("127.0.0.2",443);val b=InetSocketAddress("127.0.0.3",443)
        listener.connectStart(call,a,Proxy.NO_PROXY);listener.connectStart(call,b,Proxy.NO_PROXY)
        stats.requireChunk(601,7)
        assertTrue(stats.connectionGate.yielding())
        stats.endRequiredChunk(601,"old_seek",6);assertTrue(stats.connectionGate.yielding())
        listener.connectFailed(call,a,Proxy.NO_PROXY,null,SocketTimeoutException("sensitive text"))
        val ticket=stats.connectionTicket(call)!!
        stats.connectionGate.raceCancelled(ticket,b.toString())
        listener.connectFailed(call,b,Proxy.NO_PROXY,null,SocketException("sensitive text"))
        val snapshot=stats.snapshot()["recentEvents"].toString()
        assertTrue(snapshot.contains("race_cancelled"));assertTrue(snapshot.contains("SocketTimeoutException"))
        assertTrue(snapshot.contains("generation=7"));assertFalse(snapshot.contains("never-export"));assertFalse(snapshot.contains("sensitive text"))
        stats.endRequiredChunk(601,"seek",7);assertFalse(stats.connectionGate.yielding())
        stats.requireChunk(601,7);assertFalse(stats.connectionGate.yielding()) // No immediate same-task rearm.
        stats.requireChunk(601,8);assertTrue(stats.connectionGate.yielding()) // A real Seek is a new episode.
        stats.endRequiredChunk(601,"close",8)
        client.connectionPool.evictAll();client.dispatcher.executorService.shutdownNow()
    }
}
