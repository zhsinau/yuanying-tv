package com.nuvio.tv.ui.screens.player

import io.mockk.*
import okhttp3.*
import okhttp3.Call
import okhttp3.ResponseBody.Companion.toResponseBody
import okio.Buffer
import org.junit.Assert.*
import org.junit.Test
import java.net.InetSocketAddress
import java.net.Socket
import java.net.ServerSocket
import java.net.InetAddress
import java.net.SocketTimeoutException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

class LtvTransportStatsTest {
    @Test fun actualSocketBodyWithNoProgressTimesOutAfterHeaders() {
        val stats=LtvTransportStats()
        val server=ServerSocket(0,1,InetAddress.getByName("127.0.0.1"))
        val release=CountDownLatch(1)
        val worker=Executors.newSingleThreadExecutor()
        val serving=worker.submit {
            server.accept().use { socket ->
                val input=socket.getInputStream().bufferedReader()
                while(!input.readLine().isNullOrEmpty()) {}
                socket.getOutputStream().apply {
                    write("HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\n".toByteArray())
                    write(byteArrayOf(7));flush()
                    release.await(5,TimeUnit.SECONDS)
                }
            }
        }
        val client=OkHttpClient.Builder().readTimeout(60,TimeUnit.SECONDS)
            .addNetworkInterceptor(stats).addNetworkInterceptor(stats.bodyIdleInterceptor()).build()
        try {
            client.newCall(Request.Builder().url("http://127.0.0.1:${server.localPort}/test").build()).execute().use {
                val source=it.body!!.source();assertEquals(7,source.readByte().toInt())
                val start=System.nanoTime()
                try {source.readByte();fail("idle body must time out")}
                catch(expected:SocketTimeoutException) {assertTrue(TimeUnit.NANOSECONDS.toMillis(System.nanoTime()-start)<4000)}
            }
        } finally {
            release.countDown();server.close();serving.get(2,TimeUnit.SECONDS);worker.shutdownNow()
            client.connectionPool.evictAll();client.dispatcher.executorService.shutdownNow()
        }
        assertEquals(1L,stats.bodyBytes.get());assertEquals(0L,stats.activeBodies.get())
    }
    @Test fun overlappingAndOutOfOrderRangesCountOnlyDuplicateBytes() {
        val stats=LtvTransportStats()
        stats.received(20,10);stats.received(0,10);stats.received(5,20);stats.received(12,3)
        val values=stats.snapshot()
        assertEquals(43L,values["validRangeBodyBytes"])
        assertEquals(13L,values["duplicateBodyBytes"])
        assertEquals(13.0/43.0,values["duplicateRatio"] as Double,0.00001)
    }
    @Test fun countsBodyAndRangeWithoutKeepingCredentialsOrUrl() {
        val stats=LtvTransportStats();val call=mockk<Call>(relaxed=true);val chain=mockk<Interceptor.Chain>()
        val request=Request.Builder().url("https://example.invalid/private?token=SECRET_TOKEN")
            .header("Cookie","SECRET_COOKIE").header("Range","bytes=4294967296-4294967298").build()
        every {chain.request()} returns request
        every {chain.call()} returns call
        every {chain.proceed(any())} answers {Response.Builder().request(request).protocol(Protocol.HTTP_1_1).code(206).message("test")
            .header("Content-Range","bytes 4294967296-4294967298/1099511627776").body(byteArrayOf(1,2,3).toResponseBody()).build()}
        val listener=stats.create(call);listener.callStart(call);listener.requestHeadersEnd(call,request)
        repeat(2) {stats.intercept(chain).use {assertEquals(3,it.body!!.source().readByteArray().size)}}
        val s=stats.snapshot()
        assertEquals(6L,(s["httpRead"] as Map<*,*>)["bytes"]);assertEquals(6L,s["httpBodyBytes"]);assertEquals(3L,s["duplicateBodyBytes"])
        assertEquals(1L,s["sameRangeRequestsLast1024"]);assertEquals(0L,s["activeBodyReaders"])
        assertFalse(s.toString().contains("SECRET"));assertFalse(s.toString().contains("private?"))
    }
    @Test fun connectionReuseCountsActualConnectionIdentityAndNumericNode() {
        val stats=LtvTransportStats();val call=mockk<Call>(relaxed=true);val connection=mockk<Connection>();val socket=mockk<Socket>()
        every {connection.socket()} returns socket
        every {socket.remoteSocketAddress} returns InetSocketAddress("192.0.2.5",443)
        every {connection.protocol()} returns Protocol.HTTP_2
        val listener=stats.create(call);listener.connectionAcquired(call,connection);listener.connectionAcquired(call,connection)
        val values=stats.snapshot()
        assertEquals(2L,values["connectionsAcquired"]);assertEquals(1L,values["connectionsReused"])
        assertTrue(values["targetNodes"].toString().contains("192.0.2.5:443/h2/c1"))
    }
    @Test fun pendingReadAndPrefixAgeAreVisibleBeforeWaitFinishes() {
        val stats=LtvTransportStats()
        stats.readSinceNanos=System.nanoTime()-2_000_000_000L
        stats.prefixWaitingSinceNanos=stats.readSinceNanos
        stats.pendingPrefixChunk=4000000000L
        val row=stats.snapshot()
        assertTrue((row["readPendingMs"] as Long)>=2000)
        assertTrue(row["waitingForPrefix"] as Boolean)
        assertEquals(4000000000L,row["neededChunk"])
        assertEquals(0.0,row["prefixWaitMs"])
    }
    @Test fun pendingHttpStageHasAgeAndEndsWithoutRetainingUrl() {
        val stats=LtvTransportStats();val call=mockk<Call>(relaxed=true)
        val listener=stats.create(call)
        listener.callStart(call)
        listener.dnsStart(call,"SECRET_HOST")
        assertTrue(stats.snapshot()["httpStages"].toString().contains("dns"))
        assertFalse(stats.snapshot().toString().contains("SECRET_HOST"))
        listener.callEnd(call)
        assertTrue((stats.snapshot()["httpStages"] as List<*>).isEmpty())
    }

    @Test fun eventCoverageReportsOverwritesAndStableSequences() {
        val stats=LtvTransportStats()
        repeat(300) {stats.event("range_test")}
        val row=stats.snapshot()
        assertEquals(300L,row["eventSequence"])
        assertEquals(44L,row["eventRingOverwrites"])
        val events=row["recentEvents"] as List<*>
        assertEquals(45L,(events.first() as Map<*,*>)["sequence"])
        assertEquals(300L,(events.last() as Map<*,*>)["sequence"])
    }

}
