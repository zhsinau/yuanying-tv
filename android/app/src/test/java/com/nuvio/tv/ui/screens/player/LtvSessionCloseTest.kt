package com.nuvio.tv.ui.screens.player

import io.flutter.plugin.common.MethodChannel
import io.mockk.*
import okhttp3.ConnectionPool
import okhttp3.OkHttpClient
import org.junit.Assert.*
import org.junit.Test
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import java.net.InetAddress
import java.security.KeyStore
import javax.net.ssl.*

class LtvSessionCloseTest {
    private val values=mapOf<String,Any>("url" to "https://example.invalid/video", "headers" to emptyMap<String,String>(), "identity" to "file", "size" to 100L)
    @Test fun tlsPoolCloseIsNotOnCallerAndLogicalCloseIsImmediate() {
        val caller=Thread.currentThread()
        LtvNuvioSession.begin("close-one",values,mockk<MethodChannel>(relaxed=true))
        val old=LtvNuvioSession.current!!
        val pool=mockk<ConnectionPool>()
        val entered=CountDownLatch(1);val release=CountDownLatch(1);val done=CountDownLatch(1)
        val closingThread=AtomicReference<Thread>()
        every {pool.evictAll()} answers {
            closingThread.set(Thread.currentThread());entered.countDown()
            check(Thread.currentThread()!==caller) {"TLS close on UI caller"}
            release.await(3,TimeUnit.SECONDS);done.countDown()
        }
        val client=OkHttpClient.Builder().connectionPool(pool).build()
        old.javaClass.getDeclaredField("client").apply{isAccessible=true}.set(old,client)
        try {
            LtvNuvioSession.end("close-one")
            assertNull(LtvNuvioSession.current);assertTrue(old.closed)
            assertTrue(entered.await(2,TimeUnit.SECONDS));assertNotSame(caller,closingThread.get())
            LtvNuvioSession.end("close-one")
            LtvNuvioSession.begin("close-two",values,mockk(relaxed=true))
            val current=LtvNuvioSession.current!!
            release.countDown();assertTrue(done.await(2,TimeUnit.SECONDS))
            assertSame(current,LtvNuvioSession.current);assertFalse(current.closed)
            verify(exactly=1){pool.evictAll()}
        } finally {release.countDown();LtvNuvioSession.end(LtvNuvioSession.current?.id)}
    }
    @Test fun realLocalTlsConnectionIsClosedOnWorkerAndServerObservesEof(){
        val store=KeyStore.getInstance("PKCS12")
        javaClass.getResourceAsStream("/tls/localhost-test-only.p12").use{store.load(it,"test-only".toCharArray())}
        val km=KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm()).apply{init(store,"test-only".toCharArray())}
        val tm=TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm()).apply{init(store)}.trustManagers.filterIsInstance<X509TrustManager>().single()
        // Robolectric installs Conscrypt globally; its server mode needs JDK21 module opens.
        // Keep this real loopback TLS fixture independent of earlier suites' global providers.
        val context=SSLContext.getInstance("TLS","SunJSSE").apply{init(km.keyManagers,arrayOf(tm),null)}
        val server=context.serverSocketFactory.createServerSocket(0,1,InetAddress.getByName("127.0.0.1")) as SSLServerSocket
        val eof=CountDownLatch(1);val serverError=AtomicReference<Throwable>()
        val thread=Thread {
            try{server.accept().use{socket ->
                socket.soTimeout=5000
                val input=socket.getInputStream().bufferedReader()
                while(!input.readLine().isNullOrEmpty()){}
                socket.getOutputStream().apply{write("HTTP/1.1 200 OK\r\nContent-Length: 1\r\n\r\nx".toByteArray());flush()}
                if(socket.getInputStream().read()==-1)eof.countDown()
            }}catch(error:Throwable){serverError.set(error)}
        }.apply{isDaemon=true;start()}
        val caller=Thread.currentThread();val pool=spyk(ConnectionPool())
        val closed=CountDownLatch(1)
        every{pool.evictAll()} answers {check(Thread.currentThread()!==caller);callOriginal();closed.countDown()}
        val client=OkHttpClient.Builder().protocols(listOf(okhttp3.Protocol.HTTP_1_1))
            .connectionPool(pool).sslSocketFactory(context.socketFactory,tm).build()
        try{
            client.newCall(okhttp3.Request.Builder().url("https://127.0.0.1:${server.localPort}/test").build()).execute().use{assertEquals("x",it.body!!.string())}
            assertEquals(1,pool.idleConnectionCount())
            LtvNuvioSession.begin("real-tls",values,mockk(relaxed=true))
            LtvNuvioSession.current!!.javaClass.getDeclaredField("client").apply{isAccessible=true}.set(LtvNuvioSession.current,client)
            LtvNuvioSession.end("real-tls")
            assertTrue(closed.await(3,TimeUnit.SECONDS));assertTrue(eof.await(3,TimeUnit.SECONDS))
            assertNull(serverError.get());assertEquals(0,pool.connectionCount())
        }catch(error:Exception){serverError.get()?.let{error.addSuppressed(it)};throw error}
        finally{server.close();thread.join(1000);client.dispatcher.executorService.shutdownNow()}
    }
    @Test fun cleanupFailureReleasesBoundedAdmissionAndNeverFallsBackToCaller(){
        val cleanup=LtvSessionCleanup(1);val lease=cleanup.reserve()!!
        assertNull(cleanup.reserve())
        val failed=CountDownLatch(1);val caller=Thread.currentThread()
        lease.close({assertNotSame(caller,Thread.currentThread());throw java.io.IOException("test")},{failed.countDown()})
        lease.close({fail("duplicate cleanup")},{fail("duplicate failure")})
        assertTrue(failed.await(2,TimeUnit.SECONDS))
        var next:LtvSessionCleanup.Lease?=null
        val until=System.nanoTime()+TimeUnit.SECONDS.toNanos(2)
        while(next==null && System.nanoTime()<until){next=cleanup.reserve();Thread.yield()}
        assertNotNull(next);next!!.abandon()
    }
}
