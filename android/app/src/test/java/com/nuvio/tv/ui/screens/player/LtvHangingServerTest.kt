package com.nuvio.tv.ui.screens.player

import android.net.Uri
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.okhttp.OkHttpDataSource
import com.nuvio.tv.core.network.IPv4FirstDns
import com.nuvio.tv.core.network.UnreachableAddresses
import io.mockk.every
import io.mockk.mockk
import okhttp3.*
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import java.net.*
import java.util.concurrent.*
import java.security.KeyStore
import java.security.cert.X509Certificate
import java.util.concurrent.atomic.AtomicInteger
import javax.net.ssl.*
import javax.net.SocketFactory

/** 24 December, 12:48: a server group that worked accepts connections and then leaves the handshake or the request hanging. Real time, real HTTP and TLS. */
class LtvHangingServerTest {
    private val chunk = 128L * 1024
    private val total = chunk * 140
    private val fixture = LtvChunkRecoveryTest()
    private val stats = LtvTransportStats()
    private val server = ServerSocket(0, 64, InetAddress.getByName("127.0.0.1"))
    private val pool = Executors.newCachedThreadPool()
    private val timer = Executors.newSingleThreadScheduledExecutor()
    private val tries = ConcurrentHashMap<String, AtomicInteger>()
    private val good = (1..8).map { InetAddress.getByAddress("cdn.test", byteArrayOf(198.toByte(), 51, 100, it.toByte())) }
    private val went = (16..23).map { InetAddress.getByAddress("cdn.test", byteArrayOf(203.toByte(), 0, 113, it.toByte())) }
    /** "handshake": 203.x accept and stay silent; "request": they answer the handshake only; "all": every new connection stays silent. */
    @Volatile private var hanging = ""
    @Volatile private var pace = 0L
    private val parallel = 12
    private val hung = AtomicInteger()
    private val accepted = AtomicInteger()
    @Volatile private var answer = good
    @Volatile private var delay = 280L
    private val renewals = AtomicInteger()
    private lateinit var uri: Uri

    /** Every address leads to the local server after a cross-border round trip; the server learns the address from the port. */
    private val byPort = ConcurrentHashMap<Int, String>()
    private inner class Wire : Socket() {
        override fun connect(endpoint: SocketAddress, timeout: Int) {
            val ip = (endpoint as InetSocketAddress).address.hostAddress!!
            tries.computeIfAbsent(ip) { AtomicInteger() }.incrementAndGet()
            Thread.sleep(delay)
            bind(InetSocketAddress("127.0.0.1", 0)); byPort[localPort] = ip
            super.connect(InetSocketAddress("127.0.0.1", server.localPort), timeout)
        }
    }
    private val sockets = object : SocketFactory() {
        override fun createSocket(): Socket = Wire()
        override fun createSocket(h: String?, p: Int) = error("unused")
        override fun createSocket(h: String?, p: Int, l: InetAddress?, lp: Int) = error("unused")
        override fun createSocket(h: InetAddress?, p: Int) = error("unused")
        override fun createSocket(h: InetAddress?, p: Int, l: InetAddress?, lp: Int) = error("unused")
    }
    private val dns = IPv4FirstDns(object : Dns { override fun lookup(hostname: String) = answer }, LtvConnectRetry.SERVERS)
    private val trust = object : X509TrustManager {
        override fun checkClientTrusted(chain: Array<X509Certificate>, type: String) {}
        override fun checkServerTrusted(chain: Array<X509Certificate>, type: String) {}
        override fun getAcceptedIssuers() = emptyArray<X509Certificate>()
    }
    private val tls = SSLContext.getInstance("TLS").apply { init(KeyManagerFactory.getInstance("SunX509").apply { init(keys, "fixture".toCharArray()) }.keyManagers, arrayOf(trust), null) }
    private val client = OkHttpClient.Builder().dispatcher(Dispatcher().apply { maxRequests = 64; maxRequestsPerHost = 32 })
        .dns(dns).socketFactory(sockets).sslSocketFactory(LtvHandshakeLimit(tls.socketFactory), trust).hostnameVerifier { _, _ -> true }
        .protocols(listOf(Protocol.HTTP_1_1)).fastFallback(true)
        .connectTimeout(15, TimeUnit.SECONDS).readTimeout(60, TimeUnit.SECONDS)
        .eventListenerFactory(stats).addNetworkInterceptor(stats).addNetworkInterceptor(stats.bodyIdleInterceptor())
        .addInterceptor(Interceptor { chain ->
            val request = chain.request().newBuilder()
            stats.connectionTicket(chain.call())?.let { request.tag(RangeConnectionGate.Ticket::class.java, it) }
            LtvConnectRetry.proceed(chain, request.build(), { dns.lookup(it) }, { stats.takeHandshakeFailure(chain.call()) }) {
                renewals.incrementAndGet(); null
            }
        }).build()

