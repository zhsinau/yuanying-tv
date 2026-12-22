package com.nuvio.tv.ui.screens.player

import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import okhttp3.*
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.After
import org.junit.Assert.*
import org.junit.Test
import java.io.IOException
import java.nio.ByteBuffer
import java.util.concurrent.TimeUnit

/** No sockets, accounts or devices. Exercise the actual interceptor with bounded fake responses. */
class LtvSessionTransportTest {
    private val size = 1L shl 40
    private val channel = MethodChannel(object : BinaryMessenger {
        override fun send(name: String, message: ByteBuffer?) = error("Unexpected renewal")
        override fun send(name: String, message: ByteBuffer?, callback: BinaryMessenger.BinaryReply?) = error("Unexpected renewal")
        override fun setMessageHandler(name: String, handler: BinaryMessenger.BinaryMessageHandler?) {}
    }, "test")
    private fun begin(id: String): LtvNuvioSession.Session {
        LtvNuvioSession.begin(id, mapOf("url" to "https://example.invalid/file", "identity" to "test-file", "size" to size,
            "headers" to mapOf("X-Test" to "session-header")), channel)
        return LtvNuvioSession.current!!
    }
    @After fun close() { LtvNuvioSession.end(LtvNuvioSession.current?.id) }

    @Test fun playbackUsesPinnedForkNetworkingWithSharedSessionPool() {
        val session = begin("network")
        assertEquals(listOf(Protocol.HTTP_1_1), session.client.protocols)
        assertEquals(listOf(Protocol.HTTP_1_1), session.chunkClient.protocols)
        assertTrue(session.client.dns is com.nuvio.tv.core.network.IPv4FirstDns)
        assertSame(com.nuvio.tv.core.network.PlaybackSocketFactory, session.client.socketFactory)
        assertSame(session.client.connectionPool, session.chunkClient.connectionPool)
        assertSame(session.client.dispatcher, session.chunkClient.dispatcher)
    }

    @Test fun keepsRateLimitStatusAndRetryAfterForOriginalController() {
        val session = begin("first")
        val chain = FakeChain(429, "Retry-After" to "3")
        session.intercept(chain).use {
            assertEquals(429, it.code)
            assertEquals("3", it.header("Retry-After"))
            assertEquals("session-header", chain.sent?.header("X-Test"))
            assertEquals("identity", chain.sent?.header("Accept-Encoding"))
        }
    }
    @Test fun acceptsActualTransportRangeBeyond32Bits() {
        val session = begin("first")
        val chain = FakeChain(206, "Content-Range" to "bytes 4294967296-4294967296/$size")
        session.intercept(chain).use { assertEquals(206, it.code) }
        assertTrue(session.rangeConfirmed)
    }
    @Test(expected=IOException::class) fun rejectsWrongFileLengthBeforeDeliveringBytes() {
        begin("first").intercept(FakeChain(206, "Content-Range" to "bytes 4294967296-4294967296/${size+1}"))
    }
    @Test(expected=IOException::class) fun previousSessionCannotReadNextFile() {
        val old = begin("old")
        begin("new")
        old.intercept(FakeChain(206, "Content-Range" to "bytes 4294967296-4294967296/$size"))
    }
    private class FakeChain(private val code: Int, private val header: Pair<String,String>) : Interceptor.Chain {
        private val request = Request.Builder().url("https://example.invalid/stale").header("Range", "bytes=4294967296-4294967296").build()
        var sent: Request? = null
        override fun request() = request
        override fun proceed(request: Request): Response {
            sent = request
            return Response.Builder().request(request).protocol(Protocol.HTTP_1_1).code(code).message("test")
                .header(header.first,header.second).body(byteArrayOf(1).toResponseBody()).build()
        }
        override fun connection(): Connection? = null
        override fun call(): Call = OkHttpClient().newCall(request)
        override fun connectTimeoutMillis() = 1000
        override fun readTimeoutMillis() = 1000
        override fun writeTimeoutMillis() = 1000
        override fun withConnectTimeout(timeout: Int, unit: TimeUnit): Interceptor.Chain = this
        override fun withReadTimeout(timeout: Int, unit: TimeUnit): Interceptor.Chain = this
        override fun withWriteTimeout(timeout: Int, unit: TimeUnit): Interceptor.Chain = this
    }
}
