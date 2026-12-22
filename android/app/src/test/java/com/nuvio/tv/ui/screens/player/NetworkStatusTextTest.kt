package com.nuvio.tv.ui.screens.player
import org.junit.Assert.*
import org.junit.Test
class NetworkStatusTextTest {
 @Test fun connectingRequestIsCountedUntilItActuallyEnds(){
 val stats=LtvTransportStats()
 val call=okhttp3.OkHttpClient().newCall(okhttp3.Request.Builder().url("http://127.0.0.1/fixture").header("Range","bytes=0-4095").build())
 val listener=stats.create(call);listener.callStart(call)
 assertEquals(0,stats.inFlightRangeRequests());listener.dnsStart(call,"fixture")
 assertEquals(1,stats.inFlightRangeRequests());listener.callEnd(call);assertEquals(0,stats.inFlightRangeRequests())
 }
 @Test fun actualNumbersAndUnknownAreDistinct(){
 val row=NetworkStatusText.format(0,12,3500L,8.2)
 assertTrue(row.contains("0 / 12"));assertTrue(row.contains("3.5 秒"));assertTrue(row.contains("8.20 Mbps"))
 assertTrue(NetworkStatusText.format(null,null,null,Double.NaN).contains("不可用"))
 assertFalse(NetworkStatusText.format(null,null,null,null).contains("0.00 Mbps"))
 }
}