    @Before fun setup() {
        fixture.setup(); UnreachableAddresses.clear()
        uri = mockk(relaxed = true)
        every { uri.toString() } returns "https://cdn.test/file"
        every { uri.host } returns "cdn.test"
        every { uri.getQueryParameter(any()) } returns null
        pool.execute { while (!server.isClosed) runCatching { val s = server.accept(); pool.execute { runCatching { accept(s) }; runCatching { s.close() } } } }
        timer.scheduleAtFixedRate({ runCatching { stats.replaceSlowRequests() } }, 1, 1, TimeUnit.SECONDS)
    }
    @After fun teardown() {
        timer.shutdownNow(); client.dispatcher.cancelAll(); server.close(); client.connectionPool.evictAll(); pool.shutdownNow()
        UnreachableAddresses.clear(); fixture.teardown()
    }
    private fun accept(plain: Socket) {
        accepted.incrementAndGet()
        val old = byPort[plain.port]!!.startsWith("203.")
        if (hanging == "all" || (hanging == "handshake" && old)) { hung.incrementAndGet(); plain.getInputStream().readBytes(); return }
        val socket = (tls.socketFactory.createSocket(plain, "cdn.test", plain.port, true) as SSLSocket).apply { useClientMode = false; startHandshake() }
        serve(socket, old)
    }
    private fun serve(socket: Socket, old: Boolean) {
        val input = socket.getInputStream().bufferedReader(); val out = socket.getOutputStream()
        while (true) {
            var range = ""; var line = input.readLine() ?: return
            while (line.isNotEmpty()) { if (line.startsWith("Range:", true)) range = line; line = input.readLine() ?: return }
            val (from, to) = Regex("(\\d+)-(\\d+)").find(range)!!.destructured.let { (a, b) -> a.toLong() to b.toLong() }
            if (hanging == "request" && old) { hung.incrementAndGet(); input.read(); return }
            // With a pace set the pieces end one after another, as in real playback.
            Thread.sleep(60 + if (pace > 0) from / chunk % 12 * 40 else 0)
            out.write("HTTP/1.1 206 Partial Content\r\nContent-Length: ${to - from + 1}\r\nContent-Range: bytes $from-$to/$total\r\n\r\n".toByteArray())
            var at = from
            while (at <= to) {
                val start = at; val n = minOf(16_384L, to - at + 1).toInt()
                out.write(ByteArray(n) { ((start + it) % 127).toByte() }); out.flush(); at += n
                if (pace > 0) Thread.sleep(pace)
            }
        }
    }
    private fun source() = ParallelRangeDataSource(OkHttpDataSource.Factory(client), parallelConnections = parallel, chunkSize = chunk,
        useNativeMemory = false, prefetchDepthChunks = 24, shouldAllowBackgroundPrefetch = { true }, allowContinuationReopen = false,
        diagnostics = stats, pipeline = LtvPipelineConfig(total, { parallel }, { 24 }, { 24 * chunk }, {}, { false }))
    /** Reads [chunks] pieces; returns the longest wait for data in seconds. */
    private fun read(ds: ParallelRangeDataSource, from: Long, chunks: Int): Double = pool.submit(Callable {
        val began = System.nanoTime()
        ds.open(DataSpec.Builder().setUri(uri).setPosition(from).build())
        println("OPEN ${(System.nanoTime() - began) / 1e9}")
        val bytes = ByteArray(8192); var at = from; var last = System.nanoTime(); var longest = 0L
        while (at < minOf(total, from + chunks * chunk)) {
            val n = ds.read(bytes, 0, bytes.size); val now = System.nanoTime()
            assertTrue("ended early at $at", n > 0)
            for (i in 0 until n) if (bytes[i] != ((at + i) % 127).toByte()) fail("wrong byte at ${at + i}")
            if (now - last > 1_000_000_000L) println("WAIT at chunk ${at / chunk}: ${(now - last) / 1e9}")
            longest = maxOf(longest, now - last); last = now; at += n
        }
        longest / 1e9
    }).get(100, TimeUnit.SECONDS)

    @Test fun aGroupThatStartsToLeaveRequestsHanging() {
        val ds = source()
        answer = went
        read(ds, chunk, 8); ds.close()
        hanging = "request"; answer = good
        val longest = read(ds, 80 * chunk, 40); ds.close()
        println("REQUEST longest wait $longest s, hung $hung")
        assertTrue("waited $longest s", longest < 6)
    }
    @Test fun aGroupThatStartsToLeaveHandshakesHanging() {
        val ds = source()
        answer = went
        read(ds, chunk, 8); ds.close()
        Thread.sleep(500); client.connectionPool.evictAll()
        hanging = "handshake"; answer = good
        val longest = read(ds, 80 * chunk, 40); ds.close()
        println("HANDSHAKE longest wait $longest s, hung $hung")
        assertTrue("waited $longest s", longest < 6)
    }
    @Test fun whenEveryGroupHangsTheyAreStillTried() {
        val ds = source()
        answer = went
        read(ds, chunk, 8); ds.close()
        Thread.sleep(500); client.connectionPool.evictAll()
        hanging = "handshake"
        timer.schedule({ hanging = "" }, 12, TimeUnit.SECONDS)
        val longest = read(ds, 80 * chunk, 40); ds.close()
        println("ALL longest wait $longest s, hung $hung")
        assertTrue("waited $longest s", longest < 22)
    }
    @Test fun aSeekWhileEveryNewServerIsBadUsesTheConnectionsThatWereDelivering() {
        pace = 40
        val ds = source()
        read(ds, chunk, 12)
        // From here on no new connection gets through.
        hanging = "all"
        ds.close()
        val before = accepted.get()
        val longest = read(ds, 80 * chunk, 20); ds.close()
        println("KEPT longest wait $longest s, new connections ${accepted.get() - before}")
        assertTrue("waited $longest s", longest < 5)
    }

    private companion object {
        /** A throw-away key made by the JDK's own keytool. */
        val keys: KeyStore by lazy {
            val file = java.io.File.createTempFile("fixture", ".p12").apply { delete(); deleteOnExit() }
            val tool = java.io.File(System.getProperty("java.home"), "bin/keytool").path
            check(ProcessBuilder(tool, "-genkeypair", "-alias", "a", "-keyalg", "EC", "-dname", "CN=cdn.test", "-storetype", "PKCS12",
                "-keystore", file.path, "-storepass", "fixture").redirectErrorStream(true).start().also { it.inputStream.readBytes() }.waitFor() == 0)
            KeyStore.getInstance("PKCS12").apply { file.inputStream().use { load(it, "fixture".toCharArray()) } }
        }
    }
}
