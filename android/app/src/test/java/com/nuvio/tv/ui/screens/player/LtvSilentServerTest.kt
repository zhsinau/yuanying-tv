package com.nuvio.tv.ui.screens.player

import com.nuvio.tv.core.network.UnreachableAddresses
import okhttp3.OkHttpClient
import okhttp3.Request
import org.junit.After
import org.junit.Assert.*
import org.junit.Test
import java.net.InetAddress
import java.net.ServerSocket
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import kotlin.concurrent.thread

class LtvSilentServerTest {
    @After fun clean() = UnreachableAddresses.clear()

    /** Leaves the first [silent] requests unanswered. */
    private fun run(silent: Int, asked: AtomicInteger): Result<String> = ServerSocket(0, 50, InetAddress.getByName("127.0.0.1")).use { server ->
        thread(isDaemon = true) {
            while (!server.isClosed) {
                val socket = try { server.accept() } catch (_: Exception) { break }
                thread(isDaemon = true) {
                    runCatching {
                        val input = socket.getInputStream().bufferedReader()
                        while (input.readLine().isNotEmpty()) Unit
                        if (asked.incrementAndGet() <= silent) Thread.sleep(5_000)
                        socket.getOutputStream().write("HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok".toByteArray())
                        socket.close()
                    }
                }
            }
        }
        val client = LtvSilentServer.install(OkHttpClient.Builder(), 200).readTimeout(700, TimeUnit.MILLISECONDS).build()
        runCatching { client.newCall(Request.Builder().url("http://127.0.0.1:${server.localPort}/").build()).execute().use { it.body.string() } }
    }

    @Test fun anotherServerIsAskedWhenTheFirstStaysSilent() {
        val asked = AtomicInteger()
        assertEquals("ok", run(1, asked).getOrThrow())
        assertEquals(2, asked.get())
    }
    @Test fun anAnswerIsNotAskedForTwice() {
        val asked = AtomicInteger()
        assertEquals("ok", run(0, asked).getOrThrow())
        assertEquals(1, asked.get())
    }
    @Test fun aSilentNetworkStillFails() {
        val asked = AtomicInteger()
        assertTrue(run(9, asked).exceptionOrNull() is java.net.SocketTimeoutException)
        assertEquals(2, asked.get())
    }
}
