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
import java.util.concurrent.atomic.AtomicInteger
import javax.net.SocketFactory

/** 23 December, 14:08: one host name answers with server groups, and one group never opens a connection. Real time, real HTTP. */
class LtvBadServerGroupTest {
    private val chunk = 128L * 1024
    private val total = chunk * 60
    private val fixture = LtvChunkRecoveryTest()
    private val stats = LtvTransportStats()
    private val server = ServerSocket(0, 64, InetAddress.getByName("127.0.0.1"))
    private val pool = Executors.newCachedThreadPool()
    private val timer = Executors.newSingleThreadScheduledExecutor()
    private val tries = ConcurrentHashMap<String, AtomicInteger>()
    private val good = (1..8).map { InetAddress.getByAddress("cdn.test", byteArrayOf(198.toByte(), 51, 100, it.toByte())) }
    private val bad = (40..47).map { InetAddress.getByAddress("cdn.test", byteArrayOf(203.toByte(), 0, 113, it.toByte())) }
    @Volatile private var answer = good
    @Volatile private var delay = 280L
    @Volatile private var renewed: List<InetAddress>? = null
    private val renewals = AtomicInteger()
    private val asked = ConcurrentHashMap<Long, AtomicInteger>()
    private lateinit var uri: Uri

    /** Addresses 203.x never answer; the others lead to the local server after a cross-border round trip. */
    private inner class Wire : Socket() {
        private val closed = CountDownLatch(1)
        override fun connect(endpoint: SocketAddress, timeout: Int) {
            val ip = (endpoint as InetSocketAddress).address.hostAddress!!
            tries.computeIfAbsent(ip) { AtomicInteger() }.incrementAndGet()
            if (ip.startsWith("203.")) {
                if (closed.await(timeout.toLong(), TimeUnit.MILLISECONDS)) throw SocketException("Socket closed")
                throw SocketTimeoutException("failed to connect to /$ip (port 80) after ${timeout}ms")
            }
            if (timeout < delay) { if (closed.await(timeout.toLong(), TimeUnit.MILLISECONDS)) throw SocketException("Socket closed"); throw SocketTimeoutException("failed to connect to /$ip (port 80) after ${timeout}ms") }
            Thread.sleep(delay)
            super.connect(InetSocketAddress("127.0.0.1", server.localPort), timeout)
        }
        override fun close() { closed.countDown(); super.close() }
    }
    private val sockets = object : SocketFactory() {
        override fun createSocket(): Socket = Wire()
        override fun createSocket(h: String?, p: Int) = error("unused")
        override fun createSocket(h: String?, p: Int, l: InetAddress?, lp: Int) = error("unused")
        override fun createSocket(h: InetAddress?, p: Int) = error("unused")
        override fun createSocket(h: InetAddress?, p: Int, l: InetAddress?, lp: Int) = error("unused")
    }
    private val client = OkHttpClient.Builder().dispatcher(Dispatcher().apply { maxRequests = 64; maxRequestsPerHost = 32 })
        .dns(IPv4FirstDns(object : Dns { override fun lookup(hostname: String) = if (hostname == "new.test") renewed!! else answer }, LtvConnectRetry.SERVERS)).socketFactory(sockets)
        .protocols(listOf(Protocol.HTTP_1_1)).fastFallback(true)
        .connectTimeout(15, TimeUnit.SECONDS).readTimeout(60, TimeUnit.SECONDS)
        .eventListenerFactory(stats).addNetworkInterceptor(stats).addNetworkInterceptor(stats.bodyIdleInterceptor())
        .addInterceptor(Interceptor { chain ->
            val request = chain.request().newBuilder()
            stats.connectionTicket(chain.call())?.let { request.tag(RangeConnectionGate.Ticket::class.java, it) }
            // As the session does: once renewed, every later request uses the new link.
            if (renewals.get() > 0 && renewed != null) request.url("http://new.test/file")
            LtvConnectRetry.proceed(chain, request.build(), handshakeFailed = { stats.takeHandshakeFailure(chain.call()) }) {
                renewals.incrementAndGet()
                if (renewed == null) null else request.url("http://new.test/file").build()
            }
        }).build()

