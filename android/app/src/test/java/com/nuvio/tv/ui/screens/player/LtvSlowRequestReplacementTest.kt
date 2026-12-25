package com.nuvio.tv.ui.screens.player

import android.net.Uri
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.okhttp.OkHttpDataSource
import io.mockk.every
import io.mockk.mockk
import okhttp3.OkHttpClient
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.*
import java.util.concurrent.atomic.AtomicInteger

/** The production Range pipeline over real HTTP to a server that leaves chosen requests hanging. Time runs 20 times faster. */
class LtvSlowRequestReplacementTest {
    private val chunk = 128L * 1024
    private val total = chunk * 40
    private val speed = 20L
    private val fixture = LtvChunkRecoveryTest()
    private val stats = LtvTransportStats { System.nanoTime() * speed }
    private val server = ServerSocket(0, 64, InetAddress.getByName("127.0.0.1"))
    private val pool = Executors.newCachedThreadPool()
    private val timer = Executors.newSingleThreadScheduledExecutor()
    private val seen = ConcurrentHashMap<Long, AtomicInteger>()
    private val starts = CopyOnWriteArrayList<Long>()
    private val hanging = AtomicInteger()
    private val dropped = AtomicInteger()
    @Volatile private var behave: (chunk: Long, attempt: Int) -> String = { _, _ -> "normal" }
    private val client = OkHttpClient.Builder().dispatcher(okhttp3.Dispatcher().apply { maxRequestsPerHost = 64 }).eventListenerFactory(stats).addNetworkInterceptor(stats)
        .addNetworkInterceptor(stats.bodyIdleInterceptor()).readTimeout(60, TimeUnit.SECONDS).build()
    private val replaced = AtomicInteger()
    private lateinit var uri: Uri

    @Before fun setup() {
        fixture.setup()
        uri = mockk(relaxed = true)
        every { uri.toString() } returns "http://127.0.0.1:${server.localPort}/file"
        every { uri.host } returns "127.0.0.1"
        every { uri.getQueryParameter(any()) } returns null
        pool.execute { while (!server.isClosed) runCatching { val s = server.accept(); pool.execute { runCatching { serve(s) }; runCatching { s.close() } } } }
        timer.scheduleAtFixedRate({ try { replaced.addAndGet(stats.replaceSlowRequests()) } catch (e: Throwable) { e.printStackTrace() } }, 50, 50, TimeUnit.MILLISECONDS)
    }
    @After fun teardown() {
        timer.shutdownNow(); server.close(); client.connectionPool.evictAll(); pool.shutdownNow(); fixture.teardown()
    }

    private fun serve(socket: Socket) {
        val input = socket.getInputStream().bufferedReader()
        val out = socket.getOutputStream()
        while (true) {
            var range = ""
            var line = input.readLine() ?: return
            while (line.isNotEmpty()) { if (line.startsWith("Range:", true)) range = line; line = input.readLine() ?: return }
            val (from, to) = Regex("(\\d+)-(\\d+)").find(range)!!.destructured.let { (a, b) -> a.toLong() to b.toLong() }
            val index = from / chunk
            val attempt = seen.computeIfAbsent(index) { AtomicInteger() }.incrementAndGet()
            starts.add(from)
            val how = behave(index, attempt)
            if (how == "hang") {
                hanging.incrementAndGet()
                // Ends only when the client gives up on this connection.
                runCatching { input.read() }
                dropped.incrementAndGet()
                return
            }
            Thread.sleep(if (how == "slow") 600 else 60)
            out.write("HTTP/1.1 206 Partial Content\r\nContent-Length: ${to - from + 1}\r\nContent-Range: bytes $from-$to/$total\r\n\r\n".toByteArray())
            var at = from
            while (at <= to) {
                val n = minOf(if (how == "trickle") 512L else 16_384L, to - at + 1).toInt()
                val offset = at
                out.write(ByteArray(n) { ((offset + it) % 127).toByte() }); out.flush()
                at += n
                if (how == "trickle") Thread.sleep(40)
            }
        }
    }

