package com.nuvio.tv.ui.screens.player

import io.mockk.*
import okhttp3.*
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.*
import org.junit.Test

class Ltv9011P6BTransportTest {
    @Test fun openEndedSingleRangeParticipatesInExecutionCoverageWithoutInventingItsLength() {
        val stats=LtvTransportStats();val call=mockk<okhttp3.Call>(relaxed=true)
        val request=Request.Builder().url("https://example.invalid/media").header("Range","bytes=123-").build()
        val response=Response.Builder().request(request).protocol(Protocol.HTTP_1_1).code(206).message("OK")
            .header("Content-Range","bytes 123-125/126").body("abc".toResponseBody()).build()
        val listener=stats.create(call);listener.callStart(call);listener.requestHeadersStart(call)
        val chain=mockk<Interceptor.Chain>()
        every {chain.request()} returns request;every {chain.call()} returns call;every {chain.proceed(any())} returns response
        stats.intercept(chain).use { assertEquals(1,stats.executingRangeRequests()) }
        assertEquals(0L,stats.requestedRangeBytes.get())
        listener.callEnd(call);assertEquals(0,stats.executingRangeRequests())
    }
}