    @Before fun setup() {
        fixture.setup(); UnreachableAddresses.clear()
        uri = mockk(relaxed = true)
        every { uri.toString() } returns "http://cdn.test/file"
        every { uri.host } returns "cdn.test"
        every { uri.getQueryParameter(any()) } returns null
        pool.execute { while (!server.isClosed) runCatching { val s = server.accept(); pool.execute { runCatching { serve(s) }; runCatching { s.close() } } } }
        timer.scheduleAtFixedRate({ runCatching { stats.replaceSlowRequests() } }, 1, 1, TimeUnit.SECONDS)
    }
    @After fun teardown() {
        timer.shutdownNow(); client.dispatcher.cancelAll(); server.close(); client.connectionPool.evictAll(); pool.shutdownNow()
        UnreachableAddresses.clear(); fixture.teardown()
    }
    private fun serve(socket: Socket) {
        val input = socket.getInputStream().bufferedReader(); val out = socket.getOutputStream()
        while (true) {
            var range = ""; var line = input.readLine() ?: return
            while (line.isNotEmpty()) { if (line.startsWith("Range:", true)) range = line; line = input.readLine() ?: return }
            val (from, to) = Regex("(\\d+)-(\\d+)").find(range)!!.destructured.let { (a, b) -> a.toLong() to b.toLong() }
            // The rest of a piece asked for directly is no download of that piece.
            if (from % chunk == 0L) asked.computeIfAbsent(from / chunk) { AtomicInteger() }.incrementAndGet()
            Thread.sleep(60)
            out.write("HTTP/1.1 206 Partial Content\r\nContent-Length: ${to - from + 1}\r\nContent-Range: bytes $from-$to/$total\r\n\r\n".toByteArray())
            out.write(ByteArray((to - from + 1).toInt()) { ((from + it) % 127).toByte() }); out.flush()
        }
    }
    private fun source() = ParallelRangeDataSource(OkHttpDataSource.Factory(client), parallelConnections = 8, chunkSize = chunk,
        useNativeMemory = false, prefetchDepthChunks = 24, shouldAllowBackgroundPrefetch = { true }, allowContinuationReopen = false,
        diagnostics = stats, pipeline = LtvPipelineConfig(total, { 8 }, { 24 }, { 24 * chunk }, {}, { false }))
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
    private fun badTries() = tries.filterKeys { it.startsWith("203.") }.values.sumOf { it.get() }

    @Test fun aSeekAfterTheNameMovedToABadGroupKeepsTheServersThatWorked() {
        val ds = source()
        read(ds, chunk, 8)
        ds.close()
        answer = bad
        // As after a long pause: every old connection is gone.
        client.connectionPool.evictAll()
        val longest = read(ds, 30 * chunk, 20); ds.close()
        println("SEEK longest wait $longest s, tries on the bad group ${badTries()}")
        assertTrue("waited $longest s", longest < 2)
    }
    @Test fun aSeekWithGoodAndBadGroupsMixed() {
        val ds = source()
        read(ds, chunk, 8)
        ds.close()
        answer = bad + good.take(2)
        client.connectionPool.evictAll()
        val longest = read(ds, 30 * chunk, 20); ds.close()
        println("MIXED longest wait $longest s, tries on the bad group ${badTries()}")
        assertTrue("waited $longest s", longest < 2)
    }
    @Test fun aFirstStartOnABadGroupAsksForTheLinkAgain() {
        answer = bad
        renewed = good
        val ds = source()
        val longest = read(ds, chunk, 20); ds.close()
        println("START longest wait $longest s, tries on the bad group ${badTries()}, renewals ${renewals.get()}")
        assertTrue("waited $longest s", longest < 10)
        assertTrue(renewals.get() >= 1)
    }
    @Test fun aFileReadAtTwoPlacesDownloadsEachPieceOnce() {
        val total = 24
        // Sound and picture of one moment lie 30 pieces apart; the extractor takes half a piece here, half a piece there.
        val ds = source()
        pool.submit(Callable {
            val bytes = ByteArray(8192)
            for (step in 0 until total) for (place in listOf(0L, 30L)) {
                ds.open(DataSpec.Builder().setUri(uri).setPosition(place * chunk + step * chunk / 2).build())
                var left = (chunk / 2).toInt()
                while (left > 0) left -= ds.read(bytes, 0, minOf(left, bytes.size))
                ds.close()
            }
        }).get(60, TimeUnit.SECONDS)
        val again = asked.filterKeys { it in 0L..12L || it in 30L..42L }.values.sumOf { it.get() - 1 }
        println("TWO PLACES requests ${asked.values.sumOf { it.get() }}, repeated $again")
        // About 190 when only one place is kept; a few to two dozen, by timing, when both are.
        assertTrue("repeated $again", again <= 40)
    }
    @Test fun aSlowNetworkStillConnects() {
        delay = 4_000
        val ds = source()
        val longest = read(ds, chunk, 20); ds.close()
        println("SLOW longest wait $longest s")
        assertTrue("waited $longest s", longest < 16)
        // From now on this network gets the long limit at once.
        assertTrue(UnreachableAddresses.needsPatience("cdn.test"))
    }
}