    private fun source() = ParallelRangeDataSource(OkHttpDataSource.Factory(client), parallelConnections = 8, chunkSize = chunk,
        useNativeMemory = false, prefetchDepthChunks = 24, shouldAllowBackgroundPrefetch = { true }, allowContinuationReopen = false,
        diagnostics = stats, pipeline = LtvPipelineConfig(total, { 8 }, { 24 }, { 24 * chunk }, {}, { false }))
    private fun readAll(ds: ParallelRangeDataSource, from: Long, limit: Long = 30): Double {
        val began = System.nanoTime()
        pool.submit {
            ds.open(DataSpec.Builder().setUri(uri).setPosition(from).build())
            val bytes = ByteArray(8192); var at = from
            while (at < total) {
                val n = ds.read(bytes, 0, bytes.size)
                assertTrue("ended early at $at", n >= 0)
                for (i in 0 until n) if (bytes[i] != ((at + i) % 127).toByte()) fail("wrong byte at ${at + i}")
                at += n
            }
        }.get(limit, TimeUnit.SECONDS)
        ds.close()
        return (System.nanoTime() - began) / 1e9
    }

    @Test fun unansweredRequestsAreReplacedWhileLaterOnesFinish() {
        // Six of the requests sent together stay unanswered, as on 23 December.
        behave = { index, attempt -> if (index in 10L..15L && attempt == 1) "hang" else "normal" }
        val seconds = readAll(source(), chunk)
        assertEquals(6, hanging.get())
        assertTrue("replaced ${replaced.get()}", replaced.get() >= 5)
        assertTrue("took $seconds s", seconds < 5)
        for (index in 10L..15L) assertEquals("chunk $index", 2, seen[index]!!.get())
    }
    @Test fun thePiecePlaybackWaitsForIsReplacedAgainAlthoughNothingElseRuns() {
        // The window is full by then; the pieces that ended just before show that the network still works.
        behave = { index, attempt -> if (index == 16L && attempt <= 2) "hang" else "normal" }
        val seconds = readAll(source(), chunk)
        assertEquals(3, seen[16L]!!.get())
        assertEquals(2, replaced.get())
        assertTrue("took $seconds s", seconds < 12)
    }
    @Test fun aTricklingBodyContinuesWhereItStopped() {
        behave = { index, attempt -> if (index == 12L && attempt == 1) "trickle" else "normal" }
        readAll(source(), chunk)
        assertTrue(replaced.get() >= 1)
        val asked = starts.filter { it / chunk == 12L }
        assertEquals(2, asked.size)
        assertTrue("kept the received bytes", asked[1] > 12 * chunk)
    }
    @Test fun aSlowNetworkIsAskedAgainOnlyTwiceAtTheStart() {
        behave = { _, _ -> "slow" }
        readAll(source(), chunk)
        assertTrue("replaced ${replaced.get()}", replaced.get() <= 2 * 8)
        assertTrue(seen.filterKeys { it > 0 }.values.all { it.get() <= 3 })
    }
    @Test fun seekingFreesTheSlotsOfUnansweredRequestsAtOnce() {
        behave = { index, _ -> if (index in 1L..12L) "hang" else "normal" }
        val ds = source()
        val first = pool.submit { runCatching { ds.open(DataSpec.Builder().setUri(uri).setPosition(chunk).build()); ds.read(ByteArray(1), 0, 1) } }
        val until = System.nanoTime() + TimeUnit.SECONDS.toNanos(3)
        while (hanging.get() < 7 && System.nanoTime() < until) Thread.sleep(5)
        val held = hanging.get()
        assertTrue("requests hang: $held", held >= 7)
        ds.close(); first.get(3, TimeUnit.SECONDS)
        val seconds = readAll(ds, 30 * chunk, 10)
        assertTrue("took $seconds s", seconds < 3)
        assertEquals("old requests ended", hanging.get(), dropped.get())
    }
}
