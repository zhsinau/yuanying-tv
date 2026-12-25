package com.nuvio.tv.ui.screens.player

import android.os.Handler
import android.os.Looper
import com.leanbitlab.ltvL.MainActivity
import com.nuvio.tv.core.network.IPv4FirstDns
import com.nuvio.tv.core.network.PlaybackSocketFactory
import io.flutter.plugin.common.MethodChannel
import okhttp3.Call
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Request
import java.io.IOException
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit

/** Preflight owns its calls and pool; never creates or closes a playback Session. */
object LtvMediaVerifier {
    private data class Origin(val host: String)
    private val main = Handler(Looper.getMainLooper())
    private data class Pending(val call: Call, @Volatile var userCancelled: Boolean = false)
    private val calls = ConcurrentHashMap<String, Pending>()
    // As the player does: leave servers that do not connect after three seconds and look for others.
    private val dns = IPv4FirstDns(limit = LtvConnectRetry.SERVERS)
    private val client = OkHttpClient.Builder()
        .dns(dns).socketFactory(PlaybackSocketFactory)
        .protocols(listOf(Protocol.HTTP_1_1)).fastFallback(true)
        .followRedirects(true).followSslRedirects(false)
        .addInterceptor { chain -> LtvConnectRetry.proceed(chain, chain.request(), { dns.lookup(it) }) { null } }
        .let(LtvSilentServer::install)
        .addNetworkInterceptor { chain ->
            val request = chain.request()
            val origin = request.tag(Origin::class.java)
            val safe = if(origin != null && request.url.host != origin.host) request.newBuilder()
                .removeHeader("Cookie").removeHeader("Authorization").removeHeader("Proxy-Authorization").build() else request
            chain.proceed(safe)
        }
        .connectTimeout(6, TimeUnit.SECONDS).callTimeout(8, TimeUnit.SECONDS)
        .readTimeout(8, TimeUnit.SECONDS).build()

    @JvmStatic fun cancel(id: String?) { if (id != null) calls[id]?.let { it.userCancelled = true; it.call.cancel() } }

    @JvmStatic fun verify(values: Map<String, Any>, result: MethodChannel.Result) {
        val id = values["requestId"] as? String
        val identity = values["identity"] as? String
        val size = (values["size"] as? Number)?.toLong() ?: 0
        if (id.isNullOrBlank() || identity.isNullOrBlank() || size < 4096 || calls.size >= 2) {
            result.error("VERIFY_UNAVAILABLE", "媒体检查暂不可用", null); return
        }
        try {
            val url = values["url"] as String
            require(url.startsWith("https://"))
            val request = Request.Builder().url(url)
            @Suppress("UNCHECKED_CAST")
            (values["headers"] as? Map<String, String>)?.forEach { (k, v) ->
                if (!k.equals("range", true) && !k.equals("accept-encoding", true)) request.header(k, v)
            }
            request.header("Range", "bytes=0-4095").header("Accept-Encoding", "identity")
            request.tag(Origin::class.java, Origin(request.build().url.host))
            val trace = LtvVerifyTrace()
            val call = client.newBuilder().eventListener(trace).build().newCall(request.build())
            val pending = Pending(call)
            if (calls.putIfAbsent(id, pending) != null) { result.error("VERIFY_UNAVAILABLE", "重复检查", null); return }
            MainActivity.executeNuvioDiagnostic {
                trace.execute()
                var failure: Throwable? = null
                try {
                    val bytes = call.execute().use { response -> readVerifiedPrefix(response,size,trace,values["anyKind"] == true) }
                    if (call.isCanceled()) throw IOException("CANCELLED")
                    main.post { result.success(mapOf("requestId" to id, "identity" to identity, "size" to size, "prefix" to bytes)) }
                } catch (e: Exception) {
                    failure=e
                    val kind = failureKind(e, pending.userCancelled)
                    main.post { result.error(kind, "媒体检查未完成", mapOf("errorClass" to e.javaClass.simpleName)) }
                } finally {
                    calls.remove(id, pending)
                    val metrics=trace.snapshot(failure).toMutableMap()
                    metrics["requestId"]=id
                    metrics["backgroundActive"]=values["backgroundActive"]?:"N/A"
                    metrics["playbackProtected"]=values["playbackProtected"]?:"N/A"
                    android.util.Log.i("LtvVerify",org.json.JSONObject(metrics as Map<*,*>).toString())
                }
            }
        } catch (_: Exception) { result.error("VERIFY_UNAVAILABLE", "检查参数无效", null) }
    }

    internal fun failureKind(e: Exception, userCancelled: Boolean): String = when {
        userCancelled -> "CANCELLED"
        e.message in listOf("AUTH_REQUIRED", "ADDRESS_EXPIRED", "RESOLVE_FAILED", "MEDIA_HEADER_INVALID", "BODY_INTERRUPTED") -> e.message!!
        e.message?.contains("RANGE") == true || e.message?.contains("LENGTH") == true -> "RANGE_FAILED"
        e is java.io.InterruptedIOException -> "NETWORK_TIMEOUT"
        else -> "NETWORK_FAILED"
    }

    internal fun readVerifiedPrefix(response: okhttp3.Response, size: Long, trace: LtvVerifyTrace? = null, anyKind: Boolean = false): ByteArray {
        val bytes = run {
                        if (response.code == 401) throw IOException("AUTH_REQUIRED")
                        if (response.code in listOf(403,410)) throw IOException("ADDRESS_EXPIRED")
                        if (response.code == 404) throw IOException("RESOLVE_FAILED")
                        if (response.code in listOf(408,429,500,502,503,504)) throw IOException("NETWORK_FAILED")
                        if (response.headers.values("Content-Range").size != 1 || response.headers.values("Content-Length").size > 1 ||
                            response.header("Content-Encoding")?.let { !it.equals("identity", true) } == true) throw IOException("RANGE_FAILED")
                        LtvRangeValidation.validate("bytes=0-4095", response.code, response.header("Content-Range"), response.body.contentLength(), size)
                        response.body.byteStream().use { input ->
                            trace?.reading()
                            val data = ByteArray(4096); var count = 0
                            while (count < data.size) { val n = input.read(data, count, data.size-count); if (n < 0) throw IOException("BODY_INTERRUPTED"); if(n>0)trace?.received(); count += n }
                            if (input.read() != -1) throw IOException("RANGE_FAILED")
                            trace?.readDone()
                            data
                        }
        }
        if (!anyKind && !mediaHeader(bytes)) throw IOException("MEDIA_HEADER_INVALID")
        return bytes
    }

    internal fun mediaHeader(bytes: ByteArray): Boolean = bytes.size == 4096 && (
        bytes.take(4).map { it.toInt() and 255 } == listOf(0x1a,0x45,0xdf,0xa3) ||
        String(bytes, 4, 4, Charsets.US_ASCII) == "ftyp" ||
        bytes[0] == 0x47.toByte() && bytes[188] == 0x47.toByte())
}
