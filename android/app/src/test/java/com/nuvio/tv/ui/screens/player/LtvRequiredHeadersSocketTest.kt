package com.nuvio.tv.ui.screens.player

import okhttp3.*
import org.junit.Assert.*
import org.junit.Test
import java.net.InetAddress
import java.net.ServerSocket
import java.util.concurrent.*

class LtvRequiredHeadersSocketTest {
    @Test fun realHttpCancellationIsTypedAndLeavesOrdinaryReadTimeoutUnchanged(){
        val server=ServerSocket(0,1,InetAddress.getByName("127.0.0.1"))
        val arrived=CountDownLatch(1);val release=CountDownLatch(1)
        val workers=Executors.newFixedThreadPool(2)
        val serving=workers.submit {
            server.accept().use {socket ->
                val input=socket.getInputStream().bufferedReader()
                while(!input.readLine().isNullOrEmpty()){}
                arrived.countDown();release.await(4,TimeUnit.SECONDS)
                // Simulate a late response; cancelled socket data must not be delivered.
                runCatching {socket.getOutputStream().apply{write("HTTP/1.1 200 OK\r\nContent-Length: 1\r\n\r\nx".toByteArray());flush()}}
            }
        }
        val stats=LtvTransportStats()
        val client=OkHttpClient.Builder().readTimeout(60,TimeUnit.SECONDS).eventListenerFactory(stats)
            .addNetworkInterceptor(stats).addNetworkInterceptor(stats.bodyIdleInterceptor()).build()
        val result=workers.submit<Throwable?> {
            stats.beginRangeTask(7,1)
            try{client.newCall(Request.Builder().url("http://127.0.0.1:${server.localPort}/test").header("Range","bytes=0-0").build()).execute().use{it.body!!.bytes()};null}
            catch(error:Throwable){error}finally{stats.endRangeTask()}
        }
        try{
            assertTrue(arrived.await(2,TimeUnit.SECONDS))
            var id:Long?=null;val until=System.nanoTime()+TimeUnit.SECONDS.toNanos(2)
            while(id==null && System.nanoTime()<until){id=stats.awaitingHeaders(7,1);Thread.yield()}
            assertNotNull(id)
            assertFalse(stats.cancelRequiredHeaders(99,1,id!!){true})
            assertFalse(stats.cancelRequiredHeaders(7,2,id){true})
            assertTrue(stats.cancelRequiredHeaders(7,1,id){true})
            val error=result.get(2,TimeUnit.SECONDS)
            assertNotNull(error);assertTrue(PlaybackNetworkFailure.isRequiredHeadersDeadline(error))
            assertEquals(60_000,client.readTimeoutMillis)
            assertFalse(stats.cancelRequiredHeaders(7,1,id){true})
        }finally{release.countDown();server.close();serving.get(2,TimeUnit.SECONDS);workers.shutdownNow();client.connectionPool.evictAll()}
    }
}
