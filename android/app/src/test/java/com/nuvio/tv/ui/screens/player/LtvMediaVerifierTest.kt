package com.nuvio.tv.ui.screens.player

import okhttp3.*
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.io.IOException

@RunWith(RobolectricTestRunner::class)
@Config(sdk=[34])
class LtvMediaVerifierTest {
    private fun prefix() = ByteArray(4096).apply { this[0]=0x1a;this[1]=0x45;this[2]=0xdf.toByte();this[3]=0xa3.toByte() }
    private fun response(bytes:ByteArray=prefix(), range:String="bytes 0-4095/9000000000", code:Int=206) =
        Response.Builder().request(Request.Builder().url("https://example.invalid/media").build())
            .protocol(Protocol.HTTP_1_1).code(code).message("test").header("Content-Range",range)
            .body(bytes.toResponseBody()).build()
    @Test fun acceptsExactVerifiedMediaAtLongFileLength() {
        response().use { assertArrayEquals(prefix(),LtvMediaVerifier.readVerifiedPrefix(it,9000000000L)) }
    }
    @Test(expected=IOException::class) fun rejectsDifferentFileLength() {
        response().use { LtvMediaVerifier.readVerifiedPrefix(it,9000000001L) }
    }
    @Test(expected=IOException::class) fun rejectsIgnoredRange() {
        response(code=200).use { LtvMediaVerifier.readVerifiedPrefix(it,9000000000L) }
    }
    @Test(expected=IOException::class) fun rejectsNonMediaPayload() {
        response(ByteArray(4096)).use { LtvMediaVerifier.readVerifiedPrefix(it,9000000000L) }
    }
    @Test fun anArchiveIsReadOnlyWhenAnyKindIsAsked() {
        val zip = ByteArray(4096).apply { this[0]=0x50;this[1]=0x4b;this[2]=3;this[3]=4 }
        response(zip).use { assertArrayEquals(zip,LtvMediaVerifier.readVerifiedPrefix(it,9000000000L,anyKind=true)) }
        response(zip).use { r -> org.junit.Assert.assertThrows(IOException::class.java) { LtvMediaVerifier.readVerifiedPrefix(r,9000000000L) } }
    }
    @Test(expected=IOException::class) fun rejectsTruncatedPayload() {
        response(prefix().copyOf(3000)).use { LtvMediaVerifier.readVerifiedPrefix(it,9000000000L) }
    }
    @Test(expected=IOException::class) fun rejectsAmbiguousRangeHeaders() {
        response().newBuilder().addHeader("Content-Range","bytes 0-4095/9000000000").build().use { LtvMediaVerifier.readVerifiedPrefix(it,9000000000L) }
    }
    @Test fun timeoutCancellationIsNotUserCancellation() {
        assertEquals("NETWORK_TIMEOUT", LtvMediaVerifier.failureKind(java.io.InterruptedIOException("timeout"), false))
        assertEquals("CANCELLED", LtvMediaVerifier.failureKind(java.io.InterruptedIOException("timeout"), true))
        assertEquals("BODY_INTERRUPTED", LtvMediaVerifier.failureKind(IOException("BODY_INTERRUPTED"), false))
        assertEquals("RANGE_FAILED", LtvMediaVerifier.failureKind(IOException("RANGE_FAILED"), false))
        assertEquals("ADDRESS_EXPIRED", LtvMediaVerifier.failureKind(IOException("ADDRESS_EXPIRED"), false))
    }
}
