package com.nuvio.tv.ui.screens.player

import android.content.Context
import android.media.MediaFormat
import android.os.SystemClock
import android.util.Log
import androidx.media3.common.Format
import androidx.media3.common.MimeTypes
import androidx.media3.common.Tracks
import androidx.media3.exoplayer.DecoderReuseEvaluation
import androidx.media3.exoplayer.analytics.AnalyticsListener
import androidx.media3.exoplayer.mediacodec.MediaCodecAdapter
import androidx.media3.exoplayer.mediacodec.MediaCodecInfo
import androidx.media3.exoplayer.mediacodec.MediaCodecSelector
import com.leanbitlab.evidence.NuvioDiagnosticExport
import org.json.JSONObject
import java.io.File
import java.util.concurrent.Executor
import java.util.concurrent.atomic.AtomicInteger

/** Bounded repair observer. Candidate order, configurations and adapter ownership stay with its delegate. */
@androidx.annotation.OptIn(markerClass = [androidx.media3.common.util.UnstableApi::class])
internal class LtvVideoDiagnostics(
    private val session: String,
    executor: Executor,
    private val sink: (String) -> Boolean,
    private val clock: () -> Long = SystemClock::elapsedRealtime
) : AnalyticsListener {
    companion object {
        const val MAX_EVENTS = 64
        const val WINDOW_MS = 180_000L
        private val sessions = AtomicInteger()
        private val identifier = Regex("[A-Za-z0-9._/-]{1,128}")
        private val codecString = Regex("(?:dvhe|dvh1|dvav|dva1|dav1|hvc1|hev1|avc1|avc2|vp09|av01|vp08|s263|mp4v)(?:\\.[A-Za-z0-9_-]+){0,8}")
        private fun safe(value: String?) = value?.takeIf { identifier.matches(it) } ?: "unknown"
        fun open(context: Context, session: String): LtvVideoDiagnostics? {
            @Suppress("DEPRECATION")
            val version = try { context.packageManager.getPackageInfo(context.packageName, 0).versionCode } catch (_: Exception) { return null }
            if (version !in 9014..9015 ||
                context.packageName != "com.leanbitlab.ltvL.v2" || sessions.incrementAndGet() > 4) return null
            val file = try { File(context.filesDir.canonicalFile, "nuvio-metrics/$session-video.http.jsonl") } catch (_: Exception) { return null }
            return LtvVideoDiagnostics(session, Executor { com.leanbitlab.ltvL.MainActivity.executeNuvioDiagnostic(it) }, sink = { json ->
                file.parentFile?.mkdirs()
                file.length() < 512 * 1024 && NuvioDiagnosticExport.append(file, json)
            })
        }
        internal fun formatFields(format: Format): Map<String, Any> {
            val codecs = format.codecs?.takeIf { it.length <= 128 && codecString.matches(it) }
            val dv = codecs?.let { Regex("(?:dvhe|dvh1|dvav|dva1|dav1)\\.(\\d{2})\\.(\\d{2})").matchEntire(it) }
            val recovered = LtvDolbyVisionCompatibility.recovered(format)
            val color = format.colorInfo
            return linkedMapOf(
                "sampleMimeType" to safe(format.sampleMimeType), "codecs" to (codecs ?: JSONObject.NULL),
                "width" to format.width, "height" to format.height, "frameRate" to format.frameRate,
                "colorInfoAvailable" to (color != null),
                "colorSpace" to (color?.colorSpace ?: JSONObject.NULL),
                "colorRange" to (color?.colorRange ?: JSONObject.NULL),
                "colorTransfer" to (color?.colorTransfer ?: JSONObject.NULL),
                "lumaBitdepth" to (color?.lumaBitdepth ?: JSONObject.NULL),
                "chromaBitdepth" to (color?.chromaBitdepth ?: JSONObject.NULL),
                "hdrStaticInfoBytes" to (color?.hdrStaticInfo?.size ?: 0),
                "dvProfile" to (if(recovered) 5 else dv?.groupValues?.get(1)?.toIntOrNull() ?: JSONObject.NULL),
                "dvLevel" to (dv?.groupValues?.get(2)?.toIntOrNull() ?: JSONObject.NULL),
                "dvProfileSource" to if(recovered) "crc_valid_sample_rpu" else if(dv != null) "format_codecs" else "not_available",
                "compatibilityId" to JSONObject.NULL, "rawDvConfigAvailable" to false,
                "rawDvConfigReason" to "not_exposed_by_format",
                "initializationDataSizes" to format.initializationData.take(8).map { it.size })
        }
        internal fun mediaFields(format: MediaFormat): Map<String, Any> {
            val result = linkedMapOf<String, Any>()
            for (key in listOf("mime", "width", "height", "profile", "level", "color-standard", "color-range", "color-transfer", "bit-depth")) {
                result[key] = try { if(!format.containsKey(key)) JSONObject.NULL else if(key == "mime") safe(format.getString(key)) else format.getInteger(key) } catch (_: Exception) { JSONObject.NULL }
            }
            return result
        }
    }
    private data class Row(val sequence: Int, val time: Long, val event: String, val fields: () -> Map<String, Any>)
    private val born = clock()
    private var closed = false
    private var dropped = 0
    private var persisted = 0
    private var writeFailures = 0
    private val rows = ArrayList<Row>()
    private val queries = LinkedHashMap<String, List<MediaCodecInfo>>()
    private val queue = LtvDiagnosticQueue<List<Row>>(executor, ::write)
    @Synchronized private fun record(event: String, fields: () -> Map<String, Any>) {
        if (closed || clock() - born > WINDOW_MS) return
        if (rows.size >= MAX_EVENTS - 1) { dropped++; return }
        rows.add(Row(rows.size + 1, clock(), event, fields))
        queue.submit(rows.toList())
    }
    private fun write(snapshot: List<Row>) {
        for (row in snapshot) {
            if (row.sequence <= persisted) continue
            try {
                val body = row.fields() + mapOf("event" to row.event, "sequence" to row.sequence,
                    "session" to session, "uptimeMs" to row.time, "elapsedMs" to row.time-born,
                    "schema" to 1, "writeFailuresBefore" to writeFailures)
                val json = JSONObject(body).toString()
                if (!sink(json)) writeFailures++
                // Full structured data is retained in the existing shell-only export; logcat stays small.
                Log.i("LtvVideoDiag", "event=${row.event} sequence=${row.sequence} session=$session writeFailures=$writeFailures")
            } catch (_: Exception) { writeFailures++ }
            persisted = row.sequence
        }
    }
    private fun capabilities(infos: List<MediaCodecInfo>, format: Format?): List<Map<String, Any>> = infos.take(12).map { info ->
        linkedMapOf("name" to safe(info.name), "codecMimeType" to safe(info.codecMimeType),
            "hardwareAccelerated" to info.hardwareAccelerated, "softwareOnly" to info.softwareOnly,
            "formatAvailable" to (format != null), "formatSupported" to if(format == null) JSONObject.NULL else try {
                info.isFormatSupported(format)
            } catch (_: Exception) { "query_failed" })
    }
    internal fun selector(delegate: MediaCodecSelector): MediaCodecSelector = MediaCodecSelector { mime, secure, tunneled ->
        val infos = delegate.getDecoderInfos(mime, secure, tunneled)
        if (mime.startsWith("video/")) {
            val copy = infos.take(12)
            synchronized(this) { if(queries.size < 8) queries["$mime/$secure/$tunneled"] = copy }
            record("decoder_candidates") { mapOf("requestedMime" to safe(mime), "secure" to secure,
                "tunneled" to tunneled, "candidateCount" to infos.size, "candidateLimit" to 12,
                "candidates" to capabilities(copy, null)) }
        }
        infos // Return the original list and order, including any exception thrown by the delegate.
    }
    internal fun adapter(delegate: MediaCodecAdapter.Factory): MediaCodecAdapter.Factory = MediaCodecAdapter.Factory { configuration ->
        if (MimeTypes.isVideo(configuration.format.sampleMimeType)) {
            val fields = mediaFields(configuration.mediaFormat)
            val info = configuration.codecInfo
            val captured = synchronized(this) { queries.mapValues { it.value.toList() } }
            record("codec_input_configuration") { mapOf("boundary" to "actual_factory_configuration",
                "decoder" to safe(info.name), "codecMimeType" to safe(info.codecMimeType),
                "codecInput" to fields, "sourceFormat" to formatFields(configuration.format),
                "selectedCapability" to capabilities(listOf(info), configuration.format),
                "candidateCapabilities" to captured.map { mapOf("query" to it.key, "candidates" to capabilities(it.value, configuration.format)) }) }
        }
        val result = delegate.createAdapter(configuration)
        if (MimeTypes.isVideo(configuration.format.sampleMimeType)) record("adapter_created") { mapOf("decoder" to safe(configuration.codecInfo.name)) }
        result
    }
    override fun onTracksChanged(eventTime: AnalyticsListener.EventTime, tracks: Tracks) {
        for ((groupIndex, group) in tracks.groups.withIndex()) for (i in 0 until group.length) {
            val format = group.getTrackFormat(i)
            if (MimeTypes.isVideo(format.sampleMimeType)) record("upstream_track_format") {
                mapOf("boundary" to "track_group", "group" to groupIndex, "track" to i,
                    "selected" to group.isTrackSelected(i), "format" to formatFields(format))
            }
        }
    }
    override fun onVideoInputFormatChanged(eventTime: AnalyticsListener.EventTime, format: Format, reuse: DecoderReuseEvaluation?) {
        val captured = synchronized(this) { queries.mapValues { it.value.toList() } }
        record("video_renderer_input") { mapOf("boundary" to "video_renderer_input", "format" to formatFields(format),
            "candidateCapabilities" to captured.map { mapOf("query" to it.key, "candidates" to capabilities(it.value, format)) }) }
    }
    override fun onVideoDecoderInitialized(eventTime: AnalyticsListener.EventTime, decoderName: String, initializedTimestampMs: Long, initializationDurationMs: Long) {
        record("decoder_initialized") { mapOf("decoder" to safe(decoderName), "initializationDurationMs" to initializationDurationMs) }
    }
    override fun onVideoCodecError(eventTime: AnalyticsListener.EventTime, error: Exception) {
        record("video_codec_error") { mapOf("errorClass" to safe(error.javaClass.name)) }
    }
    @Synchronized fun close() {
        if(closed) return
        rows.add(Row(rows.size+1,clock(),"video_diagnostic_closed") { mapOf("droppedByLimit" to dropped, "eventLimit" to MAX_EVENTS, "windowMs" to WINDOW_MS) })
        closed = true
        queue.submit(rows.toList(), final = true)
    }
    class Renderers(context: Context, private val probe: LtvVideoDiagnostics) : LtvPgsSubtitles.Renderers(context) {
        init { setMediaCodecSelector(probe.selector(MediaCodecSelector.DEFAULT)) }
        override fun getCodecAdapterFactory(): MediaCodecAdapter.Factory = probe.adapter(super.getCodecAdapterFactory())
    }
}
